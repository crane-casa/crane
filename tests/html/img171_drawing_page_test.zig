//! An SVG picture with soft edges that a page draws larger and smaller (GitHub #1778): each pixel of an edge has the paint's color, and nothing of the empty
//! ones beside it, which are four zeros. So it is in Chrome 159, Firefox 161 and Safari 27.3, which were asked for each of these ways. (But for one: Firefox
//! has the alpha twice in the colors of a bitmap with `premultiplyAlpha: "none"`.) `createPattern()` is not here: a pattern paints nothing yet, of any picture
//! (GitHub #46).

const std = @import("std");
const Browser = @import("browser").Browser;
const platform = @import("platform");
const give_up = @import("give_up");
const testing = std.testing;

const page =
    \\<!doctype html><img id=drawing src='data:image/svg+xml,<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24">
    \\<circle cx="12" cy="12" r="9.3" fill="%23ff8000"/><path d="M1 22L22 1" stroke="%23ff8000" stroke-width="1.5"/></svg>'>
    \\<script>
    \\const paint = [255, 128, 0], wrong = []; let ways = 0, done = false;
    \\const canvas = (n) => { const c = document.createElement('canvas'); c.width = c.height = n; return c.getContext('2d'); };
    \\// Of all pixels with an alpha of 32 or more: is one's color farther than 8 from the paint's, and is there a soft one?
    \\async function look(name, n, draw) {
    \\  ways++;
    \\  try {
    \\    const g = canvas(n); await draw(g); const d = g.getImageData(0, 0, n, n).data; let far = 0, at = '', soft = 0;
    \\    for (let i = 0; i < d.length; i += 4) {
    \\      if (d[i + 3] < 32) continue;
    \\      if (d[i + 3] < 255) soft++;
    \\      const by = Math.max(...paint.map((p, k) => Math.abs(p - d[i + k])));
    \\      if (by > far) { far = by; at = [...d.slice(i, i + 4)].join(); }
    \\    }
    \\    if (far > 8 || !soft) wrong.push(`${name} ${n}: ${at}, ${soft} soft`);
    \\  } catch (e) { wrong.push(`${name} ${n}: ${e}`); }
    \\}
    \\drawing.onerror = () => { wrong.push('no picture'); done = true; };
    \\drawing.onload = async () => {
    \\  for (const n of [72, 24, 8]) {
    \\    await look('drawImage', n, (g) => g.drawImage(drawing, 0, 0, n, n));
    \\    await look('drawImage, high quality', n, (g) => { g.imageSmoothingQuality = 'high'; g.drawImage(drawing, 0, 0, n, n); });
    \\    await look('drawImage between pixels', n, (g) => g.drawImage(drawing, .3, .4, n - 1, n - 1));
    \\    await look('scale', n, (g) => { g.scale(n / 24, n / 24); g.drawImage(drawing, 0, 0); });
    \\    await look('a canvas', n, (g) => { const from = canvas(24); from.drawImage(drawing, 0, 0); g.drawImage(from.canvas, 0, 0, n, n); });
    \\    for (const premultiplyAlpha of ['default', 'none']) for (const resizeQuality of ['pixelated', 'low', 'high'])
    \\      await look(`createImageBitmap ${resizeQuality} ${premultiplyAlpha}`, n, async (g) => g.drawImage(await createImageBitmap(drawing, { resizeWidth: n, resizeHeight: n, resizeQuality, premultiplyAlpha }), 0, 0));
    \\  }
    \\  done = true;
    \\};
    \\</script>
;

fn evaluate(browser: *Browser, source: []const u8) ![]u8 {
    const current = browser.current_context orelse return error.NoPage;
    return current.evaluateScriptToString(source, browser.allocator);
}

test "an SVG picture that a page scales has its paint's color at its edges" {
    if (platform.capabilities.image_decoding == .unsupported) return;
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigate("about:blank", .window);
    try (browser.current_context orelse return error.NoPage).loadHTML(page, .{ .base_url = "https://drawing.test/" });
    const waiting: give_up.Deadline = .default();
    while (waiting.on("every way tried")) {
        const said = try evaluate(browser, "String(done)");
        defer browser.allocator.free(said);
        if (std.mem.eql(u8, said, "true")) break;
        _ = try browser.runEventLoopBlocking(10);
    } else return error.TimedOut;
    const said = try evaluate(browser, "`${ways} ways; ${wrong.join('; ')}`");
    defer browser.allocator.free(said);
    try testing.expectEqualStrings("33 ways; ", said);
}
