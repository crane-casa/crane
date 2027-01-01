//! Lane perf1: the deferred teardown queue's memory bound weighs a garbage
//! tree by its nodes.
//!
//! The queue (runtime.gc.DeferredTeardown) frees garbage trees a slice at a
//! time between tasks, and past `high_water` queued nodes the binding exit
//! back into script frees down to it, so a script that makes garbage cannot
//! grow the queue without bound. The bound counts nodes, so each tree must
//! weigh what it holds: weighed at most 64 nodes (the walk cap the bound
//! used), a page that replaces a list of 900 nodes by innerHTML in a loop -
//! the benchmark suite's dom.inner-html-set - let 1,562 trees of any size
//! wait, 1.39M nodes and 4 GB (perf round 0: the innerhtml page's 3.6 GB).
//! WebKit frees such a tree at once (its last Ref ends in
//! removeDetachedChildrenInContainer, ContainerNodeAlgorithms.cpp); Crane
//! frees it one slice later (refcount design decision D8), bounded by the
//! queue.
//!
//! The case runs ONE script, so no task can turn the event loop - only the
//! bound can free inside it.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const runtime = @import("runtime");
const engine = @import("engine");
const loop_settle = @import("loop_settle.zig");

fn onFreshThread(comptime exercise: fn () anyerror!void) !void {
    const Run = struct {
        fn run(failure: *?anyerror) void {
            exercise() catch |err| {
                failure.* = err;
            };
        }
    };
    var failure: ?anyerror = null;
    const thread = try std.Thread.spawn(.{}, Run.run, .{&failure});
    thread.join();
    if (failure) |err| return err;
}

const Page = struct {
    browser: *browser_mod.Browser,

    fn open() !Page {
        const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
        errdefer browser.deinit();
        try browser.navigate("about:blank", .window);
        const page = browser.current_context orelse return error.NoPage;
        try page.loadHTML("<!doctype html><body></body>", .{ .base_url = "about:blank" });
        _ = try browser.runEventLoopBlocking(20);
        try collect(browser);
        return .{ .browser = browser };
    }

    fn close(self: Page) void {
        self.browser.deinit();
    }

    fn run(self: Page, source: []const u8) !void {
        const page = self.browser.current_context orelse return error.NoPage;
        try page.runScript(source);
    }

    /// Live platform objects of the Browser: its slab's slots in use.
    fn live(self: Page) usize {
        return self.browser.scope.slab.stats().currently_allocated;
    }
};

/// Two full collections from native code, outside any script: the deferred
/// teardown queue drains after each.
fn collect(browser: *browser_mod.Browser) !void {
    const Collect = struct {
        fn steps(data: ?*anyopaque) void {
            engine.requestGarbageCollection(@ptrCast(@alignCast(data.?)));
        }
    };
    const realm = browser.getRealm() orelse return error.NoRealm;
    const agent = browser.getAgent() orelse return error.NoAgent;
    try engine.runInRealm(realm, Collect.steps, agent);
    try engine.runInRealm(realm, Collect.steps, agent);
}

/// One script replaces a connected list of 1,001 nodes (a ul, 500 li, 500
/// texts) 150 times by innerHTML: 149 lists - 149,149 nodes - become
/// garbage, none of them wrapped, so only the counts free them (refcount step
/// 7). Weighed by their nodes, the queue passes high_water (100,000) at the
/// hundredth and the binding exits after it free down to the bound: the
/// script ends with about 100,000 nodes waiting, not every list it dropped.
/// Then the list is removed and a collection drains the queue: every node
/// the script made is gone.
fn replacedListsStayBoundedByTheirNodes() !void {
    const page = try Page.open();
    defer page.close();
    const before = page.live();
    try page.run(
        \\{
        \\  const box = document.body.appendChild(document.createElement('div'));
        \\  box.id = 'box';
        \\  const list = '<ul>' + '<li>x</li>'.repeat(500) + '</ul>';
        \\  for (let i = 0; i < 150; i++) box.innerHTML = list;
        \\}
    );
    const grown = page.live() -| before;
    if (grown >= 125_000) std.debug.print("150 replaced lists of 1,001 nodes in one script: {d} objects still alive at its end\n", .{grown});
    try testing.expect(grown < 125_000);

    try page.run("document.getElementById('box').remove();");
    try collect(page.browser);
    const left = page.live() -| before;
    if (left > 64) std.debug.print("after the list's removal and a collection: {d} objects still alive\n", .{left});
    try testing.expect(left <= 64);
}

test "lists replaced by innerHTML inside one script stay bounded by the queue's high water in nodes, not in trees" {
    try onFreshThread(replacedListsStayBoundedByTheirNodes);
}

// ============================================================================
// Inside a callback (lane mem1, follow-up A)
// ============================================================================

/// The joins a run makes, and what each one drops besides its paragraphs: a
/// list of 1,001 nodes of its host, which no script has an object of.
///
/// (They were 3,000 joins with nothing beside them, 14 objects each: too few
/// for what this is about. The undo history keeps 1,000 of them in either
/// shape, and with no tree freed inside a callback (`runFreshTrees`) one
/// callback peaked at 38,809 objects as with them freed, 1.62 times the
/// spread ones.)
const joins_total = 60;
const joins_each = 10;

/// The peak of the Browser's platform objects while `shape` runs edit4's
/// delete-join row `joins_total` times in a contenteditable host: the most
/// objects alive at once (the slab's `peak_allocated`).
///
/// Until lane hard1 (2026-11-23) this read the slab's capacity, on the
/// premise that a slot is taken only by a live object, so capacity after the
/// run is the most objects ever alive at once. Delayed reuse ended that:
/// the heap's quarantine holds freed slots to the task's end (up to its cap:
/// then 2 MiB, 512 KiB since the user's ruling 2026-11-24), and a bucket
/// claims up to `heap.claim_slots` slots for its next blocks, so capacity is
/// live + quarantined + claimed. One timer callback is
/// one task: on macOS its capacity read 35,840 (70 spans) against 13,312
/// spread - 2.69x, over the bound - at every hard1 tree, and passed with
/// the quarantine's cap at 0. The heap now counts the live high-water mark
/// itself, and the run also checks that what capacity keeps beyond it stays
/// within what the quarantine and the claim may hold.
const JoinShape = enum {
    /// ONE timer callback runs them all: the way a page runs a long loop.
    one_callback,
    /// Timer callbacks of `joins_each`, the loop idle between them.
    spread,
};

/// What a run left to read: its peak, and the nodes the queue freed at
/// binding returns inside callbacks (DeferredTeardown.freed_in_callbacks).
const JoinRun = struct {
    peak: usize,
    freed_in_callbacks: usize,
    /// The slab's capacity: slots taken, live or not.
    capacity: usize = 0,
    /// The slots that can be taken with no live Instance in them: the
    /// Instance slots the quarantine's cap holds, a claim's, and
    /// the span the last allocation opened. The quarantine evicts an entry
    /// at random, whatever its size, so what it holds is the run's frees in
    /// their proportions: its cap divided by the heap bytes the run made per
    /// Instance (every block of either partition, the slots' own included)
    /// is the slots it holds when full.
    retained_bound: usize = 0,
};

fn joinPeak(shape: JoinShape) !JoinRun {
    // The churn tests' allocator: every join makes and frees hundreds of
    // blocks (tests/AGENTS.md, "Tests come first").
    var churn = @import("root").poisoning.ChurnAllocator.init("perf1_garbage_weight_test: delete-joins in timer callbacks");
    var run: JoinRun = .{ .peak = 0, .freed_in_callbacks = 0 };
    {
        const browser = try browser_mod.Browser.init(churn.allocator(), .{ .snapshot_path = "" });
        defer browser.deinit();
        try browser.navigate("about:blank", .window);
        const context = browser.current_context orelse return error.NoPage;
        try context.loadHTML("<!doctype html><body></body>", .{ .base_url = "about:blank" });
        const page: Page = .{ .browser = browser };
        try page.run(
            \\globalThis.host = document.body.appendChild(document.createElement('div'));
            \\host.contentEditable = 'true';
            \\host.focus();
            \\globalThis.joins = (n) => {
            \\  for (let i = 0; i < n; i++) {
            \\    host.innerHTML = '<ul>' + '<li>x</li>'.repeat(500) + '</ul>';
            \\    host.innerHTML = '<p><b>foo</b></p><p><span style="color:red">bar</span></p>';
            \\    const r = document.createRange();
            \\    r.setStart(host.lastChild.firstChild.firstChild, 0);
            \\    r.collapse(true);
            \\    getSelection().removeAllRanges();
            \\    getSelection().addRange(r);
            \\    document.execCommand('delete');
            \\  }
            \\  if (host.childNodes.length !== 1) throw new Error('no join: ' + host.innerHTML);
            \\};
        );
        switch (shape) {
            .one_callback => {
                try page.run(std.fmt.comptimePrint("setTimeout(() => joins({d}), 0);", .{joins_total}));
                try loop_settle.settle(browser);
            },
            .spread => for (0..joins_total / joins_each) |_| {
                try page.run(std.fmt.comptimePrint("setTimeout(() => joins({d}), 0);", .{joins_each}));
                try loop_settle.settle(browser);
            },
        }
        const slab_stats = browser.scope.slab.stats();
        const heap_engine = browser.scope.existingHeapEngine() orelse return error.NoHeap;
        const heap_stats = heap_engine.stats();
        const bytes_made = heap_stats.node.total_requested_bytes + heap_stats.objects.total_requested_bytes;
        const bytes_per_instance = @max(1, bytes_made / @max(1, slab_stats.total_allocated));
        run = .{
            .peak = slab_stats.peak_allocated,
            .freed_in_callbacks = browser.agent_host.deferred_teardown.freed_in_callbacks,
            .capacity = slab_stats.total_capacity,
            .retained_bound = heap_engine.config.quarantine_cap / bytes_per_instance +
                runtime.heap.claim_slots + runtime.SlabAllocator.slots_per_span,
        };
    }
    try churn.deinit();
    return run;
}

/// What one long callback piles up is bounded as a spread run's is: the
/// trees and the collected wrappers' natives it made itself are freed at the
/// binding returns into its own script (the frames below it were suspended
/// before those objects existed - the fresh rule), a slice at a time. Before
/// this, nothing was freed until the callback returned: 8,000 joins in one
/// timer callback peaked at 56.6 MB Zig-side against 5.8 MB spread over 80
/// callbacks (gc_bench, chat2), with 56,000 Ranges and 57,000 queued nodes
/// waiting at the callback's end. Here one callback drops 60,000 nodes, and
/// has a few thousand at most, as each of six has that share them. (What a
/// collection finds dead inside a callback: mem1_callback_report_test, and
/// tests/v8 and tests/runtime beside it.)
fn oneCallbackStaysNearTheSpreadPeak() !void {
    const spread = try joinPeak(.spread);
    const one = try joinPeak(.one_callback);
    errdefer {
        std.debug.print("{d} joins: one callback peaked at {d} objects ({d} nodes freed inside callbacks), callbacks of {d} at {d} ({d})\n", .{ joins_total, one.peak, one.freed_in_callbacks, joins_each, spread.peak, spread.freed_in_callbacks });
        std.debug.print("slots taken: one callback {d} (at most {d} with no live object in them), callbacks of {d} {d} (at most {d})\n", .{ one.capacity, one.retained_bound, joins_each, spread.capacity, spread.retained_bound });
    }
    if (2 * one.peak > 3 * spread.peak) return error.OneCallbackPeakUnbounded;
    // What delayed reuse keeps taken is bounded by the quarantine and the
    // claim, in either shape.
    for ([_]JoinRun{ one, spread }) |run| {
        if (run.capacity -| run.peak > run.retained_bound) return error.RetentionUnbounded;
    }
}

test "delete-joins in one timer callback, each of which drops a long list, peak as the same ones spread over callbacks do" {
    try onFreshThread(oneCallbackStaysNearTheSpreadPeak);
}
