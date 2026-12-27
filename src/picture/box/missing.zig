//! The sign for a picture that is not there (HTML 15.4.2: "optionally with an icon indicating that an image is missing"): a small picture with a line through it.
//!
//! Chrome 160 draws a torn sheet with a landscape, and a frame around the box where nobody said a text; Firefox 162 a frame with a sheet that has a red dot, and nothing beside a
//! text; Safari: not asked. A sign beside the text says that something belongs there which did not come, so that nobody takes the text for the page's own.

const dl = @import("display_list");
const root = @import("root.zig");
const shapes = @import("shapes.zig");

const Asked = root.Asked;
const Error = root.Error;

/// Its width and its height; the layout leaves as much room for it.
pub const size = 16;

const grey: dl.Color = .hex(0x8A8F98);

/// The sign alone, where `at` begins.
pub fn sign(asked: *const Asked, at: dl.Rect) Error!void {
    const to = asked.to;
    const x = @round(at.x);
    const y = @round(at.y);
    const frame: dl.Rect = .of(x + 1.5, y + 2.5, 13, 11);
    try to.add(.fill_rect, .{ .rect = frame, .paint = .of(.white) });
    // Hills, and a sun over them.
    try to.beginPath();
    try to.moveTo(x + 2, y + 13);
    for ([_][2]f32{ .{ 2, 11 }, .{ 5.5, 7.5 }, .{ 8.5, 10.5 }, .{ 10.5, 9 }, .{ 14, 12 }, .{ 14, 13 } }) |p| try to.lineTo(x + p[0], y + p[1]);
    try to.close();
    try to.add(.fill_path, .{ .path = try to.endPath(), .paint = .of(.hex(0x7FA98B)) });
    try to.add(.fill_round_rect, .{ .shape = .{ .rect = .of(x + 9.5, y + 4.5, 3, 3), .radii = @splat(.{ .x = 1.5, .y = 1.5 }) }, .paint = .of(.hex(0xE0B04A)) });
    try to.beginPath();
    try to.moveTo(frame.x, frame.y);
    try to.lineTo(frame.x + frame.width, frame.y);
    try to.lineTo(frame.x + frame.width, frame.y + frame.height);
    try to.lineTo(frame.x, frame.y + frame.height);
    try to.close();
    try to.add(.stroke_path, .{ .path = try to.endPath(), .paint = .of(grey), .width = 1 });
    // The line through it, on a light one, so that it is seen on the hills too.
    for ([_]struct { f32, dl.Color }{ .{ 3.4, .white }, .{ 1.4, .hex(0xC5483F) } }) |line| {
        try to.beginPath();
        try to.moveTo(x + 2.5, y + 14.5);
        try to.lineTo(x + 13.5, y + 1.5);
        try to.add(.stroke_path, .{ .path = try to.endPath(), .paint = .of(line[1]), .width = line[0], .cap = .round });
    }
}

/// ... and a frame around the content box, whose size nobody would see otherwise. The sign is in its corner where there is room.
pub fn box(asked: *const Asked) Error!void {
    const own = (try shapes.Shapes.of(asked)).content.rect;
    if (own.width <= 0 or own.height <= 0) return;
    if (own.width == size and own.height == size) return sign(asked, own);
    if (own.width >= 3 and own.height >= 3) {
        const to = asked.to;
        try to.beginPath();
        try to.moveTo(own.x + 0.5, own.y + 0.5);
        try to.lineTo(own.x + own.width - 0.5, own.y + 0.5);
        try to.lineTo(own.x + own.width - 0.5, own.y + own.height - 0.5);
        try to.lineTo(own.x + 0.5, own.y + own.height - 0.5);
        try to.close();
        try to.add(.stroke_path, .{ .path = try to.endPath(), .paint = .of(.hex(0xC4C7CC)), .width = 1 });
    }
    const around = 4;
    if (own.width >= size + 2 * around and own.height >= size + 2 * around) try sign(asked, .of(own.x + around, own.y + around, size, size));
}
