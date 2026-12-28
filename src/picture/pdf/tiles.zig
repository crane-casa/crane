//! What is drawn over and over, a background of small pictures: the tile as a form, drawn as often as it shows. PDF has a pattern for this (ISO 32000-2, 8.7.3), which readers draw with
//! lines between its tiles where they do not meet the pixels, so it is there for very many tiles alone.

const std = @import("std");
const dl = @import("display_list");
const files = @import("file.zig");
const shapes = @import("shapes.zig");
const documents = @import("document.zig");
const Content = @import("content.zig").Content;
const Player = @import("player.zig").Player;
const Matrix = shapes.Matrix;
const Box = shapes.Box;
const Text = files.Text;
const Error = files.Error;

/// More tiles than so many are a pattern.
const most = 400;

/// Everything within `is` has the pattern.
pub fn paint(self: *Player, of: *const dl.Pattern, alpha: f64, is: Box, mask: ?documents.Mask) Error!void {
    if (is.isEmpty() or of.tile.width <= 0 or of.tile.height <= 0) return;
    const doc = self.doc;
    const matrix = self.now.matrix.multiply(.of(&of.matrix));
    const back = matrix.inverse() orelse return;
    // The tile in its own numbers, once.
    var tile: Content = .init(doc.allocator);
    defer tile.deinit();
    const box: Box = .around(.identity, of.tile);
    {
        var inner: Player = .init(doc, self.list, &tile, .identity, box);
        defer inner.deinit();
        inner.depth = self.depth;
        try inner.takeTints(self);
        if (Player.takesSoFar(self.list, of.commands)) {
            // (What is there so far is the tile's, and not the paper's.)
            const paper = doc.paper;
            doc.paper = box;
            defer doc.paper = paper;
            try inner.play(of.commands);
        } else try inner.play(of.commands);
    }
    if (tile.isEmpty()) return;

    // Which tiles show, in the tile's own space.
    var seen: Box = .{ .left = std.math.inf(f64), .top = std.math.inf(f64), .right = -std.math.inf(f64), .bottom = -std.math.inf(f64) };
    for ([_][2]f64{ .{ is.left, is.top }, .{ is.right, is.top }, .{ is.right, is.bottom }, .{ is.left, is.bottom } }) |corner| seen.take(back.apply(corner[0], corner[1]));
    const across = span(of.tile.x, of.tile.width, of.step.x, seen.left, seen.right);
    const down = span(of.tile.y, of.tile.height, of.step.y, seen.top, seen.bottom);
    const count = (across[1] - across[0]) * (down[1] - down[0]);
    if (!(count > 0)) return;
    const content = self.content;
    // Several things on a tile that is see-through as a whole are one.
    const is_whole = alpha >= 1 and mask == null;
    if (count <= most) {
        const form = try doc.form(&tile, box, if (is_whole) .none else .sheet);
        try doc.setState(content, alpha, .Normal, mask);
        var y = down[0];
        while (y < down[1]) : (y += 1) {
            var x = across[0];
            while (x < across[1]) : (x += 1) {
                try content.save();
                try matrix.multiply(.{ .e = x * of.step.x, .f = y * of.step.y }).write(&content.text);
                try content.text.add("cm\n");
                try content.name(.object, form);
                try content.text.add("Do\n");
                try content.restore();
            }
        }
        return;
    }
    const body = &doc.body;
    body.clear();
    try body.add("/Type/Pattern/PatternType 1/PaintType 1/TilingType 1/BBox");
    try box.array(body);
    try body.add("/XStep ");
    try body.factor(if (of.step.x > 0) of.step.x else of.tile.width);
    try body.add("/YStep ");
    try body.factor(if (of.step.y > 0) of.step.y else of.tile.height);
    try body.add("/Matrix[");
    try content.outer.multiply(matrix).write(body);
    try body.add("]");
    try tile.resources(body);
    const ref = try doc.file.reserve();
    try doc.file.stream(ref, body.bytes.items, tile.text.bytes.items, .text);
    try content.save();
    try doc.setState(content, alpha, .Normal, mask);
    try content.text.add("/Pattern cs ");
    try content.name(.pattern, ref);
    try content.text.add("scn\n");
    try is.write(&content.text);
    try content.text.add("f\n");
    try content.restore();
}

/// The first tile that shows between `from` and `to`, and the one after the last.
fn span(start: f64, size: f64, step: f64, from: f64, to: f64) [2]f64 {
    if (step <= 0) return .{ 0, if (start < to and start + size > from) 1 else 0 };
    return .{ @floor((from - start - size) / step) + 1, @ceil((to - start) / step) };
}

const testing = std.testing;

test "which tiles show" {
    try testing.expectEqual([2]f64{ 0, 3 }, span(0, 10, 10, 0, 30));
    try testing.expectEqual([2]f64{ -1, 3 }, span(5, 10, 10, 0, 30));
    // Ten wide, and ten between them: that at 20 is seen from 25 on, the one at 40 not up to there.
    try testing.expectEqual([2]f64{ 1, 2 }, span(0, 10, 20, 25, 40));
    try testing.expectEqual([2]f64{ 0, 0 }, span(0, 10, 0, 10, 40));
}
