//! tools/release/night_tags.zig: the tags of a night on a GitHub whose main goes on while
//! the night is built (GitHub #2207).

const std = @import("std");
const testing = std.testing;
const night_tags = @import("release_night_tags");

const tags = [_][]const u8{ "nightly-2026-12-29", "libcrane-nightly-2026-12-29" };

/// GitHub, for a token that may not change a workflow: it makes no tag at a commit whose
/// workflows are others than those of main's newest commit.
const Hub = struct {
    main: []const u8,
    /// The workflows of each commit, by one letter.
    workflows: []const struct { []const u8, u8 },
    tags: std.StringArrayHashMapUnmanaged([]const u8) = .empty,
    published: std.StringArrayHashMapUnmanaged(void) = .empty,
    refused: u32 = 0,

    fn deinit(hub: *Hub) void {
        hub.tags.deinit(testing.allocator);
        hub.published.deinit(testing.allocator);
    }

    fn world(hub: *Hub) night_tags.World {
        return .{ .ctx = hub, .vtable = &.{ .commitOf = commitOf, .isPublished = isPublished, .make = make, .take = take } };
    }

    fn of(ctx: *anyopaque) *Hub {
        return @ptrCast(@alignCast(ctx));
    }

    fn workflowsOf(hub: *Hub, commit: []const u8) u8 {
        for (hub.workflows) |w| if (std.mem.eql(u8, w[0], commit)) return w[1];
        unreachable;
    }

    fn commitOf(ctx: *anyopaque, tag: []const u8) anyerror!?[]const u8 {
        return of(ctx).tags.get(tag);
    }

    fn isPublished(ctx: *anyopaque, tag: []const u8) anyerror!bool {
        return of(ctx).published.contains(tag);
    }

    fn make(ctx: *anyopaque, tag: []const u8, commit: []const u8) anyerror!bool {
        const hub = of(ctx);
        if (hub.workflowsOf(commit) != hub.workflowsOf(hub.main)) {
            hub.refused += 1;
            return false;
        }
        try hub.tags.put(testing.allocator, tag, commit);
        return true;
    }

    fn take(ctx: *anyopaque, tag: []const u8) anyerror!void {
        _ = of(ctx).tags.orderedRemove(tag);
    }
};

test "a workflow that lands on main while the night is built keeps no nightly back" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var hub: Hub = .{ .main = "one", .workflows = &.{ .{ "one", 'a' }, .{ "two", 'b' } } };
    defer hub.deinit();
    try testing.expectEqual(0, (try night_tags.begin(arena, hub.world(), &tags, "one")).len);
    hub.main = "two";
    // Nothing is asked for now that GitHub would refuse.
    try testing.expectEqual(0, (try night_tags.missing(arena, hub.world(), &tags, "one")).len);
    try testing.expectEqual(0, hub.refused);
    for (tags) |tag| try testing.expectEqualStrings("one", hub.tags.get(tag).?);
}

test "a night of an older commit: its tags are wanted from somebody who may, and are used when they are there" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var hub: Hub = .{ .main = "two", .workflows = &.{ .{ "one", 'a' }, .{ "two", 'b' } } };
    defer hub.deinit();
    const wanted = try night_tags.begin(arena, hub.world(), &tags, "one");
    try testing.expectEqual(2, wanted.len);
    try testing.expectEqualStrings("nightly-2026-12-29 one\nlibcrane-nightly-2026-12-29 one\n", try night_tags.wantedText(arena, wanted, "one"));
    // Nobody pushed them, and it says what would help.
    const still = try night_tags.missing(arena, hub.world(), &tags, "one");
    try testing.expectEqual(2, still.len);
    try testing.expectEqualStrings("git push origin one:refs/tags/nightly-2026-12-29 one:refs/tags/libcrane-nightly-2026-12-29", try night_tags.pushCommand(arena, still, "one"));
    // The lander pushed one of them.
    try hub.tags.put(testing.allocator, tags[0], "one");
    try testing.expectEqualStrings(tags[1], (try night_tags.missing(arena, hub.world(), &tags, "one"))[0]);
    try hub.tags.put(testing.allocator, tags[1], "one");
    try testing.expectEqual(0, (try night_tags.missing(arena, hub.world(), &tags, "one")).len);
    // What was refused at the beginning may be allowed later: main's workflows are as they were.
    hub.tags.clearRetainingCapacity();
    hub.main = "one";
    try testing.expectEqual(0, (try night_tags.missing(arena, hub.world(), &tags, "one")).len);
}

test "a night that failed leaves no tag, and the tag of one that is published stays" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var hub: Hub = .{ .main = "two", .workflows = &.{ .{ "one", 'a' }, .{ "two", 'a' } } };
    defer hub.deinit();
    // What another run of this night left is taken for its own commit.
    try hub.tags.put(testing.allocator, tags[0], "one");
    try testing.expectEqual(0, (try night_tags.begin(arena, hub.world(), &tags, "two")).len);
    try testing.expectEqualStrings("two", hub.tags.get(tags[0]).?);
    try night_tags.takeBack(hub.world(), &tags);
    try testing.expectEqual(0, hub.tags.count());
    // Published by a run before this one: people have it. A second run gives it other files.
    try hub.tags.put(testing.allocator, tags[0], "one");
    try hub.published.put(testing.allocator, tags[0], {});
    try testing.expectEqual(0, (try night_tags.begin(arena, hub.world(), &tags, "two")).len);
    try testing.expectEqualStrings("one", hub.tags.get(tags[0]).?);
    try testing.expectEqual(0, (try night_tags.missing(arena, hub.world(), &tags, "two")).len);
    try night_tags.takeBack(hub.world(), &tags);
    try testing.expectEqualStrings("one", hub.tags.get(tags[0]).?);
}

test "finished files say their commit in their notes, and their sums" {
    const full = "e344746ce0123456789abcdef0123456789abcde";
    try testing.expectEqualStrings(full, night_tags.commitIn("From [e344746ce](https://github.com/crane-casa/crane/commit/" ++ full ++ "), made", "e344746ce").?);
    try testing.expectEqual(null, night_tags.commitIn("From e344746ce, made", "e344746ce"));
    try testing.expectEqual(null, night_tags.commitIn("commit/" ++ full, "aaaaaaaaa"));
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const sums = try night_tags.sumsOf(arena_state.allocator(), "aa  one.tar.gz\nbb  two.tar.gz\n");
    try testing.expectEqual(2, sums.len);
    try testing.expectEqualStrings("bb", sums[1].hex);
    try testing.expectEqualStrings("two.tar.gz", sums[1].file);
}
