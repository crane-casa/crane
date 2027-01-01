//! Workers of pages in the back/forward cache hold no more of the process's JavaScript heap budget than they use (GitHub #2458): they are parked and hear no notice to give it back, and after three pages
//! with twenty workers each no worker of the browser started any more, each `new Worker` getting its `error` after two seconds.
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const Browser = @import("browser").Browser;
const Site = @import("site.zig").Site;

/// The test build's hook (cage_budget.zig): the budget's capacity; 0: the production one.
extern fn crane_test_set_cage_budget_capacity(bytes: usize) usize;
extern fn crane_test_cage_budget_granted() usize;

const mb = 1024 * 1024;
/// Promised, and not used: room for the page's agent and some seventeen workers that keep what they get at their start, or for eighty that keep the least.
const capacity = 1000 * mb;
const loads = 20;

const script =
    \\globalThis.answer = 'pending';
    \\globalThis.workers = Array.from({ length: 4 }, () => new Worker(URL.createObjectURL(new Blob([`onmessage = (e) => { globalThis.kept = []; for (let i = 0; i < e.data; i++) { const s = String(1e7 + i).repeat(1 << 17); s.charCodeAt(3); kept.push(s); } postMessage(kept.length); }`]))));
    \\globalThis.ask = (megabytes) => { const said = []; answer = 'pending'; for (const w of workers) { w.onmessage = (e) => { said.push(e.data); if (said.length === workers.length) answer = said.join(); }; w.onerror = () => { answer = 'no worker'; }; w.postMessage(megabytes); } return 'asked'; };
    \\ask(0)
;

fn says(browser: *Browser, source: []const u8, want: []const u8) !bool {
    const page = browser.current_context orelse return error.NoPage;
    const got = page.evaluateScriptToString(source, testing.allocator) catch return false;
    defer testing.allocator.free(got);
    return std.mem.eql(u8, got, want);
}

fn until(browser: *Browser, source: []const u8, want: []const u8) !void {
    const waiting: give_up.Deadline = .default();
    while (waiting.on(source)) {
        if (try says(browser, source, want)) return;
        if (try says(browser, "String(globalThis.answer)", "no worker")) return error.NoWorker;
        _ = try browser.runEventLoopBlocking(5);
    }
    return error.NeverHappened;
}

fn parked() !void {
    const previous = crane_test_set_cage_budget_capacity(crane_test_cage_budget_granted() + capacity);
    defer _ = crane_test_set_cage_budget_capacity(previous);
    const site = try Site.start(testing.allocator);
    defer site.stop();
    const first = try site.url(testing.allocator, "/a.html");
    defer testing.allocator.free(first);
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    for (0..loads) |i| {
        errdefer std.debug.print("page {d} of {d}\n", .{ i, loads });
        if (i == 0) try browser.navigate(first, .window) else try testing.expect(try says(browser, if (i % 2 == 0) "location.href = '/a.html'; 'left'" else "location.href = '/b.html'; 'left'", "left"));
        try until(browser, "document.title + document.readyState", if (i % 2 == 0) "Acomplete" else "Bcomplete");
        try testing.expect(try says(browser, script, "asked"));
        try until(browser, "answer", "0,0,0,0");
    }
    // A page that comes back has its workers, and they have what they need then.
    for (1..3) |i| {
        errdefer std.debug.print("{d} back\n", .{i});
        try testing.expect(try browser.traverseHistoryByDelta(browser.current_context.?.browsing_context.?.id, -1));
        try until(browser, "document.title + (globalThis.workers ? workers.length : '')", if (i % 2 == 0) "B4" else "A4");
        try testing.expect(try says(browser, "ask(20)", "asked"));
        try until(browser, "answer", "20,20,20,20");
    }
}

test "every page of twenty has its workers, though those before it are kept with theirs" {
    // On a thread of its own, as the directory's other tests have their Browsers.
    const Run = struct {
        failure: ?anyerror = null,

        fn thread(self: *@This()) void {
            parked() catch |err| {
                self.failure = err;
            };
        }
    };
    var run: Run = .{};
    const thread = try std.Thread.spawn(.{}, Run.thread, .{&run});
    thread.join();
    if (run.failure) |err| return err;
}
