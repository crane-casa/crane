//! Nodes that a page makes and drops in each of its tasks (GitHub #1360).
//!
//! Most of a page's script runs in callbacks. What a callback made and dropped is freed inside it, but a collection finds the dead of the
//! callback before together with those, and they wait: a native frame below may have one in its hand. They are let go of when no callback is
//! on the stack.
//!
//! - They leave their storage to the page's next nodes as the others do, late as they come (runtime.DeadStorage). It was given to those
//!   that went first, and these gave theirs to the heap, which was asked for as many again in the next task.
//! - The engine is not told that they live (runtime.gc.ExternalMemory.waits). It was, and a page that dropped 200,000 texts in each of its
//!   tasks had a full collection for every few young ones from its second second on, each of which made it start with new memory.
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const runtime = h.runtime;
const give_up = @import("give_up");
const Probes = @import("natural_collection.zig").Probes;
const Browser = h.browser_mod.Browser;

/// What the Browser's books say where the page's script says `console.log(...)`: inside its callback.
const Reader = struct {
    browser: *Browser,
    /// How often the page said something, and what the books said the last times.
    said: usize = 0,
    then: [4]Books = @splat(.{}),
    probes: Probes = .{},

    const Books = struct {
        /// What the engine is told is alive, what the nodes hold that nobody freed, and what of that is known to be dead.
        told: usize = 0,
        held: usize = 0,
        predicted: usize = 0,
        /// How many blocks the heap was asked for.
        asked: usize = 0,
    };

    fn books(browser: *Browser) Books {
        const memory = &browser.scope.dom_memory;
        return .{ .told = memory.told(), .held = memory.held(), .predicted = memory.predicted, .asked = browser.scope.slab.stats().total_allocated };
    }

    /// `self` stays where it is: the page borrows its functions, and the Browser reports to it.
    fn begin(self: *Reader, page: h.Page) !void {
        self.* = .{ .browser = page.browser };
        try self.probes.define(page.browser.getRealm() orelse return error.NoRealm);
        try page.browser.attachDeveloperConsole(.{ .context = self, .report = report });
        try page.run(page_start);
    }

    fn report(context: *anyopaque, _: *const Browser.developer_console.Message) void {
        const self: *Reader = @ptrCast(@alignCast(context));
        self.then[self.said % self.then.len] = books(self.browser);
        self.said += 1;
    }

    /// The event loop turns until the page said something `count` times more: what the books said each time.
    fn wait(self: *Reader, comptime count: usize) ![count]Books {
        const before = self.said;
        const deadline = give_up.Deadline.default();
        while (self.said < before + count) {
            _ = try self.browser.runEventLoopBlocking(20);
            if (deadline.expired()) return error.TestConditionNeverCame;
        }
        var all: [count]Books = undefined;
        for (&all, before..) |*one, at| one.* = self.then[at % self.then.len];
        return all;
    }
};

const page_start =
    \\// A young collection of the engine's own, in the middle of a callback: arrays that nobody keeps, until one has run. And a return
    \\// to script after it, where what it found is let go of.
    \\globalThis.young = () => { const at = minorCollections(); let last; while (minorCollections() === at) last = new Array(1 << 14).fill(0); returns(); };
    \\globalThis.returns = () => { for (let i = 0; i < 4; i++) document.body.title = 'x' + i; };
    \\globalThis.make = (n) => { for (let i = 0; i < n; i++) document.createElement('div').nodeType; };
    \\globalThis.makeTexts = (n) => { for (let i = 0; i < n; i++) document.createTextNode('some text').nodeType; };
    \\// Trees of two, of which script holds each.
    \\globalThis.makeTrees = (n) => { for (let i = 0; i < n; i++) document.createElement('p').appendChild(document.createElement('b')).nodeType; };
    \\// The end of what a task drops is found by the next one's collection.
    \\globalThis.task = (make) => setTimeout(() => { make(2000); young(); make(4000); young(); make(2000); console.log('done'); }, 0);
;

fn writtenWhereTheLastWere() !void {
    const page = try h.Page.open();
    defer page.close();
    var reader: Reader = undefined;
    try reader.begin(page);
    defer page.browser.detachDeveloperConsole();
    for ([_][]const u8{ "task(make);", "task(makeTexts);" }) |task| {
        var before: usize = 0;
        for (0..8) |round| {
            try page.run(task);
            const asked = (try reader.wait(1))[0].asked;
            errdefer std.debug.print("{s} round {d}: {d} of 8000 were asked of the heap\n", .{ task, round, asked - before });
            // The first rounds make what the storage and the dead that wait are, once each.
            if (round >= 4) try testing.expect(asked - before <= 800);
            before = asked;
        }
    }
    try page.run("TestUtils.gc();");
}

test "node650: the nodes that a page makes and drops in each of its tasks are written where the last ones were" {
    try h.onFreshThread(writtenWhereTheLastWere);
}

fn toldOfNoneThatIsDead() !void {
    const page = try h.Page.open();
    defer page.close();
    var reader: Reader = undefined;
    try reader.begin(page);
    defer page.browser.detachDeveloperConsole();
    try page.run("make(100); young(); TestUtils.gc();");
    _ = try page.browser.runEventLoopBlocking(20);
    const start = Reader.books(page.browser);
    // A look at a few says what lone nodes hold; of trees that several wrappers hold the end of a full collection's marking says it, and
    // a look that knows less takes nothing back.
    const kinds = [_][]const u8{
        "setTimeout(() => { make(20000); console.log('made'); }, 0); setTimeout(() => { young(); console.log('found'); make(8000); young(); console.log('again'); make(8000); young(); console.log('again'); }, 0);",
        "setTimeout(() => { makeTrees(10000); console.log('made'); }, 0); setTimeout(() => { TestUtils.gc(); returns(); console.log('found'); makeTrees(4000); TestUtils.gc(); returns(); console.log('again'); make(8000); young(); console.log('again'); }, 0);",
    };
    for (0..6) |round| {
        // A task that drops many and ends, and one whose collections find them, and what it dropped itself: the others wait for its end.
        // Both are queued at once: a loop that has nothing to do between them has a page at rest once 100 ms are over, on a slow host
        // too, and what the first one dropped goes then.
        try page.run(kinds[round % 2]);
        const said = try reader.wait(4);
        const made = said[0];
        const theirs = made.held - start.held;
        try testing.expect(theirs >= 20_000 * 100);
        for (said[1..], 0..) |found, collection| {
            errdefer std.debug.print("round {d}, collection {d}: told {d} at the start, {d} with them made, {d} with them found; held {d}, {d}, {d}; {d} predicted\n", .{ round, collection, start.told, made.told, found.told, start.held, made.held, found.held, found.predicted });
            // They are there still, but for those that a collection found sooner, and known to be dead: about what they hold.
            const wait = found.held - start.held;
            try testing.expect(wait > theirs / 2);
            try testing.expect(found.predicted >= wait / 10 * 9 and found.predicted <= wait / 10 * 11);
            try testing.expect(found.told <= start.told + theirs / 10);
        }
        // When the task is over they go, and every book is as it was.
        try page.run("TestUtils.gc();");
        const deadline = give_up.Deadline.default();
        while (page.browser.scope.dom_memory.held() > start.held + 4096) {
            _ = try page.browser.runEventLoopBlocking(20);
            if (deadline.expired()) return error.TestConditionNeverCame;
        }
        try testing.expectEqual(@as(usize, 0), page.browser.scope.dom_memory.predicted);
        try testing.expectEqual(page.browser.scope.dom_memory.live, page.browser.scope.dom_memory.held());
    }
}

test "node650: the engine is told of no node that waits for a callback's end that it lives" {
    try h.onFreshThread(toldOfNoneThatIsDead);
}
