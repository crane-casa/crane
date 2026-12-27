//! `crane --screenshot=<file>` (GitHub #717) waits for what still moves in the page and ends within a second, and shows the rest as it stands.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const cli = @import("crane").browser_cli;
const Site = @import("md1_site.zig").Site;

/// Boxes of 20 by 20 pixels, red as the page opens and blue at the end: at once, after 0.3 s, in a frame after 0.3 s, and after a thousand.
const page =
    \\<!doctype html><title>moves</title><style>body { margin: 0 } div, iframe { position: absolute; top: 0; width: 20px; height: 20px; border: 0; background: #f00 } .on { background: #00f }</style>
    \\<div></div><div style="left: 20px; transition: background 0.3s linear"></div><iframe style="left: 40px" srcdoc="<style>@keyframes k { to { background: #00f } } body { margin: 0; height: 20px; background: #f00; animation: k 0.3s linear forwards }</style>"></iframe><div style="left: 60px; transition: background 1000s linear"></div>
    \\<script>onload = () => { for (const box of document.querySelectorAll('div')) box.className = 'on' }</script>
;

test "a picture of a page that opens has what its short transitions and animations come to, and a long one as it stands" {
    if (comptime platform.capabilities.layout == .unsupported or platform.capabilities.image_encoding == .unsupported) return error.SkipZigTest;
    const site = try Site.start(testing.allocator, &.{.{ .path = "/", .body = page }});
    defer site.stop();
    const url = try site.url(testing.allocator, "/");
    defer testing.allocator.free(url);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const folder = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(folder);
    const flag = try std.fmt.allocPrint(testing.allocator, "--screenshot={s}/shot.png", .{folder});
    defer testing.allocator.free(flag);

    var bad: []const u8 = "";
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    var err: std.Io.Writer.Allocating = .init(testing.allocator);
    defer err.deinit();
    errdefer std.debug.print("{s}\n", .{err.written()});
    try testing.expectEqual(0, try cli.runDump(testing.allocator, "crane", try cli.parse(&.{ flag, "--window-size=300,200", url }, &bad), &out.writer, &err.writer));

    const file = try tmp.dir.readFileAlloc(testing.io, "shot.png", testing.allocator, .unlimited);
    defer testing.allocator.free(file);
    const image = try platform.decodeImage(testing.allocator, .from("image/png"), .from(file), .{ .max_dimension = 1 << 12, .max_pixels = 1 << 22 });
    defer testing.allocator.free(image.pixels.slice());
    try testing.expectEqual([2]u32{ 300, 200 }, [2]u32{ image.width, image.height });
    for ([_][3]u8{ .{ 0, 0, 255 }, .{ 0, 0, 255 }, .{ 0, 0, 255 }, .{ 255, 0, 0 } }, 0..) |color, box| {
        const is = image.pixels.slice()[4 * (10 * 300 + 20 * box + 10) ..][0..3];
        errdefer std.debug.print("box {d}: {any}\n", .{ box, is });
        for (is, color) |part, want| try testing.expect(@abs(@as(i32, part) - want) <= 3);
    }
}
