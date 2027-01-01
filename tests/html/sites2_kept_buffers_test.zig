//! A page that takes and frees array buffers has the next in the memory of the last (tests/v8/sites2_kept_buffers_test.zig; GitHub #2429). When it rests, that memory goes
//! back at once, also where the C library's allocator may not give its own back yet: that has a hold-off of seconds, which loading the page alone sets off.
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const give_up = @import("give_up");
const memory_release = @import("browser").memory_release;

const mb = 1 << 20;

fn kept() !usize {
    const counters = try h.engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |counter| if (std.mem.eql(u8, counter.name, "kept_buffer_bytes")) return @intCast(counter.value);
    return error.NoSuchCounter;
}

fn rests() !void {
    var hold: memory_release.HoldOff = .{ .not_before_ns = .init(std.math.maxInt(i64) / 2) };
    const page = try h.Page.open();
    defer page.close();
    const loop = page.browser.event_loop orelse return error.NoEventLoop;
    loop.memory_gate = .{ .hold = &hold };
    try page.run("TestUtils.gc();");
    // Six of 1 MB, which are dropped together, and transferred: each is freed at once.
    try page.run("{ const all = []; for (let i = 0; i < 6; i++) all.push(new Uint8Array(1 << 20).fill(1)); for (const b of all) structuredClone(b.buffer, { transfer: [b.buffer] }); } TestUtils.gc();");
    try testing.expect(try kept() >= 4 * mb);
    const deadline: give_up.Deadline = .default();
    while (try kept() != 0) {
        if (deadline.expired()) return error.ThePageRestsAndItsBuffersStay;
        _ = try page.browser.runEventLoopBlocking(20);
    }
    try testing.expectEqual(@as(u64, 0), loop.memory_gate.count());
}

test "a page that rests keeps no memory of the array buffers that it dropped, whatever the C library's allocator waits for" {
    try h.onFreshThread(rests);
}
