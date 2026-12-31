//! The array buffers of a page bring its engine's young collections between two tasks, as its nodes do (tests/html/node650_young_rounds_test.zig; GitHub #1942). V8 counts them
//! toward its next full collection alone: a page that reads a long body in pieces, each of which it drops, had one for every 12 MB of it.
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const natural_collection = @import("natural_collection.zig");
const give_up = @import("give_up");

const Seen = struct { youngs: usize, fulls: usize };

fn number(page: h.Page, source: []const u8) !usize {
    const context = page.browser.current_context orelse return error.NoPage;
    const text = try context.evaluateScriptToString(source, testing.allocator);
    defer testing.allocator.free(text);
    return std.fmt.parseInt(usize, text, 10);
}

/// `count` tasks, one after the other, each of which makes a buffer of 1 MB.
fn tasks(page: h.Page, count: usize) !Seen {
    const fulls, const by_the_clock, const youngs = .{ try number(page, "fullCollections()"), try number(page, "fullCollectionsByTheClock()"), try number(page, "minorCollections()") };
    const done = try number(page, "done");
    var source: [64]u8 = undefined;
    try page.run(try std.fmt.bufPrint(&source, "left = {d}; setTimeout(task);", .{count}));
    const deadline = give_up.Deadline.default();
    while (try number(page, "done") < done + count) {
        _ = try page.browser.runEventLoopBlocking(20);
        if (deadline.expired()) return error.TestConditionNeverCame;
    }
    return .{
        .youngs = try number(page, "minorCollections()") - youngs,
        .fulls = try number(page, "fullCollections()") - fulls - (try number(page, "fullCollectionsByTheClock()") - by_the_clock),
    };
}

fn buffers() !void {
    const page = try h.Page.open();
    defer page.close();
    var probes: natural_collection.Probes = .{};
    try probes.define(page.browser.getRealm() orelse return error.NoRealm);
    try page.run("globalThis.done = 0; globalThis.left = 0; globalThis.kept = null; globalThis.task = () => { const b = new Uint8Array(1 << 20); b[b.length - 1] = 1; if (kept) kept.push(b); done++; if (--left) setTimeout(task); }; TestUtils.gc();");
    _ = try page.browser.runEventLoopBlocking(20);
    {
        const seen = try tasks(page, 60);
        errdefer std.debug.print("60 buffers of 1 MB, each dropped: {d} young collections and {d} full ones\n", .{ seen.youngs, seen.fulls });
        // One for every 4 MB, and what is not counted yet of the first.
        try testing.expect(seen.youngs >= 60 / 6 and seen.youngs <= 60 / 3 and seen.fulls <= 1);
    }
    {
        // It keeps them: the next is due at twice as much each time.
        try page.run("globalThis.kept = [];");
        const seen = try tasks(page, 60);
        errdefer std.debug.print("60 buffers of 1 MB that the page keeps: {d} young collections and {d} full ones\n", .{ seen.youngs, seen.fulls });
        try testing.expect(seen.youngs <= 6);
    }
    {
        // And drops the next again. (The first that finds them dead has them come sooner.)
        try page.run("globalThis.kept = null;");
        _ = try tasks(page, 80);
        const seen = try tasks(page, 60);
        errdefer std.debug.print("dropped again: {d} young collections and {d} full ones\n", .{ seen.youngs, seen.fulls });
        try testing.expect(seen.youngs >= 60 / 6 and seen.fulls <= 1);
    }
}

test "the array buffers that a page makes and drops in its tasks bring a young collection for every 4 MB of them" {
    try h.onFreshThread(buffers);
}
