//! What a page's nodes hold brings the engine's next young collection, between two of the page's tasks (GitHub #1382).
//!
//! V8 collects its young generation when that is full of JavaScript. A node's wrapper is 16 bytes of it, with more than a hundred of
//! Crane's behind them, and in a page that has kept some objects for a while the young generation is 8 MB: half a million nodes, 65 MB
//! of them, would come before a young collection. A full one came first, each time. So Crane asks for a young one between two tasks once
//! the page's nodes hold 4 MB more than the last collection left (young_rounds.zig).
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const give_up = @import("give_up");
const natural_collection = @import("natural_collection.zig");

const mb = 1024 * 1024;

/// What a task makes and drops.
const Kind = struct {
    name: []const u8,
    /// `make(n)`: `n` of them.
    make: []const u8,
};

const kinds = [_]Kind{
    .{ .name = "elements", .make = "globalThis.make = (n) => { for (let i = 0; i < n; i++) document.createElement('div').nodeType; };" },
    .{ .name = "texts", .make = "globalThis.make = (n) => { for (let i = 0; i < n; i++) document.createTextNode('some text').nodeType; };" },
    .{
        .name = "copies of a list",
        .make =
        \\const list = document.createElement('ul');
        \\for (let i = 0; i < 100; i++) list.appendChild(document.createElement('li')).append('item ' + i, document.createElement('b'));
        \\globalThis.make = (n) => { for (let i = 0; i < n; i++) list.cloneNode(true).nodeType; };
        ,
    },
};

fn droppedInTasks(comptime kind: Kind) !void {
    const page = try h.Page.open();
    defer page.close();
    var probes: natural_collection.Probes = .{};
    try probes.define(page.browser.getRealm() orelse return error.NoRealm);
    try page.run("globalThis.done = 0; globalThis.task = (n) => setTimeout(() => { make(n); done++; }, 0);");
    try page.run("{ " ++ kind.make ++ " }");
    const memory = &page.browser.scope.dom_memory;
    // How many of them hold 1 MB.
    const before = memory.held();
    try page.run("make(20);");
    const a_megabyte = mb / ((memory.held() - before) / 20) + 1;
    try page.run("TestUtils.gc();");
    _ = try page.browser.runEventLoopBlocking(20);
    // They live through a few young collections: V8 lets its young generation grow to its most. (No collection is asked for after
    // that: a full one has it shrink again.)
    try page.run("{ const kept = []; for (let i = 0; i < 400000; i++) kept.push({ a: i }); }");
    _ = try page.browser.runEventLoopBlocking(20);

    const start = memory.held();
    const full = try number(page, "fullCollections()");
    const young = try number(page, "minorCollections()");
    // Each task's are dropped as it makes them, and the collection comes between two tasks.
    const tasks = 40;
    var most: usize = 0;
    var source: [64]u8 = undefined;
    for (0..tasks) |task| {
        try page.run(try std.fmt.bufPrint(&source, "task({d});", .{a_megabyte}));
        try untilDone(page, task + 1);
        // The next turn begins with what the last one left.
        _ = try page.browser.runEventLoopBlocking(0);
        most = @max(most, memory.held() -| start);
    }
    const fulls = try number(page, "fullCollections()") - full;
    const youngs = try number(page, "minorCollections()") - young;
    errdefer std.debug.print("{s}: at most {d} KB waited of {d} tasks of 1 MB, with {d} young collections and {d} full ones\n", .{ kind.name, most / 1024, tasks, youngs, fulls });
    try testing.expect(most <= 6 * mb);
    // (One may be a full one still: of what the page kept for a while.)
    try testing.expect(fulls <= 1);
    try testing.expect(youngs + fulls >= tasks / 6);
}

fn number(page: h.Page, source: []const u8) !usize {
    const context = page.browser.current_context orelse return error.NoPage;
    const text = try context.evaluateScriptToString(source, testing.allocator);
    defer testing.allocator.free(text);
    return std.fmt.parseInt(usize, text, 10);
}

fn untilDone(page: h.Page, count: usize) !void {
    const deadline = give_up.Deadline.default();
    while (try number(page, "done") < count) {
        _ = try page.browser.runEventLoopBlocking(20);
        if (deadline.expired()) return error.TestConditionNeverCame;
    }
}

test "node650: elements that a page makes and drops in its tasks bring a young collection for every 4 MB of them" {
    try h.onFreshThread(struct {
        fn run() !void {
            try droppedInTasks(kinds[0]);
        }
    }.run);
}

test "node650: texts that a page makes and drops in its tasks bring a young collection for every 4 MB of them" {
    try h.onFreshThread(struct {
        fn run() !void {
            try droppedInTasks(kinds[1]);
        }
    }.run);
}

test "node650: copies of a tree that a page makes and drops in its tasks bring a young collection for every 4 MB of them" {
    try h.onFreshThread(struct {
        fn run() !void {
            try droppedInTasks(kinds[2]);
        }
    }.run);
}

/// How many young collections come in twenty turns of the event loop, in each of which the page makes some garbage of the engine's own.
fn inTwentyTurns(page: h.Page) !usize {
    const before = try number(page, "minorCollections()");
    for (0..20) |_| {
        try page.run("for (let i = 0; i < 40; i++) globalThis.last = new Array(1024).fill(i);");
        _ = try page.browser.runEventLoopBlocking(0);
    }
    return try number(page, "minorCollections()") - before;
}

fn neverSeen() !void {
    const page = try h.Page.open();
    defer page.close();
    var probes: natural_collection.Probes = .{};
    try probes.define(page.browser.getRealm() orelse return error.NoRealm);
    const alone = try inTwentyTurns(page);
    // As nodes that a parser made do: no wrapper of theirs is there to be found dead.
    const memory = &page.browser.scope.dom_memory;
    memory.add(9 * mb);
    defer memory.sub(9 * mb);
    const with_them = try inTwentyTurns(page);
    errdefer std.debug.print("{d} young collections in twenty turns, and {d} beside 9 MB of nodes\n", .{ alone, with_them });
    try testing.expect(with_them <= alone + 2);
}

test "node650: nodes that no script has seen bring one young collection, and not one in each turn" {
    try h.onFreshThread(neverSeen);
}
