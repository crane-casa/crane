//! Lane bst598 (GitHub #1571): DOMSnapshot.captureSnapshot of a page with a running animation or a transition.
//!
//! The command walks a document while it holds back the freeing of nodes, and nothing enters a realm in such a hold (engine.holdTeardowns, checked in Debug
//! builds). It read how far each element is scrolled as script does, by `scrollLeft`, which brings the style up to date first where the page declares an animation:
//! a step in the page's realm. A Debug build ended there, in every snapshot of such a page.
//!
//! - Guarded: the command answers, for a page and for a frame in it, and the other commands that read a whole page do too; each element is as far scrolled as
//!   `scrollLeft` and `scrollTop` say, the element that stands for the viewport among them, in both modes of a document; and a style that the page has just changed
//!   is brought up to date once, before the walk, so that the transition it brings has begun and each row is of that moment.
const std = @import("std");
const testing = std.testing;
const Harness = @import("cdpd1_harness.zig").Harness;

const content =
    \\document.head.innerHTML = '<style>@keyframes x { to { opacity: .3 } } p { animation: x 1s infinite } body { margin: 0; height: 3000px } #s { width: 60px; height: 40px; overflow: scroll } #i { width: 300px; height: 500px } #t { transition: width 100s step-end; width: 100px }</style>';
    \\document.body.innerHTML = '<p>text</p><div id=s><div id=i>x</div></div><div id=t>t</div><iframe srcdoc="<style>@keyframes y { to { color: red } } b { animation: y 1s infinite }</style><b>in it</b>"></iframe>';
    \\new Promise((done) => { document.querySelector('iframe').onload = () => { s.scrollTo(7, 30); scrollTo(0, 120); t.getBoundingClientRect(); t.style.width = '200px'; done(1); }; });
;

const Row = struct { name: []const u8, id: []const u8, style: []const u8, x: f64, y: f64 };

fn number(value: std.json.Value) f64 {
    return switch (value) {
        .float => |f| f,
        .integer => |n| @floatFromInt(n),
        else => std.math.nan(f64),
    };
}

/// The rows of document `index` of a snapshot, each with its element's name and id, its first computed style and how far it is scrolled.
fn rowsOf(arena: std.mem.Allocator, answer: std.json.Value, index: usize) ![]const Row {
    const strings = answer.object.get("strings").?.array.items;
    const document = answer.object.get("documents").?.array.items[index].object;
    const nodes = document.get("nodes").?.object;
    const layout = document.get("layout").?.object;
    var out: std.ArrayList(Row) = .empty;
    for (layout.get("nodeIndex").?.array.items, layout.get("styles").?.array.items, layout.get("scrollRects").?.array.items) |node, styles, scrolled| {
        if (scrolled.array.items.len == 0) continue;
        const at: usize = @intCast(node.integer);
        const attributes = nodes.get("attributes").?.array.items[at].array.items;
        var id: []const u8 = "";
        var i: usize = 0;
        while (i + 1 < attributes.len) : (i += 2) {
            if (std.mem.eql(u8, strings[@intCast(attributes[i].integer)].string, "id")) id = strings[@intCast(attributes[i + 1].integer)].string;
        }
        try out.append(arena, .{
            .name = strings[@intCast(nodes.get("nodeName").?.array.items[at].integer)].string,
            .id = id,
            .style = if (styles.array.items.len == 0) "" else strings[@intCast(styles.array.items[0].integer)].string,
            .x = number(scrolled.array.items[0]),
            .y = number(scrolled.array.items[1]),
        });
    }
    return out.items;
}

fn find(rows: []const Row, name: []const u8, id: []const u8) !Row {
    for (rows) |row| if (std.mem.eql(u8, row.name, name) and std.mem.eql(u8, row.id, id)) return row;
    return error.NoRow;
}

fn says(h: *Harness, expression: []const u8) ![]const u8 {
    const params = try std.fmt.allocPrint(h.arena(), "{f}", .{std.json.fmt(.{ .expression = expression, .returnByValue = true, .awaitPromise = true }, .{})});
    const answer = try h.call("Runtime.evaluate", params);
    return (answer.object.get("result").?.object.get("value") orelse return error.NoValue).string;
}

fn snapshotOf(comptime mode: []const u8, viewport: struct { is: []const u8, is_not: []const u8 }) !void {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    try h.load("data:text/html," ++ mode ++ "<body></body>");
    _ = try says(&h, "(async () => String(await (() => { " ++ comptime escaped() ++ " })()))()");
    const answer = try h.call("DOMSnapshot.captureSnapshot", "{\"computedStyles\":[\"width\"],\"includeDOMRects\":true}");
    try testing.expectEqual(@as(usize, 2), answer.object.get("documents").?.array.items.len);
    const rows = try rowsOf(h.arena(), answer, 0);

    const scroller = try find(rows, "DIV", "s");
    try testing.expectEqual([2]f64{ 7, 30 }, [2]f64{ scroller.x, scroller.y });
    try testing.expectEqual(@as(f64, 120), (try find(rows, viewport.is, "")).y);
    try testing.expectEqual(@as(f64, 0), (try find(rows, viewport.is_not, "")).y);
    // What script reads there now is the same.
    try testing.expectEqualStrings("7 30", try says(&h, "s.scrollLeft + ' ' + s.scrollTop"));
    try testing.expectEqualStrings("120 0", try says(&h, if (std.mem.eql(u8, viewport.is, "HTML")) "document.documentElement.scrollTop + ' ' + document.body.scrollTop" else "document.body.scrollTop + ' ' + document.documentElement.scrollTop"));
    // The width that the page has changed just before is in its transition, which goes to the new one in a single step at its end: however late the rows are read,
    // they are of a time before that. (By a linear one it was 100.033px once, where a frame had come before the command.)
    try testing.expectEqualStrings("100px", (try find(rows, "DIV", "t")).style);
    try testing.expectEqualStrings("1", try says(&h, "String(t.getAnimations().length)"));

    _ = try h.call("DOMSnapshot.getSnapshot", "{\"computedStyleWhitelist\":[\"width\"]}");
    _ = try h.call("Accessibility.getFullAXTree", "{}");
    _ = try says(&h, "document.body.innerText");
}

/// `content` with its last statement returned.
fn escaped() []const u8 {
    const at = std.mem.indexOf(u8, content, "new Promise").?;
    return content[0..at] ++ "return " ++ content[at..];
}

test "bst598 animated snapshot: a page with a running animation, a transition and a frame is captured, each element scrolled as far as script says" {
    try snapshotOf("<!doctype html>", .{ .is = "HTML", .is_not = "BODY" });
}

test "bst598 animated snapshot: so is one in quirks mode, whose body stands for the viewport" {
    try snapshotOf("", .{ .is = "BODY", .is_not = "HTML" });
}
