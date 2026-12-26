//! A `.ico` file in an `<img>` is a picture (GitHub #1502): it was a broken one, and the results of a search have one beside each, the site's
//! icon. The decoder's own tests: tests/platform/sites2_icon_test.zig. Chrome 160 and Firefox 162 give these answers, whatever type the file is
//! sent with.
const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");

const script =
    \\const u16 = (n) => [n & 255, n >> 8], u32 = (n) => [n & 255, n >> 8 & 255, n >> 16 & 255, n >>> 24];
    \\const picture = (side, bgra) => [...u32(40), ...u32(side), ...u32(side * 2), ...u16(1), ...u16(32), ...Array(24).fill(0), ...Array(side * side).fill(bgra).flat(), ...Array(side * 4).fill(0)];
    \\const file = (...pictures) => { let at = 6 + 16 * pictures.length; const head = [0, 0, 1, 0, pictures.length, 0];
    \\  for (const [side, data] of pictures) { head.push(side, side, 0, 0, 1, 0, 32, 0, ...u32(data.length), ...u32(at)); at += data.length; }
    \\  return new Uint8Array([...head, ...pictures.flatMap((p) => p[1])]); };
    \\const icon = file([2, picture(2, [0, 0, 255, 255])], [3, picture(3, [0, 255, 0, 255])]);
    \\const pixel = (what) => { const c = document.createElement('canvas'); c.width = c.height = 3; const g = c.getContext('2d'); g.drawImage(what, 0, 0); return [...g.getImageData(2, 2, 1, 1).data]; };
    \\const shown = (type, bytes) => new Promise((done) => { const i = new Image(), say = (e) => done([type, e.type, i.naturalWidth, i.naturalHeight, ...(e.type == 'load' ? pixel(i) : [])].join()); i.onload = i.onerror = say; i.src = URL.createObjectURL(new Blob([bytes], { type })); });
    \\globalThis.out = '';
    \\(async () => {
    \\  const all = [];
    \\  for (const type of ['image/x-icon', 'image/vnd.microsoft.icon', 'image/png', '']) all.push(await shown(type, icon));
    \\  all.push(await shown('image/x-icon', icon.subarray(0, 30)));
    \\  const bitmap = await createImageBitmap(new Blob([icon]));
    \\  all.push(['bitmap', bitmap.width, bitmap.height, ...pixel(bitmap)].join());
    \\  out = all.join(' | ');
    \\})().catch((e) => out = 'threw ' + e);
;

fn iconsAreShown() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("{ " ++ script ++ " }");
    try page.settle();
    const out = try page.evaluate("out");
    defer std.testing.allocator.free(out);
    try std.testing.expectEqualStrings("image/x-icon,load,3,3,0,255,0,255 | image/vnd.microsoft.icon,load,3,3,0,255,0,255 | image/png,load,3,3,0,255,0,255 | ,load,3,3,0,255,0,255 | " ++
        "image/x-icon,error,0,0 | bitmap,3,3,0,255,0,255", out);
}

test "an icon file in an img is a picture, the largest that it holds, whatever type it is sent with" {
    try helpers.onFreshThread(iconsAreShown);
}
