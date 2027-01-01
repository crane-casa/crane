//! What script can see is never what a collection changes (lane ins653; GitHub #653, #758, #921).
//!
//! A component that a page drops goes in one of several ways: whole, with the last of its wrappers, or node by node through
//! its destruction chains, at once or by the agent's queue; and its nodes' storage is written into again. Which way it is
//! depends on what hangs from it, and on which of its wrappers a collection finds dead first. The other files of this lane
//! give each case by itself. This one gives them together: component_walk.js is a walk of random steps over components, which
//! says after each what script sees of a random node that it kept, and after each round the whole of every tree that one of
//! them is in.
//!
//! - Taken twice from the same seed, in one page with collections at random steps and in another with none that it asks for,
//!   the walk says the same.
//! - It says what Chrome says: component_walk_chrome_160.txt has a number for each round of forty walks, made with
//!   component_walk.html, and here they are taken with collections. What Chrome does otherwise than the standard is left out,
//!   and component_walk.js names it.
//! - When script lets everything go, as many nodes live as did before.
//!
//! In a Debug build each node that is freed the plain way takes its chain beside it, which has to find nothing left
//! (dom.plain_teardown), and what is freed is poison.
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const dom = h.dom;
const runtime = h.runtime;
const engine = h.engine;
const give_up = @import("give_up");

const walk = @embedFile("component_walk.js");
const steps = 60;

fn scopeOf(page: h.Page) !*runtime.BrowserScope {
    return runtime.BrowserScope.ofInstance((try page.node("document")).instance());
}

fn queueOf(page: h.Page) *runtime.gc.DeferredTeardown {
    return engine.deferredTeardownOf(page.browser.getAgent().?).?;
}

/// Everything goes that nothing holds.
fn settle(page: h.Page) !void {
    const deadline = give_up.Deadline.default();
    // counted wait: three rounds, each until nothing is left to go.
    for (0..3) |_| {
        try page.run("TestUtils.gc(); TestUtils.gc();");
        while (true) {
            _ = try page.browser.runEventLoopBlocking(20);
            if (queueOf(page).isEmpty()) break;
            if (deadline.expired()) return error.TestConditionNeverCame;
        }
    }
}

fn begin(page: h.Page, seed: u32, collects: bool, chrome: []const u8) !void {
    var buffer: [128]u8 = undefined;
    try page.run(try std.fmt.bufPrint(&buffer, "walk.begin({d}, {{ collects: {}, chrome: '{s}' }});", .{ seed, collects, chrome }));
}

/// What a round said, and with the end of its script its microtasks run. The caller's to free.
fn roundOf(page: h.Page) ![]u8 {
    try page.run(std.fmt.comptimePrint("globalThis.said = walk.round({d});", .{steps}));
    return engine.evaluateClassicScriptToString(page.browser.getRealm() orelse return error.NoRealm, .{ .utf8 = "said" }, "", null, testing.allocator, .{ .report = ignore });
}

fn ignore(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}

fn expectSame(seed: u32, round: usize, expected: []const u8, actual: []const u8) !void {
    if (std.mem.eql(u8, expected, actual)) return;
    var at: usize = 0;
    while (at < expected.len and at < actual.len and expected[at] == actual[at]) at += 1;
    const from = std.mem.lastIndexOfScalar(u8, expected[0..at], '\n') orelse 0;
    std.debug.print("seed {d}, round {d}: without a collection\n{s}\nand with some\n{s}\n", .{ seed, round, expected[from..@min(expected.len, at + 200)], actual[from..@min(actual.len, at + 200)] });
    return error.ACollectionIsSeen;
}

const rounds_of_two = 12;

fn walkTwice(seed: u32) !void {
    var said: [rounds_of_two][]u8 = undefined;
    var kept: usize = 0;
    defer for (said[0..kept]) |one| testing.allocator.free(one);
    {
        const page = try h.Page.open();
        defer page.close();
        try page.run(walk);
        try begin(page, seed, false, "");
        for (&said) |*one| {
            one.* = try roundOf(page);
            kept += 1;
        }
    }
    const page = try h.Page.open();
    defer page.close();
    try page.run(walk);
    // The same walk first: what a page keeps for good is made, as each document's inert one for the contents of its templates,
    // and the second begins in storage that was anything.
    try begin(page, seed, true, "");
    for (0..rounds_of_two) |_| testing.allocator.free(try roundOf(page));
    try page.run("walk.end();");
    try settle(page);
    const scope = try scopeOf(page);
    const live = dom.instance_bridge.entryCount(scope);
    const before = queueOf(page).books;
    try begin(page, seed, true, "");
    for (said, 0..) |expected, round| {
        const now = try roundOf(page);
        defer testing.allocator.free(now);
        try expectSame(seed, round, expected, now);
        // The queue's trees go between two tasks after some rounds, and at a return to script after the others.
        if (round % 3 == 0) _ = try page.browser.runEventLoopBlocking(1);
    }
    try dom.refcount.verifyTree(try page.node("document"));
    try page.run("walk.end(); said = null;");
    try settle(page);
    const after = queueOf(page).books;
    const lone = after.freed_lone - before.freed_lone;
    const queued = after.queued - before.queued;
    const plain = after.freed_plain - before.freed_plain;
    const freed = after.freed_nodes - before.freed_nodes;
    errdefer std.debug.print("seed {d}: {d} live for {d}; {d} trees went with their last wrapper and {d} by the queue, {d} of {d} nodes the plain way\n", .{ seed, dom.instance_bridge.entryCount(scope), live, lone, queued, plain, freed });
    try testing.expectEqual(live, dom.instance_bridge.entryCount(scope));
    // Each way was taken.
    try testing.expect(lone >= 20 and queued >= 20 and plain >= 200 and freed > plain);
}

fn walks() !void {
    for ([_]u32{ 1, 653, 758 }) |seed| try walkTwice(seed);
}

test "a page that makes, moves, clones and drops components at random sees nothing of what a collection frees" {
    try h.onFreshThread(walks);
}

/// A walk of a kind, its seed, and the number of each of its rounds (component_walk.html).
const of_chrome = @embedFile("component_walk_chrome_160.txt");

fn asChrome() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(walk);
    var walked: usize = 0;
    var others: usize = 0;
    var lines = std.mem.tokenizeScalar(u8, of_chrome, '\n');
    // Every third walk, from another one on in each run: a day has more than three hundred.
    const from = testing.random_seed % 3;
    var at: usize = 0;
    while (lines.next()) |line| {
        if (line[0] == '#') continue;
        at += 1;
        if (at % 3 != from) continue;
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        const kind = words.next().?;
        const seed = try std.fmt.parseInt(u32, words.next().?, 10);
        try begin(page, seed, true, kind);
        var round: usize = 0;
        while (words.next()) |word| : (round += 1) {
            const said = try roundOf(page);
            defer testing.allocator.free(said);
            var sum: u32 = 0;
            for (said) |c| sum = sum *% 31 +% c;
            if (sum == try std.fmt.parseInt(u32, word, 16)) continue;
            std.debug.print("{s} {d}: round {d} is another than Chrome's (component_walk.html#{s}:{d} prints it in any browser)\n{s}\n", .{ kind, seed, round, kind, seed, said });
            others += 1;
            break;
        }
        try page.run("walk.end();");
        walked += 1;
    }
    try testing.expect(at >= 40 and walked >= 13);
    try testing.expectEqual(@as(usize, 0), others);
}

test "the walk over components sees in each round, with collections, what it sees in Chrome 160" {
    try h.onFreshThread(asChrome);
}
