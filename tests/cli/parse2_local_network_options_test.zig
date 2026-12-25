//! crane takes Chrome's two switches of Local Network Access (GitHub #1168): `--ip-address-space-overrides`, which says what an address is where
//! the specification's table does not - here a test's server that plays the public web - and `--disable-features=LocalNetworkAccessChecks`,
//! which lets every page reach the local network without a permission.
const std = @import("std");
const testing = std.testing;
const crane = @import("crane");
const Site = @import("md1_site.zig").Site;
const Browser = @import("browser").Browser;

const page_routes = [_]@import("md1_site.zig").Route{.{ .path = "/page", .body = "<!doctype html>" }};
const data_routes = [_]@import("md1_site.zig").Route{.{ .path = "/data", .body = "a secret", .content_type = "text/plain", .headers = &.{.{ "Access-Control-Allow-Origin", "*" }} }};

/// What a page gets of another server of this machine in the Browser that crane makes for `args`, in which "{port}" is the page's.
fn expectAnswer(want: []const u8, args: []const []const u8) !void {
    const allocator = testing.allocator;
    const page = try Site.start(allocator, &page_routes);
    defer page.stop();
    const data = try Site.start(allocator, &data_routes);
    defer data.stop();
    var given: [4][]u8 = undefined;
    var count: usize = 0;
    defer for (given[0..count]) |arg| allocator.free(arg);
    const port = try std.fmt.allocPrint(allocator, "{d}", .{page.listener.port()});
    defer allocator.free(port);
    for (args) |arg| {
        given[count] = try std.mem.replaceOwned(u8, allocator, arg, "{port}", port);
        count += 1;
    }
    var bad: []const u8 = "";
    const options = crane.parseOptions(@ptrCast(given[0..count]), &bad) catch |err| {
        std.debug.print("{any}: {t} at {s}\n", .{ args, err, bad });
        return err;
    };
    var config = crane.browser_cli.browserConfig(options, null);
    config.snapshot_path = "";
    const browser = try Browser.init(allocator, config);
    defer browser.deinit();
    const page_url = try page.url(allocator, "/page");
    defer allocator.free(page_url);
    try browser.navigate(page_url, .window);
    const data_url = try data.url(allocator, "/data");
    defer allocator.free(data_url);
    const source = try std.fmt.allocPrint(allocator, "globalThis.answer = 'pending'; fetch('{s}').then(r => r.text()).then(text => {{ answer = text; }}, error => {{ answer = error.name; }});", .{data_url});
    defer allocator.free(source);
    const context = browser.current_context orelse return error.NoPage;
    try context.runScript(source);
    _ = try browser.runEventLoopUntilIdle(120_000);
    const answer = try context.evaluateScriptToString("answer", allocator);
    defer allocator.free(answer);
    try testing.expectEqualStrings(want, answer);
    try testing.expectEqual(@as(u32, @intFromBool(std.mem.eql(u8, want, "a secret"))), data.count("/data"));
}

test "parse2: a page whose server the switch says is public gets nothing of this machine (GitHub #1168)" {
    try expectAnswer("a secret", &.{});
    try expectAnswer("TypeError", &.{"--ip-address-space-overrides=127.0.0.1:{port}=public"});
    // The page's own network is local, whatever port it has.
    try expectAnswer("a secret", &.{"--ip-address-space-overrides=127.0.0.0/8=local"});
}

test "parse2: --disable-features=LocalNetworkAccessChecks lets the page through, as a Chrome launcher writes it too" {
    try expectAnswer("a secret", &.{ "--ip-address-space-overrides=127.0.0.1:{port}=public", "--disable-features=LocalNetworkAccessChecks" });
    try expectAnswer("a secret", &.{ "--ip-address-space-overrides=127.0.0.1:{port}=public", "--disable-features=Translate,LocalNetworkAccessChecks,MediaRouter", "--headless=new", "--remote-debugging-pipe" });
    // Another feature's name is none of crane's: a launcher's is passed over, a person's refused, as before.
    try expectAnswer("TypeError", &.{ "--ip-address-space-overrides=127.0.0.1:{port}=public", "--disable-features=Translate", "--remote-debugging-pipe" });
    var bad: []const u8 = "";
    try testing.expectError(error.UnknownOption, crane.parseOptions(&.{"--disable-features=Translate"}, &bad));
}

test "parse2: a list that is none is refused with what was expected, and --help lists both switches" {
    var bad: []const u8 = "";
    for ([_][]const u8{ "127.0.0.1", "127.0.0.1:80=near", "localhost:80=public", "127.0.0.1:80=public,10.0.0.0/40=local" }) |list| {
        const arg = try std.mem.concat(testing.allocator, u8, &.{ "--ip-address-space-overrides=", list });
        defer testing.allocator.free(arg);
        try testing.expectError(error.InvalidAddressSpaceOverrides, crane.parseOptions(&.{arg}, &bad));
        try testing.expectEqualStrings(list, bad);
    }
    try testing.expect(std.mem.indexOf(u8, crane.usage, "--ip-address-space-overrides") != null);
    try testing.expect(std.mem.indexOf(u8, crane.usage, "LocalNetworkAccessChecks") != null);
}
