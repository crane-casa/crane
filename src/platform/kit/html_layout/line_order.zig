//! What stands on a line in the order that it is seen in, where its letters run both ways (CSS Writing Modes 4 2.4; GitHub #1324).
//!
//! The pieces of a formatting context are in the order of its text, by which its lines are filled and broken (inline.zig). In one that has letters
//! which run from right to left, or is in a box that does (`Collector.turns`), each piece has a level first (`resolve`): that of the Unicode
//! Bidirectional Algorithm (bidi.zig) for the text with the controls that `unicode-bidi` stands for. Then each line, once it is as high as what is on
//! it, is put in order (`Placing.line`).
//!
//! It is Blink's way: InlineNode::SegmentBidiRuns has a text in items of one level each, LogicalLineBuilder::BidiReorder puts those of a line in order,
//! and InlineLayoutStateStack (UpdateAfterReorder, ComputeInlinePositions) finds the inline boxes around them again. WebKit walks the runs of a line in
//! that order and opens the boxes that are around each (InlineDisplayContentBuilder::processBidiContent), as `Placing` does; Gecko splits a frame
//! wherever a level ends and moves the parts (nsBidiPresUtils), and so has a box in more pieces than CSS Writing Modes 4 2.4.5.1 has. (Read for the
//! design; no code taken.)

const std = @import("std");
const invariant = @import("invariant");
const sorting = @import("sorting");
const platform = @import("platform");
const bidi = @import("glyphs").bidi;
const block = @import("block.zig");
const box_tree = @import("box_tree.zig");
const first_line = @import("first_line.zig");
const inline_layout = @import("inline.zig");
const style_mod = @import("style.zig");
const text_metrics = @import("text_metrics.zig");

const Allocator = std.mem.Allocator;
const Index = box_tree.Index;
const LayoutStyle = platform.LayoutStyle;
const Collector = inline_layout.Collector;
const Line = inline_layout.Line;
const Piece = inline_layout.Piece;
const Span = inline_layout.Span;

const right = style_mod.right;
const left = style_mod.left;

/// A paragraph of a formatting context: what is between two line breaks that are forced, or blocks.
pub const Paragraph = struct {
    /// Which piece is the first one after it.
    end: usize,
    level: bidi.Level,
};

/// Whether an inline box of `style` may have what is in it run from right to left, or has what is at its start at its right side.
pub fn turns(style: *const LayoutStyle) bool {
    if (style.direction != .rtl) return false;
    if (style.unicode_bidi != .normal) return true;
    for ([_]usize{ left, right }) |side| {
        if (style.border[side] != 0 or !isZero(style.padding[side]) or !isZero(style.margin[side])) return true;
    }
    return false;
}

fn isZero(length: platform.LayoutLength) bool {
    return length.kind == .length and length.px == 0 and !length.has_percent and length.step_count == 0;
}

/// Gives each of `collector`'s pieces its level, and the paragraphs of `index`'s content theirs; a word of several levels is a piece for each.
pub fn resolve(collector: *Collector, index: Index) Allocator.Error!void {
    var resolver: Resolver = .{ .collector = collector, .style = collector.ctx.tree.get(index).style };
    const pieces = collector.pieces.items;
    try resolver.fresh.ensureTotalCapacity(collector.allocator, pieces.len + 8);
    var first: usize = 0;
    for (pieces, 0..) |*piece, i| switch (piece.kind) {
        .forced_break => {
            try resolver.paragraph(pieces[first .. i + 1]);
            first = i + 1;
        },
        // (One that stands alone in its own line.)
        .block => {
            try resolver.paragraph(pieces[first..i]);
            try resolver.fresh.append(collector.allocator, piece.*);
            first = i + 1;
        },
        else => {},
    };
    try resolver.paragraph(pieces[first..]);
    collector.pieces = resolver.fresh;
}

const Resolver = struct {
    collector: *Collector,
    /// The block container's.
    style: *const LayoutStyle,
    fresh: std.ArrayList(Piece) = .empty,
    /// The paragraph's text, with the controls that the markup stands for.
    text: std.ArrayList(bidi.Character) = .empty,
    /// The inline boxes around what comes next whose `unicode-bidi` stands for some.
    open: std.ArrayList(Index) = .empty,
    letters: Collector.Letters = .{},

    fn paragraph(self: *Resolver, pieces: []const Piece) Allocator.Error!void {
        const allocator = self.collector.allocator;
        const tree = self.collector.ctx.tree;
        if (pieces.len != 0) {
            self.text.clearRetainingCapacity();
            // "The LRO/RLO+PDF pairs are also applied to the root inline box of a block container" (2.2).
            if (self.style.unicode_bidi == .bidi_override or self.style.unicode_bidi == .isolate_override) try self.append(if (self.style.direction == .rtl) .rlo else .lro);
            // 2.4.4: "any embedding levels, isolates, or overrides started by the box are closed at the paragraph break and reopened on the other side".
            for (self.open.items) |box| try self.opens(tree.get(box).style);
            const begins = try allocator.alloc(u32, pieces.len + 1);
            for (pieces, begins[0..pieces.len]) |*piece, *begin| {
                begin.* = @intCast(self.text.items.len);
                try self.add(piece);
            }
            begins[pieces.len] = @intCast(self.text.items.len);
            // 2.4.1.
            const level: bidi.Level = if (self.style.unicode_bidi == .plaintext) bidi.firstStrong(self.text.items) orelse 0 else @intFromBool(self.style.direction == .rtl);
            const levels = try allocator.alloc(bidi.Level, self.text.items.len);
            try bidi.resolve(allocator, self.text.items, level, levels);
            for (pieces, begins[0..pieces.len], begins[1..]) |*piece, from, to| try self.appendLevels(piece.*, self.text.items[from..to], levels[from..to], level);
            try self.collector.paragraphs.append(allocator, .{ .end = self.fresh.items.len, .level = level });
        } else if (self.collector.paragraphs.items.len != 0) {
            self.collector.paragraphs.items[self.collector.paragraphs.items.len - 1].end = self.fresh.items.len;
        }
    }

    fn append(self: *Resolver, class: bidi.Class) Allocator.Error!void {
        try self.text.append(self.collector.allocator, .{ .class = class });
    }

    /// What `piece` is in the paragraph's text.
    fn add(self: *Resolver, piece: *const Piece) Allocator.Error!void {
        const allocator = self.collector.allocator;
        const box = self.collector.ctx.tree.get(piece.box);
        switch (piece.kind) {
            .word => {
                const data = self.letters.shown(self.collector.ctx, piece);
                var at: usize = 0;
                while (at < data.len) try self.text.append(allocator, .of(text_metrics.decoded(data, &at)));
            },
            .space => {
                const is_tab = !piece.collapsible and self.letters.shown(self.collector.ctx, piece)[0] == '\t';
                try self.append(if (is_tab) .s else .ws);
            },
            .open => if (box.style.unicode_bidi != .normal) {
                try self.opens(box.style);
                try self.open.append(allocator, piece.box);
            },
            .close => if (box.style.unicode_bidi != .normal) {
                try self.closes(box.style);
                _ = self.open.pop();
            },
            // 2.4.3 has a replaced one whose `unicode-bidi` is `embed` or `bidi-override` as a letter "in the direction specified for the element": it is
            // a neutral character as all others are, in Chrome and Firefox too, whatever it says of what is in it (docs/deviations.md).
            .atomic => try self.append(.on),
            // (Where a positioned one would be is asked of its place, which is as a picture's: the three browsers have it so. A float has none on the line,
            // and the text on both sides of it is one: 2.4.2 orders it as if the "markup had been stripped". So it is in Safari; Chrome and Firefox part it there.)
            .out_of_flow => if (!box.out_of_flow.isFloat()) try self.append(.on),
            .word_break => try self.append(.bn),
            .forced_break => try self.append(.b),
            .block => invariant.fail(@src(), "a block is in no paragraph"),
        }
    }

    /// The controls of 2.2's table, for an inline box of `style` that begins, and for one that ends.
    fn opens(self: *Resolver, style: *const LayoutStyle) Allocator.Error!void {
        const rtl = style.direction == .rtl;
        switch (style.unicode_bidi) {
            .normal => {},
            .embed => try self.append(if (rtl) .rle else .lre),
            .isolate => try self.append(if (rtl) .rli else .lri),
            .bidi_override => try self.append(if (rtl) .rlo else .lro),
            .isolate_override => {
                try self.append(.fsi);
                try self.append(if (rtl) .rlo else .lro);
            },
            .plaintext => try self.append(.fsi),
        }
    }

    fn closes(self: *Resolver, style: *const LayoutStyle) Allocator.Error!void {
        switch (style.unicode_bidi) {
            .normal => {},
            .embed, .bidi_override => try self.append(.pdf),
            .isolate, .plaintext => try self.append(.pdi),
            .isolate_override => {
                try self.append(.pdf);
                try self.append(.pdi);
            },
        }
    }

    /// `piece`, whose characters `text` have `levels`: whole, or in a part for each that is another than the one before.
    fn appendLevels(self: *Resolver, piece: Piece, text: []const bidi.Character, levels: []const bidi.Level, paragraph_level: bidi.Level) Allocator.Error!void {
        const allocator = self.collector.allocator;
        var part = piece;
        // (Of a box that ends, that of its last control: PDI's is the one that is around it.)
        part.level = if (levels.len == 0) paragraph_level else levels[if (piece.kind == .close) levels.len - 1 else 0];
        part.trails = for (text) |character| {
            if (!bidi.isTrailing(character.class)) break false;
        } else true;
        if (piece.kind != .word or std.mem.allEqual(bidi.Level, levels, part.level)) return self.fresh.append(allocator, part);
        const data = self.letters.shown(self.collector.ctx, &piece);
        var font: text_metrics.Font = .of(self.collector.ctx.tree.get(piece.box).style);
        if (piece.rare.marks) font.han = self.collector.edges.hanOf(piece.box);
        var width = piece.width;
        // (A mark that it begins with may have lost its empty half for what is before it.)
        const less: f64 = if (piece.rare.marks) (if (self.collector.edges.open(piece.box, piece.from)) |edge| (if (edge.now) edge.half else 0) else 0) else 0;
        // The last one has what is left of the width, and what is at the word's end.
        part.break_after = false;
        part.hyphen = 0;
        part.rare.splits = false;
        part.trails = false;
        var begin: usize = 0;
        var at: usize = 0;
        for (levels) |level| {
            if (level != part.level) {
                part.from = piece.from + @as(u32, @intCast(begin));
                part.len = @intCast(at - begin);
                part.width = font.width(data[begin..at]) + if (begin == 0) less else 0;
                width -= part.width;
                try self.fresh.append(allocator, part);
                begin = at;
                part.level = level;
            }
            _ = text_metrics.decoded(data, &at);
        }
        var last = piece;
        last.from = piece.from + @as(u32, @intCast(begin));
        last.len = @intCast(data.len - begin);
        last.level = part.level;
        last.width = width;
        try self.fresh.append(allocator, last);
    }
};

/// Puts the lines of a formatting context in order, one after the other: each piece has its place, and `spans` what the boxes and the texts have of each.
pub const Placing = struct {
    ctx: *block.Context,
    /// The formatting context's scratch arena.
    scratch: Allocator,
    index: Index,
    /// The block container's.
    width: f64,
    pieces: []Piece,
    lines: []const Line,
    /// Anything is on the lines but boxes out of the flow (inline.zig `Shown`).
    in_flow: bool,
    /// The styles of what is on the first line, where those are others.
    first: ?*first_line.Kept = null,
    spans: std.ArrayList(Span) = .empty,
    /// `Collector.edges`, where there are any.
    edges: ?*const @import("trims.zig").Edges = null,
    /// The inline boxes that go on from the line before.
    open: std.ArrayList(Index) = .empty,
    // The line's.
    leaves: std.ArrayList(Leaf) = .empty,
    marks: std.ArrayList(Mark) = .empty,
    boxes: std.AutoArrayHashMapUnmanaged(Index, OnLine) = .empty,
    around: std.ArrayList(Index) = .empty,
    ranges: std.ArrayList(Range) = .empty,
    found: std.ArrayList(Found) = .empty,

    /// Something that has a place of its own among the others: a piece, or the inline box `empty`, which has none of them on the line. Such a box is where
    /// what comes after it begins, but for one that `isolates`: that is where the letters around it have it.
    const Leaf = struct { piece: usize, level: bidi.Level = 0, empty: Index = box_tree.none, isolates: bool = false, trails: bool };

    /// The beginning or the end of an isolate, before the leaf `next`. It has no place, but a level, that of what is around the isolate: what is in it, and
    /// letters beside it that run the same way, are two runs for that (UAX #9 L2; Blink's items have the controls in them too).
    const Mark = struct { next: usize, level: bidi.Level };

    /// An inline box on the line. It is in `ranges` parts there, with something else between two of them.
    const OnLine = struct {
        begins: bool = false,
        ends: bool = false,
        first_leaf: usize,
        ranges: usize = 0,
        opened: usize = 0,
        closed: usize = 0,
    };

    /// One of those, while it is gone through; `logical` is the first of its leaves in the order of the text.
    const Range = struct { box: Index, x0: f64, logical: usize };

    /// What goes into `spans`, in the order of the text.
    const Found = struct {
        logical: usize,
        span: Span,

        fn lessThan(_: void, a: Found, b: Found) bool {
            return a.logical < b.logical;
        }
    };

    /// All of them; `paragraphs`: `resolve`'s.
    pub fn all(self: *Placing, paragraphs: []const Paragraph) Allocator.Error!void {
        var paragraph: usize = 0;
        defer if (self.first) |first| first.set(self.ctx.tree, false);
        for (self.lines, 0..) |*own, i| {
            if (self.first) |first| first.setFor(self.ctx.tree, i);
            while (paragraph + 1 < paragraphs.len and paragraphs[paragraph].end <= own.start) paragraph += 1;
            try self.line(i, if (paragraphs.len == 0) 0 else paragraphs[paragraph].level);
        }
    }

    fn line(self: *Placing, at: usize, base: bidi.Level) Allocator.Error!void {
        const own = &self.lines[at];
        // (`Breaker.placeBlock` put the block there: it is from side to side of each inline box that it is in.)
        if (own.block) {
            for (self.open.items) |box| try self.spans.append(self.scratch, .{ .box = box, .line = at, .x0 = own.left, .x1 = own.left + own.room });
            return;
        }
        try self.collect(own, base);
        const order = try self.inOrder();
        // In how many parts each box is: what is around a leaf is around the next one too, from the outside in, as far as the two have the same.
        self.around.clearRetainingCapacity();
        for (order) |leaf| {
            const common = try self.goesTo(&self.leaves.items[leaf]);
            for (self.around.items[common..]) |box| self.boxes.getPtr(box).?.ranges += 1;
        }
        const rtl = base & 1 == 1;
        const container = self.ctx.tree.get(self.index).style;
        const shift = inline_layout.aligned(container, rtl, own.room - (own.width - own.left), own.ends) - own.behind;
        const x = own.left + shift + if (rtl) 0 else own.indent;
        try self.place(at, order, x);
        sorting.stable(Found, self.found.items, {}, Found.lessThan);
        for (self.found.items) |found| try self.spans.append(self.scratch, found.span);
    }

    /// The leaves in the order that they are seen in, by their numbers.
    fn inOrder(self: *Placing) Allocator.Error![]const u32 {
        const leaves = self.leaves.items;
        const marks = self.marks.items;
        const levels = try self.scratch.alloc(bidi.Level, leaves.len + marks.len);
        // Which leaf each of them is; the marks are none.
        const which = try self.scratch.alloc(?u32, levels.len);
        var passed: usize = 0;
        for (0..leaves.len + 1) |i| {
            while (passed < marks.len and marks[passed].next == i) : (passed += 1) {
                levels[i + passed] = marks[passed].level;
                which[i + passed] = null;
            }
            if (i == leaves.len) break;
            levels[i + passed] = leaves[i].level;
            which[i + passed] = @intCast(i);
        }
        const all_of_them = try self.scratch.alloc(u32, levels.len);
        bidi.reorder(levels, all_of_them);
        const order = try self.scratch.alloc(u32, leaves.len);
        var count: usize = 0;
        for (all_of_them) |one| if (which[one]) |leaf| {
            order[count] = leaf;
            count += 1;
        };
        return order;
    }

    /// What has a place on the line, in the order of the text, and the inline boxes on it.
    fn collect(self: *Placing, own: *const Line, base: bidi.Level) Allocator.Error!void {
        self.leaves.clearRetainingCapacity();
        self.marks.clearRetainingCapacity();
        self.boxes.clearRetainingCapacity();
        for (self.open.items) |box| {
            const has_frame = self.ctx.tree.get(box).style.frames_each_piece;
            try self.boxes.put(self.scratch, box, .{ .begins = has_frame, .ends = has_frame, .first_leaf = 0 });
        }
        for (self.pieces[own.start..own.end], own.start..) |*piece, i| switch (piece.kind) {
            .open => {
                try self.mark(piece);
                try self.boxes.put(self.scratch, piece.box, .{ .begins = true, .ends = self.ctx.tree.get(piece.box).style.frames_each_piece, .first_leaf = self.leaves.items.len });
                try self.open.append(self.scratch, piece.box);
            },
            .close => {
                const box = self.boxes.getPtr(piece.box).?;
                box.ends = true;
                if (box.first_leaf == self.leaves.items.len)
                    try self.leaves.append(self.scratch, .{ .piece = i, .level = piece.level, .empty = piece.box, .isolates = self.isIsolate(piece), .trails = true });
                try self.mark(piece);
                if (std.mem.lastIndexOfScalar(Index, self.open.items, piece.box)) |place_of| _ = self.open.orderedRemove(place_of);
            },
            .word, .space => if (!piece.skipped and !self.isControl(piece)) try self.leaves.append(self.scratch, .{ .piece = i, .level = piece.level, .trails = piece.trails and self.ctx.tree.get(piece.box).style.white_space_collapse != .break_spaces }),
            // (Its box is the `<wbr>`'s, which has nothing else in it.)
            .word_break => try self.leaves.append(self.scratch, .{ .piece = i, .empty = piece.box, .trails = true }),
            .atomic => try self.leaves.append(self.scratch, .{ .piece = i, .level = piece.level, .trails = false }),
            .forced_break => try self.leaves.append(self.scratch, .{ .piece = i, .level = base, .trails = true }),
            // (No white space, so that what is before it is not at the line's end.)
            .out_of_flow => if (!self.ctx.tree.get(piece.box).out_of_flow.isFloat()) try self.leaves.append(self.scratch, .{ .piece = i, .level = piece.level, .trails = false }),
            .block => invariant.fail(@src(), "a block has a line of its own"),
        };
        var i = self.open.items.len;
        while (i > 0) {
            i -= 1;
            const box = self.open.items[i];
            if (self.boxes.get(box).?.first_leaf == self.leaves.items.len) try self.leaves.append(self.scratch, .{ .piece = own.end, .empty = box, .trails = true });
        }
        // UAX #9 L1: the white space that ends the line has the paragraph's level.
        // DEPARTURE (docs/deviations.md): not under `white-space: break-spaces`, where a space is as any letter.
        //
        // An inline box that has nothing on the line is no white space. It is where what comes after it begins, and that may be on the next line: between two
        // words that run the other way than the paragraph it stays with them. So it is in Firefox and Safari, and Chrome has it at the other end of the line.
        // DEPARTURE (docs/deviations.md): so does an empty isolate, as in all three, though L1 has the controls at a line's end go with the white space.
        var next = self.levelAfter(own, base);
        var trailing = true;
        i = self.leaves.items.len;
        while (i > 0) {
            i -= 1;
            const leaf = &self.leaves.items[i];
            trailing = trailing and leaf.trails;
            if (leaf.empty != box_tree.none) {
                if (!leaf.isolates) leaf.level = next;
            } else if (trailing) leaf.level = base;
            next = leaf.level;
        }
    }

    /// The level of what comes first after the line in its paragraph; `base`, the paragraph's, where nothing does.
    fn levelAfter(self: *const Placing, own: *const Line, base: bidi.Level) bidi.Level {
        for (self.pieces[own.end..]) |*piece| switch (piece.kind) {
            .word, .space, .atomic => return piece.level,
            .forced_break, .block => return base,
            .open, .close, .word_break, .out_of_flow => {},
        };
        return base;
    }

    /// Whether `piece` is of characters alone that say how those behind them are ordered. "Remove all RLE, LRE, RLO, LRO, PDF, and BN characters" (UAX #9 X9): they stand nowhere, and a box that begins
    /// with one begins where its first letter is.
    fn isControl(self: *const Placing, piece: *const Piece) bool {
        if (piece.width != 0 or piece.len == 0) return false;
        const shown = box_tree.shownOf(self.ctx.tree, self.ctx.reader, piece.box).shown;
        const own = shown[@min(piece.from, shown.len)..@min(piece.from + piece.len, shown.len)];
        var at: usize = 0;
        while (at < own.len) switch (text_metrics.decoded(own, &at)) {
            0x202A...0x202E => {},
            else => return false,
        };
        return true;
    }

    /// Where the box of `piece` begins or ends, if that is an isolate.
    fn mark(self: *Placing, piece: *const Piece) Allocator.Error!void {
        if (self.isIsolate(piece)) try self.marks.append(self.scratch, .{ .next = self.leaves.items.len, .level = piece.level });
    }

    fn isIsolate(self: *const Placing, piece: *const Piece) bool {
        return switch (self.ctx.tree.get(piece.box).style.unicode_bidi) {
            .isolate, .isolate_override, .plaintext => true,
            .normal, .embed, .bidi_override => false,
        };
    }

    /// `around` has the inline boxes around `leaf` now, from the outside in; how many of them it had before.
    fn goesTo(self: *Placing, leaf: *const Leaf) Allocator.Error!usize {
        const tree = self.ctx.tree;
        const innermost = if (leaf.empty != box_tree.none) leaf.empty else tree.get(self.pieces[leaf.piece].box).parent;
        var depth: usize = 0;
        var at = innermost;
        while (tree.get(at).kind == .inline_box) : (at = tree.get(at).parent) depth += 1;
        const before = self.around.items.len;
        try self.around.resize(self.scratch, @max(before, depth));
        var common = @min(before, depth);
        var i = depth;
        at = innermost;
        while (i > 0) : (at = tree.get(at).parent) {
            i -= 1;
            if (i < before and self.around.items[i] == at) continue;
            common = @min(common, i);
            self.around.items[i] = at;
        }
        self.around.shrinkRetainingCapacity(depth);
        return common;
    }

    /// Goes through the leaves from the left one, which begins at `from`: each has its place, and the sides of the boxes around them.
    fn place(self: *Placing, at: usize, order: []const u32, from: f64) Allocator.Error!void {
        const tree = self.ctx.tree;
        const own = &self.lines[at];
        var x = from;
        self.found.clearRetainingCapacity();
        self.ranges.clearRetainingCapacity();
        self.around.clearRetainingCapacity();
        var shown: inline_layout.Shown = .{ .asked = own.start, .in_flow = self.in_flow };
        // The text that the last leaf was, in `found`, which the next one may go on.
        var text: ?usize = null;
        for (order) |logical| {
            const leaf = &self.leaves.items[logical];
            const common = try self.goesTo(leaf);
            while (self.ranges.items.len > common) try self.closeRange(at, &x);
            for (self.around.items[common..]) |box| try self.openRange(box, logical, &x);
            for (self.ranges.items) |*range| range.logical = @min(range.logical, logical);
            if (leaf.empty != box_tree.none) {
                text = null;
                continue;
            }
            const piece = &self.pieces[leaf.piece];
            piece.x = x;
            switch (piece.kind) {
                .word, .space => {
                    const turned = leaf.level & 1 == 1;
                    const marks = if (piece.rare.marks) self.edges else null;
                    const lost: [2]bool = if (marks) |edges| edges.lost(piece) else .{ false, false };
                    const run: box_tree.TextRun = .{ .ends = .{ .spreads = piece.rare.may_stretch, .halves_first = lost[0], .halves_last = lost[1] }, .han = if (marks) |edges| edges.hanOf(piece.box) else .unsaid, .first = piece.from, .last = piece.from + piece.len, .level = leaf.level, .spread = @floatCast(self.lines[at].spread) };
                    // The hyphen that the line ends with is behind the letters, on the side that they run to; it is no letter of the text.
                    const hyphen: f64 = if (own.hyphenated == leaf.piece) piece.hyphen else 0;
                    const letters = x + if (turned) hyphen else 0;
                    const last = if (text) |i| &self.found.items[i].span else null;
                    if (last != null and !piece.rare.tab and last.?.box == piece.box and last.?.run.level == leaf.level) {
                        last.?.x1 = x + piece.width - if (turned) 0 else hyphen;
                        if (marks != null) last.?.run.han = run.han;
                        if (run.first < last.?.run.first) last.?.run.ends.halves_first = run.ends.halves_first;
                        last.?.run.first = @min(last.?.run.first, run.first);
                        if (run.last > last.?.run.last) last.?.run.ends.spreads, last.?.run.ends.halves_last = .{ run.ends.spreads, run.ends.halves_last };
                        last.?.run.last = @max(last.?.run.last, run.last);
                        self.found.items[text.?].logical = @min(self.found.items[text.?].logical, 2 * logical);
                    } else {
                        text = self.found.items.len;
                        try self.found.append(self.scratch, .{ .logical = 2 * logical, .span = .{ .box = piece.box, .line = at, .x0 = letters, .x1 = letters + piece.width - hyphen, .run = run } });
                    }
                    // (A tab is one by itself: how wide it is nobody knows by its font.)
                    if (piece.rare.tab) text = null;
                    if (hyphen != 0) try self.found.append(self.scratch, .{ .logical = 2 * logical + 1, .span = .{
                        .box = piece.box,
                        .line = at,
                        .x0 = if (turned) x else x + piece.width - hyphen,
                        .x1 = if (turned) x + hyphen else x + piece.width,
                        .run = .{ .first = run.last, .last = run.last, .level = leaf.level },
                    } });
                    x += piece.width;
                },
                .atomic => {
                    inline_layout.placeAtomic(tree, own, piece);
                    x += piece.width;
                    text = null;
                },
                .forced_break => {
                    if (tree.get(piece.box).kind == .line_break) try self.found.append(self.scratch, .{ .logical = 2 * logical, .span = .{ .box = piece.box, .line = at, .x0 = x, .x1 = x } });
                    text = null;
                },
                .out_of_flow => {
                    try inline_layout.placePositioned(self.ctx, self.index, self.width, self.pieces, own, leaf.piece, &shown);
                    text = null;
                },
                .open, .close, .block, .word_break => invariant.fail(@src(), "what is no leaf has no place"),
            }
        }
        while (self.ranges.items.len > 0) try self.closeRange(at, &x);
    }

    /// The next part of inline box `box` begins at `x`: with its left side, if that is on the line and this is the leftmost one. (2.4.5.2 has the sides by the
    /// direction of the parent; Chrome, Firefox and Safari by the box's own.)
    fn openRange(self: *Placing, box: Index, logical: usize, x: *f64) Allocator.Error!void {
        const b = self.ctx.tree.get(box);
        const on_line = self.boxes.getPtr(box).?;
        on_line.opened += 1;
        const has_side = if (b.style.direction == .rtl) on_line.ends else on_line.begins;
        var x0 = x.*;
        if (on_line.opened == 1 and has_side) {
            x0 += b.margin[left];
            x.* = x0 + b.border()[left] + b.padding[left];
        }
        try self.ranges.append(self.scratch, .{ .box = box, .x0 = x0, .logical = logical });
    }

    /// The part of the innermost box that is open ends at `x`: with its right side, if that is on the line and it is the rightmost one.
    fn closeRange(self: *Placing, at: usize, x: *f64) Allocator.Error!void {
        const range = self.ranges.pop().?;
        const b = self.ctx.tree.get(range.box);
        const on_line = self.boxes.getPtr(range.box).?;
        on_line.closed += 1;
        const has_side = if (b.style.direction == .rtl) on_line.begins else on_line.ends;
        var x1 = x.*;
        if (on_line.closed == on_line.ranges and has_side) {
            x1 += b.padding[right] + b.border()[right];
            x.* = x1 + b.margin[right];
        }
        try self.found.append(self.scratch, .{ .logical = 2 * range.logical, .span = .{ .box = range.box, .line = at, .x0 = range.x0, .x1 = x1 } });
    }
};
