//! The memory of the array buffers that a page dropped is that of its next ones (GitHub #2429): a page that read one body after the other had the system give it the
//! same pages again for each, 4 KB at a time. At rest it goes back. Counts of page operations: what the system is asked for.
const std = @import("std");
const testing = std.testing;
const test_process = @import("test_process.zig");
const engine = @import("engine");
const v8 = @import("v8");
const ffi = v8.ffi;
const sa = v8.sandbox_allocator;
const hooks = v8.sandbox_allocator_exports;

const mb: usize = 1 << 20;

fn stats() !sa.Stats {
    var out: sa.Stats = .{};
    if (!hooks.v8_test_SandboxAllocator_Stats(&out)) return error.NoSandboxAllocator;
    return out;
}

test "four bodies at a time, one after the other: the first alone are given new memory, and at rest it goes back" {
    var agent: test_process.TestAgent = .{};
    const isolate = try agent.open(.{});
    defer agent.close();
    const top = ffi.v8_ArrayBuffer_New(isolate, 3 * mb) orelse return error.ArrayBufferAllocationFailed;
    defer ffi.v8_ArrayBuffer_Dispose(top);

    for ([_]usize{ mb + 7, 64 * 1024 }) |size| {
        const count = 4 * mb / size;
        var before: sa.Stats = undefined;
        for (0..100) |round| {
            // The first two settle which memory they have.
            if (round == 2) before = try stats();
            var bodies: [64]*ffi.ArrayBuffer = undefined;
            for (bodies[0..count]) |*body| {
                body.* = ffi.v8_ArrayBuffer_New(isolate, size) orelse return error.ArrayBufferAllocationFailed;
                const data: [*]u8 = @ptrCast(ffi.v8_ArrayBuffer_Data(body.*).?);
                try testing.expect(data[0] == 0 and data[size - 1] == 0);
                @memset(data[0..size], 0xee);
            }
            for (bodies[0..count]) |body| {
                // (Which frees its bytes at once.)
                ffi.v8_ArrayBuffer_Detach(body);
                ffi.v8_ArrayBuffer_Dispose(body);
            }
        }
        const after = try stats();
        const moved = (after.discards - before.discards) + (after.recommits - before.recommits) + (after.decommits - before.decommits) + (after.grows - before.grows);
        errdefer std.debug.print("{d} page operations for 98 times {d} bodies of {d} bytes\n", .{ moved, count, size });
        // (The process's others may make a few of their own meanwhile.)
        try testing.expect(moved <= 8);
        try testing.expect(after.retained_bytes >= 3 * mb);
    }
    engine.releaseFreedBuffers();
    try testing.expect((try stats()).retained_bytes <= mb);
}
