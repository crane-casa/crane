//! Which way the lines of a text go on the page (CSS Writing Modes 4 3.1, 6.2), for a caret that goes along them, and from
//! one to the next. In a vertical text the next line is beside the last one, and a letter below the one before it: the caret
//! keeps how far down it is, a key takes it where its arrow points to, and what is to be seen of it is as wide as its line.
//! So it is in Chrome 160 and in Firefox 162, but that in `sideways-lr`, whose lines go up, Firefox has the upper arrow take it
//! back. In Safari 27.3 the lower arrow takes it to the next line in every mode, which is beside it, and the right one a letter
//! on, or back in `vertical-rl`: there no arrow points to where the caret goes.

const std = @import("std");
const runtime = @import("runtime");
const dom = @import("dom");
const platform = @import("platform");
const scrolling = @import("scrolling.zig");

const Instance = runtime.Instance;
const Point = platform.Point;
const Rect = platform.Rect;

pub const LineAxes = enum {
    across,
    /// `vertical-rl` and `sideways-rl`: down, and the next line is to the left.
    down_to_left,
    /// `vertical-lr`.
    down_to_right,
    /// `sideways-lr`: up.
    up_to_right,

    pub fn of(element: *Instance) LineAxes {
        const hold = (dom.style.computedStyle(element, null) catch null) orelse return .across;
        defer hold.release();
        return switch (hold.style.keyword(.writing_mode)) {
            .vertical_rl, .sideways_rl => .down_to_left,
            .vertical_lr => .down_to_right,
            .sideways_lr => .up_to_right,
            else => .across,
        };
    }

    /// How far from the line that is `line` the next one is, towards the right or down: `Place.line` of the layout is as
    /// thick as that.
    pub fn next(self: LineAxes, line: *const Rect) Point {
        return switch (self) {
            .across => .{ .y = line.height },
            .down_to_left => .{ .x = 0 - line.width },
            .down_to_right, .up_to_right => .{ .x = line.width },
        };
    }

    /// The arrow key `name` as it would be if the lines went across: on by a letter to the right, and by a line down.
    pub fn arrow(self: LineAxes, name: []const u8) []const u8 {
        const names = [_][]const u8{ "ArrowUp", "ArrowRight", "ArrowDown", "ArrowLeft" };
        const at = for (names, 0..) |one, i| {
            if (std.mem.eql(u8, one, name)) break i;
        } else return name;
        return names[
            switch (self) {
                .across => at,
                // (A quarter of a turn back.)
                .down_to_left => (at + 3) % 4,
                // (Those that go down to the right are a mirror's.)
                .down_to_right => 3 - at,
                .up_to_right => (at + 1) % 4,
            }
        ];
    }
};

/// Whether the line that `caret` is in goes down or up: a caret is as high as the letters, and of no width.
pub fn crosses(caret: *const Rect) bool {
    return caret.width > caret.height;
}

/// `rect` as it is where the lines go across, from how it is on the page of a text whose lines cross those (`crosses`), or the
/// other way.
pub fn swapped(rect: Rect) Rect {
    return .{ .x = rect.y, .y = rect.x, .width = rect.height, .height = rect.width };
}

/// What is to be seen of a caret in `line`: as much as that is thick, and along it the caret alone.
pub fn areaOf(caret: *const Rect, line: *const Rect) scrolling.Area {
    return if (crosses(caret))
        .{ .left = line.x, .top = caret.y, .right = line.x + line.width, .bottom = caret.y }
    else
        .{ .left = caret.x, .top = line.y, .right = caret.x, .bottom = line.y + line.height };
}

test "an arrow key in a vertical text" {
    const expect = std.testing.expectEqualStrings;
    try expect("ArrowUp", LineAxes.across.arrow("ArrowUp"));
    // A letter on is below, and the next line to the left.
    try expect("ArrowRight", LineAxes.down_to_left.arrow("ArrowDown"));
    try expect("ArrowLeft", LineAxes.down_to_left.arrow("ArrowUp"));
    try expect("ArrowDown", LineAxes.down_to_left.arrow("ArrowLeft"));
    try expect("ArrowUp", LineAxes.down_to_left.arrow("ArrowRight"));
    try expect("ArrowRight", LineAxes.down_to_right.arrow("ArrowDown"));
    try expect("ArrowLeft", LineAxes.down_to_right.arrow("ArrowUp"));
    try expect("ArrowDown", LineAxes.down_to_right.arrow("ArrowRight"));
    try expect("ArrowUp", LineAxes.down_to_right.arrow("ArrowLeft"));
    try expect("ArrowRight", LineAxes.up_to_right.arrow("ArrowUp"));
    try expect("ArrowLeft", LineAxes.up_to_right.arrow("ArrowDown"));
    try expect("ArrowDown", LineAxes.up_to_right.arrow("ArrowRight"));
    try expect("ArrowUp", LineAxes.up_to_right.arrow("ArrowLeft"));
    try expect("Home", LineAxes.up_to_right.arrow("Home"));
}
