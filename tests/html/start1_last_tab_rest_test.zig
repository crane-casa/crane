//! A Browser whose last tab closed gives back what its pages held (GH #138), with a full collection of the engine's heap - once it has had
//! nothing to do for a moment, not at once. A client that takes a tab for each page it reads closes the last one and opens the next, or ends the
//! browser context with it, and paid for a collection each time: a tenth of all that such a round did (GitHub #1868).
//!
//! - Guarded: no collection between the last tab's close and a tab that is opened right after it.
//! - Guarded: one after the last tab's close when nothing follows.

const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const give_up = @import("give_up");
const browser_mod = @import("browser");
const Browser = browser_mod.Browser;
const BrowserHost = browser_mod.BrowserHost;

/// What the Browser's thread is asked to do, and how many full collections its agent has had by then.
const Asked = struct {
    close: bool = false,
    open: bool = false,
    script: bool = false,
    collections: i64 = 0,
    failed: ?anyerror = null,

    fn run(context: ?*anyopaque, b: *Browser) void {
        const self: *Asked = @ptrCast(@alignCast(context.?));
        self.steps(b) catch |err| {
            self.failed = err;
        };
    }

    fn steps(self: *Asked, b: *Browser) !void {
        var tab: [1]u64 = undefined;
        if (self.script) testing.allocator.free(try b.current_context.?.evaluateScriptToString("document.URL", testing.allocator));
        if (self.close) {
            try testing.expectEqual(1, b.traversableIds(&tab));
            try b.closeTab(tab[0], .{});
        }
        if (self.open) _ = try b.createTab(.{});
        const counters = try engine.diagnosticCounters(testing.allocator);
        defer testing.allocator.free(counters);
        self.collections = for (counters) |c| {
            if (std.mem.eql(u8, c.name, "full_gc_count")) break c.value;
        } else return error.CounterMissing;
    }

    fn of(host: *BrowserHost, asked: Asked) !i64 {
        var it = asked;
        try host.call(&it, run);
        if (it.failed) |err| return err;
        return it.collections;
    }
};

test "a tab opened right after the last one closed has no full collection between them, and a Browser left without a tab has one" {
    const host = try BrowserHost.start(testing.allocator, .{});
    defer host.stop();
    // A page that has run a script: without one there is no heap of the engine's to collect (GitHub #1981).
    const before = try Asked.of(host, .{ .script = true });
    for (0..3) |_| _ = try Asked.of(host, .{ .close = true, .open = true });
    // Each asked for by a task of its own, behind what the last one left queued.
    for (0..5) |_| try testing.expectEqual(before, try Asked.of(host, .{}));

    _ = try Asked.of(host, .{ .close = true });
    const waiting: give_up.Deadline = .default();
    while (waiting.on("the collection of a Browser without a tab")) {
        if (try Asked.of(host, .{}) > before) return;
        // Being asked is work: the Browser rests between two questions.
        std.Io.sleep(testing.io, .fromMilliseconds(500), .awake) catch {};
    }
    return error.NeverCollected;
}
