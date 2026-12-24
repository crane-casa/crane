//! Lane evt657 round 47 (GitHub #927): the dead objects of a page that drops two kinds in turn do not each look at all the others.
//!
//! The objects that a collection found dead end in rows of one interface, each row in a loop of that interface's own (#973). A look
//! at a row reads the records of up to 64 objects before it reads the first of the objects, and it was taken after every object that
//! ended by itself. A page drops a controller and its signal together, a request and its headers, an observer and its records: there
//! each object looked at the rest of its run and took none of it, 1,700 of the 6,400 instructions of `new AbortController().signal`.
//!
//! The test makes and drops as a page does, and counts the records that the rows looked at beside the objects that ended there.

const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const engine = @import("engine");
const builtin = @import("builtin");

/// How many objects a round makes: several times as many as a realm lets rest before it takes one again.
const round_size = 4_000;
const rounds = 3;

const Made = struct {
    what: []const u8,
    make: []const u8,
    objects: usize,
    /// How many of a hundred objects end in a row, at the least.
    in_rows: usize,
    /// For a hundred objects, how many records are looked at whose object does not end there, at the most.
    in_vain: usize,
};

const made = [_]Made{
    .{ .what = "one kind", .make = "new Event('ping');", .objects = 1, .in_rows = 80, .in_vain = 10 },
    .{ .what = "two kinds in turn", .make = "new AbortController().signal;", .objects = 2, .in_rows = 0, .in_vain = 10 },
    // (A collection may find those of one of them together, before the others.)
    .{ .what = "three kinds in turn", .make = "new AbortController().signal; new Event('ping');", .objects = 3, .in_rows = 0, .in_vain = 10 },
    .{ .what = "two of a kind and one of another", .make = "new EventTarget(); new EventTarget(); new Event('ping');", .objects = 3, .in_rows = 0, .in_vain = 150 },
    .{ .what = "eight of a kind and one of another", .make = "for (let j = 0; j < 8; j++) new Event('ping'); new EventTarget();", .objects = 9, .in_rows = 50, .in_vain = 100 },
};

fn counterOf(name: []const u8) !usize {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |counter| if (std.mem.eql(u8, counter.name, name)) return @intCast(counter.value);
    return error.CounterMissing;
}

fn makeAndDrop(page: h.Page, source: []const u8) !void {
    try page.run(source);
    while (!page.browser.agent_host.deferred_teardown.isEmpty()) _ = try page.browser.runEventLoopBlocking(20);
}

fn looksAndEnds() !void {
    const page = try h.Page.open();
    defer page.close();
    var failed = false;
    for (made) |case| {
        const turns = round_size / case.objects;
        const source = try std.fmt.allocPrint(testing.allocator, "(function () {{ for (let i = 0; i < {d}; i++) {{ {s} }} }})(); TestUtils.gc();", .{ turns, case.make });
        defer testing.allocator.free(source);
        // The first two make the storage that rows leave their objects in, and the count of what the page makes.
        for (0..2) |_| try makeAndDrop(page, source);
        const looks_before = try counterOf("row_looks");
        const ends_before = try counterOf("row_ends");
        for (0..rounds) |_| try makeAndDrop(page, source);
        const objects = rounds * turns * case.objects;
        const looks = (try counterOf("row_looks") - looks_before) * 100 / objects;
        const ends = (try counterOf("row_ends") - ends_before) * 100 / objects;
        if (looks > ends + case.in_vain or ends < case.in_rows) {
            std.debug.print("{s}: for a hundred objects {d} records looked at, {d} at the most in vain, and {d} ended in a row, {d} at the least\n", .{ case.what, looks, case.in_vain, ends, case.in_rows });
            failed = true;
        }
    }
    try testing.expect(!failed);
}

test "evt657 r47: the dead objects of a page that drops several kinds in turn do not each look at all the others" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    try h.onFreshThread(looksAndEnds);
}
