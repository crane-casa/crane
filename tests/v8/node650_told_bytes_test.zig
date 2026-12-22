//! node650 (GitHub #650; [ruling node650-8]): what V8 is told a wrapped
//! instance holds counts every part of it that each record has or its state
//! owns when the cache takes the wrapper - wrapper_cache.zig
//! `instanceHeldBytes`.
//!
//! (Lane bind621, GitHub #663: the map slot below is gone - a word of the
//! object's own block names its record - and the word is told in its place.)
//!
//! Until node650 the figure was the instance's slab slot, its generated State
//! block, the cache's record and the internal state blocks its State names,
//! and called itself a floor: NOT counted were the cache's map slot (each
//! record's entry in its realm's map) and the hold cell of each callback an
//! internal state keeps traced (a MutationObserver's callback, a 16-byte cell
//! of the agent's hold slab: v8_wrapper.cpp `HoldCell`); and, added after
//! them, what V8 keeps for the record in memory it counts in none of its own
//! figures: a node for each traced handle, the wrapper's and each such
//! callback's, and the wrapper's entry in its C++ pointer table
//! ([rulings node650-19, node650-20]). A diagnosis console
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

test "node650: V8 is told an object's engine word, each traced callback its state keeps, and what V8 keeps for each handle" {
    const page = try Page.open();
    defer page.close();
    // A hold cell is two words (v8_wrapper.cpp HoldCell's static_assert).
    const hold_cell = 16;
    // The word before the State block that names the object's record
    // (runtime.Instance.engineWord; lane bind621, which it replaced a slot of
    // the realm's map with).
    const engine_word = 8;
    // What V8 keeps for one traced reference: a node of two words, in a block
    // of 256 (4,176 bytes measured).
    const handle_node = 16;
    // What V8 keeps for one wrapper of a C++ object: its entry in the
    // CppHeapPointerTable (v8-internal.h kCppHeapPointerTableEntrySize).
    const table_entry = 8;

    // A MutationObserver keeps its callback traced from the moment it is
    // constructed (DOM 4.3.1 step 1: "set this's callback to callback").
    const observer = try page.told("MutationObserver", "new MutationObserver(() => {})");
    std.debug.print("node650: V8 is told {d} B for a MutationObserver ({d} B before node650)\n", .{ observer.told, observer.parts_before });
    // Two handles: its wrapper's, and its callback's.
    try testing.expect(observer.told >= observer.parts_before + engine_word + table_entry + hold_cell + 2 * handle_node);

    // An Event keeps no callback: its word, and its wrapper's handle and
    // table entry.
    const event = try page.told("Event", "new Event('x')");
    std.debug.print("node650: V8 is told {d} B for an Event ({d} B before node650)\n", .{ event.told, event.parts_before });
    try testing.expect(event.told >= event.parts_before + engine_word + table_entry + handle_node);
    try testing.expect(event.told < event.parts_before + engine_word + table_entry + handle_node + 2 * hold_cell);

    // The figure stays within what a record's byte keeps exactly (Cell.Stamp.
    // held: up to 1,016 bytes) and a multiple of its unit.
    try testing.expect(observer.told <= 1016);
    try testing.expectEqual(@as(usize, 0), observer.told % v8_mod.wrapper_cache_mod.held_unit);
}

test "node650: a traced callback is counted in a state kept inside the State block as in one of its own" {
    // The account reads a State's types (interface_bindings `stateBlocksOf`,
    // `tracedHoldBytes`), and an impl keeps its internal state either in a
    // block of its own or by value in the State (runtime.OwnState). Where it
    // is kept decides whose bytes the state's are - by value, the State
    // block's, counted with it - and nothing about its holds.
    const bindings = v8_mod.interface_bindings;
    const ByPointer = struct { callback: ?protocol.TracedCallback = null, word: u64 = 0 };
    const ByValue = struct {
        pub const embedded_in_state = true;
        word: u64 = 0,
        callback: protocol.TracedCallback = .{ .hold = .{}, .context = null },
        second: ?protocol.TracedHold = null,
    };
    const NoHolds = struct {
        pub const embedded_in_state = true;
        word: u64 = 0,
    };
    const PointerState = runtime.FlattenedState(null, &.{}, struct { _internal: ?*ByPointer = null });
    const ValueState = runtime.FlattenedState(null, &.{}, struct { a: u32 = 0, _internal: ?*ByValue = null });
    const PlainState = runtime.FlattenedState(null, &.{}, struct { _internal: ?*NoHolds = null });

    // A cell is only looked at, never read: any address stands for one.
    var cell: u64 = 0;
    const held: protocol.TracedCallback = .{ .hold = .{ .handle = &cell }, .context = null };

    var pointed: ByPointer = .{ .callback = held };
    var pointer_state = std.mem.zeroes(PointerState);
    pointer_state.own._internal = &pointed;
    const pointer_blocks = comptime bindings.stateBlocksOf(PointerState);
    const one = bindings.tracedHoldBytes(pointer_blocks, &pointer_state);
    try testing.expect(one >= 16);
    try testing.expectEqual(@as(usize, @sizeOf(ByPointer)), bindings.stateBlockBytes(pointer_blocks, &pointer_state));

    const value_blocks = comptime bindings.stateBlocksOf(ValueState);
    var value_state = std.mem.zeroes(ValueState);
    // Made zeroed: it holds nothing yet.
    try testing.expectEqual(@as(usize, 0), bindings.tracedHoldBytes(value_blocks, &value_state));
    value_state._embedded.callback = held;
    try testing.expectEqual(one, bindings.tracedHoldBytes(value_blocks, &value_state));
    value_state._embedded.second = .{ .handle = &cell };
    try testing.expectEqual(2 * one, bindings.tracedHoldBytes(value_blocks, &value_state));
    // Its bytes are the State block's: no block of its own.
    try testing.expectEqual(@as(usize, 0), bindings.stateBlockBytes(value_blocks, &value_state));

    // A state by value that can keep no hold names nothing to look at.
    try testing.expectEqual(@as(usize, 0), (comptime bindings.stateBlocksOf(PlainState)).len);
}
