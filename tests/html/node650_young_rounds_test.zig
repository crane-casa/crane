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
    .{ .name = "elements with a property of the page's", .make = "globalThis.make = (n) => { for (let i = 0; i < n; i++) document.createElement('div').mark = i; };" },
    .{
        .name = "elements of a class that the page wrote",
        .make =
        \\class XOwn extends HTMLElement { constructor() { super(); this.at = { i: 1 }; } }
        \\customElements.define('x-own', XOwn);
        \\globalThis.make = (n) => { for (let i = 0; i < n; i++) (i % 2 ? document.createElement('x-own') : new XOwn()).nodeType; };
        ,
    },
    .{
        .name = "documents",
        .make =
        \\const text = '<ul>' + '<li>one <b>and</b> more</li>'.repeat(100) + '</ul>';
        \\globalThis.make = (n) => { for (let i = 0; i < n; i++) new DOMParser().parseFromString(text, 'text/html').body.childNodes.length; };
        ,
    },
    .{
        .name = "documents by createHTMLDocument()",
        .make =
        \\const text = '<ul>' + '<li>one <b>and</b> more</li>'.repeat(100) + '</ul>';
        \\globalThis.make = (n) => { for (let i = 0; i < n; i++) { const d = document.implementation.createHTMLDocument('t'); d.body.innerHTML = text; d.querySelectorAll('b').length; } };
        ,
    },
    .{
        .name = "the contents of templates",
        .make =
        \\const text = '<ul>' + '<li>one <b>and</b> more</li>'.repeat(100) + '</ul>';
        \\globalThis.make = (n) => { for (let i = 0; i < n; i++) { const t = document.createElement('template'); t.innerHTML = text; t.content.childNodes.length; } };
        ,
    },
};

/// A page whose young generation has grown to its most, and tasks of it that make 1 MB of nodes each.
const Tasks = struct {
    page: h.Page,
    probes: natural_collection.Probes = .{},
    /// How many hold 1 MB.
    each: usize = 0,
    done: usize = 0,

    /// `by_the_clock`: how many of the full ones V8 had for the time that had gone by, and not for what the page held.
    const Seen = struct { youngs: usize, fulls: usize, by_the_clock: usize, most: usize };

    fn open(self: *Tasks, make: []const u8) !void {
        self.* = .{ .page = try h.Page.open() };
        errdefer self.page.close();
        const page = self.page;
        try self.probes.define(page.browser.getRealm() orelse return error.NoRealm);
        try page.run("globalThis.done = 0; globalThis.task = (n) => setTimeout(() => { make(n); done++; }, 0);");
        try page.run(make);
        const memory = &page.browser.scope.dom_memory;
        const before = memory.held();
        try page.run("make(20);");
        self.each = mb / ((memory.held() - before) / 20) + 1;
        try page.run("TestUtils.gc();");
        _ = try page.browser.runEventLoopBlocking(20);
        // They live through a few young collections: V8 lets its young generation grow to its most. (No collection is asked for after
        // that: a full one has it shrink again.)
        try page.run("{ const kept = []; for (let i = 0; i < 400000; i++) kept.push({ a: i }); }");
        _ = try page.browser.runEventLoopBlocking(20);
    }

    /// `count` of them, one after the other: the collections that came, and the most that waited for one.
    ///
    /// What waits for a collection is what no collection has found dead yet (ExternalMemory.live). What the last one found dead waits too, but
    /// for the event loop, which frees such trees between two tasks for four milliseconds at a time (src/browser/event_loop.zig,
    /// `deferred_teardown_turn_ns`): a document of this test is 68 KB in 500 nodes, and twelve of them go in that time, or two under the thread
    /// checker (GitHub #2496). So how much of these there is between two tasks is the host's speed, and says nothing of when collections come. That
    /// they go is asked of its own (`allDeadGo`).
    fn run(self: *Tasks, count: usize) !Seen {
        const page = self.page;
        const memory = &page.browser.scope.dom_memory;
        const start = memory.live;
        const full = try number(page, "fullCollections()");
        const by_the_clock = try number(page, "fullCollectionsByTheClock()");
        const young = try number(page, "minorCollections()");
        var most: usize = 0;
        var source: [64]u8 = undefined;
        for (0..count) |_| {
            try page.run(try std.fmt.bufPrint(&source, "task({d});", .{self.each}));
            self.done += 1;
            try untilDone(page, self.done);
            // The next turn begins with what the last one left.
            _ = try page.browser.runEventLoopBlocking(0);
            most = @max(most, memory.live -| start);
        }
        return .{
            .youngs = try number(page, "minorCollections()") - young,
            .fulls = try number(page, "fullCollections()") - full,
            .by_the_clock = try number(page, "fullCollectionsByTheClock()") - by_the_clock,
            .most = most,
        };
    }

    /// What the collections found dead goes, as soon as the loop has turned for it.
    fn allDeadGo(self: *Tasks) !void {
        const deadline = give_up.Deadline.default();
        while (self.page.browser.scope.dom_memory.dying != 0) {
            if (!deadline.on("the trees that were found dead")) return error.DeadTreesStay;
            _ = try self.page.browser.runEventLoopBlocking(0);
        }
    }

    /// Each task's nodes are dropped as it makes them, and the collection comes between two tasks.
    fn expectOneForFour(seen: Seen, count: usize, name: []const u8) !void {
        errdefer std.debug.print("{s}: at most {d} KB waited of {d} tasks of 1 MB, with {d} young collections and {d} full ones, {d} of them by the clock\n", .{ name, seen.most / 1024, count, seen.youngs, seen.fulls, seen.by_the_clock });
        try testing.expect(seen.most <= 6 * mb);
        // (One may be a full one still: of what the page kept for a while. And V8 has two of whatever is there once eight seconds have
        // gone by in which the page allocated little: on a slow host, or under the thread checker, in the middle of this.)
        try testing.expect(seen.fulls - seen.by_the_clock <= 1);
        try testing.expect(seen.youngs + seen.fulls >= count / 6);
    }
};

fn droppedInTasks(comptime kind: Kind) !void {
    var tasks: Tasks = undefined;
    try tasks.open("{ " ++ kind.make ++ " }");
    defer tasks.page.close();
    try Tasks.expectOneForFour(try tasks.run(20), 20, kind.name);
    try tasks.allDeadGo();
}

/// Elements that the page keeps, and then such as it drops.
fn keptAndThenDropped() !void {
    var tasks: Tasks = undefined;
    try tasks.open("globalThis.kept = []; globalThis.keeps = true; globalThis.make = (n) => { for (let i = 0; i < n; i++) { const e = document.createElement('div'); if (keeps) kept.push(e); } };");
    defer tasks.page.close();
    {
        const seen = try tasks.run(40);
        errdefer std.debug.print("a page that keeps 40 MB of elements: {d} young collections, and {d} full ones\n", .{ seen.youngs, seen.fulls });
        // One for every 4 MB were eight and more. (V8 has one of its own when its young generation is full.)
        try testing.expect(seen.youngs <= 4);
    }
    try tasks.page.run("keeps = false;");
    // V8's next collection is waited for first, whose last had found them alive. (Another may have begun to mark meanwhile.)
    {
        const seen = try tasks.run(160);
        errdefer std.debug.print("the same page, which drops 160 MB: {d} young collections, and {d} full ones, {d} of them by the clock\n", .{ seen.youngs, seen.fulls, seen.by_the_clock });
        try testing.expect(seen.fulls - seen.by_the_clock <= 3);
    }
    try Tasks.expectOneForFour(try tasks.run(40), 40, "elements again");
}

/// What the last tasks of a page dropped, less than brings a collection between two of them, and then nothing more to do.
fn droppedAndRested() !void {
    var tasks: Tasks = undefined;
    try tasks.open("{ " ++ kinds[0].make ++ " }");
    defer tasks.page.close();
    const page = tasks.page;
    const agent = page.browser.getAgent() orelse return error.NoAgent;
    const memory = &page.browser.scope.dom_memory;
    // counted wait: a round is one more when V8 had a full collection of its own in the last, for what the page kept before.
    for (0..8) |_| {
        // (Behind a collection that they brought, two tasks' worth waits.)
        while ((try tasks.run(1)).youngs == 0) {}
        const start = memory.held();
        const seen = try tasks.run(2);
        const fulls = try number(page, "fullCollections()");
        const youngs = try number(page, "minorCollections()");
        if (seen.youngs + seen.fulls != 0 or memory.held() < start + mb) continue;
        const waiting: give_up.Deadline = .default();
        while (memory.held() > start + mb / 4) {
            if (h.engine.nextEngineTaskDelay(agent) == null and try number(page, "minorCollections()") == youngs) return error.TheLoopSleepsOnWhatThePageDropped;
            if (!waiting.on("what the page dropped")) return error.WhatThePageDroppedStays;
            _ = try page.browser.runEventLoopBlocking(20);
        }
        if (try number(page, "fullCollections()") == fulls) return;
    }
    return error.FullCollectionsAlone;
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

test "rows1: documents that a page parses or makes, reads and drops in its tasks bring a young collection for every 4 MB of them, and so do the contents of templates (GitHub #2423)" {
    if (!try wrappersAreYoung()) return error.SkipZigTest;
    try h.onFreshThread(struct {
        fn run() !void {
            inline for (kinds[5..]) |kind| try droppedInTasks(kind);
        }
    }.run);
}

/// Whether a new wrapper has no handle of the engine's before a collection finds it alive: on V8, but for a build that says
/// -Dv8-young-objects=false. In any other one that script has changed waits for a full collection.
fn wrappersAreYoung() !bool {
    const counters = try h.engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |counter| if (std.mem.eql(u8, counter.name, "young_wrappers")) return counter.value == 1;
    return false;
}

test "node650: elements that the page has changed, and those of a class that it wrote, go in the same young collections: nothing else holds them" {
    if (!try wrappersAreYoung()) return error.SkipZigTest;
    try h.onFreshThread(struct {
        fn run() !void {
            try droppedInTasks(kinds[3]);
            try droppedInTasks(kinds[4]);
        }
    }.run);
}

test "node650: a page that keeps its elements has few young collections for them, and has them back when it drops the next" {
    try h.onFreshThread(keptAndThenDropped);
}

test "node650: what the last tasks of a page dropped goes when the page rests, by a young collection" {
    try h.onFreshThread(droppedAndRested);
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
