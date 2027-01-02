//! What V8 is told a canvas's context, a CanvasPattern and an ImageBitmap hold counts their pixels (GitHub #2732). They were as small as an empty object to it: a page that
//! drew on one canvas after the other and kept none had the pixels of all. Counts only: what is told, as they come, change hands and go.
const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const v8 = @import("v8");
const fixture = @import("evt657_page.zig");

const mb = 1 << 20;

const Told = struct {
    isolate: *v8.ffi.Isolate,
    before: isize,

    fn from(isolate: *v8.ffi.Isolate) Told {
        return .{ .isolate = isolate, .before = now(isolate) };
    }

    fn now(isolate: *v8.ffi.Isolate) isize {
        return @intCast(v8.ffi.v8_Debug_WrappedInstanceBytes(isolate, false));
    }

    /// In MB, to the nearest.
    fn more(self: Told) isize {
        return @divFloor(now(self.isolate) - self.before + mb / 2, mb);
    }
};

/// What is done, and what V8 has been told of from the table's beginning on, in MB. (A megapixel is four.)
const Step = struct { []const u8, isize };

fn collect(agent: ?*anyopaque) void {
    engine.requestGarbageCollection(@ptrCast(@alignCast(agent.?)));
}

fn goThrough(steps: []const Step) !void {
    var page = try fixture.Page.make();
    defer page.end();
    const isolate = v8.ffi.v8_Isolate_GetCurrent() orelse return error.NoIsolate;
    try fixture.ok(page.realm,
        \\globalThis.canvas = (width, height, options) => { const made = document.createElement('canvas'); made.width = width; made.height = height; return made.getContext('2d', options); };
        \\globalThis.offscreen = (width, height) => new OffscreenCanvas(width, height).getContext('2d');
        \\globalThis.drawn = (context) => { context.fillRect(0, 0, 9, 9); context.getImageData(0, 0, 1, 1); return context; };
        \\'ok'
    );
    const told: Told = .from(isolate);
    var off: usize = 0;
    for (steps, 1..) |step, nth| {
        var script: [300]u8 = undefined;
        try fixture.ok(page.realm, try std.fmt.bufPrint(&script, "{s}; 'ok'", .{step[0]}));
        // (What the step has left for nobody goes first.)
        for (0..2) |_| try engine.runInRealm(page.realm, collect, page.agent);
        const more = told.more();
        if (more == step[1]) continue;
        std.debug.print("{d}: after {s}: {d} MB, and not {d}\n", .{ nth, step[0], more, step[1] });
        off += 1;
    }
    try testing.expectEqual(0, off);
}

test "V8 is told of the pixels of a canvas while they are there" {
    try goThrough(&.{
        .{ "globalThis.one = canvas(1024, 1024)", 0 },
        // A list, which nobody has asked for the pixels of.
        .{ "one.fillRect(0, 0, 9, 9)", 0 },
        .{ "drawn(one)", 4 },
        .{ "drawn(one)", 4 },
        .{ "one.clearRect(0, 0, 1024, 1024)", 4 },
        .{ "one.canvas.width = 512", 0 },
        .{ "drawn(one)", 2 },
        .{ "one.canvas.width = 512", 2 },
        .{ "globalThis.two = drawn(canvas(1024, 2048))", 10 },
        .{ "two.canvas.height = 0", 2 },
        // Its halves beside its bytes.
        .{ "globalThis.three = drawn(canvas(1024, 1024, { colorType: 'float16' }))", 14 },
        .{ "three.canvas.width = 1; one.canvas.width = 1", 0 },
    });
}

test "V8 is told of the pixels of an OffscreenCanvas, and of an ImageBitmap whoever has it" {
    try goThrough(&.{
        .{ "globalThis.one = offscreen(1024, 1024)", 0 },
        .{ "drawn(one)", 4 },
        // A copy: the canvas has its own still.
        .{ "globalThis.image = one.canvas.transferToImageBitmap()", 8 },
        .{ "globalThis.sent = structuredClone(image, { transfer: [image] })", 8 },
        .{ "globalThis.copied = structuredClone(sent)", 12 },
        .{ "copied.close()", 8 },
        .{ "copied.close(); image.close()", 8 },
        .{ "globalThis.shows = document.createElement('canvas').getContext('bitmaprenderer')", 8 },
        .{ "shows.transferFromImageBitmap(sent)", 8 },
        .{ "shows.transferFromImageBitmap(null)", 4 },
        .{ "one.canvas.width = 1", 0 },
    });
}

test "V8 is told of the picture of a CanvasPattern, which is the pattern's alone" {
    try goThrough(&.{
        .{ "globalThis.one = drawn(canvas(1024, 1024))", 4 },
        .{ "globalThis.pattern = one.createPattern(one.canvas, 'repeat')", 8 },
        // The other canvas's list has the same picture, and no pixels of its own.
        .{ "globalThis.two = canvas(1024, 1024); two.fillStyle = pattern; two.fillRect(0, 0, 9, 9)", 8 },
        .{ "two.getImageData(0, 0, 1, 1)", 12 },
        .{ "one.canvas.width = two.canvas.width = 1", 4 },
    });
}
