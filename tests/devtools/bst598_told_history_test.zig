//! A tab's history in the browser's process, where each page has a process of its own (GitHub #691): the page's says what has changed of it, and no more.
//! What the browser holds is what the history is, at every moment; and what is said for one navigation, one pushState() or one title is one entry, however
//! many the tab has.

const std = @import("std");
const testing = std.testing;
const held_tab = @import("devtools").held_tab;
const joint = held_tab.joint_history;
const wire = @import("ipc").wire;
const instruction_count = @import("instruction_count");
const JointHistory = joint.JointHistory;

const top: u64 = 1;
const origin = "http://a.test";

/// A page's process that tells, and the browser's that holds.
const Two = struct {
    history: JointHistory,
    teller: held_tab.Teller = .{},
    held: held_tab.Held = .{},
    arena: std.heap.ArenaAllocator,

    fn init() Two {
        return .{ .history = .init(testing.allocator), .arena = .init(testing.allocator) };
    }

    fn deinit(self: *Two) void {
        self.arena.deinit();
        self.held.deinit(testing.allocator);
        self.teller.deinit(testing.allocator);
        self.history.deinit();
    }

    /// How many entries were said, as they cross.
    fn tell(self: *Two) !usize {
        _ = self.arena.reset(.retain_capacity);
        const arena = self.arena.allocator();
        const change = try self.teller.changeOf(testing.allocator, arena, &self.history) orelse return 0;
        const bytes = try wire.encode(arena, held_tab.HistoryChange, change);
        try self.held.take(testing.allocator, &try wire.decode(bytes, arena, held_tab.HistoryChange));
        return change.entries.len;
    }

    fn expectHeld(self: *Two) !void {
        _ = try self.tell();
        const arena = self.arena.allocator();
        var has = self.held.history(testing.allocator) orelse return error.NoHistory;
        defer has.deinit(testing.allocator);
        var now = try self.history.describe(arena);
        const held = try has.describe(arena);
        // With little room some entries are held without what their pages keep in them; what is held of them is no more than there is room for.
        var all: usize = 0;
        var kept: usize = 0;
        const entries = try arena.dupe(joint.Described, now.entries);
        try testing.expectEqual(entries.len, held.entries.len);
        for (entries, held.entries) |*entry, *its| {
            all += keptIn(entry);
            kept += keptIn(its);
            if (keptIn(entry) == 0 or keptIn(its) != 0) continue;
            entry.state = .null;
            entry.api_state = .undefined;
            entry.persisted_user_state = null;
        }
        const most = self.teller.most_kept;
        if (all > most) now.entries = entries;
        try testing.expect(kept <= most);
        // The numbers of a script's own frames are not told, and may be given again by the tab's next page: a client has heard of none of them.
        try testing.expect(held.next_id <= now.next_id);
        now.next_id = held.next_id;
        for (held.entries) |*its| try testing.expect(its.id < held.next_id);
        var listed: std.ArrayList(joint.NavigationEntry) = .empty;
        defer listed.deinit(testing.allocator);
        _ = try self.history.navigationEntries(testing.allocator, &listed);
        for (listed.items) |*its| try testing.expect(its.id < held.next_id);
        var is: joint.Saved = try .of(testing.allocator, &now);
        defer is.deinit(testing.allocator);
        try testing.expectEqualDeep(try is.describe(arena), held);
    }

    fn keptIn(entry: *const joint.Described) usize {
        var bytes = if (entry.persisted_user_state) |its| its.len else 0;
        for ([_]joint.Described.State{ entry.state, entry.api_state }) |state| switch (state) {
            .string, .bytes => |its| bytes += its.len,
            else => {},
        };
        return bytes;
    }
};

/// What a page, its frames, its scripts and the browser do with a history.
const Tab = struct {
    two: Two,
    random: std.Random,
    frames: std.ArrayListUnmanaged(u64) = .empty,
    next_frame: u64 = 2,
    token: u64 = 1,

    fn deinit(self: *Tab) void {
        self.frames.deinit(testing.allocator);
        self.two.deinit();
    }

    fn any(self: *Tab) u64 {
        const count = self.frames.items.len;
        return if (count > 0 and self.random.boolean()) self.frames.items[self.random.uintLessThan(usize, count)] else top;
    }

    fn state(self: *Tab) !joint.SerializedState {
        return switch (self.random.uintLessThan(u8, 4)) {
            0 => .null,
            1 => .{ .number = self.random.float(f64) },
            2 => .{ .string = try testing.allocator.dupe(u8, "a text") },
            else => .{ .bytes = try testing.allocator.dupe(u8, "\x00\xff bytes") },
        };
    }

    fn left(self: *Tab) void {
        _ = self.two.history.leaveWithDocument(self.frames.items);
        self.frames.clearRetainingCapacity();
    }

    fn step(self: *Tab) !void {
        const h = &self.two.history;
        const random = self.random;
        const navigable = self.any();
        if (h.currentEntry(navigable) == null) return;
        const handling: joint.HistoryHandling = if (random.uintLessThan(u8, 4) == 0) .replace else .push;
        switch (random.uintLessThan(u8, 20)) {
            0, 1, 2 => {
                try h.commitDocument(navigable, origin ++ "/page", @ptrFromInt(random.intRangeAtMost(usize, 1, 40) * 16), origin, handling);
                if (navigable == top) self.left();
            },
            // One that a script has made and that waits to be listed, or is dropped before it is.
            3, 4, 5, 6 => {
                var its = try self.state();
                errdefer its.deinit(testing.allocator);
                const nav = try h.navigateSameDocument(navigable, origin ++ "/page#", its, handling, null);
                if (random.boolean()) try self.two.expectHeld();
                switch (random.uintLessThan(u8, 6)) {
                    0 => {},
                    1 => h.dropPending(navigable),
                    else => _ = h.finalizeSameDocument(navigable, nav.entry, nav.replaces),
                }
            },
            7, 8 => {
                const steps = h.entries.steps.items;
                const to = steps[random.uintLessThan(usize, steps.len)].step;
                const page = h.currentEntry(top).?.document_state;
                self.token += 1;
                h.holdAllViews();
                h.beginApply(self.token, to);
                if (h.entryAt(top, to)) |entry| h.setCurrentEntry(top, entry.id);
                if (random.boolean()) try self.two.expectHeld();
                if (random.uintLessThan(u8, 5) == 0) return h.abandonApply(self.token);
                h.endApply(self.token);
                h.releaseAllViews();
                if (h.currentEntry(top).?.document_state != page) self.left();
            },
            9, 10 => {
                defer self.next_frame += 1;
                const place: joint.FramePlace = if (random.uintLessThan(u8, 3) == 0) .by_script else .{ .frame = random.uintLessThan(u32, 3) };
                try h.addChildInitialEntry(self.next_frame, navigable, origin ++ "/f", null, origin, .{ .name = if (random.boolean()) "a name" else "", .place = place });
                try self.frames.append(testing.allocator, self.next_frame);
            },
            11 => if (navigable != top) {
                h.removeNavigable(navigable);
                _ = self.frames.swapRemove(std.mem.indexOfScalar(u64, self.frames.items, navigable).?);
                if (h.usedStepAtOrBefore(h.current_step)) |used| h.setCurrentStep(used);
            },
            12 => h.recordTitle(if (random.boolean()) "a title" else "another"),
            13 => h.saveScrollPosition(navigable, random.float(f64), 0),
            14 => if (!h.setPersistedUserState(h.currentEntry(navigable).?.id, try testing.allocator.dupe(u8, "typed"))) return error.NoEntry,
            15 => {
                h.recordReload();
                h.recordNavigationEntry(h.currentEntry(navigable).?.id, .typed, origin);
            },
            16 => {
                const document_state = h.currentEntry(navigable).?.document_state;
                h.setInitiator(document_state, origin, if (random.boolean()) origin ++ "/from" else null);
                h.setKeepableResponse(document_state, random.boolean());
                try h.setEntryResource(h.currentEntry(navigable).?.id, "markup");
                try h.setCurrentAboutBaseUrl(navigable, origin ++ "/base");
            },
            17 => if (h.currentEntry(navigable).?.document) |document| h.forgetDocumentWithPolicy(document, if (random.boolean()) .no_referrer else null),
            18 => {
                h.setScrollRestoration(h.currentEntry(navigable).?, random.boolean());
                try h.setCurrentApiState(navigable, try self.state());
            },
            else => if (random.uintLessThan(u8, 8) == 0) {
                _ = h.pruneAllButCurrent();
            },
        }
    }
};

test "what the browser holds is what the history is, whatever becomes of it" {
    for (0..400) |seed| {
        errdefer std.debug.print("\nseed {d}\n", .{seed});
        var prng: std.Random.DefaultPrng = .init(seed);
        var tab: Tab = .{ .two = .init(), .random = prng.random() };
        defer tab.deinit();
        tab.two.history.most_steps = tab.random.intRangeAtMost(u32, 4, 12);
        if (seed % 2 == 1) tab.two.teller.most_kept = tab.random.uintLessThan(usize, 40);
        try tab.two.history.addInitialEntry(top, "about:blank", null, "null");
        for (0..60) |_| {
            try tab.step();
            // (Some changes go together.)
            if (tab.random.uintLessThan(u8, 4) != 0) try tab.two.expectHeld();
        }
    }
}

test "what is said for one navigation, one pushState() or one title is one entry, however many the tab has" {
    var two: Two = .init();
    defer two.deinit();
    const h = &two.history;
    try h.addInitialEntry(top, origin ++ "/", null, origin);
    for (0..joint.max_steps) |_| try h.commitDocument(top, origin ++ "/page", null, origin, .push);
    try testing.expectEqual(joint.max_steps, try two.tell());

    try h.commitDocument(top, origin ++ "/next", null, origin, .push);
    try testing.expectEqual(1, try two.tell());
    h.recordTitle("the next");
    try testing.expectEqual(1, try two.tell());
    h.recordTitle("the next");
    try testing.expectEqual(0, try two.tell());
    h.saveScrollPosition(top, 0, 7);
    try testing.expectEqual(1, try two.tell());

    // As the script makes it, and as it is listed.
    const nav = try h.navigateSameDocument(top, origin ++ "/next#", .null, .push, null);
    try testing.expectEqual(1, try two.tell());
    _ = h.finalizeSameDocument(top, nav.entry, nav.replaces);
    try testing.expectEqual(1, try two.tell());

    // Back, and forward again.
    h.setCurrentStep(h.stepByDelta(-50).?);
    try testing.expectEqual(0, try two.tell());
    try two.expectHeld();
}

/// The instructions of both processes for a new title, in a tab of `count` entries.
fn costOf(count: usize) !u64 {
    var two: Two = .init();
    defer two.deinit();
    const h = &two.history;
    try h.addInitialEntry(top, origin ++ "/", null, origin);
    for (1..count) |_| try h.commitDocument(top, origin ++ "/page", null, origin, .push);
    _ = try two.tell();
    const titles = 20;
    var counter = try instruction_count.Counter.start();
    defer counter.deinit();
    for (0..titles) |i| {
        h.recordTitle(if (i % 2 == 0) "one title" else "another");
        _ = try two.tell();
    }
    return counter.read() / titles;
}

test "each entry that a tab has beside the one that changes costs little of what that one does" {
    const few = try costOf(10);
    const many = try costOf(joint.max_steps);
    const each = (many - few) / (joint.max_steps - 10);
    errdefer std.debug.print("{d} instructions with 10 entries, {d} with {d}: {d} for each more\n", .{ few, many, joint.max_steps, each });
    try testing.expect(each * 12 < few);
}
