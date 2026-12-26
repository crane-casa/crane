//! A line break, and a place where a line may break, are no boxes that could hold something: nothing in a `<br>` or a `<wbr>` has a box
//! (box_tree.Box.isBarren). And what is read of a box that nobody laid out is nothing, whoever reads it (GitHub #1642).

const std = @import("std");
const platform = @import("platform");
const root = @import("root.zig");
const fragments = @import("fragments.zig");
const test_tree = @import("test_tree.zig");
const Fixture = @import("incremental_test.zig").Fixture;

const testing = std.testing;
const LayoutStyle = platform.LayoutStyle;

/// One that clips, and is scrolled from its right edge to the left.
fn toTheLeft() LayoutStyle {
    var style = test_tree.block();
    style.direction = .rtl;
    style.overflow_x = .hidden;
    style.overflow_y = .hidden;
    return style;
}

/// The same, from its bottom edge up.
fn upwards() LayoutStyle {
    var style = toTheLeft();
    style.direction = .ltr;
    style.display.inner = .flex;
    style.flex_direction = .column_reverse;
    return style;
}

fn expectNoBox(f: *Fixture, nodes: []const u64) !void {
    for (nodes) |node| try testing.expectEqual(null, f.doc().tree.of(.{ .id = node }));
}

test "nothing in a line break or in the place of one has a box: what is there from the start, what comes, changes and goes (GitHub #1642)" {
    for ([_][]const u8{ "br", "wbr" }) |name| for ([_]LayoutStyle{ toTheLeft(), upwards() }) |scrolled| {
        errdefer std.debug.print("in a {s}\n", .{name});
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        _ = try f.tree.text(body, "a");
        const here = try f.tree.element(body, name, test_tree.inlineBox());
        const scroller = try f.tree.element(here, "div", scrolled);
        const inside = try f.tree.element(scroller, "div", test_tree.block());
        const said = try f.tree.text(here, "some text");
        _ = try f.tree.text(body, "b");
        try f.start();
        try expectNoBox(&f, &.{ scroller, inside, said });
        try f.expectWhole();

        const late = try f.tree.element(here, "div", scrolled);
        _ = try f.tree.element(late, "div", test_tree.block());
        f.inserted(here, late);
        try f.expectWhole();
        f.tree.at(late).style.font_size = 30;
        f.restyled(late);
        f.tree.at(said).text = "another";
        f.mutated(said, .text);
        try f.expectWhole();
        try expectNoBox(&f, &.{ scroller, inside, said, late });
        f.tree.remove(scroller);
        f.removed(here, scroller);
        try f.expectWhole();
        try expectNoBox(&f, &.{ said, late });
    };
}

test "a box that nobody has laid out has nothing that reaches anywhere, to whichever side it is scrolled and however it is read (GitHub #1642)" {
    for ([_]LayoutStyle{ toTheLeft(), upwards() }) |scrolled| for ([_]bool{ false, true }) |is_moved| {
        var tree: root.box_tree.Tree = .{};
        defer tree.deinit(testing.allocator);
        var plain = test_tree.block();
        plain.transformed = is_moved;
        const page = try tree.add(testing.allocator, .{ .node = .{ .id = 1 }, .node_kind = .element, .kind = .block, .style = &scrolled });
        const around = try tree.add(testing.allocator, .{ .node = .{ .id = 2 }, .node_kind = .element, .kind = .block, .style = &scrolled });
        const inside = try tree.add(testing.allocator, .{ .node = .{ .id = 3 }, .node_kind = .element, .kind = .block, .style = &plain });
        tree.root = page;
        tree.link(page, around);
        tree.link(around, inside);
        for ([_]root.box_tree.Index{ inside, around, page }) |index| {
            const width, const height = fragments.overflow(&tree, index);
            try testing.expectEqual([2]f64{ 0, 0 }, .{ width, height });
        }
    };
}
