//! WebP pictures on a page (GitHub #171): an `<img>` loads and draws one,
//! whatever type its server gives it, a `<picture>` picks the source that names
//! the type, and an `<img>` whose file ends early fires what Chrome 160 and
//! Firefox 162 fire: load once the header is there, and error before.
const std = @import("std");
const Browser = @import("browser").Browser;
const platform = @import("platform");
const http = @import("module1_http_server.zig");
const give_up = @import("give_up");

const testing = std.testing;

const page_url = "http://webp.test/page.html";

const page =
    \\<!doctype html><script>var order = [];</script>
    \\<img id=plain src="/lossy.webp" onload="order.push(id)" onerror="order.push(id + ' error')">
    \\<img id=mislabeled src="/called-jpeg" onload="order.push(id)" onerror="order.push(id + ' error')">
    \\<img id=moving src="/animated.webp" onload="order.push(id)" onerror="order.push(id + ' error')">
    \\<img id=half src="/half.webp" onload="order.push(id)" onerror="order.push(id + ' error')">
    \\<img id=stub src="/stub.webp" onload="order.push(id)" onerror="order.push(id + ' error')">
    \\<picture><source srcset="/lossy-alpha.webp" type="image/webp"><img id=picked src="/never-asked.png" onload="order.push(id)" onerror="order.push(id + ' error')"></picture>
;

fn evaluate(browser: *Browser, source: []const u8) ![]u8 {
    const current = browser.current_context orelse return error.NoPage;
    return current.evaluateScriptToString(source, browser.allocator);
}

fn expectEvaluates(browser: *Browser, source: []const u8, want: []const u8) !void {
    const got = try evaluate(browser, source);
    defer browser.allocator.free(got);
    try testing.expectEqualStrings(want, got);
}

fn waitFor(browser: *Browser, condition: []const u8) !void {
    const waiting: give_up.Deadline = .default();
    while (waiting.on("the answer true")) {
        const answer = try evaluate(browser, condition);
        defer browser.allocator.free(answer);
        if (std.mem.eql(u8, answer, "true")) return;
        _ = try browser.runEventLoopBlocking(10);
    }
    return error.TimedOut;
}

fn fixture(comptime name: []const u8) ![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(testing.io, "tests/platform/fixtures/webp/" ++ name, testing.allocator, .limited(1 << 20));
}

test "a page's WebP pictures load and draw, and a cut one fires load once its header is there" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    const lossy = try fixture("lossy.webp");
    defer testing.allocator.free(lossy);
    const alpha = try fixture("lossy-alpha.webp");
    defer testing.allocator.free(alpha);
    const animated = try fixture("animated.webp");
    defer testing.allocator.free(animated);
    const large = try fixture("lossy-129x70.webp");
    defer testing.allocator.free(large);
    const routes = [_]http.Route{
        .{ .path = "/lossy.webp", .content_type = "image/webp", .body = lossy },
        .{ .path = "/called-jpeg", .content_type = "image/jpeg", .body = lossy },
        .{ .path = "/animated.webp", .content_type = "image/webp", .body = animated },
        .{ .path = "/lossy-alpha.webp", .content_type = "image/webp", .body = alpha },
        .{ .path = "/half.webp", .content_type = "image/webp", .body = large[0 .. large.len / 2] },
        .{ .path = "/stub.webp", .content_type = "image/webp", .body = large[0..29] },
    };
    const server = try http.Server.start(testing.allocator, &routes);
    defer server.stop();
    var proxy_buffer: [64]u8 = undefined;
    const browser = try Browser.init(testing.allocator, .{
        .snapshot_path = "",
        .proxy = .{ .manual = .{ .http = try server.proxyUrl(&proxy_buffer), .no_proxy = "" } },
    });
    defer browser.deinit();
    try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
    const current = browser.current_context orelse return error.NoPage;
    try current.loadHTML(page, .{ .base_url = page_url });
    try waitFor(browser, "order.length >= 6");
    try expectEvaluates(browser, "order.slice().sort().join()", "half,mislabeled,moving,picked,plain,stub error");
    try expectEvaluates(browser, "[...document.images].map(i => i.naturalWidth + 'x' + i.naturalHeight).join()", "37x23,37x23,37x23,129x70,0x0,37x23");
    try expectEvaluates(browser, "picked.currentSrc", "http://webp.test/lossy-alpha.webp");

    // A canvas reads the platform's own pixels: of the whole picture, and
    // nothing of the cut one.
    const image = try platform.decodeImage(testing.allocator, .from("image/webp"), .from(lossy), .{ .max_dimension = 1 << 15, .max_pixels = 1 << 20 });
    defer testing.allocator.free(image.pixels.slice());
    const rgba = image.pixels.slice()[(8 * 37 + 10) * 4 ..][0..4];
    var want: [32]u8 = undefined;
    const read =
        \\((img, x, y) => { const c = document.createElement('canvas'); c.width = img.naturalWidth; c.height = img.naturalHeight;
        \\  const g = c.getContext('2d'); g.drawImage(img, 0, 0); return [...g.getImageData(x, y, 1, 1).data].join(); })
    ;
    const text = try std.fmt.bufPrint(&want, "{d},{d},{d},{d}", .{ rgba[0], rgba[1], rgba[2], rgba[3] });
    try testing.expectEqual(255, rgba[3]);
    try expectEvaluates(browser, read ++ "(plain, 10, 8)", text);
    try expectEvaluates(browser, read ++ "(mislabeled, 10, 8)", text);
    try expectEvaluates(browser, read ++ "(half, 10, 8)", "0,0,0,0");
}
