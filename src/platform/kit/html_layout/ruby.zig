//! Ruby: a text over the characters that it says something of, each pair of them beside the next (CSS Ruby 1; HTML 4.5.10).
//!
//! What is in a `display: ruby` box is put into columns when the boxes are made, and laid out as any other box is: a column is an inline block, as wide as the wider of its two texts, with the small one
//! as a block above the large one and both in the middle. So a line breaks between two columns and in none, and stands on the line of the large text, which is the last one of its block (2.2, 3.1).
//!
//! The leading of the lines is not between the two: "the ruby annotation ... is positioned so that ... there is no gap", so each block of a small text begins so much higher (`columnIn`).
//!
//! APPROXIMATION: a small text is never on the text beside its own ("ruby-overhang"), its characters are not spread over a longer base ("ruby-align"). A tree
//! with such boxes is made as a whole for every change of it.

const std = @import("std");
const box_tree = @import("box_tree.zig");
const inline_layout = @import("inline.zig");
const text_metrics = @import("text_metrics.zig");
const platform = @import("platform");

const Allocator = std.mem.Allocator;
const Builder = box_tree.Builder;
const Index = box_tree.Index;
const LayoutStyle = platform.LayoutStyle;

const Kind = enum { base, bases, note, notes, white, other };

/// Texts of one level: each is of the base in its place, or the one is of all bases.
const Level = struct { notes: std.ArrayList(Index) = .empty, is_of_all: bool = false };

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
    for (kids) |kid| switch (kindOf(b, kid)) {
        .base => {
            if (one.levels.items.len != 0) try one.end(b, index);
            try one.bases.append(scratch, .empty);
            try one.bases.items[one.bases.items.len - 1].append(scratch, kid);
            one.is_open = false;
            one.is_noting = false;
        },
        .bases => {
            if (one.levels.items.len != 0) try one.end(b, index);
            for (try b.takeChildren(kid)) |own| {
                if (kindOf(b, own) == .white) {
                    tree.freeSubtree(b.allocator, own);
                    continue;
                }
                try one.bases.append(scratch, .empty);
                try one.bases.items[one.bases.items.len - 1].append(scratch, own);
            }
            tree.freeSubtree(b.allocator, kid);
            one.is_open = false;
            one.is_noting = false;
        },
        .note => {
            if (!one.is_noting) try one.levels.append(scratch, .{});
            try one.levels.items[one.levels.items.len - 1].notes.append(scratch, kid);
            one.is_noting = true;
        },
        .notes => {
            var level: Level = .{ .is_of_all = true };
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
        // White space between two bases, or between a base and what is over it, is nobody's.
        .white => if (one.is_open and one.levels.items.len == 0) try one.bases.items[one.bases.items.len - 1].append(scratch, kid) else tree.freeSubtree(b.allocator, kid),
        .other => {
            if (one.levels.items.len != 0) try one.end(b, index);
            if (!one.is_open) try one.bases.append(scratch, .empty);
            try one.bases.items[one.bases.items.len - 1].append(scratch, kid);
            one.is_open = true;
            one.is_noting = false;
        },
    };
    try one.end(b, index);
}

/// Bases beside one another and the texts over them.
const Segment = struct {
    bases: std.ArrayList(std.ArrayList(Index)) = .empty,
    levels: std.ArrayList(Level) = .empty,
    /// The last base is one of nobody, and what comes goes on with it.
    is_open: bool = false,
    is_noting: bool = false,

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
            if (level.is_of_all) into = try columnIn(b, index, into, level.notes.items);
        }
        var count = self.bases.items.len;
        for (self.levels.items) |*level| if (!level.is_of_all) {
            count = @max(count, level.notes.items.len);
        };
        for (0..count) |n| {
            var notes: std.ArrayList(Index) = .empty;
            for (self.levels.items) |*level| if (!level.is_of_all and n < level.notes.items.len) try notes.append(scratch, level.notes.items[n]);
            const base = if (notes.items.len == 0) into else try columnIn(b, index, into, notes.items);
            if (n < self.bases.items.len) for (self.bases.items[n].items) |box| tree.link(base, box);
            if (notes.items.len != 0) try b.fixupLevel(base);
        }
        if (into != index) try b.fixupLevel(into);
    }
};

/// A column in `into`, with `notes` one above the other, the first one the lowest: the block that its base goes in.
fn columnIn(b: *Builder, ruby: Index, into: Index, notes: []const Index) Allocator.Error!Index {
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
        if (!tree.nodeStyle(note).ruby_under) break;
    } else column_value.baseline_source = .first;
    const column = try b.append(into, .{ .node = .none, .node_kind = .none, .kind = .atomic_inline, .style = try tree.styles.intern(b.allocator, &column_value) });
    var is_first = true;
    var i = notes.len;
    while (i != 0) {
        i -= 1;
        const style = tree.nodeStyle(notes[i]);
        if (style.ruby_under) continue;
        const leading = leadingOf(style);
        var note_value = box_tree.anonymousStyle(style);
        note_value.text_align = .center;
        note_value.text_indent = .fixed(0);
        note_value.step_count = 0;
        // (Two margins below zero that meet are the larger one: each block has what is between it and the next.)
        if (is_first) note_value.margin[0] = .fixed(-leading[0]);
        is_first = false;
        // (The next one that is over the base, or that itself.)
        var next = i;
        while (next != 0 and tree.nodeStyle(notes[next - 1]).ruby_under) next -= 1;
        const below = if (next == 0) base_leading[0] else leadingOf(tree.nodeStyle(notes[next - 1]))[0];
        note_value.margin[2] = .fixed(-(leading[1] + below));
        const block = try b.append(column, .{ .node = .none, .node_kind = .none, .kind = .anonymous_block, .style = try tree.styles.intern(b.allocator, &note_value) });
        tree.link(block, notes[i]);
        try b.fixupLevel(block);
    }
    // (One without a base has the line of one.)
    value.line_if_empty = true;
    const base = try b.append(column, .{ .node = .none, .node_kind = .none, .kind = .anonymous_block, .style = try tree.styles.intern(b.allocator, &value) });
    // And those under it, from the nearest one on.
    var above = base_leading[1];
    for (notes, 0..) |note, n| {
        const style = tree.nodeStyle(note);
        if (!style.ruby_under) continue;
        const leading = leadingOf(style);
        var note_value = box_tree.anonymousStyle(style);
        note_value.text_align = .center;
        note_value.text_indent = .fixed(0);
        note_value.step_count = 0;
        note_value.margin[0] = .fixed(-(above + leading[0]));
        const is_last = for (notes[n + 1 ..]) |next| {
            if (tree.nodeStyle(next).ruby_under) break false;
        } else true;
        if (is_last) note_value.margin[2] = .fixed(-leading[1]);
        above = leading[1];
        const block = try b.append(column, .{ .node = .none, .node_kind = .none, .kind = .anonymous_block, .style = try tree.styles.intern(b.allocator, &note_value) });
        tree.link(block, note);
        try b.fixupLevel(block);
    }
    try b.fixupLevel(column);
    return base;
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
