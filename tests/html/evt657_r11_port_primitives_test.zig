//! What a port's message of a primitive arrives as (GitHub #851): the value,
//! exactly, in the same realm, in another window and on another thread - and
//! what is not a primitive, or is posted with a transfer list, as before.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const loop_settle = @import("loop_settle.zig");
const onFreshThread = @import("edges_node_holders_helpers.zig").onFreshThread;

const page_url = "http://evt657-r11.test/page.html";

const library =
    \\<!doctype html><body><iframe id=frame srcdoc="<p>"></iframe><script>
    \\globalThis.log = [];
    \\const values = [undefined, null, true, false, 0, -0, 1.5, NaN, -Infinity, 5e-324, 2 ** 53, '', 'text', '\u00e9\u20ac\u{1f600}', '\ud800', 'a\udc00b', 'x'.repeat(5000), 10n, -(2n ** 70n)];
    \\const show = (v) => typeof v + ' ' + (typeof v === 'string' ? v.length : Object.is(v, -0) ? '-0' : String(v));
    \\// Each value posted at `port`, and compared with what is heard at `heard`.
    \\globalThis.through = (name, port, heard) => new Promise((done) => {
    \\  let wrong = 0, at = 0;
    \\  heard.onmessage = (e) => {
    \\    if (!Object.is(e.data, values[at]) || e.ports.length !== 0 || e.origin !== '' || e.source !== null) { wrong++; log.push(name + ' ' + show(values[at]) + ' came as ' + show(e.data)); }
    \\    if (++at === values.length) { log.push(name + ' ' + at + ' values, wrong ' + wrong); done(); }
    \\  };
    \\  for (const value of values) port.postMessage(value);
    \\});
    \\</script>
;

fn open() !*browser_mod.Browser {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    errdefer browser.deinit();
    try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML(library, .{ .base_url = page_url });
    try loop_settle.settle(browser);
    return browser;
}

fn expect(browser: *browser_mod.Browser, source: []const u8, expected: []const u8) !void {
    const page = browser.current_context orelse return error.NoPage;
    try page.runScript(source);
    try loop_settle.settle(browser);
    const got = try page.evaluateScriptToString("log.splice(0).join('; ')", testing.allocator);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

fn primitives() !void {
    const browser = try open();
    defer browser.deinit();
    try expect(browser,
        \\{ const { port1, port2 } = new MessageChannel(); through('here', port1, port2).then(() => port1.close()); }
    , "here 19 values, wrong 0");
    // To a port of the frame's realm.
    try expect(browser,
        \\{ const { port1, port2 } = new MessageChannel(); const win = frame.contentWindow;
        \\  win.addEventListener('message', (e) => { through('frame', port1, e.ports[0]).then(() => port1.close()); }, { once: true });
        \\  win.postMessage(0, '*', [port2]); }
    , "frame 19 values, wrong 0");
    // To a worker's thread and back.
    try expect(browser,
        \\{ const worker = new Worker(URL.createObjectURL(new Blob(["onmessage = (e) => { const port = e.ports[0]; port.onmessage = (e) => port.postMessage(e.data); }"], { type: 'text/javascript' })));
        \\  const { port1, port2 } = new MessageChannel(); worker.postMessage(null, [port2]);
        \\  through('worker', port1, port1).then(() => worker.terminate()); }
    , "worker 19 values, wrong 0");
}

test "evt657 r11: a primitive arrives as itself: here, in a frame, and through a worker" {
    try onFreshThread(primitives);
}

fn others() !void {
    const browser = try open();
    defer browser.deinit();
    // A symbol is not serializable; a primitive with a transfer list still
    // hands the list over; a port that has nobody to tell takes a primitive
    // silently, and a queue keeps the order of both kinds.
    try expect(browser,
        \\{ const { port1, port2 } = new MessageChannel();
        \\  try { port1.postMessage(Symbol('s')); } catch (e) { log.push(e.name + ' ' + (e instanceof DOMException)); }
        \\  const buffer = new ArrayBuffer(8); port1.postMessage('with', [buffer]); log.push('left ' + buffer.byteLength);
        \\  port1.postMessage(1); port1.postMessage({ two: 2 }); port1.postMessage('three'); port1.postMessage([4]);
        \\  port2.addEventListener('message', (e) => log.push(JSON.stringify(e.data))); port2.start();
        \\  const alone = new MessageChannel().port1; alone.close(); alone.postMessage(5); log.push('alone');
        \\  setTimeout(() => port1.close(), 0); }
    , "DataCloneError true; left 0; alone; \"with\"; 1; {\"two\":2}; \"three\"; [4]");
}

test "evt657 r11: what is no primitive, and a primitive with a transfer list, go as before, in the order they were posted" {
    try onFreshThread(others);
}
