//! A client that resolves a node gets that node, whatever the page has named `$0`, and nothing of it stays behind (GitHub #1416). Crane gave
//! the value to V8's inspector as the console's `$0` and asked for `$0` in the page, which could have one of its own. Puppeteer resolves every
//! element that page.$() finds, Playwright the owner of each frame that a locator goes into. Beside Chrome 160:
//! wpt-results/lanes/cmds1/evidence/resolve/.

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const markup = "<p id=a>a</p><script>a.addEventListener('click', function heard() {})</script>";
const pages = [_]events.Page{
    .{ "/none", "<!doctype html><title>none</title>" ++ markup, "" },
    .{ "/var", "<!doctype html><title>var</title><script>var $0 = 'the page'</script>" ++ markup, "" },
    .{ "/let", "<!doctype html><title>let</title><script>let $0 = 'the page'</script>" ++ markup, "" },
    .{ "/id", "<!doctype html><title>id</title><i id=$0>the page's</i>" ++ markup, "" },
    .{ "/getter", "<!doctype html><title>getter</title><script>Object.defineProperty(window, '$0', { get() { throw 'the page' } })</script>" ++ markup, "" },
};

/// The node `selector` finds, resolved in `context`: a remote object.
fn resolved(tab: Tab, selector: []const u8, context: ?i64, group: ?[]const u8) !std.json.Value {
    const root = cdp.at(try tab.ok("DOM.getDocument", .{}), "root.nodeId").?.integer;
    const node = cdp.at(try tab.ok("DOM.querySelector", .{ .nodeId = root, .selector = selector }), "nodeId").?.integer;
    return cdp.at(try tab.ok("DOM.resolveNode", .{ .nodeId = node, .executionContextId = context, .objectGroup = group }), "object").?;
}

/// What a client reads of a remote object: its description, or its value.
fn said(object: std.json.Value) []const u8 {
    return cdp.stringAt(object, "description") orelse cdp.stringAt(object, "value") orelse "nothing";
}

test "a resolved node and a listener's handler are the client's, whatever the page has named $0" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    for (pages) |page| {
        errdefer std.debug.print("at {s}\n", .{page[0]});
        try tab.go(page[0]);
        try testing.expectEqualStrings("p#a", said(try resolved(tab, "#a", null, null)));
        const frame = cdp.stringAt(try tab.ok("Page.getFrameTree", .{}), "frameTree.frame.id").?;
        const world = cdp.at(try tab.ok("Page.createIsolatedWorld", .{ .frameId = frame, .worldName = "client" }), "executionContextId").?.integer;
        try testing.expectEqualStrings("p#a", said(try resolved(tab, "#a", world, null)));
        const element = cdp.stringAt(try resolved(tab, "#a", null, "client"), "objectId").?;
        // What a client does with it: it is the page's own element.
        const text = try tab.ok("Runtime.callFunctionOn", .{ .objectId = element, .functionDeclaration = "function() { return this.textContent + (this === document.getElementById('a')) }", .returnByValue = true });
        try testing.expectEqualStrings("atrue", cdp.stringAt(text, "result.value").?);
        const listeners = cdp.at(try tab.ok("DOMDebugger.getEventListeners", .{ .objectId = element }), "listeners").?.array.items;
        try testing.expectEqual(1, listeners.len);
        try testing.expectEqualStrings("function heard() {}", said(cdp.at(listeners[0], "handler").?));
    }
}

test "a node that a client resolved and let go is collected once the page has let go of it" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    try tab.go("/none");
    try tab.run("refs = []; for (let i = 0; i < 8; i++) { const e = document.createElement('i'); e.id = 'n' + i; document.body.append(e); refs.push(new WeakRef(e)) }");
    for (0..8) |i| {
        const object = try resolved(tab, try tab.format("#n{d}", .{i}), null, null);
        _ = try tab.ok("Runtime.releaseObject", .{ .objectId = cdp.stringAt(object, "objectId").? });
    }
    // One that the client keeps.
    _ = try resolved(tab, "#a", null, null);
    try tab.run("refs.push(new WeakRef(a)); document.querySelectorAll('i, p').forEach(e => e.remove())");
    _ = try tab.ok("DOM.disable", .{});
    // Each in a job of its own, which a WeakRef that was read waits for.
    for (0..2) |_| _ = try tab.ok("HeapProfiler.collectGarbage", .{});
    try tab.expect("8", "refs.map(ref => ref.deref() ? refs.indexOf(ref) : '').filter(String).join()");
}

test "a client that debugs hears of no script when a node is resolved" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const tab: Tab = .first(&fx);
    try tab.go("/none");
    _ = try tab.ok("Debugger.enable", .{});
    // What the page has already is told first.
    _ = try tab.ok("DOM.getDocument", .{});
    const from = fx.rec.log.items.len;
    _ = try resolved(tab, "#a", null, null);
    _ = try (Tab.browser(&fx)).ok("Browser.getVersion", .{});
    try testing.expectEqual(null, fx.rec.eventIndex("Debugger.scriptParsed", tab.session, from, &.{}));
}
