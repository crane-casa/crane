//! `crane --screenshot=<file>` (GitHub #717) waits for what still moves in the page and ends within a second, and shows the rest as it stands.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const dump_run = @import("dump_run.zig");
const both_ways = dump_run.both_ways;
const md1_site = @import("md1_site.zig");
const RefusingPort = @import("loopback_listener").RefusingPort;
const Site = md1_site.Site;

/// Boxes of 20 by 20 pixels, red as the page opens and blue at the end: at once, after 0.3 s, in a frame after 0.3 s, and after a thousand.
const page =
    \\<!doctype html><title>moves</title><style>body { margin: 0 } div, iframe { position: absolute; top: 0; width: 20px; height: 20px; border: 0; background: #f00 } .on { background: #00f }</style>
    \\<div></div><div style="left: 20px; transition: background 0.3s linear"></div><iframe style="left: 40px" srcdoc="<style>@keyframes k { to { background: #00f } } body { margin: 0; height: 20px; background: #f00; animation: k 0.3s linear forwards }</style>"></iframe><div style="left: 60px; transition: background 1000s linear"></div>
    \\<script>onload = () => { for (const box of document.querySelectorAll('div')) box.className = 'on' }</script>
;

/// The picture that `crane --screenshot` makes of `markup` in a window of 300 by 200, OWNED by the caller.
fn shot(processes: dump_run.Processes, markup: []const u8) !platform.DecodedImage {
    return shotOf(processes, &.{.{ .path = "/", .body = markup }});
}

/// The same of the first of `pages`.
fn shotOf(processes: dump_run.Processes, pages: []const md1_site.Route) !platform.DecodedImage {
    const site = try Site.start(testing.allocator, pages);
    defer site.stop();
    const url = try site.url(testing.allocator, "/");
    defer testing.allocator.free(url);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const folder = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(folder);
    const flag = try std.fmt.allocPrint(testing.allocator, "--screenshot={s}/shot.png", .{folder});
    defer testing.allocator.free(flag);

    var run = try dump_run.runDump(processes, &.{ flag, "--window-size=300,200", url });
    defer run.deinit();
    errdefer std.debug.print("{t}: {s}\n", .{ processes, run.err.written() });
    try testing.expectEqual(0, run.code);
    try testing.expectEqualStrings("", run.out.written());

    const file = try tmp.dir.readFileAlloc(testing.io, "shot.png", testing.allocator, .unlimited);
    defer testing.allocator.free(file);
    const image = try platform.decodeImage(testing.allocator, .from("image/png"), .from(file), .{ .max_dimension = 1 << 12, .max_pixels = 1 << 22 });
    errdefer testing.allocator.free(image.pixels.slice());
    try testing.expectEqual([2]u32{ 300, 200 }, [2]u32{ image.width, image.height });
    return image;
}

/// The boxes of 20 by 20 pixels at the top of `image` have the colours `want`.
fn expectBoxes(image: platform.DecodedImage, want: []const [3]u8) !void {
    for (want, 0..) |color, box| {
        const is = image.pixels.slice()[4 * (10 * 300 + 20 * box + 10) ..][0..3];
        errdefer std.debug.print("box {d}: {any}\n", .{ box, is });
        for (is, color) |part, one| try testing.expect(@abs(@as(i32, part) - one) <= 3);
    }
}

test "a picture of a page that opens has what its short transitions and animations come to, and a long one as it stands" {
    if (comptime platform.capabilities.layout == .unsupported or platform.capabilities.image_encoding == .unsupported) return error.SkipZigTest;
    for (both_ways) |processes| {
        const image = try shot(processes, page);
        defer testing.allocator.free(image.pixels.slice());
        try expectBoxes(image, &.{ .{ 0, 0, 255 }, .{ 0, 0, 255 }, .{ 0, 0, 255 }, .{ 255, 0, 0 } });
    }
}

/// Boxes that are red as the page opens. The second frame makes the first one blue, the field gets the focus in the first frame, and the third box asks for a frame in each frame.
const later_page =
    \\<!doctype html><title>later</title><style>body { margin: 0 } div, input { box-sizing: border-box; position: absolute; top: 0; width: 20px; height: 20px; border: 0; padding: 0; outline: 0; background: #f00 } input { left: 20px } input:focus, .on { background: #00f }</style>
    \\<div></div><input autofocus><div style="left: 40px"></div>
    \\<script>const [first, second] = document.querySelectorAll('div'); let n = 0;
    \\onload = () => requestAnimationFrame(() => requestAnimationFrame(() => { first.className = 'on' }));
    \\(function again() { requestAnimationFrame(again); if (++n == 3) second.className = 'on' })()</script>
;

test "a picture of a page that opens is of its first frames: what a frame draws, and the field that has the focus" {
    if (comptime platform.capabilities.layout == .unsupported or platform.capabilities.image_encoding == .unsupported) return error.SkipZigTest;
    for (both_ways) |processes| {
        const image = try shot(processes, later_page);
        defer testing.allocator.free(image.pixels.slice());
        try expectBoxes(image, &.{ .{ 0, 0, 255 }, .{ 0, 0, 255 }, .{ 0, 0, 255 } });
    }
}

test "a picture of a page that opens has the pictures that load only near the window" {
    if (comptime platform.capabilities.layout == .unsupported or platform.capabilities.image_encoding == .unsupported) return error.SkipZigTest;
    for (both_ways) |processes| {
        const image = try shotOf(processes, &.{
            .{ .path = "/", .body = "<!doctype html><title>lazy</title><style>body { margin: 0 } img, div { position: absolute; top: 0; width: 20px; height: 20px }</style><img loading=lazy src=/blue.svg>" ++
                "<div style='left: 20px'></div><script>new IntersectionObserver(([entry], observer) => { observer.disconnect(); entry.target.style.background = 'url(/other.svg)' }).observe(document.querySelector('div'))</script>" },
            .{ .path = "/blue.svg", .body = "<svg xmlns='http://www.w3.org/2000/svg' width='20' height='20'><path fill='#00f' d='M0 0h20v20H0z'/></svg>", .content_type = "image/svg+xml" },
            .{ .path = "/other.svg", .body = "<svg xmlns='http://www.w3.org/2000/svg' width='20' height='20'><path fill='#00f' d='M0 0h20v20H0z'/></svg>", .content_type = "image/svg+xml" },
        });
        defer testing.allocator.free(image.pixels.slice());
        try expectBoxes(image, &.{ .{ 0, 0, 255 }, .{ 0, 0, 255 } });
        // One where nothing else is about to happen.
        const alone = try shotOf(processes, &.{
            .{ .path = "/", .body = "<!doctype html><title>lazy</title><body style='margin: 0'><img loading=lazy src=/blue.svg style='width: 20px; height: 20px'>" },
            .{ .path = "/blue.svg", .body = "<svg xmlns='http://www.w3.org/2000/svg' width='20' height='20'><path fill='#00f' d='M0 0h20v20H0z'/></svg>", .content_type = "image/svg+xml" },
        });
        defer testing.allocator.free(alone.pixels.slice());
        try expectBoxes(alone, &.{.{ 0, 0, 255 }});
    }
}

test "a picture of a page that opens waits for an image whose answer is slow" {
    if (comptime platform.capabilities.layout == .unsupported or platform.capabilities.image_encoding == .unsupported) return error.SkipZigTest;
    for (both_ways) |processes| {
        // The image is answered when the page has asked for another file, and that is later than anything else is waited for. Its script is at work all the while, so that no wait ends when it should.
        const image = try shotOf(processes, &.{
            .{ .path = "/", .body = "<!doctype html><title>slow</title><body style='margin: 0'><img src=/blue.svg loading=lazy style='width: 20px; height: 20px'><script>setTimeout(() => fetch('/go'), 1700); setInterval(() => { for (let i = 0; i < 2e7; i++); }, 5)</script>" },
            .{ .path = "/blue.svg", .body = "<svg xmlns='http://www.w3.org/2000/svg' width='20' height='20'><path fill='#00f' d='M0 0h20v20H0z'/></svg>", .content_type = "image/svg+xml", .after = "/go" },
            .{ .path = "/go" },
        });
        defer testing.allocator.free(image.pixels.slice());
        try expectBoxes(image, &.{.{ 0, 0, 255 }});
    }
}

test "a picture that cannot be made or written is said, and the program does not end as if it had been: of a page that comes, that does not, and that ends" {
    if (comptime platform.capabilities.layout == .unsupported or platform.capabilities.image_encoding == .unsupported) return error.SkipZigTest;
    const site = try Site.start(testing.allocator, &.{.{ .path = "/", .body = "<!doctype html><title>is there</title>" }});
    defer site.stop();
    const url = try site.url(testing.allocator, "/");
    defer testing.allocator.free(url);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const folder = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(folder);
    const nowhere = try std.fmt.allocPrint(testing.allocator, "--screenshot={s}/no such folder/shot.png", .{folder});
    defer testing.allocator.free(nowhere);
    const flag = try std.fmt.allocPrint(testing.allocator, "--screenshot={s}/shot.png", .{folder});
    defer testing.allocator.free(flag);
    const nobody: RefusingPort = try .hold();
    defer nobody.release();
    const refused = try std.fmt.allocPrint(testing.allocator, "http://127.0.0.1:{d}/", .{nobody.port()});
    defer testing.allocator.free(refused);
    for (both_ways) |processes| for ([_]struct { []const u8, []const u8, []const u8 }{
        .{ nowhere, url, nowhere },
        .{ flag, refused, "net::ERR_CONNECTION_REFUSED" },
        .{ flag, "chrome://crash", "chrome://crash: " },
    }) |case| {
        const how, const address, const says = case;
        var run = try dump_run.runDump(processes, &.{ how, address });
        defer run.deinit();
        errdefer std.debug.print("{t}, {s}: {d}, {s}\n", .{ processes, address, run.code, run.err.written() });
        try testing.expectEqual(1, run.code);
        try testing.expect(std.mem.indexOf(u8, run.err.written(), says) != null);
        try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, "shot.png", .{}));
    };
}
