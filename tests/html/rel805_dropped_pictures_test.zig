//! What is left of the pictures that a page loaded, decoded and dropped
//! (GitHub #1175): a document's list of available images kept each of them, and
//! its decoded pixels, until the document ended, and the engine heard nothing
//! of what they took.

const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const dom = h.dom;
const runtime = h.runtime;
const platform = @import("platform");
const give_up = @import("give_up");

/// `picture(n, side)`: the URL of a bitmap of its own, of so many pixels each
/// way, 24 bits to a pixel.
const script =
    \\globalThis.picture = (n, side) => {
    \\  const bytes = new Uint8Array(54 + side * side * 3), view = new DataView(bytes.buffer);
    \\  bytes[0] = 66; bytes[1] = 77;
    \\  view.setUint32(2, bytes.length, true); view.setUint32(10, 54, true); view.setUint32(14, 40, true);
    \\  view.setInt32(18, side, true); view.setInt32(22, side, true);
    \\  view.setUint16(26, 1, true); view.setUint16(28, 24, true);
    \\  bytes[54] = n;
    \\  return URL.createObjectURL(new Blob([bytes], { type: 'image/bmp' }));
    \\};
    \\globalThis.done = '';
;

/// Turns of the event loop until script says `done`, and that it went well.
fn finish(page: h.Page) !void {
    const waiting: give_up.Deadline = .default();
    while (waiting.on("the script's end")) {
        const said = try page.browser.current_context.?.evaluateScriptToString("done", testing.allocator);
        defer testing.allocator.free(said);
        if (said.len != 0) return testing.expectEqualStrings("yes", said);
        _ = try page.browser.runEventLoopBlocking(10);
    }
    return error.TimedOut;
}

/// The bytes of pixels that the images in the document's list have.
fn listedPixels(page: h.Page) usize {
    const engine = dom.style.hooks.engineOf(page.browser.current_context.?.document_instance.?) orelse return 0;
    const list = engine.availableImages() orelse return 0;
    var bytes: usize = 0;
    var each = list.entries.valueIterator();
    while (each.next()) |image| bytes += image.*.pixels.len;
    return bytes;
}

fn droppedPictures() !void {
    if (platform.capabilities.image_decoding == .unsupported) return;
    const page: h.Page = try .open();
    defer page.close();
    try page.run(script);
    // 24 of 100 x 100, loaded and decoded one after the other; three are kept.
    try page.run(
        \\globalThis.kept = [];
        \\(async () => {
        \\  for (let n = 0; n < 24; n++) {
        \\    const image = new Image();
        \\    image.src = picture(n, 100);
        \\    await image.decode();
        \\    kept.push(image);
        \\    if (kept.length > 3) kept.shift();
        \\  }
        \\})().then(() => done = 'yes', e => done = 'failed ' + e);
    );
    try finish(page);
    // Until a collection frees none more.
    var before: usize = std.math.maxInt(usize);
    while (true) {
        try page.collect();
        _ = try page.browser.runEventLoopBlocking(10);
        const now = listedPixels(page);
        if (now >= before) break;
        before = now;
    }
    try testing.expectEqual(3 * 100 * 100 * 4, before);
}

test "a page's dropped pictures leave no pixels behind, and the ones it keeps have theirs (GitHub #1175)" {
    try h.onFreshThread(droppedPictures);
}

fn aPictureInTheFigure() !void {
    if (platform.capabilities.image_decoding == .unsupported) return;
    const page: h.Page = try .open();
    defer page.close();
    try page.run(script);
    const file = 54 + 600 * 600 * 3;
    const memory = &page.browser.scope.dom_memory;
    const before = memory.live;
    try page.run("globalThis.one = new Image(); one.onload = () => done = 'yes'; one.onerror = () => done = 'error'; one.src = picture(1, 600);");
    try finish(page);
    try testing.expect(memory.live >= before + file);
    // It leaves the figure with the img that has it, and with no other one.
    const one = try page.node("one");
    try testing.expect(dom.tree_teardown.measureUpTo(one, 10).bytes >= file);
    try page.run("done = ''; globalThis.two = new Image(); two.onload = () => done = 'yes'; two.src = one.src;");
    try finish(page);
    try testing.expect(dom.tree_teardown.measureUpTo(one, 10).bytes < file);
    // With both gone it is the list's alone, and no collection would free it.
    try page.run("one = two = null;");
    try page.collect();
    const waiting: give_up.Deadline = .default();
    while (memory.live >= file and waiting.on("the two images' end")) {
        try page.collect();
        _ = try page.browser.runEventLoopBlocking(10);
    }
    try testing.expect(memory.live < file);
}

test "the engine's figure has a picture while the page holds it, and it leaves with the last img that shows it (GitHub #1175)" {
    try h.onFreshThread(aPictureInTheFigure);
}
