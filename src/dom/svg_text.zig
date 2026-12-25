//! Where each letter of a drawing's text is (SVG 2 11.5 "Text layout -- Algorithm"; GitHub #1167).
//!
//! The algorithm begins with a line of text that "a CSS-based text renderer" set, and moves its letters as `x`, `y`, `dx`, `dy`, `rotate`,
//! `textLength`, `text-anchor` and a path say. How wide a letter is only the renderer knows (platform.measureText). The rest is arithmetic,
//! and it is here; what is read of the tree, the styles and the attributes is read in svg_geometry.zig, which has the boxes and the hits of
//! these letters too, and keeps them with the rest of its drawing.
//!
//! A LETTER is a typographic character: a code point with the marks that stand on it. The attributes and the methods of the DOM count UTF-16
//! code units, of which a letter has one or more (`Letter.units`). "Addressable" characters are all that there are here: what white space
//! processing takes away, and what is in an element that is not displayed, is not among the letters.
//!
//! APPROXIMATION: the letters go in the order of the text, whatever their script. The layout of a page (platform/kit/html_layout) knows no
//! bidirectional text and no ligature either.
//!
//! Blink and Gecko have a line of the page's own layout, and move its fragments and frames (svg_text_layout_algorithm.cc after NG inline
//! layout; SVGTextFrame::DoGlyphPositioning over an anonymous block). WebKit sets the text itself (SVGTextLayoutEngine), and so does Crane: a
//! renderer would have a second kind of a box to make, which no page has, for what is one call here.

const std = @import("std");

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
    /// How many UTF-16 code units the letter has.
    units: u32 = 1,
    /// How far the next one is on the line, where nothing moves it.
    advance: f64,
    /// A letter that stands upright in a vertical text (CSS Writing Modes 4 5.1).
    upright: bool = false,

    /// Where its alignment point is, in the coordinates of the text element, and what `rotate` and a path turn it by.
    x: f64 = 0,
    y: f64 = 0,
    turn: f64 = 0,
    /// Off the end of its path: it is drawn nowhere.
    hidden: bool = false,

    /// The angle of the letter in degrees, its own up being the page's at 0 (`getRotationOfChar()`).
    pub fn rotation(self: Letter, mode: Mode) f64 {
        return self.turn + if (self.upright) 0 else mode.turn();
    }

    /// Where its advance ends (`getEndPositionOfChar()`).
    pub fn endOf(self: Letter, mode: Mode) [2]f64 {
        const way = degrees(self.turn + mode.turn());
        return .{ self.x + self.advance * way[0], self.y + self.advance * way[1] };
    }
};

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
        var units: u32 = 0;
        for (letters) |letter| units += letter.units;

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

        // Step 3, by code units: what an element inside says goes before what one around it does.
        const moved = try arena.alloc(Moves, units);
        @memset(moved, .{});
        const first_unit = try arena.alloc(u32, letters.len + 1);
        first_unit[0] = 0;
        for (letters, 0..) |letter, i| first_unit[i + 1] = first_unit[i] + letter.units;
        for (self.parts) |part| {
            const own = moved[first_unit[part.first]..first_unit[part.end]];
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

        // Step 4, `dx` and `dy`. Those of a letter's further units go to the next letter.
        const steps = try arena.alloc([2]f64, letters.len);
        var shift: [2]f64 = .{ 0, 0 };
        var handed_on: [2]f64 = .{ 0, 0 };
        for (letters, steps, 0..) |*letter, *step, i| {
            const own = moved[first_unit[i]..first_unit[i + 1]];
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
            const own = moved[first_unit[i]];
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
            }
        } else {
            // "Each resolved descendant node is treated as if it were a single typographic character".
            var gaps: f64 = -1;
            for (part.first..part.end) |i| if (self.standsAlone(index, i)) {
                gaps += 1;
            };
            const each = if (gaps > 0) delta / gaps else 0;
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
        for (self.letters, self.along, self.across, self.path_of, self.begins, 0..) |*letter, along, across, path, begins, i| {
            const index = path orelse {
                if (left) |passed| {
                    left = null;
                    behind = null;
                    if (self.parts[passed].on_path.?.path) |its| {
                        const end = its.at(its.context, its.length);
                        const place = self.fromLine(along, across);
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
            const half = letter.advance / 2;
            var middle = along + half + on.offset;
            if (its.closed and its.length > 0) {
                // The text may go once around, from where `startOffset` has it.
                const part = self.parts[self.innermost[i]];
                const least: f64, const most: f64 = switch (part.anchor) {
                    .middle => .{ -its.length / 2, its.length / 2 },
                    .start => if (part.rtl) .{ -its.length, 0 } else .{ 0, its.length },
                    .end => if (part.rtl) .{ 0, its.length } else .{ -its.length, 0 },
                };
                letter.hidden = middle - on.offset < least or middle - on.offset > most;
                middle = @mod(middle, its.length);
            } else letter.hidden = middle < 0 or middle > its.length;
            const point = its.at(its.context, middle);
            const way = degrees(point.angle);
            // From the middle of the letter back to where it begins, and off the path by what is across the line.
            letter.x = point.x - half * way[0] - across * way[1];
            letter.y = point.y - half * way[1] + across * way[0];
            letter.turn += point.angle - self.mode.turn();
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

test "a letter of two code units takes the first value, and hands on what the second one adds" {
    var letters = tens(3);
    letters[0].units = 2;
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
    var stretched = tens(4);
    try set(testing.allocator, &stretched, &.{.{ .end = 4, .length = 100, .stretches = true }}, .horizontal);
    try expectAt(&stretched, &.{ .{ 0, 0 }, .{ 25, 0 }, .{ 50, 0 }, .{ 75, 0 } });
    try testing.expectEqual(25, stretched[3].advance);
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
