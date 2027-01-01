//! What HTML's rendered text collection (HTML 3.2.7, innerText; the text of a
//! selection) asks of an element's computed style, in one word (GitHub #598).
//!
//! The collection reads eight values of every element it visits: `display`,
//! `visibility`, `white-space-collapse`, `text-transform`, `position`,
//! `float`, `content-visibility` and `content` (a selection's two more). Read one by one
//! from the style's groups seven of them were 44 instructions an element, and what is
//! decided from them as many again. Here they are bits of one word, with the
//! questions the walk asks of nearly every element answered in it
//! (`ordinary`, `block`, `atomic`, `flex_or_grid`, `table_container`).
//!
//! An element's cached style keeps its word as a one-byte code
//! (element_style.Cached.text): nearly every element's is one of 192 (`Code`),
//! read back with one load. The first innerText that reads the element with
//! nothing prepared makes it (engine.WalkedStyles), never the style: a page
//! that reads no text pays nothing, and the byte is one the record padded.
//! Blink's walk reads the bit fields of its layout objects' styles the same
//! way (ComputedStyleBase; ElementInnerTextCollector, core/editing/
//! element_inner_text.cc).

const std = @import("std");
const css = @import("css");
const hot = @import("invariant").hot;
const generated_pictures = @import("generated_pictures.zig");
const values = css.style_values;
const Keyword = values.Keyword;
const Display = values.Display;
const TextTransform = values.TextTransform;
const ComputedStyle = css.computed_style.ComputedStyle;

pub const TextFacts = packed struct(u32) {
    /// Whether this is some style's word: `Code.facts` has none for a code
    /// that stands for no word.
    known: bool = false,

    visible: bool = true,
    whitespace: Whitespace = .collapse,
    /// `content-visibility: hidden`: whether it skips the contents is the
    /// element's to say too (content_visibility.applies).
    contents_hidden: bool = false,
    /// `content-visibility: auto`, which skips them while nobody sees the element (content_visibility.isIrrelevant).
    contents_auto: bool = false,
    /// `position: absolute` or `fixed`.
    out_of_flow: bool = false,
    /// `float` other than `none`.
    floating: bool = false,

    /// `text-transform`; `math-auto` maps nothing here, and is not kept.
    case: Case = .none,
    full_width: bool = false,
    full_size_kana: bool = false,

    /// `display`, but for what no text asks: `list-item`.
    box: Box = .normal,
    outer: Outer = .inline_,
    inner: Inner = .flow,
    internal: Internal = .table_row_group,

    /// An ordinary box that is no table and no formula, its contents not hidden: it adds at
    /// most a block's line breaks or an atomic inline's edges to the text, or,
    /// where it is not visible, ends a line of white space (GitHub #1147).
    ordinary: bool = true,
    /// Display 4's block-level box. But none of a formula: its parts stand beside one another, and its text is one line (src/html/inner_text.zig `enterChain` says which
    /// formula is a block of the page).
    block: bool = false,
    /// An atomic inline by its display (CSS 2 9.2.2): an inline-level box
    /// with a formatting context of its own. A replaced element is one too,
    /// whatever its display.
    atomic: bool = false,
    /// A flex or grid container: its children are items.
    flex_or_grid: bool = false,
    /// A table, or one of its rows or row groups: white space alone in it
    /// makes no box (CSS Tables 3's anonymous boxes).
    table_container: bool = false,

    /// Its `content` is one picture, which most elements show in the place of what is in them (generated_pictures.isTakenBy).
    pictured: bool = false,

    /// Rules make a ::before for it, or an ::after (`generating`). No style's own says so: they are in the line with its text.
    generates_before: bool = false,
    generates_after: bool = false,

    pub const Whitespace = enum(u3) { collapse, discard, preserve, preserve_breaks, preserve_spaces, break_spaces };
    const Case = enum(u2) { none, capitalize, uppercase, lowercase };
    const Box = enum(u2) { normal, none, contents, internal };
    const Outer = enum(u2) { block, inline_, run_in };
    const Inner = enum(u3) { flow, flow_root, table, flex, grid, ruby, math };
    const Internal = enum(u4) {
        table_row_group,
        table_header_group,
        table_footer_group,
        table_row,
        table_cell,
        table_column_group,
        table_column,
        table_caption,
        ruby_base,
        ruby_text,
        ruby_base_container,
        ruby_text_container,
    };

    /// `style`'s facts.
    pub fn of(style: *const ComputedStyle) TextFacts {
        const transform_ = transform: {
            const value = style.at(.text_transform);
            break :transform if (value.* == .text_transform) value.text_transform else TextTransform{};
        };
        const position = style.keywordAt(.position);
        return make(
            style.at(.display).display,
            style.keywordAt(.visibility) == .visible,
            style.keywordAt(.content_visibility),
            same(Whitespace, style.keywordAt(.white_space_collapse)) orelse .collapse,
            position == .absolute or position == .fixed,
            style.keywordAt(.float) != .none,
            transform_,
            style.at(.content).* == .content and generated_pictures.alone(style) != null,
        );
    }

    fn make(display_: Display, visible: bool, contents: Keyword, whitespace: Whitespace, out_of_flow: bool, floating: bool, transform_: TextTransform, pictured: bool) TextFacts {
        const normal = display_.box == .normal;
        return .{
            .known = true,
            .visible = visible,
            .whitespace = whitespace,
            .contents_hidden = contents == .hidden,
            .contents_auto = contents == .auto,
            .out_of_flow = out_of_flow,
            .floating = floating,
            .case = same(Case, transform_.case).?,
            .full_width = transform_.full_width,
            .full_size_kana = transform_.full_size_kana,
            .box = same(Box, display_.box).?,
            .outer = same(Outer, display_.outer).?,
            .inner = same(Inner, display_.inner).?,
            .internal = same(Internal, display_.internal).?,
            .pictured = pictured,
            .ordinary = normal and display_.inner != .table and display_.inner != .math and contents == .visible and !pictured,
            .block = display_.isBlockLevel() and display_.inner != .math,
            .atomic = normal and display_.outer == .inline_ and display_.inner != .flow and display_.inner != .ruby,
            .flex_or_grid = normal and (display_.inner == .flex or display_.inner == .grid),
            .table_container = (normal and display_.inner == .table) or (display_.box == .internal and switch (display_.internal) {
                .table_row, .table_row_group, .table_header_group, .table_footer_group => true,
                else => false,
            }),
        };
    }

    /// These, of an element that rules make a ::before or an ::after for. It is not `ordinary` then, and no `Code` stands for it: nobody else is asked for one.
    pub fn generating(self: TextFacts, before: bool, after: bool) callconv(hot) TextFacts {
        if (!before and !after) return self;
        var out = self;
        out.generates_before = before;
        out.generates_after = after;
        out.ordinary = false;
        return out;
    }

    /// These, of an element whose box is a block whatever its style says (Display 4 2.7;
    /// rendered_legend.zig).
    pub fn blockified(self: TextFacts) TextFacts {
        const contents: Keyword = if (self.contents_hidden) .hidden else if (self.contents_auto) .auto else .visible;
        return make(self.display().blockified(), self.visible, contents, self.whitespace, self.out_of_flow, self.floating, self.transform(), self.pictured).generating(self.generates_before, self.generates_after);
    }

    /// `display`, but for the parts no text asks (`list-item`, the legacy
    /// box).
    pub fn display(self: TextFacts) Display {
        return .{
            .box = same(Display.Box, self.box).?,
            .outer = same(Display.Outer, self.outer).?,
            .inner = same(Display.Inner, self.inner).?,
            .internal = same(Display.Internal, self.internal).?,
        };
    }

    pub fn transform(self: TextFacts) TextTransform {
        return .{ .case = same(TextTransform.Case, self.case).?, .full_width = self.full_width, .full_size_kana = self.full_size_kana };
    }

    /// Whether `text-transform` changes any code point.
    pub inline fn transforms(self: TextFacts) bool {
        return self.case != .none or self.full_width or self.full_size_kana;
    }

    /// Whether the box is one of the layout-internal ones named `internal`.
    pub inline fn isInternal(self: TextFacts, internal: Internal) bool {
        return self.box == .internal and self.internal == internal;
    }
};

/// A word in one byte: that of an element with no text-transform and its
/// contents not hidden, one of sixteen displays and one of three
/// white-space-collapse values; or one that is not visible, as everything in a
/// closed menu may be, whose white space collapses, of fourteen displays. Any
/// other word is made from the style again at every walk (`uncommon`).
pub const Code = packed struct(u8) {
    display: u4 = 0,
    whitespace: enum(u2) { collapse, preserve, preserve_breaks, unseen } = .unseen,
    out_of_flow: bool = false,
    floating: bool = false,

    /// No walk asked yet.
    pub const unknown: Code = .{};
    pub const uncommon: Code = .{ .display = 1 };

    /// The word this code stands for: one that is not `known` for the two
    /// codes that stand for none.
    pub inline fn facts(self: Code) TextFacts {
        return words[@as(u8, @bitCast(self))];
    }

    /// The code of `word`, or `uncommon`.
    pub fn of(word: TextFacts) Code {
        for (0..displays.len) |i| {
            const code: Code = .{
                .display = @intCast(i),
                .whitespace = if (!word.visible) .unseen else switch (word.whitespace) {
                    .collapse => .collapse,
                    .preserve => .preserve,
                    .preserve_breaks => .preserve_breaks,
                    else => return uncommon,
                },
                .out_of_flow = word.out_of_flow,
                .floating = word.floating,
            };
            if (code.facts() == word) return code;
        }
        return uncommon;
    }

    const displays = [16]Display{
        .inline_flow,
        .block_flow,
        .{ .outer = .inline_, .inner = .flow_root },
        .{ .outer = .block, .inner = .flow_root },
        .{ .outer = .block, .inner = .flex },
        .{ .outer = .inline_, .inner = .flex },
        .{ .outer = .block, .inner = .grid },
        .{ .outer = .inline_, .inner = .grid },
        .none,
        .contents,
        .{ .outer = .block, .inner = .table },
        .{ .box = .internal, .internal = .table_row },
        .{ .box = .internal, .internal = .table_row_group },
        .{ .box = .internal, .internal = .table_header_group },
        .{ .box = .internal, .internal = .table_cell },
        .{ .box = .internal, .internal = .table_caption },
    };

    /// The displays of an element that is not visible: `displays` but for the
    /// last two, two places on. `unknown` and `uncommon` have the first two.
    const unseen_displays: [16]?Display = moved: {
        var made: [16]?Display = @splat(null);
        for (displays[0..14], made[2..]) |display_, *place| place.* = display_;
        break :moved made;
    };

    const words: [256]TextFacts = words: {
        @setEvalBranchQuota(20_000);
        var made: [256]TextFacts = @splat(.{});
        for (&made, 0..) |*word, i| {
            const code: Code = @bitCast(@as(u8, i));
            const whitespace: TextFacts.Whitespace = switch (code.whitespace) {
                .collapse => .collapse,
                .preserve => .preserve,
                .preserve_breaks => .preserve_breaks,
                .unseen => {
                    const display_ = unseen_displays[code.display] orelse continue;
                    word.* = .make(display_, false, .visible, .collapse, code.out_of_flow, code.floating, .{}, false);
                    continue;
                },
            };
            word.* = .make(displays[code.display], true, .visible, whitespace, code.out_of_flow, code.floating, .{}, false);
        }
        break :words made;
    };
};

/// The value of `To` that has `from`'s name: null when none has.
fn same(comptime To: type, from: anytype) ?To {
    return switch (from) {
        inline else => |tag| comptime if (@hasField(To, @tagName(tag))) @field(To, @tagName(tag)) else null,
    };
}

test "a style's text facts are its values, every one of each" {
    const testing = std.testing;
    const style = try ComputedStyle.initial(testing.allocator);
    defer style.destroy();
    // The facts' own defaults are the initial values'.
    try testing.expectEqual(TextFacts{ .known = true }, TextFacts.of(style));

    inline for (.{ Keyword.collapse, .discard, .preserve, .preserve_breaks, .preserve_spaces, .break_spaces }) |keyword| {
        try style.set(.white_space_collapse, .{ .keyword = keyword });
        try testing.expectEqualStrings(@tagName(keyword), @tagName(TextFacts.of(style).whitespace));
    }
    inline for (.{ Keyword.static, .relative, .absolute, .fixed, .sticky }) |keyword| {
        try style.set(.position, .{ .keyword = keyword });
        try testing.expectEqual(keyword == .absolute or keyword == .fixed, TextFacts.of(style).out_of_flow);
    }
    inline for (.{ Keyword.none, .left, .right }) |keyword| {
        try style.set(.float, .{ .keyword = keyword });
        try testing.expectEqual(keyword != .none, TextFacts.of(style).floating);
    }
    inline for (.{ Keyword.visible, .auto, .hidden }) |keyword| {
        try style.set(.content_visibility, .{ .keyword = keyword });
        try testing.expectEqual(keyword == .hidden, TextFacts.of(style).contents_hidden);
        try testing.expectEqual(keyword == .auto, TextFacts.of(style).contents_auto);
        try testing.expectEqual(keyword == .visible, TextFacts.of(style).ordinary);
    }
    try style.set(.content_visibility, .{ .keyword = .visible });
    inline for (.{ Keyword.visible, .hidden, .collapse }) |keyword| {
        try style.set(.visibility, .{ .keyword = keyword });
        try testing.expectEqual(keyword == .visible, TextFacts.of(style).visible);
        try testing.expect(TextFacts.of(style).ordinary);
    }
    try style.set(.visibility, .{ .keyword = .visible });
    for (std.enums.values(TextTransform.Case)) |case| for ([_]bool{ false, true }) |full_width| for ([_]bool{ false, true }) |kana| {
        const transform: TextTransform = .{ .case = case, .full_width = full_width, .full_size_kana = kana, .math_auto = kana };
        try style.set(.text_transform, .{ .text_transform = transform });
        const facts = TextFacts.of(style);
        var kept = transform;
        kept.math_auto = false;
        try testing.expect(kept.eql(facts.transform()));
        try testing.expectEqual(!kept.isNone(), facts.transforms());
    };
    // Every display there is, and what the walk asks of it.
    for (std.enums.values(Display.Box)) |box| for (std.enums.values(Display.Outer)) |outer| for (std.enums.values(Display.Inner)) |inner| for (std.enums.values(Display.Internal)) |internal| {
        const display_: Display = .{ .box = box, .outer = outer, .inner = inner, .internal = internal };
        try style.set(.display, .{ .display = display_ });
        const facts = TextFacts.of(style);
        try testing.expect(std.meta.eql(display_, facts.display()));
        try testing.expectEqual(display_.isBlockLevel() and display_.inner != .math, facts.block);
        const inline_level = box == .normal and outer == .inline_;
        try testing.expectEqual(inline_level and (inner == .flow_root or inner == .table or inner == .flex or inner == .grid or inner == .math), facts.atomic);
        try testing.expectEqual(box == .normal and (inner == .flex or inner == .grid), facts.flex_or_grid);
        try testing.expectEqual(box == .normal and inner != .table and inner != .math, facts.ordinary);
        try testing.expectEqual(box == .internal and internal == .table_cell, facts.isInternal(.table_cell));
        const rows = internal == .table_row or internal == .table_row_group or internal == .table_header_group or internal == .table_footer_group;
        try testing.expectEqual((box == .normal and inner == .table) or (box == .internal and rows), facts.table_container);
        // Its byte gives it back, or says that it does not.
        const code = Code.of(facts);
        try testing.expect(code == Code.uncommon or code.facts() == facts);
    };
}

test "a word's code gives the word back, and the ordinary displays each have one" {
    const testing = std.testing;
    try testing.expect(!Code.unknown.facts().known and !Code.uncommon.facts().known);
    var words: usize = 0;
    for (0..256) |i| {
        const code: Code = @bitCast(@as(u8, @intCast(i)));
        const word = code.facts();
        if (!word.known) continue;
        words += 1;
        // Two displays may be one word (a run-in's), never one code two.
        try testing.expect(Code.of(word).facts() == word);
    }
    try testing.expectEqual(@as(usize, 192 + 4 * 14), words);
    const style = try ComputedStyle.initial(testing.allocator);
    defer style.destroy();
    for ([_]Display{ .inline_flow, .block_flow, .{ .outer = .block, .list_item = true }, .none, .contents, .{ .outer = .inline_, .inner = .flow_root }, .{ .outer = .block, .inner = .flex } }) |display_| {
        try style.set(.display, .{ .display = display_ });
        try testing.expect(Code.of(TextFacts.of(style)) != Code.uncommon);
    }
    // One that is not visible has one too, where its white space collapses.
    try style.set(.visibility, .{ .keyword = .hidden });
    for ([_]Display{ .inline_flow, .block_flow, .{ .outer = .block, .list_item = true }, .contents, .{ .outer = .block, .inner = .flex }, .{ .outer = .block, .inner = .grid }, .{ .box = .internal, .internal = .table_row } }) |display_| {
        try style.set(.display, .{ .display = display_ });
        const code = Code.of(TextFacts.of(style));
        try testing.expect(code != Code.uncommon and code != Code.unknown and !code.facts().visible);
    }
    // What a code does not hold makes a word uncommon.
    try style.set(.display, .{ .display = .block_flow });
    try style.set(.white_space_collapse, .{ .keyword = .preserve });
    try testing.expect(Code.of(TextFacts.of(style)) == Code.uncommon);
    try style.set(.white_space_collapse, .{ .keyword = .collapse });
    try style.set(.visibility, .{ .keyword = .visible });
    try style.set(.text_transform, .{ .text_transform = .{ .case = .uppercase } });
    try testing.expect(Code.of(TextFacts.of(style)) == Code.uncommon);
}
