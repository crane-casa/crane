//! What one session refuses the requests of a page or a worker stays refused, and the headers that it gives them go out, for as long as it is
//! attached, whatever another session on the same one enables, sets, or takes with it as it goes (GitHub #1780). The MCP server's
//! `--blockedUrlPattern` is such rules, on a service worker by one session for each page of the site: opening a page, or closing one, let the
//! worker ask for the address.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const browser_mod = @import("browser");
const dom = @import("dom");
const requests = @import("fetch").internal.request;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title>", "" },
    .{ "/refused", "reached", "" },
    .{ "/other", "reached", "" },
    // The answer is the head of the request.
    .{ "/said", events.echo, "" },
    .{ "/dedicated.js", "postMessage(0)", "" },
    .{ "/shared.js", "onconnect = e => e.ports[0].postMessage(0)", "" },
    .{ "/service.js", "onfetch = () => {}", "" },
};

/// A target's type, and what a page runs to start one.
const kinds = [_][2][]const u8{
    .{ "page", "0" },
    .{ "worker", "new Promise(there => { started = new Worker('/dedicated.js'); started.onmessage = there })" },
    .{ "shared_worker", "new Promise(there => { started = new SharedWorker('/shared.js'); started.port.onmessage = there })" },
    .{ "service_worker", "navigator.serviceWorker.register('/service.js').then(() => navigator.serviceWorker.ready)" },
};

const by_rule = "Network.emulateNetworkConditionsByRule";
const Rule = struct { urlPattern: []const u8, offline: bool, latency: i64 = 0, downloadThroughput: i64 = -1, uploadThroughput: i64 = -1 };
fn rules(comptime list: []const Rule) struct { matchedNetworkConditions: []const Rule } {
    return .{ .matchedNetworkConditions = list };
}
const refuse = rules(&.{.{ .urlPattern = "*://*:*/refused", .offline = true }});
const refuse_other = rules(&.{.{ .urlPattern = "*://*:*/other", .offline = true }});
/// Every address is asked for as ever: what the MCP server's `emulate` says for "no emulation".
const refuse_none = rules(&.{.{ .urlPattern = "", .offline = false }});

/// Two sessions on one page or worker of each kind, one after the other.
const Scene = struct {
    fx: events.Fixture = .{},
    page: Tab = undefined,
    one: Tab = undefined,
    two: Tab = undefined,

    fn start(self: *Scene, kind: [2][]const u8) !void {
        try self.fx.start(.{}, &pages);
        errdefer self.fx.stop();
        self.page = .first(&self.fx);
        try self.page.go("/page");
        _ = try self.page.says(kind[1]);
        const target: Tab = .{ .fx = &self.fx, .target = if (std.mem.eql(u8, kind[0], "page")) self.page.target else try self.targetOf(kind[0]) };
        self.one = try target.another();
        self.two = try target.another();
    }

    fn targetOf(self: *Scene, kind: []const u8) ![]const u8 {
        const waiting: give_up.Deadline = .default();
        while (true) {
            const listed = try Tab.browser(&self.fx).ok("Target.getTargets", .{});
            for (cdp.at(listed, "targetInfos").?.array.items) |info| {
                if (std.mem.eql(u8, cdp.stringAt(info, "type").?, kind)) return cdp.stringAt(info, "targetId").?;
            }
            try waiting.check(kind);
        }
    }

    /// What becomes of a request for `path`: "reached" is the server's word.
    fn expect(self: *Scene, expected: []const u8, path: []const u8) !void {
        try self.one.expect(expected, try self.one.format("fetch('{s}').then(answer => answer.text(), error => error.name)", .{path}));
    }

    fn expectHeaders(self: *Scene, expected: []const struct { []const u8, ?[]const u8 }) !void {
        const head = try self.one.says("fetch('/said').then(answer => answer.text())");
        errdefer std.debug.print("{s}\n", .{head});
        for (expected) |row| {
            const said = events.header(head, row[0]);
            errdefer std.debug.print("{s}\n", .{row[0]});
            if (row[1]) |value| try testing.expectEqualStrings(value, said orelse return error.NoHeader) else try testing.expect(said == null);
        }
    }
};

fn ofEach(comptime check: fn (*Scene) anyerror!void) !void {
    for (kinds) |kind| {
        errdefer std.debug.print("on a {s}\n", .{kind[0]});
        var scene: Scene = .{};
        try scene.start(kind);
        defer scene.fx.stop();
        try check(&scene);
    }
}

test "a session that enables the Network domain leaves another one's rules and headers alone" {
    try ofEach(struct {
        fn check(scene: *Scene) !void {
            _ = try scene.one.ok("Network.enable", .{});
            _ = try scene.one.ok(by_rule, refuse);
            _ = try scene.one.ok("Network.setExtraHTTPHeaders", .{ .headers = .{ .@"X-One" = "1" } });
            try scene.expect("TypeError", "/refused");
            _ = try scene.two.ok("Network.enable", .{});
            try scene.expect("TypeError", "/refused");
            try scene.expectHeaders(&.{.{ "X-One", "1" }});
        }
    }.check);
}

test "what one session refuses is refused until it goes, whatever another one sets, clears and takes with it" {
    try ofEach(struct {
        fn check(scene: *Scene) !void {
            _ = try scene.one.ok(by_rule, refuse);
            _ = try scene.two.ok("Network.enable", .{});
            // Another address, and each is refused by its own.
            _ = try scene.two.ok(by_rule, refuse_other);
            try scene.expect("TypeError", "/refused");
            try scene.expect("TypeError", "/other");
            // One that lets everything through lets through what it had refused itself.
            _ = try scene.two.ok(by_rule, refuse_none);
            try scene.expect("TypeError", "/refused");
            try scene.expect("reached", "/other");
            // The one that refuses says it last.
            _ = try scene.one.ok(by_rule, refuse);
            try scene.expect("TypeError", "/refused");
            // The deprecated command, as Puppeteer's emulateNetworkConditions(null) says it.
            _ = try scene.two.ok("Network.emulateNetworkConditions", .{ .offline = false, .latency = 0, .downloadThroughput = -1, .uploadThroughput = -1 });
            try scene.expect("TypeError", "/refused");
            _ = try scene.two.ok(by_rule, refuse);
            _ = try scene.two.ok("Network.disable", .{});
            try scene.expect("TypeError", "/refused");
            _ = try scene.two.ok(by_rule, refuse);
            try scene.two.detach();
            try scene.expect("TypeError", "/refused");
            _ = try scene.one.ok("Network.disable", .{});
            try scene.expect("reached", "/refused");
        }
    }.check);
}

test "a page goes to no address that one of its sessions refuses, whoever has spoken first" {
    var scene: Scene = .{};
    try scene.start(kinds[0]);
    defer scene.fx.stop();
    // A navigation takes a copy of the rules with it.
    _ = try scene.two.ok(by_rule, refuse_none);
    _ = try scene.one.ok(by_rule, refuse);
    for (0..2) |_| {
        const answer = try scene.one.ok("Page.navigate", .{ .url = try scene.one.format("{s}/refused", .{scene.fx.origin}) });
        try testing.expect(cdp.stringAt(answer, "errorText") != null);
        _ = try scene.two.ok(by_rule, refuse_none);
    }
    const asked = try scene.fx.site.takeAsked(testing.allocator);
    defer testing.allocator.free(asked);
    try testing.expect(std.mem.indexOf(u8, asked, "/refused") == null);
}

/// The network that a request of the tab meets. The page itself would need a clock to say it.
const Network = struct {
    tab: browser_mod.Browser.TabId,
    conditions: ?requests.NetworkConditions = null,

    fn look(context: ?*anyopaque, browser: *browser_mod.Browser) void {
        const self: *Network = @ptrCast(@alignCast(context.?));
        const own = dom.browser_state.browsingContextOf(browser.traversableWindow(self.tab) orelse return) orelse return;
        self.conditions = requests.resolveNetworkConditions(testing.allocator, own.host_overrides.network_rules.items, "http://a.test/") catch null;
    }
};

test "a page's network is as late and as narrow as any of its sessions has asked for, whoever came first" {
    var scene: Scene = .{};
    try scene.start(kinds[0]);
    defer scene.fx.stop();
    const Asked = struct { offline: bool = false, latency: i64, downloadThroughput: i64, uploadThroughput: i64 };
    // One has the longer latency and the other the narrower download; one alone says something of the upload.
    const late: Asked = .{ .latency = 600, .downloadThroughput = 240_000, .uploadThroughput = -1 };
    const narrow: Asked = .{ .latency = 200, .downloadThroughput = 60_000, .uploadThroughput = 30_000 };
    const both: requests.NetworkConditions = .{ .latency_ms = 600, .download_bps = 60_000, .upload_bps = 30_000 };
    const late_alone: requests.NetworkConditions = .{ .latency_ms = 600, .download_bps = 240_000 };
    for ([_]Tab{ scene.one, scene.two }) |session| _ = try session.ok("Network.enable", .{});
    for ([_][2]Tab{ .{ scene.one, scene.two }, .{ scene.two, scene.one } }) |order| {
        var network: Network = .{ .tab = scene.fx.tab };
        for ([_]Asked{ late, narrow }, order) |asked, session| _ = try session.ok("Network.emulateNetworkConditions", asked);
        try scene.fx.host.call(&network, Network.look);
        try testing.expectEqual(both, network.conditions.?);
        // The other way round, and then one of them asks for nothing more.
        for ([_]Asked{ narrow, late }, order) |asked, session| _ = try session.ok("Network.emulateNetworkConditions", asked);
        try scene.fx.host.call(&network, Network.look);
        try testing.expectEqual(both, network.conditions.?);
        _ = try order[0].ok("Network.emulateNetworkConditions", .{ .offline = false, .latency = 0, .downloadThroughput = -1, .uploadThroughput = -1 });
        try scene.fx.host.call(&network, Network.look);
        try testing.expectEqual(late_alone, network.conditions.?);
    }
}

test "the headers of two sessions go out together, and a session takes its own alone with it" {
    try ofEach(struct {
        fn check(scene: *Scene) !void {
            const set = "Network.setExtraHTTPHeaders";
            _ = try scene.one.ok("Network.enable", .{});
            _ = try scene.two.ok("Network.enable", .{});
            _ = try scene.one.ok(set, .{ .headers = .{ .@"X-One" = "1", .@"X-Both" = "one" } });
            _ = try scene.two.ok(set, .{ .headers = .{ .@"X-Two" = "2", .@"X-Both" = "two" } });
            // Of a name that both give, the last one's.
            try scene.expectHeaders(&.{ .{ "X-One", "1" }, .{ "X-Two", "2" }, .{ "X-Both", "two" } });
            _ = try scene.two.ok(set, .{ .headers = struct {}{} });
            try scene.expectHeaders(&.{ .{ "X-One", "1" }, .{ "X-Two", null }, .{ "X-Both", "one" } });
            _ = try scene.two.ok(set, .{ .headers = .{ .@"X-Two" = "2" } });
            try scene.two.detach();
            try scene.expectHeaders(&.{ .{ "X-One", "1" }, .{ "X-Two", null }, .{ "X-Both", "one" } });
        }
    }.check);
}

test "a tab that is loaded again after its crash asks for nothing that a session refuses, though that enabled no domain" {
    var fx: events.Fixture = .{};
    try fx.start(.{ .js_memory_limit = events.memory_limit }, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    _ = try page.ok(by_rule, refuse);
    try page.crash();
    try page.goOn("/page");
    const fetched = "fetch('/refused').then(answer => answer.text(), error => error.name)";
    try page.expect("TypeError", fetched);
    // They are still the ones that it may replace.
    _ = try page.ok(by_rule, refuse_none);
    try page.expect("reached", fetched);
}
