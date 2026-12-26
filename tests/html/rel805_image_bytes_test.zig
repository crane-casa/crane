//! An image and the file it came from (GitHub #1175): the bytes that a fetch
//! brought are the image's, and are not copied for it. A photograph's are
//! megabytes, each of which a load read and wrote nine times.

const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const dom = h.dom;
const runtime = h.runtime;
const fetch = @import("fetch");
const platform = @import("platform");

/// A bitmap of one white pixel, 24 bits.
const white = "BM".* ++ [_]u8{ 58, 0, 0, 0, 0, 0, 0, 0, 54, 0, 0, 0, 40, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 24, 0 } ++ @as([24]u8, @splat(0)) ++ [_]u8{ 255, 255, 255, 0 };

fn aResponse(allocator: std.mem.Allocator, bytes: []const u8) !*fetch.internal.InternalResponse {
    const response = try fetch.internal.InternalResponse.init(allocator);
    errdefer response.deinit();
    response.body = try fetch.internal.Body.fromBytes(allocator, bytes);
    return response;
}

fn itsOwnBytes() !void {
    if (platform.capabilities.image_decoding == .unsupported) return;
    const page: h.Page = try .open();
    defer page.close();
    const node = try page.node("globalThis.img = document.createElement('img')");
    const instance: *runtime.Instance = @ptrCast(@alignCast(dom.instance_bridge.getInstance(node) orelse return error.NotANode));
    const allocator = runtime.allocatorOf(instance);

    const response = try aResponse(allocator, &white);
    defer response.deinit();
    const brought = response.body.?.getBytes().ptr;
    const image = dom.style.engine.available_images.decodeResponse(response, instance) orelse return error.NoImage;
    defer image.release();
    try testing.expectEqual(brought, image.encoded.?.bytes.ptr);
    try testing.expectEqualSlices(u8, &white, image.encoded.?.bytes);
    try testing.expectEqual(0, response.body.?.getBytes().len);
    // They decode, and what the response has left goes with it.
    try testing.expect(image.decodeNow(runtime.BrowserScope.ofInstance(instance)));
    try testing.expectEqualSlices(u8, &.{ 255, 255, 255, 255 }, image.pixels);

    // What is no image leaves the bytes where they were.
    const text = try aResponse(allocator, "no image");
    defer text.deinit();
    try testing.expectEqual(null, dom.style.engine.available_images.decodeResponse(text, instance));
    try testing.expectEqualStrings("no image", text.body.?.getBytes());
}

test "an image has the very bytes that its fetch brought (GitHub #1175)" {
    try h.onFreshThread(itsOwnBytes);
}
