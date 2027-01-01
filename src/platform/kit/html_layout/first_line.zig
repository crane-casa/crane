//! ::first-line (CSS Pseudo 4 2.1): how the texts and the inline boxes look that stand on a block container's first formatted line.
//!
//! "The first-line pseudo-element represents the contents of the first formatted line of its originating element": of a block, or of the first block in the flow in it, and so on. So a line may be the
//! first one of several elements, each of which has a style for it: `Kept.blocks`, and what is on the line inherits from the innermost one's.
//!
//! How far the first line goes is known once it is laid out. So each box that may stand on it has two styles, and a block is laid out with those of its first line until that one is full, then with
//! its own (inline.zig `layoutWithFirst`). After that a text or an inline box has the other style for the first of its fragments (`Tree.under`).
//!
//! Blink makes a second list of the items of a block for its first line and finds the place where the other one goes on (InlineNode, `LineBreaker::use_first_line_style_`); Gecko has a frame around that
//! line and gives the frames in it styles of its own (nsFirstLineFrame). Read for the design; no code taken. A tree with such lines is made as a whole for every change of it.

const std = @import("std");
const box_tree = @import("box_tree.zig");
const inline_layout = @import("inline.zig");
const platform = @import("platform");
const turn_mod = @import("turn.zig");

const Allocator = std.mem.Allocator;
const Box = box_tree.Box;
const Builder = box_tree.Builder;
const Index = box_tree.Index;
const LayoutStyle = platform.LayoutStyle;
const Tree = box_tree.Tree;
const none = box_tree.none;

/// How a box is styled on its line, and how many of its fragments are there: the first ones (`Tree.under`).
pub const Under = struct { style: *const LayoutStyle, count: u32, line: Index };

/// Of the block container whose first line it is, by its box (`Tree.first_lines`).
pub const Kept = struct {
    /// The element that the line is in, and those that have a ::first-line there, the outermost first.
    holder: platform.LayoutNode = .none,
    blocks: std.ArrayList(platform.LayoutNode) = .empty,
    /// The block itself, then the texts and the inline boxes in it: each with the style that it has not now. The first `count` may be on the line.
    boxes: std.ArrayList(Styled) = .empty,
    count: usize = 0,
    is_on: bool = false,
    /// Which of the block's lines it is: one that a float has emptied is none, and the first one is behind it.
    line: usize = 0,
    /// Where the line is, as high as its letters, from the content box.
    area: platform.Rect = .{},

    const Styled = struct { box: Index, style: *const LayoutStyle };

    pub fn deinit(self: *Kept, tree: *Tree, allocator: Allocator) void {
        for (self.boxes.items) |*one| tree.styles.release(allocator, one.style);
        self.boxes.deinit(allocator);
        self.blocks.deinit(allocator);
    }

    /// The boxes have the styles of the line, or their own.
    pub fn set(self: *Kept, tree: *Tree, on: bool) void {
        if (self.is_on == on) return;
        self.is_on = on;
        for (self.boxes.items[0..self.count]) |*one| std.mem.swap(*const LayoutStyle, &tree.get(one.box).style, &one.style);
    }

    /// The boxes have the styles that they have on line `at` of the block.
    pub fn setFor(self: *Kept, tree: *Tree, at: usize) void {
        self.set(tree, at <= self.line);
    }

    /// The block is laid out: any of them may be on the line.
    pub fn begin(self: *Kept, tree: *Tree) void {
        for (self.boxes.items) |*one| _ = tree.under.swapRemove(one.box);
        self.count = self.boxes.items.len;
        self.line = 0;
        self.area = .{};
    }

    /// No others are than those which have a piece in `pieces`.
    pub fn narrow(self: *Kept, scratch: Allocator, pieces: []const inline_layout.Piece) Allocator.Error!void {
        var there: std.AutoHashMapUnmanaged(Index, void) = .empty;
        for (pieces) |*piece| try there.put(scratch, piece.box, {});
        var count: usize = 1;
        for (self.boxes.items[1..], 1..) |one, i| if (there.contains(one.box)) {
            std.mem.swap(Styled, &self.boxes.items[count], &self.boxes.items[i]);
            count += 1;
        };
        self.count = count;
    }

    /// `count` fragments of `box` are on the line, whose styles are on.
    pub fn stands(self: *const Kept, tree: *Tree, allocator: Allocator, box: Index, count: usize) Allocator.Error!void {
        if (count == 0) return;
        for (self.boxes.items[1..self.count]) |*one| if (one.box == box) {
            return tree.under.put(allocator, box, .{ .style = one.style, .count = @intCast(count), .line = self.boxes.items[0].box });
        };
    }
};

/// The boxes are made: each block with a ::first-line finds the line, and what may stand on it its style there.
pub fn arrange(b: *Builder) Allocator.Error!void {
    const tree = b.tree;
    var at = tree.root;
    while (at != none) : (at = tree.following(at, tree.root)) {
        const box = tree.get(at);
        if (!box.style.has_first_line or box.node_kind != .element or box.kind == .text or box.replaced != .no or box.isItemContainer()) continue;
        const line = lineIn(tree, at) orelse continue;
        const kept = try tree.first_lines.getOrPut(b.allocator, line);
        if (!kept.found_existing) {
            var around = line;
            while (tree.get(around).node.id == 0) around = tree.get(around).parent;
            kept.value_ptr.* = .{ .holder = tree.get(around).node };
        }
        try kept.value_ptr.blocks.append(b.allocator, box.node);
    }
    for (tree.first_lines.keys(), tree.first_lines.values()) |line, *kept| try style(b, line, kept);
    // (One whose element has no style now looks as its block does.)
    var i = tree.first_lines.count();
    while (i != 0) {
        i -= 1;
        const kept = &tree.first_lines.values()[i];
        if (kept.boxes.items.len != 0) continue;
        kept.deinit(tree, b.allocator);
        tree.first_lines.swapRemoveAt(i);
    }
}

/// The box whose first line is the first formatted one of `index`; null where that has none. "The first line of a table-cell or inline-block cannot be the first formatted line of an ancestor element."
fn lineIn(tree: *const Tree, index: Index) ?Index {
    var at = index;
    while (true) {
        var it = tree.children(at);
        const first = while (it.next()) |child| {
            if (tree.get(child).inFlow() and tree.get(child).node_kind != .marker) break child;
        } else return null;
        const box = tree.get(first);
        if (!box.isBlockLevel()) return at;
        if (box.replaced != .no or box.isItemContainer() or box.part().isInTable() or box.part().isTabular() or !(box.kind == .block or box.kind == .anonymous_block)) return null;
        at = first;
    }
}

fn style(b: *Builder, line: Index, kept: *Kept) Allocator.Error!void {
    const tree = b.tree;
    b.reader.onLine(kept);
    defer b.reader.onLine(null);
    var by_box: std.AutoHashMapUnmanaged(Index, *const LayoutStyle) = .empty;
    // (Room first: who has a style has a place for it.)
    try kept.boxes.ensureUnusedCapacity(b.allocator, 1);
    const own = try styleOf(b, tree.get(line).style, kept.holder) orelse return;
    kept.boxes.appendAssumeCapacity(.{ .box = line, .style = own });
    try by_box.put(b.reader.scratch, line, own);
    var at = tree.get(line).first_child;
    while (at != none) {
        const box = tree.get(at);
        const is_on_lines = box.out_of_flow == .no and (box.kind == .text or box.kind == .inline_box or box.kind == .line_break);
        if (is_on_lines) {
            const above = by_box.get(box.parent) orelse own;
            try kept.boxes.ensureUnusedCapacity(b.allocator, 1);
            const its = found: {
                // (A text has the style of what it is in.)
                if (box.kind == .text and box.style == tree.get(box.parent).style) break :found null;
                const node = if (box.kind == .text and box.node.id != 0) b.reader.parent(box.node) else box.node;
                break :found if (node.id == 0) null else try styleOf(b, box.style, node);
            } orelse same: {
                const value = merged(box.style, above);
                break :same try tree.styles.intern(b.allocator, &value);
            };
            kept.boxes.appendAssumeCapacity(.{ .box = at, .style = its });
            try by_box.put(b.reader.scratch, at, its);
        }
        // (An initial letter is on the line whatever that holds, and its size is no matter of the line's: the looks of its text are. `first_letter.zig`.)
        if (box.kind == .atomic_inline and box.node_kind == .first_letter) try tree.under.put(b.allocator, box.first_child, .{ .style = tree.get(box.first_child).style, .count = 1, .line = line });
        // (What is in a box of its own has none of the line's.)
        at = if (is_on_lines) tree.following(at, line) else behind(tree, at, line);
    }
}

/// The box behind `index` and all that is in it.
fn behind(tree: *const Tree, index: Index, within: Index) Index {
    var at = index;
    while (tree.get(at).next_sibling == none) {
        at = tree.get(at).parent;
        if (at == within or at == none) return none;
    }
    return tree.get(at).next_sibling;
}

/// `was`, the style of a box of `node`, as it is on the line, of which the source is asked now: a new reference.
fn styleOf(b: *Builder, was: *const LayoutStyle, node: platform.LayoutNode) Allocator.Error!?*const LayoutStyle {
    var value: LayoutStyle = undefined;
    if (!b.reader.style(node, &value)) return null;
    const space: turn_mod.Turn = @bitCast(was.space);
    if (!space.isNone()) {
        turn_mod.turnStyle(&value, space);
        value.writing_mode = was.writing_mode;
    }
    var out = merged(was, &value);
    out.vertical_align = value.vertical_align;
    return try b.tree.styles.intern(b.allocator, &out);
}

/// `was` with what is inherited from `line`. "The following properties apply to a ::first-line" (2.1.3): those of fonts and of the text; none of a box.
fn merged(was: *const LayoutStyle, line: *const LayoutStyle) LayoutStyle {
    var out = was.*;
    const before = box_tree.anonymousStyle(was);
    const now = box_tree.anonymousStyle(line);
    inline for (@typeInfo(LayoutStyle).@"struct".field_names) |name| {
        if (!std.meta.eql(@field(before, name), @field(now, name))) @field(out, name) = @field(now, name);
    }
    return out;
}
