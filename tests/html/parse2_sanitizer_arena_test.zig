//! parse2 (GitHub #651): a parse whose tree nodes come from the tree builder's node arena
//! and whose parser sanitizer removes attributes - the fragment parser on a long input
//! (setHTML), and every streaming parse (streamHTML: the scripted parser, whose nodes come
//! from the arena since round 1) - frees each removed attribute where its element's bytes
//! came from, never into the general heap.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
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

fn openPage() !*browser_mod.Browser {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    errdefer browser.deinit();
    try browser.navigate("about:blank", .window);
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body></body>", .{ .base_url = "about:blank" });
    return browser;
}

fn evaluate(browser: *browser_mod.Browser, script: []const u8) ![]u8 {
    return browser.current_context.?.evaluateScriptToString(script, testing.allocator);
}

fn longSetHTML() !void {
    const browser = try openPage();
    defer browser.deinit();
    // 600 bytes and more: the fragment parser takes its nodes from the node arena.
    const result = try evaluate(browser,
        \\(() => {
        \\  const div = document.createElement('div');
        \\  const filler = 'x'.repeat(600);
        \\  div.setHTML('<b onclick="f()">' + filler + '</b><i onmouseover="g()">y</i>');
        \\  return [div.innerHTML.includes('on'), div.textContent.length, div.childNodes.length].join('|');
        \\})()
    );
    defer testing.allocator.free(result);
    try testing.expectEqualStrings("false|601|2", result);
}

test "parse2: setHTML of a long input frees the attributes its sanitizer removes from the node arena's elements" {
    try onFreshThread(longSetHTML);
}

fn streamedHTML() !void {
    const browser = try openPage();
    defer browser.deinit();
    const started = try evaluate(browser,
        \\window.streamed = 'pending';
        \\(async () => {
        \\  const div = document.createElement('div');
        \\  const writer = div.streamHTML().getWriter();
        \\  await writer.write('<b onclick="f()">t</b><i onmouseover="g()">u</i>');
        \\  await writer.close();
        \\  window.streamed = div.innerHTML;
        \\})().catch((e) => { window.streamed = 'error ' + e; });
        \\'started'
    );
    defer testing.allocator.free(started);
    try loop_settle.settle(browser);
    const result = try evaluate(browser, "window.streamed");
    defer testing.allocator.free(result);
    try testing.expectEqualStrings("<b>t</b><i>u</i>", result);
}

test "parse2: streamHTML frees the attributes its sanitizer removes from the scripted parser's node arena" {
    try onFreshThread(streamedHTML);
}
