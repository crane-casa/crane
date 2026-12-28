//! canvas.getContext() answers null, and throws nothing, for a kind of context that Crane does not have: HTML's "an unsupported value".
//! A page asks so which kinds there are, and takes the next one (GitHub #166). Whoever adds a kind takes it out of the list.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn kinds() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const said = try page.evaluate(
        \\(() => {
        \\  const failures = [];
        \\  const same = (what, run, want) => {
        \\    let got; try { got = run(); } catch (error) { got = error.name; }
        \\    if (got !== want) failures.push(what + ' is ' + String(got) + ', not ' + String(want));
        \\  };
        \\  const missing = ['webgl', 'experimental-webgl', 'webgl2', 'bitmaprenderer', 'webgpu'];
        \\  const unknown = ['', '2D', '2d ', 'webgl3', 'webkit-3d', 'constructor', 'toString'];
        \\  for (const kind of [...missing, ...unknown]) {
        \\    const canvas = document.createElement('canvas');
        \\    for (const args of [[kind], [kind, undefined], [kind, null], [kind, {}], [kind, { alpha: false, failIfMajorPerformanceCaveat: true }]])
        \\      same('getContext(' + args.map(a => JSON.stringify(a)).join() + ')', () => canvas.getContext(...args), null);
        \\    // The question leaves the canvas as it was: it has no context, and can have the one that Crane has.
        \\    const context = canvas.getContext('2d');
        \\    same('2d after ' + kind, () => context instanceof CanvasRenderingContext2D && context.canvas === canvas, true);
        \\    same(kind + ' beside 2d', () => canvas.getContext(kind), null);
        \\    same('2d again after ' + kind, () => canvas.getContext('2d'), context);
        \\  }
        \\  // The kind of an OffscreenCanvas is an enumeration: a kind that Crane has not is null there too, an unknown one a TypeError.
        \\  for (const kind of ['webgl', 'webgl2', 'bitmaprenderer', 'webgpu']) {
        \\    const canvas = new OffscreenCanvas(2, 2);
        \\    same('offscreen, ' + kind, () => canvas.getContext(kind), null);
        \\    const context = canvas.getContext('2d');
        \\    same('offscreen, 2d after ' + kind, () => context instanceof OffscreenCanvasRenderingContext2D, true);
        \\    same('offscreen, ' + kind + ' beside 2d', () => canvas.getContext(kind), null);
        \\  }
        \\  for (const kind of unknown) same('offscreen, ' + kind, () => new OffscreenCanvas(2, 2).getContext(kind), 'TypeError');
        \\  return failures.join('\n');
        \\})()
    );
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("", said);
}

test "getContext answers null for a kind of context that Crane does not have, and for an unknown one (GitHub #166)" {
    try helpers.onFreshThread(kinds);
}
