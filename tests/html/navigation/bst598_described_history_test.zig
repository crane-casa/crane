//! A session history as another process is told of it (GitHub #691): what `JointHistory.describe` says of a history that stays as it is, is what
//! `save` takes out of one whose page has crashed, and `Saved.of` is that again. The browser's process holds it for the tab's next page.

const std = @import("std");
const testing = std.testing;
const joint = @import("html_core").navigation.joint_history;
const JointHistory = joint.JointHistory;

const top: u64 = 1;

fn addressOf(buffer: []u8, random: std.Random) ![]const u8 {
    return std.fmt.bufPrint(buffer, "http://a.test/{d}?{d}", .{ random.uintLessThan(u32, 20), random.uintLessThan(u32, 1000) });
}

fn stateOf(random: std.Random) !joint.SerializedState {
    return switch (random.uintLessThan(u8, 6)) {
        0 => .undefined,
        1 => .null,
        2 => .{ .boolean = random.boolean() },
        3 => .{ .number = random.float(f64) },
        4 => .{ .string = try testing.allocator.dupe(u8, "a text") },
        else => .{ .bytes = try testing.allocator.dupe(u8, "\x00\xff\x0f bytes") },
    };
}

/// One thing that a page, or the browser, does with its history.
fn step(h: *JointHistory, random: std.Random, next_frame: *u64) !void {
    var buffer: [64]u8 = undefined;
    const url = try addressOf(&buffer, random);
    const handling: joint.HistoryHandling = if (random.uintLessThan(u8, 3) == 0) .replace else .push;
    const frames = h.entries.nested.keys();
    const navigable = if (frames.len > 0 and random.boolean()) frames[random.uintLessThan(usize, frames.len)] else top;
    // One that a cleared forward history took the last entry from.
    if (h.currentEntry(navigable) == null) return;
    switch (random.uintLessThan(u8, 12)) {
        0, 1 => try h.commitDocument(navigable, url, null, "http://a.test", handling),
        2, 3 => {
            var state = try stateOf(random);
            errdefer state.deinit(testing.allocator);
            try h.commitSameDocument(navigable, url, state, handling, if (random.boolean()) try stateOf(random) else null);
        },
        4, 5 => {
            const steps = h.entries.steps.items;
            h.setCurrentStep(steps[random.uintLessThan(usize, steps.len)].step);
        },
        6, 7 => {
            defer next_frame.* += 1;
            const place: joint.FramePlace = switch (random.uintLessThan(u8, 3)) {
                0 => .by_script,
                1 => .{ .frame = random.uintLessThan(u32, 4) },
                else => .{ .embedded = random.uintLessThan(u32, 4) },
            };
            try h.addChildInitialEntry(next_frame.*, navigable, "about:blank", null, "http://a.test", .{ .name = if (random.boolean()) "a name" else "", .place = place });
        },
        8 => h.recordTitle("a title"),
        9 => h.saveScrollPosition(navigable, random.float(f64), random.float(f64)),
        10 => {
            const bytes = try testing.allocator.dupe(u8, "what was typed");
            if (!h.setPersistedUserState(h.currentEntry(navigable).?.id, bytes)) testing.allocator.free(bytes);
        },
        else => if (navigable != top) h.removeNavigable(navigable),
    }
}

test "a history that is described, at any moment, is the one that would be saved" {
    for (0..200) |seed| {
        errdefer std.debug.print("\nseed {d}\n", .{seed});
        var prng: std.Random.DefaultPrng = .init(seed);
        var h: JointHistory = .init(testing.allocator);
        defer h.deinit();
        try h.addInitialEntry(top, "about:blank", null, "null");
        var next_frame: u64 = 2;
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        for (0..prng.random().uintLessThan(usize, 60)) |_| {
            _ = arena.reset(.retain_capacity);
            const before = try h.describe(arena.allocator());
            const known: joint.Saved = try .of(arena.allocator(), &before);
            const version = h.entries.version;
            try step(&h, prng.random(), &next_frame);
            // Who is told of a history looks at its version, and at nothing else.
            if (version == h.entries.version) try testing.expectEqualDeep(try known.describe(arena.allocator()), try h.describe(arena.allocator()));
        }

        const described = try h.describe(arena.allocator());
        // Twice the same: nothing has changed.
        try testing.expectEqualDeep(described, try h.describe(arena.allocator()));

        var again: joint.Saved = try .of(testing.allocator, &described);
        defer again.deinit(testing.allocator);
        var saved = try h.save(testing.allocator);
        defer saved.deinit(testing.allocator);
        // (Its frames are a set: neither says them in an order that means anything.)
        try testing.expectEqualDeep(framesInOrder(try saved.describe(arena.allocator())), framesInOrder(try again.describe(arena.allocator())));
    }
}

test "what a script has made of a history before it comes to its end is described as it will be listed" {
    for (0..400) |seed| {
        errdefer std.debug.print("\nseed {d}\n", .{seed});
        var prng: std.Random.DefaultPrng = .init(seed);
        const random = prng.random();
        var h: JointHistory = .init(testing.allocator);
        defer h.deinit();
        try h.addInitialEntry(top, "about:blank", null, "null");
        var next_frame: u64 = 2;
        for (0..random.uintLessThan(usize, 40)) |_| try step(&h, random, &next_frame);

        var made: [6]struct { navigable: u64, entry: u64, replaces: ?u64 } = undefined;
        var count: usize = 0;
        for (0..random.uintAtMost(usize, made.len)) |_| {
            const frames = h.entries.nested.keys();
            const navigable = if (frames.len > 0 and random.boolean()) frames[random.uintLessThan(usize, frames.len)] else top;
            if (h.displayedEntry(navigable) == null) continue;
            var buffer: [64]u8 = undefined;
            const url = try addressOf(&buffer, random);
            var state = try stateOf(random);
            errdefer state.deinit(testing.allocator);
            const nav = try h.navigateSameDocument(navigable, url, state, if (random.boolean()) .replace else .push, null);
            made[count] = .{ .navigable = navigable, .entry = nav.entry, .replaces = nav.replaces };
            count += 1;
            if (navigable == top and random.boolean()) h.recordTitle("another title");
        }
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const before = try h.describe(arena.allocator());
        var held: joint.Saved = try .of(arena.allocator(), &before);
        for (made[0..count]) |nav| _ = h.finalizeSameDocument(nav.navigable, nav.entry, nav.replaces);
        const after = try h.describe(arena.allocator());
        const listed: joint.Saved = try .of(arena.allocator(), &after);
        try testing.expectEqualDeep(framesInOrder(try listed.describe(arena.allocator())), framesInOrder(try held.describe(arena.allocator())));
    }
}

test "a history that is on its way to another step is saved at the page that is shown, and listed at the one that it goes to" {
    const token = 7;
    const At = struct {
        version: u64 = 0,

        fn expect(self: *@This(), h: *JointHistory, shown: u32, listed: u32) !void {
            // (Who is told of a history looks at its version, and at nothing else.)
            try testing.expect(h.entries.version != self.version);
            self.version = h.entries.version;
            var arena: std.heap.ArenaAllocator = .init(testing.allocator);
            defer arena.deinit();
            const described = try h.describe(arena.allocator());
            try testing.expectEqual(.{ shown, listed }, .{ described.current_step, described.listed_step });
            const saved = try h.save(arena.allocator());
            try testing.expectEqual(shown, saved.current_step);
        }
    };
    for ([_]bool{ true, false }) |comes| {
        var h: JointHistory = .init(testing.allocator);
        defer h.deinit();
        try h.addInitialEntry(top, "http://a.test/0", null, "http://a.test");
        for ([_][]const u8{ "http://a.test/1", "http://a.test/2" }) |url| try h.commitDocument(top, url, null, "http://a.test", .push);
        var at: At = .{};
        try at.expect(&h, 2, 2);
        h.holdAllViews();
        h.beginApply(token, 0);
        h.setCurrentEntry(top, h.entryAt(top, 0).?.id);
        try at.expect(&h, 2, 0);
        // The page that it goes to is shown, or never comes.
        if (comes) h.releaseView(top) else h.abandonApply(token);
        try at.expect(&h, if (comes) 0 else 2, if (comes) 0 else 2);
        if (!comes) continue;
        h.endApply(token);
        try at.expect(&h, 0, 0);
    }
}

fn framesInOrder(described: joint.Description) joint.Description {
    const Frame = joint.Description.DescribedNested;
    std.mem.sort(Frame, @constCast(described.nested), {}, struct {
        fn before(_: void, a: Frame, b: Frame) bool {
            return a.navigable < b.navigable;
        }
    }.before);
    return described;
}

test "an entry's document, its reasons and the policies of an address with none of its own go along" {
    var h: JointHistory = .init(testing.allocator);
    defer h.deinit();
    var document: u8 = 0;
    try h.addInitialEntry(top, "http://a.test/", null, "http://a.test");
    try h.commitDocument(top, "data:text/html,here", &document, "null", .push);
    const entry = h.currentEntry(top).?;
    var policies: joint.PolicyContainer = try .fromResponseHeaders(testing.allocator, .{ .url = "http://a.test/", .csp = "script-src 'self' https://b.test; report-uri /r", .referrer_policy = "no-referrer" });
    defer policies.deinit();
    try h.setHistoryPolicyContainer(entry.document_state, &policies);

    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const described = try h.describe(arena.allocator());
    try testing.expect(!described.entries[0].has_document and described.entries[1].has_document);
    var saved: joint.Saved = try .of(testing.allocator, &described);
    defer saved.deinit(testing.allocator);
    // The page went with its process: the history says why a page is not shown again.
    try testing.expect(saved.entries[0].not_restored_reasons == null);
    try testing.expectEqualSlices(joint.NotRestoredReason, &.{.renderer_crashed}, saved.entries[1].not_restored_reasons.?.reasons.?);
    const kept = saved.entries[1].history_policy_container.?;
    try testing.expectEqualDeep(try policies.describe(arena.allocator()), try kept.describe(arena.allocator()));
    try testing.expectEqual(1, kept.csp_list.policies.items.len);
}
