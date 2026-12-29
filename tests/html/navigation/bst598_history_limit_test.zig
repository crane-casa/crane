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
const most = joint.max_steps;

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

test "a page that a traversal goes to stays until it is there, whatever is added meanwhile" {
    var h: JointHistory = .init(testing.allocator);
    defer h.deinit();
    try h.addInitialEntry(top, origin ++ "/first", null, origin);
    for (1..most) |_| _ = try goTo(&h, top, "page");
    // Back to the first; the page adds steps until that has come, each listed inside the traversal (HTML "apply the history step" 14.1).
    h.holdAllViews();
    h.beginApply(9, h.stepByDelta(1 - most).?);
    h.setCurrentEntry(top, h.entryAt(top, 0).?.id);
    for (0..3) |_| {
        const nav = try h.navigateSameDocument(top, origin ++ "/page#", .null, .push, null);
        try testing.expect(!h.finalizeSameDocument(top, nav.entry, nav.replaces).?.removed);
    }
    h.endApply(9);
    h.releaseAllViews();
    try testing.expectEqualStrings(origin ++ "/first", h.currentEntry(top).?.url);
    // The next one makes up for it.
    h.setCurrentStep(h.entries.steps.items[h.entries.steps.items.len - 1].step);
    try testing.expect((try goTo(&h, top, "next")).removed);
    try expectSteps(&h, most, most - 1);
}

test "what a frame shows stays, though a way on from it had nothing to show" {
    var h: JointHistory = .init(testing.allocator);
    defer h.deinit();
    try h.addInitialEntry(top, origin ++ "/page", null, origin);
    try h.addChildInitialEntry(frame, top, origin ++ "/f", null, origin, .{});
    _ = try goTo(&h, frame, "shown");
    const shown = h.currentEntry(frame).?.id;
    _ = try goTo(&h, frame, "empty");
    const step = h.current_step;
    h.setCurrentStep(step - 1);
    // Forward again, and the server has no page any more (a 204): the history is at that step, and the frame shows what it did.
    h.beginApply(9, step);
    h.setCurrentEntry(frame, h.entryAt(frame, step).?.id);
    try h.keepActiveEntry(frame, shown);
    h.endApply(9);
    for (0..250) |_| try h.commitSameDocument(top, origin ++ "/page#", .null, .push, null);
    try expectSteps(&h, most, most - 1);
    try testing.expectEqual(shown, h.activeEntry(frame).?.id);
}

test "the activation of a page's document outlives the entry that it was recorded with" {
    var h: JointHistory = .init(testing.allocator);
    defer h.deinit();
    try h.addInitialEntry(top, origin ++ "/page", null, origin);
    const first = h.currentEntry(top).?;
    const id, const state = .{ first.id, first.document_state };
    try h.recordActivation(id, .push, null);
    for (0..20) |_| try h.commitSameDocument(top, origin ++ "/page#", .null, .push, null);
    for (0..most - 20) |_| _ = try goTo(&h, top, "after");
    try testing.expectEqual(null, h.entryById(id));
    try testing.expectEqual(joint.NavigationType.push, h.activationOf(state).?.navigation_type);
}

/// The entry that `navigable` shows at `step`: none where the page that it is in is not shown.
fn shownAt(h: *JointHistory, navigable: u64, step: u32) ?u64 {
    const entry = h.entryAt(navigable, step) orelse return null;
    if (navigable == top) return entry.id;
    const record = h.entries.nestedOf(navigable) orelse return null;
    const container = h.entries.firstOfState(record.document_state) orelse return null;
    const shown = h.entryById(shownAt(h, container.navigable, step) orelse return null).?;
    return if (shown.document_state == record.document_state) entry.id else null;
}

/// Two tabs in which the same happens, and one of which forgets nothing.
const Both = struct {
    few: JointHistory,
    all: JointHistory,
    frames: std.ArrayListUnmanaged(u64) = .empty,
    next_frame: u64 = frame,

    fn deinit(self: *Both) void {
        self.few.deinit();
        self.all.deinit();
        self.frames.deinit(testing.allocator);
    }

    /// The page goes, and its frames with it.
    fn left(self: *Both) void {
        for ([_]*JointHistory{ &self.few, &self.all }) |h| _ = h.leaveWithDocument(self.frames.items);
        self.frames.clearRetainingCapacity();
    }

    fn step(self: *Both, random: std.Random) !void {
        const count = self.frames.items.len;
        const navigable = if (count > 0 and random.boolean()) self.frames.items[random.uintLessThan(usize, count)] else top;
        const push: joint.HistoryHandling = if (random.uintLessThan(u8, 4) == 0) .replace else .push;
        switch (random.uintLessThan(u8, 12)) {
            0, 1, 2 => {
                // (A frame of a frame stays: the page that it was in is one that a script made again with its own.)
                for ([_]*JointHistory{ &self.few, &self.all }) |h| try h.commitDocument(navigable, origin ++ "/page", null, origin, push);
                if (navigable == top) self.left();
            },
            3, 4, 5, 6 => for ([_]*JointHistory{ &self.few, &self.all }) |h| try h.commitSameDocument(navigable, origin ++ "/page#", .null, push, null),
            7, 8 => {
                const steps = self.few.entries.steps.items;
                const to = steps[random.uintLessThan(usize, steps.len)].step;
                const page = self.few.currentEntry(top).?.document_state;
                for ([_]*JointHistory{ &self.few, &self.all }) |h| h.setCurrentStep(to);
                if (self.few.currentEntry(top).?.document_state != page) self.left();
            },
            9, 10 => {
                defer self.next_frame += 1;
                const identity: joint.FrameIdentity = .{ .place = if (random.boolean()) .by_script else .{ .frame = random.uintLessThan(u32, 3) } };
                for ([_]*JointHistory{ &self.few, &self.all }) |h| try h.addChildInitialEntry(self.next_frame, top, origin ++ "/f", null, origin, identity);
                try self.frames.append(testing.allocator, self.next_frame);
            },
            else => if (navigable != top) {
                // (Its steps go too, and the current one may be none for a while: "update for navigable creation/destruction" is another step's.)
                for ([_]*JointHistory{ &self.few, &self.all }) |h| h.removeNavigable(navigable);
                _ = self.frames.swapRemove(std.mem.indexOfScalar(u64, self.frames.items, navigable).?);
            },
        }
    }
};

test "whichever step goes, each that is left shows what it did" {
    for (0..400) |seed| {
        errdefer std.debug.print("\nseed {d}\n", .{seed});
        var prng: std.Random.DefaultPrng = .init(seed);
        const random = prng.random();
        var both: Both = .{ .few = .init(testing.allocator), .all = .init(testing.allocator) };
        defer both.deinit();
        both.few.most_steps = random.intRangeAtMost(u32, 4, 9);
        both.all.most_steps = std.math.maxInt(u32);
        for ([_]*JointHistory{ &both.few, &both.all }) |h| try h.addInitialEntry(top, origin ++ "/", null, origin);
        var list: std.ArrayList(joint.NavigationEntry) = .empty;
        defer list.deinit(testing.allocator);
        var known: std.ArrayList(u64) = .empty;
        defer known.deinit(testing.allocator);
        for (0..60) |_| {
            const made_before = both.few.next_id;
            try both.step(random);
            const steps = both.few.entries.steps.items;
            try testing.expect(steps.len <= both.few.most_steps);
            try testing.expectEqual(both.all.current_step, both.few.current_step);
            for (steps) |of| {
                try testing.expectEqual(shownAt(&both.all, top, of.step), shownAt(&both.few, top, of.step));
                for (both.frames.items) |navigable| try testing.expectEqual(shownAt(&both.all, navigable, of.step), shownAt(&both.few, navigable, of.step));
                for (both.few.entries.nested.keys()) |navigable| if (shownAt(&both.few, navigable, of.step)) |shown| try testing.expectEqual(shownAt(&both.all, navigable, of.step), shown);
            }
            // A client's list: what it had of it, in that order, and what is new.
            _ = try both.few.navigationEntries(testing.allocator, &list);
            var next: usize = 0;
            for (list.items) |entry| {
                if (entry.id >= made_before) continue;
                while (next < known.items.len and known.items[next] != entry.id) next += 1;
                try testing.expect(next < known.items.len or known.items.len == 0);
            }
            known.clearRetainingCapacity();
            for (list.items) |entry| try known.append(testing.allocator, entry.id);
        }
    }
}
