//! Lane bst598 (GitHub #766): a style attribute that CSSOM set has no text until somebody reads it, and a debugger is one
//! of those who do. What is held here: a session that comes after such a write reads the text, by every command that shows
//! an attribute; one that is there is sent `attributeModified` with the text of a value script set, and for a write through
//! CSSOM is told only that the inline style changed (Blink's InspectorDOMAgent: DidInvalidateStyleAttr alone), so that a page
//! an agent drives makes no text either until somebody reads it.
//!
//! The pages and the node ids are cdpd1_dom_events_test.zig's: DIV#a is 5, SPAN 6, P#b 8.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const dom = @import("dom");
const interfaces = @import("interfaces");
const harness = @import("cdpd1_harness.zig");
const Harness = harness.Harness;
const setUp = harness.setUp;
const expectEvents = harness.expectEvents;

/// The page's script writes two styles and reads neither.
const written = "data:text/html,<body><div id=a><span>x</span></div><p id=b></p>" ++
    "<script>document.getElementById('a').style.color='red';document.querySelector('span').style.setProperty('margin','1px 2px','important');document.currentScript.remove()</script></body>";

/// What DOM.getAttributes answers session `index` of `node` is `expected`: each name, then its value.
fn expectAttributes(h: *Harness, index: usize, node: i64, expected: []const []const u8) !void {
    var params: [64]u8 = undefined;
    const got = (try h.callOn(index, "DOM.getAttributes", try std.fmt.bufPrint(&params, "{{\"nodeId\":{d}}}", .{node}))).object.get("attributes").?.array.items;
    try testing.expectEqual(expected.len, got.len);
    for (expected, got) |want, value| try testing.expectEqualStrings(want, value.string);
}

/// Whether nobody has read the style attribute of the page's first element, DIV#a, since CSSOM changed it: its text is not
/// made.
fn waits(h: *Harness) !bool {
    const Look = struct {
        tab: u64,
        found: ?bool = null,

        fn run(context: ?*anyopaque, b: *browser_mod.Browser) void {
            const self: *@This() = @ptrCast(@alignCast(context.?));
            const window = b.traversableWindow(self.tab) orelse return;
            const document = interfaces.Window.get_document(window) catch return;
            const body = (interfaces.Document.get_body(document) catch return) orelse return;
            const first = (interfaces.Node.get_firstChild(body) catch return) orelse return;
            const view = dom.element_data.of(first) orelse return;
            const index = view.indexOfLocal("style") orelse return;
            self.found = view.data.storedAt(index).?.value == .unwritten;
        }
    };
    var look: Look = .{ .tab = h.tab };
    try h.host.call(&look, Look.run);
    return look.found orelse error.NoStyleAttribute;
}

test "bst598 first write: a session that comes after the write reads the declarations' text" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    try setUp(&h, written, null);
    try expectAttributes(&h, 0, 5, &.{ "id", "a", "style", "color: red;" });
    try testing.expectEqualStrings("<div id=\"a\" style=\"color: red;\"><span style=\"margin: 1px 2px !important;\">x</span></div>", (try h.call("DOM.getOuterHTML", "{\"nodeId\":5}")).object.get("outerHTML").?.string);
    // The node as DOM.describeNode builds it.
    const span = (try h.call("DOM.describeNode", "{\"nodeId\":6}")).object.get("node").?.object.get("attributes").?.array.items;
    try testing.expectEqualStrings("margin: 1px 2px !important;", span[1].string);
}

test "bst598 first write: a session that is there reads each write, and is sent the text of a value set on the attribute" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    try setUp(&h, written, null);
    const from = h.seen.items.len;
    try h.run(
        \\const a = document.getElementById('a');
        \\a.style.left = '1px';
        \\a.setAttribute('style', a.getAttribute('style') + ' top: 2px;');
        \\a.style.color = 'blue';
        \\a.id = 'c';
    );
    _ = try h.waitEvent("DOM.inlineStyleInvalidated", from);
    try expectEvents(&h, from,
        \\attributeModified 5 style=color: red; left: 1px; top: 2px;
        \\attributeModified 5 id=c
        \\inlineStyleInvalidated [5]
        \\
    );
    // Told of the last write, the client has asked for nothing.
    try testing.expect(try waits(&h));
    try expectAttributes(&h, 0, 5, &.{ "id", "c", "style", "color: blue; left: 1px; top: 2px;" });
    try testing.expect(!try waits(&h));
    // A write between two sessions is the next one's to read.
    h.detach(0);
    try h.run("document.getElementById('c').style.color = 'green';");
    try h.attach(1);
    _ = try h.callOn(1, "DOM.getDocument", "{\"depth\":-1}");
    const found = try h.callOn(1, "DOM.querySelector", "{\"nodeId\":1,\"selector\":\"#c\"}");
    try expectAttributes(&h, 1, found.object.get("nodeId").?.integer, &.{ "id", "c", "style", "color: green; left: 1px; top: 2px;" });
}

test "bst598 first write: the agents a client drives a page with leave the text to its first reader" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    try setUp(&h, written, null);
    _ = try h.call("CSS.enable", "{}");
    _ = try h.call("Accessibility.enable", "{}");
    try h.run("const a = document.getElementById('a'); a.style.left = '1px'; a.style.top = '2px';");
    try testing.expect(try waits(&h));
    try h.run("document.getElementById('a').getAttribute('style');");
    try testing.expect(!try waits(&h));
    try expectAttributes(&h, 0, 5, &.{ "id", "a", "style", "color: red; left: 1px; top: 2px;" });
}
