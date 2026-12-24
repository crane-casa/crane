//! navigator.webdriver is WebDriver's webdriver-active flag (WebDriver 4): true while a session drives the Browser, and false before it
//! and after it (GitHub #165). Crane's binding hid the member, because its getter was a stub: a page read undefined, where every
//! browser answers a boolean.
const std = @import("std");
const testing = std.testing;
const harness = @import("harness.zig");
const browser_mod = @import("browser");

fn expectAnswer(browser: *browser_mod.Browser, source: []const u8, want: []const u8) !void {
    const page = browser.current_context orelse return error.NoPage;
    const got = try page.evaluateScriptToString(source, testing.allocator);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, got);
}

test "parse2: navigator.webdriver is true while a WebDriver session drives the Browser, and false before it and after it" {
    var driven = try harness.Harness.start("<!doctype html><p>page</p>");
    defer driven.deinit();
    const browser = driven.browser;
    try expectAnswer(browser, "String(navigator.webdriver)", "true");
    // Nothing of the page is made again as the session ends, or as the next one begins.
    driven.remote.destroy();
    try expectAnswer(browser, "String(navigator.webdriver)", "false");
    driven.remote = try harness.RemoteEnd.create(testing.allocator, browser);
    try expectAnswer(browser, "String(navigator.webdriver)", "true");
    try expectAnswer(browser,
        \\const {get, set, enumerable, configurable} = Object.getOwnPropertyDescriptor(Navigator.prototype, 'webdriver');
        \\[get.name, set, enumerable, configurable].join()
    , "get webdriver,,true,true");
}
