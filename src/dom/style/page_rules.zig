//! A document's `@page` rules (CSS Paged Media 3 4 to 7; GitHub #717): which sheet each is for, which of them are right where several say something, and what they say.
//!
//! Asked while the document's media are those of paper (html.page_print), so that a rule in `@media print` holds. What the declarations come to is a style, and made as one: html.page_contexts.

const std = @import("std");
const css = @import("css");
const runtime = @import("runtime");
const engine_mod = @import("engine.zig");
const layout_source = @import("../layout_source.zig");
const style_rules = @import("rules.zig");

/// Which of the sixteen places in the margins a box has (5), in the order that they are painted in.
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

/// A sheet, as far as a rule asks: `name` as layout_source.pageNameNumber has it, 0 for none.
pub const Kind = struct {
    name: u32 = 0,
    is_first: bool = false,
    is_right: bool = true,
    is_blank: bool = false,
};

/// Which sheets a rule is for (4.2).
pub const Selector = struct {
    name: u32 = 0,
    first: u8 = 0,
    blank: u8 = 0,
    left: u8 = 0,
    right: u8 = 0,

    /// `text`, one of a list as css.page_values has written it.
    fn of(text: []const u8) Selector {
        const end = std.mem.findScalar(u8, text, ':') orelse text.len;
        var out: Selector = .{ .name = if (end == 0) 0 else layout_source.pageNameNumber(text[0..end]) };
        var words = std.mem.tokenizeScalar(u8, text[end..], ':');
        while (words.next()) |word| inline for (.{ "first", "blank", "left", "right" }) |name| if (std.mem.eql(u8, word, name)) {
            @field(out, name) +|= 1;
        };
        return out;
    }

    pub fn has(self: Selector, kind: Kind) bool {
        return (self.name == 0 or self.name == kind.name) and (self.first == 0 or kind.is_first) and (self.blank == 0 or kind.is_blank) and (self.left == 0 or !kind.is_right) and (self.right == 0 or kind.is_right);
    }

    /// 4.4.
    fn specificity(self: Selector) u32 {
        return @as(u32, @intFromBool(self.name != 0)) << 16 | @as(u32, self.first +| self.blank) << 8 | (self.left +| self.right);
    }
};

/// What one rule says of the pages of one of its selectors.
pub const Rule = struct {
    selector: Selector,
    layer: u16,
    /// Of the page, all but its descriptors.
    text: []const u8,
    size: Said = .{},
    orientation: Said = .{},
    boxes: []const Box,

    pub const Box = struct {
        place: Place,
        text: []const u8,
        content: Said = .{},
    };

    fn isBefore(_: void, a: Rule, b: Rule) bool {
        return if (a.layer != b.layer) a.layer < b.layer else a.selector.specificity() < b.selector.specificity();
    }
};

pub const Said = struct {
    text: []const u8 = "",
    is_important: bool = false,

    /// `next` is said behind this, by a rule that is no less specific.
    pub fn then(self: *Said, next: Said) void {
        if (next.text.len != 0 and (next.is_important or !self.is_important)) self.* = next;
    }
};

/// The rules, the one that is right in the end last, in `keep`.
pub fn rulesOf(document: *runtime.Instance, keep: std.mem.Allocator) engine_mod.Error![]const Rule {
    const Reading = struct {
        keep: std.mem.Allocator,
        out: std.ArrayList(Rule) = .empty,

        fn visit(self: *@This(), rule: *style_rules.Rule, layer: u16) engine_mod.Error!void {
            const page = &rule.data.page;
            var boxes: std.ArrayList(Rule.Box) = .empty;
            for (page.children.items) |child| {
                const margin = &child.data.margin;
                const place = Place.of(margin.name) orelse continue;
                try boxes.append(self.keep, .{ .place = place, .text = try self.all(&margin.block), .content = .{ .text = try self.one(&margin.block, "content"), .is_important = margin.block.getPropertyPriority("content") } });
            }
            const said = &page.descriptors;
            var own: Rule = .{ .selector = .{}, .layer = layer, .text = try self.all(&said.block), .boxes = boxes.items };
            inline for (.{ &own.size, &own.orientation }, .{ .size, .page_orientation }) |to, descriptor| to.* = .{ .text = try self.keep.dupe(u8, said.descriptorValue(descriptor)), .is_important = said.getPropertyPriority(css.page_values.Descriptor.name(descriptor)) };
            var selectors = std.mem.splitSequence(u8, rule.prelude, ", ");
            while (selectors.next()) |selector| {
                own.selector = .of(selector);
                try self.out.append(self.keep, own);
            }
        }

        fn all(self: *@This(), block: *const css.declarations.DeclarationBlock) error{OutOfMemory}![]const u8 {
            var text: std.ArrayList(u8) = .empty;
            defer text.deinit(block.allocator);
            try block.serialize(&text);
            return self.withAddresses(text.items, block, null);
        }

        fn one(self: *@This(), block: *const css.declarations.DeclarationBlock, name: []const u8) error{OutOfMemory}![]const u8 {
            var text: std.ArrayList(u8) = .empty;
            defer text.deinit(block.allocator);
            try block.getPropertyValue(name, &text);
            return self.withAddresses(text.items, block, name);
        }

        /// `text`, the declarations of `block` or the value of the one called `only`, with each address in it as it is from anywhere: it is another document whose elements get them.
        fn withAddresses(self: *@This(), text: []const u8, block: *const css.declarations.DeclarationBlock, only: ?[]const u8) error{OutOfMemory}![]const u8 {
            var urls: std.ArrayList([]const u8) = .empty;
            for (block.entries.items) |*entry| if (only == null or std.mem.eql(u8, entry.name(), only.?)) switch (entry.*) {
                .typed => |*declaration| if (declaration.value == .value) for (declaration.value.value.resourceUrls()) |*url| {
                    if (url.valid and !url.local_fragment) try urls.append(self.keep, url.url);
                },
                else => {},
            };
            var out: std.ArrayList(u8) = .empty;
            var at: usize = 0;
            for (urls.items) |url| {
                const begins = (std.mem.findPos(u8, text, at, "url(") orelse break) + "url(".len;
                const quote = if (begins < text.len and (text[begins] == '"' or text[begins] == '\'')) text[begins .. begins + 1] else "";
                const ends = std.mem.findPos(u8, text, begins + quote.len, if (quote.len != 0) quote else ")") orelse break;
                try out.appendSlice(self.keep, text[at..begins]);
                try out.print(self.keep, "\"{s}\"", .{url});
                at = ends + quote.len;
            }
            try out.appendSlice(self.keep, text[at..]);
            return out.items;
        }
    };
    var reading: Reading = .{ .keep = keep };
    try engine_mod.visitPageRules(document, &reading, Reading.visit);
    @import("sorting").stable(Rule, reading.out.items, {}, Rule.isBefore);
    return reading.out.items;
}

/// `size` (7.1): a page box of so much, in px or in lengths that a style is to say, and the way that it lies.
pub const Size = struct {
    box: ?[2]f64 = null,
    lengths: ?[2][]const u8 = null,
    lies: ?enum { portrait, landscape } = null,

    /// `text` as page_values.zig has written it.
    pub fn of(text: []const u8) Size {
        var out: Size = .{};
        // (A length may be a `calc()` with spaces in it.)
        var at: usize = 0;
        while (at < text.len) {
            var deep: usize = 0;
            var end = at;
            while (end < text.len and (deep != 0 or text[end] != ' ')) : (end += 1) switch (text[end]) {
                '(' => deep += 1,
                ')' => deep -|= 1,
                else => {},
            };
            const word = text[at..end];
            at = end + 1;
            if (word.len == 0 or std.mem.eql(u8, word, "auto")) continue;
            if (std.meta.stringToEnum(std.meta.Child(@TypeOf(out.lies)), word)) |way| {
                out.lies = way;
            } else if (named.get(word)) |size| {
                out.box = size;
            } else if (out.lengths) |*both| {
                both[1] = word;
            } else out.lengths = .{ word, word };
        }
        return out;
    }

    const named = std.StaticStringMap([2]f64).initComptime(.{
        .{ "a5", mm(148, 210) },     .{ "a4", mm(210, 297) },     .{ "a3", mm(297, 420) },               .{ "b5", mm(176, 250) },              .{ "b4", mm(250, 353) },
        .{ "jis-b5", mm(182, 257) }, .{ "jis-b4", mm(257, 364) }, .{ "letter", .{ 8.5 * 96, 11 * 96 } }, .{ "legal", .{ 8.5 * 96, 14 * 96 } }, .{ "ledger", .{ 11 * 96, 17 * 96 } },
    });

    fn mm(width: f64, height: f64) [2]f64 {
        return .{ width / 25.4 * 96, height / 25.4 * 96 };
    }
};

test "a page's size" {
    const testing = std.testing;
    const a4 = Size.mm(210, 297);
    try testing.expectApproxEqAbs(793.7, a4[0], 0.01);
    try testing.expectEqual(a4, Size.of("a4").box.?);
    const lies = Size.of("a4 landscape");
    try testing.expect(std.meta.eql(lies.box, a4) and lies.lies == .landscape);
    try testing.expectEqualStrings("4in", Size.of("4in").lengths.?[1]);
    const two = Size.of("calc(1px + 1em) 6in").lengths.?;
    try testing.expectEqualStrings("calc(1px + 1em)", two[0]);
    try testing.expectEqualStrings("6in", two[1]);
    try testing.expectEqual(Size{}, Size.of("auto"));
}

test "which pages a rule is for, and which of two is right" {
    const testing = std.testing;
    const first: Kind = .{ .is_first = true };
    const second: Kind = .{ .is_right = false };
    try testing.expect(Selector.of("").has(first) and Selector.of("").has(second));
    const cover: Selector = .of(":first");
    try testing.expect(cover.has(first) and !cover.has(second));
    const both: Selector = .of(":first:left");
    // (The first page of a document in Arabic is a left one.)
    try testing.expect(both.has(.{ .is_first = true, .is_right = false }) and !both.has(first));
    const named: Selector = .of("cover:first");
    try testing.expect(!named.has(first) and named.has(.{ .name = layout_source.pageNameNumber("cover"), .is_first = true }) and !Selector.of(":blank").has(second) and Selector.of(":blank").has(.{ .is_blank = true }));
    const rising = [_][]const u8{ "", ":right", ":left:left", ":first", ":first:left", "cover", "cover:left" };
    for (rising[1..], rising[0 .. rising.len - 1]) |more, less| try testing.expect(Selector.of(more).specificity() > Selector.of(less).specificity());
    try testing.expectEqual(Place.top_left_corner, Place.of("top-left-corner").?);
    try testing.expectEqual(null, Place.of("top"));
}
