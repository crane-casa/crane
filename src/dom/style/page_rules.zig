//! What a document's `@page` rules say of the paper that it is printed on (CSS Paged Media 3 4, 7; GitHub #717): how large a sheet is, which way it lies, and its margins.
//!
//! Asked while the document's media are those of paper (html.page_print), so that a rule in `@media print` holds.
//!
//! APPROXIMATIONS: named pages and `:blank` (4.2) are of none here: Chrome 160 knows both, Firefox 161 names alone, Safari 27.3 neither. All sheets have one size, that of the third (Safari 27.3
//! reads the margins of a rule and no size). A length that is a `calc()` or a `var()` is as if it were not there. The page-margin boxes (5) Chrome 160 alone has.

const std = @import("std");
const css = @import("css");
const runtime = @import("runtime");
const engine_mod = @import("engine.zig");
const style_rules = @import("rules.zig");

/// In px.
pub const Paper = struct {
    /// The page box's, where `size` says it.
    size: ?[2]f64 = null,
    /// The way that it lies, where `size` says that alone.
    orientation: ?enum { portrait, landscape } = null,
    /// From the top one round; null where nothing says it.
    margins: [4]?Length = @splat(null),

    /// `share` of the page box's width, for a percentage: "relative to the page size", and to its height above and below (7.1's example: 29.7mm and 21mm of 10% on A4).
    pub const Length = struct { px: f64 = 0, share: f64 = 0 };

    /// The page box and its margins on a sheet `width` by `height` whose margins are `margins` if nothing is said.
    pub fn on(self: *const Paper, width: f64, height: f64, margins: [4]f64) struct { [2]f64, [4]f64 } {
        const box: [2]f64 = self.size orelse if (self.orientation) |way| switch (way) {
            .portrait => .{ @min(width, height), @max(width, height) },
            .landscape => .{ @max(width, height), @min(width, height) },
        } else .{ width, height };
        var out = margins;
        for (&out, self.margins, [4]f64{ box[1], box[0], box[1], box[0] }) |*own, said, whole| if (said) |length| {
            own.* = length.px + length.share * whole;
        };
        return .{ box, out };
    }
};

/// Which of the sixteen places in the margins a box has (5).
pub const Place = enum {
    top_left_corner,
    top_left,
    top_center,
    top_right,
    top_right_corner,
    right_top,
    right_middle,
    right_bottom,
    bottom_right_corner,
    bottom_right,
    bottom_center,
    bottom_left,
    bottom_left_corner,
    left_bottom,
    left_middle,
    left_top,

    fn of(name: []const u8) ?Place {
        var buffer: [32]u8 = undefined;
        if (name.len > buffer.len) return null;
        const own = buffer[0..name.len];
        for (own, name) |*to, c| to.* = if (c == '-') '_' else c;
        return std.meta.stringToEnum(Place, own);
    }
};

/// Which pages a rule is for (4.2).
pub const Selector = struct {
    first: u8 = 0,
    left: u8 = 0,
    right: u8 = 0,
    /// It names a kind of page, or empty ones: there is none here.
    is_of_none: bool = false,

    /// `text`, one of a list as css.page_values has written it.
    fn of(text: []const u8) Selector {
        var out: Selector = .{ .is_of_none = text.len != 0 and text[0] != ':' };
        var words = std.mem.tokenizeScalar(u8, text, ':');
        while (words.next()) |word| {
            if (std.mem.eql(u8, word, "first")) out.first +|= 1 else if (std.mem.eql(u8, word, "left")) out.left +|= 1 else if (std.mem.eql(u8, word, "right")) out.right +|= 1 else out.is_of_none = true;
        }
        return out;
    }

    pub fn has(self: Selector, number: u32, is_right: bool) bool {
        return !self.is_of_none and (self.first == 0 or number == 1) and (self.left == 0 or !is_right) and (self.right == 0 or is_right);
    }

    /// 4.4.
    fn specificity(self: Selector) u32 {
        return @as(u32, self.first) << 8 | (self.left +| self.right);
    }
};

/// What one rule says of the boxes in the margins of the pages that it is for.
pub const Context = struct {
    selector: Selector,
    /// What it says of the page, which its boxes inherit.
    text: []const u8,
    boxes: []const Box,

    pub const Box = struct {
        place: Place,
        text: []const u8,
        content: Said = .{},
        vertical_align: Said = .{},
    };

    pub const Said = struct {
        text: []const u8 = "",
        is_important: bool = false,

        /// `next` is said behind this, by a rule that is no less specific.
        pub fn then(self: *Said, next: Said) void {
            if (next.text.len != 0 and (next.is_important or !self.is_important)) self.* = next;
        }
    };
};

/// The rules that say something of the boxes in the margins, the one that is right in the end last (4.4), in `keep`. None, where no page has such a box.
pub fn contextsOf(document: *runtime.Instance, keep: std.mem.Allocator) engine_mod.Error![]const Context {
    const Reading = struct {
        keep: std.mem.Allocator,
        out: std.ArrayList(Context) = .empty,
        has_boxes: bool = false,

        fn visit(self: *@This(), rule: *style_rules.Rule) engine_mod.Error!void {
            const page = &rule.data.page;
            var boxes: std.ArrayList(Context.Box) = .empty;
            for (page.children.items) |child| {
                const margin = &child.data.margin;
                var box: Context.Box = .{ .place = Place.of(margin.name) orelse continue, .text = try self.all(&margin.block) };
                inline for (.{ &box.content, &box.vertical_align }, .{ "content", "vertical-align" }) |said, name| said.* = .{ .text = try self.one(&margin.block, name), .is_important = margin.block.getPropertyPriority(name) };
                self.has_boxes = self.has_boxes or box.content.text.len != 0;
                try boxes.append(self.keep, box);
            }
            const text = try self.all(&page.descriptors.block);
            if (boxes.items.len == 0 and text.len == 0) return;
            var selectors = std.mem.splitSequence(u8, rule.prelude, ", ");
            while (selectors.next()) |selector| try self.out.append(self.keep, .{ .selector = .of(selector), .text = text, .boxes = boxes.items });
        }

        fn all(self: *@This(), block: *const css.declarations.DeclarationBlock) error{OutOfMemory}![]const u8 {
            var text: std.ArrayList(u8) = .empty;
            defer text.deinit(block.allocator);
            try block.serialize(&text);
            return self.keep.dupe(u8, text.items);
        }

        fn one(self: *@This(), block: *const css.declarations.DeclarationBlock, name: []const u8) error{OutOfMemory}![]const u8 {
            var text: std.ArrayList(u8) = .empty;
            defer text.deinit(block.allocator);
            try block.getPropertyValue(name, &text);
            return self.keep.dupe(u8, text.items);
        }

        fn isBefore(_: void, a: Context, b: Context) bool {
            return a.selector.specificity() < b.selector.specificity();
        }
    };
    var reading: Reading = .{ .keep = keep };
    try engine_mod.visitPageRules(document, &reading, Reading.visit);
    if (!reading.has_boxes) return &.{};
    @import("sorting").stable(Context, reading.out.items, {}, Reading.isBefore);
    return reading.out.items;
}

/// Of the first sheet, of the second and all behind it with an even number, and of the third and those: the three that can differ. `begins_right`: the first is a right one.
pub fn papersOf(document: *runtime.Instance, begins_right: bool, scratch: std.mem.Allocator) engine_mod.Error![3]Paper {
    const One = struct {
        selector: Selector,
        rule: *style_rules.Rule,

        fn isBefore(_: void, a: @This(), b: @This()) bool {
            return a.selector.specificity() < b.selector.specificity();
        }
    };
    const Reading = struct {
        scratch: std.mem.Allocator,
        all: std.ArrayList(One) = .empty,

        fn visit(self: *@This(), rule: *style_rules.Rule) engine_mod.Error!void {
            var selectors = std.mem.splitSequence(u8, rule.prelude, ", ");
            while (selectors.next()) |selector| try self.all.append(self.scratch, .{ .selector = .of(selector), .rule = rule });
        }
    };
    var reading: Reading = .{ .scratch = scratch };
    defer reading.all.deinit(scratch);
    try engine_mod.visitPageRules(document, &reading, Reading.visit);
    @import("sorting").stable(One, reading.all.items, {}, One.isBefore);
    var out: [3]Paper = @splat(.{});
    // (What is important is said last, in the same order.)
    for (&out, 1..) |*paper, number| for ([_]bool{ false, true }) |important| for (reading.all.items) |*one| {
        if (one.selector.has(@intCast(number), (number % 2 == 1) == begins_right)) try read(one.rule, important, paper);
    };
    return out;
}

fn read(rule: *style_rules.Rule, important: bool, out: *Paper) error{OutOfMemory}!void {
    const said = &rule.data.page.descriptors;
    const size = said.descriptorValue(.size);
    if (size.len != 0 and said.getPropertyPriority("size") == important) {
        if (sizeOf(size)) |own| out.size, out.orientation = .{ own.size, own.orientation };
    }
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(said.block.allocator);
    for (&out.margins, [_][]const u8{ "margin-top", "margin-right", "margin-bottom", "margin-left" }) |*margin, name| {
        text.clearRetainingCapacity();
        try said.getPropertyValue(name, &text);
        if (text.items.len == 0 or said.getPropertyPriority(name) != important) continue;
        // ("auto" is 0 for a margin of a page box: 6, and the UA's own for `size: auto`.)
        margin.* = if (std.mem.eql(u8, text.items, "auto")) .{} else lengthOf(text.items) orelse continue;
    }
}

const Sizes = std.StaticStringMap([2]f64).initComptime(.{
    .{ "a5", mm(148, 210) },     .{ "a4", mm(210, 297) },     .{ "a3", mm(297, 420) },               .{ "b5", mm(176, 250) },              .{ "b4", mm(250, 353) },
    .{ "jis-b5", mm(182, 257) }, .{ "jis-b4", mm(257, 364) }, .{ "letter", .{ 8.5 * 96, 11 * 96 } }, .{ "legal", .{ 8.5 * 96, 14 * 96 } }, .{ "ledger", .{ 11 * 96, 17 * 96 } },
});

fn mm(width: f64, height: f64) [2]f64 {
    return .{ width / 25.4 * 96, height / 25.4 * 96 };
}

/// `text`, a `size` as page_values.zig has written it.
fn sizeOf(text: []const u8) ?Paper {
    var out: Paper = .{};
    var lengths: [2]f64 = undefined;
    var count: usize = 0;
    var words = std.mem.tokenizeScalar(u8, text, ' ');
    while (words.next()) |word| {
        if (std.mem.eql(u8, word, "auto")) continue;
        if (std.meta.stringToEnum(std.meta.Child(@TypeOf(out.orientation)), word)) |way| {
            out.orientation = way;
        } else if (Sizes.get(word)) |size| {
            out.size = size;
        } else {
            if (count == 2) return null;
            lengths[count] = (lengthOf(word) orelse return null).px;
            count += 1;
        }
    }
    if (count != 0) out.size = .{ lengths[0], lengths[count - 1] };
    if (out.size) |*size| {
        if (!(size[0] > 0 and size[1] > 0)) return null;
        if (out.orientation) |way| if ((way == .landscape) != (size[0] > size[1])) std.mem.swap(f64, &size[0], &size[1]);
    }
    return out;
}

/// "Values in units of em and ex refer to the page context's font", which is the browser's own here.
const font_size = 16;

fn lengthOf(text: []const u8) ?Paper.Length {
    var end = text.len;
    while (end > 0 and (std.ascii.isAlphabetic(text[end - 1]) or text[end - 1] == '%')) end -= 1;
    const number = std.fmt.parseFloat(f64, text[0..end]) catch return null;
    if (!std.math.isFinite(number)) return null;
    const unit = text[end..];
    if (std.mem.eql(u8, unit, "%")) return .{ .share = number / 100 };
    const units = .{ .{ "px", 1.0 }, .{ "in", 96.0 }, .{ "cm", 96.0 / 2.54 }, .{ "mm", 96.0 / 25.4 }, .{ "q", 96.0 / 101.6 }, .{ "pt", 96.0 / 72.0 }, .{ "pc", 16.0 }, .{ "em", font_size }, .{ "rem", font_size }, .{ "ex", font_size / 2 } };
    inline for (units) |own| if (std.ascii.eqlIgnoreCase(unit, own[0])) return .{ .px = number * own[1] };
    return if (unit.len == 0 and number == 0) .{} else null;
}

test "a page's size and margins" {
    const testing = std.testing;
    const a4 = mm(210, 297);
    try testing.expectEqual(a4, sizeOf("a4").?.size.?);
    try testing.expectEqual([2]f64{ a4[1], a4[0] }, sizeOf("a4 landscape").?.size.?);
    try testing.expectEqual([2]f64{ 384, 384 }, sizeOf("4in").?.size.?);
    try testing.expectEqual([2]f64{ 384, 576 }, sizeOf("4in 6in").?.size.?);
    try testing.expect(sizeOf("auto").?.size == null and sizeOf("calc(1px + 1em)") == null and sizeOf("0px") == null);
    const lies = sizeOf("landscape").?;
    // On its own it turns the sheet that there is; and a margin that nothing says is the one that there was.
    try testing.expectEqual([2]f64{ 1056, 816 }, lies.on(816, 1056, @splat(1))[0]);
    var paper = sizeOf("100px 200px").?;
    paper.margins = .{ lengthOf("10%"), lengthOf("10%"), null, lengthOf("1in") };
    try testing.expectEqual([4]f64{ 20, 10, 3, 96 }, paper.on(816, 1056, .{ 1, 2, 3, 4 })[1]);
}

test "which pages a rule is for, and which of two is right" {
    const testing = std.testing;
    try testing.expect(Selector.of("").has(1, true) and Selector.of("").has(8, false));
    const cover: Selector = .of(":first");
    try testing.expect(cover.has(1, true) and !cover.has(2, false));
    const both: Selector = .of(":first:left");
    // (The first page of a document in Arabic is a left one.)
    try testing.expect(both.has(1, false) and !both.has(1, true));
    try testing.expect(!Selector.of("cover").has(1, true) and !Selector.of(":blank").has(2, false) and !Selector.of("cover:first").has(1, true));
    try testing.expect(cover.specificity() > Selector.of(":left:left").specificity() and both.specificity() > cover.specificity() and Selector.of(":right").specificity() > Selector.of("").specificity());
    try testing.expectEqual(Place.top_left_corner, Place.of("top-left-corner").?);
    try testing.expectEqual(null, Place.of("top"));
}
