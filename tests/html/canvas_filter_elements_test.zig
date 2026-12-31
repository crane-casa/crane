//! HTML 4.12.5.1.20: a 2D context's `filter` that names `filter` elements of the page (GitHub #717).
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn elements() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const said = try page.evaluate(
        \\(() => {
        \\  const failures = [];
        \\  const same = (what, got, want) => { if (String(got) !== String(want)) failures.push(`${what}: ${got}, not ${want}`); };
        \\  document.body.innerHTML = `<svg width="0" height="0" style="color: red">
        \\    <filter id="green" color-interpolation-filters="sRGB"><feColorMatrix values="0 0 0 0 0  0 0 0 0 1  0 0 0 0 0  0 0 0 0 1"/></filter>
        \\    <filter id="moved" x="0" y="0" width="100%" height="100%"><feOffset dx="3"/></filter>
        \\    <filter id="blue" filterUnits="userSpaceOnUse" x="0" y="0" width="4" height="9"><feFlood flood-color="blue"/></filter>
        \\    <filter id="text"><feFlood flood-color="currentcolor"/></filter>
        \\    <filter id="drop"><feDropShadow flood-color="color-mix(in srgb, currentcolor 50%, blue)"/></filter>
        \\  </svg>`;
        \\  const drawn = (filter, draw = (c) => c.fillRect(0, 0, 4, 8)) => {
        \\    const context = Object.assign(document.createElement('canvas'), { width: 8, height: 8 }).getContext('2d');
        \\    context.filter = filter; context.fillStyle = '#f00'; draw(context);
        \\    return context;
        \\  };
        \\  const at = (context, ...all) => all.map((x) => Array.from(context.getImageData(x, 4, 1, 1).data).join()).join(' ');
        \\  same('one', at(drawn('url(#green)'), 1, 6), '0,255,0,255 0,255,0,255');
        \\  same('behind a function', at(drawn('brightness(1.8) url(#green)'), 1), '0,255,0,255');
        \\  same('before one', at(drawn('url(#green) invert(1)'), 1), '255,0,255,255');
        \\  same('moved', at(drawn('url(#moved)'), 1, 4, 7), '0,0,0,0 255,0,0,255 0,0,0,0');
        \\  same('something of nothing', at(drawn('url(#blue)', (c) => { c.globalAlpha = 0; c.fillRect(0, 0, 1, 1); }), 1, 6), '0,0,255,255 0,0,0,0');
        \\  same('none', at(drawn('url(#nothing)'), 1), '255,0,0,255');
        \\  // The filter that is there when something is drawn.
        \\  const context = drawn('url(#blue)', () => {});
        \\  for (const color of ['blue', 'blue', 'lime', 'blue']) {
        \\    document.querySelector('#blue feFlood').setAttribute('flood-color', color);
        \\    context.fillRect(0, 0, 8, 8);
        \\    context.translate(0, 1);
        \\  }
        \\  same('changed', at(context, 1), '0,0,255,255');
        \\  document.querySelector('#blue').remove();
        \\  context.fillRect(0, 0, 8, 8);
        \\  same('gone', at(context, 1), '255,0,0,255');
        \\  // A picture through one.
        \\  same('a picture', at(drawn('url(#green)', (c) => c.drawImage(context.canvas, 0, 0)), 1), '0,255,0,255');
        \\  // What has the colour of a text, which may be a link's, is not told.
        \\  const thrown = (run) => { try { run(); return 'none'; } catch (error) { return error.name; } };
        \\  for (const id of ['text', 'drop']) same(id, thrown(() => drawn(`url(#${id})`).getImageData(0, 0, 1, 1)), 'SecurityError');
        \\  same('nor of a picture', thrown(() => drawn('url(#text)', (c) => c.drawImage(context.canvas, 0, 0)).canvas.toDataURL()), 'SecurityError');
        \\  // An OffscreenCanvas has no document to look in.
        \\  const offscreen = new OffscreenCanvas(8, 8).getContext('2d');
        \\  offscreen.filter = 'url(#green)'; offscreen.fillStyle = '#f00'; offscreen.fillRect(0, 0, 8, 8);
        \\  same('offscreen', at(offscreen, 1), '255,0,0,255');
        \\  return failures.join('\n');
        \\})()
    );
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("", said);
}

test "a canvas's filter names filter elements of its document" {
    try helpers.onFreshThread(elements);
}
