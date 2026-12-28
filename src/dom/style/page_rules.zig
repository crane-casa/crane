//! What a document's `@page` rules say of the paper that it is printed on (CSS Paged Media 3 4, 7; GitHub #717): how large a sheet is, which way it lies, and its margins.
//!
//! Asked while the document's media are those of paper (html.page_print), so that a rule in `@media print` holds.
//!
//! APPROXIMATIONS: the rules without a page selector alone are read (4.2: `:first`, `:left`, `:right`, `:blank` and named pages, which Chrome 160 knows, and Firefox 161 all but `:blank`; Safari
//! 27.3 reads the margins of a rule and no size), and no page-margin boxes (5: Chrome 160 alone). A length that is a `calc()` or a `var()` is as if it were not there.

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

pub fn paperOf(document: *runtime.Instance) engine_mod.Error!Paper {
    const Reading = struct {
        out: Paper = .{},
        important: bool,

        fn visit(self: *@This(), rule: *style_rules.Rule) engine_mod.Error!void {
            if (rule.prelude.len == 0) try read(rule, self.important, &self.out);
        }
    };
    // (What is important is said last, in the same order.)
    var reading: Reading = .{ .important = false };
    try engine_mod.visitPageRules(document, &reading, Reading.visit);
    reading.important = true;
    try engine_mod.visitPageRules(document, &reading, Reading.visit);
    return reading.out;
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
        if (out.orientation) |way| size.* = if (way == .landscape) .{ @max(size[0], size[1]), @min(size[0], size[1]) } else .{ @min(size[0], size[1]), @max(size[0], size[1]) };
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
