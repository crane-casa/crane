//! A promise job that itself ends with an exception (GitHub #753): HTML
//! HostEnqueuePromiseJob step 2.4, "If result is an abrupt completion, then
//! report the exception given by result.[[Value]] for realm's global object".
//!
//! A job's handler does not end it: ECMAScript NewPromiseReactionJob turns
//! what a handler throws into the derived promise's rejection. What ends one
//! is a capability's reject function that throws - a species constructor's
//! own, which script can write. Nothing reported it: the engine kept such an
//! exception for a listener nobody had installed.
//!
//! Chrome 159, Firefox 161 and Safari 27.3 each fire one `error` for it at
//! the global of the job's realm (2026-12-22). When only the resolve function
//! throws, V8 rejects the capability with what it threw, and nothing is
//! reported - Chrome's behaviour, and Crane's.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const loop_settle = @import("loop_settle.zig");

const page_url = "http://evt657-r5.test/page.html";

/// `throwing(resolve, reject)`: a resolved promise whose `then()` makes its
/// derived promise with a species constructor whose capability is `resolve`
/// and `reject`. `seen(e)`: what an error event says, as one line.
const library =
    \\globalThis.throwing = (resolve, reject) => {
    \\  const promise = Promise.resolve(1);
    \\  promise.constructor = { [Symbol.species]: class { constructor(executor) { executor(resolve, reject); } } };
    \\  return promise;
    \\};
    \\globalThis.failing = (what) => () => { throw new Error(what); };
    \\globalThis.log = [];
    \\globalThis.seen = (e) => [e.message, e.error && e.error.message, e.filename === location.href, e.lineno > 0, e.colno > 0].join(' ');
;

fn open(body: []const u8) !*browser_mod.Browser {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    errdefer browser.deinit();
    try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    const source = try std.mem.concat(testing.allocator, u8, &.{ "<!doctype html><body><script>\n" ++ library ++ "\n</script>", body });
    defer testing.allocator.free(source);
    try page.loadHTML(source, .{ .base_url = page_url });
    try loop_settle.settle(browser);
    return browser;
}

fn expectLog(browser: *browser_mod.Browser, expected: []const u8) !void {
    const page = browser.current_context orelse return error.NoPage;
    const got = try page.evaluateScriptToString("log.join('; ')", testing.allocator);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

test "evt657 r5: a promise job that ends with an exception reports it once for its page, with its place, after the job and before the next" {
    const browser = try open(
        \\<script>
        \\addEventListener('error', (e) => { log.push('error ' + seen(e)); e.preventDefault(); });
        \\throwing(failing('resolve threw'), failing('reject threw')).then(() => { log.push('job'); });
        \\Promise.resolve().then(() => log.push('next job'));
        \\log.push('script end');
        \\</script>
    );
    defer browser.deinit();
    try expectLog(browser, "script end; job; error Error: reject threw reject threw true true true; next job");
}

test "evt657 r5: a promise job whose rejection throws anything but an Error reports the value" {
    const browser = try open(
        \\<script>
        \\addEventListener('error', (e) => { log.push(e.message + ' ' + typeof e.error + ' ' + e.error); e.preventDefault(); });
        \\throwing(() => {}, () => { throw 42; }).then(() => { throw new Error('the handler'); });
        \\</script>
    );
    defer browser.deinit();
    try expectLog(browser, "42 number 42");
}

test "evt657 r5: a promise job with no handler of its own reports for the job's realm" {
    // The reaction's handler is undefined: the job has no function to take a
    // realm from (whatwg/html #10526), and V8 runs it in the realm of the
    // promise's then().
    const browser = try open(
        \\<script>
        \\addEventListener('error', (e) => { log.push('error ' + seen(e)); e.preventDefault(); });
        \\throwing(failing('resolve threw'), failing('reject threw')).then();
        \\</script>
    );
    defer browser.deinit();
    try expectLog(browser, "error Error: reject threw reject threw true true true");
}

test "evt657 r5: a promise job of which only the resolve function throws reports nothing, and rejects with it" {
    const browser = try open(
        \\<script>
        \\addEventListener('error', (e) => log.push('error ' + seen(e)));
        \\addEventListener('unhandledrejection', (e) => log.push('unhandled ' + e.reason));
        \\throwing(failing('resolve threw'), (reason) => { log.push('rejected with ' + reason.message); }).then(() => 1);
        \\</script>
    );
    defer browser.deinit();
    try expectLog(browser, "rejected with resolve threw");
}

test "evt657 r5: a same-origin frame's promise job reports for the frame's window, not the page's" {
    const browser = try open(
        \\<iframe id=f srcdoc="<p>"></iframe>
        \\<script>
        \\addEventListener('error', () => log.push('the page'));
        \\onload = () => {
        \\  const frame = document.getElementById('f').contentWindow;
        \\  frame.log = log;
        \\  frame.addEventListener('error', (e) => { log.push('the frame: ' + e.message + ' ' + (e.error instanceof frame.Error)); e.preventDefault(); });
        \\  frame.eval('(' + ((library) => {
        \\    const promise = Promise.resolve(1);
        \\    promise.constructor = { [Symbol.species]: class { constructor(executor) { executor(() => {}, () => { throw new Error('reject threw'); }); } } };
        \\    promise.then(() => { throw 1; });
        \\  }) + ')()');
        \\};
        \\</script>
    );
    defer browser.deinit();
    try expectLog(browser, "the frame: Error: reject threw true");
}

test "evt657 r5: a worker's promise job reports at the worker's global scope, and unhandled there at its Worker" {
    const browser = try open(
        \\<script>
        \\globalThis.answers = 0;
        \\const source = (handled) => `
        \\  addEventListener('error', (e) => { postMessage('in the worker: ' + e.message); if (${handled}) e.preventDefault(); });
        \\  const promise = Promise.resolve(1);
        \\  promise.constructor = { [Symbol.species]: class { constructor(executor) { executor(() => {}, () => { throw new Error('reject threw'); }); } } };
        \\  promise.then(() => { throw 1; });
        \\  setTimeout(() => { postMessage('end'); }, 0);`;
        \\const start = (handled) => new Promise((done) => {
        \\  const worker = new Worker(URL.createObjectURL(new Blob([source(handled)], { type: 'text/javascript' })));
        \\  worker.onerror = (e) => { log.push('at the Worker: ' + e.message); e.preventDefault(); };
        \\  worker.onmessage = (e) => { if (e.data === 'end') { worker.terminate(); done(); } else log.push(e.data); };
        \\});
        \\start(true).then(() => start(false)).then(() => { answers = 1; });
        \\</script>
    );
    defer browser.deinit();
    try expectLog(browser, "in the worker: Error: reject threw; in the worker: Error: reject threw; at the Worker: Error: reject threw");
}

test "evt657 r5: a promise job that throws inside the checkpoint of a listener's call reports between the jobs around it" {
    // The user agent's dispatch: the listener is the outermost script, and
    // the checkpoint of its clean up runs the jobs before the next listener.
    const browser = try open(
        \\<script>
        \\addEventListener('error', (e) => { log.push('error ' + e.message); e.preventDefault(); });
        \\addEventListener('load', () => {
        \\  log.push('first listener');
        \\  queueMicrotask(() => log.push('microtask'));
        \\  throwing(() => {}, failing('reject threw')).then(() => { throw 1; });
        \\  queueMicrotask(() => { throw new Error('microtask threw'); });
        \\  Promise.resolve().then(() => log.push('last job'));
        \\});
        \\addEventListener('load', () => log.push('second listener'));
        \\</script>
    );
    defer browser.deinit();
    try expectLog(browser, "first listener; microtask; error Error: reject threw; error Error: microtask threw; last job; second listener");
}
