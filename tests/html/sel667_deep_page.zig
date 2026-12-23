//! A page as deep as script can make one, for the tests of what reads or changes such a page (GitHub #796, #830). A step that
//! calls itself for each child, or each parent, needs a stack as deep as the tree: it ended the process.
//!
//! Each exercise runs on a page of its own, on a stack that such a step fills.

const std = @import("std");
const Browser = @import("browser").Browser;
const ChurnAllocator = @import("root").poisoning.ChurnAllocator;
pub const Page = @import("edges_node_holders_helpers.zig").Page;

/// A thread-checked build's frames are larger, and how many of them its stack holds is no question about a page: it gets four times as much.
const for_the_checker = if (@import("builtin").sanitize_thread) 4 else 1;

/// The least any thread of Crane's has (the network's). At LEVELS a step has 32 bytes of it for each level: a call takes its return
/// address, its caller's frame and an argument, so none is that small. A page four times as deep on a main thread's stack asks the
/// same, and what costs the square of the depth costs sixteen times as much there (GitHub #878).
const least_stack = 2 * 1024 * 1024 * for_the_checker;

/// What a process gives its main thread (Linux's and macOS's `ulimit -s`); a worker's has twice as much (html.worker_thread).
/// It is what a step needs that calls itself to a written depth: layout for the boxes in one another, a key for its arrays.
const main_stack = 8 * 1024 * 1024 * for_the_checker;

/// `exercise` on a thread of its own with that stack. Its error's trace is that thread's: it is printed there.
fn onStackOf(comptime stack_size: usize, comptime exercise: fn () anyerror!void) !void {
    const Run = struct {
        failure: ?anyerror = null,
        fn thread(self: *@This()) void {
            exercise() catch |err| {
                if (@errorReturnTrace()) |trace| std.debug.dumpErrorReturnTrace(trace);
                self.failure = err;
            };
        }
    };
    var one: Run = .{};
    const thread = try std.Thread.spawn(.{ .stack_size = stack_size }, Run.thread, .{&one});
    thread.join();
    if (one.failure) |err| return err;
}

/// `steps` on a page, on the least stack. The page has `deep(parent, make, levels)` - a chain of `make()`s (`div`s) at
/// least `levels` (LEVELS: 65,536) deep, the last child of `parent`; the bottom one - and `equal(got, wanted)`, which throws.
///
/// The chain is made by putting a copy of it under its bottom, and again. Script that goes down such a tree step by step wraps
/// every element of it, and a collection climbs from each wrapped one to the root: the square of the depth. `:empty` finds the
/// bottom without.
///
/// A deep page is a million blocks: its Browser takes them from the test runner's allocator for churn, which checks for leaks
/// as std.testing.allocator does and records no stack at each.
pub fn on(comptime steps: fn (page: Page) anyerror!void) !void {
    try onStackOf(least_stack, exerciseOf(steps));
}

/// `on` for one script.
///
/// A script whose every step climbs to the root - the style of an element does, and a Debug build's own checks after an
/// insertion - costs the square of the page's depth: it asks for FEW levels, 8,192, each of which has 256 bytes of the stack.
pub fn run(comptime source: []const u8) !void {
    try on(stepsOf(source));
}

/// `on`, on a main thread's stack.
pub fn onMainStack(comptime steps: fn (page: Page) anyerror!void) !void {
    try onStackOf(main_stack, exerciseOf(steps));
}

/// `run`, on a main thread's stack.
pub fn runOnMainStack(comptime source: []const u8) !void {
    try onMainStack(stepsOf(source));
}

fn stepsOf(comptime source: []const u8) fn (page: Page) anyerror!void {
    return struct {
        fn steps(page: Page) anyerror!void {
            try page.run(source);
        }
    }.steps;
}

fn exerciseOf(comptime steps: fn (page: Page) anyerror!void) fn () anyerror!void {
    return struct {
        fn exercise() anyerror!void {
            var churn: ChurnAllocator = .init("a deep page");
            errdefer churn.deinit() catch {};
            {
                const page = try open(churn.allocator());
                defer page.close();
                try steps(page);
            }
            try churn.deinit();
        }
    }.exercise;
}

fn open(allocator: std.mem.Allocator) !Page {
    const browser = try Browser.init(allocator, .{ .snapshot_path = "" });
    errdefer browser.deinit();
    try browser.navigate("about:blank", .window);
    const context = browser.current_context orelse return error.NoPage;
    // An origin that is not opaque: the page has databases.
    try context.loadHTML("<!doctype html><body></body>", .{ .base_url = "http://sel667.test/" });
    const page: Page = .{ .browser = browser };
    try page.run(
        \\globalThis.LEVELS = 65536;
        \\globalThis.FEW = 8192;
        \\globalThis.deep = (parent, make = () => document.createElement('div'), levels = LEVELS) => {
        \\  const top = make();
        \\  let bottom = top;
        \\  for (let depth = 1; depth < levels; depth *= 2) {
        \\    bottom.appendChild(top.cloneNode(true));
        \\    bottom = top.querySelector(':empty');
        \\  }
        \\  parent.appendChild(top);
        \\  return bottom;
        \\};
        \\globalThis.equal = (got, wanted) => { if (JSON.stringify(got) !== JSON.stringify(wanted)) throw new Error('got ' + JSON.stringify(got) + ', not ' + JSON.stringify(wanted)); };
        \\document.body.style.margin = '0';
    );
    return page;
}
