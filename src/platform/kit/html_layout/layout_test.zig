//! html_layout's algorithms pinned per case over in-memory trees
//! (test_tree.zig): no browser, no Crane. Text is set in Ahem, which
//! text_metrics measures exactly (every glyph 1 em; ascent 0.8 em, descent
//! 0.2 em), so each expected number is CSS's, not a font's.

const std = @import("std");
const builtin = @import("builtin");
const platform = @import("platform");
const root = @import("root.zig");
const block = @import("block.zig");
const test_tree = @import("test_tree.zig");

const testing = std.testing;
const TestTree = test_tree.TestTree;
const LayoutLength = platform.LayoutLength;
const Rect = platform.Rect;

const Fixture = struct {
    tree: TestTree,
    layout: root.Layout,
    /// What `Late` has to say when it is asked: a node whose style changed, or 0 for nothing.
    late: ?u64 = null,

    fn init() !Fixture {
        return .{ .tree = try TestTree.init(testing.allocator), .layout = .init(testing.allocator) };
    }

    fn deinit(self: *Fixture) void {
        self.layout.deinit();
        self.tree.deinit();
    }

    fn start(self: *Fixture) void {
        self.layout.setSource(self.tree.source());
    }

    /// The node's border box (its client rects' bounding box).
    fn rect(self: *Fixture, node: u64) !Rect {
        const rects = try self.layout.clientRects(TestTree.document, .{ .id = node }, testing.allocator);
        defer testing.allocator.free(rects);
        if (rects.len == 0) return error.NoBox;
        var x0 = rects[0].x;
        var y0 = rects[0].y;
        var x1 = rects[0].x + rects[0].width;
        var y1 = rects[0].y + rects[0].height;
        for (rects[1..]) |r| {
            x0 = @min(x0, r.x);
            y0 = @min(y0, r.y);
            x1 = @max(x1, r.x + r.width);
            y1 = @max(y1, r.y + r.height);
        }
        return .{ .x = x0, .y = y0, .width = x1 - x0, .height = y1 - y0 };
    }

    fn rectCount(self: *Fixture, node: u64) !usize {
        const rects = try self.layout.clientRects(TestTree.document, .{ .id = node }, testing.allocator);
        defer testing.allocator.free(rects);
        return rects.len;
    }

    fn hit(self: *Fixture, x: f64, y: f64) !?u64 {
        const hits = try self.layout.hitTest(TestTree.document, .{ .x = x, .y = y }, .pointer, testing.allocator);
        defer testing.allocator.free(hits);
        if (hits.len == 0) return null;
        return hits[0].id;
    }
};

fn expectRect(expected: Rect, actual: Rect) !void {
    try testing.expectApproxEqAbs(expected.x, actual.x, 0.01);
    try testing.expectApproxEqAbs(expected.y, actual.y, 0.01);
    try testing.expectApproxEqAbs(expected.width, actual.width, 0.01);
    try testing.expectApproxEqAbs(expected.height, actual.height, 0.01);
}

fn withMargins(style: platform.LayoutStyle, m: [4]f64) platform.LayoutStyle {
    var s = style;
    for (0..4) |i| s.margin[i] = LayoutLength.fixed(m[i]);
    return s;
}

fn sized(style: platform.LayoutStyle, width: ?f64, height: ?f64) platform.LayoutStyle {
    var s = style;
    if (width) |w| s.width = LayoutLength.fixed(w);
    if (height) |h| s.height = LayoutLength.fixed(h);
    return s;
}

test "a block's auto width fills its containing block; auto margins centre a sized one (CSS 2 10.3.3)" {
    var f = try Fixture.init();
    defer f.deinit();
    const html = try f.tree.element(TestTree.document.id, "html", test_tree.block());
    const body = try f.tree.element(html, "body", withMargins(test_tree.block(), .{ 8, 8, 8, 8 }));
    const fill = try f.tree.element(body, "div", sized(test_tree.block(), null, 10));
    var centred_style = sized(test_tree.block(), 100, 20);
    centred_style.margin[1] = .{};
    centred_style.margin[3] = .{};
    const centred = try f.tree.element(body, "div", centred_style);
    f.start();
    try expectRect(.{ .x = 0, .y = 0, .width = 800, .height = 46 }, try f.rect(html));
    try expectRect(.{ .x = 8, .y = 8, .width = 784, .height = 30 }, try f.rect(body));
    try expectRect(.{ .x = 8, .y = 8, .width = 784, .height = 10 }, try f.rect(fill));
    try expectRect(.{ .x = 350, .y = 18, .width = 100, .height = 20 }, try f.rect(centred));
}

test "adjoining sibling margins collapse to the larger; a negative one is deducted (CSS 2 8.3.1)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const a = try f.tree.element(body, "div", withMargins(sized(test_tree.block(), null, 10), .{ 0, 0, 20, 0 }));
    const b = try f.tree.element(body, "div", withMargins(sized(test_tree.block(), null, 10), .{ 30, 0, -5, 0 }));
    const c = try f.tree.element(body, "div", withMargins(sized(test_tree.block(), null, 10), .{ 10, 0, 0, 0 }));
    f.start();
    try testing.expectEqual(@as(f64, 0), (try f.rect(a)).y);
    try testing.expectEqual(@as(f64, 40), (try f.rect(b)).y);
    try testing.expectEqual(@as(f64, 55), (try f.rect(c)).y);
}

test "a first child's top margin collapses through its parent's top; the body moves with its h1 (8.3.1)" {
    var f = try Fixture.init();
    defer f.deinit();
    const html = try f.tree.element(TestTree.document.id, "html", test_tree.block());
    const body = try f.tree.element(html, "body", withMargins(test_tree.block(), .{ 8, 8, 8, 8 }));
    const h1 = try f.tree.element(body, "h1", withMargins(sized(test_tree.block(), null, 37), .{ 21.44, 0, 21.44, 0 }));
    f.start();
    try expectRect(.{ .x = 8, .y = 21.44, .width = 784, .height = 37 }, try f.rect(body));
    try expectRect(.{ .x = 8, .y = 21.44, .width = 784, .height = 37 }, try f.rect(h1));
    // The root's margins do not collapse; its height takes the body's
    // collapsed bottom margin.
    try expectRect(.{ .x = 0, .y = 0, .width = 800, .height = 21.44 + 37 + 21.44 }, try f.rect(html));
}

test "a border or padding separates a parent's margin from its child's; an empty box collapses through" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var bordered_style = withMargins(test_tree.block(), .{ 10, 0, 0, 0 });
    bordered_style.border = .{ 1, 0, 0, 0 };
    const bordered = try f.tree.element(body, "div", bordered_style);
    const inner = try f.tree.element(bordered, "div", withMargins(sized(test_tree.block(), null, 10), .{ 20, 0, 0, 0 }));
    const empty = try f.tree.element(body, "div", withMargins(test_tree.block(), .{ 15, 0, 15, 0 }));
    const after = try f.tree.element(body, "div", withMargins(sized(test_tree.block(), null, 10), .{ 5, 0, 0, 0 }));
    f.start();
    try expectRect(.{ .x = 0, .y = 10, .width = 800, .height = 31 }, try f.rect(bordered));
    try testing.expectEqual(@as(f64, 31), (try f.rect(inner)).y);
    // The empty box's margins and the next box's collapse into one 15.
    try testing.expectEqual(@as(f64, 0), (try f.rect(empty)).height);
    try testing.expectEqual(@as(f64, 41 + 15), (try f.rect(after)).y);
}

test "box-sizing, min and max width, and a percentage of a definite height (CSS 2 10.4, 10.5; Sizing 3)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var border_box = sized(test_tree.block(), 100, 50);
    border_box.box_sizing = .border_box;
    border_box.padding = .{ LayoutLength.fixed(5), LayoutLength.fixed(5), LayoutLength.fixed(5), LayoutLength.fixed(5) };
    border_box.border = .{ 2, 2, 2, 2 };
    const a = try f.tree.element(body, "div", border_box);
    var clamped = test_tree.block();
    clamped.max_width = LayoutLength.fixed(300);
    clamped.min_width = LayoutLength.fixed(400);
    const b = try f.tree.element(body, "div", clamped);
    const holder = try f.tree.element(body, "div", sized(test_tree.block(), null, 200));
    var half = test_tree.block();
    half.width = LayoutLength.percentage(50);
    half.height = LayoutLength.percentage(25);
    const c = try f.tree.element(holder, "div", half);
    var auto_parent_child = test_tree.block();
    auto_parent_child.height = LayoutLength.percentage(50);
    const d = try f.tree.element(b, "div", auto_parent_child);
    f.start();
    try expectRect(.{ .x = 0, .y = 0, .width = 100, .height = 50 }, try f.rect(a));
    // Min wins over max (10.4).
    try testing.expectEqual(@as(f64, 400), (try f.rect(b)).width);
    try expectRect(.{ .x = 0, .y = 50, .width = 400, .height = 50 }, try f.rect(c));
    // A percentage of an auto height is auto: no content, 0.
    try testing.expectEqual(@as(f64, 0), (try f.rect(d)).height);
}

test "a point hits what is painted last: the boxes of the blocks, the floats over them, what stands on the lines over both, and a negative layer over its own box alone (CSS 2 Appendix E)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var floats = sized(test_tree.block(), 50, 50);
    floats.float = .left;
    const float = try f.tree.element(body, "div", floats);
    const in_float = try f.tree.element(float, "div", sized(test_tree.block(), 80, 10));
    const beside = try f.tree.element(body, "p", sized(test_tree.block(), 200, 60));
    const on_line = try f.tree.element(beside, "i", sized(test_tree.inlineBlock(), 20, 20));
    var over = sized(test_tree.block(), 200, 60);
    over.margin[0] = LayoutLength.fixed(-50);
    over.position = .relative;
    over.z_index_auto = false;
    const layer = try f.tree.element(body, "div", over);
    var under = sized(test_tree.block(), 10, 10);
    under.position = .absolute;
    under.z_index_auto = false;
    under.z_index = -1;
    const negative = try f.tree.element(layer, "b", under);
    // One that is positioned and no more is no context: what has a `z-index` in it is above the positioned box after it.
    var hangs = sized(test_tree.block(), 100, 10);
    hangs.position = .relative;
    const around = try f.tree.element(body, "div", hangs);
    var hanging = sized(test_tree.block(), 50, 40);
    hanging.position = .absolute;
    hanging.z_index_auto = false;
    hanging.z_index = 1;
    const hung = try f.tree.element(around, "ul", hanging);
    hangs.height = LayoutLength.fixed(60);
    const after = try f.tree.element(body, "div", hangs);
    f.start();
    try testing.expectEqual(@as(?u64, hung), try f.hit(5, 95));
    try testing.expectEqual(@as(?u64, after), try f.hit(75, 95));
    try testing.expectEqual(@as(?u64, in_float), try f.hit(75, 5));
    try testing.expectEqual(@as(?u64, on_line), try f.hit(60, 5));
    try testing.expectEqual(@as(?u64, beside), try f.hit(150, 5));
    try testing.expectEqual(@as(?u64, negative), try f.hit(5, 15));
    try testing.expectEqual(@as(?u64, layer), try f.hit(5, 40));
}

test "an absolutely positioned box in a positioned inline box is placed from where that one begins to where it ends (CSS 2 10.1, point 4)" {
    var holds = test_tree.inlineBox();
    holds.position = .relative;
    var held = sized(test_tree.block(), 4, 4);
    held.position = .absolute;
    var stretched = test_tree.block();
    stretched.position = .absolute;
    stretched.inset = @splat(LayoutLength.fixed(0));
    const Case = struct { before: []const u8, text: []const u8, border: f64 = 0, begin: [2]f64, end: [2]f64 };
    for ([_]Case{
        .{ .before = "XX ", .text = "XXX", .begin = .{ 30, 0 }, .end = .{ 60, 10 } },
        .{ .before = "XX ", .text = "XXX", .border = 1, .begin = .{ 31, 0 }, .end = .{ 61, 10 } },
        .{ .before = "XX ", .text = "XXX XXXXX", .begin = .{ 30, 0 }, .end = .{ 50, 20 } },
        // It ends before it begins.
        .{ .before = "XXXX ", .text = "XXXX XX", .begin = .{ 50, 0 }, .end = .{ 50, 20 } },
    }) |case| {
        errdefer std.debug.print("\"{s}\" \"{s}\"\n", .{ case.before, case.text });
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        const p = try f.tree.element(body, "p", sized(test_tree.block(), 100, 20));
        _ = try f.tree.text(p, case.before);
        holds.border = @splat(case.border);
        const span = try f.tree.element(p, "span", holds);
        _ = try f.tree.text(span, case.text);
        held.inset = .{ LayoutLength.fixed(0), .{}, .{}, LayoutLength.fixed(0) };
        const at_begin = try f.tree.element(span, "b", held);
        held.inset = .{ .{}, LayoutLength.fixed(0), LayoutLength.fixed(0), .{} };
        const at_end = try f.tree.element(span, "b", held);
        const all = try f.tree.element(span, "i", stretched);
        f.start();
        const width = case.end[0] - case.begin[0];
        const height = case.end[1] - case.begin[1];
        try expectRect(.{ .x = case.begin[0], .y = case.begin[1], .width = 4, .height = 4 }, try f.rect(at_begin));
        try expectRect(.{ .x = case.end[0] - 4, .y = case.end[1] - 4, .width = 4, .height = 4 }, try f.rect(at_end));
        try expectRect(.{ .x = case.begin[0], .y = case.begin[1], .width = width, .height = height }, try f.rect(all));
    }
}

test "display: none generates nothing; display: contents gives its children to its parent (Display 4 2.5)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const hidden = try f.tree.element(body, "div", test_tree.none());
    const under_hidden = try f.tree.element(hidden, "div", sized(test_tree.block(), null, 10));
    const contents = try f.tree.element(body, "div", test_tree.contents());
    const child = try f.tree.element(contents, "div", sized(test_tree.block(), null, 10));
    f.start();
    try testing.expectError(error.NoBox, f.rect(hidden));
    try testing.expectError(error.NoBox, f.rect(under_hidden));
    try testing.expectError(error.NoBox, f.rect(contents));
    try expectRect(.{ .x = 0, .y = 0, .width = 800, .height = 10 }, try f.rect(child));
    try testing.expect(!f.layout.isRendered(TestTree.document, .{ .id = hidden }));
}

test "a line ends at a soft hyphen where it has room for a hyphen, which has a rectangle of its own, and at a <wbr> (CSS Text 3 5.3, HTML 4.5.28)" {
    const Rects = []const [4]f64;
    const Case = struct { text: []const u8, after: ?[]const u8 = null, hyphens: platform.LayoutStyle.Hyphens = .manual, wraps: bool = true, width: ?f64 = 40, box: Rects, letters: Rects };
    for ([_]Case{
        .{ .text = "XX\u{AD}XXXX", .box = &.{ .{ 0, 0, 30, 10 }, .{ 0, 10, 40, 10 } }, .letters = &.{ .{ 0, 0, 20, 10 }, .{ 20, 0, 10, 10 }, .{ 0, 10, 40, 10 } } },
        .{ .text = "XX\u{AD}XXXX", .hyphens = .auto, .box = &.{ .{ 0, 0, 30, 10 }, .{ 0, 10, 40, 10 } }, .letters = &.{ .{ 0, 0, 20, 10 }, .{ 20, 0, 10, 10 }, .{ 0, 10, 40, 10 } } },
        .{ .text = "XX\u{AD}XXXX", .hyphens = .none, .box = &.{.{ 0, 0, 60, 10 }}, .letters = &.{.{ 0, 0, 60, 10 }} },
        .{ .text = "XX\u{AD}XXXX", .wraps = false, .box = &.{.{ 0, 0, 60, 10 }}, .letters = &.{.{ 0, 0, 60, 10 }} },
        .{ .text = "XX\u{AD}XX", .box = &.{.{ 0, 0, 40, 10 }}, .letters = &.{.{ 0, 0, 40, 10 }} },
        // As narrow as its longest part with its hyphen.
        .{ .text = "XXX\u{AD}XX", .width = null, .box = &.{ .{ 0, 0, 40, 10 }, .{ 0, 10, 20, 10 } }, .letters = &.{ .{ 0, 0, 30, 10 }, .{ 30, 0, 10, 10 }, .{ 0, 10, 20, 10 } } },
        // There is no room for the hyphen, and no better place.
        .{ .text = "XXXX\u{AD}X", .box = &.{ .{ 0, 0, 50, 10 }, .{ 0, 10, 10, 10 } }, .letters = &.{ .{ 0, 0, 40, 10 }, .{ 40, 0, 10, 10 }, .{ 0, 10, 10, 10 } } },
        .{ .text = "XXX", .after = "XX", .box = &.{ .{ 0, 0, 30, 10 }, .{ 0, 10, 20, 10 } }, .letters = &.{.{ 0, 0, 30, 10 }} },
        .{ .text = "XXX", .after = "XX", .wraps = false, .box = &.{ .{ 0, 0, 30, 10 }, .{ 0, 10, 20, 10 } }, .letters = &.{.{ 0, 0, 30, 10 }} },
    }) |case| {
        errdefer std.debug.print("\"{s}\" {t}\n", .{ case.text, case.hyphens });
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        var outer = sized(test_tree.block(), case.width, null);
        if (case.width == null) outer.width = .{ .kind = .min_content };
        outer.hyphens = case.hyphens;
        if (!case.wraps) outer.text_wrap_mode = .nowrap;
        const p = try f.tree.element(body, "p", outer);
        var inner = test_tree.inlineBox();
        inner.hyphens = outer.hyphens;
        inner.text_wrap_mode = outer.text_wrap_mode;
        const span = try f.tree.element(p, "span", inner);
        const text = try f.tree.text(span, case.text);
        if (case.after) |after| {
            _ = try f.tree.element(span, "wbr", inner);
            _ = try f.tree.text(span, after);
        }
        f.start();
        for ([_]u64{ span, text }, [_]Rects{ case.box, case.letters }) |node, expected| {
            const rects = try f.layout.clientRects(TestTree.document, .{ .id = node }, testing.allocator);
            defer testing.allocator.free(rects);
            try testing.expectEqual(expected.len, rects.len);
            for (expected, rects) |want, rect| try expectRect(.{ .x = want[0], .y = want[1], .width = want[2], .height = want[3] }, rect);
        }
    }
}

test "text wraps at spaces into line boxes of the font's height; an inline box has a rect per line (CSS 2 10.8, CSS Text 3 5)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const p = try f.tree.element(body, "p", sized(test_tree.block(), 100, null));
    _ = try f.tree.text(p, "  XXXX  XXXX XXXX ");
    const span = try f.tree.element(p, "span", test_tree.inlineBox());
    _ = try f.tree.text(span, "XX XXXXXX");
    f.start();
    // Ahem 10px: "XXXX XXXX" is 90px wide; the next word starts a line.
    // Lines: "XXXX XXXX" / "XXXX XX" / "XXXXXX": 3 lines of 10px.
    try expectRect(.{ .x = 0, .y = 0, .width = 100, .height = 30 }, try f.rect(p));
    try testing.expectEqual(@as(usize, 2), try f.rectCount(span));
    const rects = try f.layout.clientRects(TestTree.document, .{ .id = span }, testing.allocator);
    defer testing.allocator.free(rects);
    try expectRect(.{ .x = 50, .y = 10, .width = 20, .height = 10 }, rects[0]);
    try expectRect(.{ .x = 0, .y = 20, .width = 60, .height = 10 }, rects[1]);
}

test "an inline box whose decoration is cloned has its edges on each of its lines, which have room for them (CSS Fragmentation 3 5.4)" {
    const Rects = []const [4]f64;
    const Case = struct { what: []const u8, text: []const u8, width: ?f64 = 100, rtl: bool = false, clones: bool = true, inner: ?[]const u8 = null, outer_rects: Rects, inner_rects: Rects = &.{} };
    for ([_]Case{
        .{ .what = "sliced", .text = "XXX XXXXX XX", .clones = false, .outer_rects = &.{ .{ 0, 0, 95, 10 }, .{ 0, 10, 30, 10 } } },
        .{ .what = "cloned", .text = "XXX XXXXX XX", .outer_rects = &.{ .{ 0, 0, 45, 10 }, .{ 0, 10, 95, 10 } } },
        .{ .what = "from right to left", .text = "XXX XXXXX XX", .rtl = true, .outer_rects = &.{ .{ 55, 0, 45, 10 }, .{ 5, 10, 95, 10 } } },
        .{ .what = "as narrow as its longest word with them", .text = "XXX XXXX", .width = null, .outer_rects = &.{ .{ 0, 0, 45, 10 }, .{ 0, 10, 55, 10 } } },
        .{ .what = "one in the other", .text = "XXX ", .inner = "XXXX XXX", .outer_rects = &.{ .{ 0, 0, 45, 10 }, .{ 0, 10, 70, 10 }, .{ 0, 20, 60, 10 } }, .inner_rects = &.{ .{ 5, 10, 55, 10 }, .{ 5, 20, 45, 10 } } },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case.what});
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        var outer = sized(test_tree.block(), case.width, null);
        if (case.width == null) outer.width = .{ .kind = .min_content };
        if (case.rtl) outer.direction = .rtl;
        const p = try f.tree.element(body, "p", outer);
        var style = test_tree.inlineBox();
        style.direction = outer.direction;
        style.frames_each_piece = case.clones;
        style.padding = .{ .{}, LayoutLength.fixed(10), .{}, LayoutLength.fixed(5) };
        const span = try f.tree.element(p, "span", style);
        _ = try f.tree.text(span, case.text);
        var nodes = [2]u64{ span, span };
        if (case.inner) |inner| {
            nodes[1] = try f.tree.element(span, "b", style);
            _ = try f.tree.text(nodes[1], inner);
        }
        f.start();
        for (nodes, [2]Rects{ case.outer_rects, if (case.inner == null) case.outer_rects else case.inner_rects }) |node, expected| {
            const rects = try f.layout.clientRects(TestTree.document, .{ .id = node }, testing.allocator);
            defer testing.allocator.free(rects);
            try testing.expectEqual(expected.len, rects.len);
            for (expected, rects) |want, rect| try expectRect(.{ .x = want[0], .y = want[1], .width = want[2], .height = want[3] }, rect);
        }
    }
}

test "a <br> has a zero-width fragment where its line's content ends, as tall as its font's content area (CSS 2 10.8; Blink's LayoutBR)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const p = try f.tree.element(body, "p", sized(test_tree.block(), 100, null));
    _ = try f.tree.text(p, "XXX ");
    const br = try f.tree.element(p, "br", test_tree.inlineBox());
    _ = try f.tree.text(p, "X");
    const empty_br = try f.tree.element(p, "br", test_tree.inlineBox());
    const last_br = try f.tree.element(p, "br", test_tree.inlineBox());
    f.start();
    // "XXX" then the break: the trailing space hangs, so the <br> sits at
    // 30; the second line's <br> after "X" at 10; the third line holds
    // only a <br>, at its start.
    try expectRect(.{ .x = 30, .y = 0, .width = 0, .height = 10 }, try f.rect(br));
    try expectRect(.{ .x = 10, .y = 10, .width = 0, .height = 10 }, try f.rect(empty_br));
    try expectRect(.{ .x = 0, .y = 20, .width = 0, .height = 10 }, try f.rect(last_br));
    try testing.expectEqual(@as(f64, 30), (try f.rect(p)).height);
}

test "a block container with block and inline children wraps the inline runs in anonymous blocks (CSS 2 9.2.1.1)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const div = try f.tree.element(body, "div", test_tree.block());
    _ = try f.tree.text(div, "XX");
    const inner = try f.tree.element(div, "div", sized(test_tree.block(), null, 5));
    _ = try f.tree.text(div, "\n  ");
    const after = try f.tree.element(div, "span", test_tree.inlineBox());
    _ = try f.tree.text(after, "Y");
    f.start();
    try testing.expectEqual(@as(f64, 10), (try f.rect(inner)).y);
    try expectRect(.{ .x = 0, .y = 15, .width = 10, .height = 10 }, try f.rect(after));
    try testing.expectEqual(@as(f64, 25), (try f.rect(div)).height);
}

test "a list item with nothing on its line but its marker is as wide as the indent and what floats in it (CSS Text 3 8.1, CSS Lists 3 3)" {
    // How wide the floats are, whether something is positioned, and how wide the item is where its container is as wide as its contents, at the most and at the least: as
    // Chrome 160, Firefox 162 and Safari 27.3 have it. (An item with nothing in it at all has the indent in Chrome alone.)
    const cases = [_]struct { floats: []const f64, positioned: bool = false, most: f64, least: f64 }{
        .{ .floats = &.{0}, .most = 20, .least = 20 },
        .{ .floats = &.{10}, .most = 30, .least = 20 },
        .{ .floats = &.{ 10, 10 }, .most = 40, .least = 20 },
        .{ .floats = &.{30}, .most = 50, .least = 30 },
        .{ .floats = &.{}, .positioned = true, .most = 20, .least = 20 },
        .{ .floats = &.{}, .most = 0, .least = 0 },
    };
    for (cases) |case| for ([_]platform.LayoutLength.Kind{ .max_content, .min_content }) |kind| {
        var f = try Fixture.init();
        defer f.deinit();
        const tree = &f.tree;
        _, const body = try test_tree.page(tree);
        var around = test_tree.block();
        around.width = .{ .kind = kind };
        const list = try tree.element(body, "div", around);
        var item = test_tree.block();
        item.display.list_item = true;
        item.list_style_none = false;
        item.list_style_position = .outside;
        item.text_indent = LayoutLength.fixed(20);
        const li = try tree.element(list, "div", item);
        for (case.floats) |width| {
            var float = test_tree.block();
            float.float = .left;
            float.width = LayoutLength.fixed(width);
            _ = try tree.element(li, "div", float);
        }
        if (case.positioned) {
            var absolute = test_tree.block();
            absolute.position = .absolute;
            _ = try tree.element(li, "div", absolute);
        }
        f.start();
        try testing.expectEqual(if (kind == .max_content) case.most else case.least, (try f.rect(li)).width);
    };
}

test "text-align and text-indent place a line; line-height sets its height around the baseline" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var centred = sized(test_tree.block(), 100, null);
    centred.text_align = .center;
    centred.line_height = .{ .kind = .length, .value = 30 };
    const p = try f.tree.element(body, "p", centred);
    const span = try f.tree.element(p, "span", test_tree.inlineBox());
    _ = try f.tree.text(span, "XX");
    var indented = sized(test_tree.block(), 100, null);
    indented.text_indent = LayoutLength.fixed(15);
    const q = try f.tree.element(body, "p", indented);
    const span2 = try f.tree.element(q, "span", test_tree.inlineBox());
    _ = try f.tree.text(span2, "X");
    f.start();
    try testing.expectEqual(@as(f64, 30), (try f.rect(p)).height);
    // Half-leading 10 above the 8/2 ascent and descent.
    try expectRect(.{ .x = 40, .y = 10, .width = 20, .height = 10 }, try f.rect(span));
    try testing.expectEqual(@as(f64, 15), (try f.rect(span2)).x);
}

test "an indent is of the first line of a block, not of one after a block in it, and is in a width from its text (CSS Text 3 8.1; GitHub #1091)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var around = test_tree.block();
    around.text_indent = LayoutLength.fixed(15);
    const div = try f.tree.element(body, "div", around);
    const first = try f.tree.element(div, "span", test_tree.inlineBox());
    _ = try f.tree.text(first, "X");
    _ = try f.tree.element(div, "p", sized(test_tree.block(), 10, 10));
    const after = try f.tree.element(div, "span", test_tree.inlineBox());
    _ = try f.tree.text(after, "X");
    var float = around;
    float.float = .left;
    const wide = try f.tree.element(body, "div", float);
    _ = try f.tree.text(wide, "XX X");
    float.text_indent = LayoutLength.fixed(-35);
    const narrow = try f.tree.element(body, "div", float);
    _ = try f.tree.text(narrow, "XX X");
    f.start();
    try testing.expectEqual(@as(f64, 15), (try f.rect(first)).x);
    try testing.expectEqual(@as(f64, 0), (try f.rect(after)).x);
    try testing.expectEqual(@as(f64, 55), (try f.rect(wide)).width);
    // What is still to be seen of its last word (Firefox 162 and Safari 27.3; Chrome 160 has all of that word, 10).
    try testing.expectEqual(@as(f64, 5), (try f.rect(narrow)).width);
}

test "an inline-block shrinks to fit and sits on the baseline; an image takes its natural size (CSS 2 10.3.9, 10.8.1)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const p = try f.tree.element(body, "p", test_tree.block());
    _ = try f.tree.text(p, "X");
    const ib = try f.tree.element(p, "span", test_tree.inlineBlock());
    _ = try f.tree.text(ib, "XXX XX");
    const img = try f.tree.element(p, "img", test_tree.inlineBox());
    f.tree.setNatural(img, .{ .has_width = true, .has_height = true, .width = 40, .height = 30 });
    f.start();
    // The line: the image's bottom on the baseline makes 30 above it; the
    // strut's descent 2 below.
    try testing.expectEqual(@as(f64, 32), (try f.rect(p)).height);
    try expectRect(.{ .x = 10, .y = 22, .width = 60, .height = 10 }, try f.rect(ib));
    try expectRect(.{ .x = 70, .y = 0, .width = 40, .height = 30 }, try f.rect(img));
}

test "a point hits the topmost box: a child over its parent, a positioned box over the flow, the root elsewhere" {
    var f = try Fixture.init();
    defer f.deinit();
    const html, const body = try test_tree.page(&f.tree);
    const div = try f.tree.element(body, "div", sized(test_tree.block(), null, 50));
    const child = try f.tree.element(div, "div", sized(test_tree.block(), 20, 20));
    var over = sized(test_tree.block(), 30, 30);
    over.position = .absolute;
    over.inset = .{ LayoutLength.fixed(0), .{}, .{}, LayoutLength.fixed(10) };
    const positioned = try f.tree.element(body, "div", over);
    var hidden = sized(test_tree.block(), 10, 10);
    hidden.visibility = .hidden;
    const invisible = try f.tree.element(div, "div", hidden);
    f.start();
    try testing.expectEqual(@as(?u64, positioned), try f.hit(15, 5));
    try testing.expectEqual(@as(?u64, child), try f.hit(5, 5));
    try testing.expectEqual(@as(?u64, div), try f.hit(60, 40));
    try testing.expectEqual(@as(?u64, div), try f.hit(5, 25));
    _ = invisible;
    try testing.expectEqual(@as(?u64, html), try f.hit(5, 300));
    try testing.expectEqual(@as(?u64, null), try f.hit(-1, 5));
    const all = try f.layout.hitTest(TestTree.document, .{ .x = 5, .y = 5 }, .pointer, testing.allocator);
    defer testing.allocator.free(all);
    try testing.expectEqual(@as(usize, 4), all.len);
    try testing.expectEqual(child, all[0].id);
    try testing.expectEqual(div, all[1].id);
    try testing.expectEqual(body, all[2].id);
    try testing.expectEqual(html, all[3].id);
}

test "offset metrics are relative to the offsetParent's padding edge; a static body's from the root (CSSOM View 7)" {
    var f = try Fixture.init();
    defer f.deinit();
    const html = try f.tree.element(TestTree.document.id, "html", test_tree.block());
    const body = try f.tree.element(html, "body", withMargins(test_tree.block(), .{ 8, 8, 8, 8 }));
    var rel = withMargins(test_tree.block(), .{ 10, 0, 0, 10 });
    rel.position = .relative;
    rel.border = .{ 3, 3, 3, 3 };
    const outer = try f.tree.element(body, "div", rel);
    const inner = try f.tree.element(outer, "div", withMargins(sized(test_tree.block(), 50, 20), .{ 5, 0, 0, 5 }));
    f.start();
    const outer_box = f.layout.layoutBox(TestTree.document, .{ .id = outer }).?;
    try testing.expectEqual(body, outer_box.offset_parent.id);
    // The body's 8 and the div's 10 collapse: both at y 10.
    try testing.expectEqual(@as(f64, 18), outer_box.offset.x);
    try testing.expectEqual(@as(f64, 10), outer_box.offset.y);
    const inner_box = f.layout.layoutBox(TestTree.document, .{ .id = inner }).?;
    try testing.expectEqual(outer, inner_box.offset_parent.id);
    try testing.expectEqual(@as(f64, 5), inner_box.offset.x);
    try testing.expectEqual(@as(f64, 5), inner_box.offset.y);
    try testing.expectEqual(@as(f64, 50), inner_box.client.width);
    const body_box = f.layout.layoutBox(TestTree.document, .{ .id = body }).?;
    try testing.expectEqual(@as(u64, 0), body_box.offset_parent.id);
    try testing.expectEqual(@as(f64, 0), body_box.offset.y);
    // The root's client size is the viewport's (CSSOM View 6, no quirks).
    const html_box = f.layout.layoutBox(TestTree.document, .{ .id = html }).?;
    try testing.expectEqual(@as(f64, 600), html_box.client.height);
}

/// A source that says what moved when its revision is asked for, and until then only that it
/// has to be asked (`pulledInputs`): Crane, of an animation and of what the pointer designates.
const Late = struct {
    fn source(f: *Fixture) platform.LayoutSource {
        var late = f.tree.source();
        late.revision = revision;
        late.pulledInputs = pulledInputs;
        return late;
    }

    fn of(context: ?*anyopaque) *Fixture {
        const tree: *TestTree = @ptrCast(@alignCast(context.?));
        return @fieldParentPtr("tree", tree);
    }

    fn revision(context: ?*anyopaque, document: platform.LayoutNode, out: *platform.LayoutRevision) callconv(.c) void {
        const f = of(context);
        out.* = .{ .tree = f.tree.revision_value, .document = f.tree.document_revision };
        const node = f.late orelse return;
        f.late = null;
        if (node != 0) _ = f.layout.invalidate(document, .{ .id = node }, .style, .none);
    }

    fn pulledInputs(context: ?*anyopaque, _: platform.LayoutNode) callconv(.c) u64 {
        return @intFromBool(of(context).late != null);
    }
};

test "the layout is not said to be current where the question brings the report that it is not" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const div = try f.tree.element(body, "div", sized(test_tree.block(), null, 10));
    f.layout.setSource(Late.source(&f));
    try testing.expectEqual(@as(f64, 10), (try f.rect(div)).height);
    const first = f.layout.currentNumber(TestTree.document);
    try testing.expect(first != 0);
    // Asked, and nothing had changed.
    f.late = 0;
    try testing.expectEqual(first, f.layout.currentNumber(TestTree.document));
    f.tree.at(div).style.height = LayoutLength.fixed(20);
    f.late = div;
    const passes = f.layout.passes;
    for (0..2) |_| try testing.expectEqual(@as(u32, 0), f.layout.currentNumber(TestTree.document));
    try testing.expectEqual(passes, f.layout.passes);
    try testing.expectEqual(@as(f64, 20), (try f.rect(div)).height);
    const second = f.layout.currentNumber(TestTree.document);
    try testing.expect(second != 0 and second != first);
}

test "a read lays out again only when the source's revision moved; discardLayout forgets the document" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const div = try f.tree.element(body, "div", sized(test_tree.block(), null, 10));
    f.start();
    try testing.expectEqual(@as(f64, 10), (try f.rect(div)).height);
    f.tree.at(div).style.height = LayoutLength.fixed(20);
    // Not touched: the old layout answers.
    try testing.expectEqual(@as(f64, 10), (try f.rect(div)).height);
    f.tree.touch();
    try testing.expectEqual(@as(f64, 20), (try f.rect(div)).height);
    // A change no revision sees, reported: laid out again.
    f.tree.at(div).style.height = LayoutLength.fixed(30);
    _ = f.layout.invalidate(TestTree.document, .{ .id = div }, .style, .none);
    try testing.expectEqual(@as(f64, 30), (try f.rect(div)).height);
    f.layout.discard(TestTree.document);
    try testing.expectEqual(@as(u32, 0), f.layout.documents.count());
    try testing.expectEqual(@as(f64, 30), (try f.rect(div)).height);
    // No source: no layout at all.
    var bare: root.Layout = .init(testing.allocator);
    defer bare.deinit();
    try testing.expectEqual(@as(?platform.BoxMetrics, null), bare.layoutBox(TestTree.document, .{ .id = div }));
}

test "with a rest of 0 release gives back all boxes, and keeps how far what is in a document is scrolled" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const box = try f.tree.element(body, "div", scrolling: {
        var style = sized(test_tree.block(), 100, 40);
        style.overflow_y = .auto;
        break :scrolling style;
    });
    const line = try f.tree.element(box, "p", sized(test_tree.block(), null, 300));
    _ = try f.tree.text(line, "a line of text");
    const last = try f.tree.element(body, "div", sized(test_tree.block(), 30, 5000));
    // Nothing is laid out yet, and nothing goes.
    f.start();
    try testing.expectEqual(null, f.layout.release(0, 0));
    f.layout.setScrollPosition(TestTree.document, .{ .id = box }, .{ .x = 0, .y = 25 }, .instant);
    f.layout.setScrollPosition(TestTree.document, TestTree.document, .{ .x = 0, .y = 10 }, .instant);
    const places: [2]platform.Rect = .{ try f.rect(line), try f.rect(last) };
    try testing.expectEqual(@as(f64, -35), places[0].y);
    for (0..2) |_| {
        const number = f.layout.currentNumber(TestTree.document);
        const passes = f.layout.passes;
        try testing.expect(number != 0);
        try testing.expectEqual(null, f.layout.release(0, 0));
        const doc = f.layout.documents.get(TestTree.document.id).?;
        try testing.expectEqual(0, doc.tree.boxes.capacity + doc.tree.fragments.capacity + doc.tree.by_node.capacity() + doc.tree.styles.set.capacity());
        try testing.expectEqual(0, doc.reports.capacity + doc.scratch.queryCapacity() + doc.contexts.levels.capacity);
        // Whoever keeps what it read finds no layout, not another one; how far something is scrolled asks for none.
        try testing.expectEqual(0, f.layout.currentNumber(TestTree.document));
        try testing.expectEqual(@as(f64, 10), f.layout.scrollPosition(TestTree.document, TestTree.document).y);
        try testing.expectEqual(passes, f.layout.passes);
        // Twice is as once, and a change meanwhile is kept for nobody's boxes.
        try testing.expectEqual(null, f.layout.release(0, 0));
        f.tree.at(last).style.width = LayoutLength.fixed(31);
        try testing.expect(f.layout.invalidate(TestTree.document, .{ .id = last }, .style, .none));
        try testing.expectEqual(0, doc.reports.capacity);
        try testing.expectEqual(@as(f64, 31), (try f.rect(last)).width);
        f.tree.at(last).style.width = LayoutLength.fixed(30);
        _ = f.layout.invalidate(TestTree.document, .{ .id = last }, .style, .none);
        try testing.expectEqual(places, [2]platform.Rect{ try f.rect(line), try f.rect(last) });
        try testing.expectEqual(@as(f64, 25), f.layout.scrollPosition(TestTree.document, .{ .id = box }).y);
        try testing.expectEqual(passes + 2, f.layout.passes);
        try testing.expect(f.layout.currentNumber(TestTree.document) != number);
    }
}

test "release gives back the boxes of a document that nobody has asked about for as long as it says" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const div = try f.tree.element(body, "div", sized(test_tree.block(), 30, 10));
    f.start();
    // No layout, no rest; and what was asked before the first call counts from there.
    try testing.expectEqual(null, f.layout.release(100, 30));
    _ = try f.rect(div);
    try testing.expectEqual(30, f.layout.release(200, 30));
    try testing.expectEqual(20, f.layout.release(210, 30));
    // Each question begins the rest anew, from the call behind it.
    _ = try f.rect(div);
    try testing.expectEqual(30, f.layout.release(229, 30));
    try testing.expectEqual(1, f.layout.release(258, 30));
    try testing.expectEqual(1, f.layout.passes);
    // What the page changes is no question.
    _ = f.layout.invalidate(TestTree.document, .{ .id = div }, .style, .none);
    try testing.expectEqual(null, f.layout.release(259, 30));
    try testing.expectEqual(0, f.layout.documents.get(TestTree.document.id).?.tree.boxes.capacity);
    try testing.expectEqual(null, f.layout.release(300, 30));
    // The next question makes them again.
    try testing.expectEqual(@as(f64, 30), (try f.rect(div)).width);
    try testing.expectEqual(2, f.layout.passes);
    try testing.expectEqual(30, f.layout.release(300, 30));
}

test "replaced elements and form controls: HTML's defaults where nothing sizes them (HTML 15.4, 15.5)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const iframe = try f.tree.element(body, "iframe", test_tree.inlineBox());
    const canvas = try f.tree.element(body, "canvas", test_tree.inlineBox());
    try f.tree.setAttribute(canvas, "width", "64");
    // The browser's sheet gives it an appearance; without one it is a box as any.
    var ticked = test_tree.inlineBox();
    ticked.appearance_none = false;
    const checkbox = try f.tree.element(body, "input", ticked);
    try f.tree.setAttribute(checkbox, "type", "checkbox");
    const plain = try f.tree.element(body, "input", test_tree.inlineBox());
    try f.tree.setAttribute(plain, "type", "checkbox");
    f.start();
    try expectRect(.{ .x = 0, .y = 0, .width = 300, .height = 150 }, try f.rect(iframe));
    try testing.expectEqual(@as(f64, 64), (try f.rect(canvas)).width);
    try testing.expectEqual(@as(f64, 150), (try f.rect(canvas)).height);
    try testing.expectEqual(@as(f64, 13), (try f.rect(checkbox)).width);
    try testing.expectEqual(@as(f64, 0), (try f.rect(plain)).width);
}

test "::before and ::after generate boxes of their content's text" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const p = try f.tree.element(body, "p", test_tree.block());
    _ = try f.tree.pseudo(p, .before, "AB", test_tree.inlineBox());
    const span = try f.tree.element(p, "span", test_tree.inlineBox());
    _ = try f.tree.text(span, "C");
    f.start();
    try expectRect(.{ .x = 20, .y = 0, .width = 10, .height = 10 }, try f.rect(span));
}

test "over-constrained margins give way by the containing block's direction, not the box's own (CSS 2 10.3.3)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var rtl_box = sized(test_tree.block(), 100, 10);
    rtl_box.direction = .rtl;
    const own_rtl = try f.tree.element(body, "div", rtl_box);
    var rtl_parent = test_tree.block();
    rtl_parent.direction = .rtl;
    const parent = try f.tree.element(body, "div", rtl_parent);
    const in_rtl = try f.tree.element(parent, "div", sized(test_tree.block(), 100, 10));
    f.start();
    // Its own rtl moves nothing: the body is ltr, so margin-right gives.
    try testing.expectEqual(@as(f64, 0), (try f.rect(own_rtl)).x);
    try testing.expectEqual(@as(f64, 700), (try f.rect(in_rtl)).x);
}

test "aspect-ratio gives an auto width from a definite height, and an auto height from the width (CSS Sizing 4)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var from_height = sized(test_tree.block(), null, 50);
    from_height.aspect_ratio = 2;
    from_height.aspect_ratio_auto = false;
    const a = try f.tree.element(body, "div", from_height);
    var from_width = sized(test_tree.block(), 120, null);
    from_width.aspect_ratio = 3;
    from_width.aspect_ratio_auto = false;
    const b = try f.tree.element(body, "div", from_width);
    f.start();
    try expectRect(.{ .x = 0, .y = 0, .width = 100, .height = 50 }, try f.rect(a));
    try expectRect(.{ .x = 0, .y = 50, .width = 120, .height = 40 }, try f.rect(b));
}

fn floated(style: platform.LayoutStyle, side: platform.LayoutStyle.Float) platform.LayoutStyle {
    var s = style;
    s.float = side;
    return s;
}

test "floats sit side by side, the next below when it does not fit; a formatting context root's height contains them (CSS 2 9.5.1, 10.6.7)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var root_style = sized(test_tree.block(), 100, null);
    root_style.display = .{ .outer = .block, .inner = .flow_root };
    const container = try f.tree.element(body, "div", root_style);
    var half = floated(sized(test_tree.block(), null, 10), .left);
    half.width = LayoutLength.percentage(50);
    const a = try f.tree.element(container, "div", half);
    const b = try f.tree.element(container, "div", half);
    const c = try f.tree.element(container, "div", floated(sized(test_tree.block(), 60, 20), .left));
    const r = try f.tree.element(container, "div", floated(sized(test_tree.block(), 30, 5), .right));
    f.start();
    try expectRect(.{ .x = 0, .y = 0, .width = 50, .height = 10 }, try f.rect(a));
    try expectRect(.{ .x = 50, .y = 0, .width = 50, .height = 10 }, try f.rect(b));
    try expectRect(.{ .x = 0, .y = 10, .width = 60, .height = 20 }, try f.rect(c));
    // The right float is no higher than the float before it.
    try expectRect(.{ .x = 70, .y = 10, .width = 30, .height = 5 }, try f.rect(r));
    try testing.expectEqual(@as(f64, 30), (try f.rect(container)).height);
}

test "lines beside a float are shortened; clear moves a block below it (CSS 2 9.5, 9.5.2)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const p = try f.tree.element(body, "p", sized(test_tree.block(), 100, null));
    const fl = try f.tree.element(p, "span", floated(sized(test_tree.block(), 40, 25), .left));
    const span = try f.tree.element(p, "span", test_tree.inlineBox());
    _ = try f.tree.text(span, "XX XX XX");
    var clearing = sized(test_tree.block(), null, 5);
    clearing.clear = .left;
    const after = try f.tree.element(body, "div", clearing);
    f.start();
    try expectRect(.{ .x = 0, .y = 0, .width = 40, .height = 25 }, try f.rect(fl));
    // 60px beside the float: "XX XX" (50) fits, "XX" wraps; three lines of
    // 10 are all beside it.
    const rects = try f.layout.clientRects(TestTree.document, .{ .id = span }, testing.allocator);
    defer testing.allocator.free(rects);
    try testing.expectEqual(@as(usize, 2), rects.len);
    try testing.expectEqual(@as(f64, 40), rects[0].x);
    try testing.expectEqual(@as(f64, 40), rects[1].x);
    try testing.expectEqual(@as(f64, 25), (try f.rect(after)).y);
}

test "a float with no height or no width is beside no line (CSS 2 9.5)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const p = try f.tree.element(body, "p", sized(test_tree.block(), 200, null));
    _ = try f.tree.element(p, "span", floated(sized(test_tree.block(), 50, 5), .left));
    // Below the first and within the line's height. "A line box is next to a
    // float when there exists a vertical position that" is, of others, "below
    // the top margin edge of the float, and above the bottom margin edge of the
    // float. Note: this means that floats with zero outer height or negative
    // outer height do not move line boxes."
    var flat = floated(sized(test_tree.block(), 80, 0), .left);
    flat.clear = .left;
    const second = try f.tree.element(p, "span", flat);
    const span = try f.tree.element(p, "span", test_tree.inlineBox());
    _ = try f.tree.text(span, "XX");
    // One with no width, 60 px in: it has no area to be beside.
    const q = try f.tree.element(body, "p", sized(test_tree.block(), 200, null));
    const inner = try f.tree.element(q, "div", withMargins(sized(test_tree.block(), null, 0), .{ 0, 0, 0, 60 }));
    _ = try f.tree.element(inner, "span", floated(sized(test_tree.block(), 0, 40), .left));
    const beside = try f.tree.element(q, "div", test_tree.block());
    const other = try f.tree.element(beside, "span", test_tree.inlineBox());
    _ = try f.tree.text(other, "XX");
    f.start();
    try expectRect(.{ .x = 0, .y = 5, .width = 80, .height = 0 }, try f.rect(second));
    try testing.expectEqual(@as(f64, 50), (try f.rect(span)).x);
    try testing.expectEqual(@as(f64, 0), (try f.rect(other)).x);
}

/// CSS 2 9.5.1 and 9.5.2 as they read, asked of every float there is: what
/// `block.FloatContext` answers with less.
const EveryFloat = struct {
    items: std.ArrayList(Float) = .empty,

    const Side = block.FloatContext.Side;
    const Float = struct {
        side: Side,
        x0: f64,
        x1: f64,
        y0: f64,
        y1: f64,

        /// One with none is beside nothing.
        fn hasArea(f: Float) bool {
            return f.x0 < f.x1 and f.y0 < f.y1;
        }
    };

    fn band(self: *const EveryFloat, y0: f64, y1: f64, left_edge: f64, right_edge: f64) [2]f64 {
        var l = left_edge;
        var r = right_edge;
        for (self.items.items) |f| {
            // No position is within both, but for a rounding.
            if (!f.hasArea() or @max(y0, f.y0) >= @min(y1, f.y1) - 0.001) continue;
            switch (f.side) {
                .left => l = @max(l, f.x1),
                .right => r = @min(r, f.x0),
            }
        }
        return .{ l, r };
    }

    fn place(self: *EveryFloat, side: Side, w: f64, h: f64, y_min: f64, left_edge: f64, right_edge: f64) ![2]f64 {
        // Rule 5: no higher than the top of any float before it.
        var first = y_min;
        for (self.items.items) |f| first = @max(first, f.y0);
        // Rules 7 and 8: as high as it has the room, which is more only below
        // the bottom of a float; below them all when it never has.
        var best: ?f64 = if (self.fits(first, w, h, left_edge, right_edge)) first else null;
        var below = first;
        for (self.items.items) |f| if (f.hasArea() and f.y1 > first) {
            below = @max(below, f.y1);
            if (best != null and best.? <= f.y1) continue;
            if (self.fits(f.y1, w, h, left_edge, right_edge)) best = f.y1;
        };
        const y = best orelse below;
        // Rule 9: as far to its side as it goes.
        const l, const r = self.band(y, y + @max(h, 0.01), left_edge, right_edge);
        const x = if (side == .left) l else r - w;
        try self.items.append(testing.allocator, .{ .side = side, .x0 = x, .x1 = x + w, .y0 = y, .y1 = y + h });
        return .{ x, y };
    }

    fn fits(self: *const EveryFloat, y: f64, w: f64, h: f64, left_edge: f64, right_edge: f64) bool {
        const l, const r = self.band(y, y + @max(h, 0.01), left_edge, right_edge);
        // (Nowhere is there more room than where no float is.)
        return r - l >= w - 0.001 or (l <= left_edge and r >= right_edge);
    }

    fn clearance(self: *const EveryFloat, clear: platform.LayoutStyle.Clear) ?f64 {
        var y: ?f64 = null;
        for (self.items.items) |f| switch (clear) {
            .none => return null,
            .left, .right => if ((f.side == .left) == (clear == .left)) {
                y = @max(y orelse f.y1, f.y1);
            },
            .both => y = @max(y orelse f.y1, f.y1),
        };
        return y;
    }
};

/// Positions that are one but for their last digits: of two floats that end at one place by two sums, either is the lowest.
fn expectSamePlaces(expected: []const ?f64, actual: []const ?f64) !void {
    for (expected, actual) |e, a| {
        if (e == null and a == null) continue;
        if (e != null and a != null and @abs(e.? - a.?) < 0.002) continue;
        std.debug.print("{any} expected, not {any}\n", .{ expected, actual });
        return error.TestExpectedEqual;
    }
}

test "a formatting context's floats answer what a reading of every one of them does (CSS 2 9.5)" {
    for (0..300) |round| {
        var prng: std.Random.DefaultPrng = .init(round);
        const random = prng.random();
        var every: EveryFloat = .{};
        defer every.items.deinit(testing.allocator);
        var floats: block.FloatContext = .{};
        defer floats.deinit(testing.allocator);
        // Every other round's lengths have no exact sums.
        const unit: f64 = if (round % 2 == 0) 5 else 4.7;
        var cursor: f64 = 0;
        for (0..48) |_| {
            const step = struct {
                fn length(r: std.Random, u: f64, least: i32, most: i32) f64 {
                    return u * @as(f64, @floatFromInt(r.intRangeAtMost(i32, least, most)));
                }
            }.length;
            if (random.boolean()) cursor += step(random, unit, 0, 6);
            // The blocks between them are in from the container's edges.
            const l = step(random, unit, 0, 4);
            const r = 200 - step(random, unit, 0, 4);
            const side: block.FloatContext.Side = if (random.uintLessThan(u8, 3) == 0) .right else .left;
            const w = step(random, unit, if (random.uintLessThan(u8, 8) == 0) -2 else 0, if (random.uintLessThan(u8, 8) == 0) 60 else 16);
            const h = step(random, unit, if (random.uintLessThan(u8, 8) == 0) -2 else 1, if (random.uintLessThan(u8, 8) == 0) 60 else 8);
            // At times met higher than the last, as the first in a block that
            // is beside others.
            const met = @max(0, cursor - step(random, unit, 0, 3));
            const expected = try every.place(side, w, h, met, l, r);
            const x, const y = try floats.place(testing.allocator, side, w, h, met, l, r);
            try expectSamePlaces(&.{ expected[0], expected[1] }, &.{ x, y });
            for ([_]platform.LayoutStyle.Clear{ .none, .left, .right, .both }) |clear| try expectSamePlaces(&.{every.clearance(clear)}, &.{floats.clearance(clear)});
            try expectSamePlaces(&.{every.clearance(.both)}, &.{floats.lowest()});
            for (0..4) |_| {
                const from = step(random, unit, -2, 2 + @as(i32, @intFromFloat(@max(0, floats.lowest().?) / unit)));
                const to = from + ([_]f64{ 0.5, 1, 20, 90 })[random.uintLessThan(usize, 4)];
                const answer_l, const answer_r = floats.band(from, to, l, r);
                const read_l, const read_r = every.band(from, to, l, r);
                try expectSamePlaces(&.{ read_l, read_r }, &.{ answer_l, answer_r });
            }
        }
    }
}

test "a float is placed, and a line finds its room, by the floats there: not by all there are (GitHub #847)" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    // A gallery of `n`, three a row, beside a float as tall as all of them; and
    // the lines of a text beside them.
    for ([_]usize{ 300, 3000 }) |n| {
        var floats: block.FloatContext = .{};
        defer floats.deinit(testing.allocator);
        _ = try floats.place(testing.allocator, .left, 100, 1_000_000, 0, 0, 400);
        for (0..n) |i| {
            _, const y = try floats.place(testing.allocator, .left, 80, 20, 0, 0, 400);
            try testing.expectEqual(@as(f64, @floatFromInt(20 * (i / 3))), y);
        }
        for (0..n / 3) |line| {
            const y: f64 = @floatFromInt(20 * line);
            const l, _ = floats.band(y, y + 20, 0, 400);
            try testing.expectEqual(@as(f64, 340), l);
        }
        _ = floats.clearance(.none);
        _ = floats.clearance(.left);
        _ = floats.lowest();
        if (floats.looked > 16 * n) {
            std.debug.print("{d} floats, {d} looked at\n", .{ n, floats.looked });
            return error.TestUnexpectedResult;
        }
    }
}

test "a box's content box is its own, less its borders and padding, and placed in its padding box; an inline box has none (protocol 6.9 contentBox; GitHub #875)" {
    var f = try Fixture.init();
    defer f.deinit();
    const html, const body = try test_tree.page(&f.tree);
    // The root's and the body's client boxes may be the viewport's; their content boxes are theirs.
    for ([_]u64{ html, body }) |node| {
        f.tree.at(node).style.padding = @splat(LayoutLength.fixed(3));
        f.tree.at(node).style.border = @splat(2);
    }
    var sides = test_tree.block();
    sides.padding = .{ LayoutLength.fixed(1), LayoutLength.fixed(2), LayoutLength.fixed(3), LayoutLength.percentage(10) };
    sides.border = .{ 4, 5, 6, 7 };
    sides.width = LayoutLength.fixed(50);
    sides.height = LayoutLength.fixed(20);
    const wide = try f.tree.element(body, "div", sides);
    var narrow = sides;
    narrow.box_sizing = .border_box;
    narrow.width = LayoutLength.fixed(1);
    const least = try f.tree.element(body, "div", narrow);
    const line = try f.tree.element(body, "span", test_tree.inlineBox());
    f.tree.at(line).style.padding = @splat(LayoutLength.fixed(2));
    _ = try f.tree.text(line, "XX");
    f.start();
    for ([_]platform.QuirksMode{ .no_quirks, .quirks }) |mode| {
        f.tree.quirks = mode;
        f.tree.touchDocument();
        for ([_]struct { u64, Rect }{
            // 800 and the body's 790, less 2 and 3 on each side.
            .{ html, .{ .x = 3, .y = 3, .width = 790, .height = -1 } },
            .{ body, .{ .x = 3, .y = 3, .width = 780, .height = -1 } },
            // A tenth of the body's content width on the left.
            .{ wide, .{ .x = 78, .y = 1, .width = 50, .height = 20 } },
            // Its padding and borders are wider than its width.
            .{ least, .{ .x = 78, .y = 1, .width = 0, .height = -1 } },
        }) |case| {
            errdefer std.debug.print("{t}, node {d}\n", .{ mode, case[0] });
            const size = f.layout.contentBox(TestTree.document, .{ .id = case[0] }) orelse return error.NoBox;
            var expected = case[1];
            if (expected.height < 0) expected.height = size.content.height;
            try expectRect(expected, size.content);
            try testing.expect(!size.inline_box);
        }
        const inline_size = f.layout.contentBox(TestTree.document, .{ .id = line }) orelse return error.NoBox;
        try testing.expect(inline_size.inline_box and inline_size.offset.width > 0);
        try testing.expectEqual(Rect{}, inline_size.content);
    }
}

test "a box's used values are its sides as they were laid out, a percentage of what it is in and an automatic one (protocol 6.9 usedBox; GitHub #710)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var around = relative(sized(test_tree.block(), 400, 200), .{ null, null, null, null });
    around.padding = @splat(LayoutLength.fixed(10));
    around.border = @splat(5);
    const outer = try f.tree.element(body, "div", around);
    const auto: LayoutLength = .{};
    const percent = LayoutLength.percentage;
    const px = LayoutLength.fixed;

    var flow = sized(test_tree.block(), 100, 50);
    flow.margin = .{ percent(10), auto, auto, auto };
    flow.padding = .{ percent(1), px(2), px(3), px(4) };
    flow.border = .{ 1, 2, 3, 4 };
    const centred = try f.tree.element(outer, "div", flow);
    // Over-constrained: the right margin is what was asked for.
    flow.margin = .{ auto, percent(10), px(0), px(7) };
    const over = try f.tree.element(outer, "div", flow);
    var moved = relative(sized(test_tree.block(), 10, 10), .{ null, percent(25), percent(10), null });
    moved.margin = @splat(px(0));
    const pushed = try f.tree.element(outer, "div", moved);
    var stuck = sized(test_tree.block(), 10, 10);
    stuck.position = .sticky;
    stuck.inset = .{ percent(10), auto, auto, px(3) };
    const sticky = try f.tree.element(outer, "div", stuck);
    var placed = sized(test_tree.block(), 100, 50);
    placed.position = .absolute;
    placed.inset = .{ percent(10), auto, auto, px(20) };
    placed.margin = @splat(percent(5));
    const absolute = try f.tree.element(outer, "div", placed);
    placed.inset = @splat(px(0));
    placed.margin = @splat(auto);
    const middle = try f.tree.element(outer, "div", placed);
    const span = try f.tree.element(outer, "span", test_tree.inlineBox());
    f.tree.at(span).style.margin = .{ percent(10), auto, px(3), percent(5) };
    f.tree.at(span).style.padding = @splat(percent(10));
    _ = try f.tree.text(span, "XX");
    f.start();
    const Expected = struct { node: u64, width: f64, height: f64, margin: [4]f64, padding: [4]f64 = @splat(0), inset: [4]f64 = @splat(0), inline_box: bool = false };
    for ([_]Expected{
        .{ .node = centred, .width = 100, .height = 50, .margin = .{ 40, 144, 0, 144 }, .padding = .{ 4, 2, 3, 4 } },
        .{ .node = over, .width = 100, .height = 50, .margin = .{ 0, 40, 0, 7 }, .padding = .{ 4, 2, 3, 4 } },
        .{ .node = pushed, .width = 10, .height = 10, .margin = @splat(0), .inset = .{ -20, 100, 20, -100 } },
        // Nothing around it scrolls: of the viewport, 800 by 600.
        .{ .node = sticky, .width = 10, .height = 10, .margin = @splat(0), .inset = .{ 60, 0, 0, 3 } },
        // Of the padding box, 420 by 220.
        .{ .node = absolute, .width = 100, .height = 50, .margin = @splat(21), .inset = .{ 22, 258, 106, 20 } },
        .{ .node = middle, .width = 100, .height = 50, .margin = .{ 85, 160, 85, 160 } },
        .{ .node = span, .width = 0, .height = 0, .margin = .{ 40, 0, 3, 20 }, .padding = @splat(40), .inline_box = true },
    }) |case| {
        errdefer std.debug.print("node {d}\n", .{case.node});
        const used = f.layout.usedBox(TestTree.document, .{ .id = case.node }) orelse return error.NoBox;
        try testing.expectEqual(platform.Size{ .width = case.width, .height = case.height }, used.content);
        try testing.expectEqual(case.margin, used.margin);
        try testing.expectEqual(case.padding, used.padding);
        try testing.expectEqual(case.inset, used.inset);
        try testing.expectEqual(case.inline_box, used.inline_box);
    }
}

test "quirks mode: an auto-height root fills the viewport and the body fills the root, less their margins (Quirks Mode 3.6, 3.7)" {
    var f = try Fixture.init();
    defer f.deinit();
    f.tree.quirks = .quirks;
    const html, const body = try test_tree.page(&f.tree);
    f.tree.nodes.items[body - 1].style = withMargins(test_tree.block(), .{ 8, 8, 8, 8 });
    const p = try f.tree.element(body, "p", sized(test_tree.block(), null, 20));
    f.start();
    try expectRect(.{ .x = 0, .y = 0, .width = 800, .height = 600 }, try f.rect(html));
    // 600 less the body's 8 + 8.
    try expectRect(.{ .x = 8, .y = 8, .width = 784, .height = 584 }, try f.rect(body));
    try testing.expectEqual(@as(f64, 20), (try f.rect(p)).height);
}

test "quirks mode: a body taller than the viewport keeps its height; a sized or floated body does not fill (Quirks Mode 3.7)" {
    var f = try Fixture.init();
    defer f.deinit();
    f.tree.quirks = .quirks;
    _, const body = try test_tree.page(&f.tree);
    _ = try f.tree.element(body, "div", sized(test_tree.block(), null, 900));
    f.start();
    try testing.expectEqual(@as(f64, 900), (try f.rect(body)).height);

    var g = try Fixture.init();
    defer g.deinit();
    g.tree.quirks = .quirks;
    _, const sized_body = try test_tree.page(&g.tree);
    g.tree.nodes.items[sized_body - 1].style = sized(test_tree.block(), null, 50);
    g.start();
    try testing.expectEqual(@as(f64, 50), (try g.rect(sized_body)).height);
}

test "no-quirks mode: the root and the body are as tall as their content" {
    var f = try Fixture.init();
    defer f.deinit();
    const html, const body = try test_tree.page(&f.tree);
    _ = try f.tree.element(body, "div", sized(test_tree.block(), null, 30));
    f.start();
    try testing.expectEqual(@as(f64, 30), (try f.rect(html)).height);
    try testing.expectEqual(@as(f64, 30), (try f.rect(body)).height);
}

test "an html element that is absolutely positioned stands in the viewport as any such box does: by its insets, else as wide as what it holds (CSS Position 3 4)" {
    const auto: LayoutLength = .{ .kind = .auto };
    const px = LayoutLength.fixed;
    // What Chrome 160 and Firefox 162 give each, in a viewport of 800 by 600.
    const cases = [_]struct {
        what: []const u8,
        position: platform.LayoutStyle.Position = .absolute,
        /// top, right, bottom, left
        inset: [4]LayoutLength = .{ auto, auto, auto, auto },
        margin: [4]LayoutLength = @splat(.fixed(0)),
        width: ?f64 = null,
        rect: Rect,
        /// In a page with no doctype such an element does not fill the viewport either (Quirks Mode 3.6),
        /// but the body fills one whose height is known.
        body: f64 = 50,
    }{
        .{ .what = "absolute", .rect = .{ .x = 0, .y = 0, .width = 300, .height = 50 } },
        .{ .what = "fixed", .position = .fixed, .rect = .{ .x = 0, .y = 0, .width = 300, .height = 50 } },
        .{ .what = "left and right", .inset = .{ auto, px(0), auto, px(0) }, .rect = .{ .x = 0, .y = 0, .width = 800, .height = 50 } },
        .{ .what = "every side", .position = .fixed, .inset = @splat(px(0)), .rect = .{ .x = 0, .y = 0, .width = 800, .height = 600 }, .body = 600 },
        .{ .what = "top and left", .inset = .{ px(10), auto, auto, px(20) }, .rect = .{ .x = 20, .y = 10, .width = 300, .height = 50 } },
        .{ .what = "right", .inset = .{ auto, px(0), auto, auto }, .rect = .{ .x = 500, .y = 0, .width = 300, .height = 50 } },
        .{ .what = "bottom", .inset = .{ auto, auto, px(0), auto }, .rect = .{ .x = 0, .y = 550, .width = 300, .height = 50 } },
        .{ .what = "margins", .margin = .{ px(5), px(0), px(0), px(7) }, .rect = .{ .x = 7, .y = 5, .width = 300, .height = 50 } },
        .{ .what = "centred", .inset = .{ auto, px(0), auto, px(0) }, .margin = .{ px(0), auto, px(0), auto }, .width = 400, .rect = .{ .x = 200, .y = 0, .width = 400, .height = 50 } },
    };
    for ([_]platform.QuirksMode{ .no_quirks, .quirks }) |mode| for (cases) |case| {
        errdefer std.debug.print("{s}, {t}\n", .{ case.what, mode });
        var f = try Fixture.init();
        defer f.deinit();
        f.tree.quirks = mode;
        const html, const body = try test_tree.page(&f.tree);
        const held = try f.tree.element(body, "div", sized(test_tree.block(), 300, 50));
        const style = &f.tree.at(html).style;
        style.position = case.position;
        style.inset = case.inset;
        style.margin = case.margin;
        if (case.width) |width| style.width = px(width);
        f.start();
        try expectRect(case.rect, try f.rect(html));
        try expectRect(.{ .x = case.rect.x, .y = case.rect.y, .width = case.rect.width, .height = if (mode == .quirks) case.body else 50 }, try f.rect(body));
        try expectRect(.{ .x = case.rect.x, .y = case.rect.y, .width = 300, .height = 50 }, try f.rect(held));
    };
}

test "margin-trim: block truncates the first child's block-start and the last child's block-end margins, with the margins collapsed into them, not the container's own (CSS Box 4 3.3.1)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var trimming = withMargins(test_tree.block(), .{ 7, 0, 7, 0 });
    trimming.margin_trim_block_start = true;
    trimming.margin_trim_block_end = true;
    const container = try f.tree.element(body, "div", trimming);
    const first = try f.tree.element(container, "div", withMargins(test_tree.block(), .{ 50, 0, 10, 0 }));
    // A grandchild's top margin collapses into the first child's: trimmed too.
    _ = try f.tree.element(first, "div", sized(withMargins(test_tree.block(), .{ 30, 0, 0, 0 }), null, 20));
    const last = try f.tree.element(container, "div", sized(withMargins(test_tree.block(), .{ 5, 0, 40, 0 }), null, 20));
    const after = try f.tree.element(body, "div", sized(test_tree.block(), null, 10));
    f.start();
    // The container's own 7px top margin stays (it collapses through the
    // body's top to the root's content edge).
    try testing.expectEqual(@as(f64, 7), (try f.rect(container)).y);
    try testing.expectEqual(@as(f64, 7), (try f.rect(first)).y);
    // first: 20 tall; its 10px bottom collapses with last's 5px top.
    try testing.expectEqual(@as(f64, 37), (try f.rect(last)).y);
    // The container ends at last's bottom (57): its 40px margin is gone.
    try testing.expectEqual(@as(f64, 50), (try f.rect(container)).height);
    // after: below the container's own 7px bottom margin.
    try testing.expectEqual(@as(f64, 64), (try f.rect(after)).y);
}

test "margin-trim: block-start alone leaves the last child's block-end margin; none trims nothing" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var trimming = test_tree.block();
    trimming.border = .{ 1, 0, 1, 0 };
    trimming.margin_trim_block_start = true;
    const container = try f.tree.element(body, "div", trimming);
    const only = try f.tree.element(container, "div", sized(withMargins(test_tree.block(), .{ 30, 0, 30, 0 }), null, 10));
    var untrimmed = trimming;
    untrimmed.margin_trim_block_start = false;
    const plain = try f.tree.element(body, "div", untrimmed);
    const plain_child = try f.tree.element(plain, "div", sized(withMargins(test_tree.block(), .{ 30, 0, 30, 0 }), null, 10));
    f.start();
    // Inside the 1px top border, no 30px top margin.
    try testing.expectEqual(@as(f64, 1), (try f.rect(only)).y);
    // 1 + 10 + 30 kept + 1.
    try testing.expectEqual(@as(f64, 42), (try f.rect(container)).height);
    try testing.expectEqual(@as(f64, 42 + 1 + 30), (try f.rect(plain_child)).y);
}

test "vertical-align text-top and text-bottom align an inline box's line-height box with its parent's content area (CSS 2 10.8.1)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var container = test_tree.block();
    container.font_size = 30;
    container.line_height = .{ .kind = .length, .value = 10 };
    const div = try f.tree.element(body, "div", container);
    var top_style = test_tree.inlineBox();
    top_style.font_size = 30;
    top_style.line_height = .{ .kind = .length, .value = 10 };
    top_style.vertical_align = .{ .kind = .text_top };
    var plain_style = top_style;
    plain_style.vertical_align = .{};
    var bottom_style = top_style;
    bottom_style.vertical_align = .{ .kind = .text_bottom };
    const raised = try f.tree.element(div, "span", top_style);
    _ = try f.tree.text(raised, "XX");
    const plain = try f.tree.element(div, "span", plain_style);
    _ = try f.tree.text(plain, "XX");
    const lowered = try f.tree.element(div, "span", bottom_style);
    _ = try f.tree.text(lowered, "XX");
    f.start();
    // Ahem 30px: ascent 24, descent 6; line-height 10: half-leading -10,
    // so each line-height box is 14 above and -4 below its baseline.
    // text-top raises by 10 (its top meets the parent's 24 ascent),
    // text-bottom lowers by 10: the line is 24 + 6 = 30 tall (Chrome's
    // vertical-align-negative-leading-001).
    try testing.expectEqual(@as(f64, 30), (try f.rect(div)).height);
    try testing.expectEqual(@as(f64, -10), (try f.rect(raised)).y);
    try testing.expectEqual(@as(f64, 0), (try f.rect(plain)).y);
    try testing.expectEqual(@as(f64, 10), (try f.rect(lowered)).y);
}

test "quirks mode: a percentage height resolves against the nearest ancestor whose height is not auto (Quirks Mode 3.5); no-quirks: it is auto" {
    for ([_]platform.QuirksMode{ .quirks, .no_quirks }) |mode| {
        var f = try Fixture.init();
        defer f.deinit();
        f.tree.quirks = mode;
        _, const body = try test_tree.page(&f.tree);
        const outer = try f.tree.element(body, "div", sized(test_tree.block(), null, 100));
        const middle = try f.tree.element(outer, "div", test_tree.block());
        var half = test_tree.block();
        half.height = LayoutLength.percentage(50);
        const inner = try f.tree.element(middle, "div", half);
        // A percentage of the viewport when no ancestor has a height.
        const top_level = try f.tree.element(body, "div", half);
        f.start();
        const expected: f64 = if (mode == .quirks) 50 else 0;
        try testing.expectEqual(expected, (try f.rect(inner)).height);
        try testing.expectEqual(@as(f64, if (mode == .quirks) 300 else 0), (try f.rect(top_level)).height);
    }
}

test "size containment sizes a box as if empty, then by contain-intrinsic-size (CSS Contain 2 3.2; CSS Sizing 4 5.1)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var contained = test_tree.block();
    contained.size_containment = .size;
    contained.contain_intrinsic_width = 70;
    contained.contain_intrinsic_height = 80;
    contained.width = .{ .kind = .max_content };
    contained.border = .{ 3, 3, 3, 3 };
    const grid = try f.tree.element(body, "div", contained);
    _ = try f.tree.element(grid, "div", sized(test_tree.block(), 500, 500));
    var empty = test_tree.block();
    empty.size_containment = .size;
    const bare = try f.tree.element(body, "div", empty);
    _ = try f.tree.element(bare, "div", sized(test_tree.block(), null, 40));
    var inline_only = test_tree.inlineBlock();
    inline_only.size_containment = .inline_size;
    const narrow = try f.tree.element(body, "div", inline_only);
    _ = try f.tree.element(narrow, "div", sized(test_tree.block(), 200, 30));
    f.start();
    try expectRect(.{ .x = 0, .y = 0, .width = 76, .height = 86 }, try f.rect(grid));
    // No intrinsic size: an auto height of 0, whatever the contents.
    try expectRect(.{ .x = 0, .y = 86, .width = 800, .height = 0 }, try f.rect(bare));
    // inline-size: the width as if empty (0), the height from the contents.
    const r = try f.rect(narrow);
    try testing.expectEqual(@as(f64, 0), r.width);
    try testing.expectEqual(@as(f64, 30), r.height);
}

test "a box with height: 0, no border, padding or content collapses through: the margins around it are one (CSS 2 8.3.1)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    _ = try f.tree.element(body, "div", sized(withMargins(test_tree.block(), .{ 0, 0, 20, 0 }), null, 10));
    const zero = try f.tree.element(body, "div", sized(withMargins(test_tree.block(), .{ 30, 0, 5, 0 }), null, 0));
    const after = try f.tree.element(body, "div", sized(withMargins(test_tree.block(), .{ 10, 0, 0, 0 }), null, 10));
    f.start();
    // 10, then one collapsed margin of max(20, 30, 5, 10).
    try testing.expectEqual(@as(f64, 40), (try f.rect(after)).y);
    try testing.expectEqual(@as(f64, 0), (try f.rect(zero)).height);
}

test "margin-trim with self-collapsing children: a self-collapsing first child's margins and the next one's start margin collapsed with them are trimmed; trailing self-collapsing children sit at the last content edge (CSS Box 4 3.3.1)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var start_trim = withMargins(test_tree.block(), .{ 10, 0, 0, 0 });
    start_trim.margin_trim_block_start = true;
    start_trim.margin_trim_block_end = true;
    const first_container = try f.tree.element(body, "div", start_trim);
    const empty_first = try f.tree.element(first_container, "div", sized(test_tree.block(), 50, 0));
    const second = try f.tree.element(first_container, "div", sized(withMargins(test_tree.block(), .{ 40, 0, 0, 0 }), 50, 50));
    var end_trim = test_tree.block();
    end_trim.margin_trim_block_end = true;
    end_trim.border = .{ 3, 0, 3, 0 };
    const last_container = try f.tree.element(body, "div", end_trim);
    _ = try f.tree.element(last_container, "div", sized(test_tree.block(), null, 94));
    const trailing_a = try f.tree.element(last_container, "div", withMargins(test_tree.block(), .{ 222, 0, 0, 0 }));
    const trailing_b = try f.tree.element(last_container, "div", withMargins(test_tree.block(), .{ 222, 0, 0, 0 }));
    f.start();
    // The container's own 10px top margin stays; nothing of its children's.
    try testing.expectEqual(@as(f64, 10), (try f.rect(first_container)).y);
    try testing.expectEqual(@as(f64, 10), (try f.rect(empty_first)).y);
    try testing.expectEqual(@as(f64, 10), (try f.rect(second)).y);
    try testing.expectEqual(@as(f64, 50), (try f.rect(first_container)).height);
    // 60: the second container; 3 border, 94 content, 3 border.
    try testing.expectEqual(@as(f64, 100), (try f.rect(last_container)).height);
    try testing.expectEqual(@as(f64, 60 + 3 + 94), (try f.rect(trailing_a)).y);
    try testing.expectEqual(@as(f64, 60 + 3 + 94), (try f.rect(trailing_b)).y);
}

test "vertical-align on atomic inlines: middle centres on the parent's x-height, top and bottom meet the line box's edges and grow it (CSS 2 10.8.1)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const p = try f.tree.element(body, "p", test_tree.block());
    _ = try f.tree.text(p, "X");
    var middle = sized(test_tree.inlineBlock(), 10, 20);
    middle.vertical_align = .{ .kind = .middle };
    const centred = try f.tree.element(p, "span", middle);
    var top_style = sized(test_tree.inlineBlock(), 10, 40);
    top_style.vertical_align = .{ .kind = .top };
    const raised = try f.tree.element(p, "span", top_style);
    var bottom_style = sized(test_tree.inlineBlock(), 10, 5);
    bottom_style.vertical_align = .{ .kind = .bottom };
    const lowered = try f.tree.element(p, "span", bottom_style);
    f.start();
    // Ahem 10px: the strut is 8 above and 2 below the baseline; x-height 8.
    // middle: its midpoint 4 above the baseline - 14 above, 6 below. So
    // without top/bottom the line is 14 + 6 = 20; the 40px top-aligned box
    // grows it to 40 below its top: baseline at 14.
    try testing.expectEqual(@as(f64, 40), (try f.rect(p)).height);
    try testing.expectEqual(@as(f64, 0), (try f.rect(centred)).y);
    try testing.expectEqual(@as(f64, 0), (try f.rect(raised)).y);
    try testing.expectEqual(@as(f64, 35), (try f.rect(lowered)).y);
}

test "an empty editing host keeps one line, its out-of-flow children being no content; a host with a line is as tall (Blink LayoutBlock::HasLineIfEmpty)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var host = test_tree.block();
    host.line_if_empty = true;
    host.line_height = .{ .kind = .length, .value = 18 };
    const empty = try f.tree.element(body, "div", host);
    const with_absolute = try f.tree.element(body, "div", host);
    var absolute = sized(test_tree.block(), 50, 50);
    absolute.position = .absolute;
    _ = try f.tree.element(with_absolute, "div", absolute);
    const with_text = try f.tree.element(body, "div", host);
    _ = try f.tree.text(with_text, "X");
    var plain = test_tree.block();
    plain.line_height = .{ .kind = .length, .value = 18 };
    const not_editable = try f.tree.element(body, "div", plain);
    f.start();
    try testing.expectEqual(@as(f64, 18), (try f.rect(empty)).height);
    try testing.expectEqual(@as(f64, 18), (try f.rect(with_absolute)).height);
    try testing.expectEqual(@as(f64, 18), (try f.rect(with_text)).height);
    try testing.expectEqual(@as(f64, 0), (try f.rect(not_editable)).height);
}

test "a customizable select lays out its button; its picker's content only while open, beside it where there is more room and no narrower (HTML 15.5.16; GitHub #643)" {
    for ([_]?f64{ null, 0, 500 }) |above| {
        const from = above orelse 0;
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        _ = try f.tree.element(body, "div", sized(test_tree.block(), 10, from));
        var select_style = test_tree.block();
        select_style.width = .fixed(40);
        select_style.base_select = true;
        select_style.picker_open = above != null;
        const select = try f.tree.element(body, "select", select_style);
        _ = try f.tree.element(select, "button", sized(test_tree.block(), 40, 20));
        const first = try f.tree.element(select, "option", sized(test_tree.block(), null, 10));
        const second = try f.tree.element(select, "option", sized(test_tree.block(), 30, 10));
        const below = try f.tree.element(body, "div", sized(test_tree.block(), 100, 100));
        var anchors: platform.LayoutAnchors = undefined;
        const picker = try f.tree.pseudo(select, .picker, "", test_tree.picker(select, &anchors));
        if (above != null) try f.tree.top_layer.append(testing.allocator, picker);
        f.start();
        // The picker never sizes the select: 40 x 20 either way.
        try expectRect(.{ .x = 0, .y = from, .width = 40, .height = 20 }, try f.rect(select));
        if (above == null) {
            try testing.expectError(error.NoBox, f.rect(first));
            continue;
        }
        // (The window is 600 px high.)
        const at: f64 = if (from == 0) 20 else from - 20;
        try expectRect(.{ .x = 0, .y = at, .width = 40, .height = 20 }, try f.rect(picker));
        try expectRect(.{ .x = 0, .y = at, .width = 40, .height = 10 }, try f.rect(first));
        try expectRect(.{ .x = 0, .y = at + 10, .width = 30, .height = 10 }, try f.rect(second));
        // It is over what comes after the select.
        try testing.expectEqual(@as(?u64, second), try f.hit(5, at + 15));
        _ = below;
    }
}

test "a button of a customizable select that is not its first element is in its picker (HTML 15.5.16; GitHub #643)" {
    for ([_]bool{ false, true }) |open| {
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        var select_style = sized(test_tree.block(), 40, 20);
        select_style.base_select = true;
        select_style.picker_open = open;
        const select = try f.tree.element(body, "select", select_style);
        _ = try f.tree.element(select, "span", test_tree.inlineBox());
        const later = try f.tree.element(select, "button", sized(test_tree.block(), 30, 10));
        var anchors: platform.LayoutAnchors = undefined;
        const picker = try f.tree.pseudo(select, .picker, "", test_tree.picker(select, &anchors));
        if (open) try f.tree.top_layer.append(testing.allocator, picker);
        f.start();
        if (open) try expectRect(.{ .x = 0, .y = 20, .width = 30, .height = 10 }, try f.rect(later)) else try testing.expectError(error.NoBox, f.rect(later));
    }
}

test "a details lays out its first summary first and the rest under it, which takes no room while it is closed (HTML 15.5.5; GitHub #713)" {
    for ([_]bool{ false, true }) |open| for ([_]bool{ false, true }) |with_summary| {
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        var details_style = test_tree.block();
        details_style.line_height = .{ .kind = .length, .value = 18 };
        details_style.details = true;
        details_style.details_open = open;
        const details = try f.tree.element(body, "details", details_style);
        const before = try f.tree.element(details, "p", sized(test_tree.block(), 40, 50));
        const first = if (with_summary) try f.tree.element(details, "summary", sized(test_tree.block(), null, 20)) else 0;
        const second = if (with_summary) try f.tree.element(details, "summary", sized(test_tree.block(), null, 10)) else 0;
        const after = try f.tree.element(body, "div", sized(test_tree.block(), 40, 30));
        f.start();
        // The summary, or a line for the legend a user agent gives.
        const lead: f64 = if (with_summary) 20 else 18;
        const rest: f64 = if (!open) 0 else if (with_summary) 60 else 50;
        for (0..2) |_| {
            try expectRect(.{ .x = 0, .y = 0, .width = 800, .height = lead + rest }, try f.rect(details));
            try expectRect(.{ .x = 0, .y = lead + rest, .width = 40, .height = 30 }, try f.rect(after));
            try testing.expectEqual(@as(?u64, if (open) before else after), try f.hit(5, lead + 5));
            try testing.expectEqual(open, f.layout.isRendered(TestTree.document, .{ .id = before }));
            if (with_summary) try expectRect(.{ .x = 0, .y = 0, .width = 800, .height = 20 }, try f.rect(first));
            // Asked for, the rest is where it would be, and what is above still holds.
            try expectRect(.{ .x = 0, .y = lead, .width = 40, .height = 50 }, try f.rect(before));
            if (with_summary) try expectRect(.{ .x = 0, .y = 70, .width = 800, .height = 10 }, try f.rect(second));
        }
    };
}

test "a details with display: contents has its two parts all the same: its first summary, and the rest, which takes no room while it is closed" {
    for ([_]bool{ false, true }) |open| for ([_]bool{ false, true }) |with_summary| {
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        var style = test_tree.contents();
        style.line_height = .{ .kind = .length, .value = 18 };
        style.details = true;
        style.details_open = open;
        const details = try f.tree.element(body, "details", style);
        const first = try f.tree.element(details, "p", sized(test_tree.block(), null, 50));
        const summary = if (with_summary) try f.tree.element(details, "summary", sized(test_tree.block(), null, 20)) else 0;
        const second = try f.tree.element(details, "p", sized(test_tree.block(), null, 50));
        const after = try f.tree.element(body, "div", sized(test_tree.block(), null, 10));
        f.start();
        // Chrome 160 and Firefox 162.
        const lead: f64 = if (with_summary) 20 else 18;
        for (0..2) |_| {
            try expectRect(.{ .x = 0, .y = if (open) lead + 100 else lead, .width = 800, .height = 10 }, try f.rect(after));
            if (with_summary) try expectRect(.{ .x = 0, .y = 0, .width = 800, .height = 20 }, try f.rect(summary));
            try testing.expectEqual(open, f.layout.isRendered(TestTree.document, .{ .id = first }));
            try testing.expectError(error.NoBox, f.rect(details));
            // Asked for, and then all of it again.
            try expectRect(.{ .x = 0, .y = lead, .width = 800, .height = 50 }, try f.rect(first));
            try expectRect(.{ .x = 0, .y = lead + 50, .width = 800, .height = 50 }, try f.rect(second));
        }
    };
}

test "contents that are skipped take no room and are not hit, and have their geometry for who asks (CSS Contain 2 4)" {
    var f = try Fixture.init();
    defer f.deinit();
    const html, const body = try test_tree.page(&f.tree);
    var skips = test_tree.block();
    skips.content_visibility_hidden = true;
    skips.size_containment = .size;
    skips.contained = true;
    skips.paint_containment = true;
    skips.layout_containment = true;
    const outer = try f.tree.element(body, "div", skips);
    const part = try f.tree.element(outer, "div", withMargins(sized(test_tree.block(), 100, 50), .{ 10, 0, 0, 5 }));
    var far_style = sized(test_tree.block(), 7, 2000);
    far_style.position = .absolute;
    far_style.inset[0] = LayoutLength.fixed(3);
    far_style.inset[3] = LayoutLength.fixed(4);
    const far = try f.tree.element(part, "i", far_style);
    const after = try f.tree.element(body, "div", sized(test_tree.block(), 100, 50));
    f.start();
    for (0..2) |_| {
        try expectRect(.{ .x = 0, .y = 0, .width = 800, .height = 0 }, try f.rect(outer));
        // Its first child's margin stays in it.
        try expectRect(.{ .x = 0, .y = 0, .width = 100, .height = 50 }, try f.rect(after));
        try testing.expectEqual(@as(?u64, after), try f.hit(5, 12));
        try testing.expectEqual(@as(f64, 600), f.layout.layoutBox(TestTree.document, .{ .id = html }).?.scroll_height);
        try testing.expect(!f.layout.isRendered(TestTree.document, .{ .id = part }));
        try expectRect(.{ .x = 5, .y = 10, .width = 100, .height = 50 }, try f.rect(part));
        try expectRect(.{ .x = 4, .y = 3, .width = 7, .height = 2000 }, try f.rect(far));
    }
}

// ---------------------------------------------------------------------------
// Memory: what a laid-out document holds ([rulings geo2-20, geo2-21]). The
// release console measured 3.8 KB per element on a 3,000-element page
// (tmp/geo2/split): every working list of the pass, every outgrown buffer of
// the box tree's lists and one LayoutStyle copy per element stayed in the
// document's arena until the next layout.
// ---------------------------------------------------------------------------

/// std.testing.allocator, counting the bytes live through it and their
/// peak; freed memory reads back as 0xAA, so a list freed while the layout
/// still reads it shows as garbage.
const CountingAllocator = struct {
    child: std.mem.Allocator = testing.allocator,
    live: usize = 0,
    peak: usize = 0,

    fn allocator(self: *CountingAllocator) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn grew(self: *CountingAllocator, old_len: usize, new_len: usize) void {
        self.live = self.live - old_len + new_len;
        self.peak = @max(self.peak, self.live);
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret_addr: usize) ?[*]u8 {
        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        const out = self.child.rawAlloc(len, alignment, ret_addr) orelse return null;
        self.grew(0, len);
        return out;
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) bool {
        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        if (!self.child.rawResize(memory, alignment, new_len, ret_addr)) return false;
        self.grew(memory.len, new_len);
        return true;
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        const out = self.child.rawRemap(memory, alignment, new_len, ret_addr) orelse return null;
        self.grew(memory.len, new_len);
        return out;
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret_addr: usize) void {
        const self: *CountingAllocator = @ptrCast(@alignCast(ctx));
        @memset(memory, 0xAA);
        self.child.rawFree(memory, alignment, ret_addr);
        self.live -= memory.len;
    }
};

/// A Fixture whose Layout allocates through a CountingAllocator (the test
/// tree keeps testing.allocator, so `counting.live` is the layout's alone).
const CountedFixture = struct {
    counting: *CountingAllocator,
    tree: TestTree,
    layout: root.Layout,

    fn init(counting: *CountingAllocator) !CountedFixture {
        return .{ .counting = counting, .tree = try TestTree.init(testing.allocator), .layout = .init(counting.allocator()) };
    }

    fn deinit(self: *CountedFixture) void {
        self.layout.deinit();
        self.tree.deinit();
    }

    /// Lays the document out (a read of `node`'s box) and answers the
    /// document's layout.
    fn layOut(self: *CountedFixture, node: u64) !*root.DocumentLayout {
        self.layout.setSource(self.tree.source());
        _ = self.layout.layoutBox(TestTree.document, .{ .id = node });
        return self.layout.documents.get(TestTree.document.id) orelse error.NoLayout;
    }

    fn boxOf(doc: *root.DocumentLayout, node: u64) !*const root.box_tree.Box {
        const index = doc.tree.of(.{ .id = node }) orelse return error.NoBox;
        return doc.tree.get(index);
    }
};

test "a Box is at most 224 bytes: its element is found up the tree, a replaced box's natural size beside it" {
    try testing.expect(@sizeOf(root.box_tree.Box) <= 224);
}

test "elements whose computed values are equal share one LayoutStyle; a different value gets its own" {
    var counting: CountingAllocator = .{};
    var f = try CountedFixture.init(&counting);
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const a = try f.tree.element(body, "div", sized(test_tree.block(), null, 10));
    const b = try f.tree.element(body, "div", sized(test_tree.block(), null, 10));
    const c = try f.tree.element(body, "div", sized(test_tree.block(), null, 11));
    const doc = try f.layOut(body);
    const box_a = try CountedFixture.boxOf(doc, a);
    const box_b = try CountedFixture.boxOf(doc, b);
    const box_c = try CountedFixture.boxOf(doc, c);
    try testing.expectEqual(box_a.style, box_b.style);
    try testing.expect(box_a.style != box_c.style);
    try testing.expectEqual(@as(f64, 10), box_b.height);
    try testing.expectEqual(@as(f64, 11), box_c.height);
}

test "the root's blockification changes its own copy: an element whose computed values equal the root's keeps its display" {
    var counting: CountingAllocator = .{};
    var f = try CountedFixture.init(&counting);
    defer f.deinit();
    // The root and its child compute the same values, display inline: the
    // root is blockified (Display 4 2.7), the child stays an inline box.
    const html = try f.tree.element(TestTree.document.id, "html", test_tree.inlineBox());
    const span = try f.tree.element(html, "span", test_tree.inlineBox());
    _ = try f.tree.text(span, "AB");
    const doc = try f.layOut(span);
    const root_box = try CountedFixture.boxOf(doc, html);
    const span_box = try CountedFixture.boxOf(doc, span);
    try testing.expectEqual(root.box_tree.Kind.block, root_box.kind);
    try testing.expectEqual(platform.LayoutDisplay.Outer.block, root_box.style.display.outer);
    try testing.expectEqual(root.box_tree.Kind.inline_box, span_box.kind);
    try testing.expectEqual(platform.LayoutDisplay.Outer.inline_, span_box.style.display.outer);
    try testing.expect(root_box.style != span_box.style);
}

test "the box tree's lists are the general allocator's, and a whole-document relayout reuses them" {
    var counting: CountingAllocator = .{};
    var f = try CountedFixture.init(&counting);
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const count = 5_000;
    for (0..count) |_| _ = try f.tree.element(body, "div", sized(test_tree.block(), null, 1));
    const doc = try f.layOut(body);
    try testing.expect(doc.tree.boxes.items.len >= count);
    // What a pass reads into is its scratch, reset when it is done: never
    // the lists' size.
    const in_scratch = doc.scratch.queryCapacity();
    if (in_scratch >= count * @sizeOf(root.box_tree.Box)) {
        std.debug.print("the document's scratch holds {d} bytes for {d} boxes of {d} bytes\n", .{ in_scratch, count, @sizeOf(root.box_tree.Box) });
        return error.TestUnexpectedResult;
    }
    const capacity = doc.tree.boxes.capacity;
    const held = counting.live;
    // Nothing reported: the next read lays the whole document out again.
    f.tree.touch();
    const again = try f.layOut(body);
    try testing.expectEqual(capacity, again.tree.boxes.capacity);
    try testing.expect(counting.live <= held + 4096);
}

test "a layout's working lists are freed when its formatting context is done" {
    var counting: CountingAllocator = .{};
    var f = try CountedFixture.init(&counting);
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    // One paragraph of 4,000 words: 8,000 pieces, about 150 lines.
    const words = 4_000;
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    for (0..words) |_| try text.appendSlice(testing.allocator, "ab ");
    const p = try f.tree.element(body, "p", test_tree.block());
    _ = try f.tree.text(p, text.items);
    _ = try f.layOut(p);
    // What stays: a handful of boxes, a fragment per line and two styles
    // (the text is read from the source when laid out, never copied). The
    // pieces alone were over 250 KB.
    const limit = 100 * 1024;
    if (counting.live >= limit) {
        std.debug.print("the layout holds {d} bytes after laying out {d} words (limit {d})\n", .{ counting.live, words, limit });
        return error.TestUnexpectedResult;
    }
}

/// style-recalc.html's card (tests/perf/workloads/style-recalc.html), as the
/// release console's probe laid it out: a heading with a link and a
/// ::before, a byline with a ::after, and a list of three inline-block
/// buttons each with an inline-block ::before - 13 elements.
fn addCard(tree: *TestTree, section: u64) !void {
    var card_style = test_tree.block();
    for (0..4) |side| {
        card_style.margin[side] = LayoutLength.fixed(4);
        card_style.padding[side] = LayoutLength.fixed(2);
        card_style.border[side] = 1;
    }
    var title_style = test_tree.block();
    title_style.font_weight = 700;
    const card = try tree.element(section, "div", card_style);
    const h3 = try tree.element(card, "h3", title_style);
    _ = try tree.pseudo(h3, .before, "> ", test_tree.inlineBox());
    const link = try tree.element(h3, "a", test_tree.inlineBox());
    // The test tree keeps the slice: a literal outlives it.
    _ = try tree.text(link, "Headline 123");
    const meta = try tree.element(card, "p", test_tree.block());
    const by = try tree.element(meta, "span", test_tree.inlineBox());
    _ = try tree.text(by, "by someone");
    _ = try tree.text(meta, " ");
    const time = try tree.element(meta, "time", test_tree.inlineBox());
    _ = try tree.text(time, "today");
    _ = try tree.pseudo(meta, .after, " *", test_tree.inlineBox());
    const list = try tree.element(card, "ul", test_tree.block());
    var marker_style = test_tree.inlineBlock();
    marker_style.width = LayoutLength.fixed(4);
    for ([_][]const u8{ "a", "b", "c" }) |label| {
        const item = try tree.element(list, "li", test_tree.block());
        const button = try tree.element(item, "a", test_tree.inlineBlock());
        _ = try tree.pseudo(button, .before, "", marker_style);
        _ = try tree.text(button, label);
    }
}

test "a laid-out document holds under 1 KB per element (style-recalc.html's 3,000-element page)" {
    var counting: CountingAllocator = .{};
    var f = try CountedFixture.init(&counting);
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const section = try f.tree.element(body, "div", test_tree.block());
    const cards = 250;
    for (0..cards) |_| try addCard(&f.tree, section);
    const elements = 3 + 13 * cards;
    _ = try f.layOut(body);
    const per_element = counting.live / elements;
    if (per_element >= 1024) {
        std.debug.print("the layout holds {d} bytes for {d} elements: {d} per element (peak {d})\n", .{ counting.live, elements, per_element, counting.peak });
        return error.TestUnexpectedResult;
    }
}

test "each nesting depth has a scratch arena of its own: a hundred deeper ones arriving never move a shallower one's lists" {
    var scratch: root.block.Scratch = .init(testing.allocator);
    defer scratch.deinit();
    const outer = try scratch.enter();
    var kept: std.ArrayList(u32) = .empty;
    for (0..1000) |i| try kept.append(outer.allocator(), @intCast(i));
    var levels: [100]root.block.Scratch.Level = undefined;
    for (&levels) |*level| {
        level.* = try scratch.enter();
        _ = try level.allocator().alloc(u8, 4096);
    }
    var at = levels.len;
    while (at > 0) {
        at -= 1;
        levels[at].leave();
    }
    try testing.expectEqual(@as(usize, 1), scratch.depth);
    for (kept.items, 0..) |value, i| try testing.expectEqual(@as(u32, @intCast(i)), value);
    outer.leave();
    try testing.expectEqual(@as(usize, 0), scratch.depth);
}

test "an inline formatting context forty inline-blocks deep lays out, each depth's lines in its own arena" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var parent = body;
    var outermost: u64 = 0;
    for (0..40) |i| {
        parent = try f.tree.element(parent, "span", test_tree.inlineBlock());
        if (i == 0) outermost = parent;
    }
    _ = try f.tree.text(parent, "AB");
    f.start();
    // Ahem at 10px: "AB" is 20px wide, and every inline-block shrinks to it.
    try testing.expectEqual(@as(f64, 20), (try f.rect(parent)).width);
    try testing.expectEqual(@as(f64, 20), (try f.rect(outermost)).width);
}

/// `style`, relatively positioned with `insets` (top, right, bottom, left;
/// null: auto).
fn relative(style: platform.LayoutStyle, insets: [4]?LayoutLength) platform.LayoutStyle {
    var s = style;
    s.position = .relative;
    for (insets, 0..) |inset, side| if (inset) |value| {
        s.inset[side] = value;
    };
    return s;
}

const fixed = LayoutLength.fixed;

test "position: relative moves a block and its subtree, and no sibling; its offset metrics and its ancestors' scrollable overflow move with it (CSS 2 9.4.3, CSS Position 3 3.3, CSS Overflow 3 2.2; GitHub #647)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var clipping = sized(test_tree.block(), 100, 30);
    clipping.overflow_x = .hidden;
    clipping.overflow_y = .hidden;
    const root_box = try f.tree.element(body, "div", clipping);
    const before = try f.tree.element(root_box, "div", sized(test_tree.block(), null, 10));
    const moved = try f.tree.element(root_box, "div", relative(sized(test_tree.block(), 50, 10), .{ fixed(15), null, null, fixed(60) }));
    const inside = try f.tree.element(moved, "div", withMargins(sized(test_tree.block(), 20, 5), .{ 0, 0, 0, 3 }));
    const after = try f.tree.element(root_box, "div", sized(test_tree.block(), null, 10));
    f.start();
    try expectRect(.{ .x = 0, .y = 0, .width = 100, .height = 10 }, try f.rect(before));
    try expectRect(.{ .x = 60, .y = 25, .width = 50, .height = 10 }, try f.rect(moved));
    try expectRect(.{ .x = 63, .y = 25, .width = 20, .height = 5 }, try f.rect(inside));
    try expectRect(.{ .x = 0, .y = 20, .width = 100, .height = 10 }, try f.rect(after));
    const moved_box = f.layout.layoutBox(TestTree.document, .{ .id = moved }).?;
    try testing.expectEqual(@as(f64, 60), moved_box.offset.x);
    try testing.expectEqual(@as(f64, 25), moved_box.offset.y);
    const inside_box = f.layout.layoutBox(TestTree.document, .{ .id = inside }).?;
    try testing.expectEqual(moved, inside_box.offset_parent.id);
    try testing.expectEqual(@as(f64, 3), inside_box.offset.x);
    try testing.expectEqual(@as(f64, 0), inside_box.offset.y);
    const scrolled = f.layout.layoutBox(TestTree.document, .{ .id = root_box }).?;
    try testing.expectEqual(@as(f64, 110), scrolled.scroll_width);
    try testing.expectEqual(@as(f64, 35), scrolled.scroll_height);
    // A point is hit where the box is, not where the flow put it.
    try testing.expectEqual(@as(?u64, moved), try f.hit(90, 28));
    try testing.expectEqual(@as(?u64, root_box), try f.hit(30, 15));
}

test "position: relative over-constrained: the containing block's start side and the top win; the end side and the bottom move the other way (CSS 2 9.4.3; GitHub #647)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const ltr = try f.tree.element(body, "div", sized(test_tree.block(), 100, 20));
    const both = try f.tree.element(ltr, "div", relative(sized(test_tree.block(), 10, 10), .{ fixed(3), fixed(5), fixed(7), fixed(9) }));
    const ends = try f.tree.element(ltr, "div", relative(sized(test_tree.block(), 10, 10), .{ null, fixed(-5), fixed(7), null }));
    var rtl_style = sized(test_tree.block(), 100, 20);
    rtl_style.direction = .rtl;
    const rtl = try f.tree.element(body, "div", rtl_style);
    const mirrored = try f.tree.element(rtl, "div", relative(sized(test_tree.block(), 10, 10), .{ null, fixed(5), null, fixed(9) }));
    f.start();
    try expectRect(.{ .x = 9, .y = 3, .width = 10, .height = 10 }, try f.rect(both));
    try expectRect(.{ .x = 5, .y = 3, .width = 10, .height = 10 }, try f.rect(ends));
    try expectRect(.{ .x = 85, .y = 20, .width = 10, .height = 10 }, try f.rect(mirrored));
}

test "position: relative percentages are of the containing block; of an auto height they are auto (CSS Position 3 3.3; GitHub #647)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const definite = try f.tree.element(body, "div", sized(test_tree.block(), 200, 50));
    const half = try f.tree.element(definite, "div", relative(sized(test_tree.block(), 10, 10), .{ LayoutLength.percentage(50), null, null, LayoutLength.percentage(10) }));
    const auto_height = try f.tree.element(body, "div", sized(test_tree.block(), 200, null));
    const unmoved = try f.tree.element(auto_height, "div", relative(sized(test_tree.block(), 10, 10), .{ LayoutLength.percentage(50), null, null, LayoutLength.percentage(10) }));
    f.start();
    try expectRect(.{ .x = 20, .y = 25, .width = 10, .height = 10 }, try f.rect(half));
    try expectRect(.{ .x = 20, .y = 50, .width = 10, .height = 10 }, try f.rect(unmoved));
}

test "position: relative on an inline box moves its fragments and what is in it: text, an inline-block, a nested relative span, an absolutely positioned box at its static position (GitHub #647)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const p = try f.tree.element(body, "p", sized(test_tree.block(), 200, null));
    _ = try f.tree.text(p, "XX");
    const span = try f.tree.element(p, "span", relative(test_tree.inlineBox(), .{ fixed(4), null, null, fixed(7) }));
    const text = try f.tree.text(span, "XX");
    const atomic = try f.tree.element(span, "b", sized(test_tree.inlineBlock(), 10, 10));
    const nested = try f.tree.element(span, "i", relative(test_tree.inlineBox(), .{ fixed(1), null, null, fixed(2) }));
    const deep = try f.tree.text(nested, "X");
    var out_of_flow = sized(test_tree.block(), 5, 5);
    out_of_flow.position = .absolute;
    out_of_flow.display.was_inline = true;
    const absolute = try f.tree.element(nested, "u", out_of_flow);
    const tail = try f.tree.text(p, "X");
    f.start();
    // The inline-block stands on the baseline, 10 below the line's top: the
    // text beside it, 8 above the baseline, starts at 2.
    try expectRect(.{ .x = 27, .y = 6, .width = 40, .height = 10 }, try f.rect(span));
    try expectRect(.{ .x = 27, .y = 6, .width = 20, .height = 10 }, try f.rect(text));
    try expectRect(.{ .x = 47, .y = 4, .width = 10, .height = 10 }, try f.rect(atomic));
    try expectRect(.{ .x = 59, .y = 7, .width = 10, .height = 10 }, try f.rect(nested));
    try expectRect(.{ .x = 59, .y = 7, .width = 10, .height = 10 }, try f.rect(deep));
    // Its static position is the line's top.
    try expectRect(.{ .x = 69, .y = 5, .width = 5, .height = 5 }, try f.rect(absolute));
    try expectRect(.{ .x = 60, .y = 2, .width = 10, .height = 10 }, try f.rect(tail));
}

/// A 200x100 block that contains what is in it, `overflow` on both axes.
fn scrollBox(f: *Fixture, body: u64, overflow: platform.LayoutStyle.Overflow) !u64 {
    var style = relative(sized(test_tree.block(), 200, 100), .{ null, null, null, null });
    style.overflow_x = overflow;
    style.overflow_y = overflow;
    return f.tree.element(body, "div", style);
}

fn expectScrollSize(f: *Fixture, node: u64, width: f64, height: f64) !void {
    const box = f.layout.layoutBox(TestTree.document, .{ .id = node }).?;
    errdefer std.debug.print("scroll size {d}x{d}, {d}x{d} expected\n", .{ box.scroll_width, box.scroll_height, width, height });
    try testing.expectApproxEqAbs(width, box.scroll_width, 0.01);
    try testing.expectApproxEqAbs(height, box.scroll_height, 0.01);
}

test "a box with no area adds nothing to the scrollable overflow where positioning puts it; what is in it does (CSS Overflow 3 3.3, as Chrome, Firefox and Safari; WPT css-overflow/overflow-empty-child-box.html; GitHub #647)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const Position = @FieldType(platform.LayoutStyle, "position");
    const Case = struct { size: [2]f64, position: Position, inside: ?[2]f64 = null, clips: bool = false, expected: [2]f64 };
    const cases = [_]Case{
        .{ .size = .{ 0, 0 }, .position = .relative, .expected = .{ 200, 100 } },
        .{ .size = .{ 0, 40 }, .position = .relative, .expected = .{ 200, 100 } },
        .{ .size = .{ 40, 0 }, .position = .relative, .expected = .{ 200, 100 } },
        .{ .size = .{ 0, 0 }, .position = .absolute, .expected = .{ 200, 100 } },
        .{ .size = .{ 0, 40 }, .position = .absolute, .expected = .{ 200, 100 } },
        .{ .size = .{ 40, 0 }, .position = .absolute, .expected = .{ 200, 100 } },
        .{ .size = .{ 40, 20 }, .position = .relative, .expected = .{ 540, 320 } },
        .{ .size = .{ 40, 20 }, .position = .absolute, .expected = .{ 540, 320 } },
        .{ .size = .{ 0, 0 }, .position = .relative, .inside = .{ 10, 10 }, .expected = .{ 510, 310 } },
        .{ .size = .{ 0, 0 }, .position = .absolute, .inside = .{ 10, 10 }, .expected = .{ 510, 310 } },
        .{ .size = .{ 0, 0 }, .position = .relative, .inside = .{ 100, 100 }, .clips = true, .expected = .{ 200, 100 } },
        .{ .size = .{ 0, 40 }, .position = .relative, .inside = .{ 100, 100 }, .clips = true, .expected = .{ 200, 100 } },
    };
    const overflows = [_]platform.LayoutStyle.Overflow{ .hidden, .auto, .clip, .visible };
    var boxes: [overflows.len][cases.len]u64 = undefined;
    for (overflows, 0..) |overflow, o| for (cases, 0..) |case, i| {
        boxes[o][i] = try scrollBox(&f, body, overflow);
        var style = relative(sized(test_tree.block(), case.size[0], case.size[1]), .{ fixed(300), null, null, fixed(500) });
        style.position = case.position;
        if (case.clips) {
            style.overflow_x = .hidden;
            style.overflow_y = .hidden;
        }
        const box = try f.tree.element(boxes[o][i], "div", style);
        if (case.inside) |inside| _ = try f.tree.element(box, "div", sized(test_tree.block(), inside[0], inside[1]));
    };
    f.start();
    for (overflows, 0..) |overflow, o| for (cases, 0..) |case, i| {
        errdefer std.debug.print("overflow {t}, case {d}: ", .{ overflow, i });
        try expectScrollSize(&f, boxes[o][i], case.expected[0], case.expected[1]);
    };
}

test "a scroll container's own in-flow children count where the flow put them, their area or not and wherever they were moved; a visible box's do where they are, and those with no area where the flow put them too; a deeper one's do where they have area (CSS Overflow 3 3.3; GitHub #647)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const Case = struct {
        /// The child, after a 10 wide block `before` high.
        child: platform.LayoutStyle,
        before: f64 = 0,
        /// The scroll size of a hidden container and of a visible one that
        /// hold it, and of a hidden one that holds it in a 100x20 block: what
        /// the block adds, which is not what its own scroll size says.
        hidden: [2]f64,
        visible: [2]f64,
        deeper: [2]f64,
    };
    const up: [4]?LayoutLength = .{ fixed(-300), null, null, null };
    const cases = [_]Case{
        .{ .child = withMargins(sized(test_tree.block(), 0, 40), .{ 0, 0, 0, 500 }), .hidden = .{ 500, 100 }, .visible = .{ 500, 100 }, .deeper = .{ 200, 100 } },
        .{ .child = withMargins(sized(test_tree.block(), 0, 0), .{ 0, 0, 0, 500 }), .before = 150, .hidden = .{ 500, 150 }, .visible = .{ 500, 150 }, .deeper = .{ 200, 150 } },
        .{ .child = sized(test_tree.block(), 400, 0), .before = 300, .hidden = .{ 400, 300 }, .visible = .{ 400, 300 }, .deeper = .{ 200, 300 } },
        .{ .child = relative(sized(test_tree.block(), 10, 500), up), .hidden = .{ 200, 500 }, .visible = .{ 200, 200 }, .deeper = .{ 200, 200 } },
        .{ .child = relative(sized(test_tree.block(), 500, 10), .{ null, null, null, fixed(-450) }), .hidden = .{ 500, 100 }, .visible = .{ 200, 100 }, .deeper = .{ 200, 100 } },
        .{ .child = floated(relative(sized(test_tree.block(), 10, 500), up), .left), .hidden = .{ 200, 500 }, .visible = .{ 200, 200 }, .deeper = .{ 200, 200 } },
        // Moved, with no area.
        .{ .child = relative(sized(test_tree.block(), 0, 500), up), .hidden = .{ 200, 500 }, .visible = .{ 200, 500 }, .deeper = .{ 200, 100 } },
        .{ .child = relative(withMargins(sized(test_tree.block(), 0, 40), .{ 0, 0, 0, 500 }), .{ null, null, null, fixed(-450) }), .hidden = .{ 500, 100 }, .visible = .{ 500, 100 }, .deeper = .{ 200, 100 } },
    };
    var boxes: [cases.len][3]u64 = undefined;
    for (cases, 0..) |case, i| {
        for (&boxes[i], 0..) |*box, k| {
            box.* = try scrollBox(&f, body, if (k == 1) .visible else .hidden);
            const holder = if (k == 2) try f.tree.element(box.*, "div", sized(test_tree.block(), 100, 20)) else box.*;
            if (case.before > 0) _ = try f.tree.element(holder, "div", sized(test_tree.block(), 10, case.before));
            _ = try f.tree.element(holder, "div", case.child);
        }
    }
    f.start();
    for (cases, 0..) |case, i| for ([_][2]f64{ case.hidden, case.visible, case.deeper }, boxes[i], [_][]const u8{ "hidden", "visible", "deeper" }) |expected, box, which| {
        errdefer std.debug.print("case {d}, {s}: ", .{ i, which });
        try expectScrollSize(&f, box, expected[0], expected[1]);
    };
}

test "a box's scroll size is the same whatever its overflow says, when its content has no area too: a child as wide as its 0 wide container (WPT css/cssom-view/scrollWidthHeight-contain-layout.html; GitHub #647)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const overflows = [_]platform.LayoutStyle.Overflow{ .visible, .hidden, .auto, .scroll, .clip };
    const displays = [_]platform.LayoutStyle{ test_tree.block(), test_tree.inlineBlock() };
    var boxes: [overflows.len][displays.len][2]u64 = undefined;
    for (overflows, 0..) |overflow, o| for (displays, 0..) |display, d| for ([_]f64{ 0, 2 }, 0..) |padding, p| {
        var style = sized(display, 0, 0);
        style.overflow_x = overflow;
        style.overflow_y = overflow;
        style.padding = @splat(fixed(padding));
        style.border = .{ 3, 3, 3, 3 };
        boxes[o][d][p] = try f.tree.element(body, "div", style);
        _ = try f.tree.element(boxes[o][d][p], "div", sized(test_tree.block(), null, 2000));
    };
    // What a box around it scrolls to is what has area.
    const around = try scrollBox(&f, body, .hidden);
    const inside = try f.tree.element(around, "div", sized(test_tree.block(), 0, 0));
    _ = try f.tree.element(inside, "div", sized(test_tree.block(), null, 2000));
    f.start();
    for (overflows, 0..) |overflow, o| for (0..displays.len) |d| {
        errdefer std.debug.print("overflow {t}, display {d}: ", .{ overflow, d });
        try expectScrollSize(&f, boxes[o][d][0], 0, 2000);
        // The end padding after it, which a scroll container is scrolled to
        // (GitHub #839).
        try expectScrollSize(&f, boxes[o][d][1], 4, 2004);
    };
    try expectScrollSize(&f, inside, 0, 2000);
    try expectScrollSize(&f, around, 200, 100);
}

test "an empty paragraph at the end of a box, whose margins go through it and through the box's end, makes the box's scroll size no larger (CSS Overflow 3 3.3, CSS 2 8.3.1; GitHub #1676)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const plain = test_tree.block();
    // Behind a box of 20 with a margin of 10 below it, and one above it that goes through the box's top.
    const Case = struct { box: platform.LayoutStyle, above: f64 = 10, last: []const platform.LayoutStyle, scrolls: f64 };
    var bordered = plain;
    bordered.border = .{ 1, 0, 1, 0 };
    var hides = plain;
    hides.overflow_x = .hidden;
    hides.overflow_y = .hidden;
    const paragraph = withMargins(plain, .{ 10, 0, 10, 0 });
    // (Chrome 160, Firefox 162 and Safari 27.3 have the same of all of them.)
    const cases = [_]Case{
        .{ .box = plain, .last = &.{paragraph}, .scrolls = 20 },
        .{ .box = plain, .last = &.{withMargins(sized(plain, null, 0), .{ 10, 0, 0, 0 })}, .scrolls = 20 },
        .{ .box = plain, .last = &.{ paragraph, withMargins(plain, .{ 12, 0, 12, 0 }) }, .scrolls = 20 },
        .{ .box = sized(plain, null, 15), .last = &.{paragraph}, .scrolls = 20 },
        // Those that it does not go through, or that scroll, have the margin in them; and what is behind the paragraph is below it.
        .{ .box = bordered, .above = 0, .last = &.{paragraph}, .scrolls = 30 },
        .{ .box = hides, .above = 0, .last = &.{paragraph}, .scrolls = 30 },
        .{ .box = plain, .last = &.{ paragraph, withMargins(sized(plain, null, 20), .{ 10, 0, 10, 0 }) }, .scrolls = 50 },
        .{ .box = plain, .last = &.{sized(plain, 0, 100)}, .scrolls = 130 },
    };
    var boxes: [cases.len]u64 = undefined;
    for (cases, &boxes) |case, *box| {
        box.* = try f.tree.element(body, "div", case.box);
        _ = try f.tree.element(box.*, "div", withMargins(sized(plain, 30, 20), .{ case.above, 0, 10, 0 }));
        for (case.last) |last| _ = try f.tree.element(box.*, "div", last);
        _ = try f.tree.element(body, "div", sized(plain, null, 1));
    }
    f.start();
    for (cases, boxes, 0..) |case, box, i| {
        errdefer std.debug.print("case {d}\n", .{i});
        try testing.expectEqual(case.scrolls, f.layout.layoutBox(TestTree.document, .{ .id = box }).?.scroll_height);
    }
}

test "a box clips at its overflow clip edge: an edge of it, moved out, on the axes that clip; paint containment on both, whatever the viewport takes (CSS Overflow 3 3.2, CSS Contain 2 3.4; GitHub #898, #958)" {
    const Style = platform.LayoutStyle;
    const Case = struct { overflow: [2]Style.Overflow = .{ .clip, .clip }, paint: bool = false, box: Style.ClipBox = .padding_box, margin: f32 = 0, edge: [2]f64 };
    // A 10x10 content box, 2 of padding and 3 of border around it, and 100x100 in it: its border box ends at 20.
    const cases = [_]Case{
        .{ .edge = .{ 17, 17 } },
        .{ .margin = 7, .edge = .{ 24, 24 } },
        .{ .box = .content_box, .margin = 7, .edge = .{ 22, 22 } },
        .{ .box = .border_box, .margin = 7, .edge = .{ 27, 27 } },
        .{ .overflow = .{ .clip, .visible }, .margin = 7, .edge = .{ 24, 105 } },
        .{ .overflow = .{ .visible, .clip }, .margin = 7, .edge = .{ 105, 24 } },
        .{ .overflow = .{ .hidden, .hidden }, .margin = 7, .edge = .{ 17, 17 } },
        .{ .overflow = .{ .visible, .visible }, .margin = 7, .edge = .{ 105, 105 } },
        .{ .overflow = .{ .visible, .visible }, .paint = true, .margin = 7, .edge = .{ 24, 24 } },
        .{ .overflow = .{ .clip, .visible }, .paint = true, .margin = 7, .edge = .{ 24, 24 } },
    };
    for (cases, 0..) |case, i| {
        errdefer std.debug.print("case {d}\n", .{i});
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        const around = try scrollBox(&f, body, .hidden);
        // Its border box ends where the container's padding box does.
        var style = relative(sized(test_tree.block(), 10, 10), .{ fixed(80), null, null, fixed(180) });
        style.padding = @splat(fixed(2));
        style.border = @splat(3);
        style.overflow_x, style.overflow_y = case.overflow;
        style.paint_containment = case.paint;
        style.overflow_clip_box = case.box;
        style.overflow_clip_margin = case.margin;
        const box = try f.tree.element(around, "div", style);
        const inner = try f.tree.element(box, "p", sized(test_tree.block(), 100, 100));
        f.start();
        // The box's own border edge is at 20 whatever is clipped.
        try expectScrollSize(&f, around, 180 + @max(20, case.edge[0]), 80 + @max(20, case.edge[1]));
        // A scroll container's end padding counts in its own.
        const own: f64 = if (case.overflow[0] == .hidden) 104 else 102;
        try expectScrollSize(&f, box, own, own);
        // Hits, in a tree where nothing clips but the box: 5 is its content's corner.
        var g = try Fixture.init();
        defer g.deinit();
        _, const page = try test_tree.page(&g.tree);
        style.inset = @splat(.{});
        const alone = try g.tree.element(page, "div", style);
        const child = try g.tree.element(alone, "p", sized(test_tree.block(), 100, 100));
        g.start();
        try testing.expectEqual(@as(?u64, child), try g.hit(case.edge[0] - 1, 6));
        try testing.expect((try g.hit(case.edge[0], 6)) != child);
        try testing.expectEqual(@as(?u64, child), try g.hit(6, case.edge[1] - 1));
        try testing.expect((try g.hit(6, case.edge[1])) != child);
        _ = inner;
    }
}

test "a line box counts in the scrollable overflow where the flow put it, whatever moves what is on it (CSS Overflow 3 3.3, as Chrome, Firefox and Safari; GitHub #647)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const overflows = [_]platform.LayoutStyle.Overflow{ .hidden, .visible };
    var text_boxes: [2]u64 = undefined;
    var atomic_boxes: [2]u64 = undefined;
    for (overflows, 0..) |overflow, o| {
        // 300 of block, then a line whose text is moved out of it.
        text_boxes[o] = try scrollBox(&f, body, overflow);
        _ = try f.tree.element(text_boxes[o], "div", sized(test_tree.block(), null, 300));
        const span = try f.tree.element(text_boxes[o], "span", relative(test_tree.inlineBox(), .{ fixed(-1000), null, null, fixed(-50) }));
        _ = try f.tree.text(span, "XX");
        // A line of one tall inline-block, moved up.
        atomic_boxes[o] = try scrollBox(&f, body, overflow);
        var atomic = relative(sized(test_tree.inlineBlock(), 10, 500), .{ fixed(-300), null, null, null });
        atomic.vertical_align = .{ .kind = .top };
        _ = try f.tree.element(atomic_boxes[o], "b", atomic);
    }
    f.start();
    for (0..overflows.len) |o| {
        try expectScrollSize(&f, text_boxes[o], 200, 310);
        try expectScrollSize(&f, atomic_boxes[o], 200, 500);
    }
}

test "a block in an inline box adds to the scrollable overflow what it adds beside it: the inline box itself has no box there (CSS 2 9.2.1.1, CSS Overflow 3 3.3; WPT css-overflow/scrollable-overflow-relative-positioned-block-in-inline.html; GitHub #647)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    // The line of the inline-block is 202 high (the baseline's descent).
    // Moved in the span or moved with it: with it, the span's own place on
    // the line counts too, as an inline box's always does.
    const Holder = enum { container, span, moved_span };
    const Case = struct { overflow: platform.LayoutStyle.Overflow, holder: Holder, height: f64 };
    const cases = [_]Case{
        .{ .overflow = .visible, .holder = .span, .height = 402 },
        .{ .overflow = .visible, .holder = .container, .height = 402 },
        .{ .overflow = .visible, .holder = .moved_span, .height = 702 },
        .{ .overflow = .hidden, .holder = .span, .height = 702 },
        .{ .overflow = .hidden, .holder = .container, .height = 702 },
        .{ .overflow = .hidden, .holder = .moved_span, .height = 702 },
    };
    const up: [4]?LayoutLength = .{ null, null, fixed(300), null };
    var boxes: [cases.len]u64 = undefined;
    for (cases, &boxes) |case, *box| {
        box.* = try scrollBox(&f, body, case.overflow);
        _ = try f.tree.element(box.*, "b", sized(test_tree.inlineBlock(), 10, 200));
        const holder = switch (case.holder) {
            .container => box.*,
            .span => try f.tree.element(box.*, "span", test_tree.inlineBox()),
            .moved_span => try f.tree.element(box.*, "span", relative(test_tree.inlineBox(), up)),
        };
        const plain = sized(test_tree.block(), 10, 500);
        _ = try f.tree.element(holder, "div", if (case.holder == .moved_span) plain else relative(plain, up));
    }
    f.start();
    for (cases, boxes) |case, box| {
        errdefer std.debug.print("{t}, in the {t}: ", .{ case.overflow, case.holder });
        try expectScrollSize(&f, box, 200, case.height);
    }
}

/// What a test puts in a box: an element with what is in it, or a text.
const Part = struct {
    style: platform.LayoutStyle = .{},
    name: []const u8 = "div",
    text: []const u8 = "",
    /// The element's own text, before its `parts` (`Paragraph`).
    content: []const u8 = "",
    parts: []const Part = &.{},
    /// Where the element's rectangles are (`Paragraph`); null: not asked.
    rects: ?[]const Rect = null,

    const Made = struct { node: u64, rects: []const Rect };

    fn add(self: Part, tree: *TestTree, parent: u64) !void {
        if (self.text.len > 0) {
            _ = try tree.text(parent, self.text);
            return;
        }
        const node = try tree.element(parent, self.name, self.style);
        for (self.parts) |part| try part.add(tree, node);
    }

    /// A span with `data`, whose text is in `rects`.
    fn span(data: []const u8, rects: []const Rect) Part {
        return .{ .name = "span", .style = test_tree.inlineBox(), .content = data, .rects = rects };
    }
};

fn lineHeight(style: platform.LayoutStyle, height: f64) platform.LayoutStyle {
    var s = style;
    s.line_height = .{ .kind = .length, .value = height };
    return s;
}

test "a scroll container is scrolled to the end of its in-flow and floated content, that content's margins and its own end padding with it; any other box counts neither (CSS Overflow 3 3.3; as Chrome 159 and Safari 27.3, and Firefox 161 for a scroll container; GitHub #839)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const Case = struct {
        what: []const u8,
        parts: []const Part,
        /// The box is 200x100 with its padding, 10 on each side.
        padding: f64 = 10,
        border: f64 = 0,
        line_height: ?f64 = null,
        /// Its height is its content's, up to 100.
        auto_height: bool = false,
        trims_end: bool = false,
        /// The scroll size of a hidden one and of a visible one; null where
        /// the last child has no area, which counts in Crane's own way there
        /// (docs/deviations.md, [ruling bst598-51]).
        scrolls: [2]f64,
        visible: ?[2]f64,
    };
    const plain = test_tree.block();
    const x: Part = .{ .text = "X" };
    const br: Part = .{ .name = "br", .style = test_tree.inlineBox() };
    const six_lines = [_]Part{ x, br, x, br, x, br, x, br, x, br, x };
    const tall_atomic: Part = .{ .name = "b", .style = sized(test_tree.inlineBlock(), 10, 200) };
    const wide_atomic: Part = .{ .name = "b", .style = withMargins(sized(test_tree.inlineBlock(), 300, 10), .{ 0, 50, 0, 0 }) };
    var top_atomic = withMargins(sized(test_tree.inlineBlock(), 30, 200), .{ 0, 0, 50, 0 });
    top_atomic.vertical_align = .{ .kind = .top };
    var absolute = withMargins(sized(plain, 300, 50), .{ 0, 20, 20, 0 });
    absolute.position = .absolute;
    absolute.inset[0] = fixed(150);
    absolute.inset[3] = fixed(0);
    var clears = plain;
    clears.clear = .both;
    var centred = sized(plain, 300, 20);
    centred.margin[1] = .{};
    centred.margin[3] = .{};
    var percent = sized(plain, 300, 150);
    percent.margin[1] = LayoutLength.percentage(10);
    percent.margin[2] = LayoutLength.percentage(10);
    const cases = [_]Case{
        .{ .what = "margins", .padding = 0, .scrolls = .{ 350, 130 }, .visible = .{ 200, 100 }, .parts = &.{.{ .style = withMargins(sized(plain, 100, 50), .{ 0, 250, 80, 0 }) }} },
        .{ .what = "a child past the content box", .scrolls = .{ 210, 110 }, .visible = .{ 200, 100 }, .parts = &.{.{ .style = sized(plain, 190, 90) }} },
        .{ .what = "a child past the padding box", .scrolls = .{ 230, 130 }, .visible = .{ 220, 120 }, .parts = &.{.{ .style = sized(plain, 210, 110) }} },
        .{ .what = "the same one, moved back", .scrolls = .{ 230, 130 }, .visible = .{ 200, 100 }, .parts = &.{.{ .style = relative(sized(plain, 210, 110), .{ fixed(-20), null, null, fixed(-20) }) }} },
        .{ .what = "inside its border", .border = 7, .scrolls = .{ 350, 200 }, .visible = .{ 310, 160 }, .parts = &.{.{ .style = withMargins(sized(plain, 300, 150), .{ 0, 30, 30, 0 }) }} },
        .{ .what = "up to a greatest height", .auto_height = true, .scrolls = .{ 200, 200 }, .visible = .{ 200, 160 }, .parts = &.{.{ .style = withMargins(sized(plain, 10, 150), .{ 0, 0, 30, 0 }) }} },
        .{ .what = "margins in percent", .scrolls = .{ 338, 188 }, .visible = .{ 310, 160 }, .parts = &.{.{ .style = percent }} },
        .{ .what = "auto margins", .scrolls = .{ 320, 100 }, .visible = .{ 310, 100 }, .parts = &.{.{ .style = centred }} },
        .{ .what = "a negative end margin", .scrolls = .{ 310, 100 }, .visible = .{ 310, 100 }, .parts = &.{.{ .style = withMargins(sized(plain, 300, 15), .{ 0, -40, 0, 0 }) }} },
        .{ .what = "a negative bottom margin", .scrolls = .{ 200, 160 }, .visible = .{ 200, 160 }, .parts = &.{.{ .style = withMargins(sized(plain, 100, 150), .{ 0, 0, -40, 0 }) }} },
        .{ .what = "the farthest of two", .scrolls = .{ 420, 100 }, .visible = .{ 360, 100 }, .parts = &.{ .{ .style = withMargins(sized(plain, 300, 10), .{ 0, 100, 0, 0 }) }, .{ .style = sized(plain, 350, 10) } } },
        .{ .what = "a child with no area", .scrolls = .{ 370, 100 }, .visible = .{ 320, 100 }, .parts = &.{.{ .style = withMargins(sized(plain, 300, 0), .{ 0, 50, 0, 0 }) }} },
        .{ .what = "a margin alone", .scrolls = .{ 200, 170 }, .visible = .{ 200, 100 }, .parts = &.{.{ .style = withMargins(plain, .{ 0, 0, 150, 0 }) }} },
        .{ .what = "margins that collapse into one", .scrolls = .{ 200, 170 }, .visible = null, .parts = &.{ .{ .style = withMargins(plain, .{ 150, 0, 150, 0 }) }, .{ .style = withMargins(plain, .{ 20, 0, 20, 0 }) } } },
        .{ .what = "a grandchild's bottom margin, the child's too", .scrolls = .{ 200, 200 }, .visible = .{ 200, 160 }, .parts = &.{.{ .style = plain, .parts = &.{.{ .style = withMargins(sized(plain, 100, 150), .{ 0, 0, 30, 0 }) }} }} },
        .{ .what = "a grandchild's end margin", .scrolls = .{ 200, 100 }, .visible = .{ 200, 100 }, .parts = &.{.{ .style = plain, .parts = &.{.{ .style = withMargins(sized(plain, 100, 20), .{ 0, 300, 0, 0 }) }} }} },
        .{ .what = "what reaches out of a child", .scrolls = .{ 310, 160 }, .visible = .{ 310, 160 }, .parts = &.{.{ .style = sized(plain, null, 20), .parts = &.{.{ .style = sized(plain, 300, 150) }} }} },
        .{ .what = "an absolutely positioned one", .scrolls = .{ 300, 200 }, .visible = .{ 300, 200 }, .parts = &.{.{ .style = absolute }} },
        .{ .what = "a float", .scrolls = .{ 350, 200 }, .visible = .{ 310, 160 }, .parts = &.{.{ .style = floated(withMargins(sized(plain, 300, 150), .{ 0, 30, 30, 0 }), .left) }} },
        .{ .what = "a float in a child", .scrolls = .{ 200, 160 }, .visible = .{ 200, 160 }, .parts = &.{.{ .style = sized(plain, null, 20), .parts = &.{.{ .style = floated(withMargins(sized(plain, 50, 150), .{ 0, 0, 30, 0 }), .left) }} }} },
        .{ .what = "a child that clears a float", .scrolls = .{ 200, 200 }, .visible = null, .parts = &.{ .{ .style = floated(withMargins(sized(plain, 20, 150), .{ 0, 0, 30, 0 }), .left) }, .{ .style = clears } } },
        .{ .what = "a last margin that margin-trim discards", .trims_end = true, .scrolls = .{ 200, 170 }, .visible = .{ 200, 160 }, .parts = &.{.{ .style = withMargins(sized(plain, 30, 150), .{ 0, 0, 40, 0 }) }} },
        .{ .what = "lines", .line_height = 40, .scrolls = .{ 200, 260 }, .visible = .{ 200, 250 }, .parts = &six_lines },
        .{ .what = "lines that reach out of a child", .scrolls = .{ 200, 250 }, .visible = .{ 200, 250 }, .parts = &.{.{ .style = lineHeight(sized(plain, null, 20), 40), .parts = &six_lines }} },
        .{ .what = "a line of a tall inline-block, its strut under it", .line_height = 30, .scrolls = .{ 200, 232 }, .visible = .{ 200, 222 }, .parts = &.{tall_atomic} },
        .{ .what = "the same line, out of a child", .scrolls = .{ 200, 222 }, .visible = .{ 200, 222 }, .parts = &.{.{ .style = lineHeight(sized(plain, null, 20), 30), .parts = &.{tall_atomic} }} },
        .{ .what = "a line with an inline-block's margins below", .line_height = 0, .scrolls = .{ 200, 270 }, .visible = .{ 200, 260 }, .parts = &.{.{ .name = "b", .style = top_atomic }} },
        .{ .what = "a line with an inline-block's margins beside", .line_height = 0, .scrolls = .{ 370, 100 }, .visible = .{ 360, 100 }, .parts = &.{wide_atomic} },
        .{ .what = "the same line, out of a child", .scrolls = .{ 360, 100 }, .visible = .{ 360, 100 }, .parts = &.{.{ .style = lineHeight(plain, 0), .parts = &.{wide_atomic} }} },
        .{ .what = "the same line, after a block", .line_height = 0, .scrolls = .{ 360, 100 }, .visible = .{ 360, 100 }, .parts = &.{ .{ .style = sized(plain, null, 5) }, wide_atomic } },
        .{ .what = "a line with an inline box's margin", .line_height = 0, .scrolls = .{ 470, 100 }, .visible = .{ 460, 100 }, .parts = &.{.{ .name = "span", .style = withMargins(test_tree.inlineBox(), .{ 0, 100, 0, 0 }), .parts = &.{wide_atomic} }} },
        .{ .what = "an inline box's margin, on its last line", .scrolls = .{ 330, 100 }, .visible = .{ 320, 100 }, .parts = &.{.{ .name = "span", .style = withMargins(test_tree.inlineBox(), .{ 0, 300, 0, 0 }), .parts = &.{ .{ .text = "XXXXXX" }, br, x } }} },
        .{ .what = "a block in an inline box", .line_height = 0, .scrolls = .{ 310, 200 }, .visible = .{ 310, 160 }, .parts = &.{.{ .name = "span", .style = test_tree.inlineBox(), .parts = &.{.{ .style = withMargins(sized(plain, 300, 150), .{ 0, 30, 30, 0 }) }} }} },
    };
    const overflows = [_]platform.LayoutStyle.Overflow{ .hidden, .auto, .scroll, .visible, .clip };
    var boxes: [cases.len][overflows.len]u64 = undefined;
    for (cases, &boxes) |case, *row| for (overflows, row) |overflow, *box| {
        var style = relative(sized(plain, 200, 100), .{ null, null, null, null });
        style.box_sizing = .border_box;
        style.padding = @splat(fixed(case.padding));
        style.border = @splat(case.border);
        if (case.line_height) |height| style = lineHeight(style, height);
        if (case.auto_height) {
            style.height = .{};
            style.max_height = fixed(100);
        }
        style.margin_trim_block_end = case.trims_end;
        // Below what reaches out of the one before it, floats too.
        style.margin[2] = fixed(900);
        style.overflow_x = overflow;
        style.overflow_y = overflow;
        box.* = try f.tree.element(body, "div", style);
        for (case.parts) |part| try part.add(&f.tree, box.*);
    };
    f.start();
    var wrong: usize = 0;
    for (cases, boxes) |case, row| for (overflows, row) |overflow, box| {
        const scrolls = overflow != .visible and overflow != .clip;
        const expected = if (scrolls) case.scrolls else case.visible orelse continue;
        expectScrollSize(&f, box, expected[0], expected[1]) catch {
            std.debug.print("  {s}, overflow {t}\n", .{ case.what, overflow });
            wrong += 1;
        };
    };
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "a box with overflow: clip on an axis adds nothing past its padding box there, and nothing at all when what is left has no area (CSS Overflow 3 3.3 `clipped to their overflow clip edge`; as Chrome 159, Firefox 161 and Safari 27.3; GitHub #839)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const Case = struct { size: [2]f64, clips_x: bool = true, clips_y: bool = true, frame: f64 = 0, expected: [2]f64 };
    const cases = [_]Case{
        .{ .size = .{ 10, 10 }, .expected = .{ 510, 310 } },
        .{ .size = .{ 0, 0 }, .expected = .{ 200, 100 } },
        .{ .size = .{ 10, 10 }, .clips_y = false, .expected = .{ 510, 400 } },
        .{ .size = .{ 10, 10 }, .clips_x = false, .expected = .{ 600, 310 } },
        .{ .size = .{ 0, 10 }, .clips_y = false, .expected = .{ 200, 100 } },
        .{ .size = .{ 0, 10 }, .clips_x = false, .expected = .{ 600, 310 } },
        .{ .size = .{ 10, 10 }, .frame = 5, .expected = .{ 530, 330 } },
    };
    const overflows = [_]platform.LayoutStyle.Overflow{ .hidden, .visible, .clip };
    var boxes: [cases.len][overflows.len][2]u64 = undefined;
    for (cases, &boxes) |case, *row| for (overflows, row) |overflow, *pair| {
        pair[0] = try scrollBox(&f, body, overflow);
        var style = relative(sized(test_tree.block(), case.size[0], case.size[1]), .{ fixed(300), null, null, fixed(500) });
        style.padding = @splat(fixed(case.frame));
        style.border = @splat(case.frame);
        if (case.clips_x) style.overflow_x = .clip;
        if (case.clips_y) style.overflow_y = .clip;
        pair[1] = try f.tree.element(pair[0], "div", style);
        _ = try f.tree.element(pair[1], "div", sized(test_tree.block(), 100, 100));
    };
    // Its own scroll size is its contents', as a visible box's is; what it
    // does not contain is not clipped by it.
    const around = try scrollBox(&f, body, .hidden);
    var still = sized(test_tree.block(), 10, 10);
    still.overflow_x = .clip;
    still.overflow_y = .clip;
    const clipping = try f.tree.element(around, "div", still);
    var absolute = sized(test_tree.block(), 10, 10);
    absolute.position = .absolute;
    absolute.inset[0] = fixed(150);
    absolute.inset[3] = fixed(300);
    _ = try f.tree.element(clipping, "div", absolute);
    f.start();
    var wrong: usize = 0;
    for (cases, boxes, 0..) |case, row, i| for (overflows, row) |overflow, pair| {
        expectScrollSize(&f, pair[0], case.expected[0], case.expected[1]) catch {
            std.debug.print("  case {d}, overflow {t}\n", .{ i, overflow });
            wrong += 1;
        };
        try expectScrollSize(&f, pair[1], 100 + case.frame, 100 + case.frame);
    };
    try testing.expectEqual(@as(usize, 0), wrong);
    try expectScrollSize(&f, around, 310, 160);
}

/// `style` in a right-to-left element: what inherits its direction has it too.
fn rightToLeft(style: platform.LayoutStyle) platform.LayoutStyle {
    var s = style;
    s.direction = .rtl;
    return s;
}

test "a right-to-left box is scrolled to what reaches out of it to the left, to the end of its content there, and to nothing on its right (CSS Overflow 3 3.3 `unreachable scrollable overflow region`; as Chrome 159, Firefox 161 and Safari 27.3; GitHub #895)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const Case = struct {
        what: []const u8,
        part: Part,
        /// The scroll width of a hidden box, 200 wide with 10 of padding, and
        /// of a visible one.
        scrolls: f64,
        visible: f64,
    };
    const plain = rightToLeft(test_tree.block());
    var absolute = sized(plain, 20, 20);
    absolute.position = .absolute;
    var off_left = absolute;
    off_left.inset[3] = fixed(-80);
    var off_right = absolute;
    off_right.inset[1] = fixed(-80);
    var hides = sized(test_tree.block(), 300, 20);
    hides.overflow_x = .hidden;
    hides.overflow_y = .hidden;
    var clips = sized(plain, 100, 10);
    clips.overflow_x = .clip;
    clips.overflow_y = .clip;
    var no_wrap = rightToLeft(lineHeight(test_tree.inlineBox(), 0));
    no_wrap.text_wrap_mode = .nowrap;
    const cases = [_]Case{
        .{ .what = "a block, a margin to its left", .scrolls = 370, .visible = 310, .part = .{ .style = withMargins(sized(plain, 300, 20), .{ 0, 0, 0, 50 }) } },
        .{ .what = "a block, a margin to its right", .scrolls = 370, .visible = 360, .part = .{ .style = withMargins(sized(plain, 300, 20), .{ 0, 50, 0, 0 }) } },
        .{ .what = "a block in the box", .scrolls = 200, .visible = 200, .part = .{ .style = sized(plain, 100, 20) } },
        .{ .what = "an absolutely positioned one past the left edge", .scrolls = 280, .visible = 280, .part = .{ .style = off_left } },
        .{ .what = "an absolutely positioned one past the right edge", .scrolls = 200, .visible = 200, .part = .{ .style = off_right } },
        .{ .what = "a grandchild", .scrolls = 310, .visible = 310, .part = .{ .style = sized(plain, 50, 20), .parts = &.{.{ .style = sized(plain, 300, 20) }} } },
        .{ .what = "a block moved to the left", .scrolls = 260, .visible = 260, .part = .{ .style = relative(sized(plain, 150, 20), .{ null, null, null, fixed(-100) }) } },
        .{ .what = "a left-to-right scroll container", .scrolls = 320, .visible = 310, .part = .{ .style = hides, .parts = &.{.{ .style = sized(test_tree.block(), 900, 5) }} } },
        .{ .what = "what reaches out of a left-to-right child", .scrolls = 200, .visible = 200, .part = .{ .style = sized(test_tree.block(), 50, 20), .parts = &.{.{ .style = sized(test_tree.block(), 300, 5) }} } },
        .{ .what = "a box that clips", .scrolls = 200, .visible = 200, .part = .{ .style = clips, .parts = &.{.{ .style = sized(plain, 300, 20) }} } },
        .{ .what = "a float to the right", .scrolls = 350, .visible = 310, .part = .{ .style = floated(withMargins(sized(plain, 300, 20), .{ 0, 0, 0, 30 }), .right) } },
        .{ .what = "a float to the left", .scrolls = 200, .visible = 200, .part = .{ .style = floated(withMargins(sized(plain, 300, 20), .{ 0, 30, 0, 0 }), .left) } },
        .{ .what = "an inline-block", .scrolls = 390, .visible = 380, .part = .{ .name = "b", .style = withMargins(sized(rightToLeft(test_tree.inlineBlock()), 300, 10), .{ 0, 30, 0, 40 }) } },
        .{ .what = "text that does not wrap", .scrolls = 320, .visible = 310, .part = .{ .name = "span", .style = no_wrap, .parts = &.{.{ .text = "XXXXXXXXXXXXXXXXXXXXXXXXXXXXXX" }} } },
    };
    const overflows = [_]platform.LayoutStyle.Overflow{ .hidden, .auto, .visible, .clip };
    var boxes: [cases.len][overflows.len]u64 = undefined;
    for (cases, &boxes) |case, *row| for (overflows, row) |overflow, *box| {
        var style = rightToLeft(lineHeight(relative(sized(test_tree.block(), 200, 100), .{ null, null, null, null }), 0));
        style.box_sizing = .border_box;
        style.padding = @splat(fixed(10));
        style.margin[2] = fixed(900);
        style.overflow_x = overflow;
        style.overflow_y = overflow;
        box.* = try f.tree.element(body, "div", style);
        try case.part.add(&f.tree, box.*);
    };
    f.start();
    var wrong: usize = 0;
    for (cases, boxes) |case, row| for (overflows, row) |overflow, box| {
        expectScrollSize(&f, box, if (overflow == .visible or overflow == .clip) case.visible else case.scrolls, 100) catch {
            std.debug.print("  {s}, overflow {t}\n", .{ case.what, overflow });
            wrong += 1;
        };
    };
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "a direction is along the lines: a vertical box with a right-to-left one is scrolled to the left where its first line is at the right (CSS Writing Modes 4 2.1; GitHub #895, #1431)" {
    const Mode = platform.LayoutStyle.WritingMode;
    for ([_]struct { Mode, f64 }{ .{ .horizontal_tb, 230 }, .{ .vertical_rl, 230 }, .{ .vertical_lr, 260 }, .{ .sideways_rl, 230 }, .{ .sideways_lr, 260 } }) |case| {
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        const box = try scrollBox(&f, body, .hidden);
        f.tree.at(box).style.direction = .rtl;
        f.tree.at(box).style.writing_mode = case[0];
        for ([_]f64{ -30, 250 }) |x| {
            var child = sized(test_tree.block(), 10, 10);
            child.position = .absolute;
            child.inset[0] = fixed(0);
            child.inset[3] = fixed(x);
            _ = try f.tree.element(box, "div", child);
        }
        f.start();
        errdefer std.debug.print("{t}: ", .{case[0]});
        try expectScrollSize(&f, box, case[1], 100);
    }
}

test "a text that is combined is one letter of a line that goes down, a square of an em, whatever is in it (CSS Writing Modes 4 9.1; GitHub #1431)" {
    for ([_][]const u8{ "12", "1", "abcdef" }) |text| {
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        var line = test_tree.block();
        line.writing_mode = .vertical_rl;
        line.letters = .mixed;
        line.font_size = 20;
        const p = try f.tree.element(body, "p", line);
        _ = try f.tree.text(p, "x");
        var one = test_tree.inlineBox();
        one.writing_mode = .vertical_rl;
        one.letters = .mixed;
        one.font_size = 20;
        one.combines = true;
        const date = try f.tree.element(p, "b", one);
        _ = try f.tree.text(date, text);
        f.start();
        const alone = f.layout.layoutBox(TestTree.document, .{ .id = date }).?;
        errdefer std.debug.print("{s}: {any}\n", .{ text, alone.offset });
        try testing.expectEqual(20, alone.offset.height);
    }
}

test "a combined text is in the narrow letters that its font has for as many, where all of them stand in the square then (CSS Writing Modes 4 9.1.3; GitHub #1431)" {
    const TestFonts = @import("page_fonts.zig").TestFonts;
    // Two of an em, or of a half where two are combined; for three the font has none that are narrow enough, and for four it has.
    var fonts: [4]TestFonts = undefined;
    for (&fonts, [_]u16{ 2048, 1024, 900, 512 }) |*one, units| one.init(&.{.{ .units = units }});
    defer for (&fonts) |*one| one.deinit();
    for (&fonts[0].fonts.narrow, fonts[1..]) |*narrow, *one| narrow.* = &one.fonts;
    for ([_]struct { []const u8, f64 }{ .{ "1", 20 }, .{ "12", 20 }, .{ " 12 ", 20 }, .{ "123", 60 }, .{ "1234", 20 }, .{ "12345", 100 }, .{ "1\u{301}2", 20 } }) |case| {
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        var line = test_tree.block();
        line.writing_mode = .vertical_rl;
        line.font_size = 20;
        line.fonts = &fonts[0].fonts;
        const p = try f.tree.element(body, "p", line);
        var one = test_tree.inlineBox();
        one.writing_mode = .vertical_rl;
        one.font_size = 20;
        one.fonts = &fonts[0].fonts;
        one.combines = true;
        const text = try f.tree.text(try f.tree.element(p, "b", one), case[0]);
        f.start();
        errdefer std.debug.print("{s}\n", .{case[0]});
        try testing.expectEqual(case[1], (try f.rect(text)).width);
    }
}

test "a page scrolls to the left when its body is right-to-left, whatever its html is (CSS Writing Modes 4 8, the principal writing mode; as Chrome 159 and Firefox 161, and Safari 27.3 where the two are the same; GitHub #895)" {
    const Direction = platform.LayoutStyle.Direction;
    for ([_]struct { Direction, Direction, f64 }{
        .{ .rtl, .rtl, 900 },
        .{ .ltr, .rtl, 900 },
        .{ .rtl, .ltr, 950 },
        .{ .ltr, .ltr, 950 },
    }) |case| {
        var f = try Fixture.init();
        defer f.deinit();
        const html, const body = try test_tree.page(&f.tree);
        f.tree.at(html).style.direction = case[0];
        f.tree.at(body).style.direction = case[1];
        var wide = withMargins(sized(test_tree.block(), 900, 20), .{ 0, 0, 0, 50 });
        wide.direction = case[1];
        _ = try f.tree.element(body, "div", wide);
        f.start();
        errdefer std.debug.print("html {t}, body {t}\n", .{ case[0], case[1] });
        try expectScrollSize(&f, html, case[2], 600);
        // The body is the viewport's width, its own scroll size its own.
        try testing.expectEqual(case[2], f.layout.layoutBox(TestTree.document, .{ .id = body }).?.scroll_width);
    }
}

test "the lines of the root element begin where its body's do, whatever it says itself (CSS Writing Modes 4 8; GitHub #1431)" {
    const Direction = platform.LayoutStyle.Direction;
    for ([_]struct { Direction, Direction, bool, f64 }{ .{ .ltr, .rtl, false, 700 }, .{ .rtl, .ltr, false, 0 }, .{ .rtl, .rtl, false, 700 }, .{ .ltr, .rtl, true, 0 } }) |case| {
        var f = try Fixture.init();
        defer f.deinit();
        const html, const body = try test_tree.page(&f.tree);
        f.tree.at(html).style.direction = case[0];
        f.tree.at(html).style.contained = case[2];
        // "If all of the above have a computed value other than 'auto', the values are said to be 'over-constrained'": one side of it is what it comes to, by the
        // direction of what it is in (CSS 2 10.3.3).
        f.tree.at(body).style = sized(test_tree.block(), 100, 20);
        f.tree.at(body).style.direction = case[1];
        f.start();
        errdefer std.debug.print("html {t}, body {t}\n", .{ case[0], case[1] });
        try testing.expectEqual(case[3], (try f.rect(body)).x);
    }
    // What the root element is in begins there too.
    var f = try Fixture.init();
    defer f.deinit();
    const html, const body = try test_tree.page(&f.tree);
    f.tree.at(html).style = sized(test_tree.block(), 900, 20);
    f.tree.at(body).style.direction = .rtl;
    f.start();
    try testing.expectEqual(-100, (try f.rect(html)).x);
    try testing.expectEqual(0, f.layout.scrollPosition(TestTree.document, TestTree.document).x);
    try expectScrollSize(&f, html, 900, 600);
}

test "a right-to-left page's scroll positions run from 0 to the left, as far as it has something there; a left-to-right one's to the right (CSSOM View 6 `scroll an element`; GitHub #895)" {
    for ([_]struct { platform.LayoutStyle.Direction, [3]f64 }{ .{ .rtl, .{ -50, 0, -100 } }, .{ .ltr, .{ 0, 50, 0 } } }) |case| {
        var f = try Fixture.init();
        defer f.deinit();
        const html, const body = try test_tree.page(&f.tree);
        f.tree.at(html).style.direction = case[0];
        f.tree.at(body).style.direction = case[0];
        var wide = sized(test_tree.block(), 900, 2000);
        wide.direction = case[0];
        const box = try f.tree.element(body, "div", wide);
        f.start();
        const at_rest = (try f.rect(box)).x;
        for ([_]f64{ -50, 50, -500 }, case[1]) |to, expected| {
            errdefer std.debug.print("{t}, scrolled to {d}\n", .{ case[0], to });
            f.layout.setScrollPosition(TestTree.document, TestTree.document, .{ .x = to, .y = 10 }, .instant);
            const position = f.layout.scrollPosition(TestTree.document, TestTree.document);
            try testing.expectEqual(expected, position.x);
            try testing.expectEqual(@as(f64, 10), position.y);
            try testing.expectEqual(at_rest - expected, (try f.rect(box)).x);
        }
    }
}

/// One paragraph of a line test: 180 wide, its lines 20 high, its text 10.
const Paragraph = struct {
    what: []const u8,
    parts: []const Part,
    height: f64,
    scroll_width: f64 = 180,
    /// What its text and its spans have besides.
    collapse: platform.LayoutStyle.WhiteSpaceCollapse = .collapse,
    wrap: platform.LayoutStyle.TextWrapMode = .wrap,
    text_align: platform.LayoutStyle.TextAlign = .start,
    indent: f64 = 0,

    fn styled(self: Paragraph, style: platform.LayoutStyle) platform.LayoutStyle {
        var s = lineHeight(style, 20);
        s.white_space_collapse = self.collapse;
        s.text_wrap_mode = self.wrap;
        s.text_align = self.text_align;
        return s;
    }

    /// `part` with the paragraph's inherited values on what stands in lines.
    fn make(self: Paragraph, part: Part, tree: *TestTree, parent: u64, made: *std.ArrayList(Part.Made)) !void {
        if (part.text.len > 0) {
            _ = try tree.text(parent, part.text);
            return;
        }
        const node = try tree.element(parent, part.name, if (part.style.float == .none) self.styled(part.style) else part.style);
        if (part.rects) |rects| try made.append(testing.allocator, .{ .node = node, .rects = rects });
        if (part.content.len > 0) _ = try tree.text(node, part.content);
        for (part.parts) |inner| try self.make(inner, tree, node, made);
    }
};

/// Lays out each paragraph, alone in a formatting context, and compares.
fn expectParagraphs(cases: []const Paragraph) !void {
    var wrong: usize = 0;
    for (cases) |case| {
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        var root_style = test_tree.block();
        root_style.display = .{ .outer = .block, .inner = .flow_root };
        const context = try f.tree.element(body, "div", root_style);
        var style = case.styled(sized(test_tree.block(), 180, null));
        style.text_indent = fixed(case.indent);
        const box = try f.tree.element(context, "p", style);
        var made: std.ArrayList(Part.Made) = .empty;
        defer made.deinit(testing.allocator);
        for (case.parts) |part| try case.make(part, &f.tree, box, &made);
        f.start();
        const metrics = f.layout.layoutBox(TestTree.document, .{ .id = box }).?;
        var same = @abs(metrics.offset.height - case.height) < 0.01 and metrics.scroll_width == case.scroll_width;
        if (!same) std.debug.print("{s}: {d} high, {d} to scroll; {d} and {d} expected\n", .{ case.what, metrics.offset.height, metrics.scroll_width, case.height, case.scroll_width });
        for (made.items, 0..) |one, i| {
            const rects = try f.layout.clientRects(TestTree.document, .{ .id = one.node }, testing.allocator);
            defer testing.allocator.free(rects);
            var as_expected = rects.len == one.rects.len;
            if (as_expected) for (rects, one.rects) |actual, expected| {
                if (@abs(actual.x - expected.x) > 0.01 or @abs(actual.y - expected.y) > 0.01 or @abs(actual.width - expected.width) > 0.01 or @abs(actual.height - expected.height) > 0.01) as_expected = false;
            };
            if (as_expected) continue;
            same = false;
            std.debug.print("{s}: box {d} is at", .{ case.what, i });
            for (rects) |r| std.debug.print(" {d},{d} {d}x{d}", .{ r.x, r.y, r.width, r.height });
            std.debug.print(", expected at", .{});
            for (one.rects) |r| std.debug.print(" {d},{d} {d}x{d}", .{ r.x, r.y, r.width, r.height });
            std.debug.print("\n", .{});
        }
        if (!same) wrong += 1;
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

fn xywh(x: f64, y: f64, width: f64, height: f64) Rect {
    return .{ .x = x, .y = y, .width = width, .height = height };
}

/// A float 15 high, or with no height to speak of, and where it is.
fn floatAt(side: platform.LayoutStyle.Float, width: f64, rects: []const Rect) Part {
    return .{ .style = floated(sized(test_tree.block(), width, 15), side), .rects = rects };
}

test "a float that does not fit beside the text before it goes below that line, with those after it; one that does stays on it, the space before it not counted (CSS 2 9.5.1; as Chrome 159, Firefox 161 and Safari 27.3; GitHub #896)" {
    const fifteen = "XXXXXXXXXXXXXXX";
    var clearing = floated(sized(test_tree.block(), 20, 15), .left);
    clearing.clear = .left;
    const pulled = withMargins(floated(sized(test_tree.block(), 100, 15), .left), .{ 0, 0, 0, -60 });
    var break_clear = test_tree.inlineBox();
    break_clear.clear = .left;
    const atomic = sized(test_tree.inlineBlock(), 150, 50);
    try expectParagraphs(&.{
        .{ .what = "wider than the line", .height = 20, .scroll_width = 300, .parts = &.{ .span("X", &.{xywh(0, 5, 10, 10)}), floatAt(.left, 300, &.{xywh(0, 20, 300, 15)}), .span("X", &.{xywh(10, 5, 10, 10)}) } },
        .{ .what = "wider than the rest", .height = 20, .parts = &.{ .span(fifteen, &.{xywh(0, 5, 150, 10)}), floatAt(.left, 100, &.{xywh(0, 20, 100, 15)}), .span("X", &.{xywh(150, 5, 10, 10)}) } },
        .{ .what = "to the right", .height = 20, .parts = &.{ .span(fifteen, &.{xywh(0, 5, 150, 10)}), floatAt(.right, 100, &.{xywh(80, 20, 100, 15)}), .span("X", &.{xywh(150, 5, 10, 10)}) } },
        .{ .what = "as wide as the rest", .height = 20, .parts = &.{ .span("XX", &.{xywh(150, 5, 20, 10)}), floatAt(.left, 150, &.{xywh(0, 0, 150, 15)}), .span("X", &.{xywh(170, 5, 10, 10)}) } },
        .{ .what = "as wide as the rest but for a space", .height = 40, .parts = &.{ .span("XXXXXXXXXX ", &.{xywh(80, 5, 100, 10)}), floatAt(.left, 80, &.{xywh(0, 0, 80, 15)}), .span("X", &.{xywh(0, 25, 10, 10)}) } },
        .{ .what = "one after it that would fit", .height = 20, .parts = &.{ .span(fifteen, &.{xywh(0, 5, 150, 10)}), floatAt(.left, 100, &.{xywh(0, 20, 100, 15)}), floatAt(.right, 20, &.{xywh(160, 20, 20, 15)}), .span("X", &.{xywh(150, 5, 10, 10)}) } },
        .{ .what = "one before it that fits", .height = 20, .parts = &.{ .span("XXXXX", &.{xywh(100, 5, 50, 10)}), floatAt(.left, 100, &.{xywh(0, 0, 100, 15)}), floatAt(.left, 100, &.{xywh(0, 20, 100, 15)}), .span("X", &.{xywh(150, 5, 10, 10)}) } },
        .{ .what = "the lines after it are beside it", .height = 40, .parts = &.{ .span(fifteen, &.{xywh(0, 5, 150, 10)}), floatAt(.left, 100, &.{xywh(0, 20, 100, 15)}), .span(" XX XX XX", &.{ xywh(150, 5, 30, 10), xywh(100, 25, 50, 10) }) } },
        .{ .what = "in an inline box", .height = 20, .parts = &.{ .span(fifteen, &.{xywh(0, 5, 150, 10)}), .{ .name = "span", .style = test_tree.inlineBox(), .content = "X", .rects = &.{xywh(150, 5, 10, 10)}, .parts = &.{floatAt(.left, 100, &.{xywh(0, 20, 100, 15)})} } } },
        .{ .what = "in a word that goes to the next line", .height = 40, .parts = &.{ .span("XXX XXXXXXXXXXXX", &.{ xywh(0, 5, 30, 10), xywh(30, 25, 120, 10) }), floatAt(.left, 30, &.{xywh(0, 20, 30, 15)}), .span("XXX", &.{xywh(150, 25, 30, 10)}) } },
        .{ .what = "in a word that goes to the next line for it", .height = 40, .parts = &.{ .span("XX XXX", &.{ xywh(0, 5, 20, 10), xywh(20, 25, 30, 10) }), floatAt(.left, 20, &.{xywh(0, 20, 20, 15)}), .span("XXXXXXXXXXXX", &.{xywh(50, 25, 120, 10)}) } },
        .{ .what = "that clears it", .height = 40, .parts = &.{ .span(fifteen, &.{xywh(0, 5, 150, 10)}), floatAt(.left, 100, &.{xywh(0, 20, 100, 15)}), .{ .name = "br", .style = test_tree.inlineBox() }, .span("X", &.{xywh(100, 25, 10, 10)}), .{ .style = clearing, .rects = &.{xywh(0, 35, 20, 15)} } } },
        .{ .what = "with a <br> that clears it", .height = 55, .parts = &.{ .span(fifteen, &.{xywh(0, 5, 150, 10)}), floatAt(.left, 100, &.{xywh(0, 20, 100, 15)}), .{ .name = "br", .style = break_clear }, .span("X", &.{xywh(0, 40, 10, 10)}) } },
        .{ .what = "with a negative margin that makes it fit", .height = 20, .parts = &.{ .span("XXXXXXXXXXXXX", &.{xywh(40, 5, 130, 10)}), .{ .style = pulled, .rects = &.{xywh(-60, 0, 100, 15)} }, .span("X", &.{xywh(170, 5, 10, 10)}) } },
        .{ .what = "after text that does not wrap", .wrap = .nowrap, .height = 20, .scroll_width = 210, .parts = &.{ .span("XXXXXXXXXX XXXXXXXXX", &.{xywh(0, 5, 200, 10)}), floatAt(.left, 10, &.{xywh(0, 20, 10, 15)}), .span("X", &.{xywh(200, 5, 10, 10)}) } },
        .{ .what = "below a tall line", .height = 57, .parts = &.{ .{ .name = "b", .style = atomic, .rects = &.{xywh(0, 0, 150, 50)} }, floatAt(.left, 100, &.{xywh(0, 57, 100, 15)}), .span("X", &.{xywh(150, 42, 10, 10)}) } },
        .{ .what = "on the line after a tall one", .height = 77, .parts = &.{ .{ .name = "b", .style = atomic, .rects = &.{xywh(0, 0, 150, 50)} }, .{ .name = "br", .style = test_tree.inlineBox() }, .span("X", &.{xywh(30, 62, 10, 10)}), floatAt(.left, 30, &.{xywh(0, 57, 30, 15)}) } },
    });
}

test "a line whose first word has no room beside a float begins below it, in a block that wraps its lines (CSS 2 9.5 `shifted downward until either some content fits or there are no more floats present`; as Chrome 159, Firefox 161 and Safari 27.3; GitHub #896)" {
    const twelve = "XXXXXXXXXXXX";
    var padded = test_tree.inlineBox();
    padded.padding[3] = fixed(60);
    try expectParagraphs(&.{
        .{ .what = "a word", .height = 35, .parts = &.{ floatAt(.left, 100, &.{xywh(0, 0, 100, 15)}), .span(twelve, &.{xywh(0, 20, 120, 10)}) } },
        .{ .what = "a float with no room beside it", .height = 35, .scroll_width = 300, .parts = &.{ floatAt(.left, 300, &.{xywh(0, 0, 300, 15)}), .span("X", &.{xywh(0, 20, 10, 10)}) } },
        .{ .what = "an inline-block", .height = 35, .parts = &.{ floatAt(.right, 100, &.{xywh(80, 0, 100, 15)}), .{ .name = "b", .style = sized(test_tree.inlineBlock(), 120, 10), .rects = &.{xywh(0, 18, 120, 10)} } } },
        .{ .what = "below two", .height = 50, .parts = &.{ floatAt(.left, 100, &.{xywh(0, 0, 100, 15)}), floatAt(.left, 110, &.{xywh(0, 15, 110, 15)}), .span(twelve, &.{xywh(0, 35, 120, 10)}) } },
        .{ .what = "a second word", .height = 40, .parts = &.{ floatAt(.left, 100, &.{xywh(0, 0, 100, 15)}), .span("XX XXXXXXXXXXXX", &.{ xywh(100, 5, 20, 10), xywh(0, 25, 120, 10) }) } },
        .{ .what = "an indent", .indent = 50, .height = 35, .parts = &.{ floatAt(.left, 100, &.{xywh(0, 0, 100, 15)}), .span("XXXX", &.{xywh(50, 20, 40, 10)}) } },
        .{ .what = "an inline box's padding", .height = 35, .parts = &.{ floatAt(.left, 100, &.{xywh(0, 0, 100, 15)}), .{ .name = "span", .style = padded, .content = "XXX", .rects = &.{xywh(0, 20, 90, 10)} } } },
        .{ .what = "a word of two boxes", .height = 35, .parts = &.{ floatAt(.left, 100, &.{xywh(0, 0, 100, 15)}), .span("XXXXX", &.{xywh(0, 20, 50, 10)}), .span("XXXXX", &.{xywh(50, 20, 50, 10)}) } },
        .{ .what = "a word with a float in it, which stays beside it", .height = 20, .scroll_width = 200, .parts = &.{ .span(twelve, &.{xywh(30, 5, 120, 10)}), floatAt(.left, 30, &.{xywh(0, 0, 30, 15)}), .span("XXXXX", &.{xywh(150, 5, 50, 10)}) } },
        .{ .what = "the same after another word", .height = 40, .scroll_width = 200, .parts = &.{ .span("XXX XXXXXXXXXXXX", &.{ xywh(0, 5, 30, 10), xywh(30, 25, 120, 10) }), floatAt(.left, 30, &.{xywh(0, 20, 30, 15)}), .span("XXXXX", &.{xywh(150, 25, 50, 10)}) } },
        .{ .what = "a block that does not wrap", .wrap = .nowrap, .height = 20, .scroll_width = 220, .parts = &.{ floatAt(.left, 100, &.{xywh(0, 0, 100, 15)}), .span(twelve, &.{xywh(100, 5, 120, 10)}) } },
    });
}

test "a line with no room beside a float is beside it no more below it, whatever the heights are (CSS 2 9.5; GitHub #1126)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var context = sized(test_tree.block(), 180, null);
    context.display = .{ .outer = .block, .inner = .flow_root };
    const Pair = struct { bottom: f64, top: f64, box: u64, word: u64 };
    var pairs: std.ArrayList(Pair) = .empty;
    defer pairs.deinit(testing.allocator);
    // Tenths of a px, thirds of one and lines of 1.15em, in the two orders.
    for ([_]f64{ 0.1, 1.0 / 3.0, 18.4 }) |unit| for (1..24) |i| for (1..40) |k| {
        const top = unit * @as(f64, @floatFromInt(i));
        const bottom = 0.1 * @as(f64, @floatFromInt(i + 7 * k));
        const box = try f.tree.element(body, "div", context);
        _ = try f.tree.element(box, "i", floated(sized(test_tree.block(), 100, bottom), .left));
        _ = try f.tree.element(box, "div", sized(test_tree.block(), null, top));
        const p = try f.tree.element(box, "p", lineHeight(test_tree.block(), 20));
        const word = try f.tree.element(p, "span", lineHeight(test_tree.inlineBox(), 20));
        _ = try f.tree.text(word, "XXXXXXXXXXXX");
        try pairs.append(testing.allocator, .{ .bottom = bottom, .top = top, .box = box, .word = word });
    };
    f.start();
    var wrong: usize = 0;
    for (pairs.items) |pair| {
        const box = try f.rect(pair.box);
        const word = try f.rect(pair.word);
        if (@abs(word.x) < 0.01 and @abs(word.y - box.y - 5 - @max(pair.bottom, pair.top)) < 0.01) continue;
        if (wrong < 10) std.debug.print("a float {d} high, a block {d} down: the word is at {d}, {d}\n", .{ pair.bottom, pair.top, word.x, word.y - box.y });
        wrong += 1;
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "what is in a block that clears a float is laid out below the float, not beside it (CSS 2 9.5.2; as Chrome 159, Firefox 161 and Safari 27.3; GitHub #1128)" {
    var left = test_tree.block();
    left.clear = .left;
    var both = left;
    both.clear = .both;
    var context = both;
    context.display = .{ .outer = .block, .inner = .flow_root };
    var right = left;
    right.clear = .right;
    const beside = floatAt(.left, 100, &.{xywh(0, 0, 100, 15)});
    const word: Part = .span("X", &.{xywh(0, 20, 10, 10)});
    const line = [_]Rect{xywh(0, 15, 180, 20)};
    const tall: Part = .{ .style = floated(sized(test_tree.block(), 50, 60), .right), .rects = &.{xywh(130, 0, 50, 60)} };
    const low: Part = .{ .style = floated(sized(test_tree.block(), 100, 2.9), .left) };
    try expectParagraphs(&.{
        .{ .what = "a paragraph", .height = 35, .parts = &.{ beside, .{ .style = left, .rects = &line, .parts = &.{word} } } },
        .{ .what = "words beside a right float", .height = 35, .parts = &.{ floatAt(.right, 100, &.{xywh(80, 0, 100, 15)}), .{ .style = both, .rects = &line, .parts = &.{.span("XXXX XXXX XXXX", &.{xywh(0, 20, 140, 10)})} } } },
        .{ .what = "a paragraph in a block that clears", .height = 35, .parts = &.{ beside, .{ .style = both, .rects = &line, .parts = &.{.{ .style = test_tree.block(), .rects = &line, .parts = &.{word} }} } } },
        .{ .what = "a footer below two columns that fill the width", .height = 35, .parts = &.{ beside, floatAt(.left, 80, &.{xywh(100, 0, 80, 15)}), .{ .name = "footer", .style = both, .rects = &line, .parts = &.{word} } } },
        .{ .what = "a formatting context", .height = 35, .parts = &.{ beside, .{ .style = context, .rects = &line, .parts = &.{word} } } },
        .{ .what = "with a float in it", .height = 35, .parts = &.{ beside, .{ .style = both, .rects = &line, .parts = &.{ floatAt(.left, 20, &.{xywh(0, 15, 20, 15)}), .span("X", &.{xywh(20, 20, 10, 10)}) } } } },
        .{ .what = "with a margin above it", .height = 35, .parts = &.{ beside, .{ .style = withMargins(left, .{ 5, 0, 0, 0 }), .rects = &line, .parts = &.{word} } } },
        .{ .what = "clear: left beside a longer right float", .height = 55, .parts = &.{ beside, tall, .{ .style = left, .rects = &.{xywh(0, 15, 180, 40)}, .parts = &.{.span("XXXXX XXXXX XXXXX", &.{ xywh(0, 20, 110, 10), xywh(0, 40, 50, 10) })} } } },
        .{ .what = "clear: right beside a left float", .height = 20, .parts = &.{ beside, .{ .style = right, .rects = &.{xywh(0, 0, 180, 20)}, .parts = &.{.span("X", &.{xywh(100, 5, 10, 10)})} } } },
        .{ .what = "heights with fractions", .height = 22.9, .parts = &.{ low, .{ .style = sized(test_tree.block(), null, 0.8) }, .{ .style = test_tree.block(), .parts = &.{.{ .style = left, .rects = &.{xywh(0, 2.9, 180, 20)}, .parts = &.{.span("X", &.{xywh(0, 7.9, 10, 10)})} }} } } },
    });
}

test "an inline box that ends where the line wraps ends on that line, and so does an empty one after the space; one that begins after the space begins on the next line (CSS Text 3 5.1; as Chrome 159, Firefox 161 and Safari 27.3; GitHub #907)" {
    const fifteen = "XXXXXXXXXXXXXXX";
    const inline_style = test_tree.inlineBox();
    var padded = inline_style;
    padded.padding[1] = fixed(10);
    var wide_padding = inline_style;
    wide_padding.padding[1] = fixed(40);
    const br: Part = .{ .name = "br", .style = inline_style };
    const next: Part = .span("XXX", &.{xywh(0, 25, 30, 10)});
    try expectParagraphs(&.{
        .{ .what = "after the space", .height = 40, .parts = &.{ .span(fifteen ++ " ", &.{xywh(0, 5, 150, 10)}), next } },
        .{ .what = "before the space", .height = 40, .parts = &.{ .span(fifteen, &.{xywh(0, 5, 150, 10)}), .{ .text = " " }, next } },
        .{ .what = "with one around it", .height = 40, .parts = &.{ .{ .name = "span", .style = inline_style, .rects = &.{xywh(0, 5, 150, 10)}, .parts = &.{.span(fifteen ++ " ", &.{xywh(0, 5, 150, 10)})} }, next } },
        .{ .what = "an empty one", .height = 40, .parts = &.{ .span(fifteen ++ " ", &.{xywh(0, 5, 150, 10)}), .{ .name = "span", .style = inline_style, .rects = &.{xywh(150, 5, 0, 10)} }, next } },
        .{ .what = "with padding at its end", .height = 40, .parts = &.{ .{ .name = "span", .style = padded, .content = fifteen ++ " ", .rects = &.{xywh(0, 5, 160, 10)} }, next } },
        .{ .what = "after an inline-block", .height = 40, .parts = &.{ .{ .name = "span", .style = inline_style, .rects = &.{xywh(0, 5, 160, 10)}, .parts = &.{.{ .name = "b", .style = sized(test_tree.inlineBlock(), 160, 5), .rects = &.{xywh(0, 8, 160, 5)} }} }, next } },
        .{ .what = "after preserved spaces", .collapse = .preserve, .height = 40, .parts = &.{ .span(fifteen ++ "  ", &.{xywh(0, 5, 170, 10)}), next } },
        .{ .what = "with padding that has no room", .height = 40, .scroll_width = 190, .parts = &.{ .{ .name = "span", .style = wide_padding, .content = fifteen ++ " ", .rects = &.{xywh(0, 5, 190, 10)} }, next } },
        .{ .what = "after a <br>", .height = 40, .parts = &.{ .{ .name = "span", .style = inline_style, .content = "XXX", .rects = &.{xywh(0, 5, 30, 10)}, .parts = &.{br} }, next } },
        .{ .what = "after the <br> that ends the block", .height = 20, .parts = &.{.{ .name = "span", .style = inline_style, .content = "XXX", .rects = &.{xywh(0, 5, 30, 10)}, .parts = &.{br} }} },
        .{ .what = "an empty one after a <br>", .height = 40, .parts = &.{ .{ .text = "XXX" }, br, .{ .name = "span", .style = inline_style, .rects = &.{xywh(0, 25, 0, 10)} }, next } },
        .{ .what = "one that begins there", .height = 40, .parts = &.{ .{ .text = fifteen ++ " " }, .{ .name = "span", .style = inline_style, .rects = &.{xywh(0, 25, 30, 10)}, .parts = &.{next} } } },
    });
}

test "preserved spaces at a line's end hang: those past the line's room take none, and the box does not scroll for them; those of white-space: pre and break-spaces do not hang (CSS Text 3 4.1.2; as Firefox 161, whose text rectangles end at the line's room, and Chrome 159 and Safari 27.3 but for those; GitHub #897)" {
    const ten = "XXXXXXXXXX";
    const twenty = "                    ";
    var padded = test_tree.inlineBox();
    padded.padding[1] = fixed(20);
    const y: Part = .span("Y", &.{xywh(0, 25, 10, 10)});
    try expectParagraphs(&.{
        .{ .what = "past the line's room", .collapse = .preserve, .height = 20, .parts = &.{.span(ten ++ twenty, &.{xywh(0, 5, 180, 10)})} },
        .{ .what = "in the line's room", .collapse = .preserve, .height = 20, .parts = &.{.span(ten ++ "   ", &.{xywh(0, 5, 130, 10)})} },
        .{ .what = "a word after them", .collapse = .preserve, .height = 40, .parts = &.{ .span(ten ++ twenty, &.{xywh(0, 5, 180, 10)}), y } },
        .{ .what = "a line break after them", .collapse = .preserve, .height = 40, .parts = &.{.span(ten ++ twenty ++ "\nY", &.{ xywh(0, 5, 180, 10), xywh(0, 25, 10, 10) })} },
        .{ .what = "nothing else", .collapse = .preserve, .height = 20, .parts = &.{.span(twenty, &.{xywh(0, 5, 180, 10)})} },
        .{ .what = "before a word", .collapse = .preserve, .height = 40, .parts = &.{.span("   XXXXXXXXXXXXXXXXX", &.{ xywh(0, 5, 30, 10), xywh(0, 25, 170, 10) })} },
        .{ .what = "in a box with padding", .collapse = .preserve, .height = 20, .parts = &.{.{ .name = "span", .style = padded, .content = ten ++ twenty, .rects = &.{xywh(0, 5, 180, 10)} }} },
        .{ .what = "set to the right", .collapse = .preserve, .text_align = .right, .height = 20, .parts = &.{.span(ten ++ "   ", &.{xywh(50, 5, 130, 10)})} },
        .{ .what = "past the room, set to the right", .collapse = .preserve, .text_align = .right, .height = 20, .parts = &.{.span(ten ++ twenty, &.{xywh(0, 5, 180, 10)})} },
        .{ .what = "white-space: pre", .collapse = .preserve, .wrap = .nowrap, .height = 20, .scroll_width = 300, .parts = &.{.span(ten ++ twenty, &.{xywh(0, 5, 300, 10)})} },
        .{ .what = "break-spaces", .collapse = .break_spaces, .height = 40, .parts = &.{.span(ten ++ twenty, &.{ xywh(0, 5, 180, 10), xywh(0, 25, 120, 10) })} },
        .{ .what = "break-spaces in the line's room", .collapse = .break_spaces, .text_align = .right, .height = 20, .parts = &.{.span(ten ++ "   ", &.{xywh(50, 5, 130, 10)})} },
    });
}

/// A 300px wide block with a 50x80 left float and a 60x110 right one, then
/// "XXX" and a <br> with `clear`: the block and what ends it.
fn floatsThenBreak(f: *Fixture, body: u64, clear: platform.LayoutStyle.Clear) !struct { u64, u64 } {
    const p = try f.tree.element(body, "div", sized(test_tree.block(), 300, null));
    _ = try f.tree.element(p, "div", floated(sized(test_tree.block(), 50, 80), .left));
    _ = try f.tree.element(p, "div", floated(sized(test_tree.block(), 60, 110), .right));
    _ = try f.tree.text(p, "XXX");
    var br = test_tree.inlineBox();
    br.clear = clear;
    return .{ p, try f.tree.element(p, "br", br) };
}

test "a <br>'s clear puts the next line below the floats it names - left, right, both, none - where Chrome, Firefox and Safari put it (HTML 15.3.4 <br clear>, CSS 2 9.5.2; GitHub #709)" {
    const Case = struct { clear: platform.LayoutStyle.Clear, x: f64, y: f64 };
    for ([_]Case{
        .{ .clear = .none, .x = 50, .y = 10 },
        .{ .clear = .left, .x = 0, .y = 80 },
        .{ .clear = .right, .x = 0, .y = 110 },
        .{ .clear = .both, .x = 0, .y = 110 },
    }) |case| {
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        const p, _ = try floatsThenBreak(&f, body, case.clear);
        const after = try f.tree.text(p, "XX");
        f.start();
        try expectRect(.{ .x = case.x, .y = case.y, .width = 20, .height = 10 }, try f.rect(after));
        try testing.expectEqual(case.y + 10, (try f.rect(p)).height);
    }
}

test "a <br clear> that ends its block makes the block contain the floats; one before a float leaves it, one of the other side clears nothing, one in an inline box clears too (GitHub #709)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const last, _ = try floatsThenBreak(&f, body, .both);
    var both = test_tree.inlineBox();
    both.clear = .both;
    var other = test_tree.inlineBox();
    other.clear = .right;
    const float = floated(sized(test_tree.block(), 50, 80), .left);
    // Met after the <br>: not above its line, and not cleared by it.
    const early = try f.tree.element(body, "div", sized(test_tree.block(), 300, null));
    _ = try f.tree.text(early, "XXX");
    _ = try f.tree.element(early, "br", both);
    const later_float = try f.tree.element(early, "div", float);
    const beside = try f.tree.text(early, "XX");
    const gap = try f.tree.element(body, "div", sized(test_tree.block(), null, 100));
    // Only a left float: clear: right names none.
    const one_side = try f.tree.element(body, "div", sized(test_tree.block(), 300, null));
    _ = try f.tree.element(one_side, "div", float);
    _ = try f.tree.text(one_side, "XXX");
    _ = try f.tree.element(one_side, "br", other);
    const wrapped = try f.tree.text(one_side, "XX");
    const second_gap = try f.tree.element(body, "div", sized(test_tree.block(), null, 100));
    const nested = try f.tree.element(body, "div", sized(test_tree.block(), 300, null));
    _ = try f.tree.element(nested, "div", float);
    const bold = try f.tree.element(nested, "b", test_tree.inlineBox());
    _ = try f.tree.text(bold, "XXX");
    _ = try f.tree.element(bold, "br", both);
    const below = try f.tree.text(nested, "XX");
    f.start();
    try testing.expectEqual(@as(f64, 110), (try f.rect(last)).height);
    try expectRect(.{ .x = 0, .y = 120, .width = 50, .height = 80 }, try f.rect(later_float));
    try expectRect(.{ .x = 50, .y = 120, .width = 20, .height = 10 }, try f.rect(beside));
    try testing.expectEqual(@as(f64, 130), (try f.rect(gap)).y);
    try expectRect(.{ .x = 50, .y = 240, .width = 20, .height = 10 }, try f.rect(wrapped));
    try testing.expectEqual(@as(f64, 250), (try f.rect(second_gap)).y);
    try expectRect(.{ .x = 0, .y = 430, .width = 20, .height = 10 }, try f.rect(below));
}

test "the body's overflow stays on the body when the root or the body has any containment (CSS Contain 2 2, CSS Overflow 3 3.1.4; GitHub #648)" {
    for ([_][2]bool{ .{ false, false }, .{ true, false }, .{ false, true }, .{ true, true } }) |contained| {
        var f = try Fixture.init();
        defer f.deinit();
        var root_style = test_tree.block();
        root_style.contained = contained[0];
        var body_style = sized(test_tree.block(), null, 100);
        body_style.overflow_x = .hidden;
        body_style.overflow_y = .hidden;
        body_style.contained = contained[1];
        const html = try f.tree.element(TestTree.document.id, "html", root_style);
        const body = try f.tree.element(html, "body", body_style);
        _ = try f.tree.element(body, "div", sized(test_tree.block(), 900, 2000));
        f.start();
        const propagates = !contained[0] and !contained[1];
        // What overflows the body is the viewport's to scroll, or the body's
        // (the viewport is 800x600).
        const root_box = f.layout.layoutBox(TestTree.document, .{ .id = html }).?;
        try testing.expectEqual(@as(f64, if (propagates) 2000 else 600), root_box.scroll_height);
        try testing.expectEqual(@as(f64, if (propagates) 900 else 800), root_box.scroll_width);
        const body_box = f.layout.layoutBox(TestTree.document, .{ .id = body }).?;
        try testing.expectEqual(@as(f64, 2000), body_box.scroll_height);
        try testing.expectEqual(!propagates, body_box.flags.scroll_container);
    }
}

test "a body whose overflow is the viewport's clips no hit: a point on what overflows it hits it; a body whose overflow is its own clips (CSS Overflow 3 3.1.4; GitHub #788)" {
    const Overflow = platform.LayoutStyle.Overflow;
    const Case = struct { root: [2]Overflow = .{ .visible, .visible }, body: [2]Overflow, contained: bool = false, clips: bool };
    for ([_]Case{
        // overflow: hidden, overflow-x: hidden (its overflow-y computes to
        // auto), overflow: clip: each is the viewport's.
        .{ .body = .{ .hidden, .hidden }, .clips = false },
        .{ .body = .{ .hidden, .auto }, .clips = false },
        .{ .body = .{ .clip, .clip }, .clips = false },
        // The root's own overflow is the viewport's: the body keeps its own.
        .{ .root = .{ .hidden, .hidden }, .body = .{ .hidden, .hidden }, .clips = true },
        .{ .root = .{ .clip, .clip }, .body = .{ .hidden, .hidden }, .clips = true },
        .{ .body = .{ .hidden, .hidden }, .contained = true, .clips = true },
    }) |case| {
        var f = try Fixture.init();
        defer f.deinit();
        var root_style = test_tree.block();
        root_style.overflow_x = case.root[0];
        root_style.overflow_y = case.root[1];
        var body_style = sized(test_tree.block(), null, 100);
        body_style.overflow_x = case.body[0];
        body_style.overflow_y = case.body[1];
        body_style.contained = case.contained;
        const html = try f.tree.element(TestTree.document.id, "html", root_style);
        const body = try f.tree.element(html, "body", body_style);
        const tall = try f.tree.element(body, "div", sized(test_tree.block(), 200, 2000));
        f.start();
        try testing.expectEqual(@as(?u64, tall), try f.hit(5, 50));
        try testing.expectEqual(@as(?u64, if (case.clips) html else tall), try f.hit(5, 300));
    }
}

/// A 200x20 box that clips, `position`ed.
fn bar(position: platform.LayoutStyle.Position) platform.LayoutStyle {
    var s = sized(test_tree.block(), 200, 20);
    s.position = position;
    s.overflow_x = .hidden;
    s.overflow_y = .hidden;
    return s;
}

/// An 80x20 box out of the flow, `y` below its containing block's top.
fn menu(position: platform.LayoutStyle.Position, y: f64) platform.LayoutStyle {
    var s = sized(test_tree.block(), 80, 20);
    s.position = position;
    s.inset = .{ fixed(y), .{}, .{}, fixed(0) };
    return s;
}

test "a box out of the flow is clipped by the boxes of its containing block chain alone, as Chrome, Firefox and Safari hit it (CSS Overflow 3 2, CSS 2 10.1; GitHub #797)" {
    const Position = platform.LayoutStyle.Position;
    const Case = struct { bar: Position, menu: Position, clips: bool };
    for ([_]Case{
        .{ .bar = .static, .menu = .absolute, .clips = false },
        .{ .bar = .relative, .menu = .absolute, .clips = true },
        .{ .bar = .static, .menu = .fixed, .clips = false },
        .{ .bar = .relative, .menu = .fixed, .clips = false },
        .{ .bar = .static, .menu = .relative, .clips = true },
    }) |case| {
        var f = try Fixture.init();
        defer f.deinit();
        const html, const body = try test_tree.page(&f.tree);
        const clipping = try f.tree.element(body, "div", bar(case.bar));
        const item = try f.tree.element(clipping, "div", menu(case.menu, 40));
        const label = try f.tree.text(item, "XX");
        _ = label;
        f.start();
        // The menu's text and its box, and nothing beside it.
        try testing.expectEqual(@as(?u64, if (case.clips) html else item), try f.hit(5, 45));
        try testing.expectEqual(@as(?u64, if (case.clips) html else item), try f.hit(70, 55));
        try testing.expectEqual(@as(?u64, html), try f.hit(90, 45));
        // What reaches out of a box counts in its scroll size when it is of
        // its containing block chain.
        const box = f.layout.layoutBox(TestTree.document, .{ .id = clipping }).?;
        try testing.expectEqual(@as(f64, if (case.clips) 60 else 20), box.scroll_height);
    }
}

test "a menu under a bar that is not positioned is clipped by a positioned box around both, and counts there; under a positioned inline box, by that box's block (CSS Overflow 3 2; GitHub #797)" {
    var f = try Fixture.init();
    defer f.deinit();
    const html, const body = try test_tree.page(&f.tree);
    var outer_style = bar(.relative);
    outer_style.height = fixed(60);
    const outer = try f.tree.element(body, "div", outer_style);
    const inner = try f.tree.element(outer, "div", bar(.static));
    const near = try f.tree.element(inner, "div", menu(.absolute, 30));
    _ = try f.tree.element(inner, "div", menu(.absolute, 65));
    // The inline box contains the menu, and its own container clips both.
    const line = try f.tree.element(body, "div", bar(.static));
    var inline_style = test_tree.inlineBox();
    inline_style.position = .relative;
    const span = try f.tree.element(line, "span", inline_style);
    _ = try f.tree.text(span, "X");
    const under = try f.tree.element(span, "div", menu(.absolute, 100));
    f.start();
    try testing.expectEqual(@as(?u64, near), try f.hit(10, 35));
    try testing.expectEqual(@as(?u64, line), try f.hit(10, 75));
    const outer_box = f.layout.layoutBox(TestTree.document, .{ .id = outer }).?;
    try testing.expectEqual(@as(f64, 85), outer_box.scroll_height);
    const inner_box = f.layout.layoutBox(TestTree.document, .{ .id = inner }).?;
    try testing.expectEqual(@as(f64, 20), inner_box.scroll_height);
    // (Placed against the initial containing block: an inline box is no
    // containing block for the geometry yet.)
    const at = try f.rect(under);
    try testing.expectEqual(@as(?u64, html), try f.hit(at.x + 10, at.y + 10));
}

test "an absolutely positioned box counts in the scroll size of its containing block, the document's when it has none, through boxes that are not (CSS Overflow 3 3.3; GitHub #797)" {
    var f = try Fixture.init();
    defer f.deinit();
    const html, const body = try test_tree.page(&f.tree);
    const wrapper = try f.tree.element(body, "div", sized(test_tree.block(), 200, 20));
    const clipping = try f.tree.element(wrapper, "div", bar(.static));
    const far = try f.tree.element(clipping, "div", menu(.absolute, 2000));
    // In a box out of the flow itself, which contains it.
    _ = try f.tree.element(far, "div", menu(.absolute, 100));
    // A fixed box is in no box's.
    _ = try f.tree.element(clipping, "div", menu(.fixed, 5000));
    f.start();
    for ([_]struct { u64, f64 }{ .{ clipping, 20 }, .{ wrapper, 20 }, .{ far, 120 }, .{ html, 2120 } }) |case| {
        const box = f.layout.layoutBox(TestTree.document, .{ .id = case[0] }).?;
        try testing.expectEqual(case[1], box.scroll_height);
    }
}

/// `style` with lines of 10 px, whose baseline is 8 px down in Ahem at 10 px, where a letter is 10 px wide.
fn onALine(style: platform.LayoutStyle) platform.LayoutStyle {
    var s = style;
    s.line_height = .{ .kind = .length, .value = 10 };
    return s;
}

test "an inline-block stands on its last line, a flex container on its first (CSS 2 10.8.1; GitHub #1058)" {
    for ([_]platform.LayoutDisplay.Inner{ .flow_root, .flex }, [_]f64{ 10, 0 }) |inner, text_y| {
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        const line = try f.tree.element(body, "p", onALine(test_tree.block()));
        const beside = try f.tree.element(line, "b", onALine(test_tree.inlineBox()));
        _ = try f.tree.text(beside, "X");
        var style = onALine(test_tree.inlineBlock());
        style.display.inner = inner;
        style.flex_direction = .column;
        const two = try f.tree.element(line, "span", style);
        for (0..2) |_| {
            const one = try f.tree.element(two, "p", onALine(test_tree.block()));
            _ = try f.tree.text(one, "XX");
        }
        f.start();
        try testing.expectEqual(@as(f64, 20), (try f.rect(two)).height);
        try testing.expectEqual(text_y, (try f.rect(beside)).y);
    }
}

test "a button's contents are in the middle of it, whatever its height is (HTML 15.5.3; GitHub #1029)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const line = try f.tree.element(body, "p", onALine(test_tree.block()));
    const beside = try f.tree.element(line, "b", onALine(test_tree.inlineBox()));
    _ = try f.tree.text(beside, "X");
    var style = onALine(test_tree.inlineBox());
    style.height = LayoutLength.fixed(50);
    const button = try f.tree.element(line, "button", style);
    const says = try f.tree.element(button, "i", onALine(test_tree.inlineBox()));
    _ = try f.tree.text(says, "XXX");
    var out = sized(test_tree.block(), 5, 5);
    out.position = .absolute;
    out.display.was_inline = true;
    const absolute = try f.tree.element(button, "u", out);
    // A field beside it, as high, with nothing in it.
    style.width = LayoutLength.fixed(40);
    const field = try f.tree.element(line, "input", style);
    f.start();
    try expectRect(.{ .x = 10, .y = 0, .width = 30, .height = 50 }, try f.rect(button));
    try expectRect(.{ .x = 10, .y = 20, .width = 30, .height = 10 }, try f.rect(says));
    try expectRect(.{ .x = 40, .y = 0, .width = 40, .height = 50 }, try f.rect(field));
    try testing.expectEqual(@as(f64, 20), (try f.rect(beside)).y);
    // What is out of the flow there stands where the flow is.
    try testing.expectEqual(@as(f64, 20), (try f.rect(absolute)).y);
    try testing.expectEqual(@as(?u64, says), try f.hit(15, 25));
    try testing.expectEqual(@as(?u64, button), try f.hit(15, 15));
}

test "a button made with <input> is as large as what it says (HTML 15.5.12; GitHub #1049)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const line = try f.tree.element(body, "p", onALine(test_tree.block()));
    const button = try f.tree.element(line, "input", onALine(test_tree.inlineBlock()));
    try f.tree.setAttribute(button, "type", "submit");
    f.tree.at(button).text = "XXXXX";
    const silent = try f.tree.element(line, "input", onALine(test_tree.inlineBlock()));
    try f.tree.setAttribute(silent, "type", "BUTTON");
    // (A child of an <input> has no box.)
    const child = try f.tree.element(button, "b", test_tree.block());
    f.start();
    try expectRect(.{ .x = 0, .y = 0, .width = 50, .height = 10 }, try f.rect(button));
    try expectRect(.{ .x = 50, .y = 0, .width = 0, .height = 10 }, try f.rect(silent));
    try testing.expectError(error.NoBox, f.rect(child));
    try testing.expectEqual(@as(?u64, button), try f.hit(25, 5));
}

test "the root of a drawing has a box, and nothing in it has; its client box is the viewport's (SVG 2 7.2, CSSOM View 6; GitHub #1118)" {
    var f = try Fixture.init();
    defer f.deinit();
    const root_node = try f.tree.element(TestTree.document.id, "svg", sized(test_tree.block(), 200, 100));
    f.tree.at(root_node).namespace = .svg;
    var shapes: [2]u64 = undefined;
    for (&shapes) |*shape| {
        shape.* = try f.tree.element(root_node, "g", test_tree.inlineBox());
        f.tree.at(shape.*).namespace = .svg;
        _ = try f.tree.text(shape.*, "XXXX");
    }
    f.start();
    try expectRect(.{ .x = 0, .y = 0, .width = 200, .height = 100 }, try f.rect(root_node));
    for (shapes) |shape| try testing.expectError(error.NoBox, f.rect(shape));
    try testing.expectEqual(@as(usize, 1), f.layout.documents.get(TestTree.document.id).?.tree.liveCount());
    const box = f.layout.layoutBox(TestTree.document, .{ .id = root_node }).?;
    try testing.expectEqual(f.tree.viewport.width, box.client.width);
    try testing.expectEqual(f.tree.viewport.height, box.client.height);
    // A shape that comes, and one that goes, make no box either.
    const more = try f.tree.element(root_node, "rect", test_tree.block());
    _ = f.layout.invalidate(TestTree.document, .{ .id = root_node }, .inserted, .{ .id = more });
    f.tree.remove(shapes[0]);
    _ = f.layout.invalidate(TestTree.document, .{ .id = root_node }, .removed, .{ .id = shapes[0] });
    try expectRect(.{ .x = 0, .y = 0, .width = 200, .height = 100 }, try f.rect(root_node));
    try testing.expectEqual(@as(usize, 1), f.layout.documents.get(TestTree.document.id).?.tree.liveCount());
}

test "a drop-down box is as wide as the widest of its options, whichever is shown (HTML 15.5.16; GitHub #1050)" {
    const Case = struct { rows: ?[]const u8, options: []const []const u8, group: ?[]const u8 = null, plain: bool = false, width: f64, height: f64 };
    for ([_]Case{
        // 4 px before the label and 16 for the arrow, a pixel above the line and below.
        .{ .rows = null, .options = &.{ "X", "XXXX", "XX" }, .width = 60, .height = 12 },
        .{ .rows = "1", .options = &.{""}, .width = 20, .height = 12 },
        .{ .rows = null, .options = &.{}, .width = 20, .height = 12 },
        .{ .rows = null, .options = &.{ "X", "XXXX" }, .plain = true, .width = 40, .height = 10 },
        // To the right of the group's label by four spaces; that is not shown.
        .{ .rows = null, .options = &.{"XX"}, .group = "XXXXXXXXXXXX", .width = 80, .height = 12 },
    }) |case| {
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        const line = try f.tree.element(body, "p", onALine(test_tree.block()));
        var style = onALine(test_tree.inlineBlock());
        style.appearance_none = case.plain;
        const select = try f.tree.element(line, "select", style);
        if (case.rows) |rows| try f.tree.setAttribute(select, "size", rows);
        const in = if (case.group) |says| blk: {
            const group = try f.tree.element(select, "optgroup", test_tree.block());
            f.tree.at(group).text = says;
            break :blk group;
        } else select;
        for (case.options) |says| _ = try f.tree.text(try f.tree.element(in, "option", test_tree.block()), says);
        f.start();
        const r = try f.rect(select);
        testing.expectEqual(case.width, r.width) catch |err| {
            std.debug.print("size {?s}, {d} options, group {?s}\n", .{ case.rows, case.options.len, case.group });
            return err;
        };
        try testing.expectEqual(case.height, r.height);
    }
}

test "a field is as wide as `size` characters, whatever its font (HTML 15.5.3; GitHub #1051)" {
    // Ahem's average glyph is its widest one: 10 px each.
    for ([_]?[]const u8{ null, "1", "10", "0", "x" }, [_]f64{ 200, 10, 100, 200, 200 }) |characters, width| {
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        const field = try f.tree.element(body, "input", onALine(test_tree.inlineBlock()));
        if (characters) |size| try f.tree.setAttribute(field, "size", size);
        f.start();
        try expectRect(.{ .x = 0, .y = 0, .width = width, .height = 10 }, try f.rect(field));
    }
}

test "boxes that white-space keeps on one line are on one line, and count as one in the width of what is around them (CSS Text 3 5.1, CSS Sizing 3 5.1)" {
    for ([_]bool{ false, true }) |wraps| {
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        const outer = try f.tree.element(body, "div", sized(test_tree.block(), 100, null));
        var style = onALine(test_tree.block());
        style.float = .left;
        if (!wraps) style.text_wrap_mode = .nowrap;
        const row = try f.tree.element(outer, "div", style);
        const a = try f.tree.element(row, "b", sized(test_tree.inlineBlock(), 60, 10));
        _ = try f.tree.text(row, "XX");
        const b = try f.tree.element(row, "b", sized(test_tree.inlineBlock(), 60, 10));
        f.start();
        try testing.expectEqual(@as(f64, if (wraps) 100 else 140), (try f.rect(row)).width);
        try testing.expectEqual(@as(f64, 0), (try f.rect(a)).x);
        try testing.expectEqual(@as(f64, if (wraps) 0 else 80), (try f.rect(b)).x);
    }
}

test "an inline-block of long text wraps in a float as it wraps in a block (CSS Sizing 3 5.2)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const outer = try f.tree.element(body, "div", sized(test_tree.block(), 100, null));
    var style = onALine(test_tree.block());
    style.float = .left;
    const around = try f.tree.element(outer, "div", style);
    const inner = try f.tree.element(around, "span", onALine(test_tree.inlineBlock()));
    _ = try f.tree.text(inner, "XXXX XXXX XXXX");
    f.start();
    try expectRect(.{ .x = 0, .y = 0, .width = 100, .height = 20 }, try f.rect(around));
    try expectRect(.{ .x = 0, .y = 0, .width = 100, .height = 20 }, try f.rect(inner));
}

test "an absolutely positioned box that was a block's stands under what its line has before it, one that was inline on the line (CSS 2 10.3.7, 10.6.4; GitHub #1073)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var out = sized(test_tree.block(), 5, 5);
    out.position = .absolute;
    var was_inline = out;
    was_inline.display.was_inline = true;
    // Of each line: what is on it before the two, and how far down the first is.
    const Before = struct { *const fn (*TestTree, u64) anyerror!void, f64 };
    const cases = [_]Before{
        .{ struct {
            fn text(tree: *TestTree, line: u64) !void {
                _ = try tree.text(line, "XX");
            }
        }.text, 10 },
        .{ struct {
            fn nothing(tree: *TestTree, line: u64) !void {
                _ = try tree.element(line, "i", test_tree.inlineBox());
                _ = try tree.text(line, " ");
            }
        }.nothing, 0 },
        .{ struct {
            fn padded(tree: *TestTree, line: u64) !void {
                var style = test_tree.inlineBox();
                style.padding[3] = LayoutLength.fixed(20);
                _ = try tree.element(line, "i", style);
            }
        }.padded, 10 },
    };
    var places: [cases.len][2]u64 = undefined;
    for (cases, &places) |case, *place| {
        const line = try f.tree.element(body, "p", sized(test_tree.block(), 200, null));
        try case[0](&f.tree, line);
        place.* = .{ try f.tree.element(line, "u", out), try f.tree.element(line, "u", was_inline) };
        _ = try f.tree.text(line, "XX");
    }
    f.start();
    for (cases, places, 0..) |case, place, i| {
        const top: f64 = @floatFromInt(i * 10);
        const x: f64 = if (case[1] == 0) 0 else 20;
        try expectRect(.{ .x = 0, .y = top + case[1], .width = 5, .height = 5 }, try f.rect(place[0]));
        try expectRect(.{ .x = x, .y = top, .width = 5, .height = 5 }, try f.rect(place[1]));
    }
}

test "an absolutely positioned box without insets stands from the right in a right-to-left block, and one that was inline where text-align leaves an empty line (CSS 2 10.3.7)" {
    for ([_]platform.LayoutStyle.Direction{ .ltr, .rtl }) |direction| {
        var f = try Fixture.init();
        defer f.deinit();
        _, const body = try test_tree.page(&f.tree);
        var out = sized(test_tree.block(), 20, 5);
        out.position = .absolute;
        var was_inline = out;
        was_inline.display.was_inline = true;
        var around = sized(test_tree.block(), 200, 50);
        around.direction = direction;
        const block_in = try f.tree.element(try f.tree.element(body, "div", around), "u", out);
        const words = try f.tree.element(body, "div", around);
        _ = try f.tree.text(words, "XXX");
        const after = try f.tree.element(words, "u", was_inline);
        // Beside a float, in the middle, after the indent.
        around.text_align = .center;
        around.text_indent = LayoutLength.fixed(10);
        const middle = try f.tree.element(body, "div", around);
        var float = sized(test_tree.block(), 50, 20);
        float.float = .left;
        _ = try f.tree.element(middle, "i", float);
        const alone = try f.tree.element(middle, "u", was_inline);
        f.start();
        const ltr = direction == .ltr;
        try expectRect(.{ .x = if (ltr) 0 else 180, .y = 0, .width = 20, .height = 5 }, try f.rect(block_in));
        try expectRect(.{ .x = if (ltr) 30 else 150, .y = 50, .width = 20, .height = 5 }, try f.rect(after));
        // The line is 150 wide, from 50 on: 10 of it for the indent, and half of the rest.
        try expectRect(.{ .x = if (ltr) 130 else 100, .y = 100, .width = 20, .height = 5 }, try f.rect(alone));
    }
}

test "the boxes of the top layer are above the page, in the order that the source has their elements in, each on its backdrop (CSS Position 4 3; GitHub #1048)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var style = sized(test_tree.block(), 100, 100);
    style.position = .absolute;
    style.z_index_auto = false;
    style.z_index = 9;
    const page = try f.tree.element(body, "div", style);
    // A box that clips, holds what is absolute in it and is moved.
    var holder = sized(test_tree.block(), 10, 10);
    holder.position = .fixed;
    holder.inset[3] = LayoutLength.fixed(300);
    holder.overflow_x = .hidden;
    holder.overflow_y = .hidden;
    const around = try f.tree.element(body, "div", holder);
    var top = sized(test_tree.block(), 50, 50);
    top.position = .fixed;
    top.top_layer = true;
    top.inset[3] = LayoutLength.fixed(20);
    const one = try f.tree.element(around, "div", top);
    top.position = .absolute;
    const two = try f.tree.element(around, "div", top);
    var behind = sized(test_tree.block(), 90, 90);
    behind.position = .fixed;
    behind.top_layer = true;
    try f.tree.insertBefore(two, try f.tree.create(.{ .kind = .backdrop, .style = behind }), 0);
    // The first of them has no insets down: zero, not where it was met.
    try f.tree.top_layer.appendSlice(testing.allocator, &.{ one, two });
    f.start();
    try expectRect(.{ .x = 20, .y = 0, .width = 50, .height = 50 }, try f.rect(one));
    try expectRect(.{ .x = 20, .y = 0, .width = 50, .height = 50 }, try f.rect(two));
    try testing.expectEqual(@as(?u64, two), try f.hit(25, 5));
    // Beside both, on the second one's backdrop.
    try testing.expectEqual(@as(?u64, two), try f.hit(5, 5));
    try testing.expectEqual(@as(?u64, page), try f.hit(95, 95));
    // Another order, which nothing reports.
    std.mem.swap(u64, &f.tree.top_layer.items[0], &f.tree.top_layer.items[1]);
    try testing.expectEqual(@as(?u64, one), try f.hit(25, 5));
    try testing.expectEqual(@as(?u64, two), try f.hit(5, 5));
}
