//! Pictures that a page makes and keeps none of: the collections come while it makes them (GitHub #2732). A canvas of 8 MB was some hundred bytes to the engine, so no
//! collection ever came for one and a page had the pixels of all that it had drawn. What is counted: the full collections, and the bytes that are alive in the
//! Browser's heap after each picture.
const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const helpers = @import("edges_node_holders_helpers.zig");

/// 2,048 by 1,024 pixels.
const each = 8 << 20;
const many = 60;

fn fullCollections() !i64 {
    const read = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(read);
    for (read) |counter| if (std.mem.eql(u8, counter.name, "full_gc_count")) return counter.value;
    return error.NoCounter;
}

fn alive(page: helpers.Page) !usize {
    const stats = (try page.browser.scope.heapEngine()).stats();
    return stats.bytes.live_bytes + stats.general_objects.live_bytes;
}

fn letGoOf(comptime make: []const u8) !void {
    const Run = struct {
        fn exercise() !void {
            const page = try helpers.Page.open();
            defer page.close();
            try page.run(
                \\globalThis.drawn = (canvas) => { const context = canvas.getContext('2d'); context.fillRect(0, 0, 9, 9); context.getImageData(0, 0, 1, 1); return context; };
                \\globalThis.canvas = (width, height) => Object.assign(document.createElement('canvas'), { width, height });
                \\globalThis.source = canvas(2048, 1024); drawn(source);
            );
            const before = try alive(page);
            const collections = try fullCollections();
            var most: usize = 0;
            for (0..many) |_| {
                try page.run(make);
                try page.turn();
                most = @max(most, (try alive(page)) -| before);
            }
            const ran = try fullCollections() - collections;
            errdefer std.debug.print("{s}\n{d} full collections, {d} MB at the most of {d} MB made\n", .{ make, ran, most >> 20, many * each >> 20 });
            // (The short collections take what is as young, and how many of them there are is V8's.)
            try testing.expect(ran >= 1);
            try testing.expect(most < many * each / 2);
        }
    };
    try helpers.onFreshThread(Run.exercise);
}

test "canvases that a page let go of are collected while it makes the next ones" {
    try letGoOf("drawn(canvas(2048, 1024)); 0");
}

test "OffscreenCanvases that a page let go of are collected while it makes the next ones" {
    try letGoOf("drawn(new OffscreenCanvas(2048, 1024)); 0");
}

test "patterns that a page let go of are collected while it makes the next ones" {
    try letGoOf("source.getContext('2d').createPattern(source, 'repeat'); 0");
}

test "ImageBitmaps that a page let go of are collected while it makes the next ones" {
    try letGoOf("createImageBitmap(source); 0");
}

test "the frames that canvases show of OffscreenCanvases are collected with them" {
    try letGoOf("drawn(canvas(2048, 1024).transferControlToOffscreen()); 0");
}
