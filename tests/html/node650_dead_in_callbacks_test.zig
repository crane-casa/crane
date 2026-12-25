//! Nodes that a page makes and drops in each of its tasks (GitHub #1075).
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
const Browser = h.browser_mod.Browser;

/// What the Browser's books say where the page's script says `console.log(...)`: inside its callback.
const Reader = struct {
    browser: *Browser,
    said: usize = 0,
    last: Books = .{},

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

    fn report(context: *anyopaque, _: *const Browser.developer_console.Message) void {
        const self: *Reader = @ptrCast(@alignCast(context));
        self.last = books(self.browser);
        self.said += 1;
    }

    /// The event loop turns until the page said something once more.
    fn wait(self: *Reader) !Books {
        const before = self.said;
        const deadline = give_up.Deadline.default();
        while (self.said == before) {
            _ = try self.browser.runEventLoopBlocking(20);
            if (deadline.expired()) return error.TestConditionNeverCame;
        }
        return self.last;
    }
};

const page_start =
    \\// A young collection or some, in the middle of a callback, and the returns to it that follow.
    \\globalThis.young = () => { for (let i = 0; i < 300000; i++) globalThis.garbage = [i]; for (let i = 0; i < 100; i++) document.body.nodeType; };
    \\globalThis.make = (n) => { for (let i = 0; i < n; i++) document.createElement('div').nodeType; };
    \\globalThis.makeTexts = (n) => { for (let i = 0; i < n; i++) document.createTextNode('some text').nodeType; };
    \\// The end of what a task drops is found by the next one's collection.
    \\globalThis.task = (make) => setTimeout(() => { make(2000); young(); make(4000); young(); make(2000); console.log('done'); }, 0);
;

fn writtenWhereTheLastWere() !void {
    const page = try h.Page.open();
    defer page.close();
    var reader: Reader = .{ .browser = page.browser };
    try page.browser.attachDeveloperConsole(.{ .context = &reader, .report = Reader.report });
    defer page.browser.detachDeveloperConsole();
    try page.run(page_start);
    for ([_][]const u8{ "task(make);", "task(makeTexts);" }) |task| {
        var before: usize = 0;
        for (0..8) |round| {
            try page.run(task);
            const asked = (try reader.wait()).asked;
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
    var reader: Reader = .{ .browser = page.browser };
    try page.browser.attachDeveloperConsole(.{ .context = &reader, .report = Reader.report });
    defer page.browser.detachDeveloperConsole();
    try page.run(page_start);
    try page.run("make(100); young(); TestUtils.gc();");
    _ = try page.browser.runEventLoopBlocking(20);
    const start = Reader.books(page.browser);
    for (0..3) |round| {
        // A task that drops many and ends, and one whose collection finds them: they wait for its end.
        try page.run("setTimeout(() => { make(20000); console.log('made'); }, 0);");
        const made = try reader.wait();
        try page.run("setTimeout(() => { young(); console.log('found'); }, 0);");
        const found = try reader.wait();
        errdefer std.debug.print("round {d}: told {d} at the start, {d} with them made, {d} with them found; held {d}, {d}, {d}; {d} predicted\n", .{ round, start.told, made.told, found.told, start.held, made.held, found.held, found.predicted });
        const theirs = made.held - start.held;
        try testing.expect(theirs > 3_000_000);
        // They are there still, but for those that a collection found sooner, and known to be dead: about what they hold.
        const wait = found.held - start.held;
        try testing.expect(wait > theirs / 2);
        try testing.expect(found.predicted >= wait / 10 * 9 and found.predicted <= wait / 10 * 11);
        try testing.expect(found.told <= start.told + theirs / 10);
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
