//! What a page sees of a picture that says that its numbers are Display P3's (GitHub #2011): a canvas has them as sRGB's, as in Chrome, Firefox and Safari, and
//! `createImageBitmap()` with `colorSpaceConversion: "none"`, by which textures are loaded, as they stand in the file.
const std = @import("std");
const Browser = @import("browser").Browser;
const platform = @import("platform");
const give_up = @import("give_up");

const testing = std.testing;

const script =
    \\var answer = '';
    \\const seen = (source) => {
    \\  const c = new OffscreenCanvas(16, 16).getContext('2d');
    \\  c.drawImage(source, 0, 0);
    \\  return Array.from(c.getImageData(8, 8, 1, 1).data).join();
    \\};
    \\const read = async (name, address) => {
    \\  const image = new Image();
    \\  image.src = address;
    \\  await image.decode();
    \\  const blob = await (await fetch(address)).blob();
    \\  const none = { colorSpaceConversion: 'none' };
    \\  const all = [image, await createImageBitmap(image), await createImageBitmap(image, none), await createImageBitmap(blob), await createImageBitmap(blob, none)];
    \\  // Once more: that somebody asked for the numbers changes nothing for who draws the image.
    \\  all.push(image);
    \\  return name + ' ' + all.map(seen).join(' ');
    \\};
;

test "a canvas has the colours that a picture's file means, and a bitmap without a conversion its numbers" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigateWithOptions("http://colors.test/", .window, .{ .skip_load = true });
    const current = browser.current_context orelse return error.NoPage;
    try current.loadHTML("<!doctype html>", .{ .base_url = "http://colors.test/" });

    var source: std.Io.Writer.Allocating = .init(testing.allocator);
    defer source.deinit();
    try source.writer.writeAll(script);
    try source.writer.writeAll("\nPromise.all([");
    for ([_][]const u8{ "numbers.png", "profile.png" }) |name| {
        var path: [64]u8 = undefined;
        const file = try std.Io.Dir.cwd().readFileAlloc(testing.io, try std.fmt.bufPrint(&path, "tests/platform/fixtures/colors/{s}", .{name}), testing.allocator, .limited(1 << 16));
        defer testing.allocator.free(file);
        try source.writer.print("read('{s}', 'data:image/png;base64,{b64}'),", .{ name, file });
    }
    try source.writer.writeAll("]).then((all) => answer = all.join('; '), (error) => answer = String(error)); ''");
    testing.allocator.free(try current.evaluateScriptToString(source.written(), testing.allocator));

    const waiting: give_up.Deadline = .default();
    while (waiting.on("an answer")) {
        const answer = try current.evaluateScriptToString("answer", testing.allocator);
        defer testing.allocator.free(answer);
        if (answer.len == 0) {
            _ = try browser.runEventLoopBlocking(10);
            continue;
        }
        const red = "255,0,0,255";
        const stored = "234,51,35,255";
        const wanted = red ++ " " ++ red ++ " " ++ stored ++ " " ++ red ++ " " ++ stored ++ " " ++ red;
        return testing.expectEqualStrings("numbers.png " ++ wanted ++ "; profile.png " ++ wanted, answer);
    }
    return error.TimedOut;
}
