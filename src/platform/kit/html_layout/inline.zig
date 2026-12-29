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
const invariant = @import("invariant");
const hot = invariant.hot;
const platform = @import("platform");
const bidi = @import("bidi.zig");
const box_tree = @import("box_tree.zig");
const block = @import("block.zig");
const line_order = @import("line_order.zig");
const line_breaks = @import("line_breaks.zig");
const columns = @import("columns.zig");
const style_mod = @import("style.zig");
const text_metrics = @import("text_metrics.zig");

const Box = box_tree.Box;
const Index = box_tree.Index;
const Tree = box_tree.Tree;
const Font = text_metrics.Font;
const LayoutStyle = platform.LayoutStyle;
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
    /// How wide the hyphen is that is seen behind this word where a line ends at it:
    /// it ends with a soft one (CSS Text 3 5.3). The line has to have room for that.
    hyphen: f32 = 0,
    /// A letter of a word that is too long for a line, or the last one of an
    /// element that the word goes on from: a line that has no better place
    /// breaks after it (`Collector.splitLongWords`, `Collector.goesOn`).
    splits: bool = false,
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

pub const Collector = struct {
    ctx: *block.Context,
    /// The formatting context's scratch arena (block.Scratch): the pieces,
    /// and a text-transformed copy while it is segmented.
    allocator: Allocator,
    pieces: std.ArrayList(Piece) = .empty,
    /// The last piece emitted was a collapsible space (or nothing yet):
    /// the next collapsible space is removed (CSS Text 3 4.1.1 phase I).
    after_space: bool = true,
    available: block.Available,
    container_width: f64,
    /// There is a `block` piece.
    has_block: bool = false,
    /// Some word may be broken anywhere, where no line has room for it
    /// (`splitLongWords`).
    may_split: bool = false,
    /// The last word, space or atomic inline that what comes next may be on a
    /// line with, and the nearest box around both (`meets`).
    last: ?usize = null,
    around: Index = box_tree.none,
    /// The last letter, or space, that text which comes next may be a pair with, and its piece (`joins`).
    letter: ?struct { cp: u21, piece: usize, face: *const text_metrics.Face, size: f64 } = null,
    /// What is before the text that comes next, for where a line may end: the
    /// texts of a line are one, through the elements that they are in (CSS
    /// Text 3 5.5: "inline box boundaries do not introduce a ... soft wrap
    /// opportunity").
    place: line_breaks.Before = .{},
    /// How wide the hyphen is of the soft one that `place` ends with (`softHyphen`).
    hyphen: f32 = 0,
    /// A letter runs from right to left here, or a box: what is on a line may be in
    /// another order than the text.
    turns: bool = false,
    /// `line_order.resolve`'s.
    paragraphs: std.ArrayList(line_order.Paragraph) = .empty,

    fn emit(self: *Collector, piece: Piece) Allocator.Error!void {
        try self.pieces.append(self.allocator, piece);
        switch (piece.kind) {
            .word, .space => {},
            .open, .close => invariant.fail(@src(), "the edge of an inline box is `emitEdge`'s"),
            .atomic, .out_of_flow, .word_break => self.letter = null,
            .forced_break, .block => {
                self.last = null;
                self.letter = null;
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
            .normal, .embed, .bidi_override => style.vertical_align.kind != .baseline,
        };
        if (apart or edge[0] != 0 or edge[1] != 0 or edge[2] != 0) self.letter = null;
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
        if (!atomic and before.kind == .space) return;
        if (self.ctx.tree.get(self.around).style.text_wrap_mode == .wrap) before.break_after = true;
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
        before.splits = true;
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
                _ = try block.layoutBlockLevel(self.ctx, child, inside, .shrink);
                if (what == .atomic_inline) try self.stand(child, parent);
            },
        };
    }

    /// Inline-level `child` comes next: its pieces, but for what is in an inline box
    /// and what an atomic inline's or a float's layout, in `inside`, says. (A float
    /// is laid out here, which has it in its cache when `Breaker` has a place for it.
    /// Functions of their own, as `close` and `stand` are, for `collect` is on the
    /// stack once for each box around: block.Midway.)
    noinline fn meet(self: *Collector, child: Index, inside: *block.Available) Allocator.Error!enum { passed, inline_box, atomic_inline, float } {
        const tree = self.ctx.tree;
        const c = tree.get(child);
        tree.showAll(child);
        if (c.out_of_flow != .no) {
            if (c.out_of_flow == .legend) return .passed;
            try self.emit(.{ .kind = .out_of_flow, .box = child });
            if (!c.out_of_flow.isFloat()) return .passed;
            inside.* = self.available;
            inside.width = self.container_width;
            inside.floats = null;
            inside.clamp = null;
            inside.trims = .{};
            return .float;
        }
        // Inline flow content takes its place and fragments from this
        // layout alone: what an earlier one gave it goes (a box on no
        // line has none, at 0, 0).
        switch (c.kind) {
            .text, .line_break, .inline_box => {
                tree.fragment_garbage += c.fragment_count;
                c.fragment_count = 0;
                c.x = 0;
                c.y = 0;
                c.width = 0;
                c.height = 0;
                // An inline box sets its sides below.
                c.margin = @splat(0);
                c.padding = @splat(0);
                c.baseline = std.math.nan(f64);
                c.flags.overflow_valid = false;
                if (c.flags.block_line) try tree.setLineArea(self.ctx.allocator, child, null);
            },
            else => {},
        }
        switch (c.kind) {
            .text => try self.text(child),
            .line_break => {
                try self.emit(.{ .kind = .forced_break, .box = child });
                self.after_space = true;
            },
            .inline_box => {
                const pad = style_mod.paddings(c.style, self.container_width);
                const margins = style_mod.margins(c.style, self.container_width);
                c.padding = pad;
                const border = c.border();
                c.margin = .{ 0, margins[right] orelse 0, 0, margins[left] orelse 0 };
                if (c.style.position == .relative) {
                    if (tree.items.items.len != 0) block.readsHeight(self.ctx, child);
                    try tree.setOffset(self.ctx.allocator, child, block.relativeOffset(tree, child, self.container_width, self.available.height));
                }
                if (!self.turns) self.turns = line_order.turns(c.style);
                const side = startOf(c.style);
                try self.emitEdge(.open, child, .{ c.margin[side], border[side], c.padding[side] });
                if (c.html_role == .word_break) try self.breaksWord(child);
                return .inline_box;
            },
            // Laid out where the lines before it end (`Breaker`).
            .block, .anonymous_block => {
                try self.emit(.{ .kind = .block, .box = child });
                self.has_block = true;
                self.after_space = true;
            },
            .atomic_inline => {
                inside.* = .{ .width = self.container_width, .height = self.available.height, .quirk_height = self.available.quirk_height };
                return .atomic_inline;
            },
        }
        return .passed;
    }

    /// What is in inline box `child` of box `parent` was met.
    noinline fn close(self: *Collector, child: Index, parent: Index) Allocator.Error!void {
        const c = self.ctx.tree.get(child);
        const side = endOf(c.style);
        try self.emitEdge(.close, child, .{ c.margin[side], c.border()[side], c.padding[side] });
        self.leaves(child, parent);
    }

    /// Atomic inline `child` of box `parent` was laid out.
    noinline fn stand(self: *Collector, child: Index, parent: Index) Allocator.Error!void {
        const a = self.ctx.tree.get(child);
        if (self.takesAtomic(child)) self.meets(true);
        try self.emit(.{ .kind = .atomic, .box = child, .width = a.width + a.margin[left] + a.margin[right] });
        self.stands(parent);
        self.after_space = false;
    }

    /// Atomic inline `child` comes next: whether a line may end before it.
    fn takesAtomic(self: *Collector, child: Index) bool {
        const tree = self.ctx.tree;
        if (tree.has_turned) if (box_tree.Builder.combinedIn(tree, child)) |own| return self.takesCombined(own);
        return self.place.takesObject();
    }

    /// Text box `index`, which is one upright letter, comes next: before it and behind it lines end as if it was not one (CSS Writing Modes 4 9.1.2: "For line
    /// breaking before and after the composition, it is treated as a regular inline with its actual contents").
    noinline fn takesCombined(self: *Collector, index: Index) bool {
        const data = std.mem.trim(u8, box_tree.shownOf(self.ctx.tree, self.ctx.reader, index).shown, " \t\n\r\x0c");
        const rules = rulesOf(self.ctx.tree.get(index).style);
        var may: ?bool = null;
        var i: usize = 0;
        while (i < data.len) {
            const cp = text_metrics.decoded(data, &i);
            const before = self.place.takes(rules, cp, data[i..]);
            if (may == null) may = before;
        }
        // (Spaces alone are seen as a square with nothing in it.)
        return may orelse self.place.takesObject();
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

        fn spaceWidth(self: *Passage) f64 {
            if (self.space == null) self.space = self.font.width(" ");
            return self.space.?;
        }
    };

    /// White-space processing, segmentation and the widths of one text box, all as its letters are read, once: most of a page's text is words of
    /// ASCII with a space behind each, and nothing asks what a line's end is in one (`Reading.addWord`).
    fn text(self: *Collector, index: Index) Allocator.Error!void {
        const box = self.ctx.tree.get(index);
        const style = box.style;
        // Read from the source (borrowed until its next read: nothing below
        // reads it again before the text is segmented).
        const read = box_tree.shownForLines(self.ctx.tree, self.ctx.reader, index);
        const data = read.shown;
        const font = Font.of(style);
        const face = font.face;
        const collapse = style.white_space_collapse == .collapse or style.white_space_collapse == .preserve_breaks;
        const keep_newlines = style.white_space_collapse != .collapse;
        const spaces_as_letters = style.white_space_collapse == .break_spaces;
        const wrap = style.text_wrap_mode == .wrap;
        const rules = rulesOf(style);
        // Between two letters or digits of ASCII a line ends in these alone.
        const whole = rules.words != .break_all and rules.strictness != .anywhere;
        if (wrap and style.overflow_wrap != .normal) self.may_split = true;
        var it: Passage = .{ .index = index, .font = font };
        // A text is shaped as one through the elements that it is in, as far as its font goes (Blink's InlineNode::ShapeText).
        if (self.letter) |last| if (last.face == face and last.size == font.size) {
            it.word.before = last.cp;
            it.ended = last.piece;
        };
        var i: usize = 0;
        while (i < data.len) {
            const first = data[i];
            // A word begins behind a space, or goes on.
            if (whole and it.behind != .told and face.letters[first] != 0) {
                if (it.start == null) {
                    self.joins(&it, first);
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
                        if (!tab) self.joins(&it, ' ');
                        // Under break-spaces one takes up room as a letter does,
                        // with a break after it (CSS Text 3 3, `break-spaces`).
                        const width = it.spaceWidth();
                        try self.append(.{ .kind = if (spaces_as_letters) .word else .space, .box = index, .width = if (tab) 8 * width else width, .break_after = wrap, .hangs = wrap and !spaces_as_letters, .from = @intCast(i), .len = 1 });
                        self.stood(&it, if (tab) 0 else ' ');
                        self.after_space = false;
                    } else if (!self.after_space) {
                        self.joins(&it, ' ');
                        try self.append(.{ .kind = .space, .box = index, .width = it.spaceWidth(), .collapsible = true, .break_after = wrap, .from = @intCast(i), .len = 1 });
                        self.stood(&it, ' ');
                        self.after_space = true;
                    } else if (wrap and !it.stands) if (self.last) |at| {
                        // It collapses into one that may be of another element, which wraps nothing: it "retains its soft wrap opportunity"
                        // (CSS Text 3 4.1.1).
                        const before = &self.pieces.items[at];
                        if (before.kind == .space) before.break_after = true;
                    };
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
            const space_before = it.behind == .space;
            self.settle(&it, data[0..i]);
            const goes_on = it.start == null and !space_before and self.place.parts(cp);
            const hyphen = self.hyphenBehind(&it);
            const may_end = self.place.takes(rules, cp, data[next..]);
            if (it.start == null) {
                // (A space of this text says itself whether a line may end at it.)
                if (may_end and !space_before) self.meets(false) else if (goes_on) self.goesOn();
                self.joins(&it, cp);
                it.start = i;
            } else if (may_end and wrap and !read.isInside(i)) {
                try self.wordEnds(&it, data, i, true, hyphen);
                self.joins(&it, cp);
                it.start = i;
            }
            it.word.add(face, cp);
            if (whole and face.letters[first] != 0) it.behind = .alphanumeric;
            i = next;
        }
        if (it.start != null) try self.wordEnds(&it, data, data.len, false, self.hyphenBehind(&it));
        self.settle(&it, data);
        if (it.word.before != 0) self.letter = .{ .cp = it.word.before, .piece = it.ended, .face = face, .size = font.size };
        if (it.stands) {
            self.last = it.ended;
            self.around = box.parent;
        }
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
        if (before != line_breaks.soft_hyphen) self.hyphen = if (before == '-' or before == 0x2010) 0 else @floatCast(it.font.hyphen());
    }

    /// The width of the hyphen that is seen where a line ends before what comes next: 0 where that is not behind a soft one.
    inline fn hyphenBehind(self: *const Collector, it: *const Passage) f32 {
        return if (it.behind == .told and self.place.cp == line_breaks.soft_hyphen) self.hyphen else 0;
    }

    /// (`ArrayList.append` calls for room each time, and a text has a piece for every three letters.)
    inline fn append(self: *Collector, piece: Piece) Allocator.Error!void {
        if (self.pieces.items.len == self.pieces.capacity) try self.pieces.ensureUnusedCapacity(self.allocator, 1);
        self.pieces.appendAssumeCapacity(piece);
    }

    /// The letter `cp` begins a piece: what the face has between the one before and it is in the width of the piece before.
    inline fn joins(self: *Collector, it: *Passage, cp: u21) void {
        const units = it.font.face.kerning.between(it.word.before, cp);
        if (units != 0) self.pieces.items[it.ended].width += @as(f64, @floatFromInt(units)) * it.font.size / text_metrics.units_per_em;
        it.word.before = 0;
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
        const width = it.font.widthAsOne(data[from..to]) orelse it.word.width(it.font);
        try self.append(.{ .kind = .word, .box = it.index, .width = width, .break_after = break_after, .hyphen = hyphen, .from = @intCast(from), .len = @intCast(to - from) });
        it.start = null;
        it.ended = self.pieces.items.len - 1;
        it.stands = true;
        it.word = .{ .before = it.word.before };
        self.after_space = false;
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
    /// by `indent`, is a letter a piece from here on (`Piece.splits`): most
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

    fn appendLetters(self: *Collector, out: *std.ArrayList(Piece), letters: *Letters, piece: Piece) Allocator.Error!void {
        const style = self.ctx.tree.get(piece.box).style;
        if (piece.kind != .word or style.overflow_wrap == .normal or style.text_wrap_mode != .wrap) return out.append(self.allocator, piece);
        const font = Font.of(style);
        const word = letters.of(self.ctx, &piece);
        // (One glyph: a line ends beside it.)
        if (font.widthAsOne(word.shown[piece.from..][0..piece.len]) != null) return out.append(self.allocator, piece);
        // The last one has what stands between it and what comes after the word.
        var width = piece.width;
        var at: usize = piece.from;
        const end = at + piece.len;
        while (at < end) {
            const len = word.letterAt(at, end);
            const letter = word.shown[at..][0..len];
            const own = if (at + len == end) width else font.width(letter) + font.between(text_metrics.lastLetter(letter), text_metrics.ends(word.shown[at + len .. end])[0]);
            width -= own;
            try out.append(self.allocator, .{ .kind = .word, .box = piece.box, .width = own, .splits = true, .from = @intCast(at), .len = @intCast(len) });
            at += len;
        }
        const last = &out.items[out.items.len - 1];
        last.splits = piece.splits;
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

/// Where the text of `style` has a line end (CSS Text 3 5.1, 5.2).
fn rulesOf(style: *const LayoutStyle) line_breaks.Rules {
    return .{
        .words = switch (style.word_break) {
            .normal, .break_word => .normal,
            .break_all => .break_all,
            .keep_all => .keep_all,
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
    var collector: Collector = .{ .ctx = ctx, .allocator = level.allocator(), .available = available.*, .container_width = available.width };
    collector.turns = ctx.tree.get(index).style.direction == .rtl;
    // Room for a short paragraph's pieces at once: an arena's list that
    // grows is an allocation and a copy each time it doubles.
    try collector.pieces.ensureTotalCapacity(collector.allocator, 32);
    try collector.collect(index);
    if (collector.pieces.items.len != 0) try inLines(&collector, index, top_separated, parent_top, lines);
}

/// `index`'s pieces, all collected, in its lines. Not in `layout`, whose frame
/// is on the stack once for each inline-block in another while they are
/// collected (box_tree.max_depth).
noinline fn inLines(collector: *Collector, index: Index, top_separated: bool, parent_top: *box_tree.Strut, lines: *Lines) Allocator.Error!void {
    if (collector.may_split) try collector.splitLongWords(collector.container_width, indentOf(collector.ctx.tree, index, collector.container_width));
    // (A control is asked for its lines, and has them from left to right yet.)
    if (collector.ctx.lines_of_text != null) collector.turns = false;
    if (collector.turns) try line_order.resolve(collector, index);
    var breaker: Breaker = undefined;
    try breaker.begin(collector, index, top_separated, parent_top);
    try breaker.breakLines(collector.pieces.items);
    try breaker.finish(collector, index);
    lines.* = breaker.result;
}

/// The indent of the first line of `index`'s inline content, which is `width`
/// wide. An indent is of the first line of a block (CSS Text 3 8.1), which is
/// not that of an anonymous one after another block in it.
fn indentOf(tree: *const Tree, index: Index, width: f64) f64 {
    const box = tree.get(index);
    const indent = style_mod.resolveOr(box.style, box.style.text_indent, width, 0);
    if (indent == 0 or box.kind != .anonymous_block or tree.isFirstInFlow(index)) return indent;
    // (Around the text of a flex container or a grid it is an item, whose first line this is.)
    return if (box.parent != box_tree.none and tree.get(box.parent).isItemContainer()) indent else 0;
}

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
        });
    }
}

const Metrics = struct { above: f64, below: f64, ascent: f64, descent: f64 };

/// An inline box's (or the strut's) extent above and below the baseline:
/// its font's ascent and descent, and the leading around them (CSS 2 10.8.1;
/// `leadingAbove`).
fn metricsOf(style: *const LayoutStyle, font: Font) Metrics {
    const ascent = font.ascent();
    const descent = font.descent();
    const height = style_mod.lineHeight(style, font);
    // (So the two make up `height` to the last digit.)
    const above = ascent + style_mod.leadingAbove(height - (ascent + descent));
    return .{ .above = above, .below = height - above, .ascent = ascent, .descent = descent };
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
fn alignOf(tree: *const box_tree.Tree, index: Index, above: f64, below: f64) Align {
    var out: Align = .{};
    var at = index;
    var over = above;
    var under = below;
    while (true) {
        const b = tree.get(at);
        const style = b.style;
        const parent = if (b.parent != box_tree.none) tree.get(b.parent) else b;
        switch (style.vertical_align.kind) {
            .baseline => {},
            .sub => out.shift += parent.style.font_size / 5 + 1,
            .super => out.shift -= parent.style.font_size / 3 + 1,
            .length => out.shift -= style_mod.resolveOr(style, style.vertical_align.length, style_mod.lineHeight(style, Font.of(style)), 0),
            .text_top => out.shift += over - Font.of(parent.style).ascent(),
            .text_bottom => out.shift += Font.of(parent.style).descent() - under,
            .middle => out.shift += (over - under - Font.of(parent.style).xHeight()) / 2,
            .top, .bottom => |edge| return .{ .from = if (edge == .top) .top else .bottom, .shift = out.shift, .edge = at, .extent = .{ .above = over, .below = under } },
        }
        if (parent.kind != .inline_box) return out;
        at = b.parent;
        if (parent.style.vertical_align.kind == .baseline) continue;
        const m = metricsOf(parent.style, Font.of(parent.style));
        over = m.above;
        under = m.below;
    }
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
    /// There is a block between its lines.
    has_block: bool = false,
    /// The inline boxes open at the end of the lines so far.
    open: std.ArrayList(Index) = .empty,
    lines: std.ArrayList(Line) = .empty,
    /// The first one's.
    indent: f64 = 0,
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
    /// The first line that a line-clamp container cuts off: that one and all after it.
    cut: ?usize = null,
    /// The directions that the lines run in, where some letters run the other way (`Collector.turns`).
    paragraphs: []const line_order.Paragraph = &.{},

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

    noinline fn begin(self: *Breaker, collector: *const Collector, index: Index, top_separated: bool, parent_top: *box_tree.Strut) Allocator.Error!void {
        const tree = collector.ctx.tree;
        const style = tree.get(index).style;
        self.* = .{
            .ctx = collector.ctx,
            .index = index,
            .allocator = collector.allocator,
            .available = collector.available,
            .width = collector.container_width,
            .line_estimate = style_mod.lineHeight(style, Font.of(style)),
            .strut = metricsOf(style, Font.of(style)),
            .wraps = style.text_wrap_mode == .wrap,
            .from_right = style.direction == .rtl,
            .marked = block.hasMarker(style) and !collector.has_block and !columns.asksFor(style),
            .marker = tree.markerOn(index),
            .has_block = collector.has_block,
            .indent = indentOf(tree, index, collector.container_width),
            .stack = .{ .at_top = !top_separated },
            .parent_top = parent_top,
            .paragraphs = collector.paragraphs.items,
        };
        if (collector.available.trims.any()) self.beginTrimmed(collector.pieces.items, style);
        try self.lines.ensureTotalCapacity(self.allocator, 4);
    }

    noinline fn beginTrimmed(self: *Breaker, pieces: []const Piece, style: *const LayoutStyle) void {
        self.trims = self.available.trims;
        if (self.trims.start) self.lead = if (overIsLast(self.ctx.tree, self.index)) self.strut.below - Font.of(style).under(style.text_box_under) else self.strut.above - Font.of(style).over(style.text_box_over);
        if (!self.trims.end) return;
        self.last = pieces.len;
        while (self.last > 0 and pieces[self.last - 1].kind != .block and !shows(self.ctx.tree, &pieces[self.last - 1])) self.last -= 1;
    }

    /// `line`, which is seen and ends before piece `end`, begins and ends with its letters where that is asked of it (CSS Inline 3 6.2): "trim the block-start side of the first
    /// formatted line to the specified metric of its root inline box", whatever else makes the line high, and likewise its end. Where the line ends in the block. (A line lower than its
    /// letters grows to them, as in Chrome 160 and Firefox 162: "to the specified metric". Safari 27.3 takes from a line, and gives nothing. A box at the top of the line goes with that
    /// in the two, which is above the block then; Safari holds it to the block's edge.)
    noinline fn trimmed(self: *Breaker, line: *Line, end: usize) f64 {
        const style = self.ctx.tree.get(self.index).style;
        const font = Font.of(style);
        if (self.trims.start) {
            const cut = self.outside(line, font, .first);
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
        const cut = self.outside(line, font, .last);
        line.cut[1] = cut;
        self.result.lines_end -= cut;
        return bottom_edge - cut;
    }

    /// How much of `line` is between that edge of it and what `text-box-edge` names of its letters there: what is over them may be on the last side (`overIsLast`).
    fn outside(self: *const Breaker, line: *const Line, font: Font, side: enum { first, last }) f64 {
        const style = self.ctx.tree.get(self.index).style;
        const is_over = (side == .first) != overIsLast(self.ctx.tree, self.index);
        return if (is_over) line.baseline - font.over(style.text_box_over) else line.height - line.baseline - font.under(style.text_box_under);
    }

    /// Every line has its height: what stands on it has its place, and the inline
    /// boxes their fragments.
    noinline fn finish(self: *Breaker, collector: *const Collector, index: Index) Allocator.Error!void {
        const pieces = collector.pieces.items;
        const lines = self.lines.items;
        const tree = self.ctx.tree;
        const cut = self.cut orelse lines.len;
        const in_flow = holdsMore(pieces);
        // One that is on a line and was met on none stands at the corner of its container, over what is there.
        if (builtin.mode == .debug) for (pieces) |*p| if (self.isWaitingFloat(p)) std.debug.panic("html_layout: a float that was put nowhere", .{});
        if (collector.turns) {
            var placing: line_order.Placing = .{ .ctx = self.ctx, .scratch = self.allocator, .index = index, .width = self.width, .pieces = pieces, .lines = lines, .in_flow = in_flow };
            try placing.all(collector.paragraphs.items);
            for (try tree.setLineTops(self.ctx.allocator, index, lines.len), lines) |*own, *line| own.* = line.top;
            try keepFragments(self.ctx, self.allocator, placing.spans.items, lines, cut);
        } else {
            for (lines) |*line| try place(self.ctx, index, self.width, pieces, line, in_flow);
            // The text of a control is asked for its lines, and for nothing else.
            if (self.ctx.lines_of_text) |out| try keepLines(&self.ctx.tree.given_text.?, pieces, lines, out) else {
                try keepFragments(self.ctx, self.allocator, try spansOf(tree, self.allocator, pieces, lines), lines, cut);
            }
        }
        if (cut < lines.len) for (pieces[lines[cut].start..]) |*p| switch (p.kind) {
            .atomic, .block => try tree.suppressed.put(self.ctx.allocator, p.box, 0),
            .out_of_flow => if (tree.get(p.box).out_of_flow.isFloat()) try tree.suppressed.put(self.ctx.allocator, p.box, 0),
            .word, .space, .open, .close, .forced_break, .word_break => {},
        };
        if (collector.has_block) self.result.flow = self.stack.finish();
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
        return bandAt(self.available, self.width, @max(0, reach - self.lead), y, self.from_right);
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
        return (floats.clearance(box.style.clear) orelse return 0) - self.available.bfc_y;
    }

    /// The first position below `y`, from the container's content box's top,
    /// where a line has more room, floats being beside it at `y`; null when
    /// none is.
    fn below(self: *const Breaker, y: f64) ?f64 {
        const floats = self.available.floats orelse return null;
        return block.goingDown(y, (floats.widerBelow(self.available.bfc_y + y) orelse return null) - self.available.bfc_y);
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
            .open, .close => width += p.width,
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
                    x += p.width;
                },
                .close => {
                    begun -|= 1;
                    x += p.width;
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

    /// The lines of `pieces`, and the blocks between them. (On the stack while each of those is laid out: `breakTo` is not.)
    fn breakLines(self: *Breaker, pieces: []Piece) Allocator.Error!void {
        var at: usize = 0;
        while (try self.breakTo(pieces, &at)) {
            try self.placeBlock(pieces[at].box, at);
            self.result.height = self.stack.next();
            at += 1;
        }
    }

    /// The lines from piece `begun` up to the next block, which that is then. False at the end.
    noinline fn breakTo(self: *Breaker, pieces: []Piece, begun: *usize) Allocator.Error!bool {
        var start = begun.*;
        var y = self.result.height;
        // The first line that something is on has the indent.
        var indents = start == 0;
        // How far down it looks for floats, and the piece that it ends before, as that has no room on it (`heldBy`): at one place the first grows and the
        // second is an earlier one each time that it is built again.
        var reach = self.line_estimate;
        var without = pieces.len;
        var top_of_these = y;
        while (start < pieces.len and pieces[start].kind != .block) {
            const from = if (indents) self.indent else 0;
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
                    reach = self.line_estimate;
                    without = pieces.len;
                }
                band_left, band_right = self.band(y, reach);
                floats_wait = false;
                var x: f64 = band_left + from;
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
                            if (p.collapsible and !has_content) {
                                p.skipped = true;
                                p.x = x;
                                continue;
                            }
                            if (opened.wide and !opened.hanging and x - spaces > band_right + grain) if (opened.before(self.ctx.tree, pieces, last_break) orelse last_split orelse last_hyphen) |at| {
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
                                last_break = i;
                                in_word = false;
                            }
                        },
                        .open, .close => {
                            p.x = x;
                            x += p.width;
                            if (p.width != 0) {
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
                                    if (self.leavesLess(y, reach, try self.heightOf(pieces[start..i], is_first), band_left, band_right)) {
                                        switch (try self.heldBy(pieces, start, i, y, reach, band_left, band_right, is_first)) {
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
                                const word = x + p.width + if (p.break_after) edges else restOfWord(pieces, i);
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
                                end = at + 1;
                                break;
                            };
                            p.x = x;
                            x += p.width;
                            has_content = true;
                            spaces = 0;
                            opened = .{ .last_break = last_break, .content = i };
                            in_word = true;
                            if (p.splits) last_split = i;
                            if (p.break_after) {
                                (if (p.hyphen == 0 or x + p.hyphen + edges <= band_right + grain) &last_break else &last_hyphen).* = i;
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
                            last_break = i;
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
            const hyphenated = end < pieces.len and last.kind == .word and last.break_after and last.hyphen != 0;
            const last_word: ?usize = if (hyphenated) end - 1 else null;
            const unhyphenated = last.width;
            if (hyphenated) last.width += last.hyphen;
            // (An empty box can be what has no room on it.)
            end = @min(self.endOfBoxes(pieces, end, next, band_right), without);
            const on_line = pieces[start..end];
            // A space ending the line hangs: it is not measured (4.1.2),
            // whatever inline boxes end or are empty after it.
            var j = on_line.len;
            while (j > 0) : (j -= 1) {
                const p = &on_line[j - 1];
                if (p.kind == .space and p.collapsible) {
                    p.skipped = true;
                    continue;
                }
                switch (p.kind) {
                    .open, .close, .out_of_flow, .forced_break, .word_break => continue,
                    else => break,
                }
            }
            // Re-measure the line's pieces up to `end` (a break moved some).
            var line: Line = .{ .start = start, .end = end, .width = measure(on_line, band_left + from), .left = band_left, .room = band_right - band_left, .indent = from, .top = y, .hyphenated = last_word, .emptied = emptied };
            const is_first = self.lines.items.len == 0 and !emptied;
            if (!try self.stand(&line, on_line, is_first, reach, band_left, band_right)) {
                switch (try self.heldBy(pieces, start, end, y, reach, band_left, band_right, is_first)) {
                    .reach => |further| reach = further,
                    .without => |at| without = at,
                }
                last.width = unhyphenated;
                continue;
            }
            reach = self.line_estimate;
            without = pieces.len;
            // (The end of the text is as a line break in it.)
            const wrapped = end < pieces.len and last.kind != .forced_break and pieces[end].kind != .block;
            if (behindLine(on_line)) |spaces_behind| if (wrapped or line.width > band_right) self.hang(&line, on_line, band_left + from, spaces_behind, wrapped);
            // One that nothing is on has no height, so that what is beside it is at its top alone: it may have been put where a whole line has room.
            if (!line.visible) if (self.available.floats) |floats| if (floats.count != 0) {
                const own_left, const own_right = bandAt(self.available, self.width, 0, y, self.from_right);
                line.left = own_left;
                line.room = own_right - own_left;
                line.width = measure(on_line, own_left + from);
            };
            if (line.visible and self.trims.any()) y = self.trimmed(&line, end) else y += line.height;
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
            }
            indents = indents and emptied;
            start = end;
        }
        begun.* = start;
        self.result.height = y;
        return start < pieces.len;
    }

    /// Block-level `child` of an inline box, piece `at`, has the next line.
    fn placeBlock(self: *Breaker, child: Index, at: usize) Allocator.Error!void {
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
    /// (Behind a space that goes over the end of the line, `right_end`, it is on the next one in both.) Piece `next` is there in any case: a positioned box that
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
                    if (begun != 0 or (self.mayPart(p) and p.x > right_end + grain)) break;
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

    /// The width of the preserved spaces that end a line, whatever inline boxes end or are empty behind them; null without one.
    fn behindLine(on_line: []const Piece) ?f64 {
        var width: ?f64 = null;
        var i = on_line.len;
        while (i > 0) : (i -= 1) switch (on_line[i - 1].kind) {
            .space => if (on_line[i - 1].hangs) {
                width = (width orelse 0) + on_line[i - 1].width;
            } else break,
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
            const shift = aligned(style, rtl, slack);
            // The room on the side that the line runs to.
            const room = @min(spaces, @max(0, if (rtl) shift else slack - shift));
            line.behind = if (rtl) room else 0;
            rest = spaces - room;
            if (rest <= 0) return;
        }
        var i = on_line.len;
        while (i > 0 and rest > 0) : (i -= 1) {
            const p = &on_line[i - 1];
            switch (p.kind) {
                .space => {
                    if (!p.hangs) break;
                    const given = @min(rest, p.width);
                    p.width -= given;
                    rest -= given;
                },
                .open, .close, .out_of_flow, .forced_break, .word_break => {},
                else => break,
            }
        }
        const right_end = measure(on_line, from);
        if (!wrapped) line.width = right_end;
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
    /// and a line that has nothing but a line break, or a `<wbr>`, is as high as the box
    /// that this is in says. Blink counts a side on the line where it is, not on each that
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
        var break_in: Index = box_tree.none;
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
                .forced_break, .word_break => if (break_in == box_tree.none) {
                    break_in = tree.get(p.box).parent;
                },
                .close, .out_of_flow, .block => {},
            }
        }
        if (alone and break_in != box_tree.none) try self.countText(&extent, break_in);
        return extent;
    }

    /// A text that is in `holder`, an inline box or the block container, stands on the line.
    fn countText(self: *const Breaker, extent: *Extent, holder: Index) Allocator.Error!void {
        if (self.ctx.tree.get(holder).kind == .inline_box) return self.countBox(extent, holder);
        try extent.add(self.allocator, self.ctx.tree, holder, .{}, self.strut.above, self.strut.below);
    }

    /// What inline box `index`, with its line height, adds to a line.
    fn countBox(self: *const Breaker, extent: *Extent, index: Index) Allocator.Error!void {
        const tree = self.ctx.tree;
        const style = tree.get(index).style;
        const m = metricsOf(style, Font.of(style));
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
        self.open.clearRetainingCapacity();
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
        var extent: Extent = undefined;
        if (quirky) extent = try self.countQuirky(on_line) else {
            extent = .{ .above = self.strut.above, .below = self.strut.below };
            // Inline boxes still open from earlier lines are on this one too.
            for (self.open.items) |b| try self.countBox(&extent, b);
        }
        var visible = self.marked and is_first;
        if (is_first) if (self.marker) |marker| {
            extent.above = @max(extent.above, marker.above);
            extent.below = @max(extent.below, marker.below);
            visible = true;
        };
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
            switch (p.kind) {
                .open => if (!quirky) try self.countBox(&extent, p.box),
                .atomic => {
                    const a = tree.get(p.box);
                    const outer_height = a.height + a.margin[top] + a.margin[bottom];
                    const base = atomicBaseline(tree, p.box);
                    try extent.add(self.allocator, tree, p.box, alignOf(tree, p.box, base, outer_height - base), base, outer_height - base);
                },
                .word, .space, .forced_break, .close, .out_of_flow, .block, .word_break => {},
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
fn bandAt(available: block.Available, width: f64, height: f64, y: f64, from_right: bool) struct { f64, f64 } {
    const floats = available.floats orelse return .{ 0, width };
    if (floats.count == 0) return .{ 0, width };
    const x0 = available.bfc_x;
    const y0 = available.bfc_y + y;
    const l, const r = floats.band(y0, y0 + @max(height, 1), x0, x0 + width);
    return if (from_right) .{ @min(l, r) - x0, r - x0 } else .{ l - x0, @max(l, r) - x0 };
}

/// Where an inline box is, from the content box of block container `container`,
/// that is alone on a line at `y` in the place of `child`: beside the floats,
/// after the indent if it is the first line, where `text-align` has a line of no
/// width. A box of no size, it is the static position of a positioned one: its
/// left edge, or its right one in a right-to-left container.
pub fn aloneOnLine(tree: *const Tree, container: Index, child: Index, available: block.Available, y: f64) f64 {
    const style = tree.get(container).style;
    const band_left, const band_right = bandAt(available, available.width, style_mod.lineHeight(style, Font.of(style)), y, style.direction == .rtl);
    var indent = style_mod.resolveOr(style, style.text_indent, available.width, 0);
    if (indent != 0 and !tree.isFirstInFlow(child)) indent = 0;
    const at = band_left + aligned(style, style.direction == .rtl, band_right - band_left - indent);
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
/// `style` that has `slack` left; `rtl`: the line runs from right to left.
pub fn aligned(style: *const LayoutStyle, rtl: bool, slack: f64) f64 {
    // Contents too long for the line "are start-aligned: any content that
    // doesn't fit overflows the line box's end edge" (CSS Text 3 6.1).
    if (slack < 0) return if (rtl) slack else 0;
    return switch (style.text_align) {
        .right => slack,
        .center => slack / 2,
        .end => if (rtl) 0 else slack,
        .start, .match_parent, .justify => if (rtl) slack else 0,
        .left => 0,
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
    const shift = aligned(style, style.direction == .rtl, line.room - (line.width - line.left)) - line.behind;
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

/// Those of the lines of a formatting context that are in the order of its text.
///
/// An inline box goes from where the line has come to as it begins, or where the line begins, to where the line has come to as it ends: over the
/// margins, borders and paddings of the boxes in it, of which a negative one takes back what is before it (Gecko's nsLineLayout::EndSpan, Blink's
/// InlineLayoutStateStack::ComputeInlinePositions).
fn spansOf(tree: *const Tree, scratch: Allocator, pieces: []const Piece, lines: []const Line) Allocator.Error![]Span {
    // Per line, a span per box: [first x, last x] - and which boxes were
    // open at its start.
    var spans: std.ArrayList(Span) = .empty;
    try spans.ensureTotalCapacity(scratch, pieces.len + lines.len);
    var open: std.ArrayList(usize) = .empty; // indexes into spans, per box currently open
    var open_boxes: std.ArrayList(Index) = .empty;
    try open.ensureTotalCapacity(scratch, 8);
    try open_boxes.ensureTotalCapacity(scratch, 8);
    for (lines, 0..) |line, li| {
        // Boxes open from before continue on this line.
        open.clearRetainingCapacity();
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
        var text_span: ?usize = null;
        for (pieces[line.start..line.end], line.start..) |p, i| {
            switch (p.kind) {
                .open => {
                    const b = tree.get(p.box);
                    for (open.items) |si| spans.items[si].reach(p.x, p.x + p.width);
                    try spans.append(scratch, .{ .box = p.box, .line = li, .x0 = p.x + b.margin[left], .x1 = p.x + p.width });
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
                        s.reach(p.x, p.x + p.width - b.margin[right]);
                        _ = open.orderedRemove(k - 1);
                        break;
                    }
                    for (open.items) |si| spans.items[si].reach(p.x, p.x + p.width);
                    if (std.mem.lastIndexOfScalar(Index, open_boxes.items, p.box)) |at| _ = open_boxes.orderedRemove(at);
                    text_span = null;
                },
                .word, .space, .atomic, .forced_break => {
                    if (p.skipped and p.kind != .forced_break) continue;
                    const x1 = p.x + (if (p.kind == .forced_break) 0 else p.width);
                    for (open.items) |si| spans.items[si].reach(p.x, x1);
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
                        if (text_span != null and spans.items[text_span.?].box == p.box) {
                            const own = &spans.items[text_span.?];
                            own.x1 = @max(own.x1, x1 - hyphen);
                        } else {
                            try spans.append(scratch, .{ .box = p.box, .line = li, .x0 = p.x, .x1 = x1 - hyphen });
                            text_span = spans.items.len - 1;
                        }
                        if (hyphen != 0) try spans.append(scratch, .{ .box = p.box, .line = li, .x0 = x1 - hyphen, .x1 = x1 });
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

/// The fragments of each inline box and text box in the context: one rect
/// per span that it has (CSS 2 9.4.2, CSSOM View 6's getClientRects: the
/// border box of each fragment). Those of the lines from `cut` on are cut off.
fn keepFragments(ctx: *block.Context, scratch: Allocator, spans: []Span, lines: []const Line, cut: usize) Allocator.Error!void {
    const tree = ctx.tree;
    // Fragments in box order: each box's spans, in the order they were
    // met (line by line), become its rects - the spans sorted by box, stably.
    sorting.stable(Span, spans, {}, struct {
        fn lessThan(_: void, a: Span, b: Span) bool {
            return a.box < b.box;
        }
    }.lessThan);
    var rects: std.ArrayList(platform.Rect) = .empty;
    var runs: std.ArrayList(box_tree.TextRun) = .empty;
    var first: usize = 0;
    while (first < spans.len) {
        const box_index = spans[first].box;
        var end = first;
        while (end < spans.len and spans[end].box == box_index) end += 1;
        const own = spans[first..end];
        first = end;
        const b = tree.get(box_index);
        const is_last = overIsLast(tree, box_index);
        rects.clearRetainingCapacity();
        runs.clearRetainingCapacity();
        // Its rectangle without the lines of the blocks in it.
        var area: ?platform.Rect = null;
        var on_block_line = false;
        var shown: ?usize = null;
        for (own) |sp| {
            if (sp.line >= cut and shown == null) shown = rects.items.len;
            const line = lines[sp.line];
            if (!line.visible and b.kind == .text) continue;
            if (b.kind == .inline_box and (line.block or !line.visible)) {
                if (line.emptied and own.len > 1 and !isSeenEmpty(tree, box_index)) continue;
                // A line with nothing on it has no height, nor has what is on
                // it.
                const from = if (std.math.isInf(sp.x0)) line.left else sp.x0;
                try rects.append(scratch, .{ .x = from, .y = line.top, .width = if (line.block) sp.x1 - from else 0, .height = line.height });
                if (line.block) on_block_line = true;
                continue;
            }
            const font = Font.of(b.style);
            // (An inline box is as high as its `text-box-trim` says, wherever it stands, and what it is in no lower: CSS Inline 3 6.2. A text has the style of the box that it is in.)
            // (What is over the line may be at its last side.)
            const trims_over, const trims_under = if (b.kind != .inline_box) .{ false, false } else if (is_last) .{ b.style.text_box_trim_end, b.style.text_box_trim_start } else .{ b.style.text_box_trim_start, b.style.text_box_trim_end };
            const ascent = font.over(if (trims_over) b.style.text_box_over else .text);
            const descent = font.under(if (trims_under) b.style.text_box_under else .text);
            // A text stands where the inline box around it does.
            const on = if (b.kind == .inline_box) box_index else b.parent;
            const baseline = if (on != box_tree.none and tree.get(on).kind == .inline_box) inline_baseline: {
                const m = metricsOf(tree.get(on).style, Font.of(tree.get(on).style));
                break :inline_baseline baselineOn(&line, alignOf(tree, on, m.above, m.below));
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
            if (sp.run.last != 0) try runs.append(scratch, sp.run);
            area = if (area) |a| around(a, rect) else rect;
        }
        if (on_block_line) try tree.setLineArea(ctx.allocator, box_index, area orelse .{});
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
    try flatten(&collector, index);
    return widthsOf(&collector, index);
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

/// `intrinsic` of the pieces that `collector` has of `index`'s content.
noinline fn widthsOf(collector: *const Collector, index: Index) Allocator.Error!block.Intrinsic {
    var out: block.Intrinsic = .{};
    var line: f64 = 0;
    // Since the last place where a line may break.
    var run: f64 = 0;
    var at_line_start = true;
    // The space that ends the line, and the run: it hangs.
    var trailing_space: f64 = 0;
    var run_space: f64 = 0;
    // A margin of the first line, once something is on it. A percentage of it
    // counts for nothing here (CSS Text 3 8.1).
    var indent = indentOf(collector.ctx.tree, index, 0);
    var letters: Collector.Letters = .{};
    // Behind an indent of less than nothing the words, pictures and letters of the first line go on as long as they need no room at all: `run` has them all then,
    // and is less than nothing. What is seen in part is on that line too, and takes the part.
    // (By the letter - "Typically, the inline size that would fit around its contents if all soft wrap opportunities within the box were taken", CSS Sizing 3 2.1 -
    // each would have the box be as wide as it is. A box all of whose words are hidden is 0 wide in all three browsers. So is one with pictures in Firefox 162 and
    // Safari 27.3; in Chrome 160 it is as wide as the widest of them: docs/deviations.md, GitHub #2127.)
    var is_under = indent < 0;
    // The last thing on the line is a letter that a line may end behind.
    var taken_apart = false;
    // Behind a space that a line may end at: what is before that, and which boxes began since. What ends there, or is empty, stays on the line
    // before it (`Breaker.endOfBoxes`), as in Chrome and Firefox. (Behind a hyphen or an image each has the edges with the next word.)
    var before_space: ?f64 = null;
    var begun: usize = 0;
    var floats: FloatsOfLine = .{};
    const keeps_pictures = keepsPictures(collector.ctx, index);
    for (collector.pieces.items, 0..) |*p, i| {
        if (taken_apart and p.kind != .close) {
            if (p.kind != .space) {
                out.min = @max(out.min, run);
                run = 0;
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
                indent = 0;
                is_under = false;
                out.max = @max(out.max, line - trailing_space + floats.most);
                floats = .{};
                line = 0;
                trailing_space = 0;
                out.min = @max(out.min, run - run_space);
                run = 0;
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
                line += indent + p.width;
                run += indent;
                indent = 0;
                trailing_space = if (p.collapsible) p.width else 0;
                if (is_under and run + p.width <= 0) {
                    run += p.width;
                    run_space = trailing_space;
                    continue;
                }
                is_under = false;
                if (p.break_after) {
                    const own = run - run_space;
                    out.min = @max(out.min, own);
                    if (own != 0 or before_space == null) before_space = own;
                    begun = 0;
                    run = 0;
                    run_space = 0;
                } else {
                    run += p.width;
                    run_space = trailing_space;
                }
            },
            .word, .atomic, .open, .close => {
                // (An inline box with nothing in it is on the line too: Safari alone
                // has one with no edges before the indent. GitHub #1157.)
                line += indent + p.width;
                run += indent;
                indent = 0;
                // Where a line ends at a soft hyphen there is room for the hyphen,
                // but in a word that may end anywhere before it.
                var hyphen: f64 = p.hyphen;
                if (p.kind == .word) {
                    const style = collector.ctx.tree.get(p.box).style;
                    if (breaksAnywhere(style)) {
                        hyphen = 0;
                        // Each of its letters may end a line.
                        const text = letters.of(collector.ctx, p);
                        const font = Font.of(style);
                        var at: usize = p.from;
                        while (at < p.from + p.len) {
                            const len = text.letterAt(at, p.from + p.len);
                            if (at > p.from and !(is_under and run <= 0)) {
                                is_under = false;
                                run = 0;
                            }
                            run += font.width(text.shown[at..][0..len]);
                            out.min = @max(out.min, run);
                            at += len;
                        }
                    } else run += p.width;
                    taken_apart = p.splits and style.overflow_wrap == .anywhere;
                } else run += if (p.kind == .atomic) p.x else p.width;
                if (p.kind == .word or p.kind == .atomic) {
                    at_line_start = false;
                    trailing_space = 0;
                    run_space = 0;
                    before_space = null;
                } else if (before_space) |own| {
                    if (p.kind == .open) begun += 1 else begun -|= 1;
                    if (begun == 0) {
                        before_space = own + run;
                        out.min = @max(out.min, own + run);
                        run = 0;
                    }
                }
                if (is_under and run <= 0) continue;
                if (p.break_after and !(keeps_pictures and isAtPicture(collector, i))) {
                    is_under = false;
                    out.min = @max(out.min, run + hyphen);
                    run = 0;
                }
            },
            .word_break => {
                out.min = @max(out.min, run - run_space);
                run = 0;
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
    // "the effective max-content size is floored by the min-content size" (CSS Sizing 3 2.1): an indent of less than nothing makes a line narrower than the float
    // beside it.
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
        if (c.out_of_flow != .legend) try collector.emit(.{ .kind = .out_of_flow, .box = child });
        return .passed;
    }
    switch (c.kind) {
        .text => try collector.text(child),
        .line_break => {
            try collector.emit(.{ .kind = .forced_break, .box = child });
            collector.after_space = true;
        },
        .inline_box => {
            const pad = style_mod.paddings(c.style, 0);
            const margins = style_mod.margins(c.style, 0);
            const side = startOf(c.style);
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
    const kind: PieceKind = if (c.out_of_flow.isFloat()) .out_of_flow else if (c.kind == .atomic_inline) .atomic else .block;
    if (kind == .atomic and collector.takesAtomic(child)) collector.meets(true);
    try collector.emit(.{ .kind = kind, .box = child, .width = outer.max, .x = outer.min });
    switch (kind) {
        .atomic => {
            collector.stands(parent);
            collector.after_space = false;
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
