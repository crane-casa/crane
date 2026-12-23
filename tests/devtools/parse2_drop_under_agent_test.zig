//! parse2 (GitHub #651, [ruling parse2-55]): the children "replace all" throws away leave as one dead tree (dom.mutation
//! dropChildren) while a DevTools client has the DOM and CSS agents open, as every client that drives a page has for as
//! long as it is attached. The client is sent, byte for byte, what it is sent when script holds every child and each is
//! removed by itself: childNodeRemoved for each child it knows, childNodeCountUpdated for a parent whose children it has
//! never asked for, and the tree it asks for afterwards.
//!
//! Through a page session with no transport (cdpd1_harness.zig).

const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const devtools = @import("devtools");
const harness = @import("cdpd1_harness.zig");
const Harness = harness.Harness;

const rows = 12;
/// Two lists of twelve rows: `a`, whose rows the client asks for, and `b`, of which it knows the number alone.
const build =
    \\for (const id of ['a', 'b']) document.getElementById(id).innerHTML = Array.from({ length: 12 }, (_, i) => '<p id="' + id + i + '">Row <b>' + i + '</b></p>').join('');
;
const hold = "globalThis.kept = [...document.querySelectorAll('#a > p, #b > p')];";
const clear =
    \\for (const id of ['a', 'b']) document.getElementById(id).textContent = '';
    \\document.getElementById('a').innerHTML = '<p>after</p>';
    \\document.getElementById('a').textContent = 'text';
;

const Told = struct {
    /// The children that went the short way while the script ran.
    dropped: u64 = 0,
    /// Every DOM and CSS message, as sent, a line each.
    messages: std.ArrayList(u8) = .empty,

    fn deinit(self: *Told) void {
        self.messages.deinit(testing.allocator);
    }
};

/// The nodeId of the element whose id is `id`, in a DOM.getDocument answer.
fn nodeIdOf(node: std.json.Value, id: []const u8) ?i64 {
    const object = node.object;
    if (object.get("attributes")) |attributes| {
        const items = attributes.array.items;
        var i: usize = 0;
        while (i + 1 < items.len) : (i += 2) {
            if (std.mem.eql(u8, items[i].string, "id") and std.mem.eql(u8, items[i + 1].string, id)) return object.get("nodeId").?.integer;
        }
    }
    const children = object.get("children") orelse return null;
    for (children.array.items) |child| if (nodeIdOf(child, id)) |found| return found;
    return null;
}

/// What the client is told of `clear`, with every row held by script first or not.
fn told(held: bool, out: *Told) !void {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    try harness.setUp(&h, harness.page, null);
    _ = try h.call("CSS.enable", "{}");
    try h.run(build);
    if (held) try h.run(hold);
    // The client's own document again, to `a` and `b`, and `a`'s rows with all below them.
    const tree = try h.call("DOM.getDocument", "{\"depth\":3}");
    const a = nodeIdOf(tree.object.get("root").?, "a") orelse return error.NoList;
    _ = try h.call("DOM.requestChildNodes", try std.fmt.allocPrint(h.arena(), "{{\"nodeId\":{d},\"depth\":-1}}", .{a}));
    h.drain();
    const from = h.seen.items.len;
    if (@hasDecl(dom.mutation, "dropped_children")) {
        const counting = dom.mutation.dropped_children.overrideForTest(&out.dropped);
        defer counting.restore();
        try h.run(clear);
    } else try h.run(clear);
    // What the page's next rendering update tells comes before the client asks, always.
    try h.settle();
    const after = try h.call("DOM.getDocument", "{\"depth\":-1}");
    h.drain();
    for (h.seen.items[from..]) |parsed| {
        const method = parsed.value.object.get("method") orelse continue;
        if (!std.mem.startsWith(u8, method.string, "DOM.") and !std.mem.startsWith(u8, method.string, "CSS.")) continue;
        try out.messages.print(testing.allocator, "{f}\n", .{std.json.fmt(parsed.value, .{})});
    }
    // Its frame is named after the tab, which is another one in every Browser of the process.
    const text = try std.fmt.allocPrint(h.arena(), "{f}\n", .{std.json.fmt(after, .{})});
    const frame = devtools.ids.frameId(0xC0FFEE, h.tab);
    try out.messages.appendSlice(testing.allocator, try std.mem.replaceOwned(u8, h.arena(), text, frame.slice(), "the frame"));
}

test "a cleared list leaves as one tree with the DOM and CSS agents open, and the client is sent byte for byte what one removal at a time sends" {
    var one: Told = .{};
    defer one.deinit();
    try told(false, &one);
    var each: Told = .{};
    defer each.deinit();
    try told(true, &each);
    // The rows of the held lists went by themselves; the two texts and the paragraph nobody held did not.
    try testing.expectEqual(@as(u64, 2 * rows + 1), one.dropped);
    try testing.expectEqual(@as(u64, 1), each.dropped);
    errdefer std.log.err("{s}", .{one.messages.items});
    try testing.expectEqual(@as(usize, rows), std.mem.count(u8, one.messages.items, "\"DOM.childNodeRemoved\"") - 1);
    try testing.expectEqualStrings(each.messages.items, one.messages.items);
}
