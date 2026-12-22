//! Muted errors in a script's callbacks (GitHub #770): an exception that a
//! classic script of another origin throws, loaded without CORS, tells the
//! page nothing but that it happened - HTML "report an exception" step 4 -
//! whenever its code runs: the script's own run, and every listener, timer,
//! microtask, observer and reaction it left behind. Crane muted the script's
//! own run alone, and handed the page the message, the place and the value of
//! everything its callbacks threw.
//!
//! What decides is the script that threw, not the one that registered the
//! callback: a page's function that throws in the other script's listener is
//! the page's own error, and the other script's function that throws in the
//! page's listener is muted. Chrome 159 and Safari 27.3 do so in every case
//! here (probed 2026-12-22); Firefox 161 mutes only a thrown value that is no
//! Error, and gives an Error in full. The script's own run has the same rule:
//! its own throw and its parse error are muted, and a page's function it calls
//! as it runs (a JSONP callback) is reported in full, as Chrome and Firefox do
//! (Safari mutes that one).
//!
//! Only the page is kept from it: the developer console hears the exception
//! as it was thrown (step 7; Blink and WebKit log the original).
//!
//! The page is http://own.test/page.html and the script http://other.test/
//! lib.js, both reached through a loopback server that is the Browser's
//! proxy: no real network.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const dev = browser_mod.Browser.developer_console;
const loop_settle = @import("loop_settle.zig");
const http = @import("module1_http_server.zig");

const page_url = "http://own.test/page.html";

/// The other origin's script: functions that leave callbacks behind, each of
/// which throws `secret`.
const library =
    \\function secret() { throw new Error('secret'); }
    \\function secretValue() { throw 'secret value'; }
    \\const lib = {
    \\  listener(f = () => secret()) { const t = new EventTarget(); t.addEventListener('x', f); t.dispatchEvent(new Event('x')); },
    \\  handleEvent() { const t = new EventTarget(); t.addEventListener('x', { handleEvent() { secret(); } }); t.dispatchEvent(new Event('x')); },
    \\  timer() { setTimeout(() => secret(), 0); },
    \\  microtask(f = () => secret()) { queueMicrotask(f); },
    \\  observer() { const node = document.createElement('p'); new MutationObserver(() => secret()).observe(node, { attributes: true }); node.id = 'a'; },
    \\  frame() { requestAnimationFrame(() => secret()); },
    \\  reaction() { document.body.append(document.createElement('lib-element')); },
    \\  report() { reportError(new Error('secret')); },
    \\  reportValue() { reportError('secret value'); },
    \\  job() { const p = Promise.resolve(1); p.constructor = { [Symbol.species]: class { constructor(x) { x(() => {}, () => secret()); } } }; p.then(() => { throw 1; }); },
    \\};
    \\globalThis.customElements?.define('lib-element', class extends HTMLElement { connectedCallback() { secret(); } });
;

/// The page's own: `seen` gets one line for each error event, and `run(name,
/// steps)` runs `steps` and waits for what it left behind.
const own =
    \\const seen = [];
    \\addEventListener('error', (e) => {
    \\  const place = e.filename === '' && e.lineno === 0 && e.colno === 0 ? 'nowhere' : e.filename === location.href && e.lineno > 0 && e.colno > 0 ? 'here' : e.filename + ':' + e.lineno + ':' + e.colno;
    \\  seen.push(e.message + '|' + place + '|' + e.error);
    \\  e.preventDefault();
    \\});
    \\function ownThrow() { throw new Error('own'); }
    \\const load = (name) => new Promise((done) => { const script = document.createElement('script'); script.src = 'http://other.test/' + name; script.onload = script.onerror = done; document.head.append(script); });
    \\const results = [];
    \\const run = async (name, steps) => {
    \\  seen.length = 0;
    \\  await steps();
    \\  for (let i = 0; i < 40 && seen.length === 0; i++) await new Promise((r) => setTimeout(r, 0));
    \\  results.push(name + ': ' + seen.join(' and '));
    \\};
;

const routes = [_]http.Route{
    .{ .path = "/lib.js", .body = library },
    .{ .path = "/throws.js", .body = "throw new Error('secret');" },
    .{ .path = "/broken.js", .body = "const secret = ;" },
    .{ .path = "/jsonp.js", .body = "ownThrow();" },
};

/// What the Browser's developer console was told of exceptions: a line each.
const Console = struct {
    lines: std.ArrayList(u8) = .empty,

    fn report(context: *anyopaque, message: *const dev.Message) void {
        const self: *Console = @ptrCast(@alignCast(context));
        if (message.kind != .exception) return;
        self.lines.print(testing.allocator, "{s} at {s}:{d}:{d}\n", .{ message.text, message.location.url, message.location.line, message.location.column }) catch {};
    }
};

/// `steps` once the library has loaded: `results` when it is done, and the
/// developer console's lines when `expected_console` is given.
fn expectResults(comptime steps: []const u8, expected: []const []const u8, expected_console: ?[]const []const u8) !void {
    const server = try http.Server.start(testing.allocator, &routes);
    defer server.stop();
    var proxy_buf: [64]u8 = undefined;
    const proxy = try server.proxyUrl(&proxy_buf);
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = proxy, .no_proxy = "" } } });
    defer browser.deinit();
    var console: Console = .{};
    defer console.lines.deinit(testing.allocator);
    if (expected_console != null) try browser.attachDeveloperConsole(.{ .context = &console, .report = Console.report });
    defer if (expected_console != null) browser.detachDeveloperConsole();
    try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body><script>\n" ++ own ++ "\n</script><script src='http://other.test/lib.js'></script><script>\n(async () => {\n" ++ steps ++ "\nresults.push('done'); })();\n</script>", .{ .base_url = page_url });
    try loop_settle.settle(browser);
    const got = try page.evaluateScriptToString("results.join('\\n')", testing.allocator);
    defer testing.allocator.free(got);
    const wanted = try std.mem.join(testing.allocator, "\n", expected);
    defer testing.allocator.free(wanted);
    try testing.expectEqualStrings(wanted, got);
    if (expected_console) |lines| {
        const wanted_console = try std.mem.join(testing.allocator, "\n", lines);
        defer testing.allocator.free(wanted_console);
        try testing.expectEqualStrings(wanted_console, std.mem.trimEnd(u8, console.lines.items, "\n"));
    }
}

const muted = "Script error.|nowhere|null";
const own_error = "Error: own|here|Error: own";

/// Where `source`'s first `throw` is, as "line:column", when the text starts
/// on line `first_line` of its resource.
fn throwPlace(comptime source: []const u8, comptime function: []const u8, comptime first_line: usize) []const u8 {
    comptime {
        @setEvalBranchQuota(100_000);
        const at = std.mem.indexOf(u8, source, function ++ "() { throw").? + function.len + "() { ".len;
        const line_start = if (std.mem.lastIndexOfScalar(u8, source[0..at], '\n')) |newline| newline + 1 else 0;
        return std.fmt.comptimePrint("{d}:{d}", .{ first_line + std.mem.count(u8, source[0..at], "\n"), at - line_start + 1 });
    }
}

test "evt657 r5: what a no-CORS script's callbacks throw is muted" {
    try expectResults(
        \\await run('listener', () => lib.listener());
        \\await run('handleEvent', () => lib.handleEvent());
        \\await run('timer', () => lib.timer());
        \\await run('microtask', () => lib.microtask());
        \\await run('observer', () => lib.observer());
        \\// Not a number of turns: a page's frames are paced while it loads.
        \\await run('animation frame', () => { lib.frame(); return new Promise(requestAnimationFrame); });
        \\await run('custom element reaction', () => lib.reaction());
        \\await run('promise job', () => lib.job());
        \\await run('a string', () => lib.microtask(secretValue));
        \\await run('a bound function', () => lib.listener(secret.bind(null)));
        \\await run('reportError', () => lib.report());
        \\await run('reportError of a string', () => lib.reportValue());
    , &.{
        "listener: " ++ muted,
        "handleEvent: " ++ muted,
        "timer: " ++ muted,
        "microtask: " ++ muted,
        "observer: " ++ muted,
        "animation frame: " ++ muted,
        "custom element reaction: " ++ muted,
        "promise job: " ++ muted,
        "a string: " ++ muted,
        "a bound function: " ++ muted,
        "reportError: " ++ muted,
        "reportError of a string: " ++ muted,
        "done",
    }, null);
}

test "evt657 r5: the script that threw decides, not the one whose callback runs" {
    try expectResults(
        \\await run('own function in its listener', () => lib.listener(ownThrow));
        \\await run('own function in its microtask', () => lib.microtask(ownThrow));
        \\await run('its function in an own listener', () => { const t = new EventTarget(); t.addEventListener('x', () => secret()); t.dispatchEvent(new Event('x')); });
        \\await run('its function in an own timer', () => { setTimeout(() => secret(), 0); });
        \\await run('its Error thrown again', () => { let e; try { secret(); } catch (caught) { e = caught; } queueMicrotask(() => { throw e; }); });
        \\await run('own', () => { setTimeout(ownThrow, 0); });
        \\await run('own reportError', () => reportError(new Error('own')));
    , &.{
        "own function in its listener: " ++ own_error,
        "own function in its microtask: " ++ own_error,
        "its function in an own listener: " ++ muted,
        "its function in an own timer: " ++ muted,
        "its Error thrown again: Error: secret|here|Error: secret",
        "own: " ++ own_error,
        "own reportError: " ++ own_error,
        "done",
    }, null);
}

test "evt657 r5: a no-CORS script's own run: its throw and its parse error are muted, the page's function it calls is not" {
    try expectResults(
        \\await run('throws', () => load('throws.js'));
        \\await run('does not parse', () => load('broken.js'));
        \\await run('calls a function of the page', () => load('jsonp.js'));
    , &.{
        "throws: " ++ muted,
        "does not parse: " ++ muted,
        "calls a function of the page: " ++ own_error,
        "done",
    }, null);
}

test "evt657 r5: the developer console hears a muted error as it was thrown, the page does not" {
    try expectResults(
        \\addEventListener('error', (e) => { e.stopImmediatePropagation(); seen.push(e.message + '|' + e.error); }, true);
        \\await run('listener', () => lib.listener());
        \\await run('own function in its listener', () => lib.listener(ownThrow));
        \\await run('throws', () => load('throws.js'));
        \\await run('calls a function of the page', () => load('jsonp.js'));
    , &.{
        "listener: Script error.|null",
        "own function in its listener: Error: own|Error: own",
        "throws: Script error.|null",
        "calls a function of the page: Error: own|Error: own",
        "done",
    }, &.{
        "Uncaught Error: secret at http://other.test/lib.js:" ++ comptime throwPlace(library, "secret", 1),
        // The page's script starts on the line after its start tag.
        "Uncaught Error: own at " ++ page_url ++ ":" ++ comptime throwPlace(own, "ownThrow", 2),
        "Uncaught Error: secret at http://other.test/throws.js:1:1",
        "Uncaught Error: own at " ++ page_url ++ ":" ++ comptime throwPlace(own, "ownThrow", 2),
    });
}

test "evt657 r5: a worker mutes what a script of another origin it imported throws later" {
    try expectResults(
        \\const source = `
        \\  addEventListener('error', (e) => { postMessage([e.message, e.filename, e.lineno, e.colno, String(e.error)].join('|')); e.preventDefault(); });
        \\  importScripts('http://other.test/lib.js');
        \\  setTimeout(() => lib.timer(), 0);
        \\  setTimeout(() => lib.microtask(), 0);
        \\  setTimeout(() => lib.job(), 0);
        \\  setTimeout(() => { throw new Error('own'); }, 0);`;
        \\const worker = new Worker(URL.createObjectURL(new Blob([source], { type: 'text/javascript' })));
        \\await new Promise((done) => {
        \\  const heard = [];
        \\  worker.onmessage = (e) => { heard.push(e.data.replace(/\|blob:.*$/, '|its own place')); if (heard.length === 4) { results.push(...heard.sort()); worker.terminate(); done(); } };
        \\});
    , &.{
        "Error: own|its own place",
        "Script error.||0|0|null",
        "Script error.||0|0|null",
        "Script error.||0|0|null",
        "done",
    }, null);
}
