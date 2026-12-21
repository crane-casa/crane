//! `VTable.node_steps` (lane ins653, GitHub #653/#676, [ruling ins653-2]): a node type's DOM
//! steps, composed at comptime by `buildVTable` from every level of its State chain whose impl's
//! InternalState declares `pub const node_steps`, BASE FIRST, through the declaration's own
//! type's `compose` (runtime names no DOM type). The DEFAULT is pinned: a chain with no
//! declaration gets null, so the DOM's dispatch calls nothing for it.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");

/// A stand-in for dom.node_steps.Steps: one field, and a compose that records the order.
const FakeSteps = struct {
    names: []const u8 = "",

    pub fn compose(comptime levels: []const FakeSteps) FakeSteps {
        comptime {
            var names: []const u8 = "";
            for (levels) |level| names = names ++ level.names;
            return .{ .names = names };
        }
    }
};

const NodeInternal = struct {
    pub const node_steps: FakeSteps = .{ .names = "N" };
};
const ElementInternal = struct { value: u32 = 0 };
const MediaInternal = struct {
    pub const node_steps: FakeSteps = .{ .names = "M" };
};
const VideoInternal = struct {
    pub const node_steps: FakeSteps = .{ .names = "V" };
};

const NodeState = runtime.FlattenedState(null, &.{}, struct { _internal: ?*NodeInternal = null });
const PlainNodeState = runtime.FlattenedState(null, &.{}, struct { _internal: ?*ElementInternal = null });
const ElementState = runtime.FlattenedState(PlainNodeState, &.{}, struct { _internal: ?*ElementInternal = null });
const MediaState = runtime.FlattenedState(ElementState, &.{}, struct { _internal: ?*MediaInternal = null });
const VideoState = runtime.FlattenedState(MediaState, &.{}, struct { _internal: ?*VideoInternal = null });
const OnNodeState = runtime.FlattenedState(NodeState, &.{}, struct { _internal: ?*VideoInternal = null });

const delegates = .{};

fn stepsOf(comptime State: type) ?*const FakeSteps {
    const vtable = comptime runtime.buildVTable(&delegates, "Test", State);
    const steps = vtable.node_steps orelse return null;
    return @ptrCast(@alignCast(steps));
}

test "a chain with no node_steps declaration gets none" {
    try testing.expectEqual(@as(?*const FakeSteps, null), stepsOf(ElementState));
    try testing.expectEqual(@as(?*const FakeSteps, null), stepsOf(PlainNodeState));
    try testing.expectEqual(@as(usize, 0), comptime runtime.nodeStepsLevels(ElementState).len);
}

test "one declaring level is used as it is" {
    try testing.expectEqualStrings("M", stepsOf(MediaState).?.names);
}

test "two or more declaring levels compose base first" {
    try testing.expectEqualStrings("MV", stepsOf(VideoState).?.names);
    try testing.expectEqualStrings("NV", stepsOf(OnNodeState).?.names);
    // nodeStepsLevels lists them most derived first.
    const levels = comptime runtime.nodeStepsLevels(VideoState);
    try testing.expectEqual(@as(usize, 2), levels.len);
    try testing.expect(levels[0] == VideoInternal and levels[1] == MediaInternal);
}
