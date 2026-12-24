//! What is left of the pictures that a page loaded, decoded and dropped
//! (GitHub #1175): a document's list of available images kept each of them, and
//! its decoded pixels, until the document ended.

const std = @import("std");
const Browser = @import("browser").Browser;
const dom = @import("dom");
const platform = @import("platform");
const give_up = @import("give_up");

const testing = std.testing;

fn evaluate(browser: *Browser, source: []const u8) ![]u8 {
    const current = browser.current_context orelse return error.NoPage;
    return current.evaluateScriptToString(source, browser.allocator);
}

/// Run the loop until `condition` (a script expression) is true.
fn waitFor(browser: *Browser, condition: []const u8) !void {
    const waiting: give_up.Deadline = .default();
    while (waiting.on(condition)) {
        const answer = try evaluate(browser, condition);
        defer browser.allocator.free(answer);
        if (std.mem.eql(u8, answer, "true")) return;
        _ = try browser.runEventLoopBlocking(10);
    }
    return error.TimedOut;
}

/// 24 bitmaps of 100 x 100 pixels, each from a URL of its own, loaded and
/// decoded one after the other; the last three are kept.
const page =
    \\<!doctype html><script>
    \\const picture = n => {
    \\  const row = 300, bytes = new Uint8Array(54 + row * 100), view = new DataView(bytes.buffer);
    \\  bytes[0] = 66; bytes[1] = 77;
    \\  view.setUint32(2, bytes.length, true); view.setUint32(10, 54, true); view.setUint32(14, 40, true);
    \\  view.setInt32(18, 100, true); view.setInt32(22, 100, true);
    \\  view.setUint16(26, 1, true); view.setUint16(28, 24, true);
    \\  bytes[54] = n;
    \\  return URL.createObjectURL(new Blob([bytes], { type: 'image/bmp' }));
    \\};
    \\var kept = [], done = '';
    \\(async () => {
    \\  for (let n = 0; n < 24; n++) {
    \\    const image = new Image();
    \\    image.src = picture(n);
    \\    await image.decode();
    \\    kept.push(image);
    \\    if (kept.length > 3) kept.shift();
    \\  }
    \\})().then(() => done = 'yes', e => done = 'failed ' + e);
    \\</script>
;

test "a page's dropped pictures leave no pixels behind, and the ones it keeps have theirs (GitHub #1175)" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigate("about:blank", .window);
    const current = browser.current_context orelse return error.NoPage;
    try current.loadHTML(page, .{ .base_url = "https://pictures.test/" });
    try waitFor(browser, "done !== ''");
    const how = try evaluate(browser, "done");
    defer browser.allocator.free(how);
    try testing.expectEqualStrings("yes", how);
    // Collections until none frees a picture more.
    var before: usize = std.math.maxInt(usize);
    while (true) {
        const collected = try evaluate(browser, "TestUtils.gc(); ''");
        browser.allocator.free(collected);
        _ = try browser.runEventLoopBlocking(10);
        const now = pixelsOf(current.document_instance.?);
        if (now >= before) break;
        before = now;
    }
    try testing.expectEqual(3 * 100 * 100 * 4, before);
}

/// The bytes of pixels that the images in `document`'s list have.
fn pixelsOf(document: anytype) usize {
    const engine = dom.style.hooks.engineOf(document) orelse return 0;
    const list = engine.availableImages() orelse return 0;
    var bytes: usize = 0;
    var each = list.entries.valueIterator();
    while (each.next()) |image| bytes += image.*.pixels.len;
    return bytes;
}
