//! The session history once a traversal that waits for the pages of frames has let
//! others by (JointHistory.stepAside; apply_history_step.letsBy states the deviation;
//! GitHub #1007): it is at the step that the traversal goes to, what the others are
//! shown comes after that, and the page that a frame still shows keeps its place ahead,
//! until the frame's page has come, or does not come at all.

const std = @import("std");
const testing = std.testing;
const joint = @import("html_core").navigation.joint_history;

const top: u64 = 1;
const frame: u64 = 2;
const other: u64 = 3;

/// top at step 0; the frame's entries f0 (step 0) and f1 (step 1, a
/// cross-document push); the other frame's single entry o0.
fn twoFrames(h: *joint.JointHistory) !void {
    try h.addInitialEntry(top, "http://x.test/t", null, "http://x.test");
    try h.addChildInitialEntry(frame, top, "http://x.test/f0", null, "http://x.test", .{});
    try h.addChildInitialEntry(other, top, "http://x.test/o0", null, "http://x.test", .{});
    try h.commitDocument(frame, "http://x.test/f1", null, "http://x.test", .push);
}

/// `frame` goes from f1 (step 1) to f0 (step 0), by the queue's item 7, whose page
/// has not come as something else is let by.
fn frameLate(h: *joint.JointHistory) !void {
    try twoFrames(h);
    h.holdAllViews();
    h.beginApply(7, 0);
    h.setCurrentEntry(frame, h.entryAt(frame, 0).?.id);
    h.stepAside(7);
}

/// The history as each used step shows it: the frame's page, the other's, and a star
/// at the current step.
fn expectSteps(h: *joint.JointHistory, expected: []const u8) !void {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(testing.allocator);
    var steps: std.ArrayListUnmanaged(u32) = .empty;
    defer steps.deinit(testing.allocator);
    try h.usedSteps(testing.allocator, &steps);
    const current = h.usedStepAtOrBefore(h.current_step).?;
    for (steps.items) |step| {
        try out.print(testing.allocator, "[{s} {s}]{s} ", .{
            std.fs.path.basename(h.entryAt(frame, step).?.url),
            std.fs.path.basename(h.entryAt(other, step).?.url),
            if (step == current) "*" else "",
        });
    }
    try testing.expectEqualStrings(expected, std.mem.trimEnd(u8, out.items, " "));
}

fn push(h: *joint.JointHistory, navigable: u64, comptime name: []const u8) !void {
    _ = try h.listCrossDocument(navigable, "http://x.test/" ++ name, null, "http://x.test", .push, null);
    h.current_step += 1;
}

/// history.pushState() in `navigable`'s page, and its finalize.
fn pushState(h: *joint.JointHistory, navigable: u64, comptime name: []const u8) !void {
    const nav = try h.navigateSameDocument(navigable, "http://x.test/" ++ name, .null, .push, null);
    _ = h.finalizeSameDocument(navigable, nav.entry, nav.replaces);
}

test "an apply that lets others by has moved the step, and the frame reads what it did until its page has come" {
    var h = joint.JointHistory.init(testing.allocator);
    defer h.deinit();
    try frameLate(&h);
    try expectSteps(&h, "[f0 o0]* [f1 o0]");
    try testing.expect(!h.isApplying(7));
    try testing.expectEqual(joint.LengthAndIndex{ .length = 2, .index = 1 }, h.historyView(frame));
    try testing.expectEqualStrings("http://x.test/f1", h.apiCurrentView(frame).?.url);
    try testing.expectEqualStrings("http://x.test/f1", h.lateEntry(frame).?.url);
    try testing.expectEqual(joint.LengthAndIndex{ .length = 2, .index = 0 }, h.historyView(other));
    // What another apply holds, it alone releases.
    h.holdAllViews();
    h.releaseAllViews();
    try testing.expect(h.isViewHeld(frame) and !h.isViewHeld(other));

    h.releaseView(frame);
    try testing.expectEqual(joint.LengthAndIndex{ .length = 2, .index = 0 }, h.historyView(frame));
    try testing.expect(h.lateEntry(frame) == null);
    // Its item's end: the step is where it is.
    h.endApply(7);
    h.abandonApply(7);
    try expectSteps(&h, "[f0 o0]* [f1 o0]");
}

test "what others push while a frame's page is still to come is a step after it, and the page that the frame shows is ahead" {
    var h = joint.JointHistory.init(testing.allocator);
    defer h.deinit();
    try frameLate(&h);
    try push(&h, other, "o1");
    try expectSteps(&h, "[f0 o0] [f0 o1]* [f1 o1]");
    try pushState(&h, other, "o2");
    try expectSteps(&h, "[f0 o0] [f0 o1] [f0 o2]* [f1 o2]");
    // The page has come: what is ahead goes by the next push, as ever.
    h.releaseView(frame);
    try push(&h, other, "o3");
    try expectSteps(&h, "[f0 o0] [f0 o1] [f0 o2] [f0 o3]*");
}

test "what the page that is being left pushes comes after its own entry, and its replace takes that one's place" {
    var h = joint.JointHistory.init(testing.allocator);
    defer h.deinit();
    try frameLate(&h);
    try pushState(&h, frame, "f2");
    try expectSteps(&h, "[f0 o0]* [f1 o0] [f2 o0]");
    try testing.expectEqualStrings("http://x.test/f2", h.lateEntry(frame).?.url);
    try push(&h, other, "o1");
    try expectSteps(&h, "[f0 o0] [f0 o1]* [f1 o1] [f2 o1]");
    const nav = try h.navigateSameDocument(frame, "http://x.test/f3", .null, .replace, null);
    _ = h.finalizeSameDocument(frame, nav.entry, nav.replaces);
    try expectSteps(&h, "[f0 o0] [f0 o1]* [f1 o1] [f3 o1]");
    try testing.expectEqualStrings("http://x.test/f3", h.lateEntry(frame).?.url);
}

test "a frame whose page does not come stays on the one that it shows, at the step that has what the window shows" {
    {
        var h = joint.JointHistory.init(testing.allocator);
        defer h.deinit();
        try frameLate(&h);
        try push(&h, other, "o1");
        try h.keepActiveEntry(frame, h.lateEntry(frame).?.id);
        h.releaseView(frame);
        try expectSteps(&h, "[f0 o0] [f0 o1] [f1 o1]*");
        try testing.expectEqualStrings("http://x.test/f1", h.activeEntry(frame).?.url);
        try testing.expectEqual(joint.LengthAndIndex{ .length = 3, .index = 2 }, h.historyView(frame));
    }
    // On its way forward, with something shown to the others since.
    {
        var h = joint.JointHistory.init(testing.allocator);
        defer h.deinit();
        try twoFrames(&h);
        try h.commitDocument(frame, "http://x.test/f2", null, "http://x.test", .push);
        h.current_step = 0;
        h.holdAllViews();
        h.beginApply(7, 2);
        h.setCurrentEntry(frame, h.entryAt(frame, 2).?.id);
        h.stepAside(7);
        try expectSteps(&h, "[f0 o0] [f1 o0] [f2 o0]*");
        try push(&h, other, "o1");
        try expectSteps(&h, "[f0 o0] [f1 o0] [f2 o0] [f2 o1]*");
        try h.keepActiveEntry(frame, h.lateEntry(frame).?.id);
        h.releaseView(frame);
        try expectSteps(&h, "[f0 o0] [f0 o1]* [f1 o1] [f2 o1]");
        try testing.expectEqualStrings("http://x.test/f0", h.activeEntry(frame).?.url);
    }
    // On its way forward, with nothing shown to the others: where it was.
    {
        var h = joint.JointHistory.init(testing.allocator);
        defer h.deinit();
        try twoFrames(&h);
        try h.commitDocument(frame, "http://x.test/f2", null, "http://x.test", .push);
        h.current_step = 0;
        h.holdAllViews();
        h.beginApply(7, 1);
        h.setCurrentEntry(frame, h.entryAt(frame, 1).?.id);
        h.stepAside(7);
        try h.keepActiveEntry(frame, h.lateEntry(frame).?.id);
        h.releaseView(frame);
        try expectSteps(&h, "[f0 o0]* [f1 o0] [f2 o0]");
    }
}

test "of two frames whose pages are still to come, the one whose does not come is kept where no step has both" {
    var h = joint.JointHistory.init(testing.allocator);
    defer h.deinit();
    try twoFrames(&h);
    try h.commitDocument(other, "http://x.test/o1", null, "http://x.test", .push);
    h.holdAllViews();
    h.beginApply(7, 0);
    h.setCurrentEntry(frame, h.entryAt(frame, 0).?.id);
    h.setCurrentEntry(other, h.entryAt(other, 0).?.id);
    h.stepAside(7);
    try expectSteps(&h, "[f0 o0]* [f1 o0] [f1 o1]");
    // The other's page does not come: the window shows [f1 o1] still.
    try h.keepActiveEntry(other, h.lateEntry(other).?.id);
    h.releaseView(other);
    try expectSteps(&h, "[f0 o0]* [f1 o0] [f1 o1]");
    try testing.expectEqualStrings("http://x.test/o1", h.activeEntry(other).?.url);
}

test "the frames of a page that is being left are late with it, and a new document of the page around it takes them all away" {
    const inner: u64 = 4;
    var h = joint.JointHistory.init(testing.allocator);
    defer h.deinit();
    try twoFrames(&h);
    try h.addChildInitialEntry(inner, frame, "http://x.test/i0", null, "http://x.test", .{});
    try h.commitDocument(inner, "http://x.test/i1", null, "http://x.test", .push);
    h.holdAllViews();
    h.beginApply(7, 0);
    h.setCurrentEntry(frame, h.entryAt(frame, 0).?.id);
    h.stepAside(7);
    try testing.expectEqualStrings("http://x.test/i1", h.lateEntry(inner).?.url);
    try push(&h, other, "o1");
    // The frame's page and what it has in it, a step further on.
    try expectSteps(&h, "[f0 o0] [f0 o1]* [f1 o1] [f1 o1]");
    try testing.expectEqualStrings("http://x.test/i1", h.apiCurrentView(inner).?.url);
    // The page that the frame is in goes on: nothing is ahead of that.
    try h.commitDocument(top, "http://x.test/t2", null, "http://x.test", .push);
    try expectSteps(&h, "[f0 o0] [f0 o1] [f0 o1]*");
    try testing.expect(h.lateEntry(frame) == null and h.lateEntry(inner) == null);
}

/// The same, written down as what the window shows at each step: a page for each of
/// three frames. A traversal takes the frames that it changes elsewhere, and their
/// pages come, or not, whenever they do.
const Model = struct {
    const count = 3;
    const Shown = [count]u32;

    h: joint.JointHistory,
    random: std.Random,
    steps: std.ArrayListUnmanaged(Shown) = .empty,
    current: usize = 0,
    /// What each frame shows, and where the step is that has it, while its page is
    /// still to come.
    window: Shown = @splat(0),
    late: [count]?usize = @splat(null),
    token: u64 = 0,
    pages: u32 = 1,
    said: std.ArrayListUnmanaged(u8) = .empty,

    fn id(of: usize) u64 {
        return 10 + of;
    }

    fn start(seed: *std.Random.DefaultPrng) !Model {
        var self: Model = .{ .h = .init(testing.allocator), .random = seed.random() };
        errdefer self.deinit();
        try self.h.addInitialEntry(top, "http://x.test/t", null, "http://x.test");
        for (0..count) |n| try self.h.addChildInitialEntry(id(n), top, "0", null, "http://x.test", .{});
        try self.steps.append(testing.allocator, @splat(0));
        return self;
    }

    fn deinit(self: *Model) void {
        self.h.deinit();
        self.steps.deinit(testing.allocator);
        self.said.deinit(testing.allocator);
    }

    fn lateOnes(self: *const Model) usize {
        var n: usize = 0;
        for (self.late) |step| n += @intFromBool(step != null);
        return n;
    }

    /// The last step that a frame shows whose page is still to come, or the current.
    fn lastShown(self: *const Model) usize {
        var last = self.current;
        for (self.late) |step| last = @max(last, step orelse 0);
        return last;
    }

    /// `n`'s next page, or a step inside the one that it shows.
    fn push(self: *Model, n: usize) !void {
        const page = self.pages;
        self.pages += 1;
        var buffer: [16]u8 = undefined;
        const url = try std.fmt.bufPrint(&buffer, "{d}", .{page});
        const inside = self.late[n] != null or self.random.boolean();
        try self.said.print(testing.allocator, "{d} {s} {d}, ", .{ n, if (inside) "inside" else "to", page });
        if (inside) {
            const nav = try self.h.navigateSameDocument(id(n), url, .null, .push, null);
            _ = self.h.finalizeSameDocument(id(n), nav.entry, nav.replaces).?;
        } else {
            const listed = try self.h.listCrossDocument(id(n), url, null, "http://x.test", .push, null);
            self.h.setCurrentStep(listed.step);
        }
        self.window[n] = page;
        const last = self.lastShown();
        if (self.late[n] != null) {
            // After all that the window shows, the step where it is.
            self.steps.shrinkRetainingCapacity(last + 1);
            var next = self.steps.items[last];
            next[n] = page;
            try self.steps.append(testing.allocator, next);
            self.late[n] = last + 1;
            return;
        }
        // What the frames show whose pages are still to come stays ahead of it, a
        // step further on, and has it too.
        var ahead: std.ArrayListUnmanaged(Shown) = .empty;
        defer ahead.deinit(testing.allocator);
        var next = self.steps.items[self.current];
        next[n] = page;
        var places: [count]?usize = self.late;
        for (self.steps.items[self.current + 1 .. last + 1], self.current + 1..) |kept, at| {
            var shown = next;
            for (&shown, kept, self.late) |*now, was, step| if (step) |own| if (own > self.current) {
                now.* = was;
            };
            const before = if (ahead.items.len == 0) next else ahead.items[ahead.items.len - 1];
            if (!std.meta.eql(shown, before)) try ahead.append(testing.allocator, shown);
            for (self.late, &places) |step, *place| if (step == at) {
                place.* = self.current + 1 + ahead.items.len;
            };
        }
        self.steps.shrinkRetainingCapacity(self.current + 1);
        try self.steps.append(testing.allocator, next);
        try self.steps.appendSlice(testing.allocator, ahead.items);
        self.current += 1;
        self.late = places;
    }

    /// The tab goes to another step, and lets others by at once.
    fn traverse(self: *Model) !void {
        if (self.lateOnes() > 0 or self.steps.items.len < 2) return;
        var to = self.random.uintLessThan(usize, self.steps.items.len);
        if (to == self.current) to = (to + 1) % self.steps.items.len;
        try self.said.print(testing.allocator, "from {d} to {d}, ", .{ self.current, to });
        var used: std.ArrayListUnmanaged(u32) = .empty;
        defer used.deinit(testing.allocator);
        try self.h.usedSteps(testing.allocator, &used);
        self.token += 1;
        self.h.holdAllViews();
        self.h.beginApply(self.token, used.items[to]);
        for (0..count) |n| {
            if (self.steps.items[to][n] == self.steps.items[self.current][n]) continue;
            self.h.setCurrentEntry(id(n), self.h.entryAt(id(n), used.items[to]).?.id);
            // Where the page that it shows begins: the steps after that one are
            // others' pages, which may have come by when it is left.
            var first = self.current;
            while (first > 0 and self.steps.items[first - 1][n] == self.window[n]) first -= 1;
            self.late[n] = first;
        }
        self.h.stepAside(self.token);
        self.current = to;
    }

    /// The page of a frame comes, or its server has none.
    fn end(self: *Model) !void {
        if (self.lateOnes() == 0) return;
        var n = self.random.uintLessThan(usize, count);
        while (self.late[n] == null) n = (n + 1) % count;
        if (self.random.boolean() and self.lateOnes() == 1 and self.hasPlaceFor(n)) {
            try self.said.print(testing.allocator, "{d} does not come, ", .{n});
            try self.h.keepActiveEntry(id(n), self.h.lateEntry(id(n)).?.id);
            try self.stays(n);
        } else {
            try self.said.print(testing.allocator, "{d} comes, ", .{n});
            self.window[n] = self.steps.items[self.current][n];
        }
        self.late[n] = null;
        self.h.waitOver(self.token, id(n));
    }

    /// The step after the current one that has all that the window shows.
    fn stepAhead(self: *const Model) ?usize {
        for (self.steps.items[self.current + 1 ..], self.current + 1..) |step, i| {
            if (std.meta.eql(step, self.window)) return i;
        }
        return null;
    }

    /// Whether one step can have what the window shows, with `n` left on its page:
    /// not when the page of another frame has come that was to change with it, and
    /// changed first.
    fn hasPlaceFor(self: *const Model, n: usize) bool {
        if (self.late[n].? > self.current) return self.stepAhead() != null;
        return self.current + 1 == self.steps.items.len or std.meta.eql(self.window, self.steps.items[self.beforeNext(n)]);
    }

    /// The last step before `n`'s next page, from the one that it shows on.
    fn beforeNext(self: *const Model, n: usize) usize {
        var next = self.late[n].? + 1;
        while (self.steps.items[next][n] == self.window[n]) next += 1;
        return next - 1;
    }

    /// The step is the one that has what the window shows.
    fn stays(self: *Model, n: usize) !void {
        const own = self.late[n].?;
        if (own > self.current) {
            self.current = self.stepAhead().?;
            return;
        }
        // On its way forward: its pages from there on are ahead as they were, or
        // come after what the others were shown since.
        const first = self.beforeNext(n) + 1;
        const with = self.window;
        if (std.meta.eql(with, self.steps.items[first - 1])) {
            self.current = first - 1;
            return;
        }
        var ahead: std.ArrayListUnmanaged(Shown) = .empty;
        defer ahead.deinit(testing.allocator);
        for (self.steps.items[first .. self.current + 1]) |*step| {
            var place = with;
            place[n] = step[n];
            step[n] = self.window[n];
            const before = if (ahead.items.len == 0) with else ahead.items[ahead.items.len - 1];
            if (!std.meta.eql(place, before)) try ahead.append(testing.allocator, place);
        }
        // Steps that show the same are one.
        var i = first;
        while (i <= self.current) {
            if (std.meta.eql(self.steps.items[i], self.steps.items[i - 1])) {
                _ = self.steps.orderedRemove(i);
                self.current -= 1;
            } else i += 1;
        }
        try self.steps.appendSlice(testing.allocator, ahead.items);
    }

    fn check(self: *Model) !void {
        var used: std.ArrayListUnmanaged(u32) = .empty;
        defer used.deinit(testing.allocator);
        try self.h.usedSteps(testing.allocator, &used);
        var has: std.ArrayListUnmanaged(u8) = .empty;
        defer has.deinit(testing.allocator);
        var wants: std.ArrayListUnmanaged(u8) = .empty;
        defer wants.deinit(testing.allocator);
        for (used.items) |step| {
            for (0..count) |n| try has.print(testing.allocator, "{s} ", .{self.h.entryAt(id(n), step).?.url});
            try has.appendSlice(testing.allocator, if (step == self.h.usedStepAtOrBefore(self.h.current_step).?) "* " else "/ ");
        }
        for (self.steps.items, 0..) |shown, i| {
            for (shown) |page| try wants.print(testing.allocator, "{d} ", .{page});
            try wants.appendSlice(testing.allocator, if (i == self.current) "* " else "/ ");
        }
        // What each frame shows, as its document reads it.
        for (0..count) |n| {
            try has.print(testing.allocator, "{s}{s} ", .{ self.h.apiCurrentView(id(n)).?.url, if (self.h.lateEntry(id(n)) != null) " late" else "" });
            try wants.print(testing.allocator, "{d}{s} ", .{ self.window[n], if (self.late[n] != null) " late" else "" });
        }
        try testing.expectEqualStrings(wants.items, has.items);
    }
};

test "each step has what the window shows then, whatever comes while the pages of frames are waited for, and in whatever order" {
    var seed: u64 = 1;
    while (seed <= 3000) : (seed += 1) {
        var prng = std.Random.DefaultPrng.init(seed);
        var model = try Model.start(&prng);
        defer model.deinit();
        errdefer std.debug.print("seed {d}: {s}\n", .{ seed, model.said.items });
        for (0..24) |_| {
            switch (model.random.uintLessThan(u32, 8)) {
                0...3 => try model.push(model.random.uintLessThan(usize, Model.count)),
                4, 5 => try model.traverse(),
                else => try model.end(),
            }
            try model.check();
        }
    }
}
