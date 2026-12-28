//! Which of its parent's custom properties a cascade reads (css/custom_reads.zig, GitHub #428): a style is asked by the names that got
//! another value whether it stands. A name that it read and does not hold is a wrong style, so what is noted is held here case by case;
//! that a document's styles come out right by it, tests/html/bst598_root_variable_test.zig holds.
const std = @import("std");
const css = @import("css");
const testing = std.testing;
const cascade_mod = css.cascade;
const custom_reads = css.custom_reads;
const CustomProperties = css.custom_properties.CustomProperties;
const Text = css.custom_properties.Text;
const ComputedStyle = css.computed_style.ComputedStyle;
const DeclarationBlock = css.declarations.DeclarationBlock;
const StoreCache = css.custom_store_cache.StoreCache;
const Sets = custom_reads.Sets;

const parent_text = "--a: 1px; --b: 2px; --gone: var(--nowhere); color: red";

const Scene = struct {
    sets: Sets,
    store: StoreCache,
    root_block: DeclarationBlock,
    root: *ComputedStyle,

    fn init(self: *Scene) !void {
        self.* = .{ .sets = .init(testing.allocator), .store = .init(testing.allocator), .root_block = undefined, .root = undefined };
        self.root_block = try DeclarationBlock.parse(.{ .allocator = testing.allocator }, parent_text);
        self.root = try cascade_mod.cascade(.{ .allocator = testing.allocator, .parent = null, .is_root = true }, &.{.{ .block = &self.root_block, .source = .{ .origin = .author } }});
    }

    fn deinit(self: *Scene) void {
        self.root.destroy();
        self.root_block.deinit();
        self.store.deinit();
        self.sets.deinit();
    }

    /// The names of `asked` that the style of an element with `text` says it read, `stored`: with the store that cascades share.
    fn reads(self: *Scene, text: []const u8, stored: bool, out: *std.ArrayList(u8)) !void {
        var block = try DeclarationBlock.parse(.{ .allocator = testing.allocator }, text);
        defer block.deinit();
        const matched: []const cascade_mod.Matched = &.{.{ .block = &block, .source = .{ .origin = .author } }};
        for (0..if (stored) 2 else 1) |time| {
            var dependencies: cascade_mod.Dependencies = .{};
            const style = try cascade_mod.cascade(.{
                .allocator = testing.allocator,
                .parent = self.root,
                .dependencies = &dependencies,
                .custom_store = if (stored) .{ .cache = &self.store, .generation = 1 } else null,
                .custom_reads = &self.sets,
            }, matched);
            defer style.destroy();
            const from = out.items.len;
            for ([_][]const u8{ "--a", "--b", "--c", "--gone", "--none" }) |name| {
                if (self.sets.reading(&.{css.custom_properties.nameHash(name)}).has(style.custom_reads)) try out.print(testing.allocator, "{s} ", .{name[2..]});
            }
            if (style.custom_reads == .none) try testing.expectEqual(from, out.items.len);
            // What the second element takes from the first one's cascade says the same.
            if (time == 1) {
                try testing.expectEqualStrings(out.items[0..from], out.items[from..]);
                out.items.len = from;
            }
        }
        // The blocks of the store's entries are gone with this one.
        self.store.clear();
    }
};

test "bst598 custom reads: a style says the names whose value it has from its parent's, or left out for being that" {
    var scene: Scene = undefined;
    try scene.init();
    defer scene.deinit();
    var said: std.ArrayList(u8) = .empty;
    defer said.deinit(testing.allocator);
    for ([_][2][]const u8{
        .{ "margin-left: 1px; color: blue", "" },
        .{ "--c: 3px", "" },
        .{ "margin-left: var(--a)", "a " },
        .{ "margin-left: var(--a); padding-left: calc(var(--b) + var(--a))", "a b " },
        .{ "--c: var(--a)", "a " },
        .{ "--c: var(--a); margin-left: var(--c)", "a " },
        .{ "--c: 5px; margin-left: var(--c)", "" },
        // One of its own hides the parent's.
        .{ "--a: 4px; margin-left: var(--a)", "" },
        // It says what the parent has, so its record does not.
        .{ "--a: 1px", "a " },
        .{ "--gone: initial", "gone " },
        .{ "--none: initial", "none " },
        .{ "--a: inherit", "a " },
        .{ "--a: unset; margin-left: var(--b)", "a b " },
        // The one that is there decides whether the other is asked for.
        .{ "margin-left: var(--none, var(--a))", "a none " },
        .{ "margin-left: var(--a, var(--b))", "a " },
        .{ "margin-left: var(--gone, 1px)", "gone " },
        // Both are invalid; the parent has no `--c` either.
        .{ "--a: var(--c); --c: var(--a)", "c " },
        .{ "--c: inherit(--a, 1px)", "a " },
        .{ "width: if(style(--a: 1px): 1px; style(--b: 7px): 2px; else: 3px)", "a " },
        .{ "width: if(style(--a: 3px): 1px; style(--b: 7px): 2px; else: 3px)", "a b " },
        .{ "color: var(--none, inherit)", "none " },
    }) |case| for ([_]bool{ false, true }) |stored| {
        said.clearRetainingCapacity();
        try scene.reads(case[0], stored, &said);
        errdefer std.debug.print("{s}{s}\n", .{ case[0], if (stored) " (with the store)" else "" });
        try testing.expectEqualStrings(case[1], said.items);
    };
    // No place for the names: every one.
    var block = try DeclarationBlock.parse(.{ .allocator = testing.allocator }, "margin-left: 1px");
    defer block.deinit();
    const style = try cascade_mod.cascade(.{ .allocator = testing.allocator, .parent = scene.root }, &.{.{ .block = &block, .source = .{ .origin = .author } }});
    defer style.destroy();
    try testing.expectEqual(custom_reads.Id.all, style.custom_reads);
    try testing.expect(scene.sets.reading(&.{7}).has(.all) and !scene.sets.reading(&.{7}).has(.none));
}

fn number(sets: *Sets, customs: []const u32, longhands: []const u32) custom_reads.Id {
    sets.begin();
    for (customs) |name| sets.note(.customs, name);
    for (longhands) |name| sets.note(.longhands, name);
    return sets.end(sets.customs());
}

test "bst598 custom reads: the same names have one number, whoever read them and in what order" {
    var sets: Sets = .init(testing.allocator);
    defer sets.deinit();
    try testing.expectEqual(custom_reads.Id.none, number(&sets, &.{}, &.{}));
    const three = number(&sets, &.{}, &.{ 9, 4, 7, 4 });
    try testing.expectEqual(three, number(&sets, &.{}, &.{ 7, 9, 4 }));
    try testing.expectEqual(three, number(&sets, &.{ 4, 9 }, &.{ 7, 4 }));
    try testing.expectEqual(three, number(&sets, &.{ 4, 9, 7 }, &.{}));
    const two = number(&sets, &.{ 4, 9 }, &.{});
    try testing.expect(two != three);
    for ([_]struct { []const u32, bool, bool }{
        .{ &.{7}, true, false },
        .{ &.{ 1, 2, 3, 4 }, true, true },
        .{ &.{ 1, 5, 6, 7, 8 }, true, false },
        .{ &.{ 1, 2, 3 }, false, false },
        .{ &.{}, false, false },
    }) |case| {
        const reading = sets.reading(case[0]);
        try testing.expectEqual(case[1], reading.has(three));
        try testing.expectEqual(case[2], reading.has(two));
        try testing.expect(!reading.has(.none) and reading.has(.all));
    }
    // The styles of another generation have other numbers.
    sets.enter(5);
    try testing.expectEqual(@as(usize, 0), sets.sets.items.len);
    try testing.expectEqual(three, number(&sets, &.{8}, &.{}));
    sets.enter(5);
    try testing.expectEqual(three, number(&sets, &.{}, &.{8}));
}

test "bst598 custom reads: more sets than numbers, and more names than a set takes, say more than was read and never less" {
    var sets: Sets = .init(testing.allocator);
    defer sets.deinit();
    var ids: [1500]custom_reads.Id = undefined;
    for (&ids, 0..) |*id, i| {
        const from: u32 = @intCast(i * 3);
        id.* = number(&sets, &.{ from, from + 1 }, &.{from + 2});
    }
    try testing.expectEqual(@as(usize, Sets.max_sets), sets.sets.items.len);
    var said: usize = 0;
    for (ids, 0..) |id, i| for (0..3) |k| {
        const reading = sets.reading(&.{@intCast(i * 3 + k)});
        try testing.expect(reading.has(id));
        for (ids) |other| said += @intFromBool(reading.has(other));
    };
    // A name is asked about: few of the others say yes.
    try testing.expect(said < 3 * ids.len * ids.len / 50);
    // The same names get the number that has them.
    try testing.expect(sets.reading(&.{3000}).has(number(&sets, &.{ 3000, 3001 }, &.{3002})));
    var many: [Sets.max_names + 1]u32 = undefined;
    for (&many, 0..) |*name, i| name.* = @intCast(100_000 + i);
    const every = number(&sets, &many, &.{});
    try testing.expect(sets.reading(&.{100_007}).has(every) and sets.reading(&.{3}).has(every));
    try testing.expectEqual(every, number(&sets, &many, &.{}));
}

fn record(parent: ?*CustomProperties, entries: []const struct { []const u8, ?[]const u8 }) !*CustomProperties {
    var room: [8]CustomProperties.Entry = undefined;
    for (entries, room[0..entries.len]) |of, *entry| entry.* = .{
        .name = try Text.create(testing.allocator, of[0]),
        .value = if (of[1]) |value| try Text.create(testing.allocator, value) else null,
    };
    defer for (room[0..entries.len]) |entry| {
        entry.name.release();
        if (entry.value) |value| value.release();
    };
    return CustomProperties.create(testing.allocator, parent, room[0..entries.len]);
}

test "bst598 custom reads: the names that two records have another value of, whatever they are made of" {
    const base = try record(null, &.{ .{ "--a", "1" }, .{ "--b", "2" }, .{ "--c", null } });
    defer base.release();
    const one = try record(base, &.{ .{ "--b", "3" }, .{ "--d", "4" }, .{ "--e", "5" } });
    defer one.release();
    const other = try record(base, &.{ .{ "--b", "2" }, .{ "--c", "6" }, .{ "--e", "5" }, .{ "--f", null } });
    defer other.release();
    // Not over the same record.
    const flat = try record(null, &.{ .{ "--a", "1" }, .{ "--b", "3" }, .{ "--c", null }, .{ "--d", "4" }, .{ "--e", "5" } });
    defer flat.release();
    for ([_]struct { ?*CustomProperties, ?*CustomProperties, []const []const u8 }{
        .{ null, null, &.{} },
        .{ one, one, &.{} },
        .{ one, flat, &.{} },
        .{ base, null, &.{ "--a", "--b", "--c" } },
        .{ base, one, &.{ "--b", "--d", "--e" } },
        // `--b` is what the record below it says again; a name that is invalid is not one that nobody has.
        .{ base, other, &.{ "--c", "--e", "--f" } },
        .{ one, other, &.{ "--b", "--c", "--d", "--f" } },
        .{ flat, other, &.{ "--b", "--c", "--d", "--f" } },
    }) |case| for ([_][2]?*CustomProperties{ .{ case[0], case[1] }, .{ case[1], case[0] } }) |pair| {
        var names: std.ArrayList(u32) = .empty;
        defer names.deinit(testing.allocator);
        try custom_reads.differing(testing.allocator, pair[0], pair[1], &names);
        try testing.expectEqual(case[2].len, names.items.len);
        try testing.expect(std.sort.isSorted(u32, names.items, {}, std.sort.asc(u32)));
        for (case[2]) |name| try testing.expect(std.mem.indexOfScalar(u32, names.items, css.custom_properties.nameHash(name)) != null);
        // As they are written, some of them twice.
        var written: std.ArrayList([]const u8) = .empty;
        defer written.deinit(testing.allocator);
        try custom_reads.namesDiffering(testing.allocator, pair[0], pair[1], &written);
        for (case[2]) |name| try testing.expect(for (written.items) |one_of_them| {
            if (std.mem.eql(u8, one_of_them, name)) break true;
        } else false);
        for (written.items) |name| try testing.expect(std.mem.indexOfScalar(u32, names.items, css.custom_properties.nameHash(name)) != null);
    };
    for (one.entries, 0..) |entry, i| try testing.expectEqualSlices(u32, &.{@intCast(i)}, one.placesOf(entry.name.hash));
    for ([_]u32{ 0, 1, css.custom_properties.nameHash("--a"), std.math.maxInt(u32) }) |hash| try testing.expectEqual(@as(usize, 0), one.placesOf(hash).len);
}

test "bst598 custom reads: a container's style query asks for each name in it, of a feature and of a value" {
    for ([_]struct { []const u8, []const []const u8 }{
        .{ "(width > 100px)", &.{} },
        .{ "--named", &.{} },
        .{ "style(--a)", &.{"--a"} },
        .{ "card style(--a: var(--b, var(--c))) and (not style(--d: 1px))", &.{ "--a", "--b", "--c", "--d" } },
        .{ "(width > 100px), style(1px < --a <= var(--b))", &.{ "--a", "--b" } },
        .{ "style(--\\61: inherit)", &.{"--a"} },
    }) |case| {
        var list = (try css.container_queries.parse(testing.allocator, case[0])) orelse return error.NoQuery;
        defer list.deinit();
        var compiled = try css.container_queries.compile(testing.allocator, &list);
        defer compiled.deinit();
        errdefer std.debug.print("{s}\n", .{case[0]});
        for ([_][]const u8{ "--a", "--b", "--c", "--d", "--named", "--none" }) |name| {
            const asked = for (case[1]) |one| {
                if (std.mem.eql(u8, one, name)) break true;
            } else false;
            try testing.expectEqual(asked, compiled.asksFor(&.{ 1, css.custom_properties.nameHash(name) }));
        }
    }
    // What a custom function reads is not in the query.
    var list = (try css.container_queries.parse(testing.allocator, "style(--a: --twice(1px))")) orelse return error.NoQuery;
    defer list.deinit();
    var compiled = try css.container_queries.compile(testing.allocator, &list);
    defer compiled.deinit();
    try testing.expect(compiled.asksFor(&.{1}));
}
