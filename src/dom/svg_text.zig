//! Where each letter of a drawing's text is (SVG 2 11.5 "Text layout -- Algorithm"; GitHub #1167).
//!
//! The algorithm begins with a line of text that "a CSS-based text renderer" set, and moves its letters as `x`, `y`, `dx`, `dy`, `rotate`,
//! `textLength`, `text-anchor` and a path say. How wide a letter is only the renderer knows (platform.measureText). The rest is arithmetic,
//! and it is here; what is read of the tree, the styles and the attributes is read in svg_geometry.zig, which has the boxes and the hits of
//! these letters too, and keeps them with the rest of its drawing.
//!
//! A LETTER is a typographic character: a code point with the marks that stand on it. The attributes count code points, of which a letter has
//! one or more (`Letter.characters`); the methods of the DOM count UTF-16 code units, and that is for who has the text. "Addressable"
//! characters are all that there are here: what white space processing takes away, and what is in an element that is not displayed, is not
//! among the letters.
//!
//! Letters that run from right to left are in the order in which they are seen, one stretch of text with a place of its own after the other (`Letter.level`).
//!
//! APPROXIMATION: they are on one line, whatever `white-space` and `inline-size` say. Of the browsers Firefox alone begins a new line at a
//! preserved line break, and none has `inline-size`.
//!
//! Blink and Gecko have a line of the page's own layout, and move its fragments and frames (svg_text_layout_algorithm.cc after NG inline
//! layout; SVGTextFrame::DoGlyphPositioning over an anonymous block). WebKit sets the text itself (SVGTextLayoutEngine), and so does Crane: a
//! renderer would have a second kind of a box to make, which no page has, for what is one call here.

const std = @import("std");
const bidi = @import("glyphs").bidi;
const NodeBase = @import("node_base.zig").NodeBase;

const Allocator = std.mem.Allocator;

/// Which way the line goes (CSS Writing Modes 4 3.1), of the whole text by its text element.
pub const Mode = enum {
    horizontal,
    /// `vertical-rl` and `vertical-lr`, which are one here: there is one line.
    vertical,
    sideways_right,
    sideways_left,

    /// How far the line is turned from the x axis, in degrees.
    fn turn(self: Mode) f64 {
        return switch (self) {
            .horizontal => 0,
            .vertical, .sideways_right => 90,
            .sideways_left => -90,
        };
    }
};

/// What an element gives the text in it: the `text` element, a `tspan`, a `textPath`, or an `a` between them.
pub const Part = struct {
    /// Of its letters the first, and behind the last.
    first: u32 = 0,
    end: u32 = 0,
    /// "The lists of values from the corresponding attributes", empty for one that is not there or that is none.
    x: []const f64 = &.{},
    y: []const f64 = &.{},
    dx: []const f64 = &.{},
    dy: []const f64 = &.{},
    rotate: []const f64 = &.{},
    /// `textLength`, for one that has it.
    length: ?f64 = null,
    /// `lengthAdjust`: `spacingAndGlyphs`.
    stretches: bool = false,
    anchor: Anchor = .start,
    rtl: bool = false,
    /// The path of a `textPath`, and null in it for one that names none.
    on_path: ?OnPath = null,
    /// Among the parts, the one around it.
    around: u32 = 0,
};

pub const Anchor = enum { start, middle, end };

/// The path that a `textPath` sets its text on.
pub const OnPath = struct {
    /// Null for a reference that is none, and for a path of nothing: "an empty path".
    path: ?Path,
    /// `startOffset`, in the units of the path.
    offset: f64 = 0,

    pub const Path = struct {
        context: *const anyopaque,
        /// The point at a distance along the path, and the way there in degrees.
        at: *const fn (context: *const anyopaque, distance: f64) Place,
        length: f64,
        /// It ends where it begins, and has no other subpath.
        closed: bool,
    };
};

pub const Place = struct { x: f64 = 0, y: f64 = 0, angle: f64 = 0 };

pub const Letter = struct {
    /// How many characters of the text it is: each has a value of its own in the lists of the attributes.
    characters: u32 = 1,
    /// How far the next one is on the line, where nothing moves it.
    advance: f64,
    /// A letter that stands upright in a vertical text (CSS Writing Modes 4 5.1).
    upright: bool = false,
    /// By the Unicode Bidirectional Algorithm: of an odd one the line runs from right to left.
    level: bidi.Level = 0,
    /// How far it stands over the line (`baseline-shift`).
    ///
    /// DEPARTURE: the text has it in the line from its first step on, so that a `y` on the letter takes it away again and lets the letters
    /// behind it down by as much (Firefox 162). Here a letter stands over its own `y` too, as in Chrome 160. docs/deviations.md.
    raise: f64 = 0,

    /// Where its alignment point is, in the coordinates of the text element, and what `rotate` and a path turn it by.
    x: f64 = 0,
    y: f64 = 0,
    turn: f64 = 0,
    /// By how much it is longer on the line than its font has it (`lengthAdjust: spacingAndGlyphs`).
    longer: f64 = 1,
    /// Off the end of its path: it is drawn nowhere.
    hidden: bool = false,

    /// The angle of the letter in degrees, its own up being the page's at 0 (`getRotationOfChar()`).
    pub fn rotation(self: Letter, mode: Mode) f64 {
        return self.turn + if (self.upright) 0 else mode.turn();
    }

    /// Whether it begins at its right side.
    pub fn goesLeft(self: Letter) bool {
        return self.level & 1 != 0;
    }

    /// Where its advance begins (`getStartPositionOfChar()`).
    pub fn startOf(self: Letter, mode: Mode) [2]f64 {
        return if (self.goesLeft()) self.farSide(mode) else .{ self.x, self.y };
    }

    /// Where its advance ends (`getEndPositionOfChar()`).
    pub fn endOf(self: Letter, mode: Mode) [2]f64 {
        return if (self.goesLeft()) .{ self.x, self.y } else self.farSide(mode);
    }

    fn farSide(self: Letter, mode: Mode) [2]f64 {
        const way = degrees(self.turn + mode.turn());
        return .{ self.x + self.advance * way[0], self.y + self.advance * way[1] };
    }
};

/// The text of a `text` element, set: its letters, whose they are, and how high they stand.
pub const Text = struct {
    mode: Mode,
    letters: []const Letter,
    /// Where each letter comes from.
    from: []const From,
    runs: []const Run,
    /// The text element, and each one in it that has a box.
    spans: []const Span,
    /// How many UTF-16 code units are before each letter, and in all of them: the DOM's methods count these.
    units: []const u32,

    pub const From = struct {
        run: u32,
        /// Its characters in the data of the run's Text node, in bytes: from the first one, to behind the last.
        first: u32,
        end: u32,
    };

    /// What stands in one Text node.
    pub const Run = struct {
        node: *NodeBase,
        element: *NodeBase,
        /// Of its font, over and under the alphabetic baseline.
        ascent: f64,
        descent: f64,
        /// How large the font is: a letter that stands upright in a vertical text is as wide.
        size: f64,
        /// How far that baseline is under the point that `x` and `y` place (`dominant-baseline`, `alignment-baseline`).
        drop: f64,
    };

    pub const Span = struct { element: *NodeBase, first: u32, end: u32 };

    /// The letters in `element`; null where it has no part in the text.
    pub fn in(self: *const Text, element: *const NodeBase) ?Letters {
        for (self.spans) |span| if (span.element == element) return .{ .text = self, .first = span.first, .end = span.end };
        return null;
    }

    pub fn runOf(self: *const Text, letter: usize) *const Run {
        return &self.runs[self.from[letter].run];
    }

    const Cell = struct { left: f64, top: f64, right: f64, bottom: f64 };

    /// The glyph cell of a letter in its own coordinates, from where it begins and with its up as up: as far as its advance, and as high as
    /// its font (8.10 has "the full em box"; so all three browsers).
    fn cellOf(self: *const Text, i: usize) Cell {
        const letter = self.letters[i];
        const run = self.runOf(i);
        if (!letter.upright) return .{ .left = 0, .top = run.drop - run.ascent, .right = letter.advance, .bottom = run.drop + run.descent };
        // Its line goes down through the middle of it, where the baseline is the central one.
        const off = (run.ascent - run.descent) / 2 - run.drop;
        return .{ .left = off - run.size / 2, .top = 0, .right = off + run.size / 2, .bottom = letter.advance };
    }

    /// The corners of the glyph cell of a letter, or of a box that is by `beyond` larger on each side.
    pub fn cornersOf(self: *const Text, i: usize, beyond: f64) [4][2]f64 {
        const letter = self.letters[i];
        const cell = self.cellOf(i);
        const way = degrees(letter.rotation(self.mode));
        var out: [4][2]f64 = undefined;
        for (&out, 0..) |*corner, n| {
            const x = if (n % 2 == 0) cell.left - beyond else cell.right + beyond;
            const y = if (n < 2) cell.top - beyond else cell.bottom + beyond;
            corner.* = .{ letter.x + x * way[0] - y * way[1], letter.y + x * way[1] + y * way[0] };
        }
        return out;
    }

    /// The two ends of the side of a letter's glyph cell that a caret stands at, before it or behind it.
    pub fn sideOf(self: *const Text, i: usize, is_behind: bool) [2][2]f64 {
        const corners = self.cornersOf(i, 0);
        const is_far = is_behind != self.letters[i].goesLeft();
        if (self.letters[i].upright) return if (is_far) corners[2..4].* else corners[0..2].*;
        return if (is_far) .{ corners[1], corners[3] } else .{ corners[0], corners[2] };
    }

    /// Whether a point is nearer to where the letter ends than to where it begins.
    pub fn isBehindMiddle(self: *const Text, i: usize, x: f64, y: f64) bool {
        const letter = self.letters[i];
        const from = letter.startOf(self.mode);
        const end = letter.endOf(self.mode);
        return (x - from[0]) * (end[0] - from[0]) + (y - from[1]) * (end[1] - from[1]) > letter.advance * letter.advance / 2;
    }

    /// How far a point is from the middle of a letter's glyph cell.
    pub fn distanceTo(self: *const Text, i: usize, x: f64, y: f64) f64 {
        const corners = self.cornersOf(i, 0);
        return std.math.hypot(x - (corners[0][0] + corners[3][0]) / 2, y - (corners[0][1] + corners[3][1]) / 2);
    }

    /// Whether a point is on the glyph cell of a letter that is shown. Where one cell ends the next one begins: the point is on that.
    pub fn isOn(self: *const Text, i: usize, x: f64, y: f64) bool {
        const letter = self.letters[i];
        if (letter.hidden) return false;
        const cell = self.cellOf(i);
        const way = degrees(letter.rotation(self.mode));
        const across = (x - letter.x) * way[0] + (y - letter.y) * way[1];
        const down = (y - letter.y) * way[0] - (x - letter.x) * way[1];
        if (across < cell.left or down < cell.top) return false;
        return if (letter.upright) across <= cell.right and down < cell.bottom else across < cell.right and down <= cell.bottom;
    }
};

/// The letters of an element, as the DOM's methods count them (11.13.1): an index is one of their UTF-16 code units.
pub const Letters = struct {
    text: *const Text,
    first: u32,
    end: u32,

    pub fn count(self: Letters) u32 {
        return self.text.units[self.end] - self.text.units[self.first];
    }

    /// The letter that `index` is a part of (11.13.1 "find the typographic character"); null for one beyond the last.
    pub fn at(self: Letters, index: u32) ?u32 {
        if (index >= self.count()) return null;
        const unit = self.text.units[self.first] + index;
        var letter = self.first;
        var beyond = self.end;
        while (beyond - letter > 1) {
            const middle = letter + (beyond - letter) / 2;
            if (self.text.units[middle] <= unit) letter = middle else beyond = middle;
        }
        return letter;
    }

    /// The advances of the letters that begin at one of `length` indexes from `index` on (11.13.1 getSubStringLength()); null for an index
    /// beyond the last.
    pub fn lengthOf(self: Letters, index: u32, length: u32) ?f64 {
        const units = self.text.units;
        const from = units[self.first] + index;
        const to = from +| length;
        var letter = self.at(index) orelse return null;
        if (units[letter] < from) letter += 1;
        var sum: f64 = 0;
        while (letter < self.end and units[letter] < to) : (letter += 1) sum += self.text.letters[letter].advance;
        return sum;
    }

    /// The index of the letter whose glyph cell the point is on, the last one of several (11.13.1 getCharNumAtPosition()).
    pub fn under(self: Letters, x: f64, y: f64) ?u32 {
        var letter = self.end;
        while (letter > self.first) {
            letter -= 1;
            if (self.text.isOn(letter, x, y)) return self.text.units[letter] - self.text.units[self.first];
        }
        return null;
    }
};

/// Whether a character stands upright in a vertical text of `text-orientation: mixed` (CSS Writing Modes 4 5.1; Unicode Standard Annex 50:
/// U and Tu, by their blocks). The rest is turned with its line.
pub fn standsUpright(character: u21) bool {
    return switch (character) {
        0xa7, 0xa9, 0xae, 0xb1, 0xbc...0xbe, 0xd7, 0xf7 => true,
        // Hangul letters; signs that are as wide as an ideograph.
        0x1100...0x11ff, 0x2016, 0x2020, 0x2021, 0x2030, 0x2031, 0x203b, 0x203c, 0x2042, 0x2047...0x2049, 0x2051 => true,
        0x2100...0x2101, 0x2103...0x2109, 0x210f, 0x2113...0x2114, 0x2116...0x2117, 0x211e...0x2123, 0x2125, 0x2127, 0x2129, 0x212e => true,
        0x2135...0x213f, 0x2145...0x214a, 0x214c...0x214d, 0x214f...0x2189, 0x218c...0x218f, 0x221e, 0x2234...0x2235 => true,
        0x2300...0x2307, 0x230c...0x231f, 0x2324...0x2328, 0x232b, 0x237d...0x239a, 0x23be...0x23cd, 0x23cf, 0x23d1...0x23db => true,
        0x23e2...0x2422, 0x2424...0x24ff, 0x25a0...0x2619, 0x2620...0x2767, 0x2776...0x2793, 0x2b12...0x2b2f, 0x2b50...0x2b59 => true,
        // CJK, but for the brackets, dashes and marks that lie with the line.
        0x2b97, 0x2bb8...0x2bd1, 0x2bd3...0x2beb, 0x2bf0...0x2bff, 0x2e50...0x2e51, 0x2e80...0x3007, 0x3012...0x3013, 0x3020...0x302f => true,
        0x3031...0x309f, 0x30a1...0x30fb, 0x30fd...0xa4cf, 0xa960...0xa97f, 0xac00...0xd7ff, 0xe000...0xfaff, 0xfe10...0xfe1f => true,
        0xfe30...0xfe48, 0xfe50...0xfe57, 0xfe5f...0xfe62, 0xfe67...0xfe6f, 0xff01...0xff07, 0xff0a...0xff0c, 0xff0e...0xff19 => true,
        0xff1f...0xff3a, 0xff3c, 0xff3e, 0xff40...0xff5a, 0xffe0...0xffe2, 0xffe4...0xffe7, 0xfff0...0xfff8, 0xfffc...0xfffd => true,
        0x13000...0x1345f, 0x14400...0x1467f, 0x16fe0...0x18d8f, 0x1aff0...0x1b2ff, 0x1d000...0x1d1ff, 0x1d2e0...0x1d37f => true,
        0x1d800...0x1daaf, 0x1f000...0x1f7ff, 0x1f900...0x1faff, 0x20000...0x3fffd, 0xf0000...0xffffd, 0x100000...0x10fffd => true,
        else => false,
    };
}

/// The cosine and the sine of an angle in degrees, exact at the corners.
pub fn degrees(angle: f64) [2]f64 {
    const turned = @mod(angle, 360);
    if (turned == 0) return .{ 1, 0 };
    if (turned == 90) return .{ 0, 1 };
    if (turned == 180) return .{ -1, 0 };
    if (turned == 270) return .{ 0, -1 };
    const radians = std.math.degreesToRadians(turned);
    return .{ @cos(radians), @sin(radians) };
}

/// Set `letters`, a line of text in `parts`, the first of which is the text element's and each before what is in it.
pub fn set(allocator: Allocator, letters: []Letter, parts: []const Part, mode: Mode) Allocator.Error!void {
    if (letters.len == 0) return;
    var arena_state: std.heap.ArenaAllocator = .init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var setter: Setter = .{
        .letters = letters,
        .parts = parts,
        .mode = mode,
        .along = try arena.alloc(f64, letters.len),
        .across = try arena.alloc(f64, letters.len),
        .begins = try arena.alloc(bool, letters.len),
        .innermost = try arena.alloc(u32, letters.len),
        .path_of = try arena.alloc(?u32, letters.len),
    };
    try setter.run(arena);
}

/// Both axes are the line's: `along` it, from its start, and `across` it, to the right of the way that it goes. The line of a horizontal text
/// goes along x and has y across it; a vertical one goes down, and x across it is to the left. So the steps of the algorithm, which it has
/// twice where the "horizontal" flag decides, are once here, and an advance is never negative.
const Setter = struct {
    letters: []Letter,
    parts: []const Part,
    mode: Mode,
    along: []f64,
    across: []f64,
    /// "Anchored chunk": the letter begins what `text-anchor` moves as one.
    begins: []bool,
    /// The innermost part of each letter, and the `textPath` that it is in.
    innermost: []u32,
    path_of: []?u32,

    fn run(self: *Setter, arena: Allocator) Allocator.Error!void {
        const letters = self.letters;
        var characters: u32 = 0;
        for (letters) |letter| characters += letter.characters;

        // Steps 1 and 2: a line that begins at 0, 0.
        var end: f64 = 0;
        for (letters, self.along, self.across, self.begins, self.innermost, self.path_of) |letter, *along, *across, *begins, *innermost, *path| {
            along.* = end;
            across.* = 0;
            begins.* = false;
            innermost.* = 0;
            path.* = null;
            end += letter.advance;
        }
        for (self.parts, 0..) |part, i| for (part.first..part.end) |at| {
            self.innermost[at] = @intCast(i);
            if (part.on_path != null) self.path_of[at] = @intCast(i);
        };

        // Step 3, by characters: what an element inside says goes before what one around it does.
        const moved = try arena.alloc(Moves, characters);
        @memset(moved, .{});
        const first_of = try arena.alloc(u32, letters.len + 1);
        first_of[0] = 0;
        for (letters, 0..) |letter, i| first_of[i + 1] = first_of[i] + letter.characters;
        for (self.parts) |part| {
            const own = moved[first_of[part.first]..first_of[part.end]];
            for (part.x, 0..) |value, i| if (i < own.len) {
                own[i].x = value;
            };
            for (part.y, 0..) |value, i| if (i < own.len) {
                own[i].y = value;
            };
            for (part.dx, 0..) |value, i| if (i < own.len) {
                own[i].dx = value;
            };
            for (part.dy, 0..) |value, i| if (i < own.len) {
                own[i].dy = value;
            };
            // "If the number of angles is less than the number of characters, the last one is of all the rest" (11.2.1).
            if (part.rotate.len != 0) for (own, 0..) |*one, i| {
                one.rotate = part.rotate[@min(i, part.rotate.len - 1)];
            };
        }

        // (Steps 1 and 2 have the line as it is seen, with each stretch of letters that has a place of its own by itself, as in Chrome 160 and Firefox 162.)
        try self.order(arena, moved, first_of);

        // Step 4, `dx` and `dy`. Those of a letter's further characters go to the next letter.
        const steps = try arena.alloc([2]f64, letters.len);
        var shift: [2]f64 = .{ 0, 0 };
        var handed_on: [2]f64 = .{ 0, 0 };
        for (letters, steps, 0..) |*letter, *step, i| {
            const own = moved[first_of[i]..first_of[i + 1]];
            letter.turn = own[0].rotate;
            step.* = self.toLine(.{ handed_on[0] + own[0].dx, handed_on[1] + own[0].dy });
            shift[0] += step[0];
            shift[1] += step[1];
            self.along[i] += shift[0];
            self.across[i] += shift[1];
            handed_on = .{ 0, 0 };
            for (own[1..]) |rest| {
                handed_on[0] += rest.dx;
                handed_on[1] += rest.dy;
            }
        }

        // Step 5, `textLength`: "child nodes are adjusted before parent nodes".
        var at = self.parts.len;
        while (at > 0) {
            at -= 1;
            if (self.parts[at].length) |length| self.stretch(at, length);
        }

        // Step 6, `x` and `y`. A letter's own `dx` and `dy` are from there on, which the text forgets (`<text y="9" dy=".35em">` is lower than 9
        // in every browser). In a `textPath` the one across the line says nothing, and the line begins anew at its start (w3c/svgwg#617).
        shift = .{ 0, 0 };
        for (0..letters.len) |i| {
            const own = moved[first_of[i]];
            const path = self.path_of[i];
            const enters = path != null and (i == 0 or self.path_of[i - 1] == null or self.path_of[i - 1].? != path.?);
            if (enters) shift = .{ steps[i][0] - self.along[i], steps[i][1] - self.across[i] };
            self.begins[i] = i == 0 or enters;
            const place = self.ofLine(own.x, own.y);
            if (place[0]) |along| {
                shift[0] = along + steps[i][0] - self.along[i];
                self.begins[i] = true;
            }
            if (place[1]) |across| if (path == null) {
                shift[1] = across + steps[i][1] - self.across[i];
                self.begins[i] = true;
            };
            self.along[i] += shift[0];
            self.across[i] += shift[1];
        }

        // Step 7, `text-anchor`: each stretch of letters from one that begins to the next.
        var from: usize = 0;
        while (from < letters.len) {
            var to = from + 1;
            while (to < letters.len and !self.begins[to]) to += 1;
            self.anchor(from, to);
            from = to;
        }

        // Step 8, and from the line to the coordinates of the text.
        self.placeOnPaths();
    }

    /// Puts letters that run both ways one beside the other as they are seen (UAX #9, L2).
    fn order(self: *Setter, arena: Allocator, moved: []const Moves, first_of: []const u32) Allocator.Error!void {
        for (self.letters) |letter| {
            if (letter.level != 0) break;
        } else return;
        const levels = try arena.alloc(bidi.Level, self.letters.len);
        for (levels, self.letters) |*level, letter| level.* = letter.level;
        const places = try arena.alloc(u32, levels.len);
        var from: usize = 0;
        while (from < levels.len) {
            var to = from + 1;
            while (to < levels.len) : (to += 1) {
                const own = &moved[first_of[to]];
                if (own.x != null or own.y != null) break;
            }
            bidi.reorder(levels[from..to], places[from..to]);
            var end = self.along[from];
            for (places[from..to]) |i| {
                self.along[from + i] = end;
                end += self.letters[from + i].advance;
            }
            from = to;
        }
    }

    const Moves = struct { x: ?f64 = null, y: ?f64 = null, dx: f64 = 0, dy: f64 = 0, rotate: f64 = 0 };

    /// (x, y) as a way along the line and across it.
    fn toLine(self: *const Setter, of: [2]f64) [2]f64 {
        return switch (self.mode) {
            .horizontal => of,
            .vertical, .sideways_right => .{ of[1], -of[0] },
            .sideways_left => .{ -of[1], of[0] },
        };
    }

    /// The same of two that may not be given.
    fn ofLine(self: *const Setter, x: ?f64, y: ?f64) [2]?f64 {
        return switch (self.mode) {
            .horizontal => .{ x, y },
            .vertical, .sideways_right => .{ y, if (x) |given| -given else null },
            .sideways_left => .{ if (y) |given| -given else null, x },
        };
    }

    fn fromLine(self: *const Setter, along: f64, across: f64) [2]f64 {
        return switch (self.mode) {
            .horizontal => .{ along, across },
            .vertical, .sideways_right => .{ -across, along },
            .sideways_left => .{ across, -along },
        };
    }

    /// Where the letters from `from` to `to` begin and end on the line.
    fn extent(self: *const Setter, from: usize, to: usize) [2]f64 {
        var least = std.math.inf(f64);
        var most = -std.math.inf(f64);
        for (self.letters[from..to], self.along[from..to]) |letter, along| {
            least = @min(least, along);
            most = @max(most, along + letter.advance);
        }
        return .{ least, most };
    }

    /// "Resolve text length" of one part. What stands behind the part goes on from where it ends now, which the text leaves to chance: its
    /// letters stay where they were, on top of the longer ones.
    fn stretch(self: *Setter, index: usize, length: f64) void {
        const part = self.parts[index];
        if (part.first == part.end) return;
        const least, const most = self.extent(part.first, part.end);
        const delta = length - (most - least);
        const letters = self.letters[part.first..part.end];
        const along = self.along[part.first..part.end];
        if (part.stretches) {
            if (!(most > least)) return;
            const scale = length / (most - least);
            for (letters, along) |*letter, *at| {
                at.* = least + (at.* - least) * scale;
                letter.advance *= scale;
                letter.longer *= scale;
            }
        } else {
            // "Each resolved descendant node is treated as if it were a single typographic character".
            var gaps: f64 = -1;
            for (part.first..part.end) |i| if (self.standsAlone(index, i)) {
                gaps += 1;
            };
            // One letter has nothing to be spread by.
            if (gaps <= 0) return;
            const each = delta / gaps;
            var shift: f64 = -each;
            for (part.first..part.end, along) |i, *at| {
                if (self.standsAlone(index, i)) shift += each;
                at.* += shift;
            }
        }
        for (self.along[part.end..]) |*at| at.* += delta;
    }

    /// Whether the letter `i` of the part `index` is one of those that are spread: not one behind the first of a part inside that has a
    /// `textLength` of its own.
    fn standsAlone(self: *const Setter, index: usize, i: usize) bool {
        var at = self.innermost[i];
        while (at != index) : (at = self.parts[at].around) {
            if (self.parts[at].length != null and self.parts[at].first != i) return false;
        }
        return true;
    }

    /// Step 7 for one chunk: `text-anchor` and `direction` of "the element the character at index i is in".
    fn anchor(self: *Setter, from: usize, to: usize) void {
        const part = self.parts[self.innermost[from]];
        const least, const most = self.extent(from, to);
        const at = self.along[from];
        const shift = switch (part.anchor) {
            .middle => at - (least + most) / 2,
            .start => at - if (part.rtl) most else least,
            .end => at - if (part.rtl) least else most,
        };
        for (self.along[from..to]) |*along| along.* += shift;
    }

    fn placeOnPaths(self: *Setter) void {
        // Where the text goes on behind a path: "the end of the path".
        var behind: ?[2]f64 = null;
        var left: ?u32 = null;
        for (self.letters, self.along, self.across, self.path_of, self.begins, 0..) |*letter, along, line, path, begins, i| {
            const across = line - letter.raise;
            const index = path orelse {
                if (left) |passed| {
                    left = null;
                    behind = null;
                    if (self.parts[passed].on_path.?.path) |its| {
                        const end = its.at(its.context, its.length);
                        const place = self.fromLine(along, line);
                        behind = .{ end.x - place[0], end.y - place[1] };
                    }
                }
                if (begins) behind = null;
                const place = self.fromLine(along, across);
                letter.x = place[0] + if (behind) |by| by[0] else 0;
                letter.y = place[1] + if (behind) |by| by[1] else 0;
                continue;
            };
            left = index;
            const on = self.parts[index].on_path.?;
            const its = on.path orelse {
                letter.hidden = true;
                continue;
            };
            // The way of a path is that of a horizontal line, and that of one that goes down. A line that goes up goes against it.
            const half = if (self.mode == .sideways_left) -letter.advance / 2 else letter.advance / 2;
            var middle = (if (self.mode == .sideways_left) -along else along) + half + on.offset;
            if (its.closed and its.length > 0) {
                // The text may go once around, from where `startOffset` has it.
                const part = self.parts[self.innermost[i]];
                const least: f64, const most: f64 = switch (part.anchor) {
                    .middle => .{ -its.length / 2, its.length / 2 },
                    .start => if (part.rtl) .{ -its.length, 0 } else .{ 0, its.length },
                    .end => if (part.rtl) .{ 0, its.length } else .{ -its.length, 0 },
                };
                letter.hidden = along + letter.advance / 2 < least or along + letter.advance / 2 > most;
                middle = @mod(middle, its.length);
            } else letter.hidden = middle < 0 or middle > its.length;
            const point = its.at(its.context, middle);
            const way = degrees(point.angle);
            // From the middle of the letter back to where it begins, and off the path by what is across the line. "The angle from the
            // positive y-axis to the tangent" is what turns a letter whose line is not horizontal.
            const off = if (self.mode == .sideways_left) -across else across;
            letter.x = point.x - half * way[0] - off * way[1];
            letter.y = point.y - half * way[1] + off * way[0];
            letter.turn += if (self.mode == .horizontal) point.angle else point.angle - 90;
        }
    }
};

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;

/// `count` letters of 10.
fn tens(comptime count: usize) [count]Letter {
    return @splat(.{ .advance = 10 });
}

fn expectAt(letters: []const Letter, want: []const [2]f64) !void {
    try testing.expectEqual(want.len, letters.len);
    for (letters, want, 0..) |letter, place, i| {
        errdefer std.debug.print("letter {d}: {d} {d}\n", .{ i, letter.x, letter.y });
        try testing.expectApproxEqAbs(place[0], letter.x, 1e-9);
        try testing.expectApproxEqAbs(place[1], letter.y, 1e-9);
    }
}

test "letters stand one behind the other, from where x and y say" {
    var letters = tens(4);
    try set(testing.allocator, &letters, &.{.{ .end = 4, .x = &.{ 5, 50 }, .y = &.{7} }}, .horizontal);
    try expectAt(&letters, &.{ .{ 5, 7 }, .{ 50, 7 }, .{ 60, 7 }, .{ 70, 7 } });
    try testing.expectEqual([2]f64{ 80, 7 }, letters[3].endOf(.horizontal));
}

test "what an element inside says goes before what one around it does, and dx and dy add up" {
    var letters = tens(5);
    const parts = [_]Part{
        .{ .end = 5, .x = &.{ 0, 100, 200, 300 }, .dy = &.{ 1, 1, 1 }, .rotate = &.{ 10, 20 } },
        .{ .first = 1, .end = 4, .x = &.{150}, .dx = &.{ 0, 5 }, .rotate = &.{45} },
    };
    try set(testing.allocator, &letters, &parts, .horizontal);
    try expectAt(&letters, &.{ .{ 0, 1 }, .{ 150, 2 }, .{ 205, 3 }, .{ 300, 3 }, .{ 310, 3 } });
    for (letters, [_]f64{ 10, 45, 45, 45, 20 }) |letter, turn| try testing.expectEqual(turn, letter.rotation(.horizontal));
}

test "a letter of two characters takes the first value, and hands on what the second one adds" {
    var letters = tens(3);
    letters[0].characters = 2;
    try set(testing.allocator, &letters, &.{.{ .end = 3, .x = &.{ 0, 500, 70 }, .dx = &.{ 0, 3 }, .rotate = &.{ 1, 2, 3 } }}, .horizontal);
    try expectAt(&letters, &.{ .{ 0, 0 }, .{ 73, 0 }, .{ 83, 0 } });
    try testing.expectEqual(3, letters[1].turn);
}

test "text-anchor moves what begins with a place of its own, by its direction" {
    var letters = tens(6);
    const parts = [_]Part{
        .{ .end = 6, .x = &.{100}, .anchor = .middle },
        .{ .first = 2, .end = 4, .x = &.{200}, .anchor = .end },
        .{ .first = 4, .end = 6, .y = &.{9}, .anchor = .start, .rtl = true },
    };
    try set(testing.allocator, &letters, &parts, .horizontal);
    try expectAt(&letters, &.{ .{ 90, 0 }, .{ 100, 0 }, .{ 180, 0 }, .{ 190, 0 }, .{ 200, 9 }, .{ 210, 9 } });
}

test "textLength spreads the letters, or stretches them, and what is behind goes on from there" {
    var spread = tens(5);
    const parts = [_]Part{ .{ .end = 5 }, .{ .first = 0, .end = 4, .length = 100 } };
    try set(testing.allocator, &spread, &parts, .horizontal);
    try expectAt(&spread, &.{ .{ 0, 0 }, .{ 30, 0 }, .{ 60, 0 }, .{ 90, 0 }, .{ 100, 0 } });
    try testing.expectEqual(10, spread[3].advance);
    var one = tens(2);
    try set(testing.allocator, &one, &.{ .{ .end = 2 }, .{ .end = 1, .length = 100 } }, .horizontal);
    try expectAt(&one, &.{ .{ 0, 0 }, .{ 10, 0 } });
    var stretched = tens(4);
    try set(testing.allocator, &stretched, &.{.{ .end = 4, .length = 100, .stretches = true }}, .horizontal);
    try expectAt(&stretched, &.{ .{ 0, 0 }, .{ 25, 0 }, .{ 50, 0 }, .{ 75, 0 } });
    try testing.expectEqual(25, stretched[3].advance);
    try testing.expectEqual(2.5, stretched[3].longer);
}

test "a part with a textLength of its own is one letter to the one around it" {
    var letters = tens(4);
    const parts = [_]Part{ .{ .end = 4, .length = 100 }, .{ .first = 1, .end = 3, .length = 40 } };
    try set(testing.allocator, &letters, &parts, .horizontal);
    // 60 long with the inner one's 40; the 40 that are missing are two gaps of 20.
    try expectAt(&letters, &.{ .{ 0, 0 }, .{ 30, 0 }, .{ 60, 0 }, .{ 90, 0 } });
}

test "a line that goes down, and one that goes up" {
    var down = tens(3);
    down[1].upright = true;
    try set(testing.allocator, &down, &.{.{ .end = 3, .x = &.{100}, .y = &.{ 20, 60 }, .dx = &.{ 0, 0, 4 } }}, .vertical);
    try expectAt(&down, &.{ .{ 100, 20 }, .{ 100, 60 }, .{ 104, 70 } });
    try testing.expectEqual([2]f64{ 100, 30 }, down[0].endOf(.vertical));
    try testing.expectEqual([2]f64{ 100, 70 }, down[1].endOf(.vertical));
    for (down, [_]f64{ 90, 0, 90 }) |letter, turn| try testing.expectEqual(turn, letter.rotation(.vertical));
    var up = tens(2);
    try set(testing.allocator, &up, &.{.{ .end = 2, .x = &.{100}, .y = &.{20} }}, .sideways_left);
    try expectAt(&up, &.{ .{ 100, 20 }, .{ 100, 10 } });
    try testing.expectEqual(-90, up[0].rotation(.sideways_left));
    try testing.expectEqual([2]f64{ 100, 0 }, up[1].endOf(.sideways_left));
}

/// A path straight to the right, and one straight down, of 35.
const Straight = struct {
    angle: f64,

    fn at(context: *const anyopaque, distance: f64) Place {
        const self: *const Straight = @ptrCast(@alignCast(context));
        const way = degrees(self.angle);
        return .{ .x = 1000 + distance * way[0], .y = 2000 + distance * way[1], .angle = self.angle };
    }

    fn on(self: *const Straight, offset: f64, closed: bool) OnPath {
        return .{ .path = .{ .context = self, .at = &at, .length = 35, .closed = closed }, .offset = offset };
    }
};

test "a text on a path stands on it, what is off its end is hidden, and what comes behind begins at its end" {
    const right: Straight = .{ .angle = 0 };
    var letters = tens(6);
    const parts = [_]Part{ .{ .end = 6, .x = &.{7}, .y = &.{8} }, .{ .first = 1, .end = 5, .on_path = right.on(2, false), .dy = &.{3} } };
    try set(testing.allocator, &letters, &parts, .horizontal);
    try expectAt(&letters, &.{ .{ 7, 8 }, .{ 1002, 2003 }, .{ 1012, 2003 }, .{ 1022, 2003 }, .{ 1032, 2003 }, .{ 1035, 2000 } });
    for (letters, [_]bool{ false, false, false, false, true, false }) |letter, hidden| try testing.expectEqual(hidden, letter.hidden);
    const down: Straight = .{ .angle = 90 };
    var turned = tens(2);
    try set(testing.allocator, &turned, &.{ .{ .end = 2 }, .{ .end = 2, .on_path = down.on(0, false), .dy = &.{3} } }, .horizontal);
    try expectAt(&turned, &.{ .{ 997, 2000 }, .{ 997, 2010 } });
    try testing.expectEqual(90, turned[0].rotation(.horizontal));
    // A line that goes up goes against the path: from where the offset is, back.
    var up = tens(2);
    try set(testing.allocator, &up, &.{ .{ .end = 2 }, .{ .end = 2, .on_path = right.on(35, false), .dx = &.{3} } }, .sideways_left);
    try expectAt(&up, &.{ .{ 1035, 1997 }, .{ 1025, 1997 } });
    try testing.expectEqual([2]f64{ 1015, 1997 }, up[1].endOf(.sideways_left));
    try testing.expectEqual(-180, up[0].rotation(.sideways_left));
    // A vertical text on it is turned by what the path is turned from the vertical.
    var vertical = tens(2);
    vertical[1].upright = true;
    try set(testing.allocator, &vertical, &.{ .{ .end = 2 }, .{ .end = 2, .on_path = right.on(0, false) } }, .vertical);
    try testing.expectEqual(0, vertical[0].rotation(.vertical));
    try testing.expectEqual(-90, vertical[1].rotation(.vertical));
}

test "a text goes once around a closed path, and one on no path is nowhere" {
    const around: Straight = .{ .angle = 0 };
    var letters = tens(4);
    try set(testing.allocator, &letters, &.{ .{ .end = 4 }, .{ .end = 4, .on_path = around.on(30, true) } }, .horizontal);
    try expectAt(letters[0..3], &.{ .{ 995, 2000 }, .{ 1005, 2000 }, .{ 1015, 2000 } });
    for (letters, [_]bool{ false, false, false, false }) |letter, hidden| try testing.expectEqual(hidden, letter.hidden);
    var nowhere = tens(1);
    try set(testing.allocator, &nowhere, &.{ .{ .end = 1 }, .{ .end = 1, .on_path = .{ .path = null } } }, .horizontal);
    try testing.expect(nowhere[0].hidden);
}

test "no letters is no text" {
    try set(testing.allocator, &.{}, &.{.{}}, .horizontal);
}

test "a letter over the line stands over its place, and nobody behind it does" {
    var letters = tens(3);
    letters[1].raise = 4;
    try set(testing.allocator, &letters, &.{ .{ .end = 3, .y = &.{20} }, .{ .first = 1, .end = 2, .y = &.{30} } }, .horizontal);
    try expectAt(&letters, &.{ .{ 0, 20 }, .{ 10, 26 }, .{ 20, 30 } });
    var down = tens(1);
    down[0].raise = 4;
    try set(testing.allocator, &down, &.{.{ .end = 1 }}, .vertical);
    try expectAt(&down, &.{.{ 4, 0 }});
    const along: Straight = .{ .angle = 90 };
    try set(testing.allocator, &down, &.{ .{ .end = 1 }, .{ .end = 1, .on_path = along.on(0, false) } }, .horizontal);
    try expectAt(&down, &.{.{ 1004, 2000 }});
}

test "the letters of an element are found by their code units, and by a point" {
    var letters = tens(4);
    letters[2].hidden = true;
    var node: [1]NodeBase = undefined;
    const run: Text.Run = .{ .node = &node[0], .element = &node[0], .ascent = 8, .descent = 2, .size = 10, .drop = 0 };
    const own: Letters = .{
        .first = 1,
        .end = 4,
        .text = &.{
            .mode = .horizontal,
            .letters = &letters,
            .from = &.{ .{ .run = 0, .first = 0, .end = 1 }, .{ .run = 0, .first = 1, .end = 5 }, .{ .run = 0, .first = 5, .end = 6 }, .{ .run = 0, .first = 6, .end = 7 } },
            .runs = &.{run},
            .spans = &.{},
            // The second one has two.
            .units = &.{ 0, 1, 3, 4, 5 },
        },
    };
    try set(testing.allocator, &letters, &.{.{ .end = 4 }}, .horizontal);
    letters[2].hidden = true;
    try testing.expectEqual(4, own.count());
    for ([_]?u32{ 1, 1, 2, 3, null, null }, 0..) |want, index| try testing.expectEqual(want, own.at(@intCast(index)));
    // One that begins before the first of them is not counted, and there may be more asked for than there are.
    try testing.expectEqual(20, own.lengthOf(0, 3));
    try testing.expectEqual(10, own.lengthOf(1, 2));
    try testing.expectEqual(20, own.lengthOf(2, std.math.maxInt(u32)));
    try testing.expectEqual(0, own.lengthOf(3, 0));
    try testing.expectEqual(null, own.lengthOf(4, 1));
    // The edge of two is the second one's; what is hidden has no cell.
    for ([_]struct { f64, f64, ?u32 }{ .{ 10, 0, 0 }, .{ 19.5, -8, 0 }, .{ 25, 0, null }, .{ 30, 2, 3 }, .{ 40, 0, null }, .{ 5, 0, null }, .{ 15, 3, null } }) |row| {
        try testing.expectEqual(row[2], own.under(row[0], row[1]));
    }
    try testing.expectEqual([4][2]f64{ .{ 9, -9 }, .{ 21, -9 }, .{ 9, 3 }, .{ 21, 3 } }, own.text.cornersOf(1, 1));
}

test "an upright letter has its cell around a line that goes down" {
    var letters = tens(2);
    letters[1].upright = true;
    var node: [1]NodeBase = undefined;
    var run: Text.Run = .{ .node = &node[0], .element = &node[0], .ascent = 8, .descent = 2, .size = 10, .drop = 3 };
    try set(testing.allocator, &letters, &.{.{ .end = 2, .x = &.{100} }}, .vertical);
    var text: Text = .{ .mode = .vertical, .letters = &letters, .from = &.{ .{ .run = 0, .first = 0, .end = 1 }, .{ .run = 0, .first = 1, .end = 2 } }, .runs = (&run)[0..1], .spans = &.{}, .units = &.{ 0, 1, 2 } };
    try testing.expectEqual([4][2]f64{ .{ 105, 0 }, .{ 105, 10 }, .{ 95, 0 }, .{ 95, 10 } }, text.cornersOf(0, 0));
    try testing.expectEqual([4][2]f64{ .{ 95, 10 }, .{ 105, 10 }, .{ 95, 20 }, .{ 105, 20 } }, text.cornersOf(1, 0));
    try testing.expect(text.isOn(1, 105, 10) and !text.isOn(1, 100, 20) and !text.isOn(0, 100, 10) and text.isOn(0, 95, 5));
    // By the alphabetic baseline both are further to the right, by the same way.
    run.drop = 0;
    try testing.expectEqual([2]f64{ 98, 0 }, text.cornersOf(0, 0)[2]);
    try testing.expectEqual([2]f64{ 98, 10 }, text.cornersOf(1, 0)[0]);
}

test "an ideograph stands upright, and a letter lies with its line" {
    for ("aM1-(") |character| try testing.expect(!standsUpright(character));
    for ([_]u21{ 0x6708, 0x3042, 0xac00, 0xff21, 0x1f600, 0x3001 }) |character| try testing.expect(standsUpright(character));
    for ([_]u21{ 0x5d0, 0x300c, 0x30fc, 0x2026 }) |character| try testing.expect(!standsUpright(character));
}
