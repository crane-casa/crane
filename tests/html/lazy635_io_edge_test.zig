//! IntersectionObserver "run the update intersection observations steps"
//! step 11: "Let isIntersecting be true if targetRect and rootBounds
//! intersect or are edge-adjacent, even if the intersection has zero area".
//! A target whose top edge lies on its Element root's bottom edge is
//! intersecting, with an intersectionRatio of 0
//! (intersection-observer/isIntersecting-change-events.html's third
//! target). Its root is the element's scrollport now ([ruling lazy635-16]);
//! the old 800x600 stand-in root held every target inside it.
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const browser_mod = @import("browser");

fn onFreshThread(comptime body: fn () anyerror!void) !void {
    const Run = struct {
        failure: ?anyerror = null,
        fn thread(self: *@This()) void {
            body() catch |err| {
                if (@errorReturnTrace()) |trace| std.debug.dumpErrorReturnTrace(trace);
                self.failure = err;
            };
        }
    };
    var state: Run = .{};
    const thread = try std.Thread.spawn(.{}, Run.thread, .{&state});
    thread.join();
    if (state.failure) |err| return err;
}

fn evaluate(browser: *browser_mod.Browser, source: []const u8) ![]u8 {
    const context = browser.current_context orelse return error.NoPage;
    return context.evaluateScriptToString(source, testing.allocator);
}

fn edgeAdjacentIsIntersecting() !void {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigate("about:blank", .window);
    const context = browser.current_context orelse return error.NoPage;
    try context.loadHTML(
        \\<!doctype html><body style="margin:0">
        \\<div id=root style="position:absolute; top:0; left:0; width:150px; height:200px; overflow-y:scroll">
        \\<div style="width:100px; height:100px"></div><div style="width:100px; height:100px"></div><div id=edge style="width:100px; height:100px"></div>
        \\</div>
        \\<div id=apart style="position:absolute; top:300px; width:10px; height:10px"></div>
        \\<script>
        \\globalThis.seen = [];
        \\const observer = new IntersectionObserver(entries => { for (const e of entries) seen.push(e.target.id + ':' + e.isIntersecting + ':' + e.intersectionRatio); }, { root: document.getElementById('root') });
        \\observer.observe(document.getElementById('edge'));
        \\observer.observe(document.getElementById('apart'));
        \\</script>
    , .{ .base_url = "http://lazy635.test/io.html" });
    const waiting: give_up.Deadline = .default();
    while (waiting.on("String(seen.length === 2)")) {
        const got = try evaluate(browser, "String(seen.length === 2)");
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, got, "true")) break;
        _ = try browser.runEventLoopBlocking(10);
    } else return error.NoNotifications;
    const got = try evaluate(browser, "seen.slice().sort().join()");
    defer testing.allocator.free(got);
    // The edge-adjacent target intersects with a zero ratio; the one apart
    // from the root does not.
    try testing.expectEqualStrings("apart:false:0,edge:true:0", got);
}

test "a target edge-adjacent to its root is intersecting with a ratio of 0; one apart from it is not" {
    try onFreshThread(edgeAdjacentIsIntersecting);
}
