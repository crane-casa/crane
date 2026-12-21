//! node650 (GitHub #650; [ruling node650-8]): what V8 is told a wrapped
//! instance holds counts every part of it that each record has or its state
//! owns when the cache takes the wrapper - wrapper_cache.zig
//! `instanceHeldBytes`.
//!
//! Until node650 the figure was the instance's slab slot, its generated State
//! block, the cache's record and the internal state blocks its State names,
//! and called itself a floor: NOT counted were the cache's map slot (each
//! record's entry in its realm's map) and the hold cell of each callback an
//! internal state keeps traced (a MutationObserver's callback, a 16-byte cell
//! of the agent's hold slab: v8_wrapper.cpp `HoldCell`). A diagnosis console
//! measured a constructed MutationObserver at about 420 bytes of host memory
//! against 360 told, an Event at about 250 against 224 (2026-12-21,
//! wpt-results/lanes/node650/diag/), and a collector told less waits longer
//! (lesson architecture-a-collector-told-a-tenth-of-an-object-collects-a-
//! tenth-as-often.md).
//!
//! The file shares tests/v8's process: it starts the engine as any file may
//! and makes its own agent per test.

const std = @import("std");
const test_process = @import("test_process.zig");
const testing = std.testing;
const runtime = @import("runtime");
const protocol = @import("engine");
const interfaces = @import("interfaces");
const v8_mod = @import("v8");

const WindowHost = struct {
    fn createGlobalObject(r: runtime.Context, global_this: runtime.JSValue, host: ?*anyopaque) ?*runtime.Instance {
        _ = global_this;
        _ = host;
        return interfaces.Window.init(std.heap.c_allocator, r) catch null;
    }
};

const Reports = struct {
    count: usize = 0,

    fn report(host: ?*anyopaque, info: *const protocol.ErrorInfo) void {
        const self: *Reports = @ptrCast(@alignCast(host.?));
        self.count += 1;
        std.debug.print("reported: {s}\n", .{info.message});
    }

    fn reporter(self: *Reports) protocol.Reporter {
        return .{ .report = report, .host = self };
    }
};

const Page = struct {
    agent: *protocol.Agent,
    realm: runtime.Context,

    fn open() !Page {
        test_process.start();
        const agent = try protocol.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &test_process.no_hooks, .host = null, .allocator = std.heap.c_allocator });
        errdefer protocol.destroyAgent(agent);
        const realm = try protocol.createWindowRealm(&.{
            .agent_cluster_cross_origin_isolated = true,
            .agent = agent,
            .allocator = std.heap.c_allocator,
            .from_snapshot = false,
            .timer = null,
            .origin = "https://node650.test",
            .global_this = .new_window_proxy,
            .create_global_object = WindowHost.createGlobalObject,
        });
        return .{ .agent = agent, .realm = realm };
    }

    fn close(self: Page) void {
        protocol.destroyWindowRealm(self.realm, .global_detached);
        protocol.destroyAgent(self.agent);
    }

    fn evalOwned(self: Page, source: []const u8) !protocol.Owned {
        var reports: Reports = .{};
        const got = try protocol.evaluateClassicScript(self.realm, .{ .utf8 = source }, "", null, reports.reporter());
        try testing.expectEqual(@as(usize, 0), reports.count);
        return got;
    }

    /// What V8 is told the instance behind `expression`'s wrapper holds, and
    /// the part of it the figure counted before node650: the slab slot, the
    /// State block, the cache's record and the State's internal state blocks.
    fn told(self: Page, comptime interface_name: []const u8, comptime expression: []const u8) !struct { told: usize, parts_before: usize } {
        const got = try self.evalOwned("globalThis.kept = " ++ expression ++ "; kept");
        defer got.release();
        const instance = protocol.convertToPlatformObject(self.realm, got.value) orelse return error.NoInstance;
        const bindings = v8_mod.interface_bindings;
        const facts = bindings.wrapperFactsOf(interface_name);
        return .{
            .told = v8_mod.wrapper_cache_mod.instanceHeldBytes(instance),
            .parts_before = runtime.SlabAllocator.slot_bytes + instance.vtable.state_size + @sizeOf(v8_mod.wrapper_cache_mod.Cell) +
                bindings.stateBlockBytes(facts.state_blocks, instance.state),
        };
    }
};

test "node650: V8 is told a record's map slot and each traced callback its state keeps" {
    const page = try Page.open();
    defer page.close();
    // A hold cell is two words (v8_wrapper.cpp HoldCell's static_assert); a
    // map slot is at least a key and a value, a pointer each.
    const hold_cell = 16;
    const map_slot_floor = 16;

    // A MutationObserver keeps its callback traced from the moment it is
    // constructed (DOM 4.3.1 step 1: "set this's callback to callback").
    const observer = try page.told("MutationObserver", "new MutationObserver(() => {})");
    std.debug.print("node650: V8 is told {d} B for a MutationObserver ({d} B before node650)\n", .{ observer.told, observer.parts_before });
    try testing.expect(observer.told >= observer.parts_before + map_slot_floor + hold_cell);

    // An Event keeps no callback: its map slot alone.
    const event = try page.told("Event", "new Event('x')");
    std.debug.print("node650: V8 is told {d} B for an Event ({d} B before node650)\n", .{ event.told, event.parts_before });
    try testing.expect(event.told >= event.parts_before + map_slot_floor);
    try testing.expect(event.told < event.parts_before + map_slot_floor + 2 * hold_cell);

    // The figure stays within what a record's byte can hold (Cell.Stamp.held:
    // up to 2,040 bytes) and a multiple of its unit.
    try testing.expect(observer.told <= 2040);
    try testing.expectEqual(@as(usize, 0), observer.told % v8_mod.wrapper_cache_mod.held_unit);
}
