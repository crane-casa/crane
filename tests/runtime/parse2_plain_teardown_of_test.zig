//! `VTable.plain_teardown` (lane parse2, GitHub #680): whether a node type may be freed without
//! its destruction chain, composed at comptime by `buildVTable` from what every level of its State
//! chain declares on its impl's InternalState. AN ALLOWLIST: the default, for a chain with one
//! level that declares nothing, is pinned - null, the destruction chain. The declarations' own
//! type composes them, base first (runtime names no DOM type).

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");

/// A stand-in for dom.plain_teardown.Level: a name, and a compose that records what it was given.
const FakeLevel = struct {
    name: []const u8,
    /// A state of its own is a block nobody has made for a new object.
    made_later: bool = false,

    pub const Composed = struct {
        names: []const u8,
        kept: []const bool,
        objects: []const usize,
        blocks: []const ?usize,
        size: usize,
        alignment: usize,
    };

    pub fn compose(comptime levels: []const FakeLevel, comptime shape: runtime.PlainTeardownShape) ?Composed {
        comptime {
            var names: []const u8 = "";
            for (levels, shape.blocks) |level, block| {
                if (std.mem.eql(u8, level.name, "never")) return null;
                // A block that is there from the start has to be freed.
                if (block != null and !level.made_later) return null;
                names = names ++ level.name;
            }
            return .{ .names = names, .kept = shape.kept, .objects = shape.objects, .blocks = shape.blocks, .size = shape.size, .alignment = shape.alignment };
        }
    }
};

/// The interface a node's State does not nest: an EventTarget's.
const TargetInternal = struct {
    pub const embedded_in_state = true;
    pub const may_be_absent = true;
    pub const plain_teardown: FakeLevel = .{ .name = "T" };
    listeners: usize = 0,
};
const UndeclaredTargetInternal = struct {
    pub const embedded_in_state = true;
    pub const may_be_absent = true;
    listeners: usize = 0,
};
fn NodeInternal(comptime declared: bool) type {
    return if (declared) struct {
        pub const embedded_in_state = true;
        pub const omits_base_state = true;
        pub const LiveBits = u8;
        pub const plain_teardown: FakeLevel = .{ .name = "N" };
        live: u8 = 0,
        word: usize = 0,
        pub fn liveBits(self: *@This()) *u8 {
            return &self.live;
        }
    } else struct {
        pub const embedded_in_state = true;
        pub const omits_base_state = true;
        pub const LiveBits = u8;
        live: u8 = 0,
        word: usize = 0,
        pub fn liveBits(self: *@This()) *u8 {
            return &self.live;
        }
    };
}
const ElementInternal = struct {
    pub const embedded_in_state = true;
    pub const plain_teardown: FakeLevel = .{ .name = "E" };
    name: usize = 0,
};
const DivInternal = struct {
    pub const plain_teardown: FakeLevel = .{ .name = "D" };
};
const UndeclaredInternal = struct {};
const BlockInternal = struct {
    pub const plain_teardown: FakeLevel = .{ .name = "B" };
    held: usize = 0,
};
const LaterBlockInternal = struct {
    pub const plain_teardown: FakeLevel = .{ .name = "L", .made_later = true };
    held: usize = 0,
};
const NeverInternal = struct {
    pub const plain_teardown: FakeLevel = .{ .name = "never" };
};

fn Own(comptime Internal: type) type {
    return struct { _internal: ?*Internal = null };
}

const TargetState = runtime.FlattenedState(null, &.{}, Own(TargetInternal));
const NodeState = runtime.FlattenedState(TargetState, &.{}, Own(NodeInternal(true)));
const ElementState = runtime.FlattenedState(NodeState, &.{}, Own(ElementInternal));
const DivState = runtime.FlattenedState(ElementState, &.{}, Own(DivInternal));

const delegates = .{};

fn plainOf(comptime State: type) ?*const FakeLevel.Composed {
    const vtable = comptime runtime.buildVTable(&delegates, "Test", State);
    return @ptrCast(@alignCast(vtable.plain_teardown orelse return null));
}

test "every level declares: the declarations compose base first, the level a node's State leaves out among them" {
    const plain = plainOf(DivState) orelse return error.NotPlain;
    try testing.expectEqualStrings("TNED", plain.names);
    // What the State block keeps has a live bit; the level left out and one with no state have none.
    try testing.expectEqualSlices(bool, &.{ false, true, true, false }, plain.kept);
    try testing.expectEqual(@sizeOf(DivState), plain.size);
    try testing.expectEqual(@alignOf(DivState), plain.alignment);
    try testing.expectEqual(@as(usize, 0), plain.objects.len);
    const levels = (comptime runtime.plainTeardownLevels(DivState)) orelse return error.NoLevels;
    try testing.expectEqual(@as(usize, 4), levels.len);
    try testing.expect(comptime levels[0] == DivInternal and levels[3] == TargetInternal);
}

test "the default is the destruction chain: one level that declares nothing, wherever it is, and the type has none" {
    // The most derived level.
    const Undeclared = runtime.FlattenedState(ElementState, &.{}, Own(UndeclaredInternal));
    try testing.expectEqual(null, plainOf(Undeclared));
    comptime std.debug.assert(runtime.plainTeardownLevels(Undeclared) == null);
    // One in the middle.
    const OnUndeclared = runtime.FlattenedState(Undeclared, &.{}, Own(DivInternal));
    try testing.expectEqual(null, plainOf(OnUndeclared));
    // The root.
    const UndeclaredNode = runtime.FlattenedState(TargetState, &.{}, Own(NodeInternal(false)));
    try testing.expectEqual(null, plainOf(runtime.FlattenedState(UndeclaredNode, &.{}, Own(ElementInternal))));
    // The one it leaves out.
    const UndeclaredTarget = runtime.FlattenedState(null, &.{}, Own(UndeclaredTargetInternal));
    const OnUndeclaredTarget = runtime.FlattenedState(UndeclaredTarget, &.{}, Own(NodeInternal(true)));
    try testing.expectEqual(null, plainOf(runtime.FlattenedState(OnUndeclaredTarget, &.{}, Own(ElementInternal))));
    // A hand-written State names no level at all.
    try testing.expectEqual(null, plainOf(struct { base: void = {}, value: u32 = 0 }));
}

test "a level that keeps something outside the State block, or in the generated State's own fields, is no plain level whatever it declares" {
    // Its state is a block of its own, which its teardown frees: the declarations' type is told of it, and says no.
    try testing.expectEqual(null, plainOf(runtime.FlattenedState(ElementState, &.{}, Own(BlockInternal))));
    // A field the generated State keeps beside it.
    const WithField = struct { _internal: ?*DivInternal = null, list: ?*runtime.Instance = null };
    try testing.expectEqual(null, plainOf(runtime.FlattenedState(ElementState, &.{}, WithField)));
    const WithCount = struct { _internal: ?*DivInternal = null, cached_count: usize = 0 };
    try testing.expectEqual(null, plainOf(runtime.FlattenedState(ElementState, &.{}, WithCount)));
    // A mixin's.
    const Mixin = struct { list: ?*runtime.Instance = null };
    try testing.expectEqual(null, plainOf(runtime.FlattenedState(ElementState, &.{Mixin}, Own(DivInternal))));
}

test "where the objects of a chain's [SameObject] attributes are kept is told to the declarations' type" {
    const AnchorState = runtime.FlattenedState(ElementState, &.{}, struct { cached_relList: ?*runtime.Instance = null, cached_relList_generation: u64 = 0, _internal: ?*DivInternal = null });
    const plain = plainOf(AnchorState) orelse return error.NotPlain;
    try testing.expectEqual(@as(usize, 1), plain.objects.len);
    var state: AnchorState = undefined;
    try testing.expectEqual(@intFromPtr(&state.own.cached_relList) - @intFromPtr(&state), plain.objects[0]);
    // Of a level below, counted from the State block's start.
    const OnAnchorState = runtime.FlattenedState(AnchorState, &.{}, Own(DivInternal));
    var derived: OnAnchorState = undefined;
    const below = plainOf(OnAnchorState) orelse return error.NotPlain;
    try testing.expectEqualSlices(usize, &.{@intFromPtr(&derived.base.own.cached_relList) - @intFromPtr(&derived)}, below.objects);
}

test "where a level points at a state in a block of its own is told to the declarations' type: only that knows whether a new object has one" {
    const LaterState = runtime.FlattenedState(ElementState, &.{}, Own(LaterBlockInternal));
    const plain = plainOf(LaterState) orelse return error.NotPlain;
    try testing.expectEqualStrings("TNEL", plain.names);
    var state: LaterState = undefined;
    try testing.expectEqualSlices(?usize, &.{ null, null, null, @intFromPtr(&state.own._internal) - @intFromPtr(&state) }, plain.blocks);
    // The block is not the State's: no live bit says that it is there, and it is no object an attribute answers.
    try testing.expectEqualSlices(bool, &.{ false, true, true, false }, plain.kept);
    try testing.expectEqual(@as(usize, 0), plain.objects.len);
    // Of a level below, counted from the State block's start.
    const OnLaterState = runtime.FlattenedState(LaterState, &.{}, Own(DivInternal));
    var derived: OnLaterState = undefined;
    const below = plainOf(OnLaterState) orelse return error.NotPlain;
    try testing.expectEqualStrings("TNELD", below.names);
    try testing.expectEqualSlices(?usize, &.{ null, null, null, @intFromPtr(&derived.base.own._internal) - @intFromPtr(&derived), null }, below.blocks);
    // Beside a field nobody declared it changes nothing.
    const WithField = struct { _internal: ?*LaterBlockInternal = null, list: ?*runtime.Instance = null };
    try testing.expectEqual(null, plainOf(runtime.FlattenedState(ElementState, &.{}, WithField)));
}

test "the declarations' own type may still answer no" {
    try testing.expectEqual(null, plainOf(runtime.FlattenedState(ElementState, &.{}, Own(NeverInternal))));
}

test "a scope's allocator is its own, whatever object names it, and never another heap's" {
    // What Node's and Element's construction assert of the allocator each node is made with
    // (runtime.isScopeAllocator): one comparison for the scope's own.
    var plain_scope = runtime.BrowserScope.init(testing.allocator);
    defer plain_scope.deinit();
    try testing.expect(plain_scope.isGeneralAllocator(testing.allocator));
    var other_heap: std.heap.ArenaAllocator = .init(testing.allocator);
    defer other_heap.deinit();
    try testing.expect(!plain_scope.isGeneralAllocator(other_heap.allocator()));
    // The same object behind another vtable is another allocator.
    var renamed = testing.allocator;
    const vtable = renamed.vtable.*;
    renamed.vtable = &vtable;
    try testing.expect(!plain_scope.isGeneralAllocator(renamed));

    var scope = runtime.BrowserScope.init(testing.allocator);
    defer scope.deinit();
    const engine = scope.heapEngine() catch return error.SkipZigTest;
    const cache = try engine.attachAgent();
    defer engine.detachAgent(cache);
    scope.useGeneralAllocator(cache.allocator());
    // Its own; the shared path over the same heap, and a second agent's.
    try testing.expect(scope.isGeneralAllocator(cache.allocator()));
    try testing.expect(scope.isGeneralAllocator(runtime.heap.general.allocatorOf(engine)));
    const second = try engine.attachAgent();
    defer engine.detachAgent(second);
    try testing.expect(scope.isGeneralAllocator(second.allocator()));
    // Another Browser's, and the host's.
    var other = runtime.BrowserScope.init(testing.allocator);
    defer other.deinit();
    try testing.expect(!scope.isGeneralAllocator(runtime.heap.general.allocatorOf(try other.heapEngine())));
    try testing.expect(!scope.isGeneralAllocator(testing.allocator));
}
