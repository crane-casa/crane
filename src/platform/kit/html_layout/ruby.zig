//! Ruby: a text over the characters that it says something of, each pair of them beside the next (CSS Ruby 1; HTML 4.5.10).
//!
//! What is in a `display: ruby` box is put into columns when the boxes are made, and laid out as any other box is: a column is an inline block, as wide as the wider of its two texts, with the small one
//! as a block above the large one and both in the middle. So a line breaks between two columns and in none, and stands on the line of the large text, which is the last one of its block (2.2, 3.1).
//!
//! The leading of the lines is not between the two: "the ruby annotation ... is positioned so that ... there is no gap", so each block of a small text begins so much higher (`columnIn`).
//!
//! The narrower of the two has its letters apart, so that it is as wide as the other (4.3, `Breaker.spreadOut`), or stands where `ruby-align` says.
//!
//! A small text that is wider than what it is over goes over the text beside that a little (`Over`; 5.1, `ruby-overhang`). A tree with such boxes is made as a whole for every change of it.

const std = @import("std");
const block_layout = @import("block.zig");
const box_tree = @import("box_tree.zig");
const inline_layout = @import("inline.zig");
const justified = @import("justified.zig");
const style_mod = @import("style.zig");
const text_metrics = @import("text_metrics.zig");
const platform = @import("platform");

const Allocator = std.mem.Allocator;
const Builder = box_tree.Builder;
const Index = box_tree.Index;
const LayoutStyle = platform.LayoutStyle;

/// Whether a box of that `display` is a ruby or a part of one.
pub fn isOf(display: *const platform.LayoutDisplay) bool {
    return switch (display.box) {
        .normal => display.inner == .ruby,
        .internal => switch (display.internal) {
            .ruby_base, .ruby_text, .ruby_base_container, .ruby_text_container => true,
            else => false,
        },
        else => false,
    };
}

/// Whether it is a base or a text, in which a part of a ruby is as loose as anywhere else.
pub fn isPartOfContent(display: *const platform.LayoutDisplay) bool {
    return display.box == .internal and (display.internal == .ruby_base or display.internal == .ruby_text);
}

/// Whether that is the base or a text of one column, in the block that is its place there.
pub fn isPart(box: *const box_tree.Box) bool {
    return box.kind == .inline_box and box.node.id != 0 and box.style.display.box == .internal and (box.style.display.internal == .ruby_base or box.style.display.internal == .ruby_text);
}

/// Whether line break `index` is in one: "convert all forced line breaks inside ruby [...] as defined for collapsible segment breaks" (2.2, 7), which there is none of between two letters of `<br>`.
pub fn hasLineBreak(tree: *const box_tree.Tree, index: Index) bool {
    var at = tree.get(index).parent;
    while (at != box_tree.none) : (at = tree.get(at).parent) {
        const box = tree.get(at);
        if (isOf(&box.style.display)) return true;
        if (box.node.id != 0 and box.kind != .inline_box) return false;
    }
    return false;
}

/// The block of the text that ruby column `index` is over; null for a box that is none (`columnIn`).
pub fn baseOf(tree: *const box_tree.Tree, index: Index) ?Index {
    if (tree.get(index).node.id != 0) return null;
    var it = tree.children(index);
    while (it.next()) |child| if (tree.get(child).kind == .anonymous_block and tree.get(child).style.line_if_empty) return child;
    return null;
}

/// How far the small text of a column goes beyond what it is over, on the side where the line begins and on the other, and so may be over what is there.
///
/// "Whether, how much, and under which conditions to overhang are determined by the UA" (5.1, `auto`): half a letter of the small text over other text that is no larger than what it is over, so in Chrome
/// 160 and Safari 27.3 (JIS X 4051's rule for kana; Firefox 162 has no overhang). With `spaces` it "must not overlap adjacent boxes, except over adjacent spaces", as far as those go, which Chrome alone has.
pub const Over = struct {
    before: f64,
    behind: f64,
    spaces: bool,
    /// The font size of what it is over.
    size: f64,

    /// Of column `index`; null for a box that is none, and for one whose small text is not wider.
    pub fn of(ctx: *block_layout.Context, index: Index) Allocator.Error!?Over {
        const tree = ctx.tree;
        const base = baseOf(tree, index) orelse return null;
        var most: f64 = 0;
        var half: f64 = 0;
        var it = tree.children(index);
        while (it.next()) |child| if (child != base) {
            const wide = (try block_layout.intrinsicContent(ctx, child)).max;
            if (wide <= most) continue;
            most = wide;
            half = tree.get(child).style.font_size / 2;
        };
        const under = (try block_layout.intrinsicContent(ctx, base)).max;
        const room = most - under;
        // (One that is over nothing stands by itself: Firefox 162 and Safari 27.3.)
        if (!(room > 0 and under > 0)) return null;
        const style = tree.get(base).style;
        const both: [2]f64 = switch (style.ruby_align) {
            .start => .{ 0, room },
            .center => @splat(room / 2),
            .space_around => @splat(room / 2 / @as(f64, @floatFromInt(placesIn(ctx, base) + 1))),
            // (What it is over is as wide as it then: Chrome 160.)
            .space_between => return null,
        };
        const limit = if (style.ruby_over_spaces) room else half;
        return .{ .before = whole(@min(both[0], limit)), .behind = whole(@min(both[1], limit)), .spaces = style.ruby_over_spaces, .size = style.font_size };
    }

    /// In 64ths of a px, which are what the browsers count in: a part of a third is one that no script can add to without a rest (WPT css/css-ruby/position-relative.html).
    fn whole(px: f64) f64 {
        return @floor(px * 64) / 64;
    }

    /// In how many places the letters in `base` are apart where they have more room than they need (inline.zig `Breaker.spreadOut`). White space that collapses is one space, and at an end none.
    fn placesIn(ctx: *const block_layout.Context, base: Index) usize {
        const tree = ctx.tree;
        var count: usize = 0;
        var before: u21 = 0;
        var is_spaced = false;
        var at = tree.get(base).first_child;
        while (at != box_tree.none) : (at = tree.following(at, base)) {
            if (tree.get(at).kind != .text) continue;
            const text = box_tree.shownOf(tree, ctx.reader, at).shown;
            const collapse = tree.get(at).style.white_space_collapse == .collapse;
            var i: usize = 0;
            while (i < text.len) {
                const letter = text[i..][0..text_metrics.letterLength(text[i..])];
                const first, const last = text_metrics.ends(letter);
                if (collapse and (first == ' ' or first == '\t' or first == '\n')) {
                    is_spaced = before != 0;
                } else if (first != 0) {
                    if (is_spaced) {
                        count += @intFromBool(justified.isPlace(.auto, before, ' '));
                        before = ' ';
                        is_spaced = false;
                    }
                    if (before != 0) count += @intFromBool(justified.isPlace(.auto, before, first));
                    before = last;
                }
                i += letter.len;
            }
        }
        return count;
    }
};

const Kind = enum { base, bases, note, notes, white, other };

/// Texts of one level: each is of the base in its place, or the one is of all bases.
const Level = struct { notes: std.ArrayList(Index) = .empty, is_of_all: bool = false, is_under: bool = false };

/// A text of a column. `is_under`: `ruby-position`, which is of annotation containers (4.1): one that has none around it is in one of nobody's, as the ruby has it.
const Note = struct { box: Index, is_under: bool };

/// 2.2, "box fixup" and "annotation pairing", for the ruby box `index`.
pub fn arrange(b: *Builder, index: Index) Allocator.Error!void {
    const tree = b.tree;
    var it = tree.children(index);
    const has_notes = while (it.next()) |child| {
        const kind = kindOf(b, child);
        if (kind == .note or kind == .notes) break true;
    } else false;
    if (!has_notes) return;
    const scratch = b.reader.scratch;
    const kids = try b.takeChildren(index);
    var one: Segment = .{};
    for (kids, 0..) |kid, i| switch (kindOf(b, kid)) {
        .base => {
            if (one.levels.items.len != 0) try one.end(b, index);
            try one.base(scratch, kid);
            one.is_open = false;
            one.is_noting = false;
        },
        .bases => {
            if (one.levels.items.len != 0) try one.end(b, index);
            const own = try b.takeChildren(kid);
            // (What is in no base is in one of nobody's, with all that is beside it.)
            var is_open = false;
            for (own, 0..) |each, k| switch (kindOf(b, each)) {
                .white => {
                    const goes_on = is_open and k + 1 != own.len and kindOf(b, own[k + 1]) == .other;
                    if (goes_on) {
                        try one.bases.items[one.bases.items.len - 1].append(scratch, each);
                    } else if (k != 0 and k + 1 != own.len) {
                        one.space = each;
                    } else tree.freeSubtree(b.allocator, each);
                },
                .other => {
                    if (is_open) try one.bases.items[one.bases.items.len - 1].append(scratch, each) else try one.base(scratch, each);
                    is_open = true;
                },
                .base, .bases, .note, .notes => {
                    try one.base(scratch, each);
                    is_open = false;
                },
            };
            tree.freeSubtree(b.allocator, kid);
            one.is_open = false;
            one.is_noting = false;
        },
        .note => {
            if (!one.is_noting) try one.levels.append(scratch, .{ .is_under = tree.nodeStyle(index).ruby_under });
            try one.levels.items[one.levels.items.len - 1].notes.append(scratch, kid);
            one.is_noting = true;
        },
        .notes => {
            var level: Level = .{ .is_of_all = true, .is_under = tree.nodeStyle(kid).ruby_under };
            var each = tree.children(kid);
            while (each.next()) |own| if (kindOf(b, own) == .note) {
                level.is_of_all = false;
            };
            if (level.is_of_all) {
                try level.notes.append(scratch, kid);
            } else {
                for (try b.takeChildren(kid)) |own| if (kindOf(b, own) == .white) tree.freeSubtree(b.allocator, own) else try level.notes.append(scratch, own);
                tree.freeSubtree(b.allocator, kid);
            }
            try one.levels.append(scratch, level);
            one.is_noting = false;
        },
        // 2.2, 4 to 6: what is at the beginning or at the end is none, nor is what is between a base and what is over it. Between two bases, or a text over one and the next base, it is there.
        .white => {
            const next: ?Kind = if (i + 1 < kids.len) kindOf(b, kids[i + 1]) else null;
            const is_between = switch (next orelse .white) {
                .base, .bases, .other => i != 0,
                .note, .notes, .white => false,
            };
            if (!is_between) {
                tree.freeSubtree(b.allocator, kid);
            } else if (one.levels.items.len != 0) {
                try one.end(b, index);
                tree.link(index, kid);
            } else if (one.is_open and next == .other) {
                try one.bases.items[one.bases.items.len - 1].append(scratch, kid);
            } else one.space = kid;
        },
        .other => {
            if (one.levels.items.len != 0) try one.end(b, index);
            if (one.is_open) try one.bases.items[one.bases.items.len - 1].append(scratch, kid) else try one.base(scratch, kid);
            one.is_open = true;
            one.is_noting = false;
        },
    };
    try one.end(b, index);
}

/// 2.2, 3, "anonymous ruby wrapping": bases and texts that are in no ruby, with the white space between them, have one of nobody around them.
pub fn wrap(b: *Builder, index: Index) Allocator.Error!void {
    const tree = b.tree;
    var it = tree.children(index);
    const has_part = while (it.next()) |child| {
        if (isLoose(b, child)) break true;
    } else false;
    if (!has_part) return;
    const kids = try b.takeChildren(index);
    var i: usize = 0;
    while (i < kids.len) {
        const first = i;
        var end = i;
        while (i < kids.len and (isLoose(b, kids[i]) or b.collapsibleWhiteSpace(kids[i], true))) : (i += 1) if (isLoose(b, kids[i])) {
            end = i + 1;
        };
        // (The white space before the first one is outside of it, and so is that behind the last.)
        var from = first;
        while (from < end and !isLoose(b, kids[from])) : (from += 1) tree.link(index, kids[from]);
        if (from < end) {
            var value = box_tree.anonymousStyle(tree.nodeStyle(index));
            value.display = .{ .outer = .inline_, .inner = .ruby };
            const own = try b.append(index, .{ .node = .none, .node_kind = .none, .kind = .inline_box, .style = try tree.styles.intern(b.allocator, &value) });
            for (kids[from..end]) |kid| tree.link(own, kid);
            try arrange(b, own);
        }
        for (kids[end..i]) |kid| tree.link(index, kid);
        if (i < kids.len) {
            tree.link(index, kids[i]);
            i += 1;
        }
    }
}

fn isLoose(b: *Builder, index: Index) bool {
    return switch (kindOf(b, index)) {
        .base, .bases, .note, .notes => true,
        .white, .other => false,
    };
}

/// Bases beside one another and the texts over them.
const Segment = struct {
    bases: std.ArrayList(std.ArrayList(Index)) = .empty,
    /// The white space before each, and before the next one.
    spaces: std.ArrayList(Index) = .empty,
    space: Index = box_tree.none,
    levels: std.ArrayList(Level) = .empty,
    /// The last base is one of nobody, and what comes goes on with it.
    is_open: bool = false,
    is_noting: bool = false,

    fn base(self: *Segment, scratch: Allocator, box: Index) Allocator.Error!void {
        try self.bases.append(scratch, .empty);
        try self.bases.items[self.bases.items.len - 1].append(scratch, box);
        try self.spaces.append(scratch, self.space);
        self.space = box_tree.none;
    }

    fn end(self: *Segment, b: *Builder, index: Index) Allocator.Error!void {
        defer self.* = .{};
        const tree = b.tree;
        const scratch = b.reader.scratch;
        // The one that is over all of them, from the outside in.
        var into = index;
        var i = self.levels.items.len;
        while (i != 0) {
            i -= 1;
            const level = &self.levels.items[i];
            if (level.is_of_all) into = try columnIn(b, index, into, &.{.{ .box = level.notes.items[0], .is_under = level.is_under }}, null);
        }
        var count = self.bases.items.len;
        for (self.levels.items) |*level| if (!level.is_of_all) {
            count = @max(count, level.notes.items.len);
        };
        for (0..count) |n| {
            var notes: std.ArrayList(Note) = .empty;
            for (self.levels.items) |*level| if (!level.is_of_all and n < level.notes.items.len) {
                const note = level.notes.items[n];
                if (isHidden(b, note, if (n < self.bases.items.len) self.bases.items[n].items else &.{})) tree.freeSubtree(b.allocator, note) else try notes.append(scratch, .{ .box = note, .is_under = level.is_under });
            };
            if (n < self.spaces.items.len and self.spaces.items[n] != box_tree.none) tree.link(into, self.spaces.items[n]);
            const own = if (notes.items.len == 0) into else try columnIn(b, index, into, notes.items, if (n < self.bases.items.len and self.bases.items[n].items.len == 1) tree.nodeStyle(self.bases.items[n].items[0]) else null);
            if (n < self.bases.items.len) for (self.bases.items[n].items) |box| tree.link(own, box);
            if (notes.items.len != 0) try b.fixupLevel(own);
        }
        if (into != index) try b.fixupLevel(into);
    }
};

/// 2.4: "a ruby annotation whose visibility is collapse", and one with "the exact same text content as its base" is hidden: it has no part in the layout, and those behind it are over the bases that they
/// were over.
fn isHidden(b: *Builder, note: Index, bases: []const Index) bool {
    if (b.tree.nodeStyle(note).visibility == .collapse) return true;
    var said: Letters = .{ .b = b, .boxes = &.{note} };
    var here: Letters = .{ .b = b, .boxes = bases };
    var count: usize = 0;
    while (said.next()) |byte| : (count += 1) if (here.next() != byte) return false;
    if (count != 0) return here.next() == null;
    // (Nor has white space a text over it that says nothing: it stands between two bases then, as it does without one.)
    while (here.next()) |byte| : (count += 1) if (byte != ' ' and byte != '\n' and byte != '\t') return false;
    return count != 0;
}

/// The bytes of all texts in some boxes.
const Letters = struct {
    b: *Builder,
    boxes: []const Index,
    box: Index = box_tree.none,
    at: usize = 0,
    within: Index = box_tree.none,

    fn next(self: *Letters) ?u8 {
        const tree = self.b.tree;
        while (true) {
            if (self.box == box_tree.none) {
                if (self.boxes.len == 0) return null;
                self.box = self.boxes[0];
                self.boxes = self.boxes[1..];
                self.at = 0;
                self.within = self.box;
            }
            if (tree.get(self.box).kind == .text) {
                const text = box_tree.textOf(tree, self.b.reader, self.box);
                if (self.at < text.len) {
                    defer self.at += 1;
                    return text[self.at];
                }
            }
            self.at = 0;
            self.box = tree.following(self.box, self.within);
        }
    }
};

/// How what stands in the block of `value` is there beside what is wider, by the style of its element.
fn alignBy(value: *LayoutStyle, style: *const LayoutStyle) void {
    value.text_align = if (style.ruby_align == .start) .start else .center;
    value.ruby_align = style.ruby_align;
    value.spreads = style.ruby_align == .space_between or style.ruby_align == .space_around;
}

/// A column in `into`, with `notes` one above the other, the first one the lowest: the block that its base goes in.
fn columnIn(b: *Builder, ruby: Index, into: Index, notes: []const Note, base_style: ?*const LayoutStyle) Allocator.Error!Index {
    const tree = b.tree;
    const own = tree.nodeStyle(ruby);
    var value = box_tree.anonymousStyle(own);
    value.text_align = .center;
    value.text_indent = .fixed(0);
    value.step_count = 0;
    const base_leading = leadingOf(own);
    var column_value = value;
    column_value.display = .{ .outer = .inline_, .inner = .flow_root };
    // (Where what it says of the base is all under that, its line is the first one.)
    for (notes) |note| {
        if (!note.is_under) break;
    } else column_value.baseline_source = .first;
    const column = try b.append(into, .{ .node = .none, .node_kind = .none, .kind = .atomic_inline, .style = try tree.styles.intern(b.allocator, &column_value) });
    var is_first = true;
    var i = notes.len;
    while (i != 0) {
        i -= 1;
        const style = tree.nodeStyle(notes[i].box);
        if (notes[i].is_under) continue;
        const leading = leadingOf(style);
        var note_value = box_tree.anonymousStyle(style);
        alignBy(&note_value, style);
        note_value.text_indent = .fixed(0);
        note_value.step_count = 0;
        // (Two margins below zero that meet are the larger one: each block has what is between it and the next.)
        const edges = edgesOf(style);
        note_value.margin[0] = .fixed(edges[0] - if (is_first) leading[0] else 0);
        is_first = false;
        // (The next one that is over the base, or that itself.)
        var next = i;
        while (next != 0 and notes[next - 1].is_under) next -= 1;
        const below = if (next == 0) base_leading[0] else leadingOf(tree.nodeStyle(notes[next - 1].box))[0];
        note_value.margin[2] = .fixed(edges[1] - (leading[1] + below));
        const block = try b.append(column, .{ .node = .none, .node_kind = .none, .kind = .anonymous_block, .style = try tree.styles.intern(b.allocator, &note_value) });
        tree.link(block, notes[i].box);
        try b.fixupLevel(block);
    }
    // (One without a base has the line of one.)
    value.line_if_empty = true;
    alignBy(&value, base_style orelse own);
    const base = try b.append(column, .{ .node = .none, .node_kind = .none, .kind = .anonymous_block, .style = try tree.styles.intern(b.allocator, &value) });
    // And those under it, from the nearest one on.
    var above = base_leading[1];
    for (notes, 0..) |note, n| {
        const style = tree.nodeStyle(note.box);
        if (!note.is_under) continue;
        const leading = leadingOf(style);
        var note_value = box_tree.anonymousStyle(style);
        alignBy(&note_value, style);
        note_value.text_indent = .fixed(0);
        note_value.step_count = 0;
        const edges = edgesOf(style);
        note_value.margin[0] = .fixed(edges[0] - (above + leading[0]));
        const is_last = for (notes[n + 1 ..]) |next| {
            if (next.is_under) break false;
        } else true;
        note_value.margin[2] = .fixed(edges[1] - if (is_last) leading[1] else 0);
        above = leading[1];
        const block = try b.append(column, .{ .node = .none, .node_kind = .none, .kind = .anonymous_block, .style = try tree.styles.intern(b.allocator, &note_value) });
        tree.link(block, note.box);
        try b.fixupLevel(block);
    }
    try b.fixupLevel(column);
    return base;
}

/// What a small text of `style` has around it above and below, which is between it and what it is over (Chrome 160, Firefox 162 and Safari 27.3; WPT css/css-ruby/interlinear-block-margin-box.html).
///
/// APPROXIMATION: not on lines that go down, and nothing of a percentage.
fn edgesOf(style: *const LayoutStyle) [2]f64 {
    if (style.writing_mode != .horizontal_tb) return .{ 0, 0 };
    var out: [2]f64 = undefined;
    for (&out, [2]usize{ style_mod.top, style_mod.bottom }) |*sum, side| {
        sum.* = style.border[side] + style_mod.resolveOr(style, style.margin[side], null, 0) + style_mod.resolveOr(style, style.padding[side], null, 0);
    }
    return out;
}

/// How much higher a line of `style` is than its letters, above them and below.
fn leadingOf(style: *const LayoutStyle) [2]f64 {
    const metrics = inline_layout.metricsOf(style, text_metrics.Font.of(style));
    return .{ metrics.above - metrics.ascent, metrics.below - metrics.descent };
}

fn kindOf(b: *Builder, index: Index) Kind {
    const box = b.tree.get(index);
    if (box.kind == .text) return if (b.collapsibleWhiteSpace(index, false)) .white else .other;
    if (box.kind != .inline_box or box.style.display.box != .internal) return .other;
    return switch (box.style.display.internal) {
        .ruby_base => .base,
        .ruby_base_container => .bases,
        .ruby_text => .note,
        .ruby_text_container => .notes,
        else => .other,
    };
}
