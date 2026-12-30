//! A client that holds requests answers them itself, off line too: `Network.emulateNetworkConditions` with `offline` refuses a request
//! when the client lets it go, not before it is asked (GitHub #1705), as Chrome 160 does
//! (wpt-results/lanes/cmds1/t62-asked/evidence/offline.txt).

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const fixture = @import("f3_worker_fixture.zig");

const Fixture = fixture.Fixture;
const LeakChecked = fixture.LeakChecked;

const at_request = "{\"patterns\":[{\"urlPattern\":\"*/data.json*\"},{\"urlPattern\":\"*/there\"}]}";
const at_response = "{\"patterns\":[{\"urlPattern\":\"*/data.json*\",\"requestStage\":\"Response\"}]}";
const answer = "\"responseCode\":200,\"responseHeaders\":[{\"name\":\"content-type\",\"value\":\"text/html\"},{\"name\":\"access-control-allow-origin\",\"value\":\"*\"},{\"name\":\"access-control-allow-headers\",\"value\":\"*\"}],\"body\":\"dGhlIGNsaWVudA==\"";
const answered = "{\"type\":\"string\",\"value\":\"200 the client\"}";
const failed = "{\"type\":\"string\",\"value\":\"TypeError\"}";

const Page = struct {
    fx: Fixture,
    session: []const u8,

    fn open(allocator: std.mem.Allocator, patterns: []const u8) !Page {
        var self: Page = .{ .fx = try .open(allocator, .{}), .session = undefined };
        errdefer self.fx.close();
        self.session = self.fx.page_session;
        try self.fx.ok("Network.enable", "{}", self.session);
        if (patterns.len > 0) try self.fx.ok("Fetch.enable", patterns, self.session);
        try self.fx.ok("Network.emulateNetworkConditions", "{\"offline\":true,\"latency\":0,\"downloadThroughput\":-1,\"uploadThroughput\":-1}", self.session);
        return self;
    }

    fn fetches(self: *Page, arguments: []const u8) !void {
        var source: [400]u8 = undefined;
        self.fx.allocator.free(try self.fx.evaluate(try std.fmt.bufPrint(&source, "window.got = fetch({s}).then(async (r) => r.status + ' ' + await r.text(), (x) => x.name); 0", .{arguments})));
    }

    /// The client is asked about a request of `method` - with why it has no answer, at the response stage - and says `command`.
    fn asked(self: *Page, method: []const u8, reason: ?[]const u8, command: []const u8, more: []const u8) !void {
        const paused = try self.fx.awaitEvent("Fetch.requestPaused", self.session, null);
        defer paused.deinit();
        try testing.expectEqualStrings(method, cdp.stringAt(paused.value, "params.request.method").?);
        try testing.expectEqualStrings(reason orelse "", cdp.stringAt(paused.value, "params.responseErrorReason") orelse "");
        var params: [512]u8 = undefined;
        try self.fx.ok(command, try std.fmt.bufPrint(&params, "{{\"requestId\":\"{s}\"{s}{s}}}", .{ cdp.stringAt(paused.value, "params.requestId").?, if (more.len > 0) "," else "", more }), self.session);
    }

    fn hearsNoNetwork(self: *Page) !void {
        const event = while (true) {
            const event = try self.fx.awaitEvent("Network.loadingFailed", self.session, null);
            // Not the page's icon, which has none either.
            if (!std.mem.eql(u8, cdp.stringAt(event.value, "params.type").?, "Other")) break event;
            event.deinit();
        };
        defer event.deinit();
        try testing.expectEqualStrings("net::ERR_INTERNET_DISCONNECTED", cdp.stringAt(event.value, "params.errorText").?);
    }
};

fn withPage(patterns: []const u8, comptime check: fn (page: *Page) anyerror!void) !void {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var page = try Page.open(gpa.allocator(), patterns);
    defer page.fx.close();
    try check(&page);
    // Nothing went out.
    for ([_][]const u8{ "/data.json?off", "/data.json" }) |path| try testing.expectEqual(@as(usize, 0), page.fx.site.countOf(path));
}

test "off line, a client that holds requests answers a page's fetch, one of another site with the question before it, one that blocks the page, and a navigation" {
    try withPage(at_request, struct {
        fn check(page: *Page) !void {
            const fx = &page.fx;
            try page.fetches("'/data.json?off'");
            try page.asked("GET", null, "Fetch.fulfillRequest", answer);
            try fx.expectEvaluate("got", answered);

            try page.fetches("location.origin.replace('127.0.0.1', 'localhost') + '/data.json?off', { headers: { 'x-its': '1' } }");
            try page.asked("OPTIONS", null, "Fetch.fulfillRequest", answer);
            try page.asked("GET", null, "Fetch.fulfillRequest", answer);
            try fx.expectEvaluate("got", answered);

            fx.allocator.free(try fx.evaluate("window.got = new Promise((f) => setTimeout(() => { const x = new XMLHttpRequest(); x.open('GET', '/data.json?off', false); x.send(); f(x.status + ' ' + x.responseText); })); 0"));
            try page.asked("GET", null, "Fetch.fulfillRequest", answer);
            try fx.expectEvaluate("got", answered);

            var address: [96]u8 = undefined;
            var params: [160]u8 = undefined;
            const navigation = try fx.sendOnly("Page.navigate", try std.fmt.bufPrint(&params, "{{\"url\":\"{s}\"}}", .{try fx.url(&address, "/there")}), page.session);
            try page.asked("GET", null, "Fetch.fulfillRequest", answer);
            const done = try fx.client.?.answerTo(navigation);
            defer done.deinit();
            try testing.expectEqualStrings("", cdp.stringAt(done.value, "result.errorText") orelse "");
        }
    }.check);
}

test "off line, a request that its client lets go fails for want of a network, and one that the client asks to see the answer of has that for its answer" {
    try withPage(at_request, struct {
        fn check(page: *Page) !void {
            try page.fetches("'/data.json?off'");
            try page.asked("GET", null, "Fetch.continueRequest", "");
            try page.hearsNoNetwork();
            try page.fx.expectEvaluate("got", failed);

            try page.fetches("'/data.json?off'");
            try page.asked("GET", null, "Fetch.continueRequest", "\"interceptResponse\":true");
            try page.asked("GET", "InternetDisconnected", "Fetch.fulfillRequest", answer);
            try page.fx.expectEvaluate("got", answered);
        }
    }.check);
    try withPage(at_response, struct {
        fn check(page: *Page) !void {
            try page.fetches("'/data.json?off'");
            try page.asked("GET", "InternetDisconnected", "Fetch.continueRequest", "");
            try page.hearsNoNetwork();
            try page.fx.expectEvaluate("got", failed);
            page.fx.allocator.free(try page.fx.evaluate("window.got = new Promise((f) => setTimeout(() => { const x = new XMLHttpRequest(); x.open('GET', '/data.json?off', false); x.send(); f(x.status + ' ' + x.responseText); })); 0"));
            try page.asked("GET", "InternetDisconnected", "Fetch.fulfillRequest", answer);
            try page.fx.expectEvaluate("got", answered);
        }
    }.check);
}

test "off line, a page whose client holds no request has none answered" {
    try withPage("", struct {
        fn check(page: *Page) !void {
            for ([_][]const u8{ "'/data.json?off'", "location.origin.replace('127.0.0.1', 'localhost') + '/data.json?off', { headers: { 'x-its': '1' } }" }) |arguments| {
                try page.fetches(arguments);
                try page.hearsNoNetwork();
                try page.fx.expectEvaluate("got", failed);
            }
        }
    }.check);
}
