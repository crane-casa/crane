//! A picture whose file has colours that sRGB has no numbers for, on canvases of both spaces: each has its own numbers of it, whichever drew it before (HTML 4.12.5.1.15 and
//! 4.12.5.7.1; GitHub #2438). The numbers of the one that was drawn first in Display P3 stayed with the picture, and a canvas in sRGB had them converted once more.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const runtime = @import("runtime");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

/// The red of Adobe RGB, 4 by 4 pixels.
const adobe_red = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAIAAAAmkwkpAAAA1WlDQ1BJQ0MgUHJvZmlsZQAAeJxjYGC8wwAETAoMDLl5JUVB7k4KEZFRCuyvGBiBEAwSk4sLGPCCb9cgai/r4leHFXCmpBYnA+kPQByTXFBUwsDA6ANk85aXFIDYMUC2SBHQUUA2yB0i6RB2C4idBGHPAKsJCXIGstcA2XzpEPYeEDsJwj4DYkPtAnu5hAzH4gMlqRVgI9OKUlNBNCgcITKI8EGIzZFgYPBfysDA8gchZtLLwLBAh4GBfypCTM2QgUFAn4Fh35zk0qIyqFWMTMYMDIT4AO2dN7M3cYQfAAAAEElEQVR42mP8z4AATAxEcQAz0QEH0oWRNwAAAABJRU5ErkJggg==";

fn drawn() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    const document = (page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
    const pixels = dom.style.engine.available_images.Pixels.of(runtime.BrowserScope.ofInstance(document)) orelse return error.NoRoom;
    try page.run("var adobe = new Image(), plain = new Image(); adobe.src = '" ++ adobe_red ++ "';" ++
        \\var on = (space) => { const g = Object.assign(document.createElement('canvas'), { width: 4, height: 4 }).getContext('2d', { colorSpace: space });
        \\  return (image) => { g.drawImage(image, 0, 0); return [...g.getImageData(1, 1, 1, 1, { colorSpace: space }).data.slice(0, 3)].join(); }; };
        \\var srgb = on('srgb'), p3 = on('display-p3');
        \\var c = Object.assign(document.createElement('canvas'), { width: 4, height: 4 }), h = c.getContext('2d'); h.fillStyle = '#0a141e'; h.fillRect(0, 0, 4, 4);
        \\plain.src = c.toDataURL();
    );
    try page.settle();
    // One that sRGB canvases draw has one set of pixels, and is decoded once.
    var before = pixels.decodes;
    try page.run("var said = [srgb(adobe), srgb(adobe)].join(' ')");
    try testing.expectEqual(before + 1, pixels.decodes);
    // Each canvas has its own of it from then on, whoever draws first.
    try page.run("said += ' ' + [p3(adobe), srgb(adobe), p3(adobe), srgb(adobe)].join(' ')");
    try testing.expectEqual(before + 2, pixels.decodes);
    const answer = try page.evaluate("said");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("255,0,0 255,0,0 255,61,43 255,0,0 255,61,43 255,0,0", answer);
    // A file that says nothing of its colours has one set for both, also where the wider one asks first.
    before = pixels.decodes;
    try page.run("said = [p3(plain), srgb(plain), p3(plain), srgb(plain)].join(' ')");
    try testing.expectEqual(before + 1, pixels.decodes);
    const same = try page.evaluate("said");
    defer testing.allocator.free(same);
    try testing.expect(std.mem.endsWith(u8, same, " 10,20,30"));
    // The second set goes with the picture, and what the engine was told of it.
    const memory = &runtime.BrowserScope.ofInstance(document).dom_memory;
    const with = memory.live;
    try page.run("adobe.src = ''; adobe.removeAttribute('src')");
    try page.settle();
    try testing.expect(memory.live < with);
}

test "a picture has the same colours on a canvas, whichever canvas drew it before" {
    try helpers.onFreshThread(drawn);
}

/// HTML 8.11.2 step 3: "Check the usability of the image argument. If this throws an exception or returns bad, then return a promise rejected with an "InvalidStateError" DOMException", which is what a
/// picture is that is there and has no pixel ("not fully decodable", 4.12.5.1.9; GitHub #2441).
fn broken() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    // A header of 100 by 50 with no pixel behind it (web-platform-tests' images/undecodable.png), and a picture that ends after its first rows.
    try page.run("var empty = new Image(), half = new Image(), said = []; empty.src = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAGQAAAAyCAYAAACqNX6+AAAAAElEQVQ1rwYeAAAAAElFTkSuQmCC';" ++
        "half.src = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAACgAAAAoCAIAAAADnC86AAAS80lEQVR4AQHoEhftAAoUHgoUHgoUHgoUHgoUHgoUHgoUHgoUHgoUHgoUHgoUHgoUHgoUHgoUHgoUHgoUHgoUHgoUHgoUHgoUHgoUHgoUHgoUHgoUHgoUHgoUHgoUHgoUHgoUHgoUHgoUHgoUHgoUHgoUHgoUHgoUHgoUHgoUHgoUHgoUHgAKFB4KFB4KFB4KFB4KFB4KFB4KFB4KFB4KFB4KFB4KFB4KFB4KFB4KFB4KFB4KFB4KFB4KFB4KFB4KFB4KFB4KFB4KFB4KFB4KFB4KFB4KFB4KFB4KFB4KFB4KFB4KFB4KFB4KFB4KFB4KFB4KFB4KFB4KFB4KFB4ARCCCRCCCRCCCRCCCRCCCRCCCRCCCRCCCRCCCRCCCRCCCRCCCRCCCRCCCRCCCRCCCRCCCRCCCRCCCRCCCRCCCRCCCRCCCRCCCRCCCRCCCRCCCRCCCRCCCRCCCRCCCRCCCRCCCRCCCRCCCRCCCRCCCRCCCRCCCRCCCADz95jz95jz95jz95jz95jz95jz95jz95jz95jz95jz95jz95jz95jz95jz95jz95jz95jz95jz95jz95jz95jz95jz95jz95jz95jz95jz95jz95jz95jz95jz95jz95jz95jz95jz95jz95g==';");
    try page.settle();
    try page.run(
        \\(async () => {
        \\  const g = Object.assign(document.createElement('canvas'), { width: 9, height: 9 }).getContext('2d');
        \\  g.fillStyle = '#f00'; g.fillRect(0, 0, 9, 9); g.globalCompositeOperation = 'copy';
        \\  g.drawImage(empty, 0, 0); said.push(empty.naturalWidth, g.getImageData(1, 1, 1, 1).data.join());
        \\  g.drawImage(half, 0, 0); said.push(half.naturalWidth, g.getImageData(1, 1, 1, 1).data.join());
        \\  for (const image of [empty, half]) said.push(await createImageBitmap(image).then((b) => b.width, (e) => e.name));
        \\})();
    );
    try page.settle();
    const answer = try page.evaluate("said.join(' ')");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("100 255,0,0,255 40 10,20,30,255 InvalidStateError 40", answer);
}

test "a picture without a pixel gives no bitmap and draws nothing, and one that is cut off in the middle is drawn as far as it goes" {
    try helpers.onFreshThread(broken);
}
