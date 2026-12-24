//! What a navigable's document reads of the session history - its view - is what
//! one gives that is written whole, from every entry of the history, after each
//! change (GitHub #943). The history writes a view when it is read or held and
//! one of the navigable's own entries has changed; here every view is written
//! after every change, by the definition, and the two are compared.

const std = @import("std");
const testing = std.testing;
const joint = @import("html_core").navigation.joint_history;
const JointHistory = joint.JointHistory;
const Entry = joint.Entry;

const top: u64 = 1;

/// The views, each written whole.
const Whole = struct {
    const View = struct {
        length: u32 = 1,
        index: u32 = 0,
        ids: std.ArrayListUnmanaged(u64) = .empty,
        at: usize = 0,
        current: ?u64 = null,
    };

    /// An entry and the step it has in the history that the documents read.
    const Placed = struct {
        step: u32,
        entry: *Entry,

        fn before(_: void, a: Placed, b: Placed) bool {
            return a.step < b.step;
        }
    };

    views: std.AutoArrayHashMapUnmanaged(u64, View) = .empty,

    fn deinit(self: *Whole) void {
        for (self.views.values()) |*view| view.ids.deinit(testing.allocator);
        self.views.deinit(testing.allocator);
    }

    fn drop(self: *Whole, navigable: u64) void {
        var gone = self.views.fetchSwapRemove(navigable) orelse return;
        gone.value.ids.deinit(testing.allocator);
    }

    /// Every view but the held ones, from every entry of `h`: the history the
    /// documents read is the one that the pending entries will make once they
    /// are listed, each push a step on with the forward history cleared, each
    /// replace in place of its entry. A navigable that has no entry in that one
    /// reads its length, and no entries.
    fn write(self: *Whole, h: *JointHistory) !void {
        const allocator = testing.allocator;
        var arena_state = std.heap.ArenaAllocator.init(allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        var entries: std.ArrayListUnmanaged(*Entry) = .empty;
        var all = h.entries.all();
        while (all.next()) |entry| try entries.append(arena, entry);

        const base = h.viewStep();
        var pushes = false;
        for (entries.items) |entry| pushes = pushes or (entry.pending and entry.pending_push);
        const at = try arena.alloc(?u32, entries.items.len);
        for (entries.items, at) |entry, *step| step.* = if (entry.pending or (pushes and entry.step > base)) null else entry.step;
        var last = base;
        for (entries.items, at) |entry, *step| {
            if (!entry.pending) continue;
            if (entry.pending_push) {
                last += 1;
                step.* = last;
                continue;
            }
            for (entries.items, at) |other, *others| if (other.id == entry.pending_replaces) {
                step.* = others.*;
                others.* = null;
            };
        }

        var steps: std.AutoArrayHashMapUnmanaged(u32, void) = .empty;
        for (at) |step| if (step) |s| try steps.put(arena, s, {});
        const length: u32 = @intCast(@max(1, steps.count()));
        var upto: u32 = 0;
        for (steps.keys()) |s| upto += @intFromBool(s <= last);
        const index = upto -| 1;

        for (h.views.keys()) |navigable| {
            if (h.held.contains(navigable) and self.views.contains(navigable)) continue;
            var own: std.ArrayListUnmanaged(Placed) = .empty;
            for (entries.items, at) |entry, step| if (entry.navigable == navigable) if (step) |s| try own.append(arena, .{ .step = s, .entry = entry });
            std.mem.sort(Placed, own.items, {}, Placed.before);
            const slot = try self.views.getOrPut(allocator, navigable);
            if (!slot.found_existing) slot.value_ptr.* = .{};
            const view = slot.value_ptr;
            view.length = length;
            view.index = index;
            view.ids.clearRetainingCapacity();
            view.at = 0;
            view.current = null;

            // The current entry: the latest pending one; the target of the apply
            // that runs, or the one of the step, or what a traversal left standing
            // in the place of that.
            var pending: ?*Entry = null;
            for (entries.items) |entry| if (entry.pending and entry.navigable == navigable) {
                pending = entry;
            };
            var current: ?*Entry = null;
            if (h.apply) |apply| if (apply.current.get(navigable)) |id| {
                current = h.entryById(id);
            };
            if (current == null) for (own.items) |placed| {
                if (placed.step > last) break;
                if (placed.entry.until) |until| if (base > until) continue;
                current = placed.entry;
            };
            if (h.update_only.get(navigable)) |kept| if (kept.current == if (current) |entry| entry.id else 0) {
                current = h.entryById(kept.entry) orelse current;
            };
            current = pending orelse current;
            const active = current orelse continue;
            view.current = active.id;
            const place = for (own.items, 0..) |placed, i| {
                if (placed.entry == active) break i;
            } else continue;
            var first = place;
            while (first > 0 and std.mem.eql(u8, own.items[first - 1].entry.origin, active.origin)) first -= 1;
            var end = place + 1;
            while (end < own.items.len and std.mem.eql(u8, own.items[end].entry.origin, active.origin)) end += 1;
            for (own.items[first..end]) |placed| try view.ids.append(allocator, placed.entry.id);
            view.at = place - first;
        }
        // Those of navigables that have gone.
        var i: usize = 0;
        while (i < self.views.count()) {
            if (h.views.contains(self.views.keys()[i])) {
                i += 1;
            } else self.drop(self.views.keys()[i]);
        }
    }

    /// What the synchronous steps write of their own document's view while a
    /// traversal holds it (JointHistory.navigateSameDocument).
    fn navigated(self: *Whole, h: *JointHistory, navigable: u64, id: u64, handling: joint.HistoryHandling) !void {
        if (!h.held.contains(navigable)) return;
        const view = self.views.getPtr(navigable) orelse return;
        switch (handling) {
            .push => {
                view.index += 1;
                view.length = view.index + 1;
                if (view.ids.items.len > 0) {
                    view.ids.shrinkRetainingCapacity(view.at + 1);
                    try view.ids.append(testing.allocator, id);
                    view.at += 1;
                }
            },
            .replace => if (view.ids.items.len > 0) {
                view.ids.items[view.at] = id;
            },
        }
        view.current = id;
    }

    /// Every view of `h` is the one here.
    fn check(self: *Whole, h: *JointHistory) !void {
        var read: std.ArrayListUnmanaged(*Entry) = .empty;
        defer read.deinit(testing.allocator);
        for (self.views.keys(), self.views.values()) |navigable, *want| {
            errdefer std.debug.print("navigable {d}{s}: want {d} of {d}, current {?d}, ids {any} at {d}\n", .{ navigable, if (h.held.contains(navigable)) ", held" else "", want.index, want.length, want.current, want.ids.items, want.at });
            const shown = h.historyView(navigable);
            try testing.expectEqual(want.length, shown.length);
            try testing.expectEqual(want.index, shown.index);
            try testing.expectEqual(@as(?u32, want.length), h.viewLength(navigable));
            const current = h.apiCurrentView(navigable);
            if (want.current) |id| {
                if (h.entryById(id)) |entry| try testing.expectEqual(@as(?*Entry, entry), current);
            } else try testing.expectEqual(@as(?*Entry, null), current);
            // A held one can name an entry that has gone since: then the
            // entries are read.
            const at = try h.apiView(navigable, testing.allocator, &read);
            const there = for (want.ids.items) |id| {
                if (h.entryById(id) == null) break false;
            } else true;
            if (!there) continue;
            try testing.expectEqual(want.at, at);
            try testing.expectEqual(want.ids.items.len, read.items.len);
            for (want.ids.items, read.items, 0..) |id, entry, i| {
                try testing.expectEqual(id, entry.id);
                try testing.expectEqual(@as(?usize, i), h.apiIndexOf(navigable, id, testing.allocator));
            }
        }
    }
};

/// A tab whose history takes one random change after another.
const Walk = struct {
    h: JointHistory,
    whole: Whole = .{},
    random: std.Random,
    /// The frames there are, each with the navigable that it is in.
    frames: std.ArrayListUnmanaged(struct { id: u64, parent: u64 }) = .empty,
    next_navigable: u64 = 2,
    /// The synchronous navigations that wait for their finalize.
    waiting: std.ArrayListUnmanaged(struct { u64, joint.SameDocumentNavigation }) = .empty,
    token: u64 = 1,
    applying: bool = false,
    said: std.ArrayListUnmanaged(u8) = .empty,

    fn deinit(self: *Walk) void {
        self.h.deinit();
        self.whole.deinit();
        self.frames.deinit(testing.allocator);
        self.waiting.deinit(testing.allocator);
        self.said.deinit(testing.allocator);
    }

    fn below(self: *Walk, count: usize) usize {
        return self.random.uintLessThan(usize, count);
    }

    /// The tab, or one of its frames.
    fn navigable(self: *Walk) u64 {
        const i = self.below(self.frames.items.len + 1);
        return if (i == 0) top else self.frames.items[i - 1].id;
    }

    fn origin(self: *Walk) []const u8 {
        return if (self.below(4) == 0) "http://y.test" else "http://x.test";
    }

    fn handling(self: *Walk) joint.HistoryHandling {
        return if (self.below(3) == 0) .replace else .push;
    }

    fn step(self: *Walk) u32 {
        var steps: std.ArrayListUnmanaged(u32) = .empty;
        defer steps.deinit(testing.allocator);
        self.h.usedSteps(testing.allocator, &steps) catch unreachable;
        return steps.items[self.below(steps.items.len)];
    }

    /// The frames under `id`, each before those in it, and with `itself` the
    /// frame `id` before them: there are no such frames any more.
    fn takeFrames(self: *Walk, id: u64, itself: bool) ![]u64 {
        var taken: std.ArrayListUnmanaged(u64) = .empty;
        errdefer taken.deinit(testing.allocator);
        try taken.append(testing.allocator, id);
        var i: usize = 0;
        while (i < taken.items.len) : (i += 1) {
            for (self.frames.items) |frame| if (frame.parent == taken.items[i]) try taken.append(testing.allocator, frame.id);
        }
        for (taken.items) |gone| for (self.frames.items, 0..) |frame, at| if (frame.id == gone and (itself or gone != id)) {
            _ = self.frames.swapRemove(at);
            break;
        };
        if (!itself) _ = taken.orderedRemove(0);
        return taken.toOwnedSlice(testing.allocator);
    }

    /// The frames of the document that `id` leaves go with it.
    fn leaveFrames(self: *Walk, id: u64) !void {
        const gone = try self.takeFrames(id, false);
        defer testing.allocator.free(gone);
        _ = self.h.leaveWithDocument(gone);
    }

    fn begin(self: *Walk, target: u32) void {
        self.h.holdAllViews();
        self.h.beginApply(self.token, target);
        self.applying = true;
    }

    fn end(self: *Walk) void {
        self.h.endApply(self.token);
        self.h.releaseAllViews();
        self.token += 1;
        self.applying = false;
    }

    /// One change, and the views written whole after it.
    fn change(self: *Walk) !void {
        const h = &self.h;
        const id = self.navigable();
        const kind = "ffcCsssFFdtTrreEakmloo"[self.below(22)];
        try self.said.append(testing.allocator, kind);
        switch (kind) {
            // A frame is made.
            'f' => if (self.frames.items.len < 6) {
                const frame = self.next_navigable;
                self.next_navigable += 1;
                const place: joint.FramePlace = if (self.below(4) == 0) .by_script else .{ .frame = @intCast(self.below(3)) };
                try h.addChildInitialEntry(frame, id, "about:blank", null, self.origin(), .{ .name = if (self.below(3) == 0) "n" else "", .place = place });
                try self.frames.append(testing.allocator, .{ .id = frame, .parent = id });
            },
            // A document committed at once; it settles an apply.
            'c', 'C' => {
                try self.leaveFrames(id);
                try h.commitDocument(id, "http://x.test/page", null, self.origin(), self.handling());
                self.waiting.clearRetainingCapacity();
                if (self.applying) {
                    self.applying = false;
                    self.token += 1;
                    try self.whole.write(h);
                    h.releaseAllViews();
                }
            },
            // pushState() and replaceState(), listed later.
            's' => {
                const how = self.handling();
                const nav = h.navigateSameDocument(id, "http://x.test/#state", .null, how, null) catch |err| switch (err) {
                    error.NoCurrentEntry => return,
                    else => return err,
                };
                try self.whole.navigated(h, id, nav.entry, how);
                try self.waiting.append(testing.allocator, .{ id, nav });
            },
            'F' => if (self.waiting.items.len > 0) {
                const owner, const nav = self.waiting.orderedRemove(self.below(self.waiting.items.len));
                _ = h.finalizeSameDocument(owner, nav.entry, nav.replaces);
            },
            'd' => h.dropPending(id),
            // A traversal begins.
            't', 'T' => if (!self.applying) {
                const target = h.usedStepAtOrBefore(self.step()).?;
                self.begin(target);
                for ([_]u64{top}) |one| if (h.entryAt(one, target)) |entry| h.setCurrentEntry(one, entry.id);
                for (self.frames.items) |frame| if (h.entryAt(frame.id, target)) |entry| h.setCurrentEntry(frame.id, entry.id);
            },
            'r' => h.releaseView(id),
            'e' => if (self.applying) self.end(),
            'E' => if (self.applying) {
                h.abandonApply(self.token);
                self.token += 1;
                self.applying = false;
            },
            // The queue lists a document's entry.
            'l' => if (!self.applying and self.waiting.items.len == 0) {
                const listed = try h.listCrossDocument(id, "http://x.test/listed", null, self.origin(), self.handling(), null);
                try self.whole.write(h);
                self.begin(listed.step);
                h.setCurrentEntry(id, listed.entry);
                try self.whole.write(h);
                try self.leaveFrames(id);
                h.dropPending(id);
                if (listed.replaced) |replaced| h.dropReplacedStep(replaced);
                h.releaseView(id);
            },
            // A target entry whose document could not be made.
            'a' => if (h.activeEntry(id)) |entry| try h.keepActiveEntry(id, entry.id),
            'k' => if (!self.applying) h.clearForward(),
            'm' => if (!self.applying) h.setCurrentStep(self.step()),
            // A frame is removed, or a page's frames go with it.
            'o' => if (id != top) {
                const gone = try self.takeFrames(id, true);
                defer testing.allocator.free(gone);
                if (self.below(2) == 0) {
                    _ = h.leaveWithDocument(gone);
                } else for (gone) |one| h.removeNavigable(one);
                if (!self.applying) h.setCurrentStep(h.usedStepAtOrBefore(h.current_step) orelse h.current_step);
            },
            else => unreachable,
        }
        try self.whole.write(h);
    }
};

test "a view is what one written whole after each change is, through navigations, traversals that hold it, and frames that come and go" {
    var seed: u64 = 1;
    while (seed <= 400) : (seed += 1) {
        var prng = std.Random.DefaultPrng.init(seed);
        var walk: Walk = .{ .h = .init(testing.allocator), .random = prng.random() };
        defer walk.deinit();
        try walk.h.addInitialEntry(top, "http://x.test/", null, "http://x.test");
        try walk.whole.write(&walk.h);
        for (0..60) |_| {
            errdefer std.debug.print("seed {d}: {s}\n", .{ seed, walk.said.items });
            try walk.change();
            try walk.whole.check(&walk.h);
        }
    }
}

test "a frame that lost its entries with a cleared forward history, and has a first one again, has one nested history" {
    var h = JointHistory.init(testing.allocator);
    defer h.deinit();
    const frame: u64 = 2;
    try h.addInitialEntry(top, "http://x.test/", null, "http://x.test");
    const beginning = h.listedCurrentEntry(top).?;
    const first = beginning.document_state;
    try h.commitDocument(top, "http://x.test/next", null, "http://x.test", .push);
    const next = h.listedCurrentEntry(top).?.document_state;
    try h.addChildInitialEntry(frame, top, "about:blank", null, "http://x.test", .{ .name = "one" });
    try testing.expectEqual(@as(usize, 1), h.entries.nestedIn(next).len);
    // The entries of the frame's document go, and the frame's with them.
    h.setCurrentStep(beginning.step);
    h.clearForward();
    try testing.expect(!h.hasNavigable(frame));
    // Twice over: from one document state to another, and in one.
    for ([_][]const u8{ "two", "three" }) |name| {
        for (h.entries.listedOf(frame)) |entry| h.entries.remove(entry);
        try h.addChildInitialEntry(frame, top, "about:blank", null, "http://x.test", .{ .name = name });
        try testing.expectEqual(@as(usize, 0), h.entries.nestedIn(next).len);
        try testing.expectEqual(@as(usize, 1), h.entries.nestedIn(first).len);
        try testing.expectEqualStrings(name, h.entries.nestedOf(frame).?.name);
        try testing.expectEqual(first, h.entries.nestedOf(frame).?.document_state);
    }
}
