//! A tab's session history has an end (GitHub #1890): it keeps a hundred steps, and with each new one the oldest goes, with its entries' state, form data and
//! nested histories. HTML has no number: Chrome 160 and Firefox 162 keep 50, Safari 27.3 keeps 100.
//!
//! Of a page that has more than half of the steps the one behind its first goes, as HTML 7.2.5 has it for a page's own ("user agents must remove the entry
//! immediately after the first entry for that Document object"): one that adds a step with everything it shows does not take away the way back to the page
//! before it. (Chrome takes the steps first that a page has added without the user; Firefox and Safari take the oldest.)

const std = @import("std");
const testing = std.testing;
const joint = @import("html_core").navigation.joint_history;
const JointHistory = joint.JointHistory;

const top: u64 = 1;
const frame: u64 = 2;
const origin = "http://x.test";
const most = 100;

/// `navigable` goes to `path`, as the traversal queue has it: listed, applied, and what it left behind let go of.
fn goTo(h: *JointHistory, navigable: u64, path: []const u8) !joint.ListedCrossDocument {
    const allocator = testing.allocator;
    const url = try std.fmt.allocPrint(allocator, origin ++ "/{s}", .{path});
    defer allocator.free(url);
    const listed = try h.listCrossDocument(navigable, url, null, origin, .push, null);
    h.holdAllViews();
    h.beginApply(7, listed.step);
    h.setCurrentEntry(navigable, listed.entry);
    if (navigable == top) _ = h.leaveWithDocument(&.{frame});
    h.endApply(7);
    h.releaseAllViews();
    return listed;
}

fn expectSteps(h: *JointHistory, length: u32, index: u32) !void {
    const script = h.historyView(top);
    try testing.expectEqual(length, script.length);
    try testing.expectEqual(index, script.index);
    try testing.expectEqual(length, h.lengthAndIndex().length);
}

fn expectAt(h: *JointHistory, navigable: u64, delta: i64, path: []const u8) !void {
    const step = h.stepByDelta(delta) orelse return error.NoSuchStep;
    const entry = h.entryAt(navigable, step) orelse return error.NoEntry;
    try testing.expectEqualStrings(path, entry.url[origin.len + 1 ..]);
}

test "a tab keeps a hundred steps, and with each new page the oldest goes" {
    var h: JointHistory = .init(testing.allocator);
    defer h.deinit();
    try h.addInitialEntry(top, origin ++ "/0", null, origin);
    const first = h.currentEntry(top).?.id;
    var path: [16]u8 = undefined;
    for (1..most) |i| try testing.expect(!(try goTo(&h, top, try std.fmt.bufPrint(&path, "{d}", .{i}))).removed);
    try expectSteps(&h, most, most - 1);
    try expectAt(&h, top, 1 - most, "0");
    try testing.expect(h.stepOfRecord(first) != null);

    // The next one takes the place of the first, which is gone for whoever has it by its id.
    for (most..most + 150) |i| {
        try testing.expect((try goTo(&h, top, try std.fmt.bufPrint(&path, "{d}", .{i}))).removed);
        try expectSteps(&h, most, most - 1);
        try expectAt(&h, top, 1 - most, try std.fmt.bufPrint(&path, "{d}", .{i + 1 - most}));
        try testing.expectEqual(null, h.stepByDelta(-most));
    }
    try testing.expectEqual(null, h.stepOfRecord(first));
    try testing.expectEqual(null, h.entryById(first));
    try testing.expectEqual(most, h.entries.len());
    var list: std.ArrayList(joint.NavigationEntry) = .empty;
    defer list.deinit(testing.allocator);
    try testing.expectEqual(most - 1, try h.navigationEntries(testing.allocator, &list));
    try testing.expectEqual(most, list.items.len);
}

test "a page that adds a step with everything it shows loses those behind its first, and the way back to the page before it stays" {
    var h: JointHistory = .init(testing.allocator);
    defer h.deinit();
    try h.addInitialEntry(top, origin ++ "/before", null, origin);
    _ = try goTo(&h, top, "page");
    var url: [64]u8 = undefined;
    for (0..250) |i| {
        const nav = try h.navigateSameDocument(top, try std.fmt.bufPrint(&url, origin ++ "/page?{d}", .{i}), .null, .push, null);
        // What the script reads that has just added it.
        const length: u32 = @min(i + 3, most);
        const script = h.historyView(top);
        try testing.expectEqual(joint.LengthAndIndex{ .length = length, .index = length - 1 }, script);
        const done = h.finalizeSameDocument(top, nav.entry, nav.replaces).?;
        try testing.expectEqual(i + 3 > most, done.removed);
        try expectSteps(&h, length, length - 1);
    }
    try expectAt(&h, top, 1 - most, "before");
    try expectAt(&h, top, 2 - most, "page");
    try expectAt(&h, top, 3 - most, "page?152");
    // The navigation API has the same list.
    var entries: std.ArrayListUnmanaged(*joint.Entry) = .empty;
    defer entries.deinit(testing.allocator);
    try testing.expectEqual(most - 1, try h.apiEntries(top, testing.allocator, &entries));
    try testing.expectEqual(most, entries.items.len);

    // Half of them is not more than half: other pages go in the order that they came.
    for (0..50) |_| _ = try goTo(&h, top, "after");
    try expectAt(&h, top, 1 - most, "page");
    try expectAt(&h, top, 2 - most, "page?201");
}

test "the steps of a frame go, and the page that it is in stays with those that are left" {
    var h: JointHistory = .init(testing.allocator);
    defer h.deinit();
    try h.addInitialEntry(top, origin ++ "/before", null, origin);
    _ = try goTo(&h, top, "page");
    try h.addChildInitialEntry(frame, top, origin ++ "/f", null, origin, .{ .place = .{ .frame = 0 } });
    var path: [16]u8 = undefined;
    for (0..250) |i| _ = try goTo(&h, frame, try std.fmt.bufPrint(&path, "f{d}", .{i}));
    try expectSteps(&h, most, most - 1);
    try expectAt(&h, top, 1 - most, "before");
    try expectAt(&h, top, 2 - most, "page");
    try expectAt(&h, frame, 2 - most, "f");
    try expectAt(&h, top, 3 - most, "page");
    try expectAt(&h, frame, 3 - most, "f152");
    try expectAt(&h, top, 0, "page");
    try expectAt(&h, frame, 0, "f249");
    // One entry for the page, and one for each step of its frame.
    try testing.expectEqual(2, h.entryCount(top));
    try testing.expectEqual(most - 1, h.entryCount(frame));

    // They go with the page.
    for (0..most) |_| _ = try goTo(&h, top, "after");
    try expectSteps(&h, most, most - 1);
    try expectAt(&h, top, 1 - most, "after");
    try testing.expectEqual(most, h.entries.len());
    try testing.expectEqual(0, h.entries.nested.count());
}
