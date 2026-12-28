//! HTML 4.12.5, transferControlToOffscreen(): a canvas element that shows what an OffscreenCanvas draws, in the page or in a worker (GitHub #243).
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");
const loop_settle = @import("loop_settle.zig");

fn placeholder() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.failures = [];
        \\const same = (what, got, want) => { if (String(got) !== String(want)) failures.push(`${what}: ${got}, not ${want}`); };
        \\const thrown = (run) => { try { run(); return 'none'; } catch (error) { return error.name; } };
        \\const pixel = (canvas, x) => {
        \\  const context = new OffscreenCanvas(9, 9).getContext('2d');
        \\  context.drawImage(canvas, 0, 0);
        \\  return Array.from(context.getImageData(x, 0, 1, 1).data).join();
        \\};
        \\const made = (width, height) => document.body.appendChild(Object.assign(document.createElement('canvas'), { width, height }));
        \\// Until the canvas shows something else in its first pixel.
        \\const changed = async (canvas) => { for (const before = pixel(canvas, 0); pixel(canvas, 0) === before;) await new Promise((next) => setTimeout(next, 1)); };
        \\async function inPage() {
        \\  const canvas = made(4, 2);
        \\  canvas.lang = 'nl'; canvas.dir = 'rtl';
        \\  const offscreen = canvas.transferControlToOffscreen();
        \\  same('kind', offscreen instanceof OffscreenCanvas, true);
        \\  same('size', [offscreen.width, offscreen.height], '4,2');
        \\  same('twice', thrown(() => canvas.transferControlToOffscreen()), 'InvalidStateError');
        \\  for (const kind of ['2d', 'bitmaprenderer', 'webgl', 'webgpu']) same(kind, thrown(() => canvas.getContext(kind)), 'InvalidStateError');
        \\  same('of another kind', canvas.getContext('nonsense'), null);
        \\  same('width', thrown(() => { canvas.width = 9; }), 'InvalidStateError');
        \\  same('height', thrown(() => { canvas.height = 2; }), 'InvalidStateError');
        \\  same('as it was', [canvas.width, canvas.height], '4,2');
        \\  const drawnOn = made(4, 2); drawnOn.getContext('2d');
        \\  same('one with a context', thrown(() => drawnOn.transferControlToOffscreen()), 'InvalidStateError');
        \\  const context = offscreen.getContext('2d');
        \\  context.direction = 'inherit';
        \\  context.fillStyle = '#f00'; context.fillRect(0, 0, 9, 9);
        \\  same('not yet', pixel(canvas, 0), '0,0,0,0');
        \\  await changed(canvas);
        \\  same('shown', pixel(canvas, 0), '255,0,0,255');
        \\  same('a file', canvas.toDataURL() !== made(4, 2).toDataURL(), true);
        \\  // Its attributes say nothing of what it shows, and a frame of another size says what they are.
        \\  canvas.setAttribute('width', 8);
        \\  same('no attribute', (await createImageBitmap(canvas)).width, 4);
        \\  offscreen.width = 6;
        \\  same('not yet its width', canvas.width, 8);
        \\  await changed(canvas);
        \\  same('its width', [canvas.width, canvas.height], '6,2');
        \\  same('nothing on it', pixel(canvas, 5), '0,0,0,0');
        \\  // One that is moved on shows there what it is drawn.
        \\  const other = made(3, 1), first = other.transferControlToOffscreen(), second = structuredClone(first, { transfer: [first] });
        \\  same('detached', [first.width, second.width], '0,3');
        \\  second.getContext('bitmaprenderer').transferFromImageBitmap(await createImageBitmap(canvas, 0, 0, 3, 1));
        \\  // Nobody has the OffscreenCanvas any more: its last frame comes all the same.
        \\  const lost = made(1, 1);
        \\  (() => { const context = lost.transferControlToOffscreen().getContext('2d'); context.fillStyle = '#0f0'; context.fillRect(0, 0, 1, 1); })();
        \\  collectNow();
        \\  await changed(lost);
        \\  same('of a lost one', pixel(lost, 0), '0,255,0,255');
        \\  // A canvas that has gone is sent nothing.
        \\  const gone = (() => document.createElement('canvas').transferControlToOffscreen())();
        \\  collectNow();
        \\  gone.getContext('2d').fillRect(0, 0, 9, 9);
        \\}
        \\async function inWorker() {
        \\  const canvas = made(4, 2), offscreen = canvas.transferControlToOffscreen();
        \\  const worker = new Worker(URL.createObjectURL(new Blob([`onmessage = ({ data }) => {
        \\    const context = data.getContext('2d');
        \\    context.fillStyle = '#00f'; context.fillRect(0, 0, 9, 9);
        \\    onmessage = () => { data.height = 3; context.fillStyle = '#0ff'; context.fillRect(0, 0, 9, 9); };
        \\  }`])));
        \\  worker.postMessage(offscreen, [offscreen]);
        \\  await changed(canvas);
        \\  same('of a worker', pixel(canvas, 3), '0,0,255,255');
        \\  worker.postMessage('more');
        \\  await changed(canvas);
        \\  same('of another size', [canvas.width, canvas.height, pixel(canvas, 3)], '4,3,0,255,255,255');
        \\  worker.terminate();
        \\  same('of one that ended', pixel(canvas, 3), '0,255,255,255');
        \\}
        \\inPage().then(inWorker).catch((error) => failures.push('threw ' + error)).then(() => { globalThis.answer = failures.join('\n'); });
    );
    try loop_settle.waitForAnswer(page.browser, page.browser.current_context.?.realm orelse return error.NoRealm, "String(globalThis.answer !== undefined)", "true");
    const said = try page.evaluate("globalThis.answer");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("", said);
}

test "a canvas shows what the OffscreenCanvas draws that has the control of it" {
    try helpers.onFreshThread(placeholder);
}
