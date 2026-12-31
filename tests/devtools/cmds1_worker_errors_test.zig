//! What a worker throws is told to the clients of that worker, and only where nobody handled it, not at its `Worker` object either (GitHub #1476). It
//! was told on the page's session once more, with no value and no stack, and on the worker's own though the page had handled it.
//!
//! As Chrome 160 does it, for a dedicated worker and for one that a worker started. The specification leaves to the browser what a developer's tool is
//! shown: HTML 10.2.5 and 8.1.4.6 say what script hears, which is as it was, and is held here too. Firefox and Safari have no such protocol.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const js = "Content-Type: text/javascript\r\n";

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><script>const said = []; onerror = (message) => { said.push(message); return false; }; const heard = (type, n) => new Promise(done => (function look() { said.filter(s => s.includes(type)).length >= n ? done(said.join('; ')) : setTimeout(look, 1); })());</script>", "" },
    .{ "/throws.js", "onmessage = ({ data }) => { if (data === 'text') throw 'a text'; (function inner() { throw new TypeError(data); })(); }; onerror = () => { postMessage('scope'); return self.handles; };", js },
    // One that starts another, and handles what that throws where it is asked to.
    .{ "/outer.js", "const inner = new Worker('/throws.js'); inner.onmessage = () => 0; inner.onerror = (e) => { postMessage('worker'); if (self.handlesInner) e.preventDefault(); }; onmessage = ({ data }) => inner.postMessage(data);", js },
};

const on = .{ .autoAttach = true, .waitForDebuggerOnStart = false, .flatten = true };
const exception = "Runtime.exceptionThrown";

/// The worker that `parent` hears of when it runs `script`, with its Runtime domain enabled.
fn started(parent: Tab, script: []const u8) !Tab {
    const from = parent.fx.rec.log.items.len;
    _ = try parent.ok("Target.setAutoAttach", on);
    _ = try parent.ok("Runtime.evaluate", .{ .expression = script });
    const told = parent.fx.rec.at(try parent.hears("Target.attachedToTarget", from, &.{.{ .path = "params.targetInfo.type", .equals = "worker" }}));
    const worker: Tab = .{ .fx = parent.fx, .target = cdp.stringAt(told, "params.targetInfo.targetId").?, .session = cdp.stringAt(told, "params.sessionId").? };
    _ = try worker.ok("Runtime.enable", .{});
    return worker;
}

/// How many exceptions `tab`'s session was told of from `from` on, once all that was said by now has come.
fn toldOf(tab: Tab, from: usize) !usize {
    _ = try tab.says("''");
    return tab.fx.rec.countEvents(exception, tab.session, from, &.{});
}

test "what a worker throws is told on its own session, and where its Worker object handles it on none" {
    for (events.forms) |in_processes| {
        var fx: events.Fixture = .{ .own_processes = in_processes };
        try fx.start(.{}, &pages);
        defer fx.stop();
        const page = try Tab.first(&fx).opened("/page", null);
        _ = try page.ok("Runtime.enable", .{});
        const worker = try started(page, "globalThis.w = new Worker('/throws.js'); w.onmessage = ({ data }) => said.push('at the ' + data); w.onerror = (e) => { said.push('at the worker'); if (globalThis.handles) e.preventDefault(); }");

        // Nobody handles it: the worker's clients hear of the value and of where it was thrown, though it is told when all of its own script is over.
        var from = fx.rec.log.items.len;
        try page.run("w.postMessage('late')");
        _ = try page.says("heard('TypeError: late', 1)");
        try page.expect("at the scope", "said.includes('at the worker') && heard('at the scope', 1).then(() => 'at the scope')");
        const told = fx.rec.at(try worker.hears(exception, from, &.{}));
        try testing.expectEqualStrings("TypeError", cdp.stringAt(told, "params.exceptionDetails.exception.className").?);
        try testing.expectEqualStrings("Uncaught", cdp.stringAt(told, "params.exceptionDetails.text").?);
        try testing.expectEqualStrings("inner", cdp.stringAt(cdp.at(told, "params.exceptionDetails.stackTrace.callFrames").?.array.items[0], "functionName").?);
        try testing.expectEqual(1, try toldOf(worker, from));
        try testing.expectEqual(0, try toldOf(page, from));

        // A value that is no Error has the stack of its throw.
        from = fx.rec.log.items.len;
        try page.run("w.postMessage('text')");
        const text = fx.rec.at(try worker.hears(exception, from, &.{}));
        try testing.expectEqualStrings("a text", cdp.stringAt(text, "params.exceptionDetails.exception.value").?);
        try testing.expectEqualStrings("onmessage", cdp.stringAt(cdp.at(text, "params.exceptionDetails.stackTrace.callFrames").?.array.items[0], "functionName").?);

        // The page handles it at the Worker.
        from = fx.rec.log.items.len;
        try page.run("said.length = 0; handles = true; w.postMessage('kept')");
        _ = try page.says("heard('at the worker', 1)");
        try testing.expectEqual(0, try toldOf(worker, from));
        try testing.expectEqual(0, try toldOf(page, from));

        // Or the worker itself, and nobody else hears of that.
        try worker.run("self.handles = true");
        try page.run("said.length = 0; w.postMessage('own')");
        _ = try page.says("heard('at the scope', 1)");
        try testing.expectEqual(0, try toldOf(worker, from));
        try testing.expectEqual(0, try toldOf(page, from));
        try page.expect("at the scope", "said.join('; ')");

        // One that ends before the page has said anything of it: nobody is told, and nothing of it stays.
        try worker.run("self.handles = false");
        from = fx.rec.log.items.len;
        try page.run("handles = false; w.postMessage('last'); for (let i = 0; i < 10; i++) { const asks = new XMLHttpRequest(); asks.open('GET', '/page?' + i, false); asks.send(); } w.terminate()");
        _ = try page.hears("Target.detachedFromTarget", from, &.{.{ .path = "params.sessionId", .equals = worker.session }});
        try testing.expectEqual(0, fx.rec.countEvents(exception, worker.session, from, &.{}));
        try testing.expectEqual(0, try toldOf(page, from));
    }
}

test "what a worker in a worker throws is told on the inner one's session, where the outer one does not handle it" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page = try Tab.first(&fx).opened("/page", null);
    _ = try page.ok("Runtime.enable", .{});
    const outer = try started(page, "globalThis.w = new Worker('/outer.js'); w.onmessage = ({ data }) => said.push('at the ' + data)");
    const from = fx.rec.log.items.len;
    _ = try outer.ok("Target.setAutoAttach", on);
    const heard = fx.rec.at(try outer.hears("Target.attachedToTarget", from, &.{}));
    const inner: Tab = .{ .fx = &fx, .target = cdp.stringAt(heard, "params.targetInfo.targetId").?, .session = cdp.stringAt(heard, "params.sessionId").? };
    _ = try inner.ok("Runtime.enable", .{});

    var since = fx.rec.log.items.len;
    try page.run("w.postMessage('deep')");
    _ = try page.says("heard('TypeError: deep', 1)");
    _ = try inner.hears(exception, since, &.{});
    for ([_]Tab{ inner, outer, page }, [_]usize{ 1, 0, 0 }) |tab, count| try testing.expectEqual(count, try toldOf(tab, since));

    since = fx.rec.log.items.len;
    try outer.run("self.handlesInner = true");
    try page.run("said.length = 0; w.postMessage('kept')");
    _ = try page.says("heard('at the worker', 1)");
    for ([_]Tab{ inner, outer, page }) |tab| try testing.expectEqual(0, try toldOf(tab, since));
}
