//! Take Element Screenshot (WebDriver 17.2; GitHub #2167): of an element in a frame, where the page has that, and of as much of an element as the window shows.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const h = @import("harness.zig");

const green = [3]u8{ 0, 128, 0 };
const black = [3]u8{ 0, 0, 0 };

const page =
    \\<!doctype html><style>body { margin: 0 } iframe { position: absolute; border: 5px solid red; padding: 2px; width: 200px; height: 150px; background: blue }</style>
    \\<iframe id=outer style="left: 30px; top: 20px" srcdoc="<!doctype html><style>body { margin: 0; background: blue } #box { position: absolute; left: 10px; top: 12px; width: 40px; height: 30px; background: green } iframe { position: absolute; left: 60px; top: 50px; border: 3px solid red; width: 100px; height: 80px }</style>
    \\<div id=box></div><iframe srcdoc='<!doctype html><style>body { margin: 0; background: blue } #box { width: 20px; height: 25px; margin: 7px; background: green }</style><div id=box></div>'></iframe>"></iframe>
    \\<div id=huge style="position: absolute; left: 0; top: 400px; width: 32768px; height: 32768px; background: black"></div>
    \\<div id=away style="position: fixed; left: -500px; top: 0; width: 100px; height: 100px; background: black"></div>
;

fn find(harness: *h.Harness, selector: []const u8) ![]u8 {
    const params = try std.fmt.allocPrint(testing.allocator, "{{\"using\":\"css selector\",\"value\":\"{s}\"}}", .{selector});
    defer testing.allocator.free(params);
    const answer = try harness.send(.find_element, params);
    defer answer.deinit();
    return h.referenceOf(try answer.data(), h.element_identifier);
}

fn screenshotOf(harness: *h.Harness, selector: []const u8) !h.Answer {
    const element = try find(harness, selector);
    defer testing.allocator.free(element);
    return harness.sendTo(.take_element_screenshot, element, "{}");
}

/// The picture of `selector` is `size` pixels of `color`, and of nothing else.
fn expectAll(harness: *h.Harness, selector: []const u8, size: [2]u32, color: [3]u8) !void {
    const answer = try screenshotOf(harness, selector);
    defer answer.deinit();
    const text = std.mem.trim(u8, try answer.data(), "\"");
    const decoder = std.base64.standard.Decoder;
    const file = try testing.allocator.alloc(u8, try decoder.calcSizeForSlice(text));
    defer testing.allocator.free(file);
    try decoder.decode(file, text);
    const image = try platform.decodeImage(testing.allocator, .from("image/png"), .from(file), .{ .max_dimension = 1 << 15, .max_pixels = 1 << 26 });
    defer testing.allocator.free(image.pixels.slice());
    try testing.expectEqual(size, [2]u32{ image.width, image.height });
    for (0..image.width * image.height) |i| {
        const pixel = image.pixels.slice()[4 * i ..][0..3];
        errdefer std.debug.print("{s} at {d}, {d}\n", .{ selector, i % image.width, i / image.width });
        try testing.expectEqual(color, pixel.*);
    }
}

fn into(harness: *h.Harness, index: u32) !void {
    var buffer: [32]u8 = undefined;
    const answer = try harness.send(.switch_to_frame, try std.fmt.bufPrint(&buffer, "{{\"id\":{d}}}", .{index}));
    defer answer.deinit();
    _ = try answer.data();
}

fn pictures() !void {
    var harness = try h.Harness.start(page);
    defer harness.deinit();
    // As much as the window shows, which the element is scrolled into first.
    const window = try harness.eval("return [innerWidth, innerHeight];");
    defer testing.allocator.free(window);
    const size = try std.json.parseFromSlice([2]u32, testing.allocator, window, .{});
    defer size.deinit();
    try expectAll(&harness, "#huge", size.value, black);
    const away = try screenshotOf(&harness, "#away");
    defer away.deinit();
    try testing.expectEqual(h.ErrorCode.unable_to_capture_screen, try away.errorCode());
    // And where a frame stands in the page, and a frame in that.
    try into(&harness, 0);
    try expectAll(&harness, "#box", .{ 40, 30 }, green);
    try into(&harness, 0);
    try expectAll(&harness, "#box", .{ 20, 25 }, green);
}

test "cmds1: the picture of an element is of what the window shows of it, in a frame too" {
    if (comptime platform.capabilities.layout == .unsupported or platform.capabilities.image_encoding == .unsupported) return error.SkipZigTest;
    try h.onFreshThread(pictures);
}
