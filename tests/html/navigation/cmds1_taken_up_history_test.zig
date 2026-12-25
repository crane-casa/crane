//! A frame of a page that is loaded again takes up the session history that the page's frame before it left (joint_history `takeUp`,
//! `HistoryEntries.handOver`), and its own about:blank document, which it stays at, takes the current entry's place in it (GitHub #1297).
//! Listing that entry may not fail, and so the room for it is asked for before anything changes.

const std = @import("std");
const testing = std.testing;
const JointHistory = @import("html_core").navigation.joint_history.JointHistory;

const origin = "http://x.test";
const page: u64 = 1;

/// The page's empty frame is `navigable` from now on.
fn frame(h: *JointHistory, navigable: u64) !void {
    try h.addChildInitialEntry(navigable, page, "about:blank", null, origin, .{ .place = .{ .frame = 0 } });
}

/// The page is loaded again, and its frame `gone` has gone with its document.
fn loadAgain(h: *JointHistory, gone: u64) !void {
    _ = h.leaveWithDocument(&.{gone});
    try h.recordActivation(h.currentEntry(page).?.id, .reload, null);
}

/// A page with an empty frame, 2, that is loaded again.
fn loadedAgain(allocator: std.mem.Allocator) !JointHistory {
    var h = JointHistory.init(allocator);
    errdefer h.deinit();
    try h.addInitialEntry(page, origin ++ "/page", null, origin);
    try frame(&h, 2);
    try loadAgain(&h, 2);
    return h;
}

/// `navigable` stays at its about:blank, the one entry of its history.
fn expectSettled(h: *JointHistory, navigable: u64) !void {
    const own = h.currentEntry(navigable).?.id;
    h.settleInitialDocument(navigable);
    const entry = h.currentEntry(navigable).?;
    try testing.expectEqual(own, entry.id);
    try testing.expect(!entry.pending);
    try testing.expectEqual(entry, h.entryAt(navigable, 0).?);
    try testing.expectEqual(1, h.lengthAndIndex().length);
}

test "the empty frame of a page that is loaded again, and again, has its entry in the place of the one before" {
    var h = try loadedAgain(testing.allocator);
    defer h.deinit();
    for (3..12) |navigable| {
        try frame(&h, navigable);
        try expectSettled(&h, navigable);
        try loadAgain(&h, navigable);
    }
}

test "a frame that finds no memory for the history that it takes up leaves it as it was" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var h = try loadedAgain(failing.allocator());
    defer h.deinit();
    const left = h.entryAt(2, 0).?;
    for (0..64) |allocations| {
        // In place is no way out either.
        failing.fail_index = failing.alloc_index + allocations;
        failing.resize_fail_index = failing.resize_index;
        const taken = frame(&h, 3);
        failing.fail_index = std.math.maxInt(usize);
        failing.resize_fail_index = std.math.maxInt(usize);
        if (taken) |_| {
            try testing.expect(allocations > 0);
            return expectSettled(&h, 3);
        } else |err| try testing.expectEqual(error.OutOfMemory, err);
        try testing.expect(!h.hasNavigable(3));
        try testing.expectEqual(left, h.entryAt(2, 0).?);
        try testing.expectEqual(2, left.navigable);
        try testing.expectEqual(1, h.lengthAndIndex().length);
    }
    return error.NeverTaken;
}
