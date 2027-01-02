//! Inline layout: line boxes in an inline formatting context (CSS 2 9.4.2,
//! 10.8; CSS Inline 3 2, 5.1; CSS Text 3 4.1, 5, 6.1, 8.1).
//!
//! The context's inline-level content is flattened into pieces - words,
//! spaces, the start and end edges of inline boxes, atomic inlines and
//! forced breaks - after white-space processing (CSS Text 3 4.1.1: a
//! collapsible space following another, or starting a line, is removed;
//! one ending a line hangs and is not measured, and a preserved one hangs where
//! the line is wrapped behind it, and else as far as the line has no room for it:
//! `Breaker.hang`). Lines are filled greedily
//! and broken at the last soft wrap opportunity (CSS Text 3 5: after a
//! space, around an atomic inline, at a `<wbr>`, and where line_breaks has one
//! between two characters - after a soft hyphen if there is room for the
//! hyphen; nowhere but at a `<wbr>` under text-wrap-mode: nowrap); a piece that
//! fits on no line overflows it, or breaks under overflow-wrap.
//!
//! The pieces are in the order of the text. A line stands in that order from its
//! left end, unless its context has letters or boxes that run from right to left:
//! line_order.zig puts those lines in the order that they are seen in.
//!
//! Each line's height is CSS 2 10.8.1's: the strut of the block container
//! and each inline box on the line contribute their font's ascent and
//! descent plus half the leading of their line-height above and below the
//! baseline, an atomic inline its margin box around its own baseline (the
//! last line's, or its bottom margin edge with none: CSS 2 10.8.1
//! inline-block). In the two quirks modes there is no strut (`countQuirky`).
//! Where vertical-align puts a box, `alignOf` says. Text is measured by
//! text_metrics (T1).

const std = @import("std");
const builtin = @import("builtin");
const sorting = @import("sorting");
const dropping = @import("dropping");
const invariant = @import("invariant");
const hot = invariant.hot;
const platform = @import("platform");
const bidi = @import("glyphs").bidi;
const box_tree = @import("box_tree.zig");
const block = @import("block.zig");
const line_order = @import("line_order.zig");
const line_breaks = @import("line_breaks.zig");
const unspaced = @import("unspaced.zig");
const segment_breaks = @import("segment_breaks.zig");
const justified = @import("justified.zig");
const ruby = @import("ruby.zig");
const columns = @import("columns.zig");
const first_line = @import("first_line.zig");
const scratch_arena = @import("scratch_arena.zig");
const style_mod = @import("style.zig");
const joining = @import("glyphs").joining;
const trims = @import("trims.zig");
const text_metrics = @import("text_metrics.zig");
const machine_fonts = @import("machine_fonts.zig");

const Box = box_tree.Box;
const Index = box_tree.Index;
const Tree = box_tree.Tree;
const Font = text_metrics.Font;
const LayoutStyle = platform.LayoutStyle;
const Reader = @import("source.zig").Reader;
const Allocator = std.mem.Allocator;

const top = style_mod.top;
const right = style_mod.right;
const bottom = style_mod.bottom;
const left = style_mod.left;

/// `block`: an in-flow block-level box in an inline box, which has a line of its
/// own (CSS 2 9.2.1.1). `word_break`: a `<wbr>`, between its two edges.
pub const PieceKind = enum(u8) { word, space, open, close, atomic, forced_break, out_of_flow, block, word_break };

pub const Piece = struct {
    kind: PieceKind,
    box: Index,
    width: f64 = 0,
    /// A space that collapses at a line's start and hangs at its end.
    collapsible: bool = false,
    /// A soft wrap opportunity after this piece.
    break_after: bool = false,
    /// A preserved space that hangs at a line's end (`white-space: pre-wrap`,
    /// `Breaker.hang`).
    hangs: bool = false,
    rare: Rare = .{},
    /// In how many inline boxes the line would end behind it that say `wrap-inside: avoid`: "breaks in an outer one are used before those in an inner one".
    avoided: u8 = 0,
    /// How wide the hyphen is that is seen behind this word where a line ends at it:
    /// it ends with a soft one (CSS Text 3 5.3). The line has to have room for that.
    ///
    /// Less than nothing: what `text-autospace` puts between its last letter and the one behind it, which is not there where a line ends between the two (CSS Text 4 8.4).
    ///
    /// Of the start of a box that has its edges on each line (LayoutStyle.frames_each_piece): how wide the one at its end is, for which a line that ends in the box has to have room; of its end that
    /// much less than nothing (`Breaker.breakTo`).
    hyphen: f32 = 0,
    /// So much less wide it is for the small text of a ruby: that goes over it from what is behind it, or it is that ruby's column, and what is behind it stands under it (ruby.zig `Over`). Not where a
    /// line ends with it.
    gives: f32 = 0,
    /// Its level, and whether it has the paragraph's where it ends a line: in a
    /// formatting context whose lines are put in order (line_order.zig `resolve`).
    level: bidi.Level = 0,
    trails: bool = false,
    /// Which bytes of what its box's text shows a word, a space or a line break there is.
    from: u32 = 0,
    len: u32 = 0,
    /// Set by line building.
    x: f64 = 0,
    skipped: bool = false,
    /// A float piece already placed (line building may pass a piece twice).
    placed: bool = false,

    /// What few pieces are: a line asks each of its pieces for all of it at once.
    pub const Rare = packed struct(u8) {
        /// It is a tab, and as wide as it is to the next tab stop: `width` is right on a line that it is on.
        tab: bool = false,
        /// One of the "other space separators" (CSS Text 3 1.4.1), as the ideographic space: a line may end behind it as behind a letter. `hangs_always`: before a line break too, and where the text
        /// ends; `trims`: it is no more at the end of a line, the space mark of Ogham.
        separator: bool = false,
        hangs_always: bool = false,
        trims: bool = false,
        /// Behind it, where a line might end as well, is a place for more room (`Breaker.spreadOut`); or it got some behind its last letter (`Breaker.justify`).
        may_stretch: bool = false,
        /// A letter of a word that is too long for a line, or the last one of an
        /// element that the word goes on from: a line that has no better place
        /// breaks after it (`Collector.splitLongWords`, `Collector.goesOn`).
        splits: bool = false,
        /// Of a positioned box: white space stands before it in the same inline box, which collapsed (`Collector.collapsed_at`).
        behind_space: bool = false,
        /// It has a mark of Chinese or Japanese with an empty half (trims.zig; `Collector.edges`).
        marks: bool = false,
    };
};

/// How much wider than its room what stands on a line may be: a 64th of a px, so
/// that a box as wide as its letters holds them - "aaaaa" is 60.01 px in 20 px
/// Courier New, `width: 5ch` 60.01 as well, and `width: 60px` holds it in every
/// browser. (Blink's LineBreaker::AvailableWidthToFit adds one unit of its
/// lengths; Gecko's lengths are 60ths, to which it rounds.)
const grain = 1.0 / 64.0;

pub const Lines = struct {
    height: f64 = 0,
    /// The first line's, or the last one's (block.Available.baseline).
    baseline: ?f64 = null,
    /// A line box that is not zero-height (9.4.2): text, an atomic inline,
    /// a forced break, or an inline box with margins, borders or padding at its
    /// start or end.
    has_lines: bool = false,
    /// Where the last of those ends.
    lines_end: f64 = 0,
    /// The blocks in its inline boxes, and the lines around them, as the blocks
    /// of a box; null where there is none.
    flow: ?block.FlowResult = null,
};

/// What the texts of a block have been read for: a flex container asks its items how wide they want to be before their lines are made, and so does a table its cells; and where something in one changed
/// its lines are made first and it is asked then. Both are made of the same pieces where nothing but texts, line breaks and inline boxes is in it (`Collector.holds`). They are kept here from the one
/// to the other, within a pass, in which no text changes (GitHub #2287).
pub const Readings = struct {
    /// Those of each block.
    of: std.AutoHashMapUnmanaged(Index, Reading) = .empty,
    /// Where the pieces are.
    memory: ?scratch_arena.Arena = null,
    bytes: usize = 0,

    /// How much is kept of all: when more comes, what was there goes. (A long text alone may be more. A page of 40,000 words has 2 MB.)
    pub const most = 4 * 1024 * 1024;

    /// What there is of nearly every piece before its line is made: a third of the memory.
    const Short = struct {
        width: f64,
        box: Index,
        from: u32,
        len: u32,
        kind: PieceKind,
        rare: Piece.Rare,
        ends: packed struct(u8) { collapsible: bool, break_after: bool, hangs: bool, _: u5 = 0 },

        fn of(piece: *const Piece) ?Short {
            if (piece.hyphen != 0 or piece.x != 0 or piece.gives != 0 or piece.avoided != 0) return null;
            return .{ .width = piece.width, .box = piece.box, .from = piece.from, .len = piece.len, .kind = piece.kind, .rare = piece.rare, .ends = .{ .collapsible = piece.collapsible, .break_after = piece.break_after, .hangs = piece.hangs } };
        }
    };

    const Reading = struct {
        pieces: []const Short,
        has_tabs: bool,
        may_split: bool,
        turns: bool,
        has_frames: bool,
        mixes_fonts: bool,

        fn list(self: *const Reading, allocator: Allocator) Allocator.Error!std.ArrayList(Piece) {
            var out = try scratch_arena.list(Piece, allocator, self.pieces.len);
            for (self.pieces) |*own| out.appendAssumeCapacity(.{ .kind = own.kind, .box = own.box, .width = own.width, .collapsible = own.ends.collapsible, .break_after = own.ends.break_after, .hangs = own.ends.hangs, .rare = own.rare, .from = own.from, .len = own.len });
            return out;
        }
    };

    pub fn deinit(self: *Readings, allocator: Allocator) void {
        self.of.deinit(allocator);
        if (self.memory) |*memory| memory.deinit();
        self.* = .{};
    }

    /// The pass ends, or another begins: nothing is known of its texts. It keeps `limit` bytes of memory at the most.
    pub fn forget(self: *Readings, allocator: Allocator, limit: usize) void {
        if (self.memory == null) return;
        if (self.of.capacity() * @sizeOf(Reading) > limit) self.of.clearAndFree(allocator) else dropping.all(&self.of);
        if (self.memory) |*memory| _ = memory.reset(.{ .retain_with_limit = limit });
        self.bytes = 0;
    }

    /// The pieces of block `index` are kept, if no word of it has a hyphen or room behind it that is only seen where a line ends, or does not.
    pub noinline fn keep(self: *Readings, allocator: Allocator, index: Index, collector: *const Collector) Allocator.Error!void {
        // (Nor if a mark of it is less wide at the edge of a line: trims.zig.)
        if (collector.edges.any()) return;
        const pieces = collector.pieces.items;
        const size = pieces.len * @sizeOf(Short);
        if (self.bytes != 0 and self.bytes + size > most) self.forget(allocator, most);
        if (self.memory == null) self.memory = .init(allocator);
        const memory = self.memory.?.allocator();
        const kept = (try scratch_arena.list(Short, memory, pieces.len)).allocatedSlice();
        for (pieces, kept) |*piece, *own| own.* = Short.of(piece) orelse return memory.free(kept);
        self.bytes += size;
        try self.of.put(allocator, index, .{ .pieces = kept, .has_tabs = collector.has_tabs, .may_split = collector.may_split, .turns = collector.turns, .has_frames = collector.has_frames, .mixes_fonts = collector.mixes_fonts });
    }
};

pub const Collector = struct {
    ctx: *block.Context,
    /// The formatting context's scratch arena (block.Scratch): the pieces,
    /// and a text-transformed copy while it is segmented.
    allocator: Allocator,
    pieces: std.ArrayList(Piece) = .empty,
    /// One of them is a tab, or a space of another width than U+0020 (`spansOf`).
    has_tabs: bool = false,
    /// The last piece emitted was a collapsible space (or nothing yet):
    /// the next collapsible space is removed (CSS Text 3 4.1.1 phase I).
    after_space: bool = true,
    /// In how many boxes with `wrap-inside: avoid` the next piece is, and the fewest since the last one.
    avoided: struct { now: u8 = 0, least: u8 = 0 } = .{},
    available: block.Available,
    container_width: f64,
    /// What is there. `texts`: nothing but these, line breaks and inline boxes, and nothing that is of the container's width: what was read for their lines says how wide they are, and the other way
    /// (`Readings`). `block`: there is a piece of that kind.
    holds: enum(u8) { texts, others, block } = .texts,
    /// The words of a line may stand apart (LayoutStyle.spreads).
    spreads: bool = false,
    /// Some word may be broken anywhere, where no line has room for it
    /// (`splitLongWords`).
    may_split: bool = false,
    /// The last word, space or atomic inline that what comes next may be on a
    /// line with, and the nearest box around both (`meets`).
    last: ?usize = null,
    around: Index = box_tree.none,
    /// The last letter, or space, that text which comes next may be a pair with, and its piece (`joins`).
    letter: ?LastLetter = null,
    /// It may be one for the marks of Chinese and Japanese alone, whose empty halves the margins and paddings of an element are not between (Chrome 160): see `lastOf`.
    letter_is_apart: bool = false,
    /// The marks at the ends of the pieces that lose their empty half by where their line begins and ends.
    edges: *const trims.Edges = &trims.no_edges,
    /// The last piece is the column of a ruby, but for edges, and so far its small text may go over the text that comes next.
    over: ?struct { piece: usize, of: *const ruby.Over } = null,
    /// How far the small text of the atomic inline that is laid out next, or was laid out last, goes beyond what it is over (`asksBeyond`). (Not here: this is on the stack, once for each box around.)
    beyond: ?*const ruby.Over = null,
    /// The last piece whose last letter stands closer to the space behind it than its advance says, and by how much (`endsLine`).
    beside_space: ?struct { piece: usize, by: f64 } = null,
    /// What is before the text that comes next, for where a line may end: the
    /// texts of a line are one, through the elements that they are in (CSS
    /// Text 3 5.5: "inline box boundaries do not introduce a ... soft wrap
    /// opportunity").
    place: line_breaks.Before = .{},
    /// How many pieces there were when white space collapsed last: it stands right before the next one if there are no more.
    collapsed_at: usize = std.math.maxInt(usize),
    /// The words of the text, from the first one on that is of a script without spaces between them; in the scratch, for a collector is on the stack once for each box in another.
    words: ?*unspaced.Words = null,
    /// The last character that was shown before the text which comes next (segment_breaks.zig `lastOf`); null where a box or a line's end was.
    before: ?u21 = null,
    /// White space that begins the text which comes next is none: it goes on from the end of a source line that is none (`isNoSpace`).
    skips: bool = false,
    /// The text that `asksOfEnd` read ahead, and what is in it: the document's own bytes (LayoutSource.text), so they are there for its turn.
    ahead: Index = box_tree.none,
    ahead_text: []const u8 = "",
    /// How wide the hyphen is of the soft one that `place` ends with (`softHyphen`).
    hyphen: f32 = 0,
    /// A letter runs from right to left here, or a box: what is on a line may be in
    /// another order than the text.
    turns: bool = false,
    /// `line_order.resolve`'s.
    paragraphs: std.ArrayList(line_order.Paragraph) = .empty,
    /// An inline box with an edge has it on each of its lines.
    has_frames: bool = false,
    /// Some text has fonts of the page's own, or letters that only the machine has, and says nothing of how high its lines are: they are as high as each font that is on them has them.
    mixes_fonts: bool = false,

    fn emit(self: *Collector, piece: Piece) Allocator.Error!void {
        if (self.beside_space != null and (piece.kind == .forced_break or piece.kind == .block)) self.endsLine();
        try self.append(piece);
        switch (piece.kind) {
            .word, .space => {},
            .open, .close => invariant.fail(@src(), "the edge of an inline box is `emitEdge`'s"),
            .atomic, .out_of_flow, .word_break => {
                if (piece.kind == .out_of_flow) self.letter_is_apart = true else self.letter = null;
                if (piece.kind == .atomic) self.before = null;
                if (piece.kind != .out_of_flow) self.over = null;
            },
            .forced_break, .block => {
                self.before = null;
                self.last = null;
                self.letter = null;
                self.over = null;
                self.place = .{};
            },
        }
    }

    /// Inline box `child` begins or ends here, where it has `edge`: its margin, its border and its padding.
    fn emitEdge(self: *Collector, kind: PieceKind, child: Index, edge: [3]f64) Allocator.Error!void {
        try self.pieces.append(self.allocator, .{ .kind = kind, .box = child, .width = edge[0] + edge[1] + edge[2] });
        // "Text shaping must be broken at inline box boundaries when any of the following are true for any box whose boundary separates the two
        // typographic character units" (CSS Text 3 7.3): one of the three is not zero, `vertical-align` is not its initial value, or it is the
        // boundary of a bidi isolate. Chrome 160 and Safari 27.3's WebKit do so, and Firefox 162 but for `plaintext`.
        const style = self.ctx.tree.get(child).style;
        const apart = switch (style.unicode_bidi) {
            .isolate, .isolate_override, .plaintext => true,
            .normal, .embed, .bidi_override => style.vertical_align.kind != .baseline or style.vertical_align.baseline != .auto,
        };
        if (apart or edge[0] != 0 or edge[1] != 0 or edge[2] != 0) self.letter_is_apart = true;
        if (style.frames_each_piece) self.keepsEdges(kind, style);
    }

    /// The last piece is an edge of a box that has both on each of its lines. (`x`: how wide the two are, for `widthsOf`.)
    noinline fn keepsEdges(self: *Collector, kind: PieceKind, style: *const LayoutStyle) void {
        const margins = style_mod.margins(style, self.container_width);
        const paddings = style_mod.paddings(style, self.container_width);
        var edges: [2]f64 = undefined;
        for (&edges, [2]usize{ startOf(style), endOf(style) }) |*edge, side| edge.* = (margins[side] orelse 0) + style.border[side] + paddings[side];
        const piece = &self.pieces.items[self.pieces.items.len - 1];
        piece.hyphen = @floatCast(if (kind == .open) edges[1] else -edges[1]);
        piece.x = edges[0] + edges[1];
        self.has_frames = self.has_frames or edges[0] != 0 or edges[1] != 0;
    }

    /// The last piece is a word, a space or an atomic inline of box `parent`.
    fn stands(self: *Collector, parent: Index) void {
        self.last = self.pieces.items.len - 1;
        self.around = parent;
    }

    /// A word or, if `atomic`, an atomic inline comes next, before which a line
    /// may end. It ends there where "the white-space property on the nearest
    /// common ancestor" of what is on both sides has it wrap (CSS Text 3 5.5);
    /// behind a space, where the space's own style has it.
    fn meets(self: *Collector, atomic: bool) void {
        const before = &self.pieces.items[self.last orelse return];
        if (!atomic and before.kind == .space and !before.rare.separator) return;
        if (self.ctx.tree.get(self.around).style.text_wrap_mode != .wrap) return;
        before.break_after = true;
        before.avoided = @min(before.avoided, self.avoided.least);
    }

    /// `<wbr>`, "expected to override the 'white-space' property and always provide a line-breaking opportunity" (HTML 15.3.4), whatever is around it
    /// says, as Chrome has it (Firefox ends no line there that does not wrap). It is on the line as a letter of no width is, so that a block with
    /// nothing else in it has one.
    fn breaksWord(self: *Collector, child: Index) Allocator.Error!void {
        try self.emit(.{ .kind = .word_break, .box = child, .break_after = true });
        // (It ends there, and not behind the word before it: an edge may be between the two.)
        self.last = null;
        self.place = .word_break;
    }

    /// A word goes on from the last piece, in the text of another element. Where no line has room for it, one may end between the two, by the nearest
    /// box around both (`meets`), if the text before lets its words be taken apart. (CSS Text 3 5.5 leaves open whose `overflow-wrap` that is: it is
    /// that of the text before in Blink.)
    fn goesOn(self: *Collector) void {
        const before = &self.pieces.items[self.last orelse return];
        const tree = self.ctx.tree;
        if (before.kind != .word or tree.get(before.box).style.overflow_wrap == .normal or tree.get(self.around).style.text_wrap_mode != .wrap) return;
        before.rare.splits = true;
        self.may_split = true;
    }

    /// Inline box `child` of box `parent` ends.
    fn leaves(self: *Collector, child: Index, parent: Index) void {
        if (self.around == child) self.around = parent;
    }

    fn collect(self: *Collector, parent: Index) Allocator.Error!void {
        var it = self.ctx.tree.children(parent);
        var inside: block.Available = undefined;
        while (it.next()) |child| switch (try self.meet(child, &inside)) {
            .passed => {},
            .inline_box => {
                try self.collect(child);
                try self.close(child, parent);
            },
            .atomic_inline, .float => |what| {
                if (self.ctx.tree.has_rubies and what == .atomic_inline) try self.asksBeyond(child);
                _ = try block.layoutBlockLevel(self.ctx, child, inside, .shrink);
                if (what == .atomic_inline) try self.stand(child, parent);
            },
        };
    }

    fn outOfFlow(self: *const Collector, child: Index) Piece {
        return .{ .kind = .out_of_flow, .box = child, .rare = .{ .behind_space = self.collapsed_at == self.pieces.items.len } };
    }

    /// Inline-level `child` comes next: its pieces, but for what is in an inline box
    /// and what an atomic inline's or a float's layout, in `inside`, says. (A float
    /// is laid out here, which has it in its cache when `Breaker` has a place for it.
    /// Functions of their own, as `close` and `stand` are, for `collect` is on the
    /// stack once for each box around: block.Midway.)
    noinline fn meet(self: *Collector, child: Index, inside: *block.Available) Allocator.Error!enum { passed, inline_box, atomic_inline, float } {
        const tree = self.ctx.tree;
        const c = tree.get(child);
        self.begin(child);
        if (c.out_of_flow != .no) {
            if (c.out_of_flow == .legend) return .passed;
            try self.emit(self.outOfFlow(child));
            if (!c.out_of_flow.isFloat()) return .passed;
            inside.* = self.available;
            inside.width = self.container_width;
            inside.floats = null;
            inside.clamp = null;
            inside.trims = .{};
            self.holdsMore();
            return .float;
        }
        switch (c.kind) {
            .text => try self.text(child),
            .line_break => {
                if (tree.has_rubies and ruby.hasLineBreak(tree, child)) return .passed;
                try self.emit(.{ .kind = .forced_break, .box = child });
                self.after_space = true;
            },
            .inline_box => {
                try self.beginBox(child);
                const border = c.border();
                const side = startOf(c.style);
                try self.emitEdge(.open, child, .{ c.margin[side], border[side], c.padding[side] });
                if (c.style.avoids_wrap or c.style.trims_before or c.style.trims_inside) self.begins(child);
                if (c.html_role == .word_break) try self.breaksWord(child);
                return .inline_box;
            },
            // Laid out where the lines before it end (`Breaker`).
            .block, .anonymous_block => {
                try self.emit(.{ .kind = .block, .box = child });
                self.holds = .block;
                self.after_space = true;
            },
            .atomic_inline => {
                self.holdsMore();
                inside.* = .{ .width = self.container_width, .height = self.available.height, .quirk_height = self.available.quirk_height };
                return .atomic_inline;
            },
        }
        return .passed;
    }

    /// `child` is on the lines from now on. Inline flow content takes its place and fragments from this layout alone: what an earlier one gave it goes (a box on no line has none, at 0, 0).
    fn begin(self: *Collector, child: Index) void {
        const tree = self.ctx.tree;
        const c = tree.get(child);
        tree.showAll(child);
        if (c.out_of_flow != .no) return;
        switch (c.kind) {
            .text, .line_break, .inline_box => {
                tree.fragment_garbage += c.fragment_count;
                c.fragment_count = 0;
                c.x = 0;
                c.y = 0;
                c.width = 0;
                c.height = 0;
                // (An inline box sets its sides: `beginBox`.)
                c.margin = @splat(0);
                c.padding = @splat(0);
                c.baseline = std.math.nan(f64);
                c.flags.overflow_valid = false;
                if (c.flags.block_line) tree.dropLineArea(self.ctx.allocator, child);
            },
            else => {},
        }
    }

    /// Something is there whose pieces are others for how wide it is than for its lines.
    fn holdsMore(self: *Collector) void {
        if (self.holds == .texts) self.holds = .others;
    }

    /// Whether the edges of an inline box of `style` are the same for both, and the white space beside them.
    fn isSameInBoth(style: *const LayoutStyle) bool {
        return !(style_mod.hasPercentSides(style) or style.avoids_wrap or style.trims_before or style.trims_inside or style.trims_behind);
    }

    /// The sides of inline box `child`, and how far it is moved.
    fn beginBox(self: *Collector, child: Index) Allocator.Error!void {
        const tree = self.ctx.tree;
        const c = tree.get(child);
        const margins = style_mod.margins(c.style, self.container_width);
        c.padding = style_mod.paddings(c.style, self.container_width);
        c.margin = .{ 0, margins[right] orelse 0, 0, margins[left] orelse 0 };
        if (c.style.position == .relative) {
            if (tree.items.items.len != 0) block.readsHeight(self.ctx, child);
            try tree.setOffset(self.ctx.allocator, child, block.relativeOffset(tree, child, self.container_width, self.available.height));
        }
        if (!self.turns) self.turns = line_order.turns(c.style);
        if (!isSameInBoth(c.style)) self.holdsMore();
    }

    /// The boxes in `parent` as `collect` leaves them, whose pieces are known.
    fn beginAll(self: *Collector, parent: Index) Allocator.Error!void {
        const tree = self.ctx.tree;
        var it = tree.children(parent);
        while (it.next()) |child| {
            self.begin(child);
            const c = tree.get(child);
            if (c.kind != .inline_box or c.out_of_flow != .no) continue;
            try self.beginBox(child);
            try self.beginAll(child);
        }
    }

    /// The pieces of `index` that were read for how wide it is, if they are those of its lines; else there is room for a short paragraph's at once: an arena's list that grows is an allocation
    /// and a copy each time it doubles. (Not in `layout`, whose frame is on the stack once for each inline-block in another.)
    noinline fn takesReading(self: *Collector, index: Index) Allocator.Error!void {
        const readings = &self.ctx.scratch.readings;
        const it = (if (readings.bytes == 0 or self.spreads or self.ctx.lines_of_text != null) null else readings.of.getPtr(index)) orelse {
            self.pieces = try scratch_arena.list(Piece, self.allocator, 48);
            return;
        };
        if (builtin.mode == .debug) try self.isAsRead(index, it, false);
        try self.beginAll(index);
        self.pieces = try it.list(self.allocator);
        self.has_tabs = it.has_tabs;
        self.may_split = it.may_split;
        self.turns = self.turns or it.turns;
        self.has_frames = it.has_frames;
        self.mixes_fonts = it.mixes_fonts;
    }

    /// In a Debug build the texts are read again, and are to be as they were.
    fn isAsRead(self: *const Collector, index: Index, it: *const Readings.Reading, for_widths: bool) Allocator.Error!void {
        var again = self.*;
        const texts = self.ctx.scratch.texts;
        try if (for_widths) flatten(&again, index) else again.collect(index);
        if (again.beside_space != null) again.endsLine();
        self.ctx.scratch.texts = texts;
        const same = again.pieces.items.len == it.pieces.len and again.has_tabs == it.has_tabs and again.may_split == it.may_split and again.has_frames == it.has_frames and again.mixes_fonts == it.mixes_fonts and again.holds == .texts and
            for (again.pieces.items, (try it.list(self.allocator)).items) |*own, *was| (if (!std.meta.eql(own.*, was.*)) break false) else true;
        if (!same) std.debug.panic("html_layout: the texts of box {d} are read otherwise for its lines than for how wide it is", .{index});
    }

    /// What is in inline box `child` of box `parent` was met.
    noinline fn close(self: *Collector, child: Index, parent: Index) Allocator.Error!void {
        const c = self.ctx.tree.get(child);
        const side = endOf(c.style);
        if (c.style.avoids_wrap or c.style.trims_inside) self.ends(child);
        try self.emitEdge(.close, child, .{ c.margin[side], c.border()[side], c.padding[side] });
        if (c.style.trims_behind) self.after_space = true;
        self.leaves(child, parent);
    }

    /// Atomic inline `child` is laid out next: how far the small text of a ruby goes beyond it is asked before that. What is in it may be measured for the answer, and is to be laid out again then
    /// (`flex.layOutAfter`).
    noinline fn asksBeyond(self: *Collector, child: Index) Allocator.Error!void {
        self.beyond = null;
        const own = (try ruby.Over.of(self.ctx, child)) orelse return;
        const beyond = try self.allocator.create(ruby.Over);
        beyond.* = own;
        self.beyond = beyond;
    }

    /// Atomic inline `child` of box `parent` was laid out.
    noinline fn stand(self: *Collector, child: Index, parent: Index) Allocator.Error!void {
        const a = self.ctx.tree.get(child);
        if (self.takesAtomic(child)) self.meets(true);
        try self.emit(.{ .kind = .atomic, .box = child, .width = a.width + a.margin[left] + a.margin[right] });
        self.stands(parent);
        // "To ensure consistent alignment of all the impacted lines, collapsible white space between a sunken initial and subsequent content on its originating line is collapsed away" (CSS Inline 3
        // 7.8.1). (Chrome 160 and Safari 27.3 do it beside a raised one too: in "A bc" there is no space between the two words then.)
        self.after_space = if (self.ctx.tree.initials.count() == 0) false else if (self.ctx.tree.initials.getPtr(child)) |initial| initial.is_sunken else false;
        if (self.ctx.tree.has_rubies) self.goesOver();
    }

    /// The last piece is an atomic inline: if it is the column of a ruby, its small text may be over the text beside it, so far as `beyond` says.
    noinline fn goesOver(self: *Collector) void {
        self.over = null;
        const own = self.beyond orelse return;
        const at = self.pieces.items.len - 1;
        if (own.behind > 0) self.over = .{ .piece = at, .of = own };
        var i = at;
        while (i != 0) {
            i -= 1;
            switch (self.pieces.items[i].kind) {
                .open, .close => continue,
                .word, .space => {},
                else => return,
            }
            const by = self.leftOf(self.roomFor(own.before, i, own.spaces, own.size, .before), i);
            self.pieces.items[i].width -= by;
            self.pieces.items[i].gives = @floatCast(by);
            return;
        }
    }

    /// What there is left of `by` where the text that ends with piece `last` stands behind another ruby, whose small text goes over it too: the two never go over one another (WPT css/css-ruby/
    /// ruby-overhang-no-overlap.html; all three browsers).
    fn leftOf(self: *const Collector, by: f64, last: usize) f64 {
        var between: f64 = 0;
        var i = last + 1;
        while (i != 0) {
            i -= 1;
            const piece = &self.pieces.items[i];
            switch (piece.kind) {
                .atomic => return @min(by, @max(0, between - piece.gives)),
                .open, .close, .word, .space => between += piece.width,
                else => return by,
            }
        }
        return by;
    }

    /// The text has come that is behind the ruby of `over`: its pieces begin with number `from`.
    noinline fn comesUnder(self: *Collector, from: usize) void {
        const over = self.over.?;
        if (from == self.pieces.items.len) return;
        self.over = null;
        const by = self.roomFor(over.of.behind, from, over.of.spaces, over.of.size, .behind);
        const piece = &self.pieces.items[over.piece];
        piece.width -= by;
        // (Where the widths of what is in the block are asked for: its least one.)
        piece.x -= by;
        piece.gives = @floatCast(by);
    }

    /// How much of `wanted` there is in the pieces of one text beside a ruby, from number `first` on away from it, for its small text to go over: in letters no larger than `size`, or in spaces alone,
    /// and in the empty half of a bracket.
    fn roomFor(self: *Collector, wanted: f64, first: usize, only_spaces: bool, size: f64, side: enum { before, behind }) f64 {
        const tree = self.ctx.tree;
        const index = self.pieces.items[first].box;
        const style = tree.get(index).style;
        if (!(wanted > 0) or style.font_size > size) return 0;
        const font = tree.fontOf(index);
        const all = box_tree.shownForLines(tree, self.ctx.reader, index).shown;
        var room: f64 = 0;
        var i = first;
        while (room < wanted) {
            const piece = &self.pieces.items[i];
            if (piece.box != index or piece.kind != .word and piece.kind != .space) break;
            if (!only_spaces or piece.kind == .space) room += piece.width else {
                const shown = all[piece.from..][0..piece.len];
                var at: usize = if (side == .before) shown.len else 0;
                while (at != if (side == .before) 0 else shown.len) {
                    var from = at;
                    if (side == .before) {
                        from -= 1;
                        while (from != 0 and shown[from] & 0xC0 == 0x80) from -= 1;
                        at = from;
                    }
                    var end = from;
                    const letter = text_metrics.decoded(shown, &end);
                    if (side == .behind) at = end;
                    const wide = font.width(shown[from..end]);
                    if (letter == 0xA0) {
                        room += wide;
                        continue;
                    }
                    const empty = emptyPartOf(letter, side == .before);
                    if (empty == 0) return @min(wanted, room);
                    // (Of one that a feature of its font has halved nothing is left that is empty: what has ink is as wide as it was.)
                    const whole = font.width("\u{6C34}");
                    return @min(wanted, room + @max(0, wide - (1 - empty) * whole));
                }
            }
            if (side == .before and i == 0 or side == .behind and i + 1 == self.pieces.items.len) break;
            if (side == .before) i -= 1 else i += 1;
        }
        return @min(wanted, room);
    }

    /// Which part of a sign as wide as an ideograph is a space, at its end or at its beginning (CSS Ruby 1 5.1): half of a bracket or a stop, and a quarter of a dot in the middle.
    fn emptyPartOf(letter: u21, at_its_end: bool) f64 {
        return switch (letter) {
            0x3001, 0x3002, 0x3009, 0x300B, 0x300D, 0x300F, 0x3011, 0x3015, 0x3017, 0x3019, 0x301B, 0x301E, 0x301F, 0xFF09, 0xFF0C, 0xFF0E, 0xFF3D, 0xFF5D, 0xFF60 => if (at_its_end) 0.5 else 0,
            0x3008, 0x300A, 0x300C, 0x300E, 0x3010, 0x3014, 0x3016, 0x3018, 0x301A, 0x301D, 0xFF08, 0xFF3B, 0xFF5B, 0xFF5F => if (at_its_end) 0 else 0.5,
            0x30FB, 0xFF1A, 0xFF1B => 0.25,
            else => 0,
        };
    }

    /// Atomic inline `child` comes next: whether a line may end before it.
    fn takesAtomic(self: *Collector, child: Index) bool {
        const tree = self.ctx.tree;
        if (tree.has_turned) if (box_tree.Builder.combinedIn(tree, child)) |own| return self.takesCombined(own);
        if (tree.has_rubies) if (ruby.baseOf(tree, child)) |base| return self.takesBase(base);
        return self.place.takesObject();
    }

    /// A ruby comes next, whose text is in `base`: a line ends beside it as beside that text (CSS Ruby 1 3.4.1, of two bases: "controlled by normal line-breaking rules for the base
    /// text, exactly as if the ruby bases were adjacent inline boxes").
    noinline fn takesBase(self: *Collector, base: Index) bool {
        const tree = self.ctx.tree;
        var may: ?bool = null;
        var at = tree.following(base, base);
        while (at != box_tree.none) : (at = tree.following(at, base)) {
            const box = tree.get(at);
            const before = switch (box.kind) {
                .text => self.takesText(at) orelse continue,
                .atomic_inline => self.place.takesObject(),
                else => continue,
            };
            if (may == null) may = before;
        }
        return may orelse self.place.takesObject();
    }

    /// Text box `index`, which is one upright letter, comes next: before it and behind it lines end as if it was not one (CSS Writing Modes 4 9.1.2: "For line
    /// breaking before and after the composition, it is treated as a regular inline with its actual contents").
    noinline fn takesCombined(self: *Collector, index: Index) bool {
        // (Spaces alone are seen as a square with nothing in it.)
        return self.takesText(index) orelse self.place.takesObject();
    }

    /// The text of box `index` comes next: whether a line may end before its first letter; null where it has none.
    fn takesText(self: *Collector, index: Index) ?bool {
        const data = std.mem.trim(u8, box_tree.shownOf(self.ctx.tree, self.ctx.reader, index).shown, " \t\n\r\x0c");
        const rules = rulesOf(self.ctx.tree.get(index).style);
        var may: ?bool = null;
        var i: usize = 0;
        while (i < data.len) {
            const cp = text_metrics.decoded(data, &i);
            const before = self.place.takes(rules, cp, data[i..]);
            if (may == null) may = before;
        }
        return may;
    }

    /// A letter that text which comes next may be a pair with, and its piece. `is_joined`: to the one before it (Arabic). `is_spaced`: its text has room between letters and ideographs.
    const LastLetter = struct { cp: u21, is_joined: bool = false, is_spaced: bool = true, closes: bool = false, piece: usize, face: *const text_metrics.Face, size: f64 };

    /// `letter`, where nothing is between it and the text that comes.
    fn lastOf(self: *const Collector) ?LastLetter {
        return if (self.letter_is_apart) null else self.letter;
    }

    /// One text while it is gone over.
    const Passage = struct {
        index: Index,
        font: Font,
        /// What the letters of the word that is begun come to, and the last one of all, which the next is a pair with.
        word: text_metrics.Reading = .{},
        /// Where that word begins.
        start: ?usize = null,
        /// The piece that the last letter before the word ends.
        ended: usize = 0,
        /// `ended` is a word or a space of this text.
        stands: bool = false,
        /// What is before the next letter: what `Collector.place` says, or a space or a letter or digit of ASCII, of which it was not told yet.
        behind: enum { told, space, alphanumeric } = .told,
        /// How wide a space is, once there was one.
        space: ?f64 = null,
        /// The letter before the text, in another element: there may be room between the two, in another font too (CSS Text 4 8.4). Only where both texts have it: Chrome 160. (The text goes by the
        /// innermost element around both.)
        first: ?LastLetter = null,
        /// It was asked in which language the text is, for its marks (`asksLanguage`).
        knows_language: bool = false,
        /// The word begins with a mark that loses its empty half for what is before it (`loses`).
        is_halved: bool = false,

        fn spaceWidth(self: *Passage) f64 {
            if (self.space == null) self.space = self.font.spaceWidth();
            return self.space.?;
        }
    };

    /// White-space processing, segmentation and the widths of one text box, all as its letters are read, once: most of a page's text is words of
    /// ASCII with a space behind each, and nothing asks what a line's end is in one (`Reading.addWord`).
    fn text(self: *Collector, index: Index) Allocator.Error!void {
        self.ctx.scratch.texts += 1;
        const begun = self.pieces.items.len;
        defer if (self.over != null) self.comesUnder(begun);
        // Read from the source (borrowed until its next read: nothing below
        // reads it again before the text is segmented).
        var read: text_metrics.Text = if (self.ahead == index) .same(self.ahead_text) else box_tree.shownForLines(self.ctx.tree, self.ctx.reader, index);
        const data = read.shown;
        const font = self.ctx.tree.fontOf(index);
        const face = font.face;
        const closes = if (self.letter) |last| last.closes else false;
        return if (font.trim != .space_all and (closes or trims.mayBeIn(data, face.base != null or face.page != null or self.place.cp >= 0x2E80)) or closes) self.textWithMarks(index, &read, &font, closes) else @call(.always_inline, textWith, .{ self, false, index, &read, &font, false });
    }

    noinline fn textWithMarks(self: *Collector, index: Index, read: *text_metrics.Text, font: *const Font, closes: bool) Allocator.Error!void {
        return self.textWith(true, index, read, font, closes);
    }

    /// `has_marks`: there may be marks in it whose empty halves matter (trims.zig `mayBeIn`), or one before it. A text without any, as nearly all are, asks nothing for them: this is there twice.
    fn textWith(self: *Collector, comptime has_marks: bool, index: Index, read: *text_metrics.Text, font: *const Font, closes: bool) Allocator.Error!void {
        const box = self.ctx.tree.get(index);
        const style = box.style;
        var data = read.shown;
        const face = font.face;
        const collapse = style.white_space_collapse == .collapse or style.white_space_collapse == .preserve_breaks;
        // (A line break in a ruby is as white space: CSS Ruby 1 2.2.)
        const keep_newlines = style.white_space_collapse != .collapse and !(self.ctx.tree.has_rubies and ruby.hasLineBreak(self.ctx.tree, index));
        const spaces_as_letters = style.white_space_collapse == .break_spaces;
        const wrap = style.text_wrap_mode == .wrap;
        const rules = rulesOf(style);
        // Between two letters or digits of ASCII a line ends in these alone.
        const whole = rules.words != .break_all and rules.strictness != .anywhere;
        if (wrap and style.overflow_wrap != .normal) self.may_split = true;
        if (style.fonts != null and style.line_height.kind == .normal) self.mixes_fonts = true;
        var it: Passage = .{ .index = index, .font = font.*, .word = .{ .autospace = font.autospace } };
        if (has_marks) it.word.trim, it.word.on = .{ font.trim, font.line() };
        // A text is shaped as one through the elements that it is in, as far as its font goes (Blink's InlineNode::ShapeText).
        if (self.lastOf()) |last| if (last.face == face and last.size == font.size) {
            it.word.before = last.cp;
            it.word.is_joined = last.is_joined;
            it.ended = last.piece;
        };
        if (self.lastOf()) |last| if (it.word.autospace.any()) {
            it.first = last;
        };
        if (has_marks) it.word.autospace.closes = closes;
        if (self.words) |words| words.begin();
        defer if (self.words) |words| words.finish(data.len);
        var i: usize = if (self.skips) self.skipped(data, 0) else 0;
        while (i < data.len) {
            const first = data[i];
            // A word begins behind a space, or goes on.
            if (whole and it.behind != .told and face.letters[first] != 0) {
                if (it.start == null) {
                    _ = self.joins(has_marks, &it, first, false);
                    it.start = i;
                }
                i = it.word.addWord(face, data, i);
                it.behind = .alphanumeric;
                continue;
            }
            if (first <= ' ') {
                const is_newline = first == '\n' or first == '\r';
                if (is_newline and keep_newlines) {
                    if (it.start != null) try self.wordEnds(&it, data, i, false, 0);
                    try self.emit(.{ .kind = .forced_break, .box = index, .from = @intCast(i), .len = 1 });
                    self.after_space = true;
                    it.word.before = 0;
                    it.stands = false;
                    it.behind = .told;
                    i += 1;
                    continue;
                }
                if (is_newline or first == ' ' or first == '\t' or first == 0x0c) {
                    // (Under `line-break: anywhere` a line may end before a space that takes up room too, CSS Text 3 5.2.)
                    if (it.start != null) try self.wordEnds(&it, data, i, wrap and rules.strictness == .anywhere and spaces_as_letters, 0);
                    if (!collapse) {
                        const tab = first == '\t';
                        if (tab) self.has_tabs = true;
                        if (!tab) _ = self.joins(has_marks, &it, ' ', false);
                        // Under break-spaces one takes up room as a letter does,
                        // with a break after it (CSS Text 3 3, `break-spaces`).
                        const width = it.spaceWidth();
                        if (spaces_as_letters) self.lineMayEndInWord(&it, style);
                        try self.append(.{ .kind = if (spaces_as_letters) .word else .space, .box = index, .width = if (tab) 8 * width else width, .rare = .{ .tab = tab }, .break_after = wrap, .hangs = wrap and !spaces_as_letters, .from = @intCast(i), .len = 1 });
                        self.stood(&it, if (tab) 0 else ' ');
                        self.after_space = false;
                    } else if (!self.after_space) {
                        // The end of a source line is in what collapses here, or may be: in another text, behind the last space of this one.
                        if (style.white_space_collapse == .collapse and (is_newline or i + 1 == data.len or data[i + 1] <= ' ') and self.asksOfEnd(index, data, i)) {
                            self.settle(&it, data[0..i]);
                            const is_none = isNoSpace(self.ctx.tree, self.ctx.reader, index, i, if (i == 0) self.before else segment_breaks.lastOf(data[0..i]));
                            // (That one read others, and this one has to be read again.)
                            read.* = box_tree.shownForLines(self.ctx.tree, self.ctx.reader, index);
                            data = read.shown;
                            if (is_none) {
                                i = self.skipped(data, i);
                                continue;
                            }
                        }
                        const by = self.joins(has_marks, &it, ' ', false);
                        if (by != 0) self.beside_space = .{ .piece = it.ended, .by = by };
                        try self.append(.{ .kind = .space, .box = index, .width = it.spaceWidth(), .collapsible = true, .break_after = wrap, .from = @intCast(i), .len = 1 });
                        self.stood(&it, ' ');
                        self.after_space = true;
                    } else {
                        self.collapsed_at = self.pieces.items.len;
                        if (wrap and !it.stands) if (self.last) |at| {
                            // It collapses into one that may be of another element, which wraps nothing: it "retains its soft wrap opportunity"
                            // (CSS Text 3 4.1.1).
                            const before = &self.pieces.items[at];
                            if (before.kind == .space) before.break_after = true;
                        };
                    }
                    it.behind = .space;
                    i += 1;
                    continue;
                }
            }
            var next = i;
            const cp = text_metrics.decoded(data, &next);
            if (cp == line_breaks.soft_hyphen) {
                self.softHyphen(&it, style, rules, data, i);
                i = next;
                continue;
            }
            if (!self.turns) self.turns = bidi.turns(cp);
            const matters = has_marks and trims.mayMatter(cp);
            if (matters and cp >= 0x3000 and !it.knows_language and trims.isOne(cp)) try self.asksLanguage(&it, cp);
            if (cp > 0xFF and !self.mixes_fonts and style.line_height.kind == .normal) self.mixes_fonts = machine_fonts.isAskedFor(face.base orelse face, cp);
            const space_before = it.behind == .space;
            self.settle(&it, data[0..i]);
            const goes_on = it.start == null and !space_before and self.place.parts(cp);
            const hyphen = self.hyphenBehind(&it);
            const last = self.place.cp;
            var may_end = self.place.takes(rules, cp, data[next..]);
            if (!may_end and (cp == 0x201C or cp == 0x2018)) may_end = self.opensInChinese(index, face, rules, last, cp);
            if (!may_end and unspaced.mayBe(cp)) may_end = try self.beginsWord(rules, cp, data, i, last);
            // CSS Text 3 4.1.2: "other space separators" at a line's end hang there, and what may stand before one is no line's end (UAX #14 LB21).
            if (cp >= 0x1680 and isOtherSeparator(cp)) {
                if (spaces_as_letters) {
                    // "Any preserved white space or other space separators always take up space", with "a soft wrap opportunity" behind each (3, `break-spaces`).
                    if (it.start != null) try self.wordEnds(&it, data, i, wrap and rules.strictness == .anywhere, 0) else if (may_end and !space_before) self.meets(false) else if (goes_on) self.goesOn();
                    self.lineMayEndInWord(&it, style);
                    _ = self.joins(has_marks, &it, cp, matters);
                    try self.append(.{ .kind = .word, .box = index, .width = font.width(data[i..next]), .break_after = wrap, .from = @intCast(i), .len = @intCast(next - i) });
                    self.stood(&it, cp);
                    self.after_space = false;
                    it.behind = .space;
                    i = next;
                    continue;
                }
                if (it.start != null) try self.wordEnds(&it, data, i, false, 0) else if (may_end and !space_before) self.meets(false) else if (goes_on) self.goesOn();
                _ = self.joins(has_marks, &it, cp, matters);
                self.has_tabs = true;
                try self.append(.{ .kind = .space, .box = index, .width = font.width(data[i..next]), .hangs = wrap or collapse, .rare = .{ .separator = true, .hangs_always = collapse, .trims = collapse and cp == 0x1680 }, .from = @intCast(i), .len = @intCast(next - i) });
                self.stood(&it, cp);
                self.after_space = false;
                i = next;
                continue;
            }
            if (it.start == null) {
                // (A space of this text says itself whether a line may end at it, and one of the others is told here.)
                // (So does the word that the end of a source line stands behind which is none: the two are as one that a line may end in.)
                if (it.stands and !space_before) {
                    const before = &self.pieces.items[it.ended];
                    if (may_end and wrap) before.break_after = true else if (goes_on) self.lineMayEndInWord(&it, style);
                    if (may_end and before.kind == .word) before.rare.may_stretch = self.spreads;
                } else if (may_end and !space_before) self.meets(false) else if (goes_on) self.goesOn();
                _ = self.joins(has_marks, &it, cp, matters);
                it.start = i;
            } else if (may_end and (wrap or self.spreads) and !read.isInside(i)) {
                try self.wordEnds(&it, data, i, wrap, hyphen);
                self.pieces.items[self.pieces.items.len - 1].rare.may_stretch = self.spreads;
                _ = self.joins(has_marks, &it, cp, matters);
                it.start = i;
            }
            it.word.addKnown(has_marks, face, cp, matters);
            if (whole and face.letters[first] != 0) it.behind = .alphanumeric;
            i = next;
        }
        if (it.start != null) try self.wordEnds(&it, data, data.len, false, self.hyphenBehind(&it));
        if (segment_breaks.lastOf(data)) |cp| self.before = cp;
        self.settle(&it, data);
        if (it.word.before != 0) {
            self.letter = .{ .cp = it.word.before, .is_joined = it.word.is_joined, .is_spaced = it.word.autospace.isSpaced(), .closes = it.word.autospace.closes, .piece = it.ended, .face = face, .size = font.size };
            self.letter_is_apart = false;
        } else if (self.lastOf()) |last| {
            // (A non-joiner alone in its element parts the letters on both sides of that, as one between them does.)
            if (joining.isJoining(last.cp) and std.mem.endsWith(u8, data, "\u{200C}")) self.letter_is_apart = true;
        }
        if (it.stands) {
            self.last = it.ended;
            self.around = box.parent;
        }
    }

    /// Whether a line may end before `cp`, an opening quotation mark of text `index` that is behind `last`, though what follows is no letter of Chinese, or nothing (UAX #14, LB19a, which takes a mark there for one
    /// that may close as well): it may in Chinese, where a mark as wide as an ideograph opens as 「 does and no line ends with it. `text-spacing-trim` has no say in it: that is how wide a mark is (CSS Text 4 8.5). Chrome 160
    /// has it so of “ in Chinese in such a font, whatever the trim, and not of ‘, which opens as much; Safari 27.3 has it of both marks in every language and font, and Firefox 162 of none.
    /// WPT css/css-text/text-spacing-trim/text-spacing-trim-start-001.html.
    noinline fn opensInChinese(self: *Collector, index: Index, face: *const text_metrics.Face, rules: line_breaks.Rules, last: u21, cp: u21) bool {
        if (rules.words == .keep_all or !segment_breaks.isIdeographic(last) or trims.classOf(last) == .open) return false;
        if (!text_metrics.isWideQuote(face, cp)) return false;
        return switch (box_tree.hanOf(self.ctx.tree, self.ctx.reader, index)) {
            .simplified, .traditional, .hong_kong => true,
            .unsaid, .japanese, .korean => false,
        };
    }

    /// Whether a line may end before `cp`, at `at` in `data`, though it is as a letter of any other script for the rules, because a word begins with it that has no space before it (unspaced.zig).
    noinline fn beginsWord(self: *Collector, rules: line_breaks.Rules, cp: u21, data: []const u8, at: usize, before: u21) Allocator.Error!bool {
        const script = unspaced.scriptOf(cp) orelse return false;
        const words = self.words orelse made: {
            const words = try self.allocator.create(unspaced.Words);
            words.* = .{};
            self.words = words;
            break :made words;
        };
        return words.beginsAt(self.ctx.reader, rules, script, data, at, before);
    }

    /// Whether `isNoSpace` has to be asked of the white space at `at` in `data`, the text of box `index`: with no end of a line in it, or between two letters of ASCII, as most
    /// of all are, it is a space. Of the text behind this one the first byte says as much, if it is a Text node's as it is shown: nothing that was read is another thing for that
    /// (LayoutSource.text), and it is read for its own turn (`ahead`).
    noinline fn asksOfEnd(self: *Collector, index: Index, data: []const u8, at: usize) bool {
        var ends_line = false;
        var end = at;
        while (end < data.len and isCollapsed(data[end])) : (end += 1) ends_line = ends_line or data[end] == '\n' or data[end] == '\r';
        const next = if (end < data.len) data[end] else behind: {
            const tree = self.ctx.tree;
            const behind_it = textBehind(tree, index) orelse return ends_line;
            const box = tree.get(behind_it);
            if (box.node.id == 0 or box.style.text_transform != .none or tree.given_text != null or tree.text_cuts.count() != 0) return true;
            const other = self.ctx.reader.text(box.node);
            self.ahead = behind_it;
            self.ahead_text = other;
            // (Nothing, or more white space, which may have the end of a line: then what is behind that.)
            if (other.len == 0 or isCollapsed(other[0])) return true;
            break :behind other[0];
        };
        if (!ends_line) return false;
        return next >= 0x80 or (if (at == 0) self.before == null or self.before.? >= 0x80 else data[at - 1] >= 0x80);
    }

    /// Where the white space ends that is at `at` in `data`, and is none. What comes next begins with more of it if that is the end of the text.
    fn skipped(self: *Collector, data: []const u8, at: usize) usize {
        var end = at;
        while (end < data.len and isCollapsed(data[end])) end += 1;
        self.skips = end == data.len;
        return end;
    }

    fn isCollapsed(byte: u8) bool {
        return switch (byte) {
            ' ', '\t', '\n', '\r', 0x0c => true,
            else => false,
        };
    }

    /// "overflow-wrap ... may be broken ... between the last character of a word and the first space of a sequence of preserved spaces" that takes up room.
    fn lineMayEndInWord(self: *Collector, it: *const Passage, style: *const LayoutStyle) void {
        if (style.text_wrap_mode != .wrap or style.overflow_wrap == .normal or !it.stands or self.pieces.items.len == 0) return;
        const before = &self.pieces.items[self.pieces.items.len - 1];
        if (before.kind == .word and before.box == it.index) before.rare.splits = true;
    }

    /// A soft hyphen, at `at` in `data`: a line may end behind it, and shows a hyphen there (UAX #14 5.4, CSS Text 3 5.3), if `hyphens` is not
    /// `none`; under `line-break: anywhere` "hyphenation is not applied" (5.2). It is of the word before it, and has no width.
    ///
    /// No hyphen is added to one that is there, as in Firefox: "ab-" is what the reader of `ab-&shy;cd` is to see. (Chrome shows two.)
    noinline fn softHyphen(self: *Collector, it: *Passage, style: *const LayoutStyle, rules: line_breaks.Rules, data: []const u8, at: usize) void {
        self.settle(it, data[0..at]);
        if (it.start == null) it.start = at;
        if (style.hyphens == .none or rules.strictness == .anywhere) return;
        const before = self.place.cp;
        _ = self.place.takes(rules, line_breaks.soft_hyphen, data[at + 2 ..]);
        if (before != line_breaks.soft_hyphen) self.hyphen = if (before == '-' or before == 0x2010) 0 else @floatCast(it.font.hyphen(style));
    }

    /// The width of the hyphen that is seen where a line ends before what comes next: 0 where that is not behind a soft one.
    inline fn hyphenBehind(self: *const Collector, it: *const Passage) f32 {
        return if (it.behind == .told and self.place.cp == line_breaks.soft_hyphen) self.hyphen else 0;
    }

    /// (`ArrayList.append` calls for room each time, and a text has a piece for every three letters.)
    inline fn append(self: *Collector, piece: Piece) Allocator.Error!void {
        if (self.pieces.items.len == self.pieces.capacity) try self.pieces.ensureUnusedCapacity(self.allocator, 1);
        self.pieces.appendAssumeCapacity(piece);
        if (self.avoided.now != 0) self.avoid();
    }

    /// The last piece is in boxes that a line should not end in.
    noinline fn avoid(self: *Collector) void {
        self.pieces.items[self.pieces.items.len - 1].avoided = self.avoided.now;
        self.avoided.least = self.avoided.now;
    }

    /// Inline box `child` begins, its edge is the last piece.
    fn begins(self: *Collector, child: Index) void {
        const style = self.ctx.tree.get(child).style;
        if (style.trims_before) self.trimBefore(self.pieces.items.len - 1);
        if (style.trims_inside) self.after_space = true;
        if (style.avoids_wrap) self.avoided.now +|= 1;
    }

    /// It ends, before that is one.
    fn ends(self: *Collector, child: Index) void {
        const style = self.ctx.tree.get(child).style;
        if (style.trims_inside) self.trimBefore(self.pieces.items.len);
        if (style.avoids_wrap) {
            self.avoided.now -|= 1;
            self.avoided.least = @min(self.avoided.least, self.avoided.now);
        }
    }

    /// The space that collapses and is the last thing before piece `end` is none (CSS Text 4 4.2).
    fn trimBefore(self: *Collector, end: usize) void {
        var i = end;
        while (i > 0) : (i -= 1) {
            const p = &self.pieces.items[i - 1];
            switch (p.kind) {
                .open => if (self.ctx.tree.get(p.box).style.trims_inside and end == self.pieces.items.len) return,
                .close, .out_of_flow => {},
                .space => {
                    if (!p.collapsible) return;
                    p.width = 0;
                    p.len = 0;
                    p.break_after = false;
                    self.after_space = false;
                    return;
                },
                else => return,
            }
        }
    }

    /// Nothing comes behind the pieces on their line, but for what ends it: a space at the end of them collapses, and the letter before it is as wide as one that has nothing beside it. (Where a line
    /// wraps, the letter stays where it is: Chrome 160. Firefox 162 has nothing between a letter and a space.)
    noinline fn endsLine(self: *Collector) void {
        const kept = self.beside_space orelse return;
        self.beside_space = null;
        for (self.pieces.items[kept.piece + 1 ..]) |*piece| switch (piece.kind) {
            .space => if (!piece.collapsible) return,
            .open, .close, .out_of_flow => {},
            else => return,
        };
        self.pieces.items[kept.piece].width -= kept.by;
    }

    /// The letter `cp` begins a piece: what the face has between the one before and it is in the width of the piece before, which is so much wider than it was.
    /// `matters`: as `trims.mayMatter` has it, of no letter of ASCII.
    inline fn joins(self: *Collector, comptime has_marks: bool, it: *Passage, cp: u21, matters: bool) f64 {
        const is_joining = cp >= 0x600 and joining.isJoining(cp);
        const units = it.font.face.kerning.between(it.word.before, cp) +| if (is_joining) self.widerAt(it, cp) else 0;
        var by: f64 = 0;
        if (units != 0) {
            const width = &self.pieces.items[it.ended].width;
            const before = width.*;
            width.* += @as(f64, @floatFromInt(units)) * it.font.size / text_metrics.units_per_em;
            by = width.* - before;
        }
        if (it.word.autospace.any()) {
            if (has_marks and it.word.autospace.closes and (cp < 0x2018 or !matters)) self.loses(it, cp);
            self.spaces(it, cp);
        }
        if (is_joining) it.word.begins_joined = joining.joins(it.word.before, cp) else if (has_marks and matters and cp >= 0x2018 and (it.word.trim != .space_all or it.word.autospace.closes)) self.loses(it, cp);
        it.word.before = 0;
        return by;
    }

    /// How much wider the piece before `cp` is where that is joined to its last letter. Over the edge of an element each of the two has its own shape in its own box, and so it is where a line may end
    /// between them, which stay joined then (CSS Text 3 5.6): the word that begins with `cp` has the rest. But a lam and an alef are one letter there too ("text shaping must not be broken across inline box boundaries when there is no effective change in formatting", CSS Text 3 7.3):
    /// all of it is in the box of the lam, as in Chrome 160; Firefox 162 has a half of it in each.
    noinline fn widerAt(self: *const Collector, it: *Passage, cp: u21) i16 {
        const face = it.font.face;
        const before = it.word.before;
        if (before == 0 or !joining.joins(before, cp)) return 0;
        const ended = &self.pieces.items[it.ended];
        if (ended.box == it.index and !ended.break_after) return face.joined(it.word.is_joined, before, cp);
        if (face.areOne(it.word.is_joined, before, cp)) {
            // (By the rules of a font of the page's own the alef keeps what they have for it, as in all three. What its table has for the letter may be another width than theirs.)
            const by_rules = if (face.page) |page| page.alefBehind(it.word.is_joined, before, cp) else null;
            const own: i32 = if (by_rules) |its| its.alone -| its.behind else text_metrics.unitsOf(face, cp);
            it.word.units -= own;
            it.word.given = own + face.widerBy(false, joining.joiner, cp);
            return std.math.lossyCast(i16, face.widerBy(it.word.is_joined, before, cp) + own);
        }
        it.word.units += face.widerBy(false, joining.joiner, cp);
        return face.widerBy(it.word.is_joined, before, joining.joiner);
    }

    /// `edges`, to put one in. (They are in the scratch memory: of this there is one on the stack for each box that is in another, and nearly none has any.)
    noinline fn newEdges(self: *Collector) Allocator.Error!*trims.Edges {
        if (self.edges == &trims.no_edges) {
            const edges = try self.allocator.create(trims.Edges);
            edges.* = .{};
            self.edges = edges;
        }
        return @constCast(self.edges);
    }

    /// The first mark of a text with an empty half has come: where it is in a font of the machine, which that is goes by the text's language.
    noinline fn asksLanguage(self: *Collector, it: *Passage, cp: u21) Allocator.Error!void {
        it.knows_language = true;
        if (it.word.trim == .space_all) return;
        const face = it.font.face.base orelse it.font.face;
        if (face.page) |page| if (page.fontOf(cp) == .page) return;
        const han = box_tree.hanOf(self.ctx.tree, self.ctx.reader, it.index);
        if (han == .unsaid) return;
        it.font.han, it.word.on.han = .{ han, han };
        try (try self.newEdges()).hans.put(self.allocator, it.index, han);
    }

    /// `joins`, of the empty halves of marks: that of `cp`, or that of the one before it, whose piece is less wide then.
    noinline fn loses(self: *Collector, it: *Passage, cp: u21) void {
        const closes = it.word.autospace.closes;
        it.word.autospace.closes = false;
        const own: trims.Mark = .of(it.font.face, cp, it.font.line());
        if (own.class == .none or own.class != .open and !closes) return;
        const last: LastLetter = if (it.word.before != 0) .{ .cp = it.word.before, .piece = it.ended, .face = it.font.face, .size = it.font.size } else self.letter orelse return;
        const before: trims.Mark = .of(last.face, last.cp, it.font.line());
        switch (trims.between(before.class, own.class, it.font.size > last.size)) {
            .none => {},
            .first => if (closes) {
                const piece = &self.pieces.items[last.piece];
                if (self.edges.close(piece.box, piece.from + piece.len)) |edge| {
                    edge.pair = true;
                    self.edges.stand(piece, false, false);
                }
            },
            .second => it.is_halved = own.half != null and it.word.trim != .space_all and it.word.trim != .trim_all,
        }
    }

    /// `joins`, of the room between an ideograph and a letter or a digit: an eighth of the size that the one before has.
    fn spaces(self: *Collector, it: *Passage, cp: u21) void {
        const last: LastLetter = it.first orelse if (it.word.before != 0) .{ .cp = it.word.before, .piece = it.ended, .face = it.font.face, .size = it.font.size } else return;
        it.first = null;
        if (!last.is_spaced or !it.word.autospace.isBetween(last.cp, cp)) return;
        const piece = &self.pieces.items[last.piece];
        piece.width += last.size / 8;
        if (piece.kind == .word and piece.hyphen == 0) piece.hyphen = @floatCast(-last.size / 8);
    }

    /// The last piece is a word or a space of `it`, which ends with the letter `last`; 0 for none.
    inline fn stood(self: *Collector, it: *Passage, last: u21) void {
        it.word.before = last;
        it.ended = self.pieces.items.len - 1;
        it.stands = true;
        if (last == 0) self.letter = null;
    }

    /// The word that `it` has begun in `data` ends before `to`; `hyphen` is `Piece.hyphen`.
    fn wordEnds(self: *Collector, it: *Passage, data: []const u8, to: usize, break_after: bool, hyphen: f32) callconv(hot) Allocator.Error!void {
        const from = it.start.?;
        const width = it.font.widthAsOne(data[from..to]) orelse if (it.word.rules != .none) return self.endsByRules(it, data, to, break_after, hyphen) else it.word.width(it.font);
        try self.append(.{ .kind = .word, .box = it.index, .width = width, .break_after = break_after, .hyphen = hyphen, .from = @intCast(from), .len = @intCast(to - from) });
        self.hasEnded(it);
    }

    /// ... and another may begin.
    fn hasEnded(self: *Collector, it: *Passage) callconv(hot) void {
        it.start = null;
        it.ended = self.pieces.items.len - 1;
        it.stands = true;
        it.word.beginAnother();
        self.after_space = false;
    }

    /// `wordEnds` of one whose letters are not as wide as each is by itself. Where it begins or ends with a mark that a line may take a half of, that is among `edges`.
    noinline fn endsByRules(self: *Collector, it: *Passage, data: []const u8, to: usize, break_after: bool, hyphen: f32) Allocator.Error!void {
        const from = it.start.?;
        const word = data[from..to];
        const how = it.word.trim;
        var width = if (it.word.rules == .marks) it.word.width(it.font) else it.font.widthBehind(word, it.word.began_joined) - @as(f64, @floatFromInt(it.word.given)) * it.font.size / text_metrics.units_per_em;
        var rare: Piece.Rare = .{ .marks = it.word.rules == .marks };
        if (how != .space_all and how != .trim_all) {
            const first, const last = text_metrics.ends(word);
            if (first >= 0x2018 and trims.mayMatter(first)) {
                const mark: trims.Mark = .of(it.font.face, first, it.font.line());
                if (mark.class == .open and mark.half != null) {
                    const half = it.font.inPx(mark.narrows());
                    if (it.is_halved) width += half;
                    try (try self.newEdges()).put(self.allocator, it.index, from, true, .{ .half = half, .how = how, .pair = it.is_halved, .now = it.is_halved });
                    rare.marks = true;
                }
            }
            if (it.word.autospace.closes) if (it.font.halfIn(last)) |half| {
                try (try self.newEdges()).put(self.allocator, it.index, to, false, .{ .half = half[1], .how = how, .is_stop = trims.isStop(last) });
                rare.marks = true;
            };
        }
        it.is_halved = false;
        try self.append(.{ .kind = .word, .box = it.index, .width = width, .break_after = break_after, .hyphen = hyphen, .rare = rare, .from = @intCast(from), .len = @intCast(to - from) });
        self.hasEnded(it);
    }

    /// `place` is told of what is before the letter that comes behind `data`.
    inline fn settle(self: *Collector, it: *Passage, data: []const u8) void {
        switch (it.behind) {
            .told => {},
            .space => self.place = .space,
            .alphanumeric => self.place = .alphanumeric(data[data.len - 1]),
        }
        it.behind = .told;
    }

    /// CSS Text 3 5.5, `overflow-wrap` other than `normal`: "an otherwise
    /// unbreakable sequence of characters may be broken at an arbitrary point
    /// if there are no otherwise-acceptable break points in the line". Such a
    /// sequence that no line has room for, `width` wide and the first one less
    /// by `indent`, is a letter a piece from here on (`Piece.Rare.splits`): most
    /// texts have none, and are gone over once.
    ///
    /// The browsers do the same as they fill a line (Blink's LineBreaker with
    /// `override_break_anywhere_`, Gecko's gfxTextRun::
    /// BreakAndMeasureText with its last resort, WebKit's InlineContentBreaker);
    /// here the pieces are a list, into which nothing is inserted.
    noinline fn splitLongWords(self: *Collector, width: f64, indent: f64) Allocator.Error!void {
        const old = self.pieces.items;
        var fresh: std.ArrayList(Piece) = .empty;
        // How much of `old` is in `fresh`.
        var kept: usize = 0;
        var letters: Letters = .{};
        var room = width - indent;
        var start: usize = 0;
        while (start < old.len) {
            var end = start;
            var run: f64 = 0;
            while (end < old.len) : (end += 1) {
                const p = &old[end];
                switch (p.kind) {
                    .forced_break, .block => break,
                    .out_of_flow => continue,
                    // One that a line breaks after hangs there.
                    .space => if (p.break_after) break,
                    else => {},
                }
                run += p.width;
                if (p.break_after) {
                    run += p.hyphen;
                    break;
                }
            }
            end = @min(end + 1, old.len);
            if (run > room + grain) {
                try fresh.appendSlice(self.allocator, old[kept..start]);
                for (old[start..end]) |p| try self.appendLetters(&fresh, &letters, p);
                kept = end;
            }
            room = width;
            start = end;
        }
        if (kept == 0) return;
        try fresh.appendSlice(self.allocator, old[kept..]);
        self.pieces = fresh;
    }

    /// The text whose words are taken apart, read once for all of them.
    pub const Letters = struct {
        box: Index = box_tree.none,
        text: text_metrics.Text = .{},

        /// The text that `piece`, a word, is of.
        pub fn of(self: *Letters, ctx: *const block.Context, piece: *const Piece) *const text_metrics.Text {
            if (self.box != piece.box) self.* = .{ .box = piece.box, .text = box_tree.shownOf(ctx.tree, ctx.reader, piece.box) };
            return &self.text;
        }

        /// The letters of `piece`, a word or a space, as they are shown.
        pub fn shown(self: *Letters, ctx: *const block.Context, piece: *const Piece) []const u8 {
            return self.of(ctx, piece).shown[piece.from..][0..piece.len];
        }
    };

    /// The pieces from where `piece`, one of the same content in another style, begins: a word that this is a part of is parted. Null where these have nothing for it: a space that is none in their
    /// style.
    noinline fn onFrom(self: *Collector, piece: *const Piece) Allocator.Error!?[]Piece {
        const pieces = self.pieces.items;
        const is_text = piece.kind == .word or piece.kind == .space or piece.kind == .forced_break and self.ctx.tree.get(piece.box).kind == .text;
        for (pieces, 0..) |*own, i| {
            if (own.box != piece.box) continue;
            if (!is_text) if (own.kind == piece.kind) return pieces[i..] else continue;
            if (own.from + own.len <= piece.from and own.len != 0) continue;
            if (own.from < piece.from) {
                const letters = box_tree.shownOf(self.ctx.tree, self.ctx.reader, own.box).shown;
                own.len = own.from + own.len - piece.from;
                own.from = piece.from;
                const style = self.ctx.tree.get(own.box).style;
                own.width = Font.of(style).width(letters[@min(own.from, letters.len)..@min(own.from + own.len, letters.len)]);
            }
            return pieces[i..];
        }
        return null;
    }

    /// How much less wide the letter at `at` of `piece`, a word that is taken apart, is for the one before it and for the one behind it, where they are marks; and it has edges of its own from here on.
    noinline fn letterLoses(self: *Collector, font: Font, shown: []const u8, piece: Piece, at: usize, len: usize) Allocator.Error![2]f64 {
        if (font.trim == .trim_all) return .{ 0, 0 };
        const own, const last = .{ text_metrics.ends(shown[at..][0..len])[0], text_metrics.lastLetter(shown[at..][0..len]) };
        var out: [2]f64 = .{ 0, 0 };
        if (at > piece.from) out[0] = font.lostBetween(text_metrics.lastLetter(shown[piece.from..at]), own)[1] else if (self.edges.open(piece.box, at)) |edge| {
            out[0] = if (edge.now) edge.half else 0;
        }
        const end = piece.from + piece.len;
        if (at + len < end) out[1] = font.lostBetween(last, text_metrics.ends(shown[at + len .. end])[0])[0];
        const half = font.halfIn(own) orelse return out;
        const mark: trims.Mark = .of(font.face, own, font.line());
        if (mark.class == .open and at > piece.from) try (try self.newEdges()).put(self.allocator, piece.box, at, true, .{ .half = half[1], .how = font.trim, .pair = out[0] != 0, .now = out[0] != 0 });
        if (mark.class == .close and at + len < end) try (try self.newEdges()).put(self.allocator, piece.box, at + len, false, .{ .half = half[1], .how = font.trim, .is_stop = trims.isStop(own), .pair = out[1] != 0, .now = out[1] != 0 });
        return out;
    }

    fn appendLetters(self: *Collector, out: *std.ArrayList(Piece), letters: *Letters, piece: Piece) Allocator.Error!void {
        const style = self.ctx.tree.get(piece.box).style;
        if (piece.kind != .word or style.overflow_wrap == .normal or style.text_wrap_mode != .wrap) return out.append(self.allocator, piece);
        var font = Font.of(style);
        if (piece.rare.marks) font.han = self.edges.hanOf(piece.box);
        const word = letters.of(self.ctx, &piece);
        // (One glyph: a line ends beside it.)
        if (font.widthAsOne(word.shown[piece.from..][0..piece.len]) != null) return out.append(self.allocator, piece);
        // The last one has what stands between it and what comes after the word.
        var width = piece.width;
        var at: usize = piece.from;
        const end = at + piece.len;
        // Letters that are joined are so over a line's end too (CSS Text 3 5.6), and each is as wide as that has it: `more` is what the next one has of it.
        var is_joined = false;
        var more: i32 = 0;
        while (at < end) {
            const len = word.letterAt(at, end);
            const letter = word.shown[at..][0..len];
            var own = width;
            // (Of two marks the one is less wide that loses its empty half, which may be this one for what is before it.)
            const lost: [2]f64 = if (piece.rare.marks) try self.letterLoses(font, word.shown, piece, at, len) else .{ 0, 0 };
            if (at + len != end) {
                const last = text_metrics.lastLetter(letter);
                const next = text_metrics.ends(word.shown[at + len .. end])[0];
                own = font.width(letter) + font.besides(last, next) + lost[0] + lost[1];
                if (more != 0 or joining.isJoining(next)) {
                    const face = font.face;
                    const all: i32 = face.joined(is_joined, last, next);
                    const here: i32 = if (all == 0 or face.areOne(is_joined, last, next)) all else face.widerBy(is_joined, last, joining.joiner);
                    own += @as(f64, @floatFromInt(more + here)) * font.size / text_metrics.units_per_em;
                    more = all - here;
                    is_joined = joining.joins(last, next);
                }
            }
            width -= own;
            try out.append(self.allocator, .{ .kind = .word, .box = piece.box, .width = own, .rare = .{ .splits = true, .marks = piece.rare.marks }, .from = @intCast(at), .len = @intCast(len) });
            at += len;
        }
        const last = &out.items[out.items.len - 1];
        last.rare.splits = piece.rare.splits;
        last.break_after = piece.break_after;
        last.hyphen = piece.hyphen;
    }
};

/// Whether the smallest width of a text of `style` is that of its widest letter: CSS
/// Text 3 5.5, `overflow-wrap: anywhere`, whose "soft wrap opportunities introduced by
/// the word break are considered when calculating min-content intrinsic sizes", as
/// those of `break-word` are not.
fn breaksAnywhere(style: *const LayoutStyle) bool {
    return style.overflow_wrap == .anywhere and style.text_wrap_mode == .wrap;
}

/// Whether the white space at `at` in what is shown of the text of box `index` has the end of a source line in it that is none (segment_breaks.zig). It collapses, begins there, and `before` is the last
/// character before it. "The white space processing rules have already removed any tabs and spaces around the segment break before this context is evaluated" (CSS Text 3 4.1.3): so it is looked for in
/// the texts behind this one too, through the edges of inline boxes, as far as there is nothing else in them.
pub fn isNoSpace(tree: *const Tree, reader: Reader, index: Index, at: usize, before: ?u21) bool {
    var ends_line = false;
    var next: segment_breaks.Next = .of(box_tree.shownOf(tree, reader, index).shown[at..], &ends_line);
    var box = index;
    while (next == .white_space and tree.given_text == null) {
        box = textBehind(tree, box) orelse break;
        if (tree.get(box).style.white_space_collapse != .collapse) break;
        next = .of(box_tree.shownOf(tree, reader, box).shown, &ends_line);
    }
    if (!ends_line) return false;
    return switch (segment_breaks.between(before, if (next == .letter) next.letter else null)) {
        .space => false,
        .none => true,
        .by_language => tree.given_text == null and box_tree.isIdeographic(tree, reader, index),
    };
}

/// The text behind box `index` on the lines that it is on, through the edges of inline boxes and past what floats or is positioned; null where another box, a line break or the end of the lines is.
pub fn textBehind(tree: *const Tree, index: Index) ?Index {
    var at = index;
    while (true) {
        var box = tree.get(at);
        while (box.next_sibling == box_tree.none) {
            if (box.parent == box_tree.none) return null;
            at = box.parent;
            box = tree.get(at);
            if (box.kind != .inline_box) return null;
        }
        at = box.next_sibling;
        while (true) {
            box = tree.get(at);
            if (box.out_of_flow != .no) break;
            switch (box.kind) {
                .text => return at,
                .inline_box => {
                    if (box.first_child == box_tree.none) break;
                    at = box.first_child;
                },
                else => return null,
            }
        }
    }
}

/// Where the text of `style` has a line end (CSS Text 3 5.1, 5.2).
pub fn rulesOf(style: *const LayoutStyle) line_breaks.Rules {
    return .{
        .words = switch (style.word_break) {
            .normal, .break_word => .normal,
            .break_all => .break_all,
            .keep_all => .keep_all,
            .manual => .manual,
        },
        .strictness = switch (style.line_break) {
            .auto, .strict => .strict,
            .normal => .normal,
            .loose => .loose,
            .anywhere => .anywhere,
        },
        .ideographic = style.line_break_ideographic,
    };
}

pub const Line = struct {
    start: usize,
    end: usize,
    /// Where what is on it ends, as `text-align` has it (`Breaker.hang`).
    width: f64,
    /// The band beside the floats the line is in: its left edge and its
    /// room, from the container's content box (CSS 2 9.5: line boxes beside
    /// a float are shortened).
    left: f64 = 0,
    room: f64 = 0,
    /// The indent that it begins behind, or ends before where it runs from right to left.
    indent: f64 = 0,
    top: f64 = 0,
    height: f64 = 0,
    baseline: f64 = 0,
    visible: bool = false,
    /// A block's own line: as wide as the container, and as high as the block.
    block: bool = false,
    /// It ends behind a float that left no room for the next word, with nothing on it
    /// (`Breaker.beforeFloat`).
    emptied: bool = false,
    /// The word that it ends with a hyphen (`Piece.hyphen`), whose width has that.
    hyphenated: ?usize = null,
    /// In one that runs from right to left: how wide the spaces are to its left, which
    /// `width` does not have.
    behind: f64 = 0,
    /// How much wider each space between two words on it is than in its font, where it is justified.
    spread: f64 = 0,
    /// Something is between its letters (`Breaker.spreadOut`).
    apart: bool = false,
    /// The block's initial letter is on it (`Breaker.initial`).
    has_initial: bool = false,
    /// It begins further down for that (`Breaker.raiseFor`).
    is_raised: bool = false,
    /// The text does not go on behind it: the last line of the block, or one that a line break ends (`text-align-last`).
    ends: bool = false,
    at_edges: AtEdges = .empty,
    /// How much of its height `text-box-trim` takes at its top and at its bottom: the container begins, and ends, that much within it.
    cut: [2]f64 = .{ 0, 0 },
    /// Where something is that is `height` high and was placed at `y` from the over side of the line as from its first one, where the over side is the last
    /// (`overIsLast`): what was at its top is at its bottom.
    fn fromFirst(self: *const Line, y: f64, height: f64) f64 {
        return 2 * self.top + self.height - y - height;
    }
};

/// Lay out block container `index`'s inline content in `available`: its line
/// boxes, the positions of its atomic inlines and the fragments of its
/// inline boxes and text, relative to its content box. `lines` is what they come
/// to.
///
/// A block in one of its inline boxes stands between two lines, as in the
/// anonymous blocks that CSS 2 9.2.1.1 has around those; the inline boxes that
/// are open there have a fragment on its line (Blink's block-in-inline, which
/// took the place of its split inline boxes: InlineLayoutAlgorithm::
/// PlaceBlockInInline). Its margins collapse as any block's (`block.
/// placeChild`): `top_separated` and `parent_top` are for those at the top.
pub fn layout(ctx: *block.Context, index: Index, available: *const block.Available, top_separated: bool, parent_top: *box_tree.Strut, lines: *Lines) Allocator.Error!void {
    // The pieces, lines and spans are this formatting context's working
    // lists, in the arena of its depth until it is laid out ([rulings
    // geo2-21, geo2-23]); an inline-block inside it takes the next depth.
    const level = try ctx.scratch.enter();
    defer level.leave();
    if (ctx.tree.has_first_lines) if (ctx.tree.first_lines.getPtr(index)) |first| return layoutWithFirst(ctx, level.allocator(), first, index, available, top_separated, parent_top, lines);
    var collector: Collector = .{ .ctx = ctx, .allocator = level.allocator(), .available = available.*, .container_width = available.width };
    collector.turns = ctx.tree.get(index).style.direction == .rtl;
    collector.spreads = ctx.tree.get(index).style.spreads;
    try collector.takesReading(index);
    if (collector.pieces.items.len == 0) try collector.collect(index);
    if (collector.beside_space != null) collector.endsLine();
    if (collector.pieces.items.len != 0) try inLines(&collector, index, top_separated, parent_top, lines);
}

/// `index`'s pieces, all collected, in its lines. Not in `layout`, whose frame
/// is on the stack once for each inline-block in another while they are
/// collected (box_tree.max_depth).
noinline fn inLines(collector: *Collector, index: Index, top_separated: bool, parent_top: *box_tree.Strut, lines: *Lines) Allocator.Error!void {
    const ctx = collector.ctx;
    if (ctx.widths_follow and collector.holds == .texts and !collector.spreads and ctx.lines_of_text == null and !ctx.scratch.readings.of.contains(index)) try keepReading(ctx, index, collector);
    if (collector.may_split) try collector.splitLongWords(collector.container_width, Indents.of(collector.ctx.tree, index, collector.container_width).first);
    // (A control is asked for its lines, and has them from left to right yet.)
    if (collector.ctx.lines_of_text != null) collector.turns = false;
    if (collector.turns) try line_order.resolve(collector, index);
    return inNewLines(collector, index, top_separated, parent_top, lines);
}

fn keepReading(ctx: *const block.Context, index: Index, collector: *const Collector) Allocator.Error!void {
    ctx.scratch.kept += 1;
    try ctx.scratch.readings.keep(ctx.allocator, index, collector);
}

/// The declaration of what makes the lines, and nothing else: as in `block.layoutBlockLevel`, for `Breaker.begin` says all of it.
fn inNewLines(collector: *Collector, index: Index, top_separated: bool, parent_top: *box_tree.Strut, lines: *Lines) Allocator.Error!void {
    @setRuntimeSafety(block.fills_undefined);
    var breaker: Breaker = undefined;
    return breaker.breakAll(collector, index, top_separated, parent_top, lines);
}

/// `layout` of a block whose first line looks otherwise (first_line.zig): its pieces as they are on that, which is filled with them, and then those behind it as they are anywhere.
noinline fn layoutWithFirst(ctx: *block.Context, scratch: Allocator, first: *first_line.Kept, index: Index, available: *const block.Available, top_separated: bool, parent_top: *box_tree.Strut, lines: *Lines) Allocator.Error!void {
    const tree = ctx.tree;
    first.begin(tree);
    // (The block's own: `text-indent` is none of what a ::first-line has, CSS Pseudo 4 2.1.2.)
    const indents: Indents = .of(tree, index, available.width);
    var there: Collector = .{ .ctx = ctx, .allocator = scratch, .available = available.*, .container_width = available.width, .turns = tree.get(index).style.direction == .rtl };
    var breaker: Breaker = undefined;
    var at: usize = 0;
    {
        ctx.reader.onLine(first);
        first.set(tree, true);
        defer {
            first.set(tree, false);
            ctx.reader.onLine(null);
        }
        try there.collect(index);
        if (there.beside_space != null) there.endsLine();
        if (there.pieces.items.len == 0) return;
        if (there.may_split) try there.splitLongWords(there.container_width, indents.first);
        if (there.turns) try line_order.resolve(&there, index);
        try breaker.begin(&there, index, top_separated, parent_top);
        breaker.indents = indents;
        breaker.first = first;
        // (One that a float has emptied is none yet.)
        while (true) {
            breaker.most = breaker.lines.items.len + 1;
            const goes_on = try breaker.breakTo(there.pieces.items, &at);
            const made = breaker.lines.items;
            if (!goes_on or made.len == 0 or !made[made.len - 1].emptied) break;
            first.line = made.len;
        }
        breaker.most = std.math.maxInt(usize);
    }
    try first.narrow(scratch, there.pieces.items[0..at]);
    if (at < there.pieces.items.len) {
        var rest: Collector = .{ .ctx = ctx, .allocator = scratch, .available = available.*, .container_width = available.width, .turns = there.turns };
        try rest.collect(index);
        if (rest.beside_space != null) rest.endsLine();
        if (rest.may_split) try rest.splitLongWords(rest.container_width, 0);
        const tail = for (there.pieces.items[at..]) |*piece| {
            if (try rest.onFrom(piece)) |own| break own;
        } else rest.pieces.items[rest.pieces.items.len..];
        // (A float that stands already is where it is.)
        for (there.pieces.items[at..]) |*piece| if (piece.kind == .out_of_flow and piece.placed) for (tail) |*own| if (own.kind == .out_of_flow and own.box == piece.box) {
            own.* = piece.*;
        };
        var pieces: std.ArrayList(Piece) = .empty;
        try pieces.appendSlice(scratch, there.pieces.items[0..at]);
        try pieces.appendSlice(scratch, tail);
        there.pieces = pieces;
        for (tail) |*piece| if (piece.rare.marks) try (try there.newEdges()).take(scratch, rest.edges, piece);
        if (rest.holds == .block) there.holds = .block;
        there.has_tabs = there.has_tabs or rest.has_tabs;
        there.paragraphs = .empty;
        there.turns = there.turns or rest.turns;
        // (What is on the first line has one level each, and keeps it.)
        if (there.turns) try line_order.resolve(&there, index);
        breaker.goOn(&there);
        while (true) {
            if (!try breaker.breakTo(there.pieces.items, &at)) break;
            try breaker.placeBlock(there.pieces.items[at].box, at);
            breaker.result.height = breaker.stack.next();
            at += 1;
        }
    }
    try breaker.finish(&there, index);
    first.area = breaker.areaOfFirst(there.pieces.items);
    lines.* = breaker.result;
}

/// The indent of each line of a block's inline content (CSS Text 4 8.1): of its first one, of those behind a forced break, and of the others.
const Indents = struct {
    first: f64 = 0,
    behind_break: f64 = 0,
    other: f64 = 0,

    /// Those of `index`, which is `width` wide. An indent is of the first line of a block, which is not that of an anonymous one after another block in it.
    fn of(tree: *const Tree, index: Index, width: f64) Indents {
        const box = tree.get(index);
        const style = box.style;
        const indent = style_mod.resolveOr(style, style.text_indent, width, 0);
        if (indent == 0) return .{};
        // (Around the text of a flex container or a grid it is an item, whose first line this is.)
        const is_first = box.kind != .anonymous_block or tree.isFirstInFlow(index) or (box.parent != box_tree.none and tree.get(box.parent).isItemContainer());
        const affected: f64 = if (style.indent_hangs) 0 else indent;
        const rest: f64 = if (style.indent_hangs) indent else 0;
        return .{ .first = if (is_first) affected else rest, .behind_break = if (style.indents_each) affected else rest, .other = rest };
    }
};

/// A line of a text, for who asks where in it something is
/// (`block.Context.lines_of_text`): from the content box's origin.
pub const TextLine = struct {
    /// The bytes of the text that are on it. A line break that ends it is none of
    /// them; the spaces that hang at its end are.
    first: u32,
    last: u32,
    /// Where its text begins, and where it ends.
    left: f64,
    right: f64,
    top: f64,
    height: f64,
    baseline: f64,
    /// How wide the hyphen is that it ends with, at a soft one: it is no letter of
    /// the text, and before `right`.
    hyphen: f64 = 0,
    /// Its letters run from right to left where this is odd (box_tree.TextRun): the
    /// first one is at `right`, and the hyphen at `left`.
    level: bidi.Level = 0,
    /// How much wider its spaces are than in the font (`Line.spread`), and other places in it; behind its last letter there is none.
    spread: f64 = 0,
    spreads_last: bool = false,
    /// Its text is in Chinese or Japanese, where a line of the source ends beside a wide mark in it (`Letters.ideographic`).
    ideographic: bool = false,
    /// It is on a first line where the text is in another style, and may be shown as another one (first_line.zig).
    under: ?*const Under = null,
    /// `Letters.halves`.
    halves: @import("letters.zig").Letters.Halves = .{},

    pub const Under = struct { style: *const LayoutStyle, text: text_metrics.Text };
};

/// Where a layout's lines go to when they are asked for.
pub const LinesOfText = struct { allocator: Allocator, list: *std.ArrayList(TextLine) };

/// The lines of a formatting context that holds one text, `text`, and nothing else.
fn keepLines(text: *const text_metrics.Text, pieces: []const Piece, lines: []const Line, out: LinesOfText) Allocator.Error!void {
    try out.list.ensureUnusedCapacity(out.allocator, lines.len);
    for (lines) |*line| {
        const on_line = pieces[line.start..line.end];
        const last = &on_line[on_line.len - 1];
        out.list.appendAssumeCapacity(.{
            .first = @intCast(text.ownOffset(on_line[0].from)),
            .last = @intCast(text.ownOffset(if (last.kind == .forced_break) last.from else last.from + last.len)),
            .left = on_line[0].x,
            .right = if (last.kind == .forced_break or last.skipped) last.x else last.x + last.width,
            .top = line.top,
            .height = line.height,
            .baseline = line.baseline,
            .hyphen = if (line.hyphenated != null) last.hyphen else 0,
            .spread = line.spread,
        });
    }
}

pub const Metrics = struct { above: f64, below: f64, ascent: f64, descent: f64 };

/// An inline box's (or the strut's) extent above and below the baseline:
/// its font's ascent and descent, and the leading around them (CSS 2 10.8.1;
/// `leadingAbove`).
pub fn metricsOf(style: *const LayoutStyle, font: Font) Metrics {
    const ascent = font.ascent();
    const descent = font.descent();
    const height = style_mod.lineHeight(style, font);
    // (So the two make up `height` to the last digit.)
    const above = ascent + style_mod.leadingAbove(height - (ascent + descent));
    var out: Metrics = .{ .above = above, .below = height - above, .ascent = ascent, .descent = descent };
    if (style.emphasis != .none) roomForMarks(style, font, &out);
    return out;
}

/// The marks of `text-emphasis` stand outside of what the letters take, and the line has room for them.
noinline fn roomForMarks(style: *const LayoutStyle, font: Font, of: *Metrics) void {
    const up, const down = marksOf(font, style.emphasis_mark);
    switch (style.emphasis) {
        .none => {},
        .over => of.above = @max(of.above, of.ascent + up + down),
        .under => of.below = @max(of.below, of.descent + up + down),
    }
}

/// How far a mark of `text-emphasis` over letters in `font` goes up from its own baseline, and down: as a ruby annotation half as large as they are does (CSS Text Decoration 3 3.4), in whichever
/// font has it.
pub fn marksOf(font: Font, mark: u32) [2]f64 {
    var half = font;
    half.size /= 2;
    var out: [2]f64 = .{ half.ascent(), half.descent() };
    const fonts = font.face.page orelse return out;
    var bytes: [4]u8 = undefined;
    var room: [4]*const text_metrics.Face = undefined;
    const length = std.unicode.utf8Encode(@intCast(@min(mark, 0x10FFFF)), &bytes) catch return out;
    for (fonts.othersIn(bytes[0..length], &room)) |face| {
        half.face = face;
        out = .{ @max(out[0], half.ascent()), @max(out[1], half.descent()) };
    }
    return out;
}

/// Where vertical-align puts a box on its line: how far its baseline is below
/// the line's, or below that of `edge`, the box itself or one around it that is
/// at the line's top or its bottom with all that is in it. `extent` is that one's
/// own.
const Align = struct {
    from: enum { baseline, top, bottom } = .baseline,
    shift: f64 = 0,
    edge: Index = box_tree.none,
    extent: Whole = .{},
};

/// How far something goes above a baseline and below it.
const Whole = struct { above: f64 = 0, below: f64 = 0 };

/// The inline boxes that are at the top of a line or at its bottom, and how far
/// what is on that line of each goes from its baseline: the "aligned subtree" is
/// placed as one (CSS 2 10.8.1), so that a picture in a link with
/// `vertical-align: top` is at the line's top, and not the link's letters.
const AtEdges = std.AutoHashMapUnmanaged(Index, Whole);

/// Where vertical-align puts box `index` (CSS 2 10.8.1), given its extent
/// above and below its own baseline (an inline box's line-height box, an
/// atomic inline's margin box): a shift of its baseline below its
/// parent's - sub lowers, super raises, a length or percentage raises;
/// text-top puts its top at the top of the parent's content area (the
/// parent's ascent above its baseline), text-bottom its bottom at the
/// parent's descent; middle its midpoint half the parent's x-height above
/// the parent's baseline - or, for top and bottom, against the line box's
/// edge.
///
/// The parent may be an inline box that is not on the line's baseline itself:
/// what is in it goes with it, up to one that is at an edge of the line (10.8.1's
/// "aligned subtree").
///
/// How far "the proper position for superscripts of the parent's box" is, the
/// text leaves open: a third of the parent's font size above its baseline, and
/// a fifth below it for a subscript, each and 1 px, as in Blink
/// (InlineLayoutStateStack::ApplyBaselineShift) and WebKit (InlineLevelBox.h).
/// Gecko asks the font (nsLineLayout.cpp).
pub fn alignOf(tree: *const box_tree.Tree, index: Index, above: f64, below: f64) Align {
    var out: Align = .{};
    var at = index;
    var over = above;
    var under = below;
    while (true) {
        const b = tree.get(at);
        const style = b.style;
        const parent = if (b.parent != box_tree.none) tree.get(b.parent) else b;
        switch (style.vertical_align.kind) {
            .baseline => out.shift += besideBaseline(style, parent.style, b, over, under),
            .sub => out.shift += parent.style.font_size / 5 + 1,
            .super => out.shift -= parent.style.font_size / 3 + 1,
            .length => out.shift += besideBaseline(style, parent.style, b, over, under) - style_mod.resolveOr(style, style.vertical_align.length, style_mod.lineHeight(style, Font.of(style)), 0),
            .text_top => out.shift += over - Font.of(parent.style).ascent(),
            .text_bottom => out.shift += Font.of(parent.style).descent() - under,
            .middle => out.shift += (over - under - Font.of(parent.style).xHeight()) / 2,
            .top, .bottom => |edge| return .{ .from = if (edge == .top) .top else .bottom, .shift = out.shift, .edge = at, .extent = .{ .above = over, .below = under } },
        }
        if (parent.kind != .inline_box) return out;
        at = b.parent;
        if (parent.style.vertical_align.kind == .baseline and parent.style.vertical_align.baseline == .auto) continue;
        const m = tree.metricsOf(at);
        over = m.above;
        under = m.below;
    }
}

/// How far down box `box` of `style` in one of `outer` is, whose own baseline is `over` below its upper edge and `under` above its lower one, so that the baseline that it is aligned by is on the same
/// one of that (CSS Inline 3 4.2.2: "which baseline of the box is aligned to the corresponding baseline of its alignment context"; "the baseline keyword uses the dominant baseline choice of the
/// parent").
// inline: asked of each box on a line, and two that are of the same alphabetic baseline, nearly all, are done with its first comparison.
inline fn besideBaseline(style: *const LayoutStyle, outer: *const LayoutStyle, box: *const Box, over: f64, under: f64) f64 {
    // inline: nearly every box says nothing of it, and a line asks this of each
    if (style.vertical_align.baseline == .auto and outer.dominant_baseline == .auto and (outer.fonts == null or outer.fonts.?.faces[0].alphabetic == 0)) return 0;
    return baselinesApart(style, outer, box, over, under);
}

noinline fn baselinesApart(style: *const LayoutStyle, outer: *const LayoutStyle, box: *const Box, over: f64, under: f64) f64 {
    const which = if (style.vertical_align.baseline != .auto) style.vertical_align.baseline else outer.dominant_baseline;
    // HTML 15.4.3: "aligns the vertical middle of the element with the parent element's baseline", whatever the element is.
    if (which == .box_middle) return (over - under) / 2 - Font.of(outer).baseline(outer.dominant_baseline);
    const theirs = Font.of(outer).baseline(which);
    if (box.kind != .atomic_inline) return Font.of(style).baseline(which) - theirs;
    // One with lines of its own has theirs, in its font. (APPROXIMATION: that of the box itself, and not of what its line is in.)
    if (box.baselineOrNull() != null and box.replaced == .no) return Font.of(style).baseline(which) - theirs;
    // A.3, "Synthesizing Baselines for Atomic Inlines": from the margin box.
    const own: f64 = switch (which) {
        // (That of the box itself has been answered.)
        .auto, .box_middle => 0,
        .alphabetic, .ideographic, .text_bottom => -under,
        .middle, .central, .mathematical => (over - under) / 2,
        .hanging, .text_top => over,
    };
    return own - theirs;
}

/// A line's extent above and below its baseline, and the heights of its
/// top- and bottom-aligned subtrees (placed once the line's height is
/// known).
const Extent = struct {
    above: f64,
    below: f64,
    tall_top: f64 = 0,
    tall_bottom: f64 = 0,
    at_edges: AtEdges = .empty,

    /// Of a line that nothing stands on yet, and that has no strut.
    const nothing: Extent = .{ .above = -std.math.inf(f64), .below = -std.math.inf(f64) };

    /// Box `index` stands on the line, as `alignment` says and as high as `above`
    /// and `below` have it.
    fn add(self: *Extent, allocator: Allocator, tree: *const Tree, index: Index, alignment: Align, above: f64, below: f64) Allocator.Error!void {
        const over = above - alignment.shift;
        const under = below + alignment.shift;
        if (alignment.from == .baseline) {
            self.above = @max(self.above, over);
            self.below = @max(self.below, under);
            return;
        }
        var whole: Whole = .{ .above = over, .below = under };
        // (Nothing on this line is in an atomic inline.)
        if (index != alignment.edge or tree.get(index).kind == .inline_box) {
            const kept = try self.at_edges.getOrPut(allocator, alignment.edge);
            if (kept.found_existing) whole = .{ .above = @max(over, kept.value_ptr.above), .below = @max(under, kept.value_ptr.below) };
            kept.value_ptr.* = whole;
        }
        const tall = if (alignment.from == .top) &self.tall_top else &self.tall_bottom;
        tall.* = @max(tall.*, whole.above + whole.below);
    }
};

/// The baseline of a box aligned by `alignment` on `line`.
fn baselineOn(line: *const Line, alignment: Align) f64 {
    if (alignment.from == .baseline) return line.top + line.baseline + alignment.shift;
    const whole = line.at_edges.get(alignment.edge) orelse alignment.extent;
    return alignment.shift + if (alignment.from == .top) line.top + whole.above else line.top + line.height - whole.below;
}

/// An atomic inline's baseline from its top margin edge: its own
/// (`Box.baseline`) where it has one and is not one that scrolls (CSS 2 10.8.1; one
/// with `overflow: clip` keeps it, as in Chrome and Firefox, and one whose
/// `baseline-source` names it: `block.endsOnEdge`), else its bottom margin edge. A
/// button with no line in it stands on its content box's bottom edge, and a box to
/// tick that the page does not draw on its own, whatever its margins are.
///
/// On a line that goes by its middle (`LayoutStyle.letters`) what has no baseline stands on its own middle.
fn atomicBaseline(tree: *const Tree, index: Index) f64 {
    const a = tree.get(index);
    const outer = a.height + a.margin[top] + a.margin[bottom];
    if (tree.has_turned or tree.get(a.parent).style.letters != .along_lines) if (turnedBaseline(tree, index, outer)) |b| return b;
    if (block.endsOnEdge(tree, index)) return outer;
    if (a.baselineOrNull()) |b| return a.margin[top] + b;
    if (a.html_role.isButton() and a.replaced == .no) return a.margin[top] + a.height - a.border()[bottom] - a.padding[bottom];
    if (a.replaced == .checkbox or a.replaced == .radio) if (!a.style.appearance_none) return a.margin[top] + a.height;
    return outer;
}

/// That from the margin edge over it, on a line that goes by its middle or whose over side comes last; null on any other.
noinline fn turnedBaseline(tree: *const Tree, index: Index, outer: f64) ?f64 {
    const a = tree.get(index);
    const is_central = tree.get(a.parent).style.letters != .along_lines;
    const is_last = overIsLast(tree, index);
    if (!is_central and !is_last) return null;
    const own = if (block.endsOnEdge(tree, index)) null else a.baselineOrNull();
    const over = a.margin[if (is_last) bottom else top];
    if (own) |b| return over + if (is_last) a.height - b else b;
    return if (is_central) outer / 2 else outer;
}

/// Whether what is over the lines that box `index` is on lies behind them (`Turn.overIsLast`). All that stands on such a line is placed as on any other, from
/// the over side, and then seen from the first one (`Line.fromFirst`).
fn overIsLast(tree: *const Tree, index: Index) callconv(hot) bool {
    return tree.has_turned and tree.spaceOf(index).overIsLast();
}

/// Where the first line of block container `index` begins where it is trimmed (`text-box-trim`), from the baseline, and where its last one ends: the edges of its letters that
/// `text-box-edge` names, the one under them first where what is over the lines is behind them.
pub fn edgesOf(tree: *const Tree, index: Index) [2]f64 {
    const style = tree.get(index).style;
    const font = tree.fontOf(index);
    const over, const under = .{ font.over(style.text_box_over), font.under(style.text_box_under) };
    return if (overIsLast(tree, index)) .{ under, over } else .{ over, under };
}

/// Line breaking (CSS Text 3 5) into the bands beside the floats, a line at a
/// time from the top: each line is as wide as the room beside the floats that it
/// reaches down to, and as high as what stands on it, so the next one's top is
/// known.
///
/// "A line box is next to a float when there exists a vertical position that
/// satisfies all of these four conditions: (a) at or below the top of the line box,
/// (b) at or above the bottom of the line box, (c) below the top margin edge of the
/// float, and (d) above the bottom margin edge of the float" (CSS 2 9.5), so what
/// is on a line has a say in how wide it is. A line is built in the room that one
/// of the block's own letters has first. Where something on it makes it so high that a
/// float further down leaves it less, that has to have room in what is left: then
/// the line is built again in there, and else it ends before that, which begins the
/// next one or goes below the floats (`heldBy`). So have it Safari 27.3 (WebKit's
/// LineBuilder::adjustLineRectForCandidateInlineContent). In Chrome 160 and Firefox
/// 162 (Blink's InlineLayoutAlgorithm::Layout, Gecko's LineReflowStatus::RedoNextBand)
/// the whole line is built again beside the lower float, and what is left of it when
/// the high one has no room stays there: words alone, which reach down to no more
/// than the upper one, are away from that then, or below them both. How high the
/// line is, and not what stands on it, is what counts in the two, and here: Safari
/// leaves out what is below a picture on the baseline. (Read for the design; no code
/// taken.)
///
/// A float met in the content is placed at the top of the line it is met on
/// when it fits beside what stands on the line before it, the spaces that end it
/// not counted, and the line is built again beside it. "If there is not enough
/// horizontal room for the float, it is shifted downward" (CSS 2 9.5): then it
/// waits for the line's end and is placed below the line, and so are the floats
/// after it, which may be no higher (9.5.1 rule 5). Blink does so in
/// LineBreaker::ShouldPushFloatAfterLine, Gecko in BlockReflowState::AddFloat
/// (mBelowCurrentLineFloats), WebKit in LineBuilder::tryPlacingFloatBox (read
/// for the design; no code taken).
const Breaker = struct {
    ctx: *block.Context,
    /// The block container.
    index: Index,
    /// The formatting context's scratch arena: the lines.
    allocator: Allocator,
    available: block.Available,
    width: f64,
    line_estimate: f64,
    /// The block container's own strut.
    strut: Metrics,
    /// The block container wraps its lines (`text-wrap-mode: wrap`).
    wraps: bool,
    /// The block's lines begin at its right side.
    from_right: bool = false,
    /// It is a list item with nothing but lines in it: its marker is on the first,
    /// which is one for that (GitHub #1156).
    marked: bool = false,
    /// What the pictures of a marker beside it make of its first line.
    marker: ?box_tree.Marker = null,
    /// The letter that the lines begin with and that is as high as several (`initial-letter`), until it has its place.
    initial: Index = box_tree.none,
    /// There is a block between its lines.
    has_block: bool = false,
    /// Where its tabs stand, once there is one (`tabWidth`).
    tabs: ?text_metrics.Tabs = null,
    /// The inline boxes open at the end of the lines so far.
    open: std.ArrayList(Index) = .empty,
    /// Some inline box has its edges on each of its lines (`Collector.has_frames`).
    has_frames: bool = false,
    /// `Collector.mixes_fonts`.
    mixes_fonts: bool = false,
    /// Its style may have a line justified, or its words stand apart (`justify`).
    may_justify: bool = false,
    lines: std.ArrayList(Line) = .empty,
    indents: Indents = .{},
    /// `indents_next`: the lines so far end with one that a float has emptied, and the next has the first one's indent. `behind_break`: the next one is behind a forced break.
    indents_next: bool = false,
    behind_break: bool = false,
    /// What the lines so far come to.
    result: Lines = .{},
    /// What is asked of the first line and of the last one (`text-box-trim`), each until that has its place.
    trims: box_tree.Trims = .{},
    /// How much of the block's own letters' line is over the edge that the first line begins at, until that has its place: a float is beside what is below it.
    /// The float itself stays in the block: its "outer top may not be higher than the top of its containing block" (CSS 2 9.5.1 rule 4), so a picture there begins with the letters.
    /// (Safari 27.3. Chrome 160 and Firefox 162 have it where the line began before, above the block, and WPT css/css-inline/text-box-trim/out-of-flow-002.html with them.)
    lead: f64 = 0,
    /// The end of the last piece that makes a line, where that matters for them.
    last: usize = 0,
    /// The same with the blocks among them, and the container's own top margin,
    /// which the first one's may be a part of.
    stack: block.Stack,
    parent_top: *box_tree.Strut,
    /// That margin without any of theirs.
    own_top: box_tree.Strut = .{},
    /// The first line that a line-clamp container cuts off: that one and all after it.
    cut: ?usize = null,
    /// The directions that the lines run in, where some letters run the other way (`Collector.turns`).
    paragraphs: []const line_order.Paragraph = &.{},
    /// The styles of what is on the first line, where those are others.
    first: ?*first_line.Kept = null,
    /// `Collector.edges`, where there are any.
    edges: ?*const trims.Edges = null,
    /// So much less room than there is have the lines from number `narrow_from` on (`choose`), and there are no more than `most` made.
    narrow: f64 = 0,
    narrow_from: usize = 0,
    most: usize = std.math.maxInt(usize),

    /// What comes next, a line or a block, is after the last line that a line-clamp container shows, if `available` has one that is done with
    /// its lines: it is cut off (block.Clamp).
    fn meetsEnd(self: *Breaker) Allocator.Error!bool {
        const clamp = self.available.clamp orelse return false;
        if (clamp.left != 0) return false;
        if (self.cut == null) {
            const allocator = self.ctx.allocator;
            if (self.has_block) try self.stack.cutOff(allocator, clamp, self.index) else try clamp.ends.append(allocator, .{ .box = self.index, .end = self.result.lines_end });
            clamp.cuts = true;
            self.cut = self.lines.items.len;
        }
        return true;
    }

    /// All of `collector`'s pieces in lines, and these in their places: `lines` is what they come to.
    fn breakAll(self: *Breaker, collector: *Collector, index: Index, top_separated: bool, parent_top: *box_tree.Strut, lines: *Lines) Allocator.Error!void {
        try self.begin(collector, index, top_separated, parent_top);
        const chosen = collector.ctx.tree.get(index).style.text_wrap_style;
        if (chosen == .auto or !self.mayChoose(collector)) try self.breakLines(collector.pieces.items) else try self.choose(collector.pieces.items, chosen);
        try self.finish(collector, index);
        lines.* = self.result;
    }

    noinline fn begin(self: *Breaker, collector: *const Collector, index: Index, top_separated: bool, parent_top: *box_tree.Strut) Allocator.Error!void {
        const tree = collector.ctx.tree;
        const style = tree.get(index).style;
        self.* = .{
            .ctx = collector.ctx,
            .index = index,
            .allocator = collector.allocator,
            .available = collector.available,
            .width = collector.container_width,
            .line_estimate = style_mod.lineHeight(style, tree.fontOf(index)),
            .strut = tree.metricsOf(index),
            .wraps = style.text_wrap_mode == .wrap,
            .from_right = style.direction == .rtl,
            .marked = block.hasMarker(style) and collector.holds != .block and !columns.asksFor(style),
            .marker = tree.markerOn(index),
            .has_block = collector.holds == .block,
            .indents = .of(tree, index, collector.container_width),
            .stack = .{ .at_top = !top_separated, .trimming_start = style.margin_trim_block_start },
            .parent_top = parent_top,
            .own_top = parent_top.*,
            .paragraphs = collector.paragraphs.items,
            .has_frames = collector.has_frames,
            .mixes_fonts = collector.mixes_fonts,
            .may_justify = mayJustify(style),
            .edges = if (collector.edges.any()) collector.edges else null,
        };
        if (collector.available.trims.any()) self.beginTrimmed(collector.pieces.items);
        if (tree.initials.count() != 0) self.initial = initialOf(tree, collector.pieces.items) orelse box_tree.none;
        self.lines = try scratch_arena.list(Line, self.allocator, 8);
    }

    /// The first line is full, and those behind it have the block's own style. (What is `collector`'s now has the pieces of all of them.)
    noinline fn goOn(self: *Breaker, collector: *const Collector) void {
        const style = self.ctx.tree.get(self.index).style;
        self.line_estimate = style_mod.lineHeight(style, self.ctx.tree.fontOf(self.index));
        self.strut = self.ctx.tree.metricsOf(self.index);
        self.tabs = null;
        self.has_block = collector.holds == .block;
        self.has_frames = collector.has_frames;
        self.may_justify = mayJustify(style);
        self.mixes_fonts = self.mixes_fonts or collector.mixes_fonts;
        self.paragraphs = collector.paragraphs.items;
        self.edges = if (collector.edges.any()) collector.edges else null;
    }

    /// How wide tab `p` is that begins at `x`.
    noinline fn tabWidth(self: *Breaker, p: *const Piece, x: f64) f64 {
        if (self.tabs == null) {
            const style = self.ctx.tree.get(self.index).style;
            self.tabs = Font.of(style).tabsOf(style);
        }
        return tabsIn(self.ctx.tree, self.index, p.box, self.tabs.?).widthAt(x);
    }

    /// The styles are those of line `at`.
    fn styledAs(self: *const Breaker, at: usize) void {
        if (self.first) |first| first.setFor(self.ctx.tree, at);
    }

    /// Where the letters of the first line are, once they have their places.
    noinline fn areaOfFirst(self: *const Breaker, pieces: []const Piece) platform.Rect {
        const at = self.first.?.line;
        if (self.lines.items.len <= at) return .{};
        const line = &self.lines.items[at];
        if (!line.visible or line.block) return .{};
        var from = std.math.inf(f64);
        var to = -from;
        for (pieces[line.start..line.end]) |*piece| {
            // (What has no width has no place either on a line that runs both ways.)
            if (piece.skipped or piece.kind == .out_of_flow or piece.kind == .forced_break or piece.width == 0) continue;
            from = @min(from, piece.x);
            to = @max(to, piece.x + piece.width);
        }
        if (to <= from) return .{};
        self.styledAs(at);
        defer self.first.?.set(self.ctx.tree, false);
        const font: Font = .of(self.ctx.tree.get(self.index).style);
        return .{ .x = from, .y = line.top + line.baseline - font.ascent(), .width = to - from, .height = font.ascent() + font.descent() };
    }
    noinline fn beginTrimmed(self: *Breaker, pieces: []const Piece) void {
        self.trims = self.available.trims;
        if (self.trims.start) self.lead = (if (overIsLast(self.ctx.tree, self.index)) self.strut.below else self.strut.above) - edgesOf(self.ctx.tree, self.index)[0];
        if (!self.trims.end) return;
        self.last = pieces.len;
        while (self.last > 0 and pieces[self.last - 1].kind != .block and !shows(self.ctx.tree, &pieces[self.last - 1])) self.last -= 1;
    }

    /// `line`, which is seen and ends before piece `end`, begins and ends with its letters where that is asked of it (CSS Inline 3 6.2): "trim the block-start side of the first
    /// formatted line to the specified metric of its root inline box", whatever else makes the line high, and likewise its end. Where the line ends in the block. (A line lower than its
    /// letters grows to them, as in Chrome 160 and Firefox 162: "to the specified metric". Safari 27.3 takes from a line, and gives nothing. A box at the top of the line goes with that
    /// in the two, which is above the block then; Safari holds it to the block's edge.)
    noinline fn trimmed(self: *Breaker, line: *Line, end: usize) f64 {
        const edges = edgesOf(self.ctx.tree, self.index);
        const is_last = overIsLast(self.ctx.tree, self.index);
        const under = line.height - line.baseline;
        if (self.trims.start) {
            const cut = (if (is_last) under else line.baseline) - edges[0];
            line.top -= cut;
            line.cut[0] = cut;
            self.result.lines_end -= cut;
            if (self.result.baseline) |*baseline| baseline.* -= cut;
            self.trims.start = false;
            self.lead = 0;
        }
        const bottom_edge = line.top + line.height;
        // (The last one that a line-clamp container shows is the last: what it cuts off keeps its place.)
        const is_clamped = if (self.available.clamp) |clamp| clamp.left == 0 else false;
        if (!self.trims.end or (end < self.last and !is_clamped)) return bottom_edge;
        self.trims.end = false;
        const cut = (if (is_last) line.baseline else under) - edges[1];
        line.cut[1] = cut;
        self.result.lines_end -= cut;
        return bottom_edge - cut;
    }

    /// Every line has its height: what stands on it has its place, and the inline
    /// boxes their fragments.
    noinline fn finish(self: *Breaker, collector: *const Collector, index: Index) Allocator.Error!void {
        const pieces = collector.pieces.items;
        const lines = self.lines.items;
        const tree = self.ctx.tree;
        const cut = self.cut orelse lines.len;
        const in_flow = holdsMore(pieces);
        if (collector.holds == .block and tree.get(index).style.margin_trim_block_end) self.trimEnd(pieces);
        // One that is on a line and was met on none stands at the corner of its container, over what is there.
        if (builtin.mode == .debug) for (pieces) |*p| if (self.isWaitingFloat(p)) std.debug.panic("html_layout: a float that was put nowhere", .{});
        if (collector.turns) {
            var placing: line_order.Placing = .{ .ctx = self.ctx, .scratch = self.allocator, .index = index, .width = self.width, .pieces = pieces, .lines = lines, .in_flow = in_flow, .first = self.first, .edges = self.edges };
            try placing.all(collector.paragraphs.items);
            for (try tree.setLineTops(self.ctx.allocator, index, lines.len), lines) |*own, *line| own.* = line.top;
            if (tree.has_rubies) fillColumn(tree, self.index, placing.spans.items, lines);
            try keepFragments(self.ctx, self.allocator, placing.spans.items, lines, cut, self.first);
        } else {
            defer if (self.first) |first| first.set(self.ctx.tree, false);
            for (lines, 0..) |*line, i| {
                self.styledAs(i);
                try place(self.ctx, index, self.width, pieces, line, in_flow);
            }
            if (self.first) |first| first.set(self.ctx.tree, false);
            // The text of a control is asked for its lines, and for nothing else.
            if (self.ctx.lines_of_text) |out| try keepLines(&self.ctx.tree.given_text.?, pieces, lines, out) else {
                const spans = if (self.edges) |edges| try spansWithMarks(tree, self.allocator, pieces, lines, self.has_frames, edges) else try spansOf(tree, self.allocator, pieces, lines, self.has_frames, collector.has_tabs, null);
                if (tree.has_rubies) fillColumn(tree, self.index, spans, lines);
                try keepFragments(self.ctx, self.allocator, spans, lines, cut, self.first);
            }
        }
        if (cut < lines.len) for (pieces[lines[cut].start..]) |*p| switch (p.kind) {
            .atomic, .block => try tree.suppressed.put(self.ctx.allocator, p.box, 0),
            .out_of_flow => if (tree.get(p.box).out_of_flow.isFloat()) try tree.suppressed.put(self.ctx.allocator, p.box, 0),
            .word, .space, .open, .close, .forced_break, .word_break => {},
        };
        if (collector.holds == .block) {
            self.result.flow = self.stack.finish();
        }
        if (tree.has_columns) try self.keepBoxes(pieces);
    }

    /// Where each line is, in a tree with columns: one of these may end between two (columns.zig).
    noinline fn keepBoxes(self: *const Breaker, pieces: []const Piece) Allocator.Error!void {
        const general = self.ctx.allocator;
        const list = try general.alloc(columns.LineBox, self.lines.items.len);
        errdefer general.free(list);
        for (list, self.lines.items) |*own, *line| own.* = .{
            .top = line.top + line.cut[0],
            .bottom = line.top + line.height - line.cut[1],
            .baseline = if (!line.visible) std.math.nan(f64) else (if (overIsLast(self.ctx.tree, self.index)) line.height - line.baseline else line.baseline) - line.cut[0],
            .block = if (line.block) pieces[line.start].box else box_tree.none,
        };
        try self.ctx.tree.keepLineBoxes(general, self.index, list);
    }

    /// The band of a line whose top is `y` below the container's content
    /// box's top, and that reaches `reach` down from there: its left edge and
    /// right edge, from that content box.
    fn band(self: *const Breaker, y: f64, reach: f64) struct { f64, f64 } {
        return bandAt(&self.available, self.width, @max(0, reach - self.lead), y, self.from_right);
    }

    /// Where the line after `piece`, which ends a line, starts at the
    /// earliest, below the container's content box's top: HTML 15.3.4 maps
    /// <br clear> to `clear`, and CSS 2 9.5.2's note has an implementation
    /// that takes `clear` on an inline element move the next line box below
    /// the floats it names (those placed so far). 0 for any other piece.
    /// All three browsers do it after the <br>'s line, and a last <br> makes
    /// its block contain the floats: Blink's InlineLayoutAlgorithm::
    /// AddAnyClearanceAfterLine, Gecko's nsBlockFrame::PlaceLine
    /// (nsLineBox::FloatClearTypeAfter), WebKit's InlineFormattingUtils::
    /// logicalTopForNextLine. Blink reads the line's last item only, so a
    /// <br clear> that ends an inline box (`<b>x<br clear=all></b>`) clears
    /// nothing in Chrome; it does in Firefox and Safari, and here.
    fn cleared(self: *const Breaker, piece: *const Piece) f64 {
        if (piece.kind != .forced_break) return 0;
        const box = self.ctx.tree.get(piece.box);
        if (box.kind != .line_break or box.style.clear == .none) return 0;
        const floats = self.available.floats orelse return 0;
        return (floats.clearanceOfFloats(box.style.clear) orelse return 0) - self.available.bfc_y;
    }

    /// The first position below `y`, from the container's content box's top,
    /// where a line has more room, floats being beside it at `y`; null when
    /// none is.
    fn below(self: *const Breaker, y: f64) ?f64 {
        const floats = self.available.floats orelse return null;
        return block.goingDown(y, (floats.widerForLines(self.available.bfc_y + y) orelse return null) - self.available.bfc_y);
    }

    /// Since the last word or image on the line: an inline box began, with an edge there. The line needs room for that with what is before it,
    /// also where a space comes next, or a line break, and no letter (Blink's LineBreaker::HandleOpenTag has it at once; so do Gecko and WebKit).
    const Opened = struct {
        wide: bool = false,
        /// How wide the spaces are that collapse where the line ends.
        spaces: f64 = 0,
        /// A space came that is kept there, and hangs: the line may end behind the last of them, and not between two (UAX #14 LB7).
        hanging: bool = false,
        /// How far the line needs room for the last edge, without the spaces before that which collapse. One behind a space that hangs needs none: it goes over
        /// the end of the line with that (Chrome; in Firefox the line ends before the word all the same).
        needs: f64 = 0,
        /// Where the line could end before that word.
        last_break: ?usize = null,
        /// That word or image.
        content: ?usize = null,

        /// Where it may end before a space or a `<wbr>`.
        fn before(self: *const Opened, tree: *const Tree, pieces: []const Piece, last_break: ?usize) ?usize {
            const image = self.behind(tree, pieces, .atomic) orelse return last_break orelse self.behind(tree, pieces, .word);
            return @max(image, last_break orelse image);
        }

        /// Where it may end before a line break in the text: before the word or the image that this one comes behind, and not between the two, nor behind the
        /// spaces there (UAX #14 LB6; "intervening inline box boundaries [...] must be ignored", CSS Text 3 1.3). So it is in Safari; in Chrome and Firefox it may
        /// behind an image, which leaves a line with nothing but the edge where the line has no room for that. Behind a `<wbr>` it may: the three have it so.
        fn beforeBreak(self: *const Opened, tree: *const Tree, pieces: []const Piece, last_break: ?usize) ?usize {
            if (last_break) |at| if (pieces[at].kind == .word_break) return at;
            return self.last_break orelse self.behind(tree, pieces, .word);
        }

        /// The last content, if the line may end behind it whatever comes next: an image; and, where it can end nowhere else, a word whose letters may be
        /// parted (CSS Text 3 5.5), whose last one they are.
        fn behind(self: *const Opened, tree: *const Tree, pieces: []const Piece, kind: enum { atomic, word }) ?usize {
            const at = self.content orelse return null;
            const p = &pieces[at];
            if (p.kind != (if (kind == .atomic) PieceKind.atomic else .word)) return null;
            const style = tree.get(if (kind == .atomic) tree.get(p.box).parent else p.box).style;
            return if (style.text_wrap_mode == .wrap and (kind == .atomic or style.overflow_wrap != .normal)) at else null;
        }
    };

    /// Whether the line rather ends behind `p` than behind piece `last`, the best place before it: in no more boxes that avoid it.
    fn isBetter(pieces: []const Piece, last: ?usize, p: *const Piece) callconv(hot) bool {
        return p.avoided == 0 or p.avoided <= pieces[last orelse return true].avoided;
    }

    /// The width of what follows piece `at` up to the next place where the
    /// line may break: more of the same word.
    fn restOfWord(pieces: []const Piece, at: usize) f64 {
        var width: f64 = 0;
        for (pieces[at + 1 ..]) |*p| switch (p.kind) {
            .word, .atomic => {
                width += p.width;
                if (p.break_after) break;
            },
            .space => {
                if (p.break_after) break;
                width += p.width;
            },
            .open, .close => width += p.width + p.hyphen,
            .forced_break, .block, .word_break => break,
            .out_of_flow => {},
        };
        return width;
    }

    /// How wide the edges are that a word or an atomic inline at `at` has behind it, of the boxes that end there and of the empty ones between
    /// them (`endOfBoxes`): the line needs room for them too, or the word goes to the next one with them. Behind a space they may be out of the
    /// line, as the space is, but where nothing comes after it: what ends a paragraph is no space (CSS Text 3 4.1.2). So have it Chrome and Firefox.
    /// (An empty box behind that space takes no word with it, though: it is out of the line in Chrome, and on one of its own in Firefox. With a `<wbr>` behind it, it does.)
    fn edgesAfter(pieces: []const Piece, at: usize) f64 {
        const rest = pieces[at + 1 ..];
        // Nearly every word is followed by a space and another one.
        if (rest.len > 1 and rest[0].kind == .space and rest[1].kind == .word) return 0;
        var x: f64 = 0;
        // Those before a space, and all of them, but for the start of a box that something else is in.
        var before: f64 = 0;
        var all: f64 = 0;
        var begun: usize = 0;
        var spaced = false;
        // A box has begun behind the space.
        var apart = false;
        for (rest) |*p| {
            switch (p.kind) {
                .word, .atomic => return @max(0, before),
                .forced_break, .block => break,
                .space => {
                    if (!p.collapsible) return @max(0, before);
                    spaced = true;
                },
                .open => {
                    if (spaced and begun == 0) apart = true;
                    begun += 1;
                    x += p.width + p.hyphen;
                },
                .close => {
                    begun -|= 1;
                    x += p.width + p.hyphen;
                },
                .word_break => apart = false,
                .out_of_flow => {},
            }
            if (begun != 0) continue;
            if (!apart) all = x;
            if (!spaced) before = x;
        }
        return @max(0, all);
    }

    /// Whether the line may end right before the positioned box `p`, where it may end at all: not in a text that does not wrap, which goes on to the end of its box.
    fn mayPart(self: *const Breaker, p: *const Piece) bool {
        const tree = self.ctx.tree;
        return tree.get(tree.get(p.box).parent).style.text_wrap_mode == .wrap;
    }

    /// Whether a line break in the text is what comes behind the positioned box that is piece `at`.
    fn breaksNext(pieces: []const Piece, at: usize) bool {
        for (pieces[at + 1 ..]) |*p| switch (p.kind) {
            .forced_break => return true,
            .open, .close, .out_of_flow => {},
            .space => if (!p.collapsible) return false,
            .word, .atomic, .block, .word_break => return false,
        };
        return false;
    }

    /// Whether nothing of the word that piece `at` stands in comes after it.
    fn isLastOfWord(pieces: []const Piece, at: usize) bool {
        for (pieces[at + 1 ..]) |*p| switch (p.kind) {
            .word, .atomic => return false,
            .space => return p.break_after,
            .forced_break, .block, .word_break => return true,
            .open, .close, .out_of_flow => {},
        };
        return true;
    }

    fn isWaitingFloat(self: *const Breaker, p: *const Piece) bool {
        if (p.kind != .out_of_flow or p.placed) return false;
        const box = self.ctx.tree.get(p.box);
        return box.out_of_flow.isFloat();
    }

    /// How much of the line that float `index` stands beside is not the line's: nothing where its margin box has no height, as three browsers have it.
    fn takesOfLine(self: *const Breaker, index: Index, width: f64) f64 {
        const box = self.ctx.tree.get(index);
        return if (box.margin[top] + box.height + box.margin[bottom] > 0) width else 0;
    }

    /// How wide the float's margin box is. (`Collector` laid it out.)
    fn floatWidth(self: *const Breaker, index: Index) Allocator.Error!f64 {
        const box = self.ctx.tree.get(index);
        return box.margin[left] + box.width + box.margin[right];
    }

    fn placeFloat(self: *const Breaker, p: *Piece, y: f64) Allocator.Error!void {
        p.placed = true;
        var available = self.available;
        available.width = self.width;
        try block.placeFloat(self.ctx, p.box, &available, y, self.stack.at_top);
    }

    /// The initial letter that `pieces` begin with.
    noinline fn initialOf(tree: *const Tree, pieces: []const Piece) ?Index {
        for (pieces) |*p| switch (p.kind) {
            .atomic => return if (tree.initials.contains(p.box)) p.box else null,
            .word, .forced_break, .block, .word_break => return null,
            .space, .open, .close, .out_of_flow => {},
        };
        return null;
    }

    fn holdsBox(on_line: []const Piece, index: Index) bool {
        for (on_line) |*p| if (p.kind == .atomic and p.box == index) return true;
        return false;
    }

    /// "If the subsequent block starts with an initial letter [...] then it must clear the previous block's" (CSS Inline 3 7.9.2).
    noinline fn belowInitials(self: *const Breaker, y: f64) f64 {
        const floats = self.available.floats orelse return y;
        return @max(y, (floats.initialsEnd() orelse return y) - self.available.bfc_y);
    }

    /// How far down a line looks for floats at first: as far as a line of the block's own letters goes, or the initial letter that is on it.
    fn reachAtFirst(self: *const Breaker) f64 {
        return if (self.initial != box_tree.none) self.reachOfInitial(self.initial) else self.line_estimate;
    }

    noinline fn reachOfInitial(self: *const Breaker, index: Index) f64 {
        const own = self.ctx.tree.initials.get(index).?;
        const box = self.ctx.tree.get(index);
        const end = self.edgeBefore() - own.from_line + box.height - box.border()[top] - box.padding[top] + box.margin[top] + box.margin[bottom];
        return @max(end, own.sunk, self.line_estimate + own.raise);
    }

    /// How far the baseline of a line of the block's own letters is from the side where the lines begin.
    fn edgeBefore(self: *const Breaker) f64 {
        return if (overIsLast(self.ctx.tree, self.index)) self.strut.below else self.strut.above;
    }

    /// A line with the initial letter on it, `line`, begins as much further down as that is raised above it.
    /// (What is known of that letter is asked again where it gets its place, and stands in no frame of `run`, which goes on while the floats behind it are laid out: depth_test.zig.)
    noinline fn raiseFor(self: *const Breaker, line: *Line, on_line: []const Piece) void {
        if (!holdsBox(on_line, self.initial)) return;
        line.has_initial = true;
        // (What `text-box-trim` takes of the first line is all that is above its letters, and what is raised stands out of the block: so in Chrome 160, and in WPT css/css-inline/text-box-trim/
        // text-box-trim-initial-letter-start-001.html.)
        if (self.trims.start) return;
        line.is_raised = true;
        line.top += self.raiseOf(on_line);
    }

    fn raiseOf(self: *const Breaker, on_line: []const Piece) f64 {
        return @max(0, self.ctx.tree.initials.get(self.initial).?.raise - self.overRuby(on_line));
    }

    /// How much further up than the block's own letters' line the small texts of rubies go that stand on `on_line`.
    noinline fn overRuby(self: *const Breaker, on_line: []const Piece) f64 {
        const tree = self.ctx.tree;
        if (!tree.has_rubies or overIsLast(tree, self.index)) return 0;
        var over: f64 = 0;
        for (on_line) |*p| if (p.kind == .atomic and !p.skipped and ruby.baseOf(tree, p.box) != null) {
            over = @max(over, atomicBaseline(tree, p.box) - self.strut.above);
        };
        return over;
    }

    /// The initial letter, which is on `line`, has its place down the page, and the lines behind it go around it (CSS Inline 3 7.6.1).
    ///
    /// "If its size is greater than or equal to its sink, the initial letter is positioned to satisfy its under alignment, and then shifted by (sink - 1) x line-height [...] towards the block end. If its
    /// size is less than its sink, [it] is positioned to satisfy its over alignment." So its top is that of the capitals on the first of its lines in both. "Its position is not affected by line height
    /// inconsistencies introduced by the contents of the impacted line boxes", but the small text of a ruby, which goes up into what is raised, moves it down where that does not hold it. Its margin does
    /// move it down, and its border and padding do not (so in Chrome 160, and WPT css/css-inline/initial-letter has it so).
    ///
    /// Along the line it stands as the rest of that does, `text-align` too (7.8.1), and takes the lines behind it all that is before its end (Chrome 160; in Safari 27.3 it stays where the line begins).
    noinline fn placeInitial(self: *Breaker, line: *const Line, on_line: []const Piece) Allocator.Error!void {
        const tree = self.ctx.tree;
        const index = self.initial;
        const own = tree.initials.get(index).?;
        const over_ruby = self.overRuby(on_line);
        // (As it was before `text-box-trim` took of it.)
        const began = line.top + line.cut[0] - (if (line.is_raised) self.raiseOf(on_line) else 0);
        self.initial = box_tree.none;
        const box = tree.get(index);
        const begins = line.top + over_ruby;
        box.y = begins + self.edgeBefore() - own.raise - own.from_line - box.border()[top] - box.padding[top] + box.margin[top];
        const floats = self.available.floats orelse return;
        const ends = @max(box.y + box.height + box.margin[bottom], begins + own.sunk);
        if (ends <= began) return;
        const style = tree.get(self.index).style;
        const x = for (on_line) |*p| {
            if (p.kind == .atomic and p.box == index) break p.x + p.width - line.left;
        } else invariant.fail(@src(), "the letter is on the line that it is placed on");
        const at = self.available.bfc_x + line.left + aligned(style, self.from_right, line.room - (line.width - line.left), line.ends) - line.behind;
        // (What waits for a margin to move it is above this line.)
        try floats.moveTop(tree, self.ctx.allocator, self.available.bfc_y);
        floats.settle();
        try floats.addInitial(self.ctx.allocator, if (self.from_right) .right else .left, self.available.bfc_y + began, self.available.bfc_y + ends, if (self.from_right) at + (line.width - line.left) - x else at + x);
    }

    /// The lines of `pieces`, and the blocks between them. (On the stack while each of those is laid out: `breakTo` is not.)
    fn breakLines(self: *Breaker, pieces: []Piece) Allocator.Error!void {
        var at: usize = 0;
        while (try self.breakTo(pieces, &at)) {
            try self.placeBlock(pieces[at].box, at);
            self.result.height = self.stack.next();
            at += 1;
        }
    }

    /// `text-wrap-style` counts, for lines whose floats are where they are however the lines are broken: those that come before the first letter, and those of the blocks before.     /// text goes with the word that it stands behind. Chrome 160 leaves the lines as they are where a float is anywhere behind the first letter.)
    fn mayChoose(self: *const Breaker, collector: *const Collector) bool {
        if (!self.wraps or self.has_block or self.ctx.lines_of_text != null or self.initial != box_tree.none) return false;
        var begun = false;
        for (collector.pieces.items) |*p| switch (p.kind) {
            .out_of_flow => if (begun and self.ctx.tree.get(p.box).out_of_flow.isFloat()) return false,
            .word, .atomic, .forced_break => begun = true,
            else => {},
        };
        return true;
    }

    /// How it is before a line, so that the lines from there on can be made once more.
    const Before = struct {
        at: usize,
        line: usize,
        result: Lines,
        stack: block.Stack,
        open: []const Index,
        trims: box_tree.Trims,
        lead: f64,
        indents_next: bool,
        behind_break: bool,

        fn of(self: *const Breaker, at: usize) Allocator.Error!Before {
            return .{
                .at = at,
                .line = self.lines.items.len,
                .result = self.result,
                .stack = self.stack,
                .open = try self.allocator.dupe(Index, self.open.items),
                .trims = self.trims,
                .lead = self.lead,
                .indents_next = self.indents_next,
                .behind_break = self.behind_break,
            };
        }
    };

    /// The lines from `before` on, made anew: those from number `from` on have so much less room. `widths`: of all pieces as they were.
    fn again(self: *Breaker, pieces: []Piece, widths: []const f64, before: *const Before, from: usize, narrow: f64) Allocator.Error!void {
        for (pieces[before.at..], widths[before.at..]) |*p, width| {
            p.width = width;
            p.rare.may_stretch = false;
        }
        self.lines.items.len = before.line;
        dropping.all(&self.open);
        try self.open.appendSlice(self.allocator, before.open);
        self.result = before.result;
        self.stack = before.stack;
        self.trims = before.trims;
        self.lead = before.lead;
        self.indents_next = before.indents_next;
        self.behind_break = before.behind_break;
        self.narrow = narrow;
        self.narrow_from = from;
        var at = before.at;
        _ = try self.breakTo(pieces, &at);
    }

    /// The most lines that are balanced: CSS Text 4 5.3 lets a browser stop at ten. (Chrome does at six lines, Firefox at ten.)
    const most_balanced = 10;
    /// How many lines at the end `pretty` may move words between, and how much of its room the last one has then, as in Blink's ScoreLineBreaker.
    const most_moved = 4;
    const least_last = 1.0 / 3.0;

    /// `text-wrap-style: balance` and `pretty` (CSS Text 4 5.3): the lines are made as ever, and where they are not as asked, made again with less room, until that is the least (or
    /// the most) that leaves as many of them.
    ///
    /// `balance` is that of Blink's ParagraphLineBreaker (core/layout/inline/paragraph_line_breaker.cc at bb236b6ee, BSD-3-Clause, THIRD_PARTY_NOTICES.md), a search for the narrowest box with as many
    /// lines;
    /// WebKit's InlineContentConstrainer weighs every way to break them. For `pretty` Blink weighs the last four lines and WebKit all of a paragraph; Firefox 162 has it as `auto`.
    /// Here one line at the end gives a word away, or two, whichever leaves the least room empty: what is above stays where it was. (Followed: the search, and that `pretty` looks at the last lines alone. The code is Crane's own.)
    noinline fn choose(self: *Breaker, pieces: []Piece, how: LayoutStyle.TextWrapStyle) Allocator.Error!void {
        const widths = try self.allocator.alloc(f64, pieces.len);
        for (widths, pieces) |*width, *p| width.* = p.width;
        const shown = if (self.available.clamp) |clamp| clamp.left else 0;
        const start: Before = try .of(self, 0);
        try self.breakLines(pieces);
        const count = self.lines.items.len;
        // (Of lines that are cut off nobody sees the last one.)
        if (count < 2 or self.cut != null) return;
        // The tries are no lines of the container's.
        const clamp = self.available.clamp;
        self.available.clamp = null;
        self.most = count + 1;
        const from, const narrow = switch (how) {
            .auto => invariant.fail(@src(), "a line of `auto` is broken where it is full"),
            .balance => .{ 0, if (count <= most_balanced) try self.balanced(pieces, widths, &start, count) else 0 },
            .pretty => try self.pretty(pieces, widths, &start, count),
        };
        self.most = std.math.maxInt(usize);
        self.available.clamp = clamp;
        if (clamp) |it| it.left = shown;
        try self.again(pieces, widths, &start, from, narrow);
    }

    /// How much less room is the most with which there are no more than `count` lines.
    fn balanced(self: *Breaker, pieces: []Piece, widths: []const f64, start: *const Before, count: usize) Allocator.Error!f64 {
        // They cannot be so narrow that all of it has no room; a word that has none by itself is alone on its line whatever they are. (Beside a float a line has less room than below it.)
        var empty: f64 = 0;
        var sharing: f64 = 0;
        for (self.lines.items) |*line| if (line.width - line.left <= line.room) {
            empty += line.room - (line.width - line.left);
            sharing += 1;
        };
        if (sharing == 0) return 0;
        // (Nor may a line come below a float that they are beside: there it has more room, and there are fewer of them.)
        const lowest = bottomOf(self.lines.items);
        var most: f64 = 0;
        var too_much = @max(1, empty / sharing + 1);
        while (too_much - most > 1) {
            const middle = (most + too_much) / 2;
            try self.again(pieces, widths, start, 0, middle);
            (if (self.lines.items.len <= count and bottomOf(self.lines.items) < lowest + 0.5) &most else &too_much).* = middle;
        }
        return most;
    }

    fn bottomOf(lines: []const Line) f64 {
        const last = &lines[lines.len - 1];
        return last.top + last.height;
    }

    /// From which line on there is less room, and how much less, so that the last one is no word alone.
    fn pretty(self: *Breaker, pieces: []Piece, widths: []const f64, start: *const Before, count: usize) Allocator.Error!struct { usize, f64 } {
        const lines = self.lines.items;
        const room = lines[count - 1].room;
        const least = room * least_last;
        const nothing = .{ count, 0 };
        if (!isShort(&lines[count - 1], least)) return nothing;
        // The lines of its paragraph, which a line break may be before.
        var first = count - 1;
        while (first > 0 and count - first < most_moved and !lines[first - 1].ends) first -= 1;
        if (first == count - 1) return nothing;
        var best: struct { usize, f64 } = nothing;
        var least_empty = std.math.inf(f64);
        // (As it was before the first of them.)
        const most = self.most;
        self.most = first;
        if (first != 0) try self.again(pieces, widths, start, 0, 0);
        self.most = most;
        const before: Before = if (first == 0) start.* else try .of(self, self.lines.items[first - 1].end);
        for (first..count - 1) |from| {
            var too_little: f64 = 0;
            var enough: f64 = room;
            while (enough - too_little > 1) {
                const middle = (enough + too_little) / 2;
                try self.again(pieces, widths, &before, from, middle);
                const made = self.lines.items;
                (if (made.len > count or !isShort(&made[made.len - 1], least)) &enough else &too_little).* = middle;
            }
            try self.again(pieces, widths, &before, from, enough);
            const made = self.lines.items;
            if (made.len != count or isShort(&made[count - 1], least)) continue;
            var empty: f64 = 0;
            for (made[first .. count - 1]) |*line| {
                const rest = @max(0, line.left + line.room - line.width);
                empty += rest * rest;
            }
            if (empty >= least_empty) continue;
            least_empty = empty;
            best = .{ from, enough };
        }
        return best;
    }

    fn isShort(line: *const Line, least: f64) bool {
        return line.width - line.left < least;
    }

    /// The lines from piece `begun` up to the next block, which that is then. False at the end.
    noinline fn breakTo(self: *Breaker, pieces: []Piece, begun: *usize) Allocator.Error!bool {
        var start = begun.*;
        var y = self.result.height;
        // The first line that something is on has the indent.
        var indents = start == 0 or self.indents_next;
        defer self.indents_next = indents and start != 0;
        // How far down it looks for floats, and the piece that it ends before, as that has no room on it (`heldBy`): at one place the first grows and the
        // second is an earlier one each time that it is built again.
        if (self.initial != box_tree.none) y = self.belowInitials(y);
        var reach = self.reachAtFirst();
        var without = pieces.len;
        var top_of_these = y;
        while (start < pieces.len and pieces[start].kind != .block and self.lines.items.len < self.most) {
            const narrow = if (self.lines.items.len >= self.narrow_from) self.narrow else 0;
            const indent = if (indents) self.indents.first else if (self.behind_break) self.indents.behind_break else self.indents.other;
            // The edges of the boxes that the line begins in and that have them on each of their lines: it begins behind the first ones, and has room for the others.
            const frames = if (self.has_frames) framesOf(self.ctx.tree, self.open.items) else [2]f64{ 0, 0 };
            const from = indent + frames[0];
            var band_left: f64 = undefined;
            var band_right: f64 = undefined;
            var end: usize = pieces.len;
            // Floats of the line wait for its end.
            var floats_wait = false;
            // A float was placed beside what stood on the line before it.
            var stays = false;
            // One left no room for the next word, and nothing is on the line.
            var emptied = false;
            // The positioned box that the next line begins with.
            var next: usize = pieces.len;
            // A float placed while the line is built shortens the line it
            // is on too: the line is built again in its new band.
            line: while (true) {
                if (y != top_of_these) {
                    top_of_these = y;
                    reach = self.reachAtFirst();
                    without = pieces.len;
                }
                band_left, band_right = self.band(y, reach);
                band_right -= narrow;
                floats_wait = false;
                var x: f64 = band_left + from + frames[1];
                var has_content = false;
                var last_break: ?usize = null;
                // The last letter of a long word that the line may end with.
                var last_split: ?usize = null;
                // A soft hyphen where there is no room for the hyphen: the line
                // ends there rather than nowhere.
                var last_hyphen: ?usize = null;
                // A word is begun and may not end where the line is now.
                var in_word = false;
                // The spaces since the last content, which the line may end in.
                var spaces: f64 = 0;
                var opened: Opened = .{};
                var i = start;
                end = pieces.len;
                while (i < pieces.len) : (i += 1) {
                    const p = &pieces[i];
                    p.skipped = false;
                    if (i == without) {
                        if (has_content) if (last_break orelse last_split orelse last_hyphen) |at| {
                            end = at + 1;
                            break;
                        };
                        if (self.below(y)) |lower| {
                            if (!has_content) if (self.beforeFloat(pieces[start..i])) |count| {
                                end = start + count;
                                emptied = true;
                                break;
                            };
                            y = lower;
                            continue :line;
                        }
                        // (Nothing is further down: it stays.)
                        reach = std.math.floatMax(f64);
                        without = pieces.len;
                    }
                    switch (p.kind) {
                        .forced_break, .block => {
                            // (The spaces before them collapse or hang, whatever edges are behind those.)
                            const has_no_room = opened.wide and opened.needs > band_right + grain;
                            if (if (has_no_room) opened.beforeBreak(self.ctx.tree, pieces, last_break) orelse last_split orelse last_hyphen else null) |at| {
                                end = at + 1;
                                break;
                            }
                            if (has_no_room and !has_content and !stays) if (self.roomBelow(y, band_left, band_right)) |lower| {
                                y = lower;
                                continue :line;
                            };
                            p.x = x;
                            end = if (p.kind == .block) i else i + 1;
                            break;
                        },
                        .space => {
                            if (p.rare.tab) p.width = self.tabWidth(p, x);
                            if (p.collapsible and !has_content) {
                                p.skipped = true;
                                p.x = x;
                                continue;
                            }
                            if (opened.wide and !opened.hanging and x - spaces > band_right + grain) if (opened.before(self.ctx.tree, pieces, last_break) orelse last_split orelse last_hyphen) |at| {
                                end = at + 1;
                                break;
                            };
                            // (What neither collapses nor hangs, in a `white-space: pre` on lines that wrap, needs its room as a letter does.)
                            if (!p.collapsible and !p.hangs and has_content and x + p.width > band_right + grain) if (last_break orelse last_split orelse last_hyphen) |at| {
                                end = at + 1;
                                break;
                            };
                            p.x = x;
                            x += p.width;
                            if (!p.collapsible) has_content = true;
                            if (p.hangs) opened.hanging = true;
                            if (p.collapsible or p.hangs) spaces += p.width;
                            if (p.collapsible) opened.spaces += p.width;
                            if (p.break_after) {
                                if (isBetter(pieces, last_break, p)) last_break = i;
                                in_word = false;
                            }
                        },
                        .open, .close => {
                            p.x = x;
                            const width = p.width + p.hyphen;
                            x += width;
                            if (width != 0) {
                                spaces = 0;
                                if (!opened.hanging) {
                                    if (p.kind == .open) opened.wide = true;
                                    opened.needs = x - opened.spaces;
                                }
                            }
                        },
                        .out_of_flow => {
                            // A positioned box is on the next line where this one is too full and may end before it (Chrome and Firefox; before a line break it is on
                            // this one in Chrome, as the break is).
                            if (x - spaces > band_right + grain and !self.ctx.tree.get(p.box).out_of_flow.isFloat() and self.mayPart(p) and !breaksNext(pieces, i)) if (opened.before(self.ctx.tree, pieces, last_break)) |at| {
                                end = at + 1;
                                next = i;
                                break;
                            };
                            p.x = x;
                            if (!self.isWaitingFloat(p)) continue;
                            const width = try self.floatWidth(p.box);
                            // (An edge is on the line before the float as a letter is.)
                            // (Nor do the spaces before an edge count: Chrome and Firefox.)
                            const needs = x - @max(spaces, opened.spaces) + width;
                            var fits = !(has_content or opened.wide) or (!floats_wait and needs <= band_right + 0.001);
                            // In a word that goes to the next line, the float
                            // goes with it. One behind its last letter goes below
                            // the line where there is no room for it and the edges
                            // that the word has there. (A line that does not wrap is one word with the spaces in it.)
                            if (in_word and isLastOfWord(pieces, i)) {
                                fits = fits and needs + edgesAfter(pieces, i) <= band_right + grain;
                            } else if (in_word) if (last_break) |at| {
                                const beside = if (fits) self.takesOfLine(p.box, width) else 0;
                                if (x + beside + restOfWord(pieces, i) > band_right + grain) {
                                    end = at + 1;
                                    break;
                                }
                            };
                            if (fits) {
                                // (The line has its place before the float has: what stands on it may take it further down, and "the outer top of a floating
                                // box may not be higher than the top of any line-box containing a box generated by an element earlier in the source
                                // document", 9.5.1 rule 6. One that has its own place further down, below another float, has it beside this line, and is
                                // "as high as possible", rule 8. So it is in Firefox and Safari; Chrome puts that below the line.)
                                if (has_content) {
                                    const is_first = self.lines.items.len == 0;
                                    if (self.leavesLess(y, reach, try self.heightOf(pieces[start..i], is_first), band_left, band_right + narrow)) {
                                        switch (try self.heldBy(pieces, start, i, y, reach, band_left, band_right + narrow, is_first)) {
                                            .reach => |further| reach = further,
                                            .without => |at| without = at,
                                        }
                                        continue :line;
                                    }
                                }
                                if (has_content or opened.wide) stays = true;
                                try self.placeFloat(p, y);
                                continue :line;
                            }
                            floats_wait = true;
                        },
                        .word, .atomic => {
                            const is_rare = p.rare != Piece.Rare{};
                            if (is_rare and p.rare.tab) p.width = self.tabWidth(p, x);
                            // (A mark is as wide as it is behind what is before it on this line: trims.zig. Only a piece that has one asks for it, here and where it may be the last one.)
                            if (is_rare and p.rare.marks) self.marksStand(p, !has_content, indents or self.behind_break);
                            // CSS 2 9.5: "If a shortened line box is too small
                            // to contain any content, then the line box is
                            // shifted downward (and its width recomputed) until
                            // either some content fits or there are no more
                            // floats present." The three browsers do it in a
                            // block that wraps its lines, for the whole word -
                            // but for a float met on the line: "Any content in
                            // the current line before a floated box is reflowed
                            // in the same line on the other side of the float."
                            const edges = edgesAfter(pieces, i);
                            if (!has_content and !stays and self.wraps and band_right - band_left < self.width - 0.001) {
                                // (With the hyphen that it ends with where no more of its word stands beside it.)
                                const word = x + p.width + if (p.break_after) edges + (if (p.hyphen != 0) @min(p.hyphen, restOfWord(pieces, i)) else 0) else restOfWord(pieces, i);
                                if (word > band_right + grain) if (self.below(y)) |lower| {
                                    if (self.beforeFloat(pieces[start..i])) |count| {
                                        end = start + count;
                                        emptied = true;
                                        break;
                                    }
                                    y = lower;
                                    continue :line;
                                };
                            }
                            if (has_content and x + p.width + edges > band_right + grain) if (last_break orelse last_split orelse last_hyphen) |at| {
                                // (What `text-autospace` puts behind it is not there where the line ends with it.)
                                const fits_as_last = self.fitsAsLast(pieces, i, x + p.width + edges, band_right + grain);
                                if (!fits_as_last) {
                                    end = at + 1;
                                    break;
                                }
                            };
                            p.x = x;
                            x += p.width;
                            has_content = true;
                            spaces = 0;
                            opened = .{ .last_break = last_break, .content = i };
                            in_word = true;
                            if (is_rare and p.rare.splits) last_split = i;
                            if (p.break_after) {
                                const more = if (p.hyphen != 0) p.hyphen else p.gives;
                                if (more != 0 and self.endsBeyond(pieces, i, x + more + edges, band_right + grain)) last_hyphen = i else if (isBetter(pieces, last_break, p)) last_break = i;
                                in_word = false;
                            }
                        },
                        .word_break => {
                            if (opened.wide and x - spaces > band_right + grain) if (opened.before(self.ctx.tree, pieces, last_break) orelse last_split orelse last_hyphen) |at| {
                                end = at + 1;
                                break;
                            };
                            p.x = x;
                            has_content = true;
                            if (isBetter(pieces, last_break, p)) last_break = i;
                            in_word = false;
                        },
                    }
                } else {
                    end = pieces.len;
                    if (opened.wide and !has_content and !stays and opened.needs > band_right + grain) if (self.roomBelow(y, band_left, band_right)) |lower| {
                        y = lower;
                        continue :line;
                    };
                }
                break :line;
            }
            const last = &pieces[end - 1];
            // One that ends at a soft hyphen, and not where the text does.
            const hyphenated = end < pieces.len and last.kind == .word and last.break_after and last.hyphen > 0;
            const last_word: ?usize = if (hyphenated) end - 1 else null;
            const unhyphenated = last.width;
            if (hyphenated or end < pieces.len and last.kind == .word and last.break_after and last.hyphen < 0) last.width += last.hyphen;
            if (end < pieces.len) last.width += last.gives;
            const as_last = last.width;
            // (An empty box can be what has no room on it.)
            end = @min(self.endOfBoxes(pieces, end, next, band_right), without);
            // (It was for the choice of its end alone.)
            band_right += narrow;
            const on_line = pieces[start..end];
            if (self.edges != null) self.endsInMark(on_line, band_left + from + frames[1], band_right + grain);
            // A space ending the line hangs: it is not measured (4.1.2),
            // whatever inline boxes end or are empty after it.
            var j = on_line.len;
            while (j > 0) : (j -= 1) {
                const p = &on_line[j - 1];
                if (p.kind == .space and (p.collapsible or p.rare.trims)) {
                    p.skipped = true;
                    continue;
                }
                switch (p.kind) {
                    .open, .close, .out_of_flow, .forced_break, .word_break => continue,
                    else => break,
                }
            }
            // Re-measure the line's pieces up to `end` (a break moved some).
            var line: Line = .{ .start = start, .end = end, .width = measure(on_line, band_left + from), .left = band_left, .room = band_right - band_left, .indent = indent, .top = y, .hyphenated = last_word, .emptied = emptied };
            if (self.has_frames) {
                line.width += frames[1];
                for (on_line) |*p| if (p.kind == .open or p.kind == .close) {
                    line.width += p.hyphen;
                };
            }
            const is_first = self.lines.items.len == 0 and !emptied;
            if (self.initial != box_tree.none) self.raiseFor(&line, on_line);
            if (!try self.stand(&line, on_line, is_first, reach, band_left, band_right)) {
                switch (try self.heldBy(pieces, start, end, y, reach, band_left, band_right, is_first)) {
                    .reach => |further| reach = further,
                    .without => |at| without = at,
                }
                // (A mark is set anew when it comes onto the line again.)
                if (last.rare.marks) last.width -= as_last - unhyphenated else last.width = unhyphenated;
                continue;
            }
            reach = if (line.has_initial) self.line_estimate else self.reachAtFirst();
            without = pieces.len;
            // (The end of the text is as a line break in it.)
            const wrapped = end < pieces.len and last.kind != .forced_break and pieces[end].kind != .block;
            if (behindLine(on_line)) |behind| if (wrapped or behind[1] or line.width > band_right) self.hang(&line, on_line, band_left + from, behind[0], wrapped or behind[1]);
            line.ends = !wrapped;
            self.justify(&line, on_line, band_left + from);
            // One that nothing is on has no height, so that what is beside it is at its top alone: it may have been put where a whole line has room.
            if (!line.visible) if (self.available.floats) |floats| if (floats.count != 0) {
                const own_left, const own_right = bandAt(&self.available, self.width, 0, y, self.from_right);
                line.left = own_left;
                line.room = own_right - own_left;
                line.width = measure(on_line, own_left + from);
            };
            if (line.visible and self.trims.any()) y = self.trimmed(&line, end) else y = line.top + line.height;
            if (line.has_initial) try self.placeInitial(&line, on_line);
            try self.lines.append(self.allocator, line);
            if (floats_wait) for (on_line) |*p| {
                if (self.isWaitingFloat(p)) try self.placeFloat(p, y);
            };
            // A <br clear> ends the line's extent below the floats it names:
            // the next line starts there, and a last one makes the container
            // contain them.
            y = @max(y, self.cleared(last));
            if (line.visible or y > self.stack.next()) {
                // No margin of a block behind it moves what is above it.
                if (self.stack.at_top and self.has_block) if (self.available.floats) |floats| {
                    try floats.moveTop(self.ctx.tree, self.ctx.allocator, self.available.bfc_y);
                    floats.settle();
                };
                self.stack.cursor = y;
                self.stack.pending = .{};
                self.stack.held = false;
                self.stack.at_top = false;
                self.stack.collapses_through = false;
                self.stack.trimming_start = false;
            }
            indents = indents and emptied;
            if (!emptied) self.behind_break = last.kind == .forced_break;
            start = end;
        }
        begun.* = start;
        self.result.height = y;
        return start < pieces.len;
    }

    /// Block-level `child` of an inline box, piece `at`, has the next line.
    fn placeBlock(self: *Breaker, child: Index, at: usize) Allocator.Error!void {
        self.indents_next = false;
        var available = self.available;
        available.width = self.width;
        // (Its own first line is the first here, and its last one the last: a block in an inline box is as one beside it.)
        available.trims = .{ .start = self.trims.start, .end = self.trims.end and at + 1 >= self.last };
        self.trims.start = false;
        self.lead = 0;
        if (try self.meetsEnd()) available.clamp = null;
        try block.placeChild(self.ctx, child, &available, self.parent_top, &self.stack);
        self.available.bfc_y = available.bfc_y;
        return self.blockPlaced(child, at);
    }

    /// `margin-trim: block-end`: "the block-end margin of its last block-level child" is discarded and those that are one with it (CSS Box 4 3.3.1), also where the
    /// blocks are in an inline box, as in Chrome 160 and Safari 27.3; Firefox 162 has no margin-trim. Those behind the last one with content have no room below it then.
    noinline fn trimEnd(self: *Breaker, pieces: []const Piece) void {
        self.stack.trimEnd(self.parent_top, self.own_top);
        if (self.stack.at_top) return;
        var at = self.lines.items.len;
        while (at > 0) : (at -= 1) {
            const line = &self.lines.items[at - 1];
            if (!line.block) {
                if (line.visible) break;
                continue;
            }
            const child = self.ctx.tree.get(pieces[line.start].box);
            if (!child.flags.collapses_through) break;
            child.y = self.stack.cursor;
            line.top = child.y;
        }
    }

    /// `child` has its place: its line.
    noinline fn blockPlaced(self: *Breaker, child: Index, at: usize) Allocator.Error!void {
        const c = self.ctx.tree.get(child);
        const asked = self.available.baseline;
        if (self.cut == null and (self.result.baseline == null or asked != .first)) if (block.baselineGiven(self.ctx.tree, child, asked)) |b| {
            self.result.baseline = c.y + b;
        };
        try self.lines.append(self.allocator, .{ .start = at, .end = at + 1, .width = self.width, .room = self.width, .top = c.y, .height = c.height, .visible = true, .block = true });
    }

    /// Where the line that breaks before piece `at` ends: after the inline boxes
    /// that end there, and after the empty ones. A line breaks between two
    /// characters (CSS Text 3 5.1), and nothing says on which side of the break
    /// the edges between them are: the three browsers have them on the line
    /// before it, but for an empty box after a forced break. An inline box that
    /// begins there and has content begins on the next line. A float is no content,
    /// but a positioned box is; one that stands there alone is on the line before it
    /// as an empty box is, in Chrome, and in Firefox where no letter follows.
    /// (Behind a space that goes over the end of the line, `right_end`, it is on the next one in both.) And an inline box begins on the line before it with a positioned
    /// box in it that white space stands before, `B <a> <i></i> text</a>`, in all three: what is behind that space is behind the line's end. Piece `next` is there in any case: a positioned box that
    /// this line has no room for (`breakTo`).
    fn endOfBoxes(self: *const Breaker, pieces: []const Piece, at: usize, next: usize, right_end: f64) usize {
        const forced = pieces[at - 1].kind == .forced_break;
        var end = at;
        var begun: usize = 0;
        for (pieces[at..@max(at, next)], at..) |*p, i| switch (p.kind) {
            .open => if (forced) break else {
                begun += 1;
            },
            .close => {
                begun -|= 1;
                if (begun == 0) end = i + 1;
            },
            .out_of_flow => {
                // (A float behind a forced break is on the next line, which begins at it, and so is what ends behind it.)
                if (forced) break;
                if (!self.ctx.tree.get(p.box).out_of_flow.isFloat()) {
                    const behind_space = begun != 0 and p.rare.behind_space and self.mayPart(p);
                    if (!behind_space and (begun != 0 or (self.mayPart(p) and p.x > right_end + grain))) break;
                    begun = 0;
                    end = i + 1;
                }
            },
            else => break,
        };
        return end;
    }

    /// Where a line that has nothing but an edge on it goes from `y`, beside floats that leave it no room between `band_left` and `band_right`: below them, as a word
    /// does; null where none are beside it.
    fn roomBelow(self: *const Breaker, y: f64, band_left: f64, band_right: f64) ?f64 {
        return if (self.wraps and band_right - band_left < self.width - 0.001) self.below(y) else null;
    }

    /// How many of `pieces`, which begin a line and are before a word that has no room beside a float among them, are on a line of their own: those up to
    /// the float, and what ends or is empty behind it. Nothing is on that line, so it has no height, and what it has is at the float's top: an anchor
    /// before a picture that is as wide as its text is there and not under it. (Chrome and Firefox; a line may end behind a float.) Null where no float
    /// is among them, or nothing that has a place there.
    fn beforeFloat(self: *const Breaker, pieces: []const Piece) ?usize {
        const tree = self.ctx.tree;
        var count: usize = 0;
        var begun: usize = 0;
        for (pieces, 1..) |*p, n| switch (p.kind) {
            .open => begun += 1,
            .close => {
                begun -|= 1;
                if (count != 0 and begun == 0) count = n;
            },
            // (One that waits is on another line, so nothing before it alone is parted from what comes behind it.)
            .out_of_flow => if (tree.get(p.box).out_of_flow.isFloat()) {
                if (!p.placed and count == 0) return null;
                count = n;
                begun = 0;
            } else if (count != 0 and begun == 0) {
                count = n;
            },
            else => {},
        };
        for (pieces[0..count]) |*p| switch (p.kind) {
            .open => if (isSeenEmpty(tree, p.box)) return count,
            .close => return count,
            .out_of_flow => if (!tree.get(p.box).out_of_flow.isFloat()) return count,
            else => {},
        };
        return null;
    }

    /// Piece `p` comes onto a line, and has a mark (`trims.Edges.stand`).
    noinline fn marksStand(self: *const Breaker, p: *Piece, starts: bool, is_first: bool) void {
        if (self.edges) |edges| edges.stand(p, starts, is_first);
    }

    /// How much less room piece `i` may have for a mark that it ends with, if a line may end with it.
    noinline fn marksGive(self: *const Breaker, pieces: []const Piece, i: usize) f64 {
        const p = &pieces[i];
        const edges = self.edges orelse return 0;
        return if (p.rare.marks and (p.break_after or endsText(pieces, i))) edges.givesAtEnd(p) else 0;
    }

    /// Whether piece `i`, which goes as far as `to` and so beyond `most`, does not where the line ends with it: with what it is less wide by then.
    fn fitsAsLast(self: *const Breaker, pieces: []const Piece, i: usize, to: f64, most: f64) callconv(hot) bool {
        const p = &pieces[i];
        if (p.rare.marks) {
            const gives = self.marksGive(pieces, i);
            if (gives != 0) return to + @min(p.hyphen, 0) - gives <= most;
        }
        return p.hyphen < 0 and p.break_after and to + p.hyphen <= most;
    }

    /// Whether it goes beyond that where the line ends with it, with the hyphen or the room behind it that is in `to`.
    fn endsBeyond(self: *const Breaker, pieces: []const Piece, i: usize, to: f64, most: f64) callconv(hot) bool {
        return to - (if (pieces[i].rare.marks) self.marksGive(pieces, i) else 0) > most;
    }

    /// Whether nothing but edges and what floats or is positioned stands behind piece `i` on the last line of its text.
    fn endsText(pieces: []const Piece, i: usize) bool {
        return for (pieces[i + 1 ..]) |*piece| switch (piece.kind) {
            .open, .close, .out_of_flow => {},
            .space => if (!piece.collapsible) break false,
            .forced_break, .block => break true,
            .word, .atomic, .word_break => break false,
        } else true;
    }

    /// The line that `on_line` is ends, and the mark that is the last thing on it is as wide as it is there (trims.zig): `right` is where there is no more room.
    noinline fn endsInMark(self: *const Breaker, on_line: []Piece, left_: f64, right_: f64) void {
        const edges = self.edges orelse return;
        var width = left_;
        for (on_line) |*piece| if (!piece.skipped and piece.kind != .forced_break) {
            width += piece.width + if (piece.kind == .open or piece.kind == .close) piece.hyphen else 0;
        };
        var i = on_line.len;
        while (i > 0) : (i -= 1) {
            const piece = &on_line[i - 1];
            switch (piece.kind) {
                .open, .close, .out_of_flow, .forced_break => {},
                .space => {
                    if (!piece.collapsible) return;
                    if (!piece.skipped) width -= piece.width;
                },
                .word => return if (piece.rare.marks) edges.end(piece, right_ - width),
                .atomic, .word_break, .block => return,
            }
        }
    }

    /// Puts the pieces of a line one after the other from `from`: where they
    /// end.
    fn measure(on_line: []Piece, from: f64) f64 {
        var x = from;
        for (on_line) |*p| {
            p.x = x;
            if (!p.skipped and p.kind != .forced_break) x += p.width;
        }
        return x;
    }

    /// The width of the preserved spaces that end a line, whatever inline boxes end or are empty behind them, and whether they hang before a line break too; null without one.
    fn behindLine(on_line: []const Piece) ?struct { f64, bool } {
        var width: ?struct { f64, bool } = null;
        var i = on_line.len;
        while (i > 0) : (i -= 1) switch (on_line[i - 1].kind) {
            .space => {
                const p = &on_line[i - 1];
                if (p.skipped) continue;
                // (A space that collapses is behind one that does not here, and hangs with it.)
                if (!p.hangs and !(p.collapsible and width != null)) break;
                const before = if (width) |own| own[0] else 0;
                // (By itself: what is assigned to is written before it is read again.)
                const always = if (width) |own| own[1] else p.rare.hangs_always;
                width = .{ before + p.width, always };
            },
            .open, .close, .out_of_flow, .forced_break, .word_break => {},
            else => break,
        };
        return width;
    }

    /// CSS Text 4 4.3.2, phase II, of the spaces that end `line` under `pre-wrap`, `spaces` wide: "the UA must (unconditionally) hang this
    /// sequence, unless the sequence is followed by a forced line break, in which case it must conditionally hang the sequence instead. It may
    /// also visually collapse the character advance widths of any that would otherwise overflow." So a line that is `wrapped` behind them is set
    /// without them, and one that ends with a line break, or the text, with as many of them as it has room for. The three browsers do so
    /// (Blink's InlineLayoutAlgorithm::ApplyTextAlign, Gecko's nsLineLayout::TextAlignLine, WebKit's InlineFormattingUtils::
    /// horizontalAlignmentOffset; read for the design, no code taken).
    ///
    /// What the line has no room for then they give up, from the last one back, as Gecko's do: they are in no text rectangle there, and nothing
    /// scrolls to them. (Blink and WebKit leave their width in the rectangles and out of the scroll size. Gecko does not ask where the line is
    /// set: what is to the right of the line's end there makes the block scroll.)
    fn hang(self: *const Breaker, line: *Line, on_line: []Piece, from: f64, spaces: f64, wrapped: bool) void {
        const right_edge = line.left + line.room;
        var rest = line.width - right_edge;
        if (wrapped) {
            line.width -= spaces;
            const style = self.ctx.tree.get(self.index).style;
            const rtl = self.runsLeft(line.start);
            const slack = right_edge - line.width;
            const shift = aligned(style, rtl, slack, false);
            // The room on the side that the line runs to.
            const room = @min(spaces, @max(0, if (rtl) shift else slack - shift));
            line.behind = if (rtl) room else 0;
            rest = spaces - room;
            if (rest <= 0) return;
        }
        var i = on_line.len;
        // (Neither does a space between two of them.)
        var before_one = false;
        while (i > 0 and rest > 0) : (i -= 1) {
            const p = &on_line[i - 1];
            switch (p.kind) {
                .space => {
                    if (p.skipped) continue;
                    if (!p.hangs and !p.collapsible) break;
                    const given = @min(rest, p.width);
                    // (An ideographic space keeps its width in all three: what is behind the letters of it is seen beyond the line's end.)
                    before_one = before_one or p.rare.separator;
                    if (!before_one) p.width -= given;
                    rest -= given;
                },
                .open, .close, .out_of_flow, .forced_break, .word_break => {},
                else => break,
            }
        }
        const right_end = measure(on_line, from);
        const behind = if (behindLine(on_line)) |own| own[0] else 0;
        if (!wrapped) line.width = @min(right_end, @max(right_edge, right_end - behind));
    }

    /// CSS Text 3 6.4 `text-align: justify`: what room is left on a line that the text goes on behind goes to the spaces between its words and to its ideographs (justified.zig), as much to each; on the
    /// last one, and on one before a line break, where `text-align-last` says so. So it is in the three browsers.
    fn justify(self: *const Breaker, line: *Line, on_line: []Piece, from: f64) void {
        if (!self.may_justify) return;
        if (self.ctx.tree.get(self.index).style.spreads) return self.spreadOut(line, on_line, from);
        if (alignmentOf(self.ctx.tree.get(self.index).style, line.ends) != .justify) return;
        const room = line.left + line.room - line.width;
        if (room <= grain) return;
        self.shareOut(line, on_line, from, room);
    }

    noinline fn shareOut(self: *const Breaker, line: *Line, on_line: []Piece, from: f64, room: f64) void {
        var last = on_line.len;
        while (last != 0) : (last -= 1) switch (on_line[last - 1].kind) {
            .word, .atomic => break,
            else => {},
        };
        const own = on_line[0..last];
        // How many places each has: in a pass before its width is another one.
        var letters: Collector.Letters = .{};
        var count: u32 = 0;
        for (0..own.len) |i| count += self.placesIn(&letters, own, i);
        if (count == 0) return;
        line.spread = room / @as(f64, @floatFromInt(count));
        for (own, 0..) |*p, i| {
            const places = self.placesIn(&letters, own, i);
            if (places != 0) p.width += line.spread * @as(f64, @floatFromInt(places));
        }
        _ = measure(on_line, from);
        line.width = line.left + line.room;
    }

    /// In how many places piece `i` of `on_line` has room to give: between its letters, and behind it (`Piece.Rare.may_stretch` then).
    fn placesIn(self: *const Breaker, letters: *Collector.Letters, on_line: []Piece, i: usize) u32 {
        const p = &on_line[i];
        if (p.skipped or p.kind != .space and p.kind != .word and p.kind != .atomic) return 0;
        const tree = self.ctx.tree;
        const how = tree.get(p.box).style.text_justify;
        if (how == .none) return 0;
        if (p.kind == .space) return @intFromBool(!p.rare.separator);
        var before: u21 = justified.object;
        var out: u32 = 0;
        if (p.kind == .word) {
            const text = letters.shown(self.ctx, p);
            var at: usize = 0;
            before = 0;
            while (at < text.len) {
                const letter = text[at..][0..text_metrics.letterLength(text[at..])];
                const first, const last = text_metrics.ends(letter);
                if (before != 0) out += @intFromBool(justified.isPlace(how, before, first));
                before = last;
                at += letter.len;
            }
        }
        // What is next on the line.
        const next: u21 = for (on_line[i + 1 ..]) |*other| {
            switch (other.kind) {
                .word => {
                    const text = letters.shown(self.ctx, other);
                    if (text.len != 0) break text_metrics.ends(text)[0];
                },
                .space => if (!other.skipped) break ' ',
                .atomic => break justified.object,
                else => {},
            }
        } else return out;
        p.rare.may_stretch = justified.isPlace(how, before, next);
        return out + @intFromBool(p.rare.may_stretch);
    }

    /// CSS Ruby 1 4.3 `ruby-align`: what room is left goes between the letters where the text may be justified, as much to each; under `space-around` half as much goes to its two ends, where it is in the
    /// middle of the line for that. One that has no such place is in the middle.
    noinline fn spreadOut(self: *const Breaker, line: *Line, on_line: []Piece, from: f64) void {
        const room = line.left + line.room - line.width;
        if (room <= grain) return;
        var count: f64 = 0;
        for (on_line, 0..) |*p, i| count += @intFromBool(isBetweenLetters(on_line, p, i));
        if (count == 0) return;
        const each = room / (count + @as(f64, if (self.ctx.tree.get(self.index).style.ruby_align == .space_between) 0 else 1));
        for (on_line, 0..) |*p, i| if (isBetweenLetters(on_line, p, i)) {
            p.width += each;
        };
        line.apart = true;
        line.width = measure(on_line, from);
    }

    /// Whether something may be between piece `p`, the one at `i`, and the next one that is seen: it is a space between two words, or two ideographs meet.
    fn isBetweenLetters(on_line: []const Piece, p: *const Piece, i: usize) bool {
        if (p.skipped or p.kind != .space and p.kind != .word) return false;
        for (on_line[i + 1 ..]) |*next| switch (next.kind) {
            .word => return p.kind == .space or p.rare.may_stretch,
            .atomic => return p.kind == .space,
            .space => if (!next.skipped) return false,
            else => {},
        };
        return false;
    }

    /// Whether the line that begins with piece `start` runs from right to left.
    fn runsLeft(self: *const Breaker, start: usize) bool {
        if (self.paragraphs.len == 0) return self.ctx.tree.get(self.index).style.direction == .rtl;
        const level = for (self.paragraphs) |*paragraph| {
            if (start < paragraph.end) break paragraph.level;
        } else self.paragraphs[self.paragraphs.len - 1].level;
        return level & 1 == 1;
    }

    /// What a line's height is of besides the atomic inlines on it, in quirks mode
    /// and in limited quirks mode: there is no strut (Quirks Mode 3.4), and an inline
    /// box counts where a text of its own is on the line, or where it has a border or a
    /// padding at one of its sides (3.3). A margin does not count, nor does a space that
    /// collapsed. So a row with an image and nothing else is as high as the image.
    ///
    /// As in the browsers (whatwg/quirks#38), a list item's own lines have their strut;
    /// and a line that has nothing but a line break, or a `<wbr>`, is as high as that is
    /// by itself. Blink counts a side on the line where it is, not on each that
    /// the box is on (inline_layout_algorithm.cc, HandleOpenTag); the specification, Gecko
    /// (nsLineLayout::VerticalAlignFrames) and WebKit (InlineQuirks) ask the box.
    noinline fn countQuirky(self: *const Breaker, on_line: []const Piece) Allocator.Error!Extent {
        const tree = self.ctx.tree;
        var extent: Extent = .nothing;
        const container = tree.get(self.index);
        if (container.kind != .anonymous_block and container.style.display.list_item) try self.countText(&extent, self.index);
        for (self.open.items) |b| if (hasSides(tree.get(b))) try self.countBox(&extent, b);
        // Texts of one box stand one behind the other mostly.
        var last: Index = box_tree.none;
        var break_at: Index = box_tree.none;
        var alone = true;
        for (on_line) |*p| {
            if (p.skipped) continue;
            switch (p.kind) {
                .word, .space => {
                    alone = false;
                    const holder = tree.get(p.box).parent;
                    if (holder == last) continue;
                    last = holder;
                    try self.countText(&extent, holder);
                },
                .open => if (hasSides(tree.get(p.box))) {
                    alone = false;
                    try self.countBox(&extent, p.box);
                },
                .atomic => alone = false,
                .forced_break, .word_break => if (break_at == box_tree.none) {
                    break_at = p.box;
                },
                .close, .out_of_flow, .block => {},
            }
        }
        if (!alone or break_at == box_tree.none) return extent;
        // (As its own style has it: `br { line-height: 5px }` makes such a line 5px high in Chrome 160 and Safari 27.3, WPT css/css-inline/br-line-height-shrink-quirks.html.)
        const holder = tree.get(break_at).parent;
        const style = tree.get(break_at).style;
        if (style == tree.get(holder).style or std.meta.eql(style.line_height, tree.get(holder).style.line_height)) {
            try self.countText(&extent, holder);
        } else {
            const m = metricsOf(style, .of(style));
            const own = metricsOf(tree.get(holder).style, .of(tree.get(holder).style));
            try extent.add(self.allocator, tree, holder, if (tree.get(holder).kind == .inline_box) alignOf(tree, holder, own.above, own.below) else .{}, m.above, m.below);
        }
        return extent;
    }

    /// A text that is in `holder`, an inline box or the block container, stands on the line.
    fn countText(self: *const Breaker, extent: *Extent, holder: Index) Allocator.Error!void {
        if (self.ctx.tree.get(holder).kind == .inline_box) return self.countBox(extent, holder);
        try extent.add(self.allocator, self.ctx.tree, holder, .{}, self.strut.above, self.strut.below);
    }

    /// Text box `text`, whose element has no box, stands on the line with the line height of that element, as if it were in an inline box of it alone (Chrome 160, Firefox 162 and Safari 27.3 each make
    /// one there: Blink's `LayoutText` has an "inline wrapper for display: contents").
    noinline fn countAlone(self: *const Breaker, extent: *Extent, text: Index) Allocator.Error!void {
        const tree = self.ctx.tree;
        const style = tree.get(text).style;
        const holder = tree.get(text).parent;
        const outer = tree.get(holder).style;
        if (style == outer or (style_mod.sameText(style, outer) and std.meta.eql(style.line_height, outer.line_height))) return;
        const m = metricsOf(style, Font.of(style));
        const its = metricsOf(outer, Font.of(outer));
        const alignment: Align = if (tree.get(holder).kind == .inline_box) alignOf(tree, holder, its.above, its.below) else .{};
        try extent.add(self.allocator, tree, holder, alignment, m.above, m.below);
    }

    /// What the fonts beside the first one that word `p` has letters of add to its line under `line-height: normal`: "When an element contains text that is rendered in more than one font, user agents
    /// may determine the normal line-height value according to the largest" of them (CSS 2 10.8.1). So Chrome, Firefox and Safari do it (WPT css/CSS2/visudet/line-height-205.html).
    noinline fn countFonts(self: *const Breaker, extent: *Extent, p: *const Piece) Allocator.Error!void {
        const tree = self.ctx.tree;
        const style = tree.get(p.box).style;
        if (style.line_height.kind != .normal) return;
        const font = tree.fontOf(p.box);
        const face = font.face.base orelse font.face;
        const shown = box_tree.shownOf(tree, self.ctx.reader, p.box).shown;
        const from = @min(p.from, shown.len);
        var room: [4]*const text_metrics.Face = undefined;
        const word = shown[from..@min(from + p.len, shown.len)];
        for (if (face.page) |fonts| fonts.othersIn(word, &room) else machine_fonts.othersIn(face, word, &room)) |its_face| {
            var other = font;
            other.face = its_face;
            const m = metricsOf(style, other);
            const holder = tree.get(p.box).parent;
            const its = tree.get(holder);
            const own = metricsOf(its.style, Font.of(its.style));
            const alignment: Align = if (its.kind == .inline_box) alignOf(tree, holder, own.above, own.below) else .{};
            try extent.add(self.allocator, tree, holder, alignment, m.above, m.below);
        }
    }

    /// What inline box `index`, with its line height, adds to a line.
    fn countBox(self: *const Breaker, extent: *Extent, index: Index) Allocator.Error!void {
        const tree = self.ctx.tree;
        const m = tree.metricsOf(index);
        try extent.add(self.allocator, tree, index, alignOf(tree, index, m.above, m.below), m.above, m.below);
    }

    /// What a line that reaches down to a float which leaves it less room is to do: be built again in the room that is left at `reach`, or end before piece `without`.
    const Held = union(enum) { reach: f64, without: usize };

    /// The same of the line of `pieces[start..end]` at `y`, which was built in the room between `band_left` and `band_right` that is there down to `reach`, and
    /// which has less down to where it reaches itself (`leavesLess`).
    noinline fn heldBy(self: *Breaker, pieces: []const Piece, start: usize, end: usize, y: f64, reach: f64, band_left: f64, band_right: f64, is_first: bool) Allocator.Error!Held {
        var height = try self.heightOf(pieces[start..end], is_first);
        // The first piece that makes it so high: with all of them it is, without any it is not.
        var before = start;
        var with = end;
        while (with - before > 1) {
            const middle = before + (with - before) / 2;
            const so_far = try self.heightOf(pieces[start..middle], is_first);
            if (self.leavesLess(y, reach, so_far, band_left, band_right)) {
                with = middle;
                height = so_far;
            } else before = middle;
        }
        const at = with - 1;
        const p = &pieces[at];
        const needed = p.width + switch (p.kind) {
            .word, .atomic => if (p.break_after) edgesAfter(pieces, at) else restOfWord(pieces, at),
            .open => restOfWord(pieces, at),
            .space, .close, .forced_break, .word_break, .out_of_flow, .block => 0,
        };
        const own_left, const own_right = self.band(y, height);
        // (Lines that do not wrap go over the float's other side, as they do beside those at their top.)
        return if (!self.wraps or p.x - band_left + needed <= own_right - own_left + grain) .{ .reach = height } else .{ .without = at };
    }

    /// Whether a line at `y` that is `height` high has less room than there is between `band_left` and `band_right`, which is that down to `reach`.
    fn leavesLess(self: *const Breaker, y: f64, reach: f64, height: f64, band_left: f64, band_right: f64) bool {
        if (height <= reach) return false;
        const own_left, const own_right = self.band(y, height);
        return own_left > band_left or own_right < band_right;
    }

    /// How high a line is that `on_line` stands on, as far as there is one.
    noinline fn heightOf(self: *Breaker, on_line: []const Piece, is_first: bool) Allocator.Error!f64 {
        const open = try self.allocator.dupe(Index, self.open.items);
        const extent = try self.extentOf(on_line, is_first);
        self.reopen(open);
        return if (extent) |of| @max(0, of.above + of.below) else 0;
    }

    /// The inline boxes that are open at the start of the line are `open` again.
    fn reopen(self: *Breaker, open: []const Index) void {
        dropping.all(&self.open);
        self.open.appendSliceAssumeCapacity(open);
    }

    /// The line's height and baseline, from what stands on it (CSS 2 10.8), and
    /// which inline boxes go on to the next one. False where a float further down
    /// than `reach` leaves it less than the room between `band_left` and
    /// `band_right`: it is no line then, and nothing has changed.
    fn stand(self: *Breaker, line: *Line, on_line: []const Piece, is_first: bool, reach: f64, band_left: f64, band_right: f64) Allocator.Error!bool {
        const is_beside = if (self.available.floats) |floats| floats.count != 0 else false;
        const open: []const Index = if (is_beside) try self.allocator.dupe(Index, self.open.items) else &.{};
        const extent = try self.extentOf(on_line, is_first) orelse return true;
        const height = @max(0, extent.above + extent.below);
        if (is_beside and self.leavesLess(line.top, reach, height, band_left, band_right)) {
            self.reopen(open);
            return false;
        }
        const cut_off = try self.meetsEnd();
        line.visible = true;
        line.height = height;
        line.baseline = extent.above;
        line.at_edges = extent.at_edges;
        self.result.has_lines = true;
        self.result.lines_end = line.top + line.height;
        if (cut_off) return true;
        if (self.available.clamp) |clamp| clamp.left -= 1;
        if (self.result.baseline == null or self.available.baseline != .first) self.result.baseline = if (overIsLast(self.ctx.tree, self.index)) line.fromFirst(line.top + line.baseline, 0) else line.top + line.baseline;
        return true;
    }

    /// How far a line reaches above its baseline and below it, from what stands on it (CSS 2 10.8), null where nothing that is seen does. The inline
    /// boxes that go on to the next line are the open ones then.
    inline fn extentOf(self: *Breaker, on_line: []const Piece, is_first: bool) Allocator.Error!?Extent {
        const tree = self.ctx.tree;
        const quirky = self.ctx.quirks != .no_quirks;
        var extent: Extent = if (quirky) try self.countQuirky(on_line) else .{ .above = self.strut.above, .below = self.strut.below };
        // Inline boxes still open from earlier lines are on this one too.
        if (!quirky) for (self.open.items) |b| try self.countBox(&extent, b);
        var visible = self.marked and is_first;
        if (is_first) if (self.marker) |marker| {
            extent.above = @max(extent.above, marker.above);
            extent.below = @max(extent.below, marker.below);
            visible = true;
        };
        // (In a document that has an element with `display: contents`, or a text in several fonts.)
        const asks_texts = self.mixes_fonts or (tree.contents.count() != 0 and !quirky);
        for (on_line) |*p| {
            switch (p.kind) {
                .open => try self.open.append(self.allocator, p.box),
                .close => if (std.mem.lastIndexOfScalar(Index, self.open.items, p.box)) |at| {
                    _ = self.open.orderedRemove(at);
                },
                else => {},
            }
            if (p.skipped) continue;
            if (!visible) visible = shows(tree, p);
            // "The initial letter does not increase the logical height of the line box in which it participates" (CSS Inline 3 7.6.1), and what is beside it stands on the block's own letters' line.
            if (p.kind == .atomic and tree.initials.count() != 0 and tree.initials.contains(p.box)) {
                extent.above = @max(extent.above, self.strut.above);
                extent.below = @max(extent.below, self.strut.below);
                continue;
            }
            switch (p.kind) {
                .open => if (!quirky) try self.countBox(&extent, p.box),
                .atomic => {
                    const a = tree.get(p.box);
                    const outer_height = a.height + a.margin[top] + a.margin[bottom];
                    const base = atomicBaseline(tree, p.box);
                    try extent.add(self.allocator, tree, p.box, alignOf(tree, p.box, base, outer_height - base), base, outer_height - base);
                },
                .word, .space => if (asks_texts) {
                    if (tree.contents.count() != 0 and !quirky) try self.countAlone(&extent, p.box);
                    if (self.mixes_fonts and p.kind == .word) try self.countFonts(&extent, p);
                },
                .forced_break, .close, .out_of_flow, .block, .word_break => {},
            }
        }
        if (!visible) return null;
        if (extent.above == Extent.nothing.above) extent.above, extent.below = .{ 0, 0 };
        // CSS 2 10.8: a top- or bottom-aligned subtree taller than the
        // rest of the line grows it from the other edge.
        if (extent.tall_top > extent.above + extent.below) extent.below = extent.tall_top - extent.above;
        if (extent.tall_bottom > extent.above + extent.below) extent.above = extent.tall_bottom - extent.below;
        return extent;
    }
};

/// Where the tabs stand of text `index` in block container `container`, whose own are `own`: how many spaces lie between two is of the element that the text is in, and how wide one is of the block
/// (CSS Text 3 4.2: "the advance width of the space character (U+0020) of the nearest block container ancestor").
noinline fn tabsIn(tree: *const Tree, container: Index, index: Index, own: text_metrics.Tabs) text_metrics.Tabs {
    const there = tree.get(index).style;
    const of_block = tree.get(container).style;
    if (there.tab_size == of_block.tab_size and there.tab_in_px == of_block.tab_in_px) return own;
    return .{ .each = if (there.tab_in_px) there.tab_size else there.tab_size * Font.of(of_block).width(" "), .least = own.least };
}

/// Whether a line with `p` on it is one that is seen (CSS 2 9.4.2).
fn shows(tree: *const Tree, p: *const Piece) bool {
    if (p.skipped) return false;
    return switch (p.kind) {
        .word, .atomic, .forced_break, .word_break => true,
        .space => !p.collapsible,
        // One with an edge at its start or its end makes a line, as in the three
        // browsers and CSS Inline 3 2.1 ("inline-axis margins, padding, or
        // borders"); one with an edge above or below alone makes none.
        .open => hasEdge(tree.get(p.box), startOf(tree.get(p.box).style)),
        .close => hasEdge(tree.get(p.box), endOf(tree.get(p.box).style)),
        // A block has a line of its own (`placeBlock`).
        .out_of_flow, .block => false,
    };
}

/// The room beside the floats for a line `height` high at `y` in a container
/// `width` wide, from its content box: left and right edge.
/// `from_right`: its lines begin at the right side. Where floats leave no room, that is the side of the band which stays where it is.
fn bandAt(available: *const block.Available, width: f64, height: f64, y: f64, from_right: bool) struct { f64, f64 } {
    const floats = available.floats orelse return .{ 0, width };
    if (floats.count == 0) return .{ 0, width };
    const x0 = available.bfc_x;
    const y0 = available.bfc_y + y;
    const l, const r = floats.lineBand(y0, y0 + @max(height, 1), x0, x0 + width);
    return if (from_right) .{ @min(l, r) - x0, r - x0 } else .{ l - x0, @max(l, r) - x0 };
}

/// Where an inline box is, from the content box of block container `container`,
/// that is alone on a line at `y` in the place of `child`: beside the floats,
/// after the indent if it is the first line, where `text-align` has a line of no
/// width. A box of no size, it is the static position of a positioned one: its
/// left edge, or its right one in a right-to-left container.
pub fn aloneOnLine(tree: *const Tree, container: Index, child: Index, available: block.Available, y: f64) f64 {
    const style = tree.get(container).style;
    const band_left, const band_right = bandAt(&available, available.width, style_mod.lineHeight(style, Font.of(style)), y, style.direction == .rtl);
    var indent = style_mod.resolveOr(style, style.text_indent, available.width, 0);
    if (indent != 0 and tree.isFirstInFlow(child) == style.indent_hangs) indent = 0;
    const at = band_left + aligned(style, style.direction == .rtl, band_right - band_left - indent, true);
    return if (style.direction == .rtl) at else at + indent;
}

/// The side that an inline box of `style` begins at, and the one where it ends:
/// by its own direction, as in Chrome, Firefox and Safari (`line_order.Placing`).
fn startOf(style: *const LayoutStyle) usize {
    return if (style.direction == .rtl) right else left;
}

fn endOf(style: *const LayoutStyle) usize {
    return if (style.direction == .rtl) left else right;
}

/// How far to the right `text-align` moves what is on a line of a container of
/// `style` that has `slack` left; `rtl`: the line runs from right to left, `ends`: `Line.ends`.
pub fn aligned(style: *const LayoutStyle, rtl: bool, slack: f64, ends: bool) f64 {
    // Contents too long for the line "are start-aligned: any content that
    // doesn't fit overflows the line box's end edge" (CSS Text 3 6.1).
    if (slack < 0) return if (rtl) slack else 0;
    return switch (alignmentOf(style, ends)) {
        .right => slack,
        .center => slack / 2,
        .end => if (rtl) 0 else slack,
        .start, .match_parent, .justify => if (rtl) slack else 0,
        .left => 0,
    };
}

/// Whether `Breaker.justify` has anything to do in a block of `style`.
fn mayJustify(style: *const LayoutStyle) bool {
    return style.spreads or style.text_align == .justify or style.text_align_last == .justify;
}

/// CSS Text 3 6.3: "auto: content on the affected line is aligned per text-align-all unless text-align-all is set to justify, in which case it is start-aligned".
fn alignmentOf(style: *const LayoutStyle, ends: bool) LayoutStyle.TextAlign {
    if (!ends) return style.text_align;
    return switch (style.text_align_last) {
        .auto => if (style.text_align == .justify) .start else style.text_align,
        inline else => |last| @field(LayoutStyle.TextAlign, @tagName(last)),
    };
}

/// Whether inline box `b` has a border or a padding at its left or its right side.
fn hasSides(b: *const Box) bool {
    const border = b.border();
    return border[left] != 0 or border[right] != 0 or b.padding[left] != 0 or b.padding[right] != 0;
}

/// Whether inline box `b` has a margin, a border or a padding on `side`. A
/// percentage is one whatever it is of, as in Chrome and Firefox: of nothing, where
/// the container is as wide as what is in it.
fn hasEdge(b: *const Box, side: usize) bool {
    return b.margin[side] != 0 or b.border()[side] != 0 or b.padding[side] != 0 or b.style.margin[side].percent != 0 or b.style.padding[side].percent != 0;
}

/// Whether inline box `index`, which goes on on the next line, has a rectangle on one that is `emptied`. In Firefox each has; in Chrome one with a margin, a
/// border or a padding on any side, a positioned one, and one that an atomic inline is in (LayoutInline::ComputeInitialShouldCreateBoxFragment; what else it
/// asks for, a background or an outline, nobody tells a layout). So it is here, where the two agree.
fn isSeenEmpty(tree: *const Tree, index: Index) bool {
    const b = tree.get(index);
    for (0..4) |side| if (hasEdge(b, side)) return true;
    // (An inline box has no margin above or below, but in Chrome it is asked for all the same.)
    for (b.style.margin) |margin| if (margin.kind == .auto or margin.px != 0) return true;
    if (b.style.position != .static) return true;
    var it = tree.children(index);
    while (it.next()) |child| if (tree.get(child).kind == .atomic_inline) return true;
    return false;
}

/// Whether `pieces` are more than boxes out of the flow and the white space between
/// those.
fn holdsMore(pieces: []const Piece) bool {
    return for (pieces) |*p| {
        if (p.kind != .out_of_flow and !(p.kind == .space and p.collapsible)) break true;
    } else false;
}

/// Positions on `line` of block container `index`, which is `width` wide: x by
/// text-align, each piece's line, atomic boxes' positions. `in_flow`: something is on
/// its lines (`holdsMore`).
fn place(ctx: *block.Context, index: Index, width: f64, pieces: []Piece, line: *const Line, in_flow: bool) Allocator.Error!void {
    // `Breaker.placeBlock` put the block there: `text-align` does not move it.
    if (line.block) return;
    const tree = ctx.tree;
    const style = tree.get(index).style;
    // (Of a control alone it may be a right-to-left one: what is on the line begins at its right side.)
    const shift = aligned(style, style.direction == .rtl, line.room - (line.width - line.left), line.ends) - line.behind;
    var shown: Shown = .{ .asked = line.start, .in_flow = in_flow };
    for (pieces[line.start..line.end], line.start..) |*p, i| {
        p.x += shift;
        switch (p.kind) {
            .atomic => placeAtomic(tree, line, p),
            .out_of_flow => try placePositioned(ctx, index, width, pieces, line, i, &shown),
            else => {},
        }
    }
}

/// The box of `p`, an atomic inline on `line` that has its `x`.
pub fn placeAtomic(tree: *Tree, line: *const Line, p: *const Piece) void {
    const a = tree.get(p.box);
    a.x = p.x + a.margin[left];
    // (An initial letter has its place down the page: `Breaker.placeInitial`.)
    if (a.node_kind == .first_letter) return;
    const base = atomicBaseline(tree, p.box);
    const outer_height = a.height + a.margin[top] + a.margin[bottom];
    const is_last = overIsLast(tree, p.box);
    a.y = baselineOn(line, alignOf(tree, p.box, base, outer_height - base)) - base + a.margin[if (is_last) bottom else top];
    if (is_last) a.y = line.fromFirst(a.y, a.height);
}

/// Whether something shows on a line before one of its pieces, for who asks it of
/// one after the other.
pub const Shown = struct {
    asked: usize,
    first: ?usize = null,
    /// Anything is on the lines of the container but boxes out of the flow.
    in_flow: bool,

    fn before(self: *Shown, tree: *const Tree, pieces: []const Piece, at: usize) bool {
        while (self.first == null and self.asked < at) : (self.asked += 1) {
            if (shows(tree, &pieces[self.asked])) self.first = self.asked;
        }
        return (self.first orelse return false) < at;
    }
};

/// The static position of piece `at`, a box out of the flow that has its `x` on
/// `line`: where its first box would be, had it not been positioned (CSS 2 10.3.7,
/// 10.6.4) - an inline one there, a block's under what the line has before it, at
/// the side where the lines begin. In a right-to-left block it goes on to the left.
///
/// Its self-alignment is about that point and as high as the line, for a block too
/// (Chrome; Firefox aligns neither). By CSS Position 3 3.5.3 the rectangle of a block
/// is as wide as the container here as it is among blocks. In a container with nothing
/// on its lines it stands as in one of blocks, an inline one unaligned.
pub fn placePositioned(ctx: *block.Context, index: Index, width: f64, pieces: []const Piece, line: *const Line, at: usize, shown: *Shown) Allocator.Error!void {
    const tree = ctx.tree;
    const p = &pieces[at];
    const o = tree.get(p.box);
    // Placed as the lines were built (Breaker).
    if (!o.out_of_flow.isPositioned()) return;
    const lines_begin: @FieldType(box_tree.Static, "x_edge") = if (tree.get(index).style.direction == .rtl) .last else .first;
    if (o.style.display.was_inline) return block.recordStatic(ctx, p.box, .{ .origin_box = index, .x = p.x, .x_edge = lines_begin, .y = line.top, .aligns = shown.in_flow, .height = line.height });
    const y = if (shown.before(tree, pieces, at)) line.top + line.height else line.top;
    if (!shown.in_flow) return block.recordStatic(ctx, p.box, .{ .origin_box = index, .x = 0, .y = y, .aligns = true, .width = width });
    try block.recordStatic(ctx, p.box, .{ .origin_box = index, .x = block.startSide(tree.get(index).style, width), .y = y, .aligns = true, .height = line.height });
}

/// How wide those of the inline boxes `open` are together at their start, and at their end, that have their edges on each line (LayoutStyle.frames_each_piece).
noinline fn framesOf(tree: *const Tree, open: []const Index) [2]f64 {
    var out: [2]f64 = @splat(0);
    for (open) |index| {
        const box = tree.get(index);
        if (!box.style.frames_each_piece) continue;
        for (&out, [2]usize{ startOf(box.style), endOf(box.style) }) |*width, side| width.* += box.margin[side] + box.border()[side] + box.padding[side];
    }
    return out;
}

/// What an inline box or a text has of a line, from its left to its right.
pub const Span = struct {
    box: Index,
    line: usize,
    x0: f64,
    x1: f64,
    run: box_tree.TextRun = .{},

    /// What comes next in the box goes from `from` to `to`.
    fn reach(self: *Span, from: f64, to: f64) void {
        if (std.math.isInf(self.x0)) self.x0 = from;
        self.x1 = to;
    }
};

/// How far the small text of the ruby that stands behind text `at`, on the line that ends `pieces`, goes over it: its `width` is without that (`Collector.goesOver`).
fn goesUnder(pieces: []const Piece, at: usize) f64 {
    const by = pieces[at].gives;
    if (by == 0 or pieces[at].kind == .atomic) return 0;
    for (pieces[at + 1 ..]) |*next| switch (next.kind) {
        .open, .close => {},
        .atomic => return by,
        else => return 0,
    };
    return 0;
}

/// Those of the lines of a formatting context that are in the order of its text.
///
/// An inline box goes from where the line has come to as it begins, or where the line begins, to where the line has come to as it ends: over the
/// margins, borders and paddings of the boxes in it, of which a negative one takes back what is before it (Gecko's nsLineLayout::EndSpan, Blink's
/// InlineLayoutStateStack::ComputeInlinePositions).
/// (It is there twice: `edges` is null where no mark has an empty half, and `spansWithMarks` is for the others.)
fn spansOf(tree: *const Tree, scratch: Allocator, pieces: []const Piece, lines: []const Line, has_frames: bool, has_tabs: bool, edges: anytype) Allocator.Error![]Span {
    // Per line, a span per box: [first x, last x] - and which boxes were
    // open at its start.
    var spans = try scratch_arena.list(Span, scratch, pieces.len + lines.len);
    var open = try scratch_arena.list(usize, scratch, 8); // indexes into spans, per box currently open
    var open_boxes = try scratch_arena.list(Index, scratch, 8);
    // (Which letters are on a line of a text can be told from how wide they are, but not where its spaces are wider.)
    // (And how wide a tab is, or a space of another width that hangs at the end of a line.)
    // (And which mark at the end of one has lost its empty half.)
    const keeps_runs = has_tabs or for (lines) |*line| {
        if (line.spread != 0 or line.apart) break true;
    } else false;
    for (lines, 0..) |*line, li| {
        // Boxes open from before continue on this line.
        dropping.all(&open);
        for (open_boxes.items) |b| {
            try spans.append(scratch, .{ .box = b, .line = li, .x0 = std.math.inf(f64), .x1 = -std.math.inf(f64) });
            try open.append(scratch, spans.items.len - 1);
        }
        // A block's line is each open box's, from side to side, as in Chrome
        // and Safari (in Firefox as far as the block goes).
        if (line.block) {
            for (open.items) |si| {
                spans.items[si].x0 = line.left;
                spans.items[si].x1 = line.left + line.room;
            }
            continue;
        }
        if (has_frames) {
            var x = pieces[line.start].x - framesOf(tree, open_boxes.items)[0];
            for (open.items) |si| {
                const b = tree.get(spans.items[si].box);
                const is_framed = b.style.frames_each_piece;
                spans.items[si].x0 = x + if (is_framed) b.margin[left] else 0;
                if (is_framed) x += b.margin[left] + b.border()[left] + b.padding[left];
                spans.items[si].x1 = x;
            }
        }
        defer if (has_frames) {
            const last = &pieces[line.end - 1];
            var x = last.x + if (last.skipped or last.kind == .forced_break) 0 else last.width;
            var k = open.items.len;
            var is_wider = false;
            while (k > 0) {
                k -= 1;
                const span = &spans.items[open.items[k]];
                const b = tree.get(span.box);
                if (b.style.frames_each_piece) {
                    x += b.padding[right] + b.border()[right];
                    span.x1 = x;
                    x += b.margin[right];
                    is_wider = true;
                } else if (is_wider) span.x1 = x;
            }
        };
        var text_span: ?usize = null;
        // How far the small text of the ruby that comes next goes over the text before it, whose letters are as wide as they are all the same (Chrome 160).
        var under: f64 = 0;
        for (pieces[line.start..line.end], line.start..) |*p, i| {
            switch (p.kind) {
                .open => {
                    const b = tree.get(p.box);
                    for (open.items) |si| spans.items[si].reach(p.x + under, p.x + under + p.width);
                    try spans.append(scratch, .{ .box = p.box, .line = li, .x0 = p.x + under + b.margin[left], .x1 = p.x + under + p.width });
                    try open.append(scratch, spans.items.len - 1);
                    try open_boxes.append(scratch, p.box);
                    text_span = null;
                },
                .close => {
                    const b = tree.get(p.box);
                    var k = open.items.len;
                    while (k > 0) : (k -= 1) {
                        const s = &spans.items[open.items[k - 1]];
                        if (s.box != p.box) continue;
                        s.reach(p.x + under, p.x + under + p.width - b.margin[right]);
                        _ = open.orderedRemove(k - 1);
                        break;
                    }
                    for (open.items) |si| spans.items[si].reach(p.x + under, p.x + under + p.width);
                    if (std.mem.lastIndexOfScalar(Index, open_boxes.items, p.box)) |at| _ = open_boxes.orderedRemove(at);
                    text_span = null;
                },
                .word, .space, .atomic, .forced_break => {
                    if (p.skipped and p.kind != .forced_break) continue;
                    const ends = p.x + (if (p.kind == .forced_break) 0 else p.width);
                    const before = under;
                    under = if (tree.has_rubies) goesUnder(pieces[0..line.end], i) else 0;
                    const x1 = ends + under;
                    for (open.items) |si| spans.items[si].reach(p.x + before, x1);
                    if (p.kind == .forced_break and tree.get(p.box).kind == .line_break) {
                        // A <br>'s own fragment: zero wide where the line's
                        // content ends, its font's content area tall - Blink
                        // lays a <br> out as a LayoutBR, a text of one
                        // newline (layout_br.cc), Gecko as a BRFrame at the
                        // line's end (BRFrame.cpp), WebKit as a
                        // RenderLineBreak (RenderLineBreak.cpp); each
                        // reports that box from getClientRects.
                        try spans.append(scratch, .{ .box = p.box, .line = li, .x0 = p.x, .x1 = p.x });
                        text_span = null;
                    } else if (p.kind == .word or p.kind == .space) {
                        // The hyphen that the line ends with has a rectangle of
                        // its own behind that of the text's letters, as in
                        // Chrome: who looks for a letter tells them by it
                        // (page_text.zig `Asked.linesOf`).
                        const hyphen: f64 = if (line.hyphenated == i) p.hyphen else 0;
                        const last = p.from + p.len;
                        if (p.rare.tab) text_span = null;
                        if (text_span != null and spans.items[text_span.?].box == p.box) {
                            const own = &spans.items[text_span.?];
                            own.x1 = @max(own.x1, x1 - hyphen);
                            if (keeps_runs) {
                                own.run.last = last;
                                if (@TypeOf(edges) != @TypeOf(null)) {
                                    own.run.ends.halves_last = p.rare.marks and edges.lost(p)[1];
                                    if (p.rare.marks) own.run.han = edges.hanOf(p.box);
                                }
                                own.run.ends.spreads = p.rare.may_stretch and line.spread != 0;
                            }
                        } else {
                            try spans.append(scratch, .{ .box = p.box, .line = li, .x0 = p.x, .x1 = x1 - hyphen, .run = if (keeps_runs) .{ .first = p.from, .last = last, .spread = @floatCast(line.spread), .ends = .{ .spreads = p.rare.may_stretch and line.spread != 0 } } else .{} });
                            text_span = spans.items.len - 1;
                            if (@TypeOf(edges) != @TypeOf(null) and p.rare.marks) {
                                const run = &spans.items[text_span.?].run;
                                run.ends.halves_first, run.ends.halves_last = edges.lost(p);
                                run.han = edges.hanOf(p.box);
                            }
                        }
                        if (p.rare.tab or line.apart) text_span = null;
                        if (hyphen != 0) try spans.append(scratch, .{ .box = p.box, .line = li, .x0 = x1 - hyphen, .x1 = x1, .run = if (keeps_runs) .{ .first = last, .last = last } else .{} });
                    } else {
                        text_span = null;
                    }
                },
                .out_of_flow, .block, .word_break => {},
            }
        }
    }
    return spans.items;
}

noinline fn spansWithMarks(tree: *const Tree, scratch: Allocator, pieces: []const Piece, lines: []const Line, has_frames: bool, edges: *const trims.Edges) Allocator.Error![]Span {
    return spansOf(tree, scratch, pieces, lines, has_frames, true, edges);
}

/// The base and the texts of a ruby are as wide as their column: `ruby-align` says where in them their contents are (CSS Ruby 1 4.2). So in Chrome 160, Firefox 162 and Safari 27.3.
noinline fn fillColumn(tree: *const Tree, index: Index, spans: []Span, lines: []const Line) void {
    for (spans) |*span| {
        const b = tree.get(span.box);
        if (b.parent != index or !ruby.isPart(b)) continue;
        const line = &lines[span.line];
        span.x0 = line.left + b.margin[left];
        span.x1 = @max(span.x0, line.left + line.room - b.margin[right]);
    }
}

/// The fragments of each inline box and text box in the context: one rect
/// per span that it has (CSS 2 9.4.2, CSSOM View 6's getClientRects: the
/// border box of each fragment). Those of the lines from `cut` on are cut off.
fn keepFragments(ctx: *block.Context, scratch: Allocator, spans: []Span, lines: []const Line, cut: usize, first_of_block: ?*first_line.Kept) Allocator.Error!void {
    const tree = ctx.tree;
    defer if (first_of_block) |kept| kept.set(tree, false);
    // Fragments in box order: each box's spans, in the order they were
    // met (line by line), become its rects - the spans sorted by box, stably.
    sorting.stable(Span, spans, {}, struct {
        fn lessThan(_: void, a: Span, b: Span) bool {
            return a.box < b.box;
        }
    }.lessThan);
    if (spans.len == 0) return;
    // (No box has more, and nothing is written before it is used: `scratch_arena.list`. So they are emptied by hand too, for std writes over what it drops.)
    var rects = try scratch_arena.list(platform.Rect, scratch, spans.len);
    var runs: std.ArrayList(box_tree.TextRun) = .empty;
    var blocks: std.ArrayList(bool) = .empty;
    var first: usize = 0;
    while (first < spans.len) {
        const box_index = spans[first].box;
        var end = first;
        while (end < spans.len and spans[end].box == box_index) end += 1;
        const own = spans[first..end];
        first = end;
        const b = tree.get(box_index);
        const is_last = overIsLast(tree, box_index);
        rects.items.len = 0;
        runs.items.len = 0;
        // Its rectangle without the lines of the blocks in it.
        var area: ?platform.Rect = null;
        blocks.items.len = 0;
        var on_block_line = false;
        var shown: ?usize = null;
        var on_first: usize = 0;
        for (own) |*sp| {
            if (first_of_block) |kept| kept.setFor(tree, sp.line);
            defer if (first_of_block) |kept| if (sp.line <= kept.line) {
                on_first = rects.items.len;
            };
            if (sp.line >= cut and shown == null) shown = rects.items.len;
            const line = &lines[sp.line];
            if (!line.visible and b.kind == .text) continue;
            if (b.kind == .inline_box and (line.block or !line.visible)) {
                if (line.emptied and own.len > 1 and !isSeenEmpty(tree, box_index)) continue;
                // A line with nothing on it has no height, nor has what is on
                // it.
                const from = if (std.math.isInf(sp.x0)) line.left else sp.x0;
                // (But a ruby's base is there without anything in it: block.zig gives its block the height of a line.)
                if (!line.block and tree.has_rubies and ruby.isPart(b) and tree.get(b.parent).style.line_if_empty) {
                    const own_font = Font.of(b.style);
                    const height = own_font.ascent() + own_font.descent();
                    const style = tree.get(b.parent).style;
                    try rects.append(scratch, .{ .x = from, .y = line.top + (style_mod.lineHeight(style, Font.of(style)) - height) / 2, .width = sp.x1 - from, .height = height });
                    continue;
                }
                try rects.append(scratch, .{ .x = from, .y = line.top, .width = if (line.block) sp.x1 - from else 0, .height = line.height });
                if (line.block) {
                    on_block_line = true;
                    try blocks.appendNTimes(scratch, false, rects.items.len - 1 - blocks.items.len);
                    try blocks.append(scratch, true);
                }
                continue;
            }
            const letters = tree.metricsOf(box_index);
            var ascent = letters.ascent;
            var descent = letters.descent;
            // (An inline box is as high as its `text-box-trim` says, wherever it stands, and what it is in no lower: CSS Inline 3 6.2. A text has the style of the box that it is in.)
            if (b.kind == .inline_box and (b.style.text_box_trim_start or b.style.text_box_trim_end)) {
                const font = tree.fontOf(box_index);
                if (if (is_last) b.style.text_box_trim_end else b.style.text_box_trim_start) ascent = font.over(b.style.text_box_over);
                if (if (is_last) b.style.text_box_trim_start else b.style.text_box_trim_end) descent = font.under(b.style.text_box_under);
            }
            // A text stands where the inline box around it does.
            const on = if (b.kind == .inline_box) box_index else b.parent;
            const baseline = if (on != box_tree.none and tree.get(on).kind == .inline_box) inline_baseline: {
                const m = tree.metricsOf(on);
                break :inline_baseline baselineOn(line, alignOf(tree, on, m.above, m.below));
            } else line.top + line.baseline;
            const x0 = if (std.math.isInf(sp.x0)) 0 else sp.x0;
            const x1 = if (std.math.isInf(sp.x1)) x0 else sp.x1;
            var rect: platform.Rect = .{ .x = x0, .y = baseline - ascent, .width = @max(0, x1 - x0), .height = ascent + descent };
            if (b.kind == .inline_box) {
                const border = b.border();
                const over: usize = if (is_last) bottom else top;
                rect.y -= b.padding[over] + border[over];
                rect.height += b.padding[top] + b.padding[bottom] + border[top] + border[bottom];
            }
            if (is_last) rect.y = line.fromFirst(rect.y, rect.height);
            try rects.append(scratch, rect);
            if (sp.run.last != 0) {
                if (runs.capacity == 0) runs = try scratch_arena.list(box_tree.TextRun, scratch, spans.len);
                try runs.append(scratch, sp.run);
            }
            area = if (area) |a| around(a, rect) else rect;
        }
        if (first_of_block) |kept| {
            kept.set(tree, false);
            try kept.stands(tree, ctx.allocator, box_index, on_first);
        }
        if (on_block_line) {
            try blocks.appendNTimes(scratch, false, rects.items.len - blocks.items.len);
            try tree.setLineArea(ctx.allocator, box_index, area orelse .{}, blocks.items);
        }
        // In the box's own slots while they are enough (Tree.reserveFragments).
        const slots = try tree.reserveFragments(ctx.allocator, box_index, @intCast(rects.items.len));
        @memcpy(slots, rects.items);
        if (runs.items.len != 0) try tree.setRuns(ctx.allocator, box_index, runs.items);
        if (shown) |count| try tree.suppressed.put(ctx.allocator, box_index, @intCast(count));
        // The inline box's own rectangle (for offset* and hit testing): the
        // union of its fragments.
        if (b.fragment_count > 0) {
            const frags = tree.fragmentsOf(b);
            var whole = frags[0];
            for (frags[1..]) |r| whole = around(whole, r);
            b.x = whole.x;
            b.y = whole.y;
            b.width = whole.width;
            b.height = whole.height;
        }
    }
}

/// The rectangle around two.
fn around(a: platform.Rect, b: platform.Rect) platform.Rect {
    const x = @min(a.x, b.x);
    const y = @min(a.y, b.y);
    return .{ .x = x, .y = y, .width = @max(a.x + a.width, b.x + b.width) - x, .height = @max(a.y + a.height, b.y + b.height) - y };
}

/// The min-content and max-content widths of `index`'s inline content
/// (CSS Sizing 3 5.1): the widest unbreakable run, and the widest line
/// with only forced breaks.
pub fn intrinsic(ctx: *block.Context, index: Index) Allocator.Error!block.Intrinsic {
    // The pieces are the measurement's working list, in the arena of its
    // depth (block.Scratch).
    const level = try ctx.scratch.enter();
    defer level.leave();
    // An atomic inline, a float and a block are pieces with their max-content
    // contribution as their width, and their min-content one in `x`, which is no
    // place here.
    var collector: Collector = .{ .ctx = ctx, .allocator = level.allocator(), .available = .{ .width = 0, .height = null }, .container_width = 0 };
    // (Its lines are made already, or a table asks again for those of a cell that was asked whether it is as before.)
    if (ctx.lines_of_text == null) if (ctx.scratch.readings.of.getPtr(index)) |it| {
        if (builtin.mode == .debug) try collector.isAsRead(index, it, true);
        collector.pieces = try it.list(collector.allocator);
        return widthsOf(&collector, index);
    };
    try flatten(&collector, index);
    if (collector.beside_space != null) collector.endsLine();
    const own = try widthsOf(&collector, index);
    if (ctx.tree.has_first_lines) if (ctx.tree.first_lines.getPtr(index)) |first| return withFirst(ctx, level.allocator(), index, first, own, collector.pieces.items);
    if (collector.holds == .texts and collector.pieces.items.len != 0 and ctx.lines_of_text == null) try keepReading(ctx, index, &collector);
    return own;
}

/// How wide a block with another first line is, `own` without that: at the most as wide as all of it on that one, unless a line break ends it.
noinline fn withFirst(ctx: *block.Context, scratch: Allocator, index: Index, first: *first_line.Kept, own: block.Intrinsic, pieces: []const Piece) Allocator.Error!block.Intrinsic {
    first.begin(ctx.tree);
    ctx.reader.onLine(first);
    first.set(ctx.tree, true);
    defer {
        first.set(ctx.tree, false);
        ctx.reader.onLine(null);
    }
    var collector: Collector = .{ .ctx = ctx, .allocator = scratch, .available = .{ .width = 0, .height = null }, .container_width = 0 };
    try flatten(&collector, index);
    if (collector.beside_space != null) collector.endsLine();
    const there = try widthsOf(&collector, index);
    const ends = for (pieces) |*piece| {
        if (piece.kind == .forced_break or piece.kind == .block) break true;
    } else false;
    const max = if (ends) @max(own.max, there.max) else there.max;
    // APPROXIMATION: at the least as wide as its widest word on either, but for one of a single word, which is on the first line.
    return .{ .min = if (there.min >= there.max) there.min else @min(max, @max(own.min, there.min)), .max = max };
}

/// The table cell width calculation quirk (Quirks Mode 3.8): in how narrow such a cell can be, a picture "must not have a soft wrap opportunity before or after"
/// it.
fn keepsPictures(ctx: *const block.Context, index: Index) bool {
    const box = ctx.tree.get(index);
    return ctx.quirks == .quirks and box.part() == .cell and box.style.width.kind == .auto;
}

/// Whether piece `i` is a picture, or what is behind it on the line.
fn isAtPicture(collector: *const Collector, i: usize) bool {
    const pieces = collector.pieces.items;
    if (isPicture(collector.ctx.tree, &pieces[i])) return true;
    for (pieces[i + 1 ..]) |*next| switch (next.kind) {
        .open, .close => {},
        else => return isPicture(collector.ctx.tree, next),
    };
    return false;
}

fn isPicture(tree: *const Tree, piece: *const Piece) bool {
    return piece.kind == .atomic and tree.get(piece.box).replaced == .image;
}

/// Whether `index` is a list item whose marker stands beside its first line.
fn hasMarkerOutside(tree: *const Tree, index: Index) bool {
    const style = tree.get(index).style;
    return block.hasMarker(style) and style.list_style_position == .outside;
}

/// CSS Text 3 1.4.1: "Unicode characters in the Zs general category except U+0020 and U+00A0". (A figure space and the narrow no-break space are glue, which no line ends behind: they are letters here.)
fn isOtherSeparator(cp: u21) bool {
    return switch (cp) {
        0x1680, 0x2000...0x2006, 0x2008...0x200A, 0x205F, 0x3000 => true,
        else => false,
    };
}

/// `intrinsic` of the pieces that `collector` has of `index`'s content.
noinline fn widthsOf(collector: *const Collector, index: Index) Allocator.Error!block.Intrinsic {
    var out: block.Intrinsic = .{};
    var line: f64 = 0;
    // Since the last place where a line may break.
    var run: f64 = 0;
    // The edges of the boxes that this is in and that have theirs on each of their lines, on both sides (`Collector.keepsEdges`).
    var frames: f64 = 0;
    var at_line_start = true;
    // The space that ends the line, and the run: it hangs.
    var trailing_space: f64 = 0;
    var run_space: f64 = 0;
    // A margin of the first line, once something is on it. A percentage of it
    // counts for nothing here (CSS Text 3 8.1).
    const indents: Indents = .of(collector.ctx.tree, index, 0);
    var indent = indents.first;
    var letters: Collector.Letters = .{};
    // Behind an indent of less than nothing the words and letters of the first line go on as long as they need no room at all: `run` has them all then, and is less
    // than nothing. What is seen in part is on that line too, and takes the part.
    // (By the letter - "Typically, the inline size that would fit around its contents if all soft wrap opportunities within the box were taken", CSS Sizing 3 2.1 -
    // each would have the box be as wide as it is. A box all of whose words are hidden is 0 wide in all three browsers. One with pictures or inline blocks is as wide
    // as the widest of them, by the letter and in Chrome 159; in Firefox 162 and Safari 27.3 they are as words: docs/deviations.md, GitHub #2127, #2362.)
    var is_under = indent < 0;
    // The line might have ended behind one of these.
    var might_end = false;
    // The last thing on the line is a letter that a line may end behind.
    var taken_apart = false;
    // Behind a space that a line may end at: what is before that, and which boxes began since. What ends there, or is empty, stays on the line
    // before it (`Breaker.endOfBoxes`), as in Chrome and Firefox. (Behind a hyphen or an image each has the edges with the next word.)
    var before_space: ?f64 = null;
    var begun: usize = 0;
    // (The edges of boxes that have them on each line are in `run` from there on, and in what is before the space.)
    var framed: f64 = 0;
    var floats: FloatsOfLine = .{};
    // A line may begin with what comes next (for a mark that has an empty half: trims.zig).
    var may_begin = true;
    const keeps_pictures = keepsPictures(collector.ctx, index);
    const own = collector.ctx.tree.get(index).style;
    const tabs = Font.of(own).tabsOf(own);
    for (collector.pieces.items, 0..) |*p, i| {
        if (taken_apart and p.kind != .close) {
            if (p.kind != .space) {
                out.min = @max(out.min, run);
                run = frames;
            }
            taken_apart = false;
        }
        switch (p.kind) {
            .forced_break, .block => {
                // (A line with nothing but a line break is one, and has the indent.)
                if (p.kind == .forced_break) {
                    line += indent;
                    run += indent;
                }
                indent = if (p.kind == .forced_break) indents.behind_break else indents.other;
                is_under = false;
                out.max = @max(out.max, line - trailing_space + floats.most);
                floats = .{};
                line = frames;
                trailing_space = 0;
                out.min = @max(out.min, run - run_space);
                run = frames;
                run_space = 0;
                before_space = null;
                at_line_start = true;
                if (p.kind == .block) {
                    out.max = @max(out.max, p.width);
                    out.min = @max(out.min, p.x);
                }
            },
            .space => {
                if (p.collapsible and at_line_start) continue;
                const width = if (p.rare.tab) tabsIn(collector.ctx.tree, index, p.box, tabs).widthAt(line + indent) else p.width;
                line += indent + width;
                run += indent;
                indent = 0;
                trailing_space = if (p.collapsible) p.width else if (p.rare.hangs_always) trailing_space + p.width else 0;
                if (is_under and run + width <= 0) {
                    run += width;
                    run_space = trailing_space;
                    might_end = might_end or p.break_after;
                    continue;
                }
                is_under = false;
                if (p.break_after) {
                    const before = run - run_space;
                    out.min = @max(out.min, before);
                    if (before != frames or before_space == null) before_space = before;
                    begun = 0;
                    run = frames;
                    framed = frames;
                    run_space = 0;
                } else {
                    run += width;
                    run_space = trailing_space;
                }
            },
            .word, .atomic, .open, .close => {
                // What a mark is wider or less wide by as the first thing of the line, or of one that begins here; and as the last thing of it, and of one that ends behind it.
                var more: [4]f64 = @splat(0);
                if (p.kind == .word and p.rare.marks) {
                    const edges = collector.edges;
                    if (at_line_start) more[0] = edges.moreAtStart(p, true);
                    if (may_begin) more[1] = edges.moreAtStart(p, at_line_start);
                    if (Breaker.endsText(collector.pieces.items, i)) more[2] = edges.moreAtEnd(p);
                    // (It is whole at the end of each line there: Chrome 160.)
                    more[3] = edges.moreAtEnd(p);
                }
                if (p.kind == .word or p.kind == .atomic) may_begin = p.break_after;
                line += more[0] + more[2];
                run += more[1] + if (p.break_after) 0 else more[2];
                // (An inline box with nothing in it is on the line too: Safari alone
                // has one with no edges before the indent. GitHub #1157.)
                const width = if (p.rare.tab) tabsIn(collector.ctx.tree, index, p.box, tabs).widthAt(line + indent) else if (p.kind == .open or p.kind == .close) p.width + p.hyphen else p.width;
                line += indent + width;
                if (is_under and p.kind == .atomic) {
                    is_under = false;
                    if (might_end) {
                        out.min = @max(out.min, run - run_space);
                        run = frames;
                    }
                }
                run += indent;
                indent = 0;
                // Where a line ends at a soft hyphen there is room for the hyphen,
                // but in a word that may end anywhere before it.
                var hyphen: f64 = p.hyphen;
                if (p.kind == .word) {
                    const style = collector.ctx.tree.get(p.box).style;
                    if (breaksAnywhere(style) and !p.rare.tab) {
                        hyphen = 0;
                        // Each of its letters may end a line.
                        const text = letters.of(collector.ctx, p);
                        const font = Font.of(style);
                        var at: usize = p.from;
                        while (at < p.from + p.len) {
                            const len = text.letterAt(at, p.from + p.len);
                            if (at > p.from and !(is_under and run <= 0)) {
                                is_under = false;
                                run = frames;
                            }
                            run += font.width(text.shown[at..][0..len]);
                            out.min = @max(out.min, run);
                            at += len;
                        }
                    } else run += width;
                    taken_apart = p.rare.splits and style.overflow_wrap == .anywhere;
                } else run += if (p.kind == .atomic) p.x else width;
                if (p.x != 0 and (p.kind == .open or p.kind == .close)) frames += if (p.kind == .open) p.x else -p.x;
                if (p.kind == .word or p.kind == .atomic) {
                    at_line_start = false;
                    trailing_space = 0;
                    run_space = 0;
                    before_space = null;
                } else if (before_space) |before| {
                    if (p.kind == .open) begun += 1 else begun -|= 1;
                    if (begun == 0) {
                        before_space = before + run - framed;
                        out.min = @max(out.min, before + run - framed);
                        run = frames;
                        framed = frames;
                    }
                }
                if (is_under and run <= 0) {
                    might_end = might_end or p.break_after;
                    continue;
                }
                if (p.break_after and !(keeps_pictures and isAtPicture(collector, i))) {
                    is_under = false;
                    out.min = @max(out.min, run + hyphen + p.gives + more[3]);
                    run = frames;
                }
            },
            .word_break => {
                out.min = @max(out.min, run - run_space);
                run = frames;
                run_space = 0;
                before_space = null;
            },
            // A float stands beside the line, and alone where there is no room.
            .out_of_flow => {
                const box = collector.ctx.tree.get(p.box);
                if (box.out_of_flow.isFloat()) floats.add(box, p.width) else before_space = null;
                out.min = @max(out.min, p.x);
            },
        }
    }
    // (The marker of a list item stands on a line, beside a float or where something positioned was met too: nothing else is on that, and it has the indent. In an item with
    // nothing in it at all Chrome 160 alone has it so.)
    if (indent > 0 and collector.pieces.items.len != 0 and hasMarkerOutside(collector.ctx.tree, index)) {
        line += indent;
        run += indent;
    }
    out.max = @max(out.max, line - trailing_space + floats.most);
    out.min = @max(out.min, run - run_space);
    // (A hanging indent is of each line but the first, and as narrow as it can be the text has some.)
    if (indents.other > 0 and indents.first == 0) out.min = @min(out.min + indents.other, @max(out.max, out.min));
    // "the effective max-content size is floored by the min-content size" (CSS Sizing 3 2.1): an indent of less than nothing makes a line
    // narrower than the float beside it.
    out.max = @max(out.max, out.min);
    return out;
}

/// How wide the floats of a line are at the most beside one another: one that
/// clears those before it is below them (Chrome and Firefox).
const FloatsOfLine = struct {
    at_left: f64 = 0,
    at_right: f64 = 0,
    most: f64 = 0,

    fn add(self: *FloatsOfLine, box: *const Box, width: f64) void {
        const clear = box.style.clear;
        if (clear == .left or clear == .both) self.at_left = 0;
        if (clear == .right or clear == .both) self.at_right = 0;
        if (box.out_of_flow == .float_left) self.at_left += width else self.at_right += width;
        self.most = @max(self.most, self.at_left + self.at_right);
    }
};

/// The pieces of `parent`'s inline content, for `intrinsic`. (On the stack once for
/// each box around, as `Collector.collect` is.)
fn flatten(collector: *Collector, parent: Index) Allocator.Error!void {
    var it = collector.ctx.tree.children(parent);
    while (it.next()) |child| switch (try flattenOne(collector, child)) {
        .passed => {},
        .inline_box => {
            try flatten(collector, child);
            try flattenEnd(collector, child, parent);
        },
        .measured => try flattenMeasured(collector, child, parent, try block.intrinsicOuter(collector.ctx, child)),
    };
}

/// The pieces of `child`, but for what is in an inline box and for one whose own
/// widths are asked.
noinline fn flattenOne(collector: *Collector, child: Index) Allocator.Error!enum { passed, inline_box, measured } {
    const c = collector.ctx.tree.get(child);
    if (c.out_of_flow != .no) {
        if (c.out_of_flow.isFloat()) return .measured;
        if (c.out_of_flow != .legend) try collector.emit(collector.outOfFlow(child));
        return .passed;
    }
    switch (c.kind) {
        .text => try collector.text(child),
        .line_break => {
            if (collector.ctx.tree.has_rubies and ruby.hasLineBreak(collector.ctx.tree, child)) return .passed;
            try collector.emit(.{ .kind = .forced_break, .box = child });
            collector.after_space = true;
        },
        .inline_box => {
            const pad = style_mod.paddings(c.style, 0);
            const margins = style_mod.margins(c.style, 0);
            const side = startOf(c.style);
            if (!Collector.isSameInBoth(c.style)) collector.holdsMore();
            try collector.emitEdge(.open, child, .{ margins[side] orelse 0, c.style.border[side], pad[side] });
            if (c.html_role == .word_break) try collector.breaksWord(child);
            return .inline_box;
        },
        .block, .anonymous_block, .atomic_inline => return .measured,
    }
    return .passed;
}

noinline fn flattenEnd(collector: *Collector, child: Index, parent: Index) Allocator.Error!void {
    const style = collector.ctx.tree.get(child).style;
    const side = endOf(style);
    try collector.emitEdge(.close, child, .{ style_mod.margins(style, 0)[side] orelse 0, style.border[side], style_mod.paddings(style, 0)[side] });
    collector.leaves(child, parent);
}

noinline fn flattenMeasured(collector: *Collector, child: Index, parent: Index, outer: block.Intrinsic) Allocator.Error!void {
    const c = collector.ctx.tree.get(child);
    collector.holdsMore();
    const kind: PieceKind = if (c.out_of_flow.isFloat()) .out_of_flow else if (c.kind == .atomic_inline) .atomic else .block;
    if (kind == .atomic and collector.takesAtomic(child)) collector.meets(true);
    try collector.emit(.{ .kind = kind, .box = child, .width = outer.max, .x = outer.min });
    switch (kind) {
        .atomic => {
            collector.stands(parent);
            collector.after_space = false;
            if (collector.ctx.tree.has_rubies) {
                try collector.asksBeyond(child);
                collector.goesOver();
            }
        },
        .block => collector.after_space = true,
        else => {},
    }
}

test "a line that looks for room passes each edge of a float once: its steps are no more than the edges, in 64ths, 60ths and tenths of a px, and with room short by less than what counts (CSS 2 9.5; GitHub #1126)" {
    const testing = std.testing;
    for (0..3000) |round| {
        var prng: std.Random.DefaultPrng = .init(round);
        const random = prng.random();
        const length = struct {
            fn of(r: std.Random, most: u32) f64 {
                const unit = ([_]f64{ 1.0 / 64.0, 1.0 / 60.0, 0.1 })[r.uintLessThan(usize, 3)];
                return unit * @as(f64, @floatFromInt(r.uintLessThan(u32, @intFromFloat(@as(f64, @floatFromInt(most)) / unit))));
            }
        }.of;
        var floats: block.FloatContext = .{};
        defer floats.deinit(testing.allocator);
        const count = 1 + random.uintLessThan(usize, 12);
        var met: f64 = 0;
        for (0..count) |_| {
            met += length(random, 8);
            _ = try floats.place(testing.allocator, if (random.boolean()) .left else .right, length(random, 150), length(random, 40), met, 0, 180);
        }
        // One that is counted from the top of a block further down, where the floats are.
        const breaker: Breaker = .{ .ctx = undefined, .index = undefined, .allocator = undefined, .available = .{ .width = 180, .height = null, .floats = &floats, .bfc_y = length(random, 60) }, .width = 180, .line_estimate = 20, .strut = undefined, .wraps = true, .stack = undefined, .parent_top = undefined };
        for (0..8) |_| {
            // A word as wide as the room somewhere, or within a hair of it, or wider than all.
            const room_left, const room_right = breaker.band(length(random, 120), breaker.line_estimate);
            const word = room_right - room_left + ([_]f64{ -1.5 * grain, -grain, -0.5 * grain, 0, 0.5 * grain, grain, 1.5 * grain, 60 })[random.uintLessThan(usize, 8)];
            var y = length(random, 60);
            var steps: usize = 0;
            while (true) {
                const from, const to = breaker.band(y, breaker.line_estimate);
                if (from + word <= to + grain) break;
                const lower = breaker.below(y) orelse break;
                try testing.expect(lower > y);
                y = lower;
                steps += 1;
                if (steps > 2 * count) return error.TestUnexpectedResult;
            }
        }
    }
}
