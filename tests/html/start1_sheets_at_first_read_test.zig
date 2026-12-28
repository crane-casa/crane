//! A browser starts without the user agent's style sheets: they are read when the first style is asked for (GitHub #1868). A page that a
//! program prints as HTML, or whose script only writes to it, asks for none, and paid a quarter of its start for them.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const dom = @import("dom");
const Browser = browser_mod.Browser;
const ua_sheet = dom.style.ua_sheet;

const base_url = "https://start1.test/page.html";

/// The sheets are the process's: another test's Browser may have asked for them already. From here on it is as in a process that has
/// started, and none of whose Browsers has asked yet.
fn asInANewProcess() void {
    ua_sheet.release();
    ua_sheet.expect();
}

test "the user agent's style sheets are made when a page's first style is asked for, and not before" {
    asInANewProcess();
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigateWithOptions(base_url, .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoContext;
    try page.loadHTML(
        \\<!doctype html><title>Small</title><style>p { color: green }</style><h1>A small page</h1><ul id=l></ul>
        \\<script>for (const w of ['alpha', 'beta']) { const e = document.createElement('li'); e.textContent = w; document.getElementById('l').append(e); }</script>
    , .{ .base_url = base_url });
    const text = try page.evaluateScriptToString("document.documentElement.outerHTML.length > 200 && document.getElementById('l').textContent", testing.allocator);
    defer testing.allocator.free(text);
    try testing.expectEqualStrings("alphabeta", text);
    try testing.expect(!ua_sheet.areMade());

    const display = try page.evaluateScriptToString("getComputedStyle(document.querySelector('li')).display + ' ' + getComputedStyle(document.querySelector('h1')).display", testing.allocator);
    defer testing.allocator.free(display);
    try testing.expectEqualStrings("list-item block", display);
    try testing.expect(ua_sheet.areMade());
}

test "threads that ask for the first style at once have the same sheets, made once" {
    const Asking = struct {
        go: std.atomic.Value(bool) = .init(false),
        answers: [8]?*const ua_sheet.Sheets = @splat(null),

        fn ask(self: *@This(), i: usize) void {
            while (!self.go.load(.acquire)) std.atomic.spinLoopHint();
            self.answers[i] = ua_sheet.get();
        }
    };
    asInANewProcess();
    try testing.expect(!ua_sheet.areMade());
    var asking: Asking = .{};
    var threads: [asking.answers.len]std.Thread = undefined;
    for (&threads, 0..) |*thread, i| thread.* = try std.Thread.spawn(.{}, Asking.ask, .{ &asking, i });
    asking.go.store(true, .release);
    for (threads) |thread| thread.join();
    for (asking.answers) |answer| try testing.expectEqual(ua_sheet.get().?, answer.?);
    try testing.expect(ua_sheet.areMade());
}
