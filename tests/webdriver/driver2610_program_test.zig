//! A WebDriver session whose browser is a program of its own, started for it and driven over its DevTools pipe (src/webdriver/child.zig; GitHub #2610), as
//! crane-webdriver has it. The browser here is this test's own program (tests/test_runner/runner.zig `beBrowser`); `crane` itself is in the run of
//! WebDriver's own web tests. What a session does is the same for every browser, and is tested where that is (cmds1_session_test.zig and the others).

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const give_up = @import("give_up");
const webdriver = @import("webdriver");
const Client = @import("session_site.zig").Client;
const Page = @import("session_site.zig").Page;

const pages = [_]Page{
    .{ "/one", "<!doctype html><title>one</title><h1 id=h>one</h1><button id=b onclick=\"document.title = 'clicked'\">b</button><button id=t onclick=\"console.log('said'.repeat(20000))\">t</button>", "" },
    .{ "/two", "<!doctype html><title>two</title>", "" },
    .{ "/alerts", "<!doctype html><title>alerts</title><script>answer = confirm('is it you?')</script>", "" },
    .{ "/cookies", "<!doctype html><title>cookies</title>", "Set-Cookie: hidden=from script; HttpOnly; Path=/cookies\r\n" },
};

fn began(client: *Client, always: []const u8) !void {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    try client.startWith(.program, &pages, always);
}

test "a browser that is a program of its own does what its session says, and is gone with it" {
    var client: Client = undefined;
    try began(&client, "{}");
    defer client.stop();
    try client.go("/one");
    try client.expect("\"one\"", .GET, "/title", "");
    try client.expectRun("[true,\"one\"]", "return [navigator.webdriver, document.querySelector('h1').textContent]");
    const element = try client.find("#b");
    try client.expect("null", .POST, try client.format("/element/{s}/click", .{element}), "{}");
    try client.expect("\"clicked\"", .GET, "/title", "");
    try client.go("/cookies");
    try testing.expect(std.mem.indexOf(u8, try client.say(.GET, "/cookie", ""), "\"from script\"") != null);
    // An answer that is many times longer than a pipe holds, and a page that writes more than that to the browser's stderr.
    try client.go("/one");
    try client.expectRun("1000000", "return 'x'.repeat(1000000).length");
    try testing.expectEqual(1_000_002, (try client.run("return 'x'.repeat(1000000)")).len);
    try client.expect("null", .POST, try client.format("/element/{s}/click", .{try client.find("#t")}), "{}");
    // A prompt, and a window beside it.
    try client.expect("null", .POST, "/url", try client.format("{{\"url\":\"http://127.0.0.1:{d}/alerts\"}}", .{client.site.listener.port()}));
    try client.expect("\"is it you?\"", .GET, "/alert/text", "");
    try client.expect("null", .POST, "/alert/accept", "{}");
    try client.expectRun("true", "return answer");
    try testing.expect(std.mem.indexOf(u8, try client.say(.POST, "/window/new", "{\"type\":\"tab\"}"), "handle") != null);
    try testing.expectEqual(2, (try client.handles()).len);
}

test "New Session says where the browser's DevTools port is and what its user agent is" {
    var client: Client = undefined;
    try began(&client, "{}");
    defer client.stop();
    const address = client.capabilities.object.get("se:cdp").?.string;
    const port = client.capabilities.object.get("goog:chromeOptions").?.object.get("debuggerAddress").?.string;
    try testing.expectEqualStrings(port, address["ws://".len..][0..port.len]);
    const io = testing.io;
    const at = try std.Io.net.IpAddress.parseIp4("127.0.0.1", try std.fmt.parseInt(u16, port[std.mem.indexOfScalar(u8, port, ':').? + 1 ..], 10));
    const stream = try at.connect(io, .{ .mode = .stream });
    stream.close(io);
    try client.go("/two");
    try client.expectRun(try client.format("{f}", .{std.json.fmt(client.capabilities.object.get("userAgent").?, .{})}), "return navigator.userAgent");
}

test "a browser that ends by itself ends no more than its session's commands, and the server goes on" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    var client: Client = undefined;
    try began(&client, "{}");
    defer client.stop();
    try client.go("/one");
    const session = client.sessions.getSession(client.id).?;
    platform.killPageProcess(webdriver.child.processOf(&session.browser));
    // What it is asked until then it may answer yet, and truly: the system ends it in its own time (GitHub #2679).
    const waiting: give_up.Deadline = .default();
    while (!webdriver.child.hasEnded(&session.browser)) {
        try waiting.check("the end of the browser");
        std.Io.sleep(testing.io, .fromMilliseconds(1), .awake) catch {};
    }
    try client.expect("unknown error", .GET, "/title", "");
    try client.expect("unknown error", .POST, "/url", "{\"url\":\"about:blank\"}");
    // Another one is as good as the first.
    const other = try client.sessions.createSession();
    const handle = try other.windowHandle(testing.allocator);
    testing.allocator.free(handle);
    client.sessions.endSession(other);
}

test "a browser that cannot be started, and one that ends as it begins, make no session, and the client is told why" {
    if (comptime platform.capabilities.page_processes == .unsupported) return error.SkipZigTest;
    for ([_][2][]const u8{ .{ "/nowhere/crane", "/nowhere/crane, could not be started" }, .{ "/bin/ls", "/bin/ls, ended as it began" } }) |case| {
        const apart: webdriver.child.Options = .{ .program = case[0] };
        var sessions: webdriver.SessionManager = .init(testing.allocator, apart.starter());
        defer sessions.deinit();
        const answer = try webdriver.commands.handleCommand(.{ .allocator = testing.allocator, .sessions = &sessions, .method = .POST, .path = "/session", .body = "{\"capabilities\":{}}" });
        defer testing.allocator.free(answer.body);
        errdefer std.debug.print("{s}\n", .{answer.body});
        try testing.expectEqual(.internal_server_error, answer.status);
        for ([_][]const u8{ "session not created", case[1] }) |words| try testing.expect(std.mem.indexOf(u8, answer.body, words) != null);
    }
}
