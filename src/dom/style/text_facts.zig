//! What HTML's rendered text collection (HTML 3.2.7, innerText; the text of a
//! selection) asks of an element's computed style, in one word (GitHub #598).
//!
//! The collection reads nine values of every element it visits: `display`,
//! `visibility`, `white-space-collapse`, `text-transform`, `position`,
//! `float`, `user-select`, `content-visibility` and `interactivity`. Read one
//! by one from the style's groups they were 44 instructions an element, and
//! what is decided from them as many again. Here they are bits of one word,
//! with the four questions the walk asks of nearly every element answered in
//! it (`ordinary`, `block`, `atomic`, `flex_or_grid`).
//!
//! An element's cached style keeps its word (element_style.Cached.text). The
//! first innerText that reads the element with nothing prepared makes it
//! (engine.WalkedStyles), never the style: a page that reads no text pays
//! nothing, and the word lies in bytes the record padded. Blink's walk reads
//! the bit fields of its layout objects' styles the same way
//! (ComputedStyleBase; ElementInnerTextCollector, core/editing/
//! element_inner_text.cc).

const std = @import("std");
const css = @import("css");
const values = css.style_values;
const Keyword = values.Keyword;
const Display = values.Display;
const TextTransform = values.TextTransform;
const ComputedStyle = css.computed_style.ComputedStyle;

pub const TextFacts = packed struct(u32) {
    /// Whether this word was made: a cached style's is not before a walk
    /// asks for it.
    known: bool = false,

    visible: bool = true,
    whitespace: Whitespace = .collapse,
    user_select: UserSelect = .auto,
    /// `interactivity: inert`.
    inert: bool = false,
    /// `content-visibility: hidden`: whether it skips the contents is the
    /// element's to say too (content_visibility.applies).
    contents_hidden: bool = false,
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

    /// Visible, with an ordinary box that is no table, its contents not
    /// hidden: it adds at most a block's line breaks or an atomic inline's
    /// edges to the text.
    ordinary: bool = true,
    /// Display 4's block-level box.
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

    pub const Whitespace = enum(u3) { collapse, discard, preserve, preserve_breaks, preserve_spaces, break_spaces };
    pub const UserSelect = enum(u3) { auto, text, none, contain, all };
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
        const display_ = style.at(.display).display;
        const transform_ = transform: {
            const value = style.at(.text_transform);
            break :transform if (value.* == .text_transform) value.text_transform else TextTransform{};
        };
        const position = style.keywordAt(.position);
        const visible = style.keywordAt(.visibility) == .visible;
        const contents_hidden = style.keywordAt(.content_visibility) == .hidden;
        const normal = display_.box == .normal;
        return .{
            .known = true,
            .visible = visible,
            .whitespace = same(Whitespace, style.keywordAt(.white_space_collapse)) orelse .collapse,
            .user_select = same(UserSelect, style.keywordAt(.user_select)) orelse .auto,
            .inert = style.keywordAt(.interactivity) == .inert,
            .contents_hidden = contents_hidden,
            .out_of_flow = position == .absolute or position == .fixed,
            .floating = style.keywordAt(.float) != .none,
            .case = same(Case, transform_.case).?,
            .full_width = transform_.full_width,
            .full_size_kana = transform_.full_size_kana,
            .box = same(Box, display_.box).?,
            .outer = same(Outer, display_.outer).?,
            .inner = same(Inner, display_.inner).?,
            .internal = same(Internal, display_.internal).?,
            .ordinary = visible and normal and display_.inner != .table and !contents_hidden,
            .block = display_.isBlockLevel(),
            .atomic = normal and display_.outer == .inline_ and display_.inner != .flow and display_.inner != .ruby,
            .flex_or_grid = normal and (display_.inner == .flex or display_.inner == .grid),
            .table_container = (normal and display_.inner == .table) or (display_.box == .internal and switch (display_.internal) {
                .table_row, .table_row_group, .table_header_group, .table_footer_group => true,
                else => false,
            }),
        };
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
    inline for (.{ Keyword.auto, .text, .none, .contain, .all }) |keyword| {
        try style.set(.user_select, .{ .keyword = keyword });
        try testing.expectEqualStrings(@tagName(keyword), @tagName(TextFacts.of(style).user_select));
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
        try testing.expectEqual(keyword != .hidden, TextFacts.of(style).ordinary);
    }
    try style.set(.content_visibility, .{ .keyword = .visible });
    inline for (.{ Keyword.visible, .hidden, .collapse }) |keyword| {
        try style.set(.visibility, .{ .keyword = keyword });
        try testing.expectEqual(keyword == .visible, TextFacts.of(style).visible);
        try testing.expectEqual(keyword == .visible, TextFacts.of(style).ordinary);
    }
    try style.set(.visibility, .{ .keyword = .visible });
    inline for (.{ Keyword.auto, .inert }) |keyword| {
        try style.set(.interactivity, .{ .keyword = keyword });
        try testing.expectEqual(keyword == .inert, TextFacts.of(style).inert);
    }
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
        try testing.expectEqual(display_.isBlockLevel(), facts.block);
        const inline_level = box == .normal and outer == .inline_;
        try testing.expectEqual(inline_level and (inner == .flow_root or inner == .table or inner == .flex or inner == .grid or inner == .math), facts.atomic);
        try testing.expectEqual(box == .normal and (inner == .flex or inner == .grid), facts.flex_or_grid);
        try testing.expectEqual(box == .normal and inner != .table, facts.ordinary);
        try testing.expectEqual(box == .internal and internal == .table_cell, facts.isInternal(.table_cell));
        const rows = internal == .table_row or internal == .table_row_group or internal == .table_header_group or internal == .table_footer_group;
        try testing.expectEqual((box == .normal and inner == .table) or (box == .internal and rows), facts.table_container);
    };
}
