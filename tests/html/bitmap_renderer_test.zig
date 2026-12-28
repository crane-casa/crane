//! HTML 4.12.5.2, the ImageBitmapRenderingContext interface: a canvas that shows an ImageBitmap and has its pixels from then on (GitHub #242).
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn renderer() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const said = try page.evaluate(
        \\(() => {
        \\  const failures = [];
        \\  const same = (what, got, want) => { if (String(got) !== String(want)) failures.push(`${what}: ${got}, not ${want}`); };
        \\  const thrown = (run) => { try { run(); return 'none'; } catch (error) { return error.name; } };
        \\  // A bitmap of 4 by 2, its left half red and half of the other one through.
        \\  const bitmap = () => {
        \\    const own = new OffscreenCanvas(4, 2), context = own.getContext('2d');
        \\    context.fillStyle = '#f00'; context.fillRect(0, 0, 2, 2);
        \\    context.fillStyle = 'rgba(0, 0, 255, 0.5)'; context.fillRect(2, 0, 2, 2);
        \\    return own.transferToImageBitmap();
        \\  };
        \\  const looks = (canvas) => {
        \\    const seen = new OffscreenCanvas(8, 4), context = seen.getContext('2d');
        \\    context.drawImage(canvas, 0, 0);
        \\    return [0, 3, 5].map((x) => Array.from(context.getImageData(x, 1, 1, 1).data).join()).join(' ');
        \\  };
        \\  const nothing = '0,0,0,0 0,0,0,0 0,0,0,0';
        \\  const shown = '255,0,0,255 0,0,255,128 0,0,0,0';
        \\  for (const make of [() => Object.assign(document.createElement('canvas'), { width: 6, height: 3 }), () => new OffscreenCanvas(6, 3)]) {
        \\    const canvas = make(), context = canvas.getContext('bitmaprenderer');
        \\    same('kind', context instanceof ImageBitmapRenderingContext, true);
        \\    same('again', canvas.getContext('bitmaprenderer') === context, true);
        \\    same('beside 2d', canvas.getContext('2d'), null);
        \\    same('canvas', context.canvas === canvas, true);
        \\    same('blank', looks(canvas), nothing);
        \\    const given = bitmap();
        \\    same('given', context.transferFromImageBitmap(given), undefined);
        \\    same('detached', given.width, 0);
        \\    same('shown', looks(canvas), shown);
        \\    same('a detached one', thrown(() => context.transferFromImageBitmap(given)), 'InvalidStateError');
        \\    same('kept', looks(canvas), shown);
        \\    same('no bitmap at all', thrown(() => context.transferFromImageBitmap({})), 'TypeError');
        \\    // A canvas of another size keeps a bitmap that it was given; and one with nothing on it is as large as that.
        \\    canvas.width = 7;
        \\    same('kept in another size', looks(canvas), shown);
        \\    context.transferFromImageBitmap(null);
        \\    same('blank again', looks(canvas), nothing);
        \\    context.transferFromImageBitmap(bitmap());
        \\    // Not to be seen through.
        \\    const closed = make().getContext('bitmaprenderer', { alpha: false });
        \\    same('closed', looks(closed.canvas), '0,0,0,255 0,0,0,255 0,0,0,255');
        \\    closed.transferFromImageBitmap(bitmap());
        \\    same('closed, shown', looks(closed.canvas), '255,0,0,255 0,0,128,255 0,0,0,0');
        \\  }
        \\  const canvas = document.createElement('canvas');
        \\  canvas.width = 4; canvas.height = 2;
        \\  const empty = canvas.toDataURL();
        \\  canvas.getContext('bitmaprenderer').transferFromImageBitmap(bitmap());
        \\  same('a file of it', canvas.toDataURL() !== empty, true);
        \\  const offscreen = new OffscreenCanvas(4, 2), context = offscreen.getContext('bitmaprenderer');
        \\  context.transferFromImageBitmap(bitmap());
        \\  const taken = offscreen.transferToImageBitmap();
        \\  same('taken', taken.width + ' ' + looks(taken), '4 ' + shown);
        \\  same('then blank', looks(offscreen), nothing);
        \\  same('illegal', thrown(() => new ImageBitmapRenderingContext()), 'TypeError');
        \\  return failures.join('\n');
        \\})()
    );
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("", said);
}

test "a bitmaprenderer canvas has the bitmap that it is given, which is detached" {
    try helpers.onFreshThread(renderer);
}
