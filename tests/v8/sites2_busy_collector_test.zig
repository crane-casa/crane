//! The array buffers that a page drops bring their young collections whenever V8 gives the dead ones back (GitHub #2563). It does on a thread of its own. Where other work
//! of the machine kept that waiting they went in the middle of what the page made next, and who counts that for the next collection (young_rounds.zig `Buffers`) took
//! it for nothing: a young collection came for every 7 or 8 MB in place of 4, and V8's own full ones between them.
//!
//! Here V8's threads are kept busy while a collection runs and while the page makes its next three buffers, and have their turn then.
const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const give_up = @import("give_up");
const v8 = @import("v8");
const ffi = v8.ffi;
const Page = @import("evt657_page.zig").Page;
const ok = @import("evt657_page.zig").ok;

/// What the buffers of the process hold, the dead that nobody has given back among them.
fn held() !u64 {
    var stats: v8.sandbox_allocator.Stats = .{};
    if (!v8.sandbox_allocator_exports.v8_test_SandboxAllocator_Stats(&stats)) return error.NoSandboxAllocator;
    return stats.live_bytes;
}

/// A task that makes a buffer of 1 MB and drops it, and the turn behind it. Whether a young collection came of it.
fn collects(page: *Page) !bool {
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(page.agent));
    const before = ffi.v8_Debug_MinorGCCount(isolate);
    try ok(page.realm, "{ const b = new Uint8Array(1 << 20); b[b.length - 1] = 1; } 'ok'");
    while (engine.runEngineTasks(page.agent)) {}
    return ffi.v8_Debug_MinorGCCount(isolate) != before;
}

test "the array buffers that a page drops bring a young collection for every 4 MB, whenever V8 has given the last ones back" {
    var page = try Page.make();
    defer page.end();
    while (engine.runEngineTasks(page.agent)) {}
    for (0..20) |_| _ = try collects(&page);
    // counted wait: it waits for nothing by the number of its rounds, each of which has one collection while V8's threads are busy.
    for (0..5) |round| {
        var with_dead: u64 = 0;
        const workers = ffi.v8_test_Platform_OccupyWorkers();
        {
            defer ffi.v8_test_Platform_FreeWorkers(workers);
            // counted wait: a task is 1 MB, and a page that has no collection for 64 of them is the failure.
            for (0..64) |_| {
                if (try collects(&page)) break;
            } else return error.NoCollection;
            with_dead = try held();
            for (0..3) |_| if (try collects(&page)) return error.TheNextCameTooSoon;
        }
        // Three are new, and the dead ones go now.
        const waiting: give_up.Deadline = .default();
        while (try held() > with_dead) {
            if (!waiting.on("V8 to give back what its collection found dead")) return error.TestConditionNeverCame;
            try std.Thread.yield();
        }
        errdefer std.debug.print("round {d}: no collection at the fourth buffer\n", .{round});
        try testing.expect(try collects(&page));
    }
}
