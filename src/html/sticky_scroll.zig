//! Where a box is while its scroll container is scrolled, if it sticks or is in one that does (CSS Position 3 3.4), and at which scroll positions its edges are somewhere: for the
//! ranges of a view progress timeline (Scroll-driven Animations 1 3.1).
//!
//! A box in the flow is at one scroll position with an edge at a place of what its scroll container shows. One that sticks stands still there for a while, so there are many such
//! positions, and "the latest position at which" and "the earliest position at which" (3.1) say which of them is meant. Beside what the container shows a box moves back as fast as
//! the scrolling goes, or stands still: it never moves forward, however many boxes in one another stick. So the positions where it is somewhere are found by halves.
//!
//! The layout says how each box is with nothing scrolled (protocol 6.9 stickyBoxes), and how far one goes is its rule for a sticky box, asked here at other positions than the present
//! one.

const std = @import("std");
const platform = @import("platform");

/// One box that sticks, along one axis, from where the container's contents begin when nothing is scrolled.
pub const Stuck = struct {
    from: f64,
    size: f64,
    margin: [2]f64 = .{ 0, 0 },
    /// `top` and `bottom`, or `left` and `right`; null for `auto`.
    inset: [2]?f64,
    /// What it stays in, and how many of the boxes before it move that with them.
    holder: [2]f64,
    holder_in: usize = 0,
    /// What the scroll container shows, but for its paddings.
    view: [2]f64,

    pub fn of(box: *const platform.StickyBox, axis: u1) Stuck {
        const first: usize, const second: usize = if (axis == 0) .{ 3, 1 } else .{ 0, 2 };
        const own = sideOf(box.box, axis);
        const holder = sideOf(box.holder, axis);
        const view = sideOf(box.view, axis);
        return .{
            .from = own[0],
            .size = own[1],
            .margin = .{ box.margin[first], box.margin[second] },
            .inset = .{ box.inset[first], box.inset[second] },
            .holder = .{ holder[0], holder[0] + holder[1] },
            .holder_in = box.holder_in,
            .view = .{ view[0], view[0] + view[1] },
        };
    }

    fn sideOf(rect: platform.Rect, axis: u1) [2]f64 {
        return if (axis == 0) .{ rect.x, rect.width } else .{ rect.y, rect.height };
    }

    /// How far it is from there where the container is scrolled by `at`, if the boxes around it have moved it by `moved`, and what it stays in by `held`: the layout's rule
    /// (html_layout/sticky.zig `Span.shift`).
    fn shift(self: *const Stuck, at: f64, moved: f64, held: f64) f64 {
        const from = self.from + moved;
        const to = from + self.size;
        var by: f64 = 0;
        if (self.inset[1]) |end| {
            const over = to - (self.view[1] + at - end);
            if (over > 0) by = -@min(over, @max(0, from - self.margin[0] - self.holder[0] - held));
        }
        if (self.inset[0]) |start| {
            const under = self.view[0] + at + start - (from + by);
            if (under > 0) by += @min(under, @max(0, self.holder[1] + held - (to + by + self.margin[1])));
        }
        return by;
    }
};

/// (One is mostly in one or two.)
pub const most_stuck = 16;

/// How far the boxes `stuck`, which are in one another, the outermost first, have moved what is in all of them where the container is scrolled by `at`.
pub fn movedAt(stuck: []const Stuck, at: f64) f64 {
    var moved: [most_stuck + 1]f64 = undefined;
    moved[0] = 0;
    for (stuck, 0..) |*box, i| moved[i + 1] = moved[i] + box.shift(at, moved[i], moved[@min(box.holder_in, i)]);
    return moved[stuck.len];
}

/// A box of `size` that begins at `from` where nothing sticks, and the boxes that do and it is in, or is.
pub const Path = struct {
    from: f64,
    size: f64,
    stuck: []const Stuck,
    /// The scrolling begins at the right, or at the bottom: "behind" is to the left then, or up, of what is shown, which is so long.
    from_end: ?f64 = null,

    /// How far behind the beginning of what is shown it begins where the container is scrolled by `at`.
    fn begins(self: *const Path, at: f64) f64 {
        const end = self.from_end orelse return self.from + movedAt(self.stuck, at) - at;
        return end - (self.from + movedAt(self.stuck, -at) + at) - self.size;
    }

    /// The last scroll position at which it begins `place` behind the beginning of what is shown, or the first.
    pub fn when(self: *const Path, place: f64, which: enum { latest, earliest }) f64 {
        const plain = (if (self.from_end) |end| end - self.from - self.size else self.from) - place;
        if (self.stuck.len == 0) return plain;
        // No further from there than the boxes can stick.
        var room: f64 = 1;
        for (self.stuck) |*box| room += @abs(box.holder[1] - box.holder[0]) + @abs(box.size) + @abs(box.margin[0]) + @abs(box.margin[1]);
        var before = plain - room;
        var behind = plain + room;
        while (behind - before > 1e-3) {
            const middle = before + (behind - before) / 2;
            // (As near to one another as numbers of that size are.)
            if (middle <= before or middle >= behind) break;
            // (While it sticks it stands at one place, but for the last digits.)
            const its = self.begins(middle) - place;
            if (if (which == .latest) its > -1e-4 else its > 1e-4) before = middle else behind = middle;
        }
        // Right beside the position it moves as fast as the scrolling goes: on the one side, or on the other.
        return if (which == .latest) behind + (self.begins(behind) - place) else before + (self.begins(before) - place);
    }
};

const expect = std.testing.expectApproxEqAbs;

test "a box in the flow is at one position with an edge somewhere" {
    const path: Path = .{ .from = 300, .size = 50, .stuck = &.{} };
    try std.testing.expectEqual(200, path.when(100, .latest));
    try std.testing.expectEqual(200, path.when(100, .earliest));
    // From the right end of 100 px: 250 px in front of it are those that are scrolled to when its end is where they end.
    const back: Path = .{ .from = -200, .size = 50, .stuck = &.{}, .from_end = 100 };
    try std.testing.expectEqual(250, back.when(0, .latest));
}

test "a box that sticks stands somewhere for as long as it sticks" {
    // 50 px in 150 that begin at 100, in a container that shows 100 px; it sticks to the top.
    const card: Stuck = .{ .from = 100, .size = 50, .inset = .{ 0, null }, .holder = .{ 100, 250 }, .view = .{ 0, 100 } };
    const path: Path = .{ .from = 100, .size = 50, .stuck = &.{card} };
    for ([_][2]f64{ .{ 0, 100 }, .{ 100, 0 }, .{ 150, 0 }, .{ 200, 0 }, .{ 250, -50 } }) |row| try expect(row[1], path.begins(row[0]), 1e-9);
    // It comes into view at 0 and is gone at 250 (Chrome 160, Firefox 162 and Safari 27.3: 0px and 250px), and is at the top from 100 to 200.
    try expect(0, path.when(100, .latest), 1e-6);
    try expect(250, path.when(-50, .earliest), 1e-6);
    try expect(100, path.when(0, .earliest), 1e-6);
    try expect(200, path.when(0, .latest), 1e-6);
    // One of 20 px at its beginning is gone at 220.
    const inner: Path = .{ .from = 100, .size = 20, .stuck = &.{card} };
    try expect(220, inner.when(-20, .earliest), 1e-6);
}

test "where a box sticks is one place, whatever its last digits are" {
    var place: f64 = 0.1;
    while (place < 40) : (place += 1.7) {
        const card: Stuck = .{ .from = 100.3, .size = 50.7, .inset = .{ place, null }, .holder = .{ 100.3, 1250.1 }, .view = .{ 0.7, 100.7 } };
        const path: Path = .{ .from = 100.3, .size = 50.7, .stuck = &.{card} };
        // From where it comes there to where its holder has no more room for it.
        try expect(99.6 - place, path.when(0.7 + place, .earliest), 1e-6);
        try expect(1250.1 - 50.7 - 0.7 - place, path.when(0.7 + place, .latest), 1e-6);
    }
}

test "a box that sticks to the bottom, one in one that sticks, and one where the scrolling begins at the right" {
    const low: Stuck = .{ .from = 300, .size = 50, .inset = .{ null, 0 }, .holder = .{ 100, 350 }, .view = .{ 0, 100 } };
    const path: Path = .{ .from = 300, .size = 50, .stuck = &.{low} };
    // It is at the bottom of what is shown from 50 on, where its holder has room for it, to 250.
    try expect(50, path.when(50, .earliest), 1e-6);
    try expect(250, path.when(50, .latest), 1e-6);
    try expect(0, path.when(100, .latest), 1e-6);
    // 10 px in a box that sticks to the top, and they stick in that one 20 px below the top.
    const outer: Stuck = .{ .from = 100, .size = 100, .inset = .{ 0, null }, .holder = .{ 100, 400 }, .view = .{ 0, 100 } };
    const inner: Stuck = .{ .from = 100, .size = 10, .inset = .{ 20, null }, .holder = .{ 100, 200 }, .holder_in = 1, .view = .{ 0, 100 } };
    const both: Path = .{ .from = 100, .size = 10, .stuck = &.{ outer, inner } };
    try expect(20, both.begins(100), 1e-9);
    try expect(20, both.begins(250), 1e-9);
    try expect(80, both.when(20, .earliest), 1e-6);
    // The outer one goes from 300 on, and the inner one has 70 px of it left.
    try expect(370, both.when(20, .latest), 1e-6);
    // The card of the test above, seen in a mirror.
    const card: Stuck = .{ .from = -50, .size = 50, .inset = .{ null, 0 }, .holder = .{ -150, 0 }, .view = .{ 0, 100 } };
    const back: Path = .{ .from = -50, .size = 50, .stuck = &.{card}, .from_end = 100 };
    try expect(0, back.when(100, .latest), 1e-6);
    try expect(250, back.when(-50, .earliest), 1e-6);
    try expect(100, back.when(0, .earliest), 1e-6);
    try expect(200, back.when(0, .latest), 1e-6);
}
