//! Lane bst598 (GitHub #1544): a port that script let go of hears every message that was posted to it, whenever the collector runs, and is collected after the
//! last one.
//!
//! HTML 9.4.6: a MessagePort "must not be garbage collected ... while the MessagePort object's port message queue is enabled and not empty". Crane kept one only
//! while it was entangled: the other end posted its messages and closed, or was let go of as well, and what still waited was gone with the next collection. Of
//! 3000 messages a page heard 12; Chrome 160, Firefox 162 and Safari 27.0.1 deliver all of them.
//!
//! - Guarded: each way a port is left alone with messages, with collections from its own listener; and that such a port is gone after its last message.
const std = @import("std");
const give_up = @import("give_up");
const Browser = @import("browser").Browser;

const testing = std.testing;
const page_url = "https://ports.test/page.html";

/// `ways`: script lets go of a port that `hears`, with 30 messages on their way to it. Its listener makes the collector run at some of them (`collects`). A
/// port that the page keeps (`keeps`) has 60 from the same sender, a message in turn with the others': once it has heard them the others have heard theirs.
const library =
    \\globalThis.heard = {}; globalThis.kept = []; globalThis.collects = true;
    \\const hears = (port, name, add) => { heard[name] ??= []; const mine = heard[name], listener = function (e) { mine.push(e.data); if (collects && e.data % 5 === 1) TestUtils.gc(); if (e.target !== this) mine.push('another target'); };
    \\  if (add) { port.addEventListener('message', listener); port.start(); } else port.onmessage = listener; };
    \\const keeps = port => { const k = { port, count: 0 }; port.onmessage = () => { k.count++; }; kept.push(k); };
    \\const post = (port, count) => { for (let i = 0; i < count; i++) port.postMessage(i); };
    \\const worker = source => new Worker(URL.createObjectURL(new Blob([source], { type: 'text/javascript' })));
    \\const ways = {
    \\  'closed': name => { const c = new MessageChannel(); hears(c.port1, name); post(c.port2, 30); c.port2.close(); },
    \\  'let go of': name => { const c = new MessageChannel(); hears(c.port1, name); post(c.port2, 30); },
    \\  'with addEventListener': name => { const c = new MessageChannel(); hears(c.port1, name, true); post(c.port2, 30); c.port2.close(); },
    \\  'closed before it listens': name => { const c = new MessageChannel(); post(c.port2, 30); c.port2.close(); hears(c.port1, name); },
    \\  'closes itself': name => { const c = new MessageChannel(); hears(c.port1, name); post(c.port2, 30); c.port1.close(); },
    \\  'sent on': name => { const c = new MessageChannel(), d = new MessageChannel(); post(d.port2, 30); d.port2.close(); heard[name] ??= []; c.port1.onmessage = e => { hears(e.ports[0], name); }; c.port2.postMessage(0, [d.port1]); },
    \\};
    \\globalThis.forget = () => { for (const name in ways) ways[name](name); };
    \\globalThis.forgetAtWorker = () => { const c = new MessageChannel(), k = new MessageChannel(); hears(c.port1, 'a worker posts and ends'); keeps(k.port1);
    \\  worker('onmessage = e => { const [p, k] = e.ports; for (let i = 0; i < 30; i++) p.postMessage(i); p.close(); for (let i = 0; i < 60; i++) k.postMessage(i); close(); }').postMessage(0, [c.port2, k.port2]); };
    \\globalThis.keep = () => { const k = new MessageChannel(); keeps(k.port1); post(k.port2, 60); };
    \\globalThis.wrong = () => Object.keys(heard).filter(name => heard[name].join() !== Array.from({ length: 30 }, (_, i) => i).join()).map(name => name + ': ' + heard[name]).join('\n');
;

fn start() !*Browser {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true });
    errdefer browser.deinit();
    try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body>", .{ .base_url = page_url });
    try page.runScript(library);
    return browser;
}

/// Turns of the event loop until the ports that the page keeps have heard all of theirs.
fn turnsUntilKeptHeard(browser: *Browser) !void {
    const page = browser.current_context orelse return error.NoPage;
    const waiting: give_up.Deadline = .default();
    while (waiting.on("the kept ports' messages")) {
        const said = try page.evaluateScriptToString("kept.every(k => k.count === 60)", testing.allocator);
        defer testing.allocator.free(said);
        if (std.mem.eql(u8, said, "true")) return;
        _ = try browser.runEventLoopBlocking(5);
    }
    return error.KeptPortsHeardLess;
}

fn portsOf(browser: *Browser) !usize {
    return (browser.getRealm() orelse return error.NoRealm).objects(.message_ports).items.len;
}

test "bst598 forgotten ports: a port that nobody holds hears every message that waits for it" {
    const browser = try start();
    defer browser.deinit();
    const page = browser.current_context orelse return error.NoPage;
    try page.runScript("forget(); keep(); forgetAtWorker(); TestUtils.gc();");
    try turnsUntilKeptHeard(browser);
    const wrong = try page.evaluateScriptToString("wrong()", testing.allocator);
    defer testing.allocator.free(wrong);
    try testing.expectEqualStrings("", wrong);
}

test "bst598 forgotten ports: such a port is collected after its last message" {
    const browser = try start();
    defer browser.deinit();
    const page = browser.current_context orelse return error.NoPage;
    const before = try portsOf(browser);
    try page.runScript("collects = false; for (let i = 0; i < 40; i++) forget(); keep();");
    try turnsUntilKeptHeard(browser);
    try page.runScript("kept.length = 0;");
    const waiting: give_up.Deadline = .default();
    while (waiting.on("the ports to go")) {
        try page.runScript("TestUtils.gc();");
        _ = try browser.runEventLoopBlocking(5);
        if (try portsOf(browser) == before) break;
    }
    try testing.expectEqual(before, try portsOf(browser));
}
