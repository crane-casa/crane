//! A weak handle's record is where V8 has it, in the handle's own node, and in no table (GitHub #2448; v8_wrapper.cpp `releaseWeakArm`).
//!
//! A handle can be given back while it is weak, after its finalizer was queued, and in between: V8 has found its object dead and has its
//! callback still to call. V8 calls the callbacks of one collection one after another, and one of them may end others, as a cache that
//! goes ends what it holds. The node has its record then still, by V8's code and by no word of its header's. A Debug build has a table of
//! all records beside that, and stops the process where V8 answers with another one: so each release here asks V8 as well.
//!
//! What this file pins, for a release from another callback of the same collection, of handles before and behind it: nothing is called for
//! a handle that was given back, everything is for one that was not, and no record is left.

const std = @import("std");
const testing = std.testing;
const test_process = @import("test_process.zig");
const v8 = @import("v8");
const ffi = v8.ffi;

const count = 64;

/// What the callback of one handle does with another's.
const Release = enum {
    none,
    /// Its owner goes: the handle is given back.
    dispose,
    /// Its owner wants to hear no more, and keeps the handle.
    disarm,
    disarm_twice,
    /// ... and gives it back after that.
    disarm_and_dispose,
    disarm_twice_and_dispose,
};

const Arm = struct {
    all: *Arms,
    index: usize,
    handle: ?*ffi.Object = null,
    /// Whose it ends when it is called, and how.
    ends: ?usize = null,
    how: Release = .none,
    /// It was given back, or disarmed, by another.
    ended: bool = false,
    unlinked: usize = 0,
    finalized: usize = 0,

    fn release(self: *Arm, how: Release) void {
        const handle = self.handle orelse return;
        switch (how) {
            .none => return,
            .dispose => {},
            .disarm, .disarm_and_dispose => ffi.v8_Global_ClearWeak(@ptrCast(handle)),
            .disarm_twice, .disarm_twice_and_dispose => for (0..2) |_| ffi.v8_Global_ClearWeak(@ptrCast(handle)),
        }
        switch (how) {
            .dispose, .disarm_and_dispose, .disarm_twice_and_dispose => {
                ffi.v8_Object_Dispose(handle);
                self.handle = null;
            },
            else => {},
        }
        self.ended = true;
    }
};

const Arms = struct {
    arms: [count]Arm = undefined,

    fn unlink(data: ?*anyopaque, _: usize) callconv(.c) void {
        const arm: *Arm = @ptrCast(@alignCast(data.?));
        arm.unlinked += 1;
        if (arm.ends) |other| arm.all.arms[other].release(arm.how);
    }

    fn finalize(data: ?*anyopaque, _: usize) callconv(.c) void {
        const arm: *Arm = @ptrCast(@alignCast(data.?));
        arm.finalized += 1;
    }

    /// `count` objects that nobody else has, each with a weak handle: every second one with a callback for V8's first pass alone.
    fn make(self: *Arms, isolate: *ffi.Isolate) !void {
        const scope = ffi.v8_HandleScope_New(isolate);
        defer if (scope) |open| ffi.v8_HandleScope_Dispose(open);
        for (&self.arms, 0..) |*arm, i| {
            arm.* = .{ .all = self, .index = i, .handle = ffi.v8_Object_New(isolate) orelse return error.ObjectCreationFailed };
            if (i % 2 == 0)
                ffi.v8_Global_SetWeakFinalizer(@ptrCast(arm.handle.?), arm, unlink, finalize)
            else
                ffi.v8_Global_SetWeak(@ptrCast(arm.handle.?), arm, unlink);
        }
    }

    fn end(self: *Arms) void {
        for (&self.arms) |*arm| if (arm.handle) |handle| ffi.v8_Object_Dispose(handle);
    }
};

test "rows1: a weak handle that is given back while V8 has its callback still to call is called for no more, and leaves no record" {
    var agent: test_process.TestAgent = .{};
    defer agent.close();
    const isolate = try agent.open(.{});
    const baseline = ffi.v8_Debug_LiveWeakCallbackData();
    for (std.enums.values(Release)) |how| for ([_]bool{ true, false }) |young| {
        errdefer std.debug.print("{t}, {s} collection\n", .{ how, if (young) "young" else "full" });
        var all: Arms = .{};
        try all.make(isolate);
        try testing.expectEqual(baseline + count, ffi.v8_Debug_LiveWeakCallbackData());
        // Each fourth one ends the next but one, which V8 calls later, and the one before it, whose first pass has run: of that one the
        // finalizer waits, or nothing does.
        for (&all.arms, 0..) |*arm, i| if (i % 4 == 1 and i + 2 < count) {
            arm.ends = if (i % 8 == 1) i + 2 else i - 1;
            arm.how = how;
        };
        if (young) ffi.v8_test_Isolate_MinorGC(isolate, 1) else ffi.v8_test_Isolate_CollectWithoutDrain(isolate);
        _ = ffi.v8_Isolate_RunQueuedFinalizers(isolate);
        for (&all.arms) |*arm| {
            errdefer std.debug.print("the {d}th: ended {any}, unlinked {d}, finalized {d}\n", .{ arm.index, arm.ended, arm.unlinked, arm.finalized });
            // (One that was ended first is not called; one that was called first and then ended is finalized no more.)
            try testing.expect(arm.unlinked == 1 or arm.ended and arm.unlinked == 0);
            try testing.expectEqual(@as(usize, @intFromBool(arm.index % 2 == 0 and !arm.ended)), arm.finalized);
        }
        all.end();
        try testing.expectEqual(baseline, ffi.v8_Debug_LiveWeakCallbackData());
        // No callback comes later either.
        ffi.v8_test_Isolate_CollectWithoutDrain(isolate);
        _ = ffi.v8_Isolate_RunQueuedFinalizers(isolate);
        for (&all.arms) |*arm| try testing.expect(arm.unlinked <= 1 and arm.finalized <= 1);
    };
}

test "rows1: a weak handle whose object lives is given back, disarmed and armed again with its record alone" {
    var agent: test_process.TestAgent = .{};
    defer agent.close();
    const isolate = try agent.open(.{});
    const baseline = ffi.v8_Debug_LiveWeakCallbackData();
    var all: Arms = .{};
    const scope = ffi.v8_HandleScope_New(isolate);
    defer if (scope) |open| ffi.v8_HandleScope_Dispose(open);
    const object = ffi.v8_Object_New(isolate) orelse return error.ObjectCreationFailed;
    defer ffi.v8_Object_Dispose(object);
    for (0..3) |round| {
        const handle: *ffi.Object = @ptrCast(ffi.v8_Global_Clone(@ptrCast(object)) orelse return error.NoHandle);
        all.arms[0] = .{ .all = &all, .index = 0, .handle = handle };
        ffi.v8_Global_SetWeak(@ptrCast(handle), &all.arms[0], Arms.unlink);
        ffi.v8_Global_SetWeakFinalizer(@ptrCast(handle), &all.arms[0], Arms.unlink, Arms.finalize);
        try testing.expectEqual(baseline + 1, ffi.v8_Debug_LiveWeakCallbackData());
        // The other handle keeps the object.
        ffi.v8_test_Isolate_CollectWithoutDrain(isolate);
        try testing.expectEqual(@as(usize, 0), all.arms[0].unlinked);
        for (0..round) |_| ffi.v8_Global_ClearWeak(@ptrCast(handle));
        ffi.v8_Object_Dispose(handle);
        try testing.expectEqual(baseline, ffi.v8_Debug_LiveWeakCallbackData());
    }
}
