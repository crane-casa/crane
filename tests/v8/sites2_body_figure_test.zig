//! What V8 is told a Blob, a Response and a Request hold counts their bytes (GitHub #1942). They were a few dozen bytes to it: a page that made and dropped 400 of them of 2 MB
//! held 800 MB. Counts only: what is told.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const fixture = @import("evt657_page.zig");
const v8 = @import("v8");
const wrapper_cache = v8.wrapper_cache_mod;

const mb = 1 << 20;

fn ignore(_: ?*anyopaque, info: *const engine.ErrorInfo) void {
    std.debug.print("reported: {s}\n", .{info.message});
}

/// What V8 is told of `source`'s value, a platform object that the page keeps.
fn told(realm: runtime.Context, source: []const u8) !usize {
    var script: [160]u8 = undefined;
    const got = try engine.evaluateClassicScript(realm, .{ .utf8 = try std.fmt.bufPrint(&script, "globalThis.kept = {s}", .{source}) }, "", null, .{ .report = ignore, .host = null });
    defer got.release();
    return wrapper_cache.instanceHeldBytes(engine.convertToPlatformObject(realm, got.value) orelse return error.NoInstance);
}

test "V8 is told of the bytes of a Blob, a Response and a Request, and once of those that two share" {
    var page = try fixture.Page.make();
    defer page.end();
    const realm = page.realm;
    try fixture.ok(realm, "globalThis.bytes = new Uint8Array(1 << 20); globalThis.whole = new Blob([bytes]); 'ok'");
    var off: usize = 0;
    const Row = struct { []const u8, usize };
    for ([_]Row{
        .{ "whole", 1 },
        .{ "new Blob([bytes, bytes])", 2 },
        .{ "new File([bytes], 'a')", 1 },
        .{ "new Blob([])", 0 },
        // The bytes are the other's.
        .{ "whole.slice(0, 1 << 19)", 0 },
        .{ "new Blob([whole])", 0 },
        .{ "structuredClone(whole)", 0 },
        .{ "new Response(bytes)", 1 },
        .{ "new Response()", 0 },
        .{ "new Request('https://a.test/', { method: 'POST', body: bytes })", 1 },
        // A stream that was made of it has them.
        .{ "(() => { const made = new Response(bytes); made.body; return made; })()", 0 },
        .{ "(() => { const read = new Response(bytes); read.text(); return read; })()", 0 },
    }) |row| {
        const bytes = try told(realm, row[0]);
        if (bytes / mb == row[1] and bytes % mb < 8192) continue;
        std.debug.print("{s}: {d} bytes\n", .{ row[0], bytes });
        off += 1;
    }
    try testing.expectEqual(0, off);
}

test "V8 is told again when the stream of a Response takes its bytes, and when clone() has them put back" {
    var page = try fixture.Page.make();
    defer page.end();
    const realm = page.realm;
    const isolate = v8.ffi.v8_Isolate_GetCurrent() orelse return error.NoIsolate;
    const Told = struct {
        fn now(of: *v8.ffi.Isolate) isize {
            return @intCast(v8.ffi.v8_Debug_WrappedInstanceBytes(of, false));
        }
        /// In MB, to the nearest.
        fn since(of: *v8.ffi.Isolate, before: isize) isize {
            return @divFloor(now(of) - before + mb / 2, mb);
        }
    };
    try fixture.ok(realm, "globalThis.bytes = new Uint8Array(4 << 20); 'ok'");
    const start = Told.now(isolate);
    try fixture.ok(realm, "globalThis.first = new Response(bytes); 'ok'");
    try testing.expectEqual(4, Told.since(isolate, start));
    try fixture.ok(realm, "globalThis.stream = first.body; 'ok'");
    try testing.expectEqual(0, Told.since(isolate, start));
    // The stream has not been read: both have all of them.
    try fixture.ok(realm, "globalThis.second = first.clone(); 'ok'");
    try testing.expectEqual(8, Told.since(isolate, start));
    try fixture.ok(realm, "first.body; second.body; 'ok'");
    try testing.expectEqual(0, Told.since(isolate, start));
    try fixture.ok(realm, "globalThis.third = new Response(bytes); third.arrayBuffer(); 'ok'");
    try testing.expectEqual(0, Told.since(isolate, start));
}
