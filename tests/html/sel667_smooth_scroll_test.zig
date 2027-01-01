//! A smooth scroll goes there in frames (GitHub #1406; CSSOM View 1, 3.1; CSS Overflow 3, `scroll-behavior`). Crane went at once whatever was asked for: a page that draws by where
//! it is scrolled to saw one step, and one that waits for `scrollend`, or reads `scrollTop` right after the call, another order of things than in every browser.
//!
//! The rows are in sel667_smooth_scroll.js. The Browser's clock is one that goes from frame to frame, so how many there are is the same on each host.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const browser_mod = @import("browser");
const helpers = @import("edges_node_holders_helpers.zig");
const loop_settle = @import("loop_settle.zig");

/// A page of a Browser of its own on a clock that stands still while a script runs.
fn open(preferences: platform.UserPreferences) !helpers.Page {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .platform = .{ .virtual_clock = true }, .preferences = preferences });
    errdefer browser.deinit();
    try browser.navigateWithOptions("https://smooth.test/", .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body></body>", .{ .base_url = "https://smooth.test/" });
    try loop_settle.settle(browser);
    return .{ .browser = browser };
}

fn expect(page: helpers.Page, source: []const u8, want: []const u8) !void {
    const answer = try page.evaluate(source);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(want, answer);
}

fn rows() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try open(.{});
    defer page.close();
    try page.run(@embedFile("sel667_smooth_scroll.js"));
    try page.run("globalThis.said = 'nothing'; smoothAnswers().then((text) => { said = text; }, (e) => { said = String(e); })");
    try page.settle();
    try expect(page, "said", "ok");
}

test "a smooth scroll goes there in frames, and another scroll of the box ends it where it is" {
    try helpers.onFreshThread(rows);
}

/// `prefers-reduced-motion: reduce`: one step, as in Firefox. (Chrome and Safari go there in frames all the same, and leave it to the page.)
fn reduced() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try open(.{ .reduced_motion = .reduce });
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<div id=s style="height: 100px; overflow: auto; scroll-behavior: smooth"><div style="height: 3000px"></div></div>';
        \\globalThis.heard = [];
        \\for (const type of ['scroll', 'scrollend']) s.addEventListener(type, () => heard.push(type + ' ' + s.scrollTop));
        \\s.scrollTo({ top: 400, behavior: 'smooth' });
        \\heard.push(s.scrollTop);
        \\s.scrollTop = 500;
        \\heard.push(s.scrollTop);
    );
    try page.settle();
    try expect(page, "heard.join()", "400,500,scroll 500,scrollend 500");
}

test "who prefers reduced motion has a smooth scroll in one step" {
    try helpers.onFreshThread(reduced);
}

/// The page ends while a scroll goes on: its promise goes with it, and nothing is left.
fn ended() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try open(.{});
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<iframe id=f srcdoc="<div id=s style=\'height: 100px; overflow: auto\'><div style=\'height: 3000px\'></div></div>"></iframe><div id=s style="height: 100px; overflow: auto"><div style="height: 3000px"></div></div>';
        \\globalThis.came = new Promise((done) => { f.onload = done; });
    );
    try page.settle();
    try page.run(
        \\f.contentDocument.getElementById('s').scrollTo({ top: 400, behavior: 'smooth' });
        \\f.remove();
        \\document.getElementById('s').scrollTo({ top: 400, behavior: 'smooth' });
    );
}

test "a page that ends in the midst of a smooth scroll leaves nothing" {
    try helpers.onFreshThread(ended);
}
