//! crane honours Chrome's --enable-automation (GitHub #165): a program that runs the Browser says so with it, and
//! `navigator.webdriver` is true in every page, as WebDriver 4 asks of a user agent under remote control. Puppeteer passes it to the
//! browser that it launches. Without it the member is false, whether a CDP client is there or not: Chrome 160 answers false with
//! --remote-debugging-port=9222 too. (It answers true for port 0, which is how ChromeDriver starts it, and for --remote-debugging-pipe,
//! which is how Playwright starts it. Crane's WebDriver sessions say it themselves, and a port that is free is no driver's sign.)

const std = @import("std");
const testing = std.testing;
const crane = @import("crane");
const Browser = @import("browser").Browser;

/// `navigator.webdriver` of a page in the Browser that crane makes for `args`.
fn webdriverWith(args: []const []const u8) ![]u8 {
    var bad: []const u8 = "";
    const options = crane.parseOptions(args, &bad) catch |err| {
        std.debug.print("{any}: {t} at {s}\n", .{ args, err, bad });
        return err;
    };
    var config = crane.browser_cli.browserConfig(options, null);
    config.snapshot_path = "";
    const browser = try Browser.init(testing.allocator, config);
    defer browser.deinit();
    try browser.navigate("about:blank", .window);
    const page = browser.current_context orelse return error.NoPage;
    return page.evaluateScriptToString("String(navigator.webdriver)", testing.allocator);
}

fn expectWebdriver(want: []const u8, args: []const []const u8) !void {
    const got = try webdriverWith(args);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, got);
}

test "parse2: --enable-automation makes navigator.webdriver true, in crane's own command line and in a Chrome launcher's" {
    try expectWebdriver("true", &.{"--enable-automation"});
    try expectWebdriver("true", &.{ "--headless=new", "--remote-debugging-pipe", "--enable-automation", "--no-first-run", "about:blank" });
}

test "parse2: navigator.webdriver is false without --enable-automation, with a DevTools port and without one" {
    try expectWebdriver("false", &.{});
    try expectWebdriver("false", &.{"--remote-debugging-port=0"});
}

test "parse2: --help lists --enable-automation" {
    try testing.expect(std.mem.indexOf(u8, crane.usage, "--enable-automation") != null);
}
