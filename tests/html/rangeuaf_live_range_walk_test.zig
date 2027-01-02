//! A document's live-range list, walked by the mutation algorithms while the
//! ranges script let go of are found dead under the walk (lane rangeuaf).
//!
//! Each walk step that sets a boundary redraws the range's edge to its node
//! (engine.traceChild), an engine call that allocates; the collection that
//! allocation starts first ran, in its prologue, every teardown the previous
//! collection left pending (V8 Heap::CollectGarbage, "Ensure that all pending
//! phantom callbacks are invoked") - the dropped ranges', each leaving the
//! list. The walks held a slice of it and read a vacated slot: SIGSEGV at
//! 0xaaaaaaaaaaaaaaaa in mutation.runLiveRangePreRemoveSteps, from Codex row
//! 73's sl2-cost-selection.html on main.
//!
//! The ranges were 300,000 then, so that the engine collected within a walk by
//! itself. It does so no more at any number, so the tests start the collections:
//! two full ones in each walk, with the step's range in hand
//! (live_range_list.zig `on_step`), and a few hundred ranges are enough. What
//! keeps the walk right is there three times: a collection below an algorithm
//! owes its teardowns to the algorithm's end, the walk holds them, and the list
//! moves the walk past a range that goes. The first two are asked here, and each
//! of the three has its own tests (tests/v8/rangeuaf_deferred_teardown_test.zig,
//! live_range_list.zig).
//!
//! Script keeps every 7th range, so a walk that skipped a range after a
//! removal, or moved one twice, fails an assertion rather than passing.
//! std.testing.allocator, or a DebugAllocator per Browser in the two-thread
//! case, so a leak fails too.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const dom = @import("dom");
const engine = @import("engine");
const onFreshThread = @import("edges_node_holders_helpers.zig").onFreshThread;

const LiveObjects = dom.document_internals.LiveObjects;

/// What one script makes, and how many of them it keeps to its end.
const made = 700;
const kept = 100;

/// "remove" steps 4-7 after 700 ranges were made in the removed node.
const removal_script =
    \\(() => {
    \\  const paragraph = document.body.appendChild(document.createElement('p'));
    \\  const texts = [];
    \\  for (let i = 0; i < 20; i++) texts.push(paragraph.appendChild(document.createTextNode('live range')));
    \\  const kept = [];
    \\  for (let i = 0; i < 700; i++) {
    \\    const range = document.createRange();
    \\    range.setStart(texts[i % 20], i % 2);
    \\    if (i % 7 === 0) kept.push(range);
    \\  }
    \\  const index = Array.prototype.indexOf.call(document.body.childNodes, paragraph);
    \\  paragraph.remove();
    \\  for (const range of kept) {
    \\    if (range.startContainer !== document.body || range.startOffset !== index)
    \\      throw new Error('start not moved: ' + range.startContainer + ' ' + range.startOffset);
    \\    if (range.endContainer !== document.body || range.endOffset !== index)
    \\      throw new Error('end not moved: ' + range.endContainer + ' ' + range.endOffset);
    \\  }
    \\})();
;

/// "split a Text node" steps 7.2-7.5, the same walk over the same list.
const split_script =
    \\(() => {
    \\  const texts = [];
    \\  for (let i = 0; i < 20; i++) texts.push(document.body.appendChild(document.createTextNode('selection text')));
    \\  const kept = [];
    \\  for (let i = 0; i < 700; i++) {
    \\    const range = document.createRange();
    \\    range.setStart(texts[i % 20], 10);
    \\    if (i % 7 === 0) kept.push([range, texts[i % 20]]);
    \\  }
    \\  for (const text of texts) text.splitText(5);
    \\  for (const [range, text] of kept) {
    \\    if (range.startContainer !== text.nextSibling || range.startOffset !== 5)
    \\      throw new Error('split did not move the start');
    \\  }
    \\  for (const text of texts) text.nextSibling.remove();
    \\  for (const text of texts) text.remove();
    \\})();
;

/// Collects twice within each walk of a page's ranges, at its first steps: the second collection's prologue is where the first one's
/// teardowns ran.
const Collector = struct {
    agent: *engine.Agent,
    /// The walk that the last step was of, by the list's innermost one, and how many steps it has had.
    walk: ?*LiveObjects.Walk = null,
    steps: usize = 0,
    collections: usize = 0,
    /// The ranges on the list at the first collection.
    at_first: usize = 0,
    /// Those that left it below a step.
    left: usize = 0,

    fn step(context: *anyopaque, list: *LiveObjects) void {
        const self: *Collector = @ptrCast(@alignCast(context));
        if (self.walk != list.walks or list.walks.?.next == null) self.steps = 0;
        self.walk = list.walks;
        self.steps += 1;
        if (self.steps != 2 and self.steps != 3) return;
        const before = list.count();
        if (self.collections == 0) self.at_first = before;
        self.collections += 1;
        engine.requestGarbageCollection(self.agent);
        self.left += before - list.count();
    }
};

fn runPage(allocator: std.mem.Allocator, script: []const u8) !void {
    const browser = try browser_mod.Browser.init(allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigate("about:blank", .window);
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body></body>", .{ .base_url = "about:blank" });
    const ranges = dom.document_internals.liveRanges(page.document_instance.?) orelse return error.NoRanges;
    var collector: Collector = .{ .agent = browser.getAgent() orelse return error.NoAgent };
    ranges.on_step = .{ .context = &collector, .call = Collector.step };
    defer ranges.on_step = null;
    page.runScript(script) catch |err| {
        std.debug.print("script failed: {s}\n", .{script});
        return err;
    };
    // The collections were within a walk that had every range before it, and none left it there.
    try testing.expect(collector.collections >= 2);
    try testing.expectEqual(@as(usize, made), collector.at_first);
    try testing.expectEqual(@as(usize, 0), collector.left);
    // They found the dropped ones dead, and those went at the end of the algorithm.
    try testing.expect(ranges.count() <= kept + 10);
    // The teardowns still pending run at the turn, outside any walk.
    _ = try browser.runEventLoopBlocking(20);
}

fn removalAfterChurn() !void {
    try runPage(testing.allocator, removal_script);
}

fn splitAfterChurn() !void {
    try runPage(testing.allocator, split_script);
}

test "removing a node after many ranges were made in it moves every live range it holds, with collections in the walk" {
    try onFreshThread(removalAfterChurn);
}

test "splitting text after many ranges were made in it moves every live range it holds, with collections in the walk" {
    try onFreshThread(splitAfterChurn);
}

/// Two Browsers on two threads at once, each walking its own document's
/// list while its own collections find its ranges dead: each Browser's
/// allocator is its own DebugAllocator, so the threads do not take turns on
/// a shared allocator's lock (docs/lessons/testing-a-shared-test-allocator-
/// makes-two-browsers-take-turns.md) and each checks its own leaks.
const Side = struct {
    failure: ?anyerror = null,
    leaked: bool = false,

    fn run(self: *Side) void {
        var debug_allocator: @import("root").poisoning.DebugAllocator(.{ .stack_trace_frames = 0 }) = .init;
        defer self.leaked = debug_allocator.deinit() == .leak;
        runPage(debug_allocator.allocator(), removal_script ++ split_script) catch |err| {
            self.failure = err;
        };
    }
};

test "two Browsers on two threads churn live ranges and walk their own lists at once" {
    var sides: [2]Side = .{ .{}, .{} };
    var threads: [2]std.Thread = undefined;
    for (&threads, &sides) |*thread, *side| thread.* = try std.Thread.spawn(.{}, Side.run, .{side});
    for (threads) |thread| thread.join();
    for (sides) |side| {
        if (side.failure) |err| return err;
        try testing.expect(!side.leaked);
    }
}
