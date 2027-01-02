//! Which letter of a page a point is nearest to, and where on the page a letter
//! is (protocol 6.9 textPlace, asked of an element and of a Text node; GitHub
//! #1143, #514): a press on a text, caretPositionFromPoint(), the rectangles of a
//! Range.
//!
//! A layout keeps the rectangle that a text has on each of its lines
//! (Tree.fragmentsOf) and nothing of its letters, so a page that asks for none of
//! the above pays nothing for it. For who asks, the text is gone over once more:
//! letter after letter until a rectangle is full, and on in the next one
//! (`Asked.linesOf`). The browsers keep the glyphs of each line for their painting,
//! and look there: Blink's InlineCursor::PositionForPointInInlineBox, Gecko's
//! nsTextFrame::CalcContentOffsetsFromFramePoint, WebKit's RenderText::
//! positionForPoint.
//!
//! Down to the line it is a walk over the boxes. Of the boxes of a level the one is
//! taken that the point is level with, else the first one below it, else the last
//! (Blink's LayoutBlock::PositionForPoint). Above the first line of a block its text
//! begins, and below the last one it ends, as in Chrome on Linux and on a Mac, and in
//! Firefox. Of what is in columns that is taken which is in the column that the point is in,
//! or nearest to (columns.zig).

const std = @import("std");
const platform = @import("platform");
const bidi = @import("glyphs").bidi;
const box_tree = @import("box_tree.zig");
const columns = @import("columns.zig");
const first_letter = @import("first_letter.zig");
const first_line = @import("first_line.zig");
const fragments = @import("fragments.zig");
const inline_layout = @import("inline.zig");
const letters_mod = @import("letters.zig");
const segment_breaks = @import("segment_breaks.zig");
const line_breaks = @import("line_breaks.zig");
const unspaced = @import("unspaced.zig");
const source_mod = @import("source.zig");
const style_mod = @import("style.zig");
const Font = @import("text_metrics.zig").Font;
const mirrored = @import("mirrored.zig").mirrored;
const text_metrics = @import("text_metrics.zig");
const Text = text_metrics.Text;
pub const Line = @import("inline.zig").TextLine;

const Allocator = std.mem.Allocator;
const Box = box_tree.Box;
const Index = box_tree.Index;
const LayoutStyle = platform.LayoutStyle;
const Letters = letters_mod.Letters;
const Point = platform.Point;
const Rect = platform.Rect;
const TextPlace = platform.TextPlace;
const isSpace = letters_mod.isSpace;

/// How far apart two sums of the same widths may be.
const slack = 0.01;

/// Who asks: of `tree`, scrolled as `frame` says. What an answer is made of goes into the
/// reader's scratch. Every place is in viewport coordinates.
pub const Asked = struct {
    tree: *const box_tree.Tree,
    frame: fragments.Frame,
    reader: source_mod.Reader,
    /// The column that a point is nearest to, in what is in columns.
    column: ?columns.Reach = null,

    /// Where in the text of box `index`, a Text node's, `at` is. An offset in what no line
    /// shows - the space that a line wraps at - is where the letters before it end. Null: no
    /// line shows any of the text.
    pub fn placeIn(self: Asked, first: Index, asked: platform.TextAt) Allocator.Error!?TextPlace {
        const index, const at = self.inCut(first, asked);
        const lines = try self.linesOf(index);
        if (lines.len == 0) return null;
        const own = self.lineOf(index, lines, at);
        return self.placeOn(index, lines, own, std.math.clamp(at.offset, lines[own].first, lines[own].last));
    }

    /// Which box of the text of `index` has `at`, and where that is in what the box shows.
    fn inCut(self: Asked, index: Index, at: platform.TextAt) struct { Index, platform.TextAt } {
        if (self.tree.text_cuts.count() == 0) return .{ index, at };
        var out = at;
        const box = self.tree.cutAt(index, at.offset);
        out.offset -= @min(out.offset, self.tree.startOf(box));
        return .{ box, out };
    }

    /// Which of `lines`, those of the text of box `index`, `at` is on.
    fn lineOf(self: Asked, index: Index, lines: []const Line, at: platform.TextAt) usize {
        const own = std.sort.partitionPoint(Line, lines, at.offset, beginsBy) -| 1;
        // Where a line wraps, its end is the start of the next one too, or behind the space there.
        if (!at.upstream or own == 0 or lines[own].first != at.offset) return own;
        const between = box_tree.textOf(self.tree, self.reader, index)[lines[own - 1].last..at.offset];
        for (between) |byte| if (isLineBreak(byte) and keepsLineBreaks(self.tree.get(index).style)) return own;
        return own - 1;
    }

    /// What the lines of box `index`, an element's or a text's, end with (protocol 6.9 lineEnds), as the painter has it (paint.zig `cutLines`).
    pub fn lineEnds(self: Asked, index: Index) Allocator.Error!platform.LineEnds {
        const tree = self.tree;
        var out: platform.LineEnds = .{};
        if (tree.get(index).node_kind == .text) {
            var at = index;
            while (at != box_tree.none) : (at = if (tree.text_cuts.get(at)) |cut| cut.next else box_tree.none) {
                for (try self.linesOf(at)) |*line| out.hyphen = out.hyphen or line.hyphen != 0;
            }
            return out;
        }
        const cuts_off = tree.get(index).style.overflow_x != .visible;
        if (!cuts_off and tree.suppressed.count() == 0) return out;
        // The lines are the box's own, or of a block in it that is there for them alone.
        const own = tree.insideOf(index);
        try self.endsIn(own, cuts_off, &out);
        var it = tree.children(own);
        while (it.next()) |child| if (tree.get(child).kind == .anonymous_block) try self.endsIn(child, cuts_off, &out);
        return out;
    }

    fn endsIn(self: Asked, block: Index, cuts_off: bool, out: *platform.LineEnds) Allocator.Error!void {
        const from, const to = self.roomOf(block);
        // (Of any words, which are told apart by where they are.)
        const cut: []const u8, const last: []const u8 = .{ "\u{2026}", " \u{2026}" };
        var cuts: Cuts = .{ .asked = self };
        try cuts.read(block, from, to, if (cuts_off) cut else "", last, true);
        for (cuts.ends.items) |*end| if (end.text.ptr == cut.ptr) {
            out.cut = true;
        } else {
            out.last = true;
        };
    }

    /// From where to where the lines of `block` have room, as they see it (paint.zig `cutLines`).
    fn roomOf(self: Asked, block: Index) struct { f64, f64 } {
        const tree = self.tree;
        const size = tree.sizeOf(block);
        var at = tree.cornerOf(block).scrolled(self.frame.scrolledBy(tree, block));
        if (tree.get(block).html_role == .turned) at = at.into(tree.turnOf(block), tree.turnOf(block).size(size));
        const place = at.rect(.{ .width = size.width, .height = size.height });
        const space = tree.spaceOf(tree.insideOf(block));
        const seen = if (space.isNone()) place else space.back().rect(place);
        const framed = tree.framedIn(block);
        const around = if (framed == box_tree.none) tree.spaceOf(block).sidesOut(f64, tree.get(block).padding) else space.sidesOut(f64, tree.get(framed).padding);
        const padding = space.sidesIn(f64, around);
        const border = space.sidesIn(f64, tree.spaceOf(block).sidesOut(f64, tree.borderOf(block)));
        return .{ seen.x + border[style_mod.left] + padding[style_mod.left], seen.x + seen.width - border[style_mod.right] - padding[style_mod.right] };
    }

    /// Where the letters from `first` to `last` of the text of box `index` are: a rectangle for each
    /// line that some of them are on, an empty one that is between the two among them. Where no line
    /// has any, one of no width at `first`. (Chrome and Firefox do so, but that Chrome has another two
    /// for a space that a line wraps at, and Firefox none for what is after an empty line:
    /// rangerects.txt.)
    pub fn rectsIn(self: Asked, index: Index, first: usize, last: usize, allocator: Allocator) Allocator.Error![]Rect {
        var out: std.ArrayList(Rect) = .empty;
        errdefer out.deinit(allocator);
        var at = index;
        while (at != box_tree.none) {
            const cut: first_letter.Cut = self.tree.text_cuts.get(at) orelse .{ .from = 0, .to = std.math.maxInt(u32) };
            if (last >= cut.from and first <= cut.to) try self.addRectsIn(at, first -| cut.from, @min(last, cut.to) - cut.from, allocator, &out);
            at = cut.next;
        }
        if (out.items.len == 0) if (try self.placeIn(index, .{ .kind = .offset, .offset = first })) |place| try out.append(allocator, place.caret);
        return out.toOwnedSlice(allocator);
    }

    fn addRectsIn(self: Asked, index: Index, first: usize, last: usize, allocator: Allocator, out: *std.ArrayList(Rect)) Allocator.Error!void {
        const box = self.tree.get(index);
        const lines = try self.linesOf(index);
        const text = box_tree.shownOf(self.tree, self.reader, index);
        for (lines) |*line| {
            const from = @max(first, line.first);
            const to = @min(last, line.last);
            const is_empty = line.first == line.last and line.first >= first and line.first < last;
            if (from >= to and !is_empty) continue;
            const begin = edgeOn(line, box.style, text, from);
            const end = edgeOn(line, box.style, text, to);
            try out.append(allocator, self.onPage(index, .{ .x = @min(begin, end), .y = line.top, .width = @abs(end - begin), .height = line.height }));
        }
    }

    /// The pieces of the text of box `index`, a Text node's or a pseudo-element's (protocol 6.9 textBoxes): of all that is written in the latter, where
    /// pictures stand between several boxes of it.
    pub fn boxesOf(self: Asked, index: Index, allocator: Allocator) Allocator.Error![]platform.TextBox {
        var out: std.ArrayList(platform.TextBox) = .empty;
        errdefer out.deinit(allocator);
        if (self.tree.get(index).style.picture_count == 0) {
            var text = self.tree.textOn(index) orelse box_tree.none;
            while (text != box_tree.none) {
                const begun = out.items.len;
                try self.addBoxesOf(text, allocator, &out);
                for (out.items[begun..]) |*box| {
                    box.first += self.tree.startOf(text);
                    box.last += self.tree.startOf(text);
                }
                text = if (self.tree.text_cuts.getPtr(text)) |cut| cut.next else box_tree.none;
            }
            return out.toOwnedSlice(allocator);
        }
        var at = self.tree.get(index).first_child;
        while (at != box_tree.none) : (at = self.tree.following(at, index)) {
            if (self.tree.get(at).kind != .text) continue;
            const begun = out.items.len;
            try self.addBoxesOf(at, allocator, &out);
            const before, _ = box_tree.betweenPictures(self.tree, index, at);
            for (out.items[begun..]) |*box| {
                box.first += before + self.tree.startOf(at);
                box.last += before + self.tree.startOf(at);
            }
        }
        return out.toOwnedSlice(allocator);
    }

    fn addBoxesOf(self: Asked, index: Index, allocator: Allocator, out: *std.ArrayList(platform.TextBox)) Allocator.Error!void {
        const style = self.tree.get(index).style;
        const lines = try self.linesOf(index);
        const shown = box_tree.shownOf(self.tree, self.reader, index);
        const text = shown.own;
        for (lines) |*line| {
            var letters = lettersOf(line, style, shown);
            var piece: platform.TextBox = .{ .rect = .{ .x = letters.x, .y = line.top, .height = line.height }, .first = line.first, .last = line.first };
            const begun = out.items.len;
            // (From left to right first, whichever way the line runs.)
            defer for (out.items[begun..]) |*box| {
                if (isTurned(line)) box.rect.x = turned(line, box.rect.x + box.rect.width);
                box.rect = self.onPage(index, box.rect);
            };
            while (true) {
                const behind_space = letters.after_space;
                const letter = letters.next() orelse break;
                const collapsed = letter.is_none or letters.collapses and behind_space and isSpace(text[letter.from]);
                if (!collapsed) {
                    piece.last = letters.at;
                    piece.rect.width = letters.x - piece.rect.x;
                    continue;
                }
                if (piece.last > piece.first) try out.append(allocator, piece);
                piece.first = letters.at;
                piece.last = letters.at;
                piece.rect.x = letters.x;
                piece.rect.width = 0;
            }
            if (piece.last > piece.first) try out.append(allocator, piece);
            // The line break that it ends with, where the text has one that is kept; spaces before that collapse.
            if (!keepsLineBreaks(style)) continue;
            var end: usize = line.last;
            if (letters.collapses) while (end < text.len and isSpace(text[end]) and !isLineBreak(text[end])) : (end += 1) {};
            if (end == text.len or !isLineBreak(text[end])) continue;
            try out.append(allocator, .{ .rect = .{ .x = letters.x, .y = line.top, .height = line.height }, .first = end, .last = end + 1 });
        }
    }

    /// The place that is nearest to `point` in what is in box `index`: in a Text node, or
    /// beside a box that holds none, an image's or a line break's, whose node the answer
    /// names then. Null: there is nothing in it that a caret could be beside.
    pub fn nearestTo(self: Asked, index: Index, point: Point) Allocator.Error!?TextPlace {
        return self.nearest(index, self.tree.spaceOf(index).back().point(point));
    }

    fn nearest(self: Asked, index: Index, point: Point) Allocator.Error!?TextPlace {
        if (self.tree.columns.count() == 0) return self.nearestIn(index, point);
        var at = index;
        while (at != box_tree.none) : (at = self.tree.get(at).parent) if (self.tree.columns.contains(at)) return self.inColumnAt(at, point).nearestIn(index, point);
        return self.nearestIn(index, point);
    }

    /// Asked of the column of container `index` that `point` is nearest to.
    fn inColumnAt(self: Asked, index: Index, point: Point) Asked {
        var out = self;
        const rect = self.rectOf(index);
        const left = rect.x + self.tree.get(index).border()[style_mod.left] + fragments.contentOf(self.tree, index).content.x;
        out.column = self.tree.columns.getPtr(index).?.columnAt(point.x - left).moved(left);
        return out;
    }

    /// Whether something that goes from `left` to `right` is in the column that is asked of.
    fn isInColumn(self: Asked, left: f64, right: f64) bool {
        return if (self.column) |*column| column.has(left, right) else true;
    }

    fn nearestIn(self: Asked, index: Index, asked: Point) Allocator.Error!?TextPlace {
        const box = self.tree.get(index);
        const point = if (box.html_role == .turned) self.tree.turnOf(index).back().point(asked) else asked;
        if (box.isChildless()) return self.beside(index, point.x);
        // The boxes of a level are all block-level or all inline-level
        // (box_tree.Builder.fixupLevel).
        var it = self.tree.children(index);
        while (it.next()) |child| {
            const c = self.tree.get(child);
            if (c.out_of_flow != .no) continue;
            if (c.isInlineLevel()) return self.nearestOnLines(index, point);
            const found = self.childAt(index, point) orelse return null;
            return if (self.tree.columns.contains(found)) self.inColumnAt(found, point).nearestIn(found, point) else self.nearestIn(found, point);
        }
        return null;
    }

    fn childAt(self: Asked, index: Index, point: Point) ?Index {
        const Found = struct { child: Index, is: enum { level, below, above }, distance: f64 = 0 };
        var best: ?Found = null;
        var it = self.tree.children(index);
        while (it.next()) |child| {
            if (self.tree.get(child).out_of_flow != .no) continue;
            var pieces = self.piecesOf(child);
            while (pieces.next()) |rect| {
                if (!self.isInColumn(rect.x, rect.x + rect.width)) continue;
                const found: Found = .{
                    .child = child,
                    .is = if (point.y < rect.y) .below else if (point.y >= rect.y + rect.height) .above else .level,
                    .distance = distance(point.x, rect.x, rect.x + rect.width),
                };
                if (best) |b| switch (b.is) {
                    .level => if (found.is != .level or found.distance >= b.distance) continue,
                    .below => if (found.is != .level) continue,
                    .above => {},
                };
                if (self.hasPlace(child)) best = found;
            }
        }
        if (best) |found| return found.child;
        if (self.column == null) return null;
        // (Nothing is in that column.)
        var anywhere = self;
        anywhere.column = null;
        return anywhere.childAt(index, point);
    }

    /// Whether a caret has a place in or beside what box `index` shows.
    fn hasPlace(self: Asked, index: Index) bool {
        const box = self.tree.get(index);
        // (What a line-clamp container cuts off is not there for a point.)
        if (self.tree.suppressed.count() != 0 and self.tree.suppressed.get(index) == 0) return false;
        if (box.kind == .text or box.kind == .line_break) return isShown(box) and box.fragment_count > 0;
        if (box.isChildless()) return isShown(box);
        var it = self.tree.children(index);
        while (it.next()) |child| if (self.tree.get(child).out_of_flow == .no and self.hasPlace(child)) return true;
        return false;
    }

    /// Something that stands on a line of a block.
    const Leaf = struct {
        box: Index,
        /// Of a text, its part on the line: `lines[own]`.
        lines: []const Line = &.{},
        own: usize = 0,
        /// Nothing stands behind it.
        ends_line: bool = false,
        /// Which line of its block it is on, where that has its lines in order
        /// (box_tree.Tree.line_tops).
        line: ?usize = null,
        /// It and the inline boxes that it is in stand on the baseline of their line.
        on_baseline: bool,
        left: f64,
        right: f64,
        /// As high as it makes its line: a text has the leading around its letters.
        top: f64,
        bottom: f64,

        fn of(box: Index, rect: Rect, leading: f64, on_baseline: bool) Leaf {
            const top = rect.y - style_mod.leadingAbove(leading);
            return .{ .box = box, .on_baseline = on_baseline, .left = rect.x, .right = rect.x + rect.width, .top = top, .bottom = top + rect.height + leading };
        }
    };

    fn nearestOnLines(self: Asked, index: Index, point: Point) Allocator.Error!?TextPlace {
        var all: std.ArrayList(Leaf) = .empty;
        try self.leavesOf(index, &all);
        if (all.items.len == 0) return null;
        var rest: []const Leaf = all.items;
        var on_line: []const Leaf = &.{};
        var top: f64 = 0;
        var far = std.math.inf(f64);
        var is_in_column = false;
        while (rest.len > 0) {
            const next = rest[0..lineLength(rest)];
            rest = rest[next.len..];
            var y: [2]f64 = .{ next[0].top, next[0].bottom };
            for (next[1..]) |leaf| y = .{ @min(y[0], leaf.top), @max(y[1], leaf.bottom) };
            const by = distance(point.y, y[0], y[1]);
            const in_column = self.isInColumn(next[0].left, next[0].right);
            if (on_line.len > 0 and (if (in_column == is_in_column) by >= far else is_in_column)) continue;
            on_line = next;
            top = y[0];
            far = by;
            is_in_column = in_column;
        }
        if (far > 0) {
            // The first line is as high as its block begins.
            const first_top = @min(top, self.contentTop(index));
            if (on_line.ptr == all.items.ptr and point.y < first_top) return self.edgeOf(&on_line[0], .start);
            if (&on_line[on_line.len - 1] == &all.items[all.items.len - 1] and point.y >= top) return self.edgeOf(lastOn(on_line), .end);
        }
        return self.nearestOn(on_line, point, null);
    }

    /// The place that is nearest to `point.x` on the line that `on_line` are on. In something there that
    /// has lines of its own it is on its first line, or its last, or on the one that `point` is level with.
    fn nearestOn(self: Asked, on_line: []const Leaf, point: Point, met: ?Side) Allocator.Error!?TextPlace {
        var leaf = &on_line[0];
        for (on_line[1..]) |*other| {
            if (distance(point.x, other.left, other.right) < distance(point.x, leaf.left, leaf.right)) leaf = other;
        }
        const box = self.tree.get(leaf.box);
        if (leaf.lines.len > 0) {
            const text = box_tree.shownOf(self.tree, self.reader, leaf.box);
            const line = &leaf.lines[leaf.own];
            return self.placeOn(leaf.box, leaf.lines, leaf.own, lettersOf(line, box.style, text).nearestTo(if (isTurned(line)) turned(line, point.x) else point.x));
        }
        if (box.kind == .line_break) return self.edgeOf(leaf, .start);
        const found = if (box.isChildless()) null else if (met) |side| try self.onEdgeLine(leaf.box, point.x, side) else try self.nearest(leaf.box, point);
        return found orelse self.beside(leaf.box, point.x);
    }

    /// How many of `leaves` are on the line of the first one. What is on a line stands to the
    /// right of what comes before it there. (The next line begins farther to the right where it
    /// is at the right or in the middle, and what floats leaves it more room.) And what stands
    /// on its baseline and has a height begins over it, where nothing else that does has ended.
    fn lineLength(leaves: []const Leaf) usize {
        if (leaves[0].line) |line| {
            for (leaves[1..], 1..) |leaf, i| if (leaf.line != line) return i;
            return leaves.len;
        }
        for (leaves[1..], leaves[0 .. leaves.len - 1], 1..) |leaf, before, i| {
            if (before.ends_line or leaf.box == before.box or leaf.left < before.right - slack) return i;
            if (leaf.on_baseline and before.on_baseline and leaf.bottom > leaf.top + slack and leaf.top > before.bottom - slack) return i;
        }
        return leaves.len;
    }

    /// What is on one line of a block, and all that is on its lines.
    const OnLine = struct {
        block: Index,
        all: []const Leaf,
        from: usize,
        to: usize,

        fn leaves(self: *const OnLine) []const Leaf {
            return self.all[self.from..self.to];
        }

        /// What is on the line behind it, or before it. Null: there is none.
        fn beside(self: *const OnLine, side: Side) ?[]const Leaf {
            if (side == .start) return if (self.to == self.all.len) null else self.all[self.to..][0..lineLength(self.all[self.to..])];
            var found: ?[]const Leaf = null;
            var at: usize = 0;
            while (at < self.from) : (at += found.?.len) found = self.all[at..][0..lineLength(self.all[at..])];
            return found;
        }
    };

    /// The line that box `index` is on, a text with its line `own`. Null: it is on none, for it shows
    /// nothing, is out of the flow, or is a block among others.
    fn onLine(self: Asked, index: Index, own: usize) Allocator.Error!?OnLine {
        const block = self.blockAround(index);
        if (block == box_tree.none or !self.hasLines(block)) return null;
        var all: std.ArrayList(Leaf) = .empty;
        try self.leavesOf(block, &all);
        var from: usize = 0;
        while (from < all.items.len) {
            const to = from + lineLength(all.items[from..]);
            for (all.items[from..to]) |leaf| if (leaf.box == index and leaf.own == own) return .{ .block = block, .all = all.items, .from = from, .to = to };
            from = to;
        }
        return null;
    }

    /// The box whose lines, or whose level, box `index` is in.
    fn blockAround(self: Asked, index: Index) Index {
        var block = self.tree.get(index).parent;
        while (block != box_tree.none and self.tree.get(block).kind == .inline_box) block = self.tree.get(block).parent;
        return block;
    }

    /// Those of `leaves`, which are on one line, that are in box `within`.
    fn partIn(self: Asked, within: Index, leaves: []const Leaf) []const Leaf {
        var part = leaves;
        while (part.len > 0 and !self.isIn(part[0].box, within)) part = part[1..];
        while (part.len > 0 and !self.isIn(part[part.len - 1].box, within)) part = part[0 .. part.len - 1];
        return part;
    }

    fn isIn(self: Asked, index: Index, within: Index) bool {
        var at = index;
        while (at != box_tree.none) : (at = self.tree.get(at).parent) if (at == within) return true;
        return false;
    }

    /// The line of box `index`, a text or what stands beside one, that `at` is on.
    fn ownLine(self: Asked, index: Index, at: platform.TextAt) Allocator.Error!usize {
        if (self.tree.get(index).kind != .text) return 0;
        const lines = try self.linesOf(index);
        return if (lines.len == 0) 0 else self.lineOf(index, lines, at);
    }

    /// The place that is nearest to `at.point.x` on the next line under the one that `at` of box `index`
    /// is on, or on the next one over it, in what box `within` holds. Null: there is none.
    ///
    /// That is the next line of the same block, else the first one of what is under the block: in the
    /// order of the page, but for boxes that stand beside each other, of which the one is taken that the
    /// column goes through (as in Firefox: Gecko's nsIFrame::PeekOffset by lines. Blink's
    /// NextLinePosition and WebKit's nextLinePosition go to the next block of the document, from the last
    /// line of a cell to the first one of the cell beside it). What is out of the flow has no part in it,
    /// unless the caret comes from there.
    pub fn beyond(self: Asked, index: Index, at: platform.TextAt, within: Index) Allocator.Error!?TextPlace {
        // Which line of a box is met first.
        const met: Side = if (at.kind == .below) .start else .end;
        var box, const inside = self.inCut(index, at);
        var own = try self.ownLine(box, inside);
        var point = self.tree.spaceOf(index).back().point(at.point);
        while (box != within) {
            const block = self.blockAround(box);
            if (block == box_tree.none) return null;
            // `within` is a part of the block's lines, and there is nothing of it beyond them.
            const is_part = block != within and self.isIn(within, block);
            if (try self.onLine(box, own)) |line| {
                if (line.beside(met)) |leaves| {
                    const part = if (is_part) self.partIn(within, leaves) else leaves;
                    return if (part.len == 0) null else self.nearestOn(part, point, met);
                }
            } else if (!is_part and self.tree.get(box).isBlockLevel()) {
                // (Columns stand beside each other: what comes next is next in the order of the page.)
                const place = if (self.isInPieces(block)) try self.onEdgeLine(self.besideIn(block, box, met) orelse box_tree.none, point.x, met) else try self.beyondRect(block, self.rectOf(box), point.x, met);
                if (place != null) return place;
            }
            if (is_part) return null;
            if (self.tree.get(block).html_role == .turned) point = self.tree.turnOf(block).point(point);
            box = block;
            own = 0;
        }
        return null;
    }

    /// Where the line begins that `at` of box `index` is on, or where it ends, in what box `within` holds.
    pub fn endOfLine(self: Asked, index: Index, at: platform.TextAt, within: Index) Allocator.Error!?TextPlace {
        const box, const inside = self.inCut(index, at);
        const line = try self.onLine(box, try self.ownLine(box, inside)) orelse return null;
        const part = self.partIn(within, line.leaves());
        if (part.len == 0) return null;
        if (at.kind == .line_start) return self.edgeOf(&part[0], .start);
        const last = lastOn(part);
        var place = try self.edgeOf(last, .end) orelse return null;
        // Where the line wraps, the end is behind the spaces there: what is typed comes after them.
        const wraps = line.to < line.all.len and !line.all[line.to - 1].ends_line and &part[part.len - 1] == &line.all[line.to - 1];
        if (last.lines.len == 0 or !wraps) return place;
        const text = box_tree.textOf(self.tree, self.reader, last.box);
        const start = self.tree.startOf(last.box);
        var end = place.offset - start;
        while (end < text.len and isSpace(text[end]) and !(isLineBreak(text[end]) and keepsLineBreaks(self.tree.get(last.box).style))) end += 1;
        place.offset = start + end;
        place.upstream = last.own + 1 < last.lines.len and last.lines[last.own + 1].first == end;
        return place;
    }

    /// The place nearest to `x` on the first line under `rect`, or on the last one over it, of what box
    /// `index` holds.
    fn beyondRect(self: Asked, index: Index, rect: Rect, x: f64, met: Side) Allocator.Error!?TextPlace {
        if (!self.hasLines(index)) return self.onEdgeLine(self.childAtEdge(index, rect, x, met) orelse return null, x, met);
        // Beside something that floats there are lines.
        var all: std.ArrayList(Leaf) = .empty;
        try self.leavesOf(index, &all);
        var rest: []const Leaf = all.items;
        var found: ?[]const Leaf = null;
        while (rest.len > 0) {
            const next = rest[0..lineLength(rest)];
            rest = rest[next.len..];
            if (met == .start and next[0].top >= rect.y + rect.height - slack) {
                found = next;
                break;
            }
            if (met == .end and next[0].bottom <= rect.y + slack) found = next;
        }
        return self.nearestOn(found orelse return null, .{ .x = x }, met);
    }

    /// The place nearest to `x` on the first line of what box `index` shows, or on the last.
    fn onEdgeLine(self: Asked, index: Index, x: f64, met: Side) Allocator.Error!?TextPlace {
        if (index == box_tree.none) return null;
        if (self.tree.get(index).isChildless()) return self.beside(index, x);
        if (!self.hasLines(index)) return self.onEdgeLine((if (self.isInPieces(index)) self.besideIn(index, null, met) else self.childAtEdge(index, null, x, met)) orelse return null, x, met);
        var all: std.ArrayList(Leaf) = .empty;
        try self.leavesOf(index, &all);
        if (all.items.len == 0) return null;
        var line: OnLine = .{ .block = index, .all = all.items, .from = all.items.len, .to = 0 };
        return self.nearestOn(line.beside(met).?, .{ .x = x }, met);
    }

    /// Whether what is in box `index`, whose children are blocks one below the other, is in several columns.
    fn isInPieces(self: Asked, index: Index) bool {
        if (self.tree.columns.count() == 0 or self.tree.get(index).isItemContainer()) return false;
        return self.tree.columns.contains(index) or self.tree.piecesOf(index) != null;
    }

    /// The box in box `index` that shows something and comes next behind box `from`, or before it: from
    /// the first one on, or the last, where there is none.
    fn besideIn(self: Asked, index: Index, from: ?Index, met: Side) ?Index {
        var found: ?Index = null;
        var is_behind = from == null;
        var it = self.tree.children(index);
        while (it.next()) |child| {
            if (from != null and child == from.?) {
                if (met == .end) return found;
                is_behind = true;
                continue;
            }
            if (self.tree.get(child).out_of_flow != .no or !self.hasPlace(child)) continue;
            if (met == .start and is_behind) return child;
            if (met == .end) found = child;
        }
        return found;
    }

    /// Of the boxes in box `index` that show something the first one from above, or from below, beyond
    /// `rect`; and of those that stand beside it the one that is nearest to `x`.
    fn childAtEdge(self: Asked, index: Index, rect: ?Rect, x: f64, met: Side) ?Index {
        var edge: ?Rect = null;
        var first = self.tree.children(index);
        while (first.next()) |child| {
            const own = self.levelRect(child, rect, met) orelse continue;
            if (edge) |so_far| if (if (met == .start) own.y >= so_far.y else own.y + own.height <= so_far.y + so_far.height) continue;
            if (self.hasPlace(child)) edge = own;
        }
        const row = edge orelse return null;
        var found: ?Index = null;
        var far = std.math.inf(f64);
        var it = self.tree.children(index);
        while (it.next()) |child| {
            const own = self.levelRect(child, rect, met) orelse continue;
            const is_beside = own.y == row.y or (own.y < row.y + row.height and row.y < own.y + own.height);
            const by = distance(x, own.x, own.x + own.width);
            if (!is_beside or by >= far or !self.hasPlace(child)) continue;
            found = child;
            far = by;
        }
        return found;
    }

    /// The rectangle of box `index`, when it is in the flow, and beyond `rect`.
    fn levelRect(self: Asked, index: Index, rect: ?Rect, met: Side) ?Rect {
        if (self.tree.get(index).out_of_flow != .no) return null;
        const own = self.rectOf(index);
        const from = rect orelse return own;
        const is_beyond = if (met == .start) own.y >= from.y + from.height - slack else own.y + own.height <= from.y + slack;
        return if (is_beyond) own else null;
    }

    /// Whether what is in box `index` stands on lines, and is no boxes under or beside each other.
    fn hasLines(self: Asked, index: Index) bool {
        var it = self.tree.children(index);
        while (it.next()) |child| if (self.tree.get(child).out_of_flow == .no) return self.tree.get(child).isInlineLevel();
        return false;
    }

    /// Before box `index`, which holds no text, or behind it.
    pub fn placeBesideAt(self: Asked, index: Index, offset: usize) ?TextPlace {
        const box = self.tree.get(index);
        if (!isShown(box)) return null;
        if (box.kind == .line_break) {
            if (box.fragment_count == 0) return null;
            const rect = self.originOf(index).rect(self.tree.fragmentsOf(box)[0]);
            return self.placeBeside(index, .start, .{ .x = rect.x, .y = rect.y, .height = rect.height });
        }
        if (!box.isChildless()) return null;
        const rect = self.rectOf(index);
        const side: Side = if (offset == 0) .start else .end;
        return self.placeBeside(index, side, .{ .x = if (side == .start) rect.x else rect.x + rect.width, .y = rect.y, .height = rect.height });
    }

    /// The last of `on_line` that a caret is behind. A line break that has something before
    /// it is not.
    fn lastOn(on_line: []const Leaf) *const Leaf {
        const last = &on_line[on_line.len - 1];
        return if (on_line.len > 1 and last.ends_line and last.lines.len == 0) &on_line[on_line.len - 2] else last;
    }

    /// What stands on the lines of box `index`, in the order of the page. (`nearest` may ask it of an inline box, whose lines are not known.)
    fn leavesOf(self: Asked, index: Index, out: *std.ArrayList(Leaf)) Allocator.Error!void {
        try self.collect(index, true, out);
        const in_columns = self.tree.line_places.count() != 0;
        if (self.tree.line_tops.count() == 0 and !in_columns) return;
        const block = if (self.tree.get(index).kind == .inline_box) self.blockAround(index) else index;
        const first = self.tree.get(block).first_child;
        const origin = self.tree.contentOrigin(block).scrolled(self.frame.scrolledBy(self.tree, first));
        if (in_columns) if (self.tree.line_places.get(block)) |places| return self.onLinesInColumns(block, places, .{ .x = origin.x, .y = origin.y }, out.items);
        const tops = self.tree.line_tops.get(block) orelse return;
        // The middle of what is on a line is on it, however high it stands there.
        for (out.items) |*leaf| leaf.line = std.sort.partitionPoint(f64, tops, (leaf.top + leaf.bottom) / 2 - origin.y, beginsAbove) -| 1;
    }

    /// Which line each of `leaves` is on, which stand on lines of block `index` that begin at `places`, from
    /// `origin`: in the order of the page, each is on the line of the one before it, or on one behind that.
    fn onLinesInColumns(self: Asked, index: Index, places: []const Point, origin: Point, leaves: []Leaf) void {
        const lines = self.tree.line_boxes.get(index) orelse return;
        const width = self.tree.sizeOf(index).width;
        var at: usize = 0;
        for (leaves) |*leaf| {
            const x = leaf.left - origin.x;
            const y = (leaf.top + leaf.bottom) / 2 - origin.y;
            for (places[at..], lines[at..], at..) |place, *line, n| {
                if (y < place.y or y >= place.y + line.bottom - line.top or x < place.x - slack or x > place.x + width) continue;
                at = n;
                break;
            }
            leaf.line = at;
        }
    }

    fn beginsAbove(y: f64, top: f64) bool {
        return top <= y;
    }

    /// What stands on the lines of box `index`, a block or an inline box: `on_baseline` says that the latter is
    /// where its line has it.
    fn collect(self: Asked, index: Index, on_baseline: bool, out: *std.ArrayList(Leaf)) Allocator.Error!void {
        const scratch = self.reader.scratch;
        var it = self.tree.children(index);
        while (it.next()) |child| {
            const box = self.tree.get(child);
            if (box.out_of_flow != .no) continue;
            const is_level = on_baseline and (box.kind == .text or (box.style.vertical_align.kind == .baseline and box.style.position == .static));
            if (box.kind == .inline_box) {
                try self.collect(child, is_level, out);
                continue;
            }
            if (!self.hasPlace(child)) continue;
            switch (box.kind) {
                .text => {
                    const lines = try self.linesOf(child);
                    const cut = self.cutOf(child);
                    for (lines, 0..) |line, own| {
                        if (line.top >= cut) break;
                        var leaf: Leaf = .of(child, .{ .x = line.left, .y = line.top, .width = line.right - line.left, .height = line.height }, leadingOf(box.style), is_level);
                        leaf.lines = lines;
                        leaf.own = own;
                        try out.append(scratch, leaf);
                    }
                    const text = box_tree.shownOf(self.tree, self.reader, child);
                    out.items[out.items.len - 1].ends_line = hasBreakBeyond(&text, box.style, .end);
                },
                .line_break => {
                    const rect = self.originOf(child).rect(self.tree.fragmentsOf(box)[0]);
                    var leaf: Leaf = .of(child, .{ .x = rect.x, .y = rect.y, .height = rect.height }, leadingOf(box.style), is_level);
                    leaf.ends_line = true;
                    try out.append(scratch, leaf);
                },
                else => {
                    var leaf: Leaf = .of(child, self.rectOf(child), 0, is_level);
                    leaf.bottom += box.margin[style_mod.bottom];
                    leaf.top = @min(leaf.top - box.margin[style_mod.top], leaf.bottom);
                    // A block among the lines has its own.
                    leaf.ends_line = box.kind != .atomic_inline;
                    try out.append(scratch, leaf);
                },
            }
        }
    }

    /// From where down the lines of text `index` are cut off by a line-clamp container.
    fn cutOf(self: Asked, index: Index) f64 {
        const all = self.tree.fragmentsOf(self.tree.get(index));
        const shown = self.tree.shownFragments(index).len;
        return if (shown == all.len) std.math.inf(f64) else self.originOf(index).y + all[shown].y - slack;
    }

    /// Those of `lines`, text `index`'s, that a line-clamp container does not cut off. (A line that begins or ends with a line break alone has no rectangle, and one that ends with a hyphen two.)
    pub fn uncut(self: Asked, index: Index, lines: []const Line) []const Line {
        if (self.tree.suppressed.count() == 0) return lines;
        const cut = self.cutOf(index);
        var count: usize = 0;
        while (count < lines.len and lines[count].top < cut) count += 1;
        return lines[0..count];
    }

    const Side = enum { start, end };

    /// Before `leaf`, or behind it.
    fn edgeOf(self: Asked, leaf: *const Leaf, side: Side) Allocator.Error!?TextPlace {
        if (leaf.lines.len > 0) {
            const line = &leaf.lines[leaf.own];
            return self.placeOn(leaf.box, leaf.lines, leaf.own, if (side == .start) line.first else line.last);
        }
        const box = self.tree.get(leaf.box);
        if (box.kind == .line_break) return self.placeBesideAt(leaf.box, 0);
        // At the same end of what it holds.
        const outside: Point = if (side == .start) .{ .x = leaf.left, .y = leaf.top - 1 } else .{ .x = leaf.right, .y = leaf.bottom + 1 };
        return (if (box.isChildless()) null else try self.nearest(leaf.box, outside)) orelse self.beside(leaf.box, outside.x);
    }

    /// Before box `index`, which holds no text, or behind it: the nearer one to `x`. A client's click is at
    /// the very middle of an element, and that is before an image (Chrome and Firefox; middle.txt), and
    /// behind a letter (Chrome).
    fn beside(self: Asked, index: Index, x: f64) ?TextPlace {
        if (!isShown(self.tree.get(index))) return null;
        const rect = self.rectOf(index);
        const side: Side = if (x <= rect.x + rect.width / 2) .start else .end;
        return self.placeBeside(index, side, .{ .x = if (side == .start) rect.x else rect.x + rect.width, .y = rect.y, .height = rect.height });
    }

    fn placeBeside(self: Asked, index: Index, side: Side, caret: Rect) TextPlace {
        const box = self.tree.get(index);
        // A line break is as high as a letter, and an image is what makes its line high.
        const leading = if (box.kind == .line_break) leadingOf(box.style) else 0;
        return .{
            .node = box.node,
            .offset = @backingInt(side),
            .caret = self.onPage(index, caret),
            .line = self.onPage(index, .{ .x = caret.x, .y = caret.y - style_mod.leadingAbove(leading), .height = caret.height + leading }),
            .last = 1,
        };
    }

    /// Before the letter at `offset`, which is on `lines[own]` of the text of box `index`.
    fn placeOn(self: Asked, index: Index, lines: []const Line, own: usize, offset: usize) TextPlace {
        const box = self.tree.get(index);
        const line = &lines[own];
        const text = box_tree.shownOf(self.tree, self.reader, index);
        const wraps = own + 1 < lines.len and lines[own + 1].first == line.last;
        const leading = leadingOf(box.style);
        const start = self.tree.startOf(index);
        return .{
            .node = box.node,
            .offset = start + offset,
            .upstream = wraps and offset == line.last,
            .wraps = wraps,
            .caret = self.onPage(index, .{ .x = edgeOn(line, box.style, text, offset), .y = line.top, .height = line.height }),
            .line = self.onPage(index, .{ .x = line.left, .y = line.top - style_mod.leadingAbove(leading), .width = line.right - line.left, .height = line.height + leading }),
            .first = start + line.first,
            .last = start + line.last,
        };
    }

    /// The text of box `index` in its lines, in viewport coordinates and as high as its
    /// letters: one for each of its rectangles, and one for each empty line between two line
    /// breaks that it keeps. What stands on no line is in none: the spaces that collapse
    /// where a line begins and ends, and the line breaks.
    pub fn linesOf(self: Asked, index: Index) Allocator.Error![]const Line {
        const box = self.tree.get(index);
        const rects = self.tree.fragmentsOf(box);
        if (rects.len == 0) return &.{};
        const origin = self.originOf(index);
        var start_of_lines = rects[0].x;
        for (rects) |rect| start_of_lines = @min(start_of_lines, rect.x);
        const runs = self.tree.runsOf(index);
        const begins_with_space = runs == null and begins: {
            const text = box_tree.shownOf(self.tree, self.reader, index);
            const at = text.nextShown(0);
            if (at == text.own.len) break :begins false;
            const first = text.own[at];
            if (!isSpace(first) or !letters_mod.collapsesSpaces(box.style) or (isLineBreak(first) and keepsLineBreaks(box.style))) break :begins false;
            break :begins self.standsBehind(index, rects[0]) and !self.beginsWithNone(index);
        };
        const asks_language = box.style.white_space_collapse == .collapse and segment_breaks.asksLanguage(box_tree.shownOf(self.tree, self.reader, index).shown);
        var made: Made = .{
            .ideographic = asks_language and self.tree.given_text == null and box_tree.isIdeographic(self.tree, self.reader, index),
            .allocator = self.reader.scratch,
            // (Another text was read in between.)
            .text = box_tree.shownOf(self.tree, self.reader, index),
            .style = box.style,
            .height = style_mod.lineHeight(box.style, .of(box.style)),
            .empty_x = origin.x + start_of_lines,
        };
        if (hasBreakBeyond(&made.text, box.style, .start)) {
            made.before = self.endBefore(index);
            made.text = box_tree.shownOf(self.tree, self.reader, index);
        }
        const under = if (self.tree.under.count() == 0) null else self.tree.under.getPtr(index);
        const own_style, const own_text = .{ made.style, made.text };
        if (under) |other| {
            const there = try self.reader.scratch.create(Line.Under);
            there.* = .{ .style = other.style, .text = try self.shownUnder(index, other) };
            // (That one read another text.)
            made.text = box_tree.shownOf(self.tree, self.reader, index);
            made.under = there;
        }
        if (runs) |own| {
            for (rects, own, 0..) |rect, run, i| {
                made.isOn(i, if (under) |other| other.count else 0, own_style, own_text);
                try made.fillRun(origin.rect(rect), run, i == 0);
            }
            try made.finish();
            return made.lines.items;
        }
        const hyphen = Font.of(box.style).hyphen(box.style);
        var i: usize = 0;
        while (i < rects.len) : (i += 1) {
            const rect = rects[i];
            const at = origin.rect(rect);
            // The hyphen that a line ends with has one of its own beside that of the letters (inline.zig `collectFragments`).
            const is_first = i == 0;
            made.isOn(i, if (under) |other| other.count else 0, own_style, own_text);
            const ends_with_hyphen = i + 1 < rects.len and isHyphenOf(rects[i + 1], rect, if (made.style == own_style) hyphen else Font.of(made.style).hyphen(made.style));
            if (ends_with_hyphen) i += 1;
            try made.fill(at, if (ends_with_hyphen) rects[i].width else 0, is_first, is_first and begins_with_space);
        }
        try made.finish();
        return made.lines.items;
    }

    /// What is shown for the text of box `index` on the first line that it stands on, which has the style of `under`: in the scratch.
    fn shownUnder(self: Asked, index: Index, under: *const first_line.Under) Allocator.Error!Text {
        const kept = self.tree.first_lines.getPtr(under.line) orelse return box_tree.shownOf(self.tree, self.reader, index);
        self.reader.onLine(kept);
        defer self.reader.onLine(null);
        const text = box_tree.shownIn(self.tree, self.reader, index, under.style);
        const scratch = self.reader.scratch;
        const starts: ?[*]const u32 = if (text.starts) |own| (try scratch.dupe(u32, own[0 .. text.own.len + 1])).ptr else null;
        return .{ .own = try scratch.dupe(u8, text.own), .shown = try scratch.dupe(u8, text.shown), .starts = starts, .base = text.base };
    }

    /// Where the line has come to that the text of box `index` goes on, as high as its letters and on their baseline: at the end
    /// of what stands before it. Null: it begins a line. (APPROXIMATION: that of a text beside it which stands higher or lower than the line's.)
    fn endBefore(self: Asked, index: Index) ?Rect {
        const before = self.leafBefore(index) orelse return null;
        const box = self.tree.get(before);
        switch (box.kind) {
            .text => {
                const text = box_tree.shownOf(self.tree, self.reader, before);
                if (hasBreakBeyond(&text, box.style, .end)) return null;
                const rects = self.tree.fragmentsOf(box);
                const last = self.originOf(before).rect(rects[rects.len - 1]);
                const ends_left = if (self.tree.runsOf(before)) |runs| runs[runs.len - 1].level & 1 == 1 else false;
                const font: Font = .of(self.tree.get(index).style);
                return .{ .x = last.x + if (ends_left) 0 else last.width, .y = last.y + Font.of(box.style).ascent() - font.ascent(), .height = font.ascent() + font.descent() };
            },
            .atomic_inline => {
                const rect = self.rectOf(before);
                const font: Font = .of(self.tree.get(index).style);
                return .{ .x = rect.x + rect.width, .y = rect.y + rect.height - font.ascent(), .height = font.ascent() + font.descent() };
            },
            else => return null,
        }
    }

    /// Whether the white space that the text of box `index` begins with is of the end of a source line that is none (inline.zig `isNoSpace`). It may have begun in a text before this one.
    fn beginsWithNone(self: Asked, index: Index) bool {
        var leaf = self.leafBefore(index) orelse return false;
        const last = leaf;
        const before = while (true) {
            if (self.tree.get(leaf).kind != .text) return false;
            if (segment_breaks.lastOf(box_tree.shownOf(self.tree, self.reader, leaf).shown)) |cp| break cp;
            leaf = self.leafBefore(leaf) orelse return false;
        };
        var begins = inline_layout.textBehind(self.tree, last) orelse return false;
        while (begins != index) : (begins = inline_layout.textBehind(self.tree, begins) orelse return false) {
            const text = box_tree.shownOf(self.tree, self.reader, begins).shown;
            if (text.len != 0 and isSpace(text[0])) break;
        }
        return inline_layout.isNoSpace(self.tree, self.reader, begins, 0, before);
    }

    /// Whether the text of box `index`, which begins at `rect`, goes on in a line after a
    /// letter or an image: the space that it begins with stands there then.
    fn standsBehind(self: Asked, index: Index, rect: Rect) bool {
        const before = self.leafBefore(index) orelse return false;
        const box = self.tree.get(before);
        const last: Rect = switch (box.kind) {
            .text => last: {
                // (Behind a space may be letters that are not shown, which stand nowhere.)
                const text = box_tree.shownOf(self.tree, self.reader, before);
                if (letters_mod.collapsesSpaces(box.style)) if (text.lastShown()) |at| if (isSpace(text.own[at])) return false;
                const rects = self.tree.fragmentsOf(box);
                break :last rects[rects.len - 1];
            },
            // (With its margins: these are in the line as well.)
            .atomic_inline => .{ .x = box.x, .y = box.y - @max(0, box.margin[style_mod.top]), .width = box.width + @min(0, box.margin[style_mod.right]), .height = box.height + @max(0, box.margin[style_mod.top]) + @max(0, box.margin[style_mod.bottom]) },
            else => return false,
        };
        if (rect.x < last.x + last.width + self.takenBack(before, style_mod.right) + self.takenBack(index, style_mod.left) - slack) return false;
        if (self.tree.line_places.count() != 0 and self.areOnTwoLines(index, rect, before)) return false;
        if (box.kind == .text) return rect.y < last.y + last.height and last.y < rect.y + rect.height;
        // What a line has of the text is as high as `line-height` says where that is more than its letters, and no other line has a part of that: a sign at the top of a high line may be all over them.
        const style = self.tree.get(index).style;
        const leading = @max(0, style_mod.lineHeight(style, .of(style)) - rect.height);
        const top = rect.y - style_mod.leadingAbove(leading);
        return top < last.y + last.height - slack and last.y < top + rect.height + leading - slack;
    }

    /// Whether the end of what box `before` has on the lines of the block of box `index`, whose lines are in several columns, is on another one than `rect`, the beginning of the text of that. (One
    /// column's lines stand beside another's, and the first of the next one right behind the last of this one.)
    noinline fn areOnTwoLines(self: Asked, index: Index, rect: Rect, before: Index) bool {
        const tree = self.tree;
        const block = self.blockAround(index);
        const places = tree.line_places.get(block) orelse return false;
        const lines = tree.line_boxes.get(block) orelse return false;
        const origin = tree.contentOrigin(block).scrolled(self.frame.scrolledBy(tree, tree.get(block).first_child));
        const last = tree.get(before);
        const rects = if (last.kind == .text) tree.fragmentsOf(last) else &.{};
        const both = [2]Rect{ self.originOf(index).rect(rect), if (rects.len != 0) self.originOf(before).rect(rects[rects.len - 1]) else self.rectOf(before) };
        const width = tree.sizeOf(block).width;
        var found: [2]?usize = @splat(null);
        for (&both, &found) |*one, *line_of| {
            const x = one.x - origin.x;
            const y = one.y + one.height / 2 - origin.y;
            for (places[0..@min(places.len, lines.len)], lines[0..@min(places.len, lines.len)], 0..) |place, *line, n| {
                if (y < place.y or y >= place.y + line.bottom - line.top or x < place.x - slack or x > place.x + width) continue;
                line_of.* = n;
            }
        }
        return found[0] != null and found[1] != null and found[0].? != found[1].?;
    }

    /// How far the negative margins of the inline boxes around box `index` on `side` may have the text beside it stand over it, a number below 0.
    fn takenBack(self: Asked, index: Index, side: usize) f64 {
        var sum: f64 = 0;
        var at = self.tree.get(index).parent;
        while (at != box_tree.none and self.tree.get(at).kind == .inline_box) : (at = self.tree.get(at).parent) sum += @min(0, self.tree.get(at).margin[side]);
        return sum;
    }

    /// What is before box `index` on the lines of its block, but for texts without a letter.
    fn leafBefore(self: Asked, index: Index) ?Index {
        var at = index;
        while (true) {
            const parent = self.tree.get(at).parent;
            if (parent == box_tree.none) return null;
            var found: ?Index = null;
            var it = self.tree.children(parent);
            while (it.next()) |child| {
                if (child == at) break;
                if (self.lastLeafOf(child)) |leaf| found = leaf;
            }
            if (found) |leaf| return leaf;
            if (self.tree.get(parent).kind != .inline_box) return null;
            at = parent;
        }
    }

    fn lastLeafOf(self: Asked, index: Index) ?Index {
        const box = self.tree.get(index);
        if (box.out_of_flow != .no) return null;
        switch (box.kind) {
            .text => return if (box.fragment_count > 0) index else null,
            .inline_box => {
                var found: ?Index = null;
                var it = self.tree.children(index);
                while (it.next()) |child| if (self.lastLeafOf(child)) |leaf| {
                    found = leaf;
                };
                return found;
            },
            else => return index,
        }
    }

    ///
    /// All that is asked here is of lines and what is on them, so all places in it are as the space sees them that the boxes are in, where lines run from
    /// left to right (box_tree.Origin): a point comes into a turned box as that sees it (`nearestIn`), and an answer goes out as it is on the page
    /// (`onPage`).
    fn originOf(self: Asked, index: Index) box_tree.Origin {
        return self.tree.flowOrigin(index).scrolled(self.frame.scrolledBy(self.tree, index)).asSeen();
    }

    /// `rect`, of box `index` as its space sees it, on the page.
    fn onPage(self: Asked, index: Index, rect: Rect) Rect {
        const space = self.tree.spaceOf(index);
        return if (space.isNone()) rect else space.rect(rect);
    }

    /// The border box of `index`, which is no inline box.
    fn rectOf(self: Asked, index: Index) Rect {
        const box = self.tree.get(index);
        const own: platform.Size = .{ .width = box.width, .height = box.height };
        const size = if (box.html_role == .turned) self.tree.turnOf(index).size(own) else own;
        return self.originOf(index).rect(.{ .x = box.x, .y = box.y, .width = size.width, .height = size.height });
    }

    /// The border box of `index`, or each piece of one that is in several columns.
    fn piecesOf(self: Asked, index: Index) Pieces {
        return .{ .whole = self.rectOf(index), .rects = self.tree.piecesOf(index) };
    }

    const Pieces = struct {
        whole: Rect,
        rects: ?[]const Rect,
        at: usize = 0,

        fn next(self: *Pieces) ?Rect {
            defer self.at += 1;
            const rects = self.rects orelse return if (self.at == 0) self.whole else null;
            if (self.at >= rects.len) return null;
            const rect = rects[self.at];
            return .{ .x = self.whole.x + rect.x, .y = self.whole.y + rect.y, .width = rect.width, .height = rect.height };
        }
    };

    fn contentTop(self: Asked, index: Index) f64 {
        const box = self.tree.get(index);
        if (box.kind == .inline_box) return std.math.inf(f64);
        return self.rectOf(index).y + box.border()[style_mod.top] + fragments.contentOf(self.tree, index).content.y;
    }
};

/// Whether a line break that is kept comes before the first letter of `text`, or behind its last one. (The spaces around
/// one collapse where spaces do.)
fn hasBreakBeyond(text: *const Text, style: *const LayoutStyle, side: enum { start, end }) bool {
    if (!keepsLineBreaks(style)) return false;
    const collapses = letters_mod.collapsesSpaces(style);
    const own = text.own;
    var passed: usize = 0;
    while (passed < own.len) {
        var at = if (side == .start) passed else own.len - 1 - passed;
        while (side == .end and at != 0 and own[at] & 0xC0 == 0x80) at -= 1;
        if (isLineBreak(own[at])) return true;
        const len = if (side == .start) text_metrics.letterLength(own[at..]) else own.len - passed - at;
        if (!(collapses and isSpace(own[at])) and text.shownFor(at, len).len != 0) return false;
        passed += len;
    }
    return false;
}

/// The lines of a text, made from its first letter on (`Asked.linesOf`).
const Made = struct {
    allocator: Allocator,
    text: Text,
    /// `Letters.ideographic`.
    ideographic: bool,
    style: *const LayoutStyle,
    /// How far a line is below the one before it.
    height: f64,
    /// Where an empty line has its caret.
    empty_x: f64,
    /// Where the text goes on in the line of what stands before it (`Asked.endBefore`): a line break that comes
    /// before its first letter ends that one.
    before: ?Rect = null,
    /// What is before it is in the lines, or on none.
    at: usize = 0,
    lines: std.ArrayList(Line) = .empty,
    /// How the text is on the first line, if it is otherwise there.
    under: ?*const Line.Under = null,

    /// Fragment `i` comes next, one of the `count` that are on that line or one behind them, which are in `style` and show `text`.
    fn isOn(self: *Made, i: usize, count: usize, style: *const LayoutStyle, text: Text) void {
        const under = self.under orelse return;
        self.style = if (i < count) under.style else style;
        self.text = if (i < count) under.text else text;
        if (i >= count) self.under = null;
    }

    /// The lines that the line breaks end which come before the letters from `shown` on, those with `rect`. The first one is that of the line before
    /// it, or of what stands before the text.
    fn fillBefore(self: *Made, shown: usize, rect: Rect, is_first: bool) Allocator.Error!void {
        const breaks = self.lineBreaksIn(self.at, shown);
        var seen: usize = 0;
        for (self.text.own[self.at..shown], self.at..) |byte, i| {
            if (!isLineBreak(byte) or !keepsLineBreaks(self.style)) continue;
            defer seen += 1;
            if (seen > 0 or (is_first and self.before == null)) try self.empty(i, rect, -@as(f64, @floatFromInt(breaks - seen)));
            if (seen == 0 and is_first) if (self.before) |end| try self.lineAt(i, end.x, end.y, end.height);
        }
    }

    /// The next part of a line that was put in order, whose letters are known (box_tree.TextRun).
    fn fillRun(self: *Made, rect: Rect, run: box_tree.TextRun, is_first: bool) Allocator.Error!void {
        // The hyphen that the one before it ends with.
        if (run.first == run.last and self.lines.items.len != 0) {
            const line = &self.lines.items[self.lines.items.len - 1];
            line.hyphen = rect.width;
            line.left = @min(line.left, rect.x);
            line.right = @max(line.right, rect.x + rect.width);
            return;
        }
        const first = self.text.ownOffset(run.first);
        const last = self.text.ownOffset(run.last);
        try self.fillBefore(first, rect, is_first);
        self.at = last;
        try self.lines.append(self.allocator, .{
            .first = @intCast(first),
            .last = @intCast(last),
            .left = rect.x,
            .right = rect.x + rect.width,
            .top = rect.y,
            .height = rect.height,
            .baseline = Font.of(self.style).ascent(),
            .level = run.level,
            .spread = run.spread,
            .spreads_last = run.ends.spreads,
            .halves = .{ .first = @intCast(first), .last = @intCast(last), .opens = run.ends.halves_first, .closes = run.ends.halves_last, .han = run.han },
            .under = self.under,
            .ideographic = self.ideographic,
        });
    }

    /// The next line, whose letters have `rect`, with a hyphen `hyphen` wide behind them.
    fn fill(self: *Made, rect: Rect, hyphen: f64, is_first: bool, begins_with_space: bool) Allocator.Error!void {
        const shown = if (begins_with_space) self.text.nextShown(self.at) else self.shownFrom(self.at);
        try self.fillBefore(shown, rect, is_first);
        var letters: Letters = .of(self.style, self.text, shown, self.text.own.len, rect.x);
        letters.after_space = !begins_with_space;
        letters.ideographic = self.ideographic;
        self.at = endOf(letters, rect.x + rect.width, self.style);
        try self.lines.append(self.allocator, .{
            .first = @intCast(shown),
            .last = @intCast(self.at),
            .left = rect.x,
            .right = rect.x + rect.width + hyphen,
            .top = rect.y,
            .height = rect.height,
            .baseline = Font.of(self.style).ascent(),
            .hyphen = hyphen,
            .under = self.under,
            .ideographic = self.ideographic,
        });
    }

    /// The empty lines after the last letter: the last line break ends one, and what comes
    /// behind it is not of this text.
    fn finish(self: *Made) Allocator.Error!void {
        if (!keepsLineBreaks(self.style)) return;
        const last = self.lines.items[self.lines.items.len - 1];
        const rect: Rect = .{ .x = last.left, .y = last.top, .width = 0, .height = last.height };
        var seen: usize = 0;
        for (self.text.own[self.at..], self.at..) |byte, i| {
            if (!isLineBreak(byte)) continue;
            defer seen += 1;
            if (seen > 0) try self.empty(i, rect, @floatFromInt(seen));
        }
    }

    /// The empty line that the line break at `at` ends, so many lines below that of `rect`.
    fn empty(self: *Made, at: usize, rect: Rect, below: f64) Allocator.Error!void {
        try self.lineAt(at, self.empty_x, rect.y + below * self.height, rect.height);
    }

    /// The part of a line, with no letter on it, that the line break at `at` ends.
    fn lineAt(self: *Made, at: usize, x: f64, top: f64, height: f64) Allocator.Error!void {
        const offset: u32 = @intCast(at);
        try self.lines.append(self.allocator, .{ .first = offset, .last = offset, .left = x, .right = x, .top = top, .height = height, .baseline = Font.of(self.style).ascent() });
    }

    /// The first letter from `from` on that stands on a line which begins there.
    fn shownFrom(self: *const Made, from: usize) usize {
        const collapses = letters_mod.collapsesSpaces(self.style);
        var at = self.text.nextShown(from);
        while (at < self.text.own.len) : (at = self.text.nextShown(at + 1)) {
            const byte = self.text.own[at];
            if (!(if (collapses) isSpace(byte) else isLineBreak(byte))) return at;
        }
        return at;
    }

    fn lineBreaksIn(self: *const Made, from: usize, to: usize) usize {
        if (!keepsLineBreaks(self.style)) return 0;
        var count: usize = 0;
        for (self.text.own[from..to]) |byte| count += @intFromBool(isLineBreak(byte));
        return count;
    }
};

/// Whether `rect` is that of a hyphen `width` wide behind the letters that have `letters`: no other two of a text are beside one another.
fn isHyphenOf(rect: Rect, letters: Rect, width: f64) bool {
    return rect.y == letters.y and @abs(rect.x - letters.x - letters.width) < slack and @abs(rect.width - width) < slack and rect.width > 0;
}

/// Where the line ends that `from` begins and that has room as far as `right`.
fn endOf(from: Letters, right: f64, style: *const LayoutStyle) usize {
    // The spaces that are kept where a line wraps hang there, with the room that is left
    // (inline.zig `hang`).
    const hangs = !from.collapses and style.text_wrap_mode == .wrap and style.white_space_collapse != .break_spaces;
    var letters = from;
    while (true) {
        const before = letters;
        const letter = letters.next() orelse return before.at;
        const byte = letters.text.own[letter.from];
        if (isLineBreak(byte) and keepsLineBreaks(style)) return before.at;
        // One that begins before the line's end is on it. (The text's last letter may reach beyond it, where the one that comes after it in
        // another element stands closer.)
        if (letter.left < right - slack or letter.right == letter.left) continue;
        if (!hangs or !isSpace(byte)) return before.at;
        letters.x = @max(before.x, right);
    }
}

/// The letters of a text one after the other, each with the place that it is drawn at (paint.zig). What shows nothing - a space, a mark that a word may break at - is none of them.
pub const Drawn = struct {
    text: Text,
    style: *const LayoutStyle,
    lines: []const Line,
    /// `Letters.beside`.
    beside: [3]u21 = .{ 0, 0, 0 },
    /// Where it is: the line, the letters that are left on it, and what is left of the last one's, which may show as several.
    line: usize = 0,
    letters: ?Letters = null,
    shown: []const u8 = "",
    x: f64 = 0,
    begins_line: bool = false,
    /// The hyphen that the line ends with is written.
    has_hyphen: bool = false,
    /// The letter is a mark without its empty half (`Letters.Letter`).
    is_halved: bool = false,
    /// Its font has something to see for U+0020 (text_writer.zig).
    shows_spaces: bool = false,
    /// How many spaces were passed on the line since its last letter, and how many there were at the end of the line before.
    spaces: u16 = 0,
    last_spaces: u16 = 0,

    pub const Letter = struct {
        character: u21,
        /// Where it begins on the baseline.
        x: f64,
        y: f64,
        /// It, in bytes.
        shown: []const u8,
        begins_line: bool,
        /// How many spaces stand before it on its line, which nobody draws.
        spaces: u16 = 0,
        /// Its line runs to the left there: it begins at its right end.
        goes_left: bool = false,
    };

    pub fn of(asked: Asked, index: Index) Allocator.Error!Drawn {
        const all = try asked.linesOf(index);
        const lines = asked.uncut(index, all);
        return .{ .text = box_tree.shownOf(asked.tree, asked.reader, index), .style = asked.tree.get(index).style, .lines = lines };
    }

    /// One line, written at `x` on the baseline `y`: what no layout has laid out.
    pub fn written(shown: []const u8, style: *const LayoutStyle, x: f64, y: f64, allocator: Allocator) Allocator.Error!Drawn {
        const line = try allocator.create(Line);
        const font: Font = .of(style);
        line.* = .{ .first = 0, .last = @intCast(shown.len), .left = x, .right = x + font.width(shown), .top = y - font.ascent(), .height = font.ascent() + font.descent(), .baseline = font.ascent() };
        return .{ .text = .same(shown), .style = style, .lines = line[0..1] };
    }

    /// The same of a text whose letters may go both ways (UAX #9), in a line that begins at its right side if `is_turned`.
    pub fn writtenBothWays(shown: []const u8, style: *const LayoutStyle, x: f64, y: f64, is_turned: bool, scratch: Allocator) Allocator.Error!Drawn {
        var characters: std.ArrayList(bidi.Character) = .empty;
        var places: std.ArrayList([2]usize) = .empty;
        var turns = is_turned;
        var at: usize = 0;
        while (at < shown.len) {
            const from = at;
            const cp = text_metrics.decoded(shown, &at);
            turns = turns or bidi.turns(cp);
            // (A mark stays with the letter that it stands on. What says which way the text goes has no width either, and a place of its own.)
            while (at < shown.len) {
                var next_at = at;
                const behind = text_metrics.decoded(shown, &next_at);
                const class = bidi.Character.of(behind).class;
                if (!text_metrics.isZeroWidth(behind) or (class != .nsm and class != .bn)) break;
                at = next_at;
            }
            try characters.append(scratch, .of(cp));
            try places.append(scratch, .{ from, at });
        }
        if (!turns) return written(shown, style, x, y, scratch);
        const levels = try scratch.alloc(bidi.Level, characters.items.len);
        try bidi.resolve(scratch, characters.items, @intFromBool(is_turned), levels);
        const order = try scratch.alloc(u32, levels.len);
        bidi.reorder(levels, order);
        const font: Font = .of(style);
        var lines: std.ArrayList(Line) = .empty;
        var left = x;
        var i: usize = 0;
        while (i < order.len) {
            // What goes the same way is one text, whose letters join.
            const first = order[i];
            var last = first;
            i += 1;
            while (i < order.len and levels[order[i]] == levels[first] and (if (levels[first] & 1 == 0) order[i] == last + 1 else order[i] + 1 == last)) : (i += 1) last = order[i];
            const from = places.items[@min(first, last)][0];
            const to = places.items[@max(first, last)][1];
            const wide = font.width(shown[from..to]);
            try lines.append(scratch, .{
                .first = @intCast(from),
                .last = @intCast(to),
                .left = left,
                .right = left + wide,
                .top = y - font.ascent(),
                .height = font.ascent() + font.descent(),
                .baseline = font.ascent(),
                .level = levels[first],
            });
            left += wide;
        }
        return .{ .text = .same(shown), .style = style, .lines = lines.items };
    }

    /// From where to where on `line` what is from `from` to `to` in the text stands.
    pub fn edgesOn(self: *const Drawn, line: *const Line, from: usize, to: usize) [2]f64 {
        const a = edgeOn(line, self.style, self.text, from);
        const b = edgeOn(line, self.style, self.text, to);
        return .{ @min(a, b), @max(a, b) };
    }

    pub fn next(self: *Drawn) ?Letter {
        while (true) {
            if (self.line == self.lines.len) return null;
            const line = &self.lines[self.line];
            if (self.shown.len != 0) {
                var at: usize = 0;
                const character = text_metrics.decoded(self.shown, &at);
                const own = self.shown[0..at];
                self.shown = self.shown[at..];
                var font: Font = .of(self.styleOn(line));
                if (line.halves.han != .unsaid) font.han = line.halves.han;
                // (The spacing of a letter is behind all of it.)
                var behind: usize = 0;
                const goes_on = font.letter_spacing != 0 and self.shown.len != 0 and text_metrics.isSpacingMark(text_metrics.decoded(self.shown, &behind));
                var width = font.width(own) - if (goes_on) font.letter_spacing else 0;
                var x = self.x;
                self.x += width;
                if (font.trim != .space_all and character >= 0x2018) if (font.halfIn(if (isTurned(line)) mirrored(character) else character)) |half| {
                    // (A mark without its empty half stands where the font has it then. With `trim-all` its width says it already.)
                    if (self.is_halved or font.trim == .trim_all) x += if (isTurned(line)) -half[0] else half[0];
                    if (self.is_halved) width += half[1];
                };
                if (isSpace(own[0]) and !(self.shows_spaces and own[0] == ' ')) {
                    self.spaces +|= 1;
                    continue;
                }
                if (text_metrics.isZeroWidth(character) and !isMark(character)) continue;
                defer self.begins_line, self.spaces = .{ false, 0 };
                // (Where a line runs to the left, a letter begins at what is its end.)
                return .{ .character = if (isTurned(line)) mirrored(character) else character, .x = if (isTurned(line)) turned(line, x + width) else x, .y = line.top + line.baseline, .shown = own, .begins_line = self.begins_line, .goes_left = isTurned(line), .spaces = self.spaces };
            }
            if (self.letters == null) {
                self.letters = lettersOf(line, self.style, self.text);
                self.letters.?.beside = self.beside;
                self.begins_line = true;
            }
            const before = self.letters.?.at;
            const letter = self.letters.?.next() orelse {
                if (line.hyphen != 0 and !self.has_hyphen) {
                    self.has_hyphen = true;
                    self.shown = Font.of(self.styleOn(line)).hyphenText(self.styleOn(line));
                    self.x = line.right - line.hyphen;
                    continue;
                }
                self.has_hyphen = false;
                self.letters = null;
                self.line += 1;
                self.last_spaces, self.spaces = .{ self.spaces, 0 };
                continue;
            };
            if (letter.is_none) continue;
            const text: *const Text = if (line.under) |under| &under.text else &self.text;
            self.shown = text.shownFor(before, self.letters.?.at - before);
            self.x = letter.left;
            self.is_halved = letter.is_halved;
        }
    }

    fn styleOn(self: *const Drawn, line: *const Line) *const LayoutStyle {
        return if (line.under) |under| under.style else self.style;
    }

    /// Those of its lines that are on a first line of another style (first_line.zig): they are the first ones, and the others are left in this one.
    pub fn takeFirst(self: *Drawn) ?Drawn {
        var count: usize = 0;
        while (count < self.lines.len and self.lines[count].under != null) count += 1;
        if (count == 0) return null;
        var out = self.*;
        out.style = self.lines[0].under.?.style;
        out.lines = self.lines[0..count];
        self.lines = self.lines[count..];
        return out;
    }

    /// One that has no room of its own and is seen all the same: an accent that stands on the letter before it.
    pub fn isMark(character: u21) bool {
        return text_metrics.isZeroWidth(character) and !text_metrics.isIgnorable(character);
    }
};

/// Where the lines of blocks are cut off for a "…": those that are longer than their block (CSS Overflow 4 5.1, `text-overflow`: "may change which characters are visible ... has no effect on
/// layout"), and the last one of those that a block shows (`-webkit-line-clamp`). Which letters stay, and where the "…" is, is Blink's way (core/layout/inline/line_truncator.cc at 44c84fe2e, BSD-3-Clause, THIRD_PARTY_NOTICES.md): those that end
/// before the block does less the "…", but always the first one of the line; and of an inline-block or a picture all or nothing.
pub const Cuts = struct {
    asked: Asked,
    /// The blocks that were looked at, and what their texts have instead of their own lines.
    blocks: std.AutoHashMapUnmanaged(Index, void) = .empty,
    texts: std.AutoHashMapUnmanaged(Index, []Line) = .empty,
    /// Other boxes on those lines that are not seen.
    hidden: std.AutoHashMapUnmanaged(Index, void) = .empty,
    /// What the lines of the block that was looked at last end with.
    ends: std.ArrayList(End) = .empty,

    /// `text`, in the letters of the block, from `x` on, on the baseline `y`.
    pub const End = struct { text: []const u8, x: f64, y: f64 };

    /// The block whose lines `index`, a text or another box on a line, is on; null where it is looked at already.
    pub fn blockOf(self: *Cuts, index: Index) Allocator.Error!?Index {
        const at = self.linesOf(index) orelse return null;
        const known = try self.blocks.getOrPut(self.asked.reader.scratch, at);
        return if (known.found_existing) null else at;
    }

    /// The same, whether it is looked at or not.
    pub fn linesOf(self: *const Cuts, index: Index) ?Index {
        const tree = self.asked.tree;
        var at = tree.get(index).parent;
        while (at != box_tree.none and tree.get(at).kind == .inline_box) at = tree.get(at).parent;
        return if (at == box_tree.none) null else at;
    }

    pub fn apply(self: *const Cuts, index: Index, text: *Drawn) void {
        text.lines = self.texts.get(index) orelse return;
    }

    /// Whether box `index`, or one that it is in, is cut off.
    pub fn hides(self: *const Cuts, index: Index) bool {
        if (self.hidden.count() == 0) return false;
        var at = index;
        while (at != box_tree.none) : (at = self.asked.tree.get(at).parent) if (self.hidden.contains(at)) return true;
        return false;
    }

    /// How far the letters of text `index` are below the baseline of the line; 0 where they stand by its edges.
    fn shiftOf(self: *const Cuts, index: Index) f64 {
        const tree = self.asked.tree;
        const around = tree.get(index).parent;
        if (around == box_tree.none or tree.get(around).kind != .inline_box) return 0;
        const style = tree.get(around).style;
        const own = inline_layout.metricsOf(style, .of(style));
        const place = inline_layout.alignOf(tree, around, own.above, own.below);
        return if (place.from == .baseline) place.shift else 0;
    }

    const Row = struct { box: Index, line: usize, is_text: bool = true };

    /// How the lines of the block are cut: `from` and `to` are its content edges, and those that are too long end with `cut_end`, the last one that is seen with `clamp_end` where there is more.
    const How = struct {
        style: *const LayoutStyle,
        from: f64,
        to: f64,
        cut_end: []const u8,
        clamp_end: []const u8,
        by_letter: bool,
        /// The floats in the block.
        floats: std.ArrayList(Rect) = .empty,
    };

    pub fn read(self: *Cuts, block: Index, from: f64, to: f64, cut_end: []const u8, clamp_end: []const u8, by_letter: bool) Allocator.Error!void {
        const tree = self.asked.tree;
        const scratch = self.asked.reader.scratch;
        self.ends.clearRetainingCapacity();
        var how: How = .{ .style = tree.get(block).style, .from = from, .to = to, .cut_end = cut_end, .clamp_end = clamp_end, .by_letter = by_letter };
        var it = tree.children(block);
        while (it.next()) |child| if (tree.get(child).out_of_flow.isFloat()) {
            const box = tree.get(child);
            const rect = self.asked.rectOf(child);
            try how.floats.append(scratch, .{ .x = rect.x - box.margin[style_mod.left], .y = rect.y - box.margin[style_mod.top], .width = rect.width + box.margin[style_mod.left] + box.margin[style_mod.right], .height = rect.height + box.margin[style_mod.top] + box.margin[style_mod.bottom] });
        };
        var row: std.ArrayList(Row) = .empty;
        var is_last = false;
        var at = tree.get(block).first_child;
        while (at != box_tree.none) {
            const box = tree.get(at);
            if (box.kind == .text or box.kind == .atomic_inline) {
                const is_text = box.kind == .text;
                const all: []const Line = if (is_text) try self.asked.linesOf(at) else whole: {
                    const rect = self.asked.rectOf(at);
                    const one = try scratch.create(Line);
                    one.* = .{ .first = 0, .last = 0, .left = rect.x, .right = rect.x + rect.width, .top = rect.y, .height = rect.height, .baseline = rect.height };
                    break :whole one[0..1];
                };
                const shown = if (is_text) self.asked.uncut(at, all).len else if (tree.isSuppressed(at)) 0 else all.len;
                if (all.len != 0) {
                    // (Everything from here on is cut off.)
                    is_last = shown < all.len;
                    if (shown == 0) break;
                    const lines = try scratch.dupe(Line, all[0..shown]);
                    try self.texts.put(scratch, at, lines);
                    for (lines, 0..) |*line, i| {
                        if (row.items.len != 0 and !self.isBeside(row.items[row.items.len - 1], line)) {
                            try self.cut(row.items, &how, false);
                            row.clearRetainingCapacity();
                        }
                        try row.append(scratch, .{ .box = at, .line = i, .is_text = is_text });
                    }
                    if (is_last) break;
                }
            } else if (box.kind == .inline_box and box.first_child != box_tree.none) {
                at = box.first_child;
                continue;
            } else if (box.kind != .inline_box and box.inFlow() and box.parent != block) {
                // (A block in an inline box has lines of its own, which are between these.)
                try self.cut(row.items, &how, false);
                row.clearRetainingCapacity();
            }
            while (tree.get(at).next_sibling == box_tree.none) {
                at = tree.get(at).parent;
                if (at == block) break;
            }
            if (at == block) break;
            at = tree.get(at).next_sibling;
        }
        const is_clamped = clamp_end.len != 0 and (is_last or self.isBeforeCut(block));
        if (is_clamped and row.items.len != 0) if (self.blankBelow(row.items[row.items.len - 1], block)) |y| {
            const wide = Font.of(how.style).width(clamp_end);
            try self.cut(row.items, &how, false);
            return self.ends.append(scratch, .{ .text = clamp_end, .x = if (how.style.direction == .rtl) to - wide else from, .y = y });
        };
        try self.cut(row.items, &how, is_clamped);
    }

    /// The baseline of the last line of `block` that is seen, where nothing is on that: two line breaks of the text are behind `row`, the last one with something on it, and the block goes on below it.
    fn blankBelow(self: *const Cuts, row: Row, block: Index) ?f64 {
        if (!row.is_text) return null;
        const tree = self.asked.tree;
        const line = self.lineOf(row);
        const own = box_tree.shownOf(tree, self.asked.reader, row.box).own;
        var at: usize = line.last;
        if (at != 0 and own[at - 1] == '\n') at -= 1;
        if (!std.mem.startsWith(u8, own[at..], "\n\n")) return null;
        const box = tree.get(block);
        const rect = self.asked.rectOf(block);
        const end = rect.y + rect.height - box.border()[style_mod.bottom] - box.padding[style_mod.bottom];
        const font: Font = .of(box.style);
        const height = style_mod.lineHeight(box.style, font);
        if (end - (line.top + line.height) < height / 2) return null;
        return end - height + style_mod.leadingAbove(height - (font.ascent() + font.descent())) + font.ascent();
    }

    /// Whether all lines of `block` are there, and what comes behind it in the line-clamp container around it is cut off.
    fn isBeforeCut(self: *const Cuts, block: Index) bool {
        const tree = self.asked.tree;
        if (tree.suppressed.count() == 0) return false;
        var at = block;
        while (true) {
            while (tree.get(at).next_sibling == box_tree.none) {
                if (tree.get(at).style.line_clamp != 0 and tree.get(at).kind != .text) return false;
                at = tree.get(at).parent;
                if (at == box_tree.none) return false;
            }
            if (tree.get(at).style.line_clamp != 0 and tree.get(at).kind != .text) return false;
            at = tree.get(at).next_sibling;
            // The first box from there on that is on a line, or is one by itself.
            while (true) {
                const box = tree.get(at);
                if (box.inFlow()) {
                    if (tree.isSuppressed(at)) return true;
                    if (box.kind == .atomic_inline or box.replaced != .no or box.kind == .text and box.fragment_count != 0) return false;
                    if (box.first_child != box_tree.none) {
                        at = box.first_child;
                        continue;
                    }
                }
                break;
            }
        }
    }

    /// How far what stays of a line goes that ends with a "…" for the lines behind it: "by displacing content from the end of the line as if wrapping, until the last soft wrap opportunity that would still
    /// allow the entire block overflow ellipsis to fit on the line" (CSS Overflow 4 5.3), and all of it where it has room for that.
    fn wrapped(self: *const Cuts, rows: []const Row, from: f64, to: f64, room: f64, is_turned_block: bool) Allocator.Error!f64 {
        const tree = self.asked.tree;
        var before: line_breaks.Before = .{};
        var words: unspaced.Words = .{};
        // Where the last letter ends that is no space, and where it did at the last place where a line may end.
        var end: f64 = 0;
        var last: f64 = 0;
        // A word may be parted anywhere where it has no room on a line.
        var parts = false;
        for (rows) |row| {
            const line = self.lineOf(row);
            const style = tree.get(row.box).style;
            const wraps = style.text_wrap_mode == .wrap;
            if (!row.is_text) {
                if (before.takesObject() and tree.get(tree.get(row.box).parent).style.text_wrap_mode == .wrap) last = end;
                const reach = if (is_turned_block) to - line.left else line.right - from;
                if (reach > room) return if (last == 0 and parts) room else last;
                end = @max(end, reach);
                continue;
            }
            parts = parts or wraps and style.overflow_wrap != .normal;
            const rules = inline_layout.rulesOf(style);
            const text = box_tree.shownOf(tree, self.asked.reader, row.box);
            words.begin();
            defer words.finish(text.shown.len);
            const is_turned = isTurned(line);
            var letters = lettersOf(line, style, text);
            while (letters.next()) |letter| {
                if (letter.is_none) continue;
                const shown = text.shownFor(letter.from, letters.at - letter.from);
                var at: usize = 0;
                while (at < shown.len) {
                    const is_first = at == 0;
                    const cp = text_metrics.decoded(shown, &at);
                    const behind = before.cp;
                    var may_end = before.takes(rules, cp, shown[at..]);
                    if (!may_end and is_first and unspaced.mayBe(cp)) if (unspaced.scriptOf(cp)) |script| {
                        may_end = try words.beginsAt(self.asked.reader, rules, script, text.shown, @intFromPtr(shown.ptr) - @intFromPtr(text.shown.ptr), behind);
                    };
                    if (may_end and is_first and wraps) last = end;
                }
                if (isSpace(text.own[letter.from])) continue;
                const left = if (is_turned) turned(line, letter.right) else letter.left;
                const right = if (is_turned) turned(line, letter.left) else letter.right;
                const reach = if (is_turned_block) to - left else right - from;
                if (reach > room) return if (last == 0 and parts) room else last;
                end = @max(end, reach);
            }
        }
        return std.math.inf(f64);
    }

    fn lineOf(self: *const Cuts, row: Row) *Line {
        return &self.texts.get(row.box).?[row.line];
    }

    /// Whether `line` goes on where `row` ends: a line is as high as another only where it is the same one.
    fn isBeside(self: *const Cuts, row: Row, line: *const Line) bool {
        const before = self.lineOf(row);
        const middle = line.top + line.height / 2;
        const other = before.top + before.height / 2;
        return (middle > before.top and middle < before.top + before.height) or (other > line.top and other < line.top + line.height);
    }

    fn cut(self: *Cuts, rows: []const Row, how: *const How, is_last: bool) Allocator.Error!void {
        if (rows.len == 0) return;
        const is_turned_block = how.style.direction == .rtl;
        var from = how.from;
        var to = how.to;
        // (Beside a float on the side where it ends a line is as long as there is room.)
        const first = self.lineOf(rows[0]);
        for (how.floats.items) |*float| if (first.top + first.height / 2 >= float.y and first.top + first.height / 2 < float.y + float.height) {
            if (is_turned_block) {
                if (float.x + float.width < first.right) from = @max(from, float.x + float.width);
            } else if (float.x > first.left) to = @min(to, float.x);
        };
        var farthest: f64 = 0;
        for (rows) |row| {
            const line = self.lineOf(row);
            farthest = @max(farthest, if (is_turned_block) to - line.left else line.right - from);
        }
        const is_long = how.cut_end.len != 0 and farthest > to - from + 1.0 / 64.0;
        const is_clamped = is_last and how.clamp_end.len != 0;
        if (!is_clamped and !is_long) return;
        const words = if (is_clamped) how.clamp_end else how.cut_end;
        const wide = Font.of(how.style).width(words);
        const room = to - from - wide + 1.0 / 64.0;
        // Where the last letter that stays ends, from the block's beginning.
        var end: f64 = 0;
        // (Where not one of them has room: how far the first one goes.)
        var least = std.math.inf(f64);
        for (rows) |row| {
            const line = self.lineOf(row);
            if (!row.is_text) {
                least = @min(least, if (is_turned_block) to - line.left else line.right - from);
                continue;
            }
            var letters = lettersOf(line, self.asked.tree.get(row.box).style, box_tree.shownOf(self.asked.tree, self.asked.reader, row.box));
            while (letters.next()) |letter| {
                const left = if (isTurned(line)) turned(line, letter.right) else letter.left;
                const right = if (isTurned(line)) turned(line, letter.left) else letter.right;
                least = @min(least, if (is_turned_block) to - left else right - from);
            }
        }
        // (After `-webkit-line-clamp` a word may be cut off anywhere, as in Chrome 160, Firefox 162 and Safari 27.3; `line-clamp` ends between two words, as its text has it.)
        const most = if (is_clamped and !how.by_letter) try self.wrapped(rows, from, to, room, is_turned_block) else @max(room, least);
        var baseline = first.top + first.baseline;
        // (The spaces that end a text are before what comes in the next one.)
        var behind_space: f64 = 0;
        for (rows) |row| {
            const line = self.lineOf(row);
            if (!row.is_text) {
                const reach = if (is_turned_block) to - line.left else line.right - from;
                if (reach > most) try self.hidden.put(self.asked.reader.scratch, row.box, {}) else end = @max(end, reach);
                continue;
            }
            // "The ellipsis is styled and baseline-aligned according to the block."
            baseline = line.top + line.baseline - self.shiftOf(row.box);
            const text = box_tree.shownOf(self.asked.tree, self.asked.reader, row.box);
            const is_turned = isTurned(line);
            var letters = lettersOf(line, self.asked.tree.get(row.box).style, text);
            // The letters that stay are the first ones, or, where the text runs against the block, the last ones.
            var kept: ?struct { first: usize, last: usize, left: f64, right: f64 } = null;
            while (letters.next()) |letter| {
                const left = if (is_turned) turned(line, letter.right) else letter.left;
                const right = if (is_turned) turned(line, letter.left) else letter.right;
                const reach = if (is_turned_block) to - left else right - from;
                // (A space counts with a letter behind it, whether that stays or not: those that end a line hang there.)
                // (Before a "…" for the lines behind this one they are as where the line wraps: none.)
                if (!is_clamped and behind_space > end and !isSpace(text.own[letter.from])) end = behind_space;
                if (reach > most) continue;
                if (kept) |*all| {
                    all.last = letters.at;
                    all.left = @min(all.left, left);
                    all.right = @max(all.right, right);
                } else kept = .{ .first = letter.from, .last = letters.at, .left = left, .right = right };
                if (isSpace(text.own[letter.from])) {
                    behind_space = reach;
                    continue;
                }
                end = @max(end, reach);
            }
            const all = kept orelse {
                line.last = line.first;
                line.right = line.left;
                continue;
            };
            line.first = @intCast(all.first);
            line.last = @intCast(all.last);
            line.left = all.left;
            line.right = all.right;
            line.hyphen = 0;
        }
        try self.ends.append(self.asked.reader.scratch, .{ .text = words, .x = if (is_turned_block) to - end - wide else from + end, .y = baseline });
    }
};

/// Cuts off `line` of `text` where it is longer than from `from` to `to`, so that `words` have room behind what is left of it (`text-overflow` of a field, CSS UI 4 5.2): where they begin then. Null where it is
/// not longer, or no letter has room beside them, or it begins before that: who scrolls a field wants to read its end (Chrome 160, Firefox 162 and Safari 27.3).
pub fn cutLine(line: *Line, text: Text, style: *const LayoutStyle, words: []const u8, from: f64, to: f64) ?f64 {
    const is_rtl = style.direction == .rtl;
    const hair = 1.0 / 64.0;
    if ((if (is_rtl) to - line.left else line.right - from) <= to - from + hair) return null;
    if (if (is_rtl) line.right > to + hair else line.left < from - hair) return null;
    const wide = Font.of(style).width(words);
    var letters = lettersOf(line, style, text);
    var kept: ?Line = null;
    while (letters.next()) |letter| {
        const left = if (isTurned(line)) turned(line, letter.right) else letter.left;
        const right = if (isTurned(line)) turned(line, letter.left) else letter.right;
        if ((if (is_rtl) to - left else right - from) > to - from - wide + hair) continue;
        if (kept == null) {
            kept = line.*;
            kept.?.first = @intCast(letter.from);
            kept.?.left, kept.?.right = .{ left, right };
        }
        kept.?.last = @intCast(letters.at);
        kept.?.left, kept.?.right = .{ @min(kept.?.left, left), @max(kept.?.right, right) };
    }
    line.* = kept orelse return null;
    line.hyphen = 0;
    return if (is_rtl) line.left - wide else line.right;
}

/// `lines` of a control's `text`, which its layout has from left to right, as they are seen: where a text goes both ways, a line for each part of one that goes the same way, one behind the other
/// from the left (UAX #9). In `scratch`.
pub fn bothWays(text: Text, style: *const LayoutStyle, lines: []const Line, scratch: Allocator) Allocator.Error![]const Line {
    const is_rtl = style.direction == .rtl;
    var at_byte: usize = 0;
    const is_any = is_rtl or while (at_byte < text.own.len) {
        // (No letter below U+0590 goes the other way.)
        if (text.own[at_byte] < 0xD6) at_byte += 1 else if (bidi.turns(text_metrics.decoded(text.own, &at_byte))) break true;
    } else false;
    if (!is_any or lines.len == 0) return lines;
    var out: std.ArrayList(Line) = .empty;
    var characters: std.ArrayList(bidi.Character) = .empty;
    var places: std.ArrayList(u32) = .empty;
    var from: usize = 0;
    var next_line: usize = 0;
    while (next_line < lines.len) {
        // The paragraph from `from` on.
        const to = std.mem.indexOfAnyPos(u8, text.own, from, "\n") orelse text.own.len;
        characters.clearRetainingCapacity();
        places.clearRetainingCapacity();
        var at = from;
        while (at < to) {
            try places.append(scratch, @intCast(at));
            try characters.append(scratch, .of(text_metrics.decoded(text.own, &at)));
        }
        const base: bidi.Level = if (style.unicode_bidi == .plaintext) bidi.firstStrong(characters.items) orelse 0 else @intFromBool(is_rtl);
        const levels = try scratch.alloc(bidi.Level, characters.items.len);
        try bidi.resolve(scratch, characters.items, base, levels);
        var i: usize = 0;
        while (next_line < lines.len and (lines[next_line].first <= to or to == text.own.len)) : (next_line += 1) {
            const line = &lines[next_line];
            while (i < places.items.len and places.items[i] < line.first) i += 1;
            var end = i;
            while (end < places.items.len and places.items[end] < line.last) end += 1;
            if (end == i) {
                try out.append(scratch, line.*);
                continue;
            }
            const own = try scratch.dupe(bidi.Level, levels[i..end]);
            // L1: the spaces that it ends with.
            var k = own.len;
            if (style.white_space_collapse == .break_spaces) k = 0;
            while (k > 0 and bidi.isTrailing(characters.items[i + k - 1].class)) : (k -= 1) own[k - 1] = base;
            const order = try scratch.alloc(u32, own.len);
            bidi.reorder(own, order);
            var x = line.left;
            var n: usize = 0;
            while (n < order.len) {
                const first = order[n];
                var last = first;
                n += 1;
                while (n < order.len and own[order[n]] == own[first] and (if (own[first] & 1 == 0) order[n] == last + 1 else order[n] + 1 == last)) : (n += 1) last = order[n];
                const least = i + @min(first, last);
                const most = i + @max(first, last) + 1;
                var part = line.*;
                part.first = places.items[least];
                part.last = if (most == end) line.last else places.items[most];
                part.hyphen = if (most == end) line.hyphen else 0;
                part.left = x;
                part.right = x + part.hyphen + edgeOn(line, style, text, part.last) - edgeOn(line, style, text, part.first);
                part.level = own[first];
                x = part.right;
                try out.append(scratch, part);
            }
            i = end;
        }
        from = to + 1;
        if (from > text.own.len) from = text.own.len;
    }
    return out.items;
}

/// Whether the letters of `line` run from right to left.
pub fn isTurned(line: *const Line) bool {
    return line.level & 1 == 1;
}

/// `x` on a line that `isTurned`, as if it were not; and back.
pub fn turned(line: *const Line, x: f64) f64 {
    return line.left + line.right - x;
}

/// Where on `line`, a part of `text`, the edge before the letter at `offset` is.
fn edgeOn(line: *const Line, style: *const LayoutStyle, text: Text, offset: usize) f64 {
    const x = lettersOf(line, style, text).edgeAt(offset);
    return if (isTurned(line)) turned(line, x) else x;
}

/// Its letters, from left to right.
fn lettersOf(line: *const Line, style: *const LayoutStyle, text: Text) Letters {
    var letters: Letters = if (line.under) |under| .of(under.style, under.text, line.first, line.last, line.left) else .of(style, text, line.first, line.last, line.left);
    letters.most = line.right;
    letters.line = line.first;
    letters.hyphen = line.hyphen;
    letters.spread = line.spread;
    letters.spreads_last = line.spreads_last;
    letters.halves = line.halves;
    if (line.halves.han != .unsaid) letters.font.han = line.halves.han;
    letters.ideographic = line.ideographic;
    // (A tab is a part of its line by itself: inline.zig `spansOf`.)
    if (line.last - line.first == 1) letters.tab = .{ .wide = line.right - line.left - line.hyphen };
    // One that collapses is on no line.
    letters.after_space = false;
    return letters;
}

/// What a line is higher by than the letters of `style` on it.
fn leadingOf(style: *const LayoutStyle) f64 {
    const font: Font = .of(style);
    return @max(0, style_mod.lineHeight(style, font) - font.ascent() - font.descent());
}

/// The box of an element or of a Text node that the page shows, not of a pseudo-element
/// or of none.
fn isShown(box: *const Box) bool {
    return box.node.id != 0 and (box.node_kind == .element or box.node_kind == .text) and box.style.visibility == .visible;
}

fn isLineBreak(byte: u8) bool {
    return byte == '\n' or byte == '\r';
}

fn keepsLineBreaks(style: *const LayoutStyle) bool {
    return style.white_space_collapse != .collapse;
}

fn beginsBy(offset: usize, line: Line) bool {
    return line.first <= offset;
}

fn distance(at: f64, from: f64, to: f64) f64 {
    return if (at < from) from - at else if (at > to) at - to else 0;
}
