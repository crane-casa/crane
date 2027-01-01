//! How much a session storage area holds is known, and not added up at each write (GitHub #2577): a write costs the same whatever else the page has stored, and the limit
//! is where it was.

const std = @import("std");
const testing = std.testing;
const instruction_count = @import("instruction_count");
const web_storage = @import("html_core").web_storage;

const Shed = web_storage.TraversableStorageShed;
const origin = "https://a.test";
const key: web_storage.StorageKey = .initBorrowed(origin, origin, false);

fn fill(area: anytype, from: usize, to: usize) !void {
    var name: [16]u8 = undefined;
    for (from..to) |i| try area.setItem(try std.fmt.bufPrint(&name, "name {d}", .{i}), "a value");
}

/// What one more of these costs: a name that the area has not, a value that is replaced, a name that goes.
const Way = enum { new, replaced, removed };

fn change(area: anytype, way: Way, from: usize, count: usize) !void {
    var name: [16]u8 = undefined;
    for (0..count) |i| {
        const its = try std.fmt.bufPrint(&name, "name {d}", .{if (way == .new) from + i else i});
        switch (way) {
            .new => try area.setItem(its, "a value"),
            .replaced => try area.setItem(its, "another one"),
            .removed => area.removeItem(its),
        }
    }
}

test "a write costs the same with thirty thousand names in the area as with a few hundred" {
    for (std.enums.values(Way)) |way| {
        var costs: [2]u64 = undefined;
        // (Neither grows its table in these: 300 and 30,000 names are well below where it would.)
        for (&costs, [_]usize{ 300, 30_000 }) |*cost, names| {
            var shed: Shed = web_storage.initTraversableStorageShed(testing.allocator);
            defer shed.deinit();
            var area = try web_storage.getSessionStorage(testing.allocator, &shed, key);
            defer area.deinit();
            try fill(&area, 0, names);
            cost.* = try instruction_count.of(change, .{ &area, way, names, 50 });
        }
        errdefer std.debug.print("{t}: fifty cost {d} instructions beside 300 names, {d} beside 30,000\n", .{ way, costs[0], costs[1] });
        try testing.expect(costs[1] < 3 * costs[0]);
    }
}

test "the limit is for what an area holds now, whoever wrote it, changed it or took it away" {
    const allocator = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const random = prng.random();
    errdefer std.debug.print("seed {d}\n", .{testing.random_seed});
    for (0..20) |_| {
        var sheds: [2]Shed = .{ web_storage.initTraversableStorageShed(allocator), web_storage.initTraversableStorageShed(allocator) };
        defer for (&sheds) |*shed| shed.deinit();
        // What is there, in the plain way: of a few names a value each, or none.
        var plain: [8]?usize = @splat(null);
        // Two documents of the tab have a Storage each. From the middle on they are those of a tab that the first has opened, with a copy of its storage.
        var areas: [2]web_storage.Storage = undefined;
        for (&areas) |*area| area.* = try web_storage.getSessionStorage(allocator, &sheds[0], key);
        defer for (&areas) |*area| area.deinit();
        for (0..400) |step| {
            if (step == 200) {
                try web_storage.web_storage.cloneSessionStorage(&sheds[0], &sheds[1]);
                for (&areas) |*area| {
                    area.deinit();
                    area.* = try web_storage.getSessionStorage(allocator, &sheds[1], key);
                }
            }
            const area = &areas[random.uintLessThan(usize, 2)];
            area.quota = 100;
            const which = random.uintLessThan(usize, plain.len);
            const name = "abcdefgh"[0 .. which + 1];
            switch (random.uintLessThan(u32, 12)) {
                0 => {
                    area.clear();
                    plain = @splat(null);
                },
                1, 2 => {
                    area.removeItem(name);
                    plain[which] = null;
                },
                else => {
                    var value: [40]u8 = undefined;
                    random.bytes(&value);
                    const text = value[0..random.uintAtMost(usize, value.len)];
                    var holds: usize = 0;
                    for (plain, 1..) |length, name_length| if (length) |its| if (name_length != which + 1) {
                        holds += name_length + its;
                    };
                    const fits = holds + name.len + text.len <= 100;
                    const same = if (area.getItem(name)) |its| std.mem.eql(u8, its, text) else false;
                    if (fits or same) {
                        try area.setItem(name, text);
                        plain[which] = text.len;
                    } else try testing.expectError(error.QuotaExceededError, area.setItem(name, text));
                },
            }
            for (plain, 1..) |length, name_length| try testing.expectEqual(length, if (area.getItem("abcdefgh"[0..name_length])) |its| its.len else null);
        }
    }
}
