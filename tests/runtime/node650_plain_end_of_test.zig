//! `VTable.ends_plainly` (GitHub #650): whether an object that is no node, dead, has nothing to end - composed at comptime
//! by `buildVTable` from what every level of its State chain answers of itself. AN ALLOWLIST: the default, for a chain with
//! one level that answers nothing, is pinned - null, the destruction chain - and so is what a level may not keep and still
//! be asked.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");

/// The root of the chain: a word of its own state, and one of its generated fields.
const RootInternal = struct {
    pub const embedded_in_state = true;
    held: usize = 0,

    pub fn endsPlainly(state: anytype) bool {
        return state._embedded.held == 0 and state.own.name == 0;
    }
};
const RootState = runtime.FlattenedState(null, &.{}, struct { name: usize = 0, _internal: ?*RootInternal = null });

/// A level above it, kept by value.
const DerivedInternal = struct {
    pub const embedded_in_state = true;
    kept: usize = 0,

    pub fn endsPlainly(state: anytype) bool {
        return state._embedded.kept == 0;
    }
};
/// One with no state.
const EmptyInternal = struct {
    pub fn endsPlainly(_: anytype) bool {
        return true;
    }
};
/// One that holds something, and says how it is let go of.
const HoldingInternal = struct {
    pub const embedded_in_state = true;
    hold: ?*u32 = null,

    pub fn endsPlainly(_: anytype) bool {
        return true;
    }

    pub fn letGo(state: anytype) void {
        if (state._embedded.hold) |ended| ended.* += 1;
        state._embedded.hold = null;
    }
};
const SilentInternal = struct {
    pub const embedded_in_state = true;
    kept: usize = 0,
};
/// One that keeps its state in a block of its own, made when something needs it.
const BlockInternal = struct {
    kept: usize = 0,

    pub fn endsPlainly(state: anytype) bool {
        return state.own._internal == null;
    }
};

fn Own(comptime Internal: type) type {
    return struct { _internal: ?*Internal = null };
}

const DerivedState = runtime.FlattenedState(RootState, &.{}, Own(DerivedInternal));
const LeafState = runtime.FlattenedState(DerivedState, &.{}, Own(EmptyInternal));

const delegates = .{};

fn vtableOf(comptime State: type) *const runtime.VTable {
    return &struct {
        const vtable = runtime.buildVTable(&delegates, "Test", State);
    }.vtable;
}

/// What the type's answer is of `state`, or an error for a type with none.
fn ends(comptime State: type, state: *State) !bool {
    const vtable = vtableOf(State);
    const answer = vtable.ends_plainly orelse return error.NoAnswer;
    var instance: runtime.Instance = .{ .vtable = vtable, .state = @ptrCast(state), .ctx = undefined };
    return answer(&instance, null);
}

test "node650: a type every level answers for has nothing to end when each of them says so" {
    var root = std.mem.zeroes(RootState);
    try testing.expect(try ends(RootState, &root));
    root._embedded.held = 1;
    try testing.expect(!try ends(RootState, &root));
    root._embedded.held = 0;
    root.own.name = 1;
    try testing.expect(!try ends(RootState, &root));

    // Of a level above, each answers for its own words, wherever they are in the block.
    var leaf = std.mem.zeroes(LeafState);
    try testing.expect(try ends(LeafState, &leaf));
    leaf.base._embedded.kept = 1;
    try testing.expect(!try ends(LeafState, &leaf));
    leaf.base._embedded.kept = 0;
    leaf.base.base.own.name = 1;
    try testing.expect(!try ends(LeafState, &leaf));
    leaf.base.base.own.name = 0;
    try testing.expect(try ends(LeafState, &leaf));
}

test "node650: what a level holds is let go of once every level has said yes, and stays with a no of any" {
    const Holding = runtime.FlattenedState(RootState, &.{}, Own(HoldingInternal));
    const Above = runtime.FlattenedState(Holding, &.{}, Own(DerivedInternal));
    var ended: u32 = 0;
    var state = std.mem.zeroes(Above);
    state.base._embedded.hold = &ended;
    // The no of the level above it, and of the one below.
    state._embedded.kept = 1;
    try testing.expect(!try ends(Above, &state));
    state._embedded.kept = 0;
    state.base.base.own.name = 1;
    try testing.expect(!try ends(Above, &state));
    try testing.expectEqual(@as(u32, 0), ended);
    try testing.expect(state.base._embedded.hold != null);
    state.base.base.own.name = 0;
    try testing.expect(try ends(Above, &state));
    try testing.expectEqual(@as(u32, 1), ended);
    try testing.expectEqual(null, state.base._embedded.hold);
}

test "node650: the default is the destruction chain: one level that answers nothing, wherever it is, and the type has no answer" {
    const Silent = runtime.FlattenedState(RootState, &.{}, Own(SilentInternal));
    try testing.expectEqual(null, vtableOf(Silent).ends_plainly);
    try testing.expectEqual(null, vtableOf(runtime.FlattenedState(Silent, &.{}, Own(EmptyInternal))).ends_plainly);
    const SilentRoot = runtime.FlattenedState(null, &.{}, Own(SilentInternal));
    try testing.expectEqual(null, vtableOf(runtime.FlattenedState(SilentRoot, &.{}, Own(DerivedInternal))).ends_plainly);
    // A hand-written State names no level at all.
    try testing.expectEqual(null, vtableOf(struct { base: void = {}, value: u32 = 0 }).ends_plainly);
}

test "node650: a level with a block of its own answers for an object that never needed one, and a type with a mixin's fields is never asked" {
    const Blocked = runtime.FlattenedState(RootState, &.{}, Own(BlockInternal));
    var state = std.mem.zeroes(Blocked);
    try testing.expect(try ends(Blocked, &state));
    var block: BlockInternal = .{};
    state.own._internal = &block;
    try testing.expect(!try ends(Blocked, &state));
    // Of a level above it too: the block is what the chain frees.
    const Above = runtime.FlattenedState(Blocked, &.{}, Own(DerivedInternal));
    var above = std.mem.zeroes(Above);
    try testing.expect(try ends(Above, &above));
    above.base.own._internal = &block;
    try testing.expect(!try ends(Above, &above));
    above.base.own._internal = null;
    above._embedded.kept = 1;
    try testing.expect(!try ends(Above, &above));
    const Mixin = struct { list: ?*runtime.Instance = null };
    try testing.expectEqual(null, vtableOf(runtime.FlattenedState(RootState, &.{Mixin}, Own(EmptyInternal))).ends_plainly);
}

/// What `runtime.HoldsNothing` answers for: values, a text that is another's, and what its impl keeps in the State.
const ValuesInternal = struct {
    pub const embedded_in_state = true;
    limit: f64 = 0,
    at: ?u32 = null,
    corners: [2]struct { x: f64, y: f64 } = @splat(.{ .x = 0, .y = 0 }),

    pub const endsPlainly = runtime.HoldsNothing(&.{"label"}).endsPlainly;
};
/// One whose impl keeps a block now and then, beside values.
const SeldomInternal = struct {
    extra: u32 = 0,

    pub const endsPlainly = runtime.HoldsNothing(&.{}).endsPlainly;
};

test "node650: a level of values holds nothing, whatever they are" {
    const Kind = enum { one, two };
    const Values = runtime.FlattenedState(null, &.{}, struct { label: []const u8 = "", ratio: f64 = 0, kind: Kind = .one, on: bool = false, _internal: ?*ValuesInternal = null });
    var values = std.mem.zeroes(Values);
    values.own = .{ .label = "somebody else's", .ratio = 3, .kind = .two, .on = true };
    values._embedded = .{ .limit = 5, .at = 7 };
    try testing.expect(try ends(Values, &values));
    const Seldom = runtime.FlattenedState(Values, &.{}, struct { count: u32 = 0, _internal: ?*SeldomInternal = null });
    var seldom = std.mem.zeroes(Seldom);
    try testing.expect(try ends(Seldom, &seldom));
    var extra: SeldomInternal = .{};
    seldom.own._internal = &extra;
    try testing.expect(!try ends(Seldom, &seldom));
}
