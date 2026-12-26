//! An address that the browser is kept away from is asked for by no request of a page (GitHub #1534), whether the MCP server's
//! `--blockedUrlPattern` keeps it away or a client of the kind of Puppeteer, whose `blocklist` is the same rules, told to each target as it is
//! attached to (`Network.emulateNetworkConditionsByRule`). A WebSocket, a report of a Content-Security-Policy violation, a service worker's
//! script and a download went out without them, and so did all that a page asked for whose client had not said `Network.enable`.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const kinds = @import("cmds1_request_kinds.zig");
const Tab = @import("cmds1_tabs.zig").Tab;
const daemon_mod = @import("cmds1_mcp_daemon.zig");
const Daemon = daemon_mod.Daemon;
const Client = daemon_mod.Client;

test "no request that a page can make reaches an address that --blockedUrlPattern refuses" {
    var d: Daemon = .{};
    try d.start(&kinds.pages, .{ .blocked_url_patterns = &.{"*://*:*/refused"} });
    defer d.stop();
    const arena = d.arena.allocator();
    try d.open("/start");
    var client: Client = try .come(&d);
    var asked: kinds.Asked = .{ .site = d.site, .arena = arena };
    _ = try client.run("evaluate_script", try d.format("{{\"pageId\":1,\"function\":{f}}}", .{std.json.fmt(@as([]const u8, "() => {" ++ kinds.start ++ "}"), .{})}));
    try untilAsked(&asked, kinds.names);
    // Where a page goes itself: it goes on from the refused address to another.
    var navigations: [kinds.navigations.len][]const u8 = undefined;
    for (kinds.navigations, &navigations) |navigation, *name| {
        name.* = navigation[0];
        for ([_][]const u8{ "/refused", "/allowed" }) |where| {
            _ = try client.run("navigate_page", try d.format("{{\"pageId\":1,\"url\":\"{s}/start\"}}", .{d.origin}));
            const script = try std.mem.replaceOwned(u8, arena, navigation[1], "$", try d.format("{s}?{s}", .{ where, navigation[0] }));
            _ = try client.run("evaluate_script", try d.format("{{\"pageId\":1,\"function\":{f}}}", .{std.json.fmt(try d.format("() => {{ {s}; }}", .{script}), .{})}));
        }
    }
    try untilAsked(&asked, &navigations);
    try asked.expectNoneThrough();
}

fn untilAsked(asked: *kinds.Asked, names: []const []const u8) !void {
    const waiting: give_up.Deadline = .default();
    while (try asked.missing(names)) |name| {
        try waiting.check(name);
        std.Io.sleep(testing.io, .fromMilliseconds(1), .awake) catch {};
    }
}

/// A client that says to each target what Puppeteer 26.3.0 says to it with a `blocklist` (packages/puppeteer-core/src/cdp/TargetManager.ts): the
/// tabs of the browser are attached to and wait, their pages and those' workers too, and each has the rules before it goes on - a tab as well,
/// which knows no such command. It waits for no answer between.
const Keeper = struct {
    fx: *events.Fixture,
    /// Whether it says `Network.enable` to a worker, as Puppeteer does. It says it to no page: that comes with a `Page` of Puppeteer's, and
    /// nobody makes one of a popup that nobody waits for.
    enables: bool,
    read: usize = 0,
    pages: usize = 0,

    const rules = "{\"offline\":true,\"matchedNetworkConditions\":[{\"urlPattern\":\"*://*:*/refused\",\"offline\":true,\"latency\":0,\"downloadThroughput\":-1,\"uploadThroughput\":-1}],\"blockP2P\":true}";

    /// Until it has the first page.
    fn start(fx: *events.Fixture, enables: bool) !Keeper {
        var self: Keeper = .{ .fx = fx, .enables = enables };
        _ = try fx.rec.result(try fx.rec.send("Target.setAutoAttach", "{\"autoAttach\":true,\"waitForDebuggerOnStart\":true,\"flatten\":true,\"filter\":[{\"type\":\"page\",\"exclude\":true},{}]}", ""));
        const waiting: give_up.Deadline = .default();
        while (self.pages == 0) {
            try waiting.check("the first page");
            try self.attend();
        }
        return self;
    }

    /// The targets that were attached to since.
    fn attend(self: *Keeper) !void {
        _ = try Tab.browser(self.fx).ok("Browser.getVersion", .{});
        while (self.read < self.fx.rec.log.items.len) : (self.read += 1) {
            const event = self.fx.rec.at(self.read);
            if (!std.mem.eql(u8, cdp.stringAt(event, "method") orelse "", "Target.attachedToTarget")) continue;
            const session = cdp.stringAt(event, "params.sessionId").?;
            _ = try self.fx.rec.send("Target.setAutoAttach", "{\"autoAttach\":true,\"waitForDebuggerOnStart\":true,\"flatten\":true,\"filter\":[{}]}", session);
            const kind = cdp.stringAt(event, "params.targetInfo.type").?;
            if (std.mem.eql(u8, kind, "page")) self.pages += 1;
            if (self.enables and std.mem.endsWith(u8, kind, "worker")) _ = try self.fx.rec.send("Network.enable", "{}", session);
            _ = try self.fx.rec.send("Network.emulateNetworkConditionsByRule", rules, session);
            _ = try self.fx.rec.send("Runtime.runIfWaitingForDebugger", "{}", session);
        }
    }
};

test "none reaches an address that a client's rules refuse on every target, as Puppeteer's blocklist does" {
    try expectKept(true);
}

test "nor with a client that never enables the Network domain" {
    try expectKept(false);
}

fn expectKept(enables: bool) !void {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &kinds.pages);
    defer fx.stop();
    var keeper: Keeper = try .start(&fx, enables);
    const page: Tab = .first(&fx);
    try page.go("/start");
    var asked: kinds.Asked = .{ .site = fx.site, .arena = fx.arena_state.allocator() };
    // (Not `says`, which waits: a page that opens another goes on once that has been attended to.)
    _ = try page.tell("Runtime.evaluate", .{ .expression = "{" ++ kinds.start ++ "}", .userGesture = true });
    const waiting: give_up.Deadline = .default();
    while (try asked.missing(kinds.names)) |name| {
        try waiting.check(name);
        try keeper.attend();
        std.Io.sleep(testing.io, .fromMilliseconds(1), .awake) catch {};
    }
    try asked.expectNoneThrough();
}

test "a WebSocket that a rule refuses ends as one whose server is not there" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &kinds.pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/start");
    _ = try page.ok("Network.enable", .{});
    _ = try fx.rec.result(try fx.rec.send("Network.emulateNetworkConditionsByRule", Keeper.rules, page.session));
    const from = fx.rec.log.items.len;
    try page.expect("error 3, close 1006 false", "new Promise(done => { const said = [], s = new WebSocket('ws://' + location.host + '/refused?socket');" ++
        " s.onerror = () => said.push('error ' + s.readyState); s.onclose = e => { said.push(`close ${e.code} ${e.wasClean}`); done(said.join(', ')) } })");
    // As Chrome 160 tells it: no request of a handshake, for there was none.
    const ended = try page.hears("Network.webSocketClosed", from, &.{});
    const failed = fx.rec.at(fx.rec.eventIndex("Network.webSocketFrameError", page.session, from, &.{}) orelse return error.NoError);
    try testing.expectEqualStrings("Error in connection establishment: net::ERR_INTERNET_DISCONNECTED", cdp.stringAt(failed, "params.errorMessage").?);
    try testing.expect(fx.rec.eventIndex("Network.webSocketCreated", page.session, from, &.{}).? < ended);
    try testing.expectEqual(null, fx.rec.eventIndex("Network.webSocketWillSendHandshakeRequest", page.session, from, &.{}));
    try testing.expectEqualStrings("/start\n", try fx.site.takeAsked(fx.arena_state.allocator()));
}

test "what a page sends as it goes is redirected to no address that the page was kept away from" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &kinds.pages);
    defer fx.stop();
    const first: Tab = .first(&fx);
    try first.go("/start");
    // In the same agent, which goes on, and nobody else has a rule.
    const page = try first.beside("/start");
    _ = try page.ok("Network.enable", .{});
    _ = try fx.rec.result(try fx.rec.send("Network.emulateNetworkConditionsByRule", Keeper.rules, page.session));
    fx.site.hold("/redirects/refused-redirect");
    try page.expect("true", "navigator.sendBeacon('/redirects/refused-redirect', 'x')");
    try testing.expect(fx.site.awaitHeld());
    _ = try Tab.browser(&fx).ok("Target.closeTarget", .{ .targetId = page.target });
    fx.site.letGo();
    // The redirect has been followed by the time that the page beside it has asked for something three times.
    var asked: kinds.Asked = .{ .site = fx.site, .arena = fx.arena_state.allocator() };
    for (0..3) |_| try first.expect("allowed", "fetch('/allowed').then(r => r.text()).then(() => 'allowed')");
    _ = try asked.missing(&.{});
    try asked.expectNoneThrough();
}

test "a page that is told to be offline takes no other page with it" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &kinds.pages);
    defer fx.stop();
    const first: Tab = .first(&fx);
    try first.go("/start");
    const other = try first.beside("/start");
    _ = try first.ok("Network.enable", .{});
    // Of the page's connection, and no rule about an address: Puppeteer's `page.setOfflineMode(true)`, and the same as one rule for every address,
    // as Playwright and the MCP server's `emulate` say it.
    const none = "\"offline\":true,\"latency\":0,\"downloadThroughput\":-1,\"uploadThroughput\":-1}";
    for ([_][2][]const u8{
        .{ "Network.emulateNetworkConditions", "{" ++ none },
        .{ "Network.emulateNetworkConditionsByRule", "{\"matchedNetworkConditions\":[{\"urlPattern\":\"\"," ++ none ++ "]}" },
    }) |said| {
        _ = try fx.rec.result(try fx.rec.send(said[0], said[1], first.session));
        try first.expect("offline", "fetch('/allowed').then(() => 'online', () => 'offline')");
        // The script of a service worker is asked for by nobody's page.
        try other.expect("registered", try other.format("navigator.serviceWorker.register('/service.js?fetch=/allowed', {{ scope: '/{s}' }}).then(() => 'registered', String)", .{said[0]}));
    }
}
