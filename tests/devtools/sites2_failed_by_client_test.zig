//! What a client hears of a request that failed, its own refusals first (GitHub #1472). A client that answers the requests of a page has one
//! of them fail with `Fetch.failRequest` and a reason: Playwright does it with the icon of every page, "Aborted", and Crane wrote an error into
//! the console that the client reads. Chrome writes none for a cancellation, which net::ERR_ABORTED is, and none for a document, whose request
//! is its browser process's. `Network.loadingFailed` says there which of the two it is (`canceled`), and by what a request was blocked.
//!
//! The lines are Chrome's: 160.0.8195.19, a client that fails each request of a page with each reason (2026-12-25).
const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const replay = @import("cdpr_replay.zig");

/// A page of `site`, and a client that holds each request of it that has `/x` in its address.
const Page = struct {
    site: *replay.Site,
    fx: *replay.Fixture,
    session: []u8,
    allocator: std.mem.Allocator,
    asked: u32 = 0,

    fn open(allocator: std.mem.Allocator) !Page {
        const site = try replay.Site.start(allocator);
        errdefer site.stop();
        const fx = try replay.Fixture.start(allocator);
        errdefer fx.stop();
        const rec = &fx.rec;
        _ = try rec.result(try rec.send("Target.setAutoAttach", "{\"autoAttach\":true,\"waitForDebuggerOnStart\":false,\"flatten\":true}", ""));
        const attached = try rec.awaitEvent("Target.attachedToTarget", "", 0, &.{.{ .path = "params.targetInfo.type", .equals = "page" }});
        const session = try replay.dupeAt(allocator, rec.at(attached), "params.sessionId");
        errdefer allocator.free(session);
        for ([_][]const u8{ "Page.enable", "Network.enable", "Log.enable" }) |command| _ = try rec.result(try rec.send(command, "{}", session));
        var self: Page = .{ .site = site, .fx = fx, .session = session, .allocator = allocator };
        try self.show("/frame.html");
        _ = try rec.result(try rec.send("Fetch.enable", "{\"patterns\":[{\"urlPattern\":\"*/x*\"}]}", session));
        return self;
    }

    fn close(self: *Page) void {
        self.allocator.free(self.session);
        self.fx.stop();
        self.site.stop();
    }

    fn show(self: *Page, path: []const u8) !void {
        var url: [96]u8 = undefined;
        var params: [256]u8 = undefined;
        _ = try self.fx.rec.result(try self.fx.rec.send("Page.navigate", try std.fmt.bufPrint(&params, "{{\"url\":\"{s}\"}}", .{try self.site.url(&url, path)}), self.session));
    }

    fn run(self: *Page, session: []const u8, source: []const u8) !void {
        const expression = try std.json.Stringify.valueAlloc(self.allocator, source, .{});
        defer self.allocator.free(expression);
        const params = try std.fmt.allocPrint(self.allocator, "{{\"expression\":{s}}}", .{expression});
        defer self.allocator.free(params);
        _ = try self.fx.rec.result(try self.fx.rec.send("Runtime.evaluate", params, session));
    }

    /// `source`, with an address of the site's in the place of its `@`, is run in the page, the request that comes of it fails with `reason`,
    /// and what the client is told of that on `session`, whose request it is, is written to `out`.
    fn expectTold(self: *Page, out: *std.Io.Writer, kind: []const u8, source: []const u8, reason: []const u8, session: []const u8) !void {
        const rec = &self.fx.rec;
        self.asked += 1;
        var url_buffer: [96]u8 = undefined;
        var path: [16]u8 = undefined;
        const url = try self.site.url(&url_buffer, try std.fmt.bufPrint(&path, "/x{d}", .{self.asked}));
        const start = rec.log.items.len;
        const asking = try std.mem.replaceOwned(u8, self.allocator, source, "@", url);
        defer self.allocator.free(asking);
        try self.run(self.session, asking);
        const paused = rec.at(try rec.awaitEvent("Fetch.requestPaused", self.session, start, &.{.{ .path = "params.request.url", .equals = url }}));
        var params: [128]u8 = undefined;
        _ = try rec.result(try rec.send("Fetch.failRequest", try std.fmt.bufPrint(&params, "{{\"requestId\":\"{s}\",\"errorReason\":\"{s}\"}}", .{ cdp.stringAt(paused, "params.requestId").?, reason }), self.session));
        const failed = rec.at(try rec.awaitEvent("Network.loadingFailed", session, start, &.{.{ .path = "params.requestId", .equals = cdp.stringAt(paused, "params.networkId").? }}));
        // The log's entry is written as the failure is told: it is there when the page answers again.
        try self.run(self.session, "0");
        try out.print("{s} {s}: {s}", .{ kind, reason, cdp.stringAt(failed, "params.errorText").? });
        if (cdp.at(failed, "params.canceled")) |canceled| try out.writeAll(if (canceled.bool) ", canceled" else "") else try out.writeAll(", canceled or not is not said");
        if (cdp.stringAt(failed, "params.blockedReason")) |why| try out.print(", blocked by {s}", .{why});
        var from = start;
        while (rec.eventIndex("Log.entryAdded", self.session, from, &.{})) |index| : (from = index + 1) try out.print("; the log says: {s}", .{cdp.stringAt(rec.at(index), "params.entry.text").?});
        try out.writeByte('\n');
    }
};

const reasons = [_][]const u8{
    "Failed",           "Aborted",         "TimedOut",             "AccessDenied",       "ConnectionClosed", "ConnectionReset",   "ConnectionRefused", "ConnectionAborted",
    "ConnectionFailed", "NameNotResolved", "InternetDisconnected", "AddressUnreachable", "BlockedByClient",  "BlockedByResponse",
};
const four = [_][]const u8{ "Failed", "Aborted", "BlockedByClient", "BlockedByResponse" };

const Kind = struct { name: []const u8, source: []const u8, reasons: []const []const u8 = &four };

test "a client hears of a request that it has fail what the reason says, and the log of the page says nothing of a cancellation or of a document" {
    var gpa: replay.LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var page = try Page.open(gpa.allocator());
    defer page.close();
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    for ([_]Kind{
        .{ .name = "fetch", .source = "fetch('@').catch(() => 0); 0", .reasons = &reasons },
        .{ .name = "image", .source = "document.body.append(Object.assign(new Image(), { src: '@' }))" },
        .{ .name = "script", .source = "document.body.append(Object.assign(document.createElement('script'), { src: '@' }))" },
        .{ .name = "sheet", .source = "document.head.append(Object.assign(document.createElement('link'), { rel: 'stylesheet', href: '@' }))" },
        .{ .name = "frame", .source = "document.body.append(Object.assign(document.createElement('iframe'), { src: '@' }))" },
    }) |kind| for (kind.reasons) |reason| try page.expectTold(&out.writer, kind.name, kind.source, reason, page.session);
    try testing.expectEqualStrings(
        \\fetch Failed: net::ERR_FAILED; the log says: Failed to load resource: net::ERR_FAILED
        \\fetch Aborted: net::ERR_ABORTED, canceled
        \\fetch TimedOut: net::ERR_TIMED_OUT; the log says: Failed to load resource: net::ERR_TIMED_OUT
        \\fetch AccessDenied: net::ERR_ACCESS_DENIED; the log says: Failed to load resource: net::ERR_ACCESS_DENIED
        \\fetch ConnectionClosed: net::ERR_CONNECTION_CLOSED; the log says: Failed to load resource: net::ERR_CONNECTION_CLOSED
        \\fetch ConnectionReset: net::ERR_CONNECTION_RESET; the log says: Failed to load resource: net::ERR_CONNECTION_RESET
        \\fetch ConnectionRefused: net::ERR_CONNECTION_REFUSED; the log says: Failed to load resource: net::ERR_CONNECTION_REFUSED
        \\fetch ConnectionAborted: net::ERR_CONNECTION_ABORTED; the log says: Failed to load resource: net::ERR_CONNECTION_ABORTED
        \\fetch ConnectionFailed: net::ERR_CONNECTION_FAILED; the log says: Failed to load resource: net::ERR_CONNECTION_FAILED
        \\fetch NameNotResolved: net::ERR_NAME_NOT_RESOLVED; the log says: Failed to load resource: net::ERR_NAME_NOT_RESOLVED
        \\fetch InternetDisconnected: net::ERR_INTERNET_DISCONNECTED; the log says: Failed to load resource: net::ERR_INTERNET_DISCONNECTED
        \\fetch AddressUnreachable: net::ERR_ADDRESS_UNREACHABLE; the log says: Failed to load resource: net::ERR_ADDRESS_UNREACHABLE
        \\fetch BlockedByClient: net::ERR_BLOCKED_BY_CLIENT.Inspector, blocked by inspector; the log says: Failed to load resource: net::ERR_BLOCKED_BY_CLIENT.Inspector
        \\fetch BlockedByResponse: net::ERR_BLOCKED_BY_RESPONSE, blocked by other; the log says: Failed to load resource: net::ERR_BLOCKED_BY_RESPONSE
        \\image Failed: net::ERR_FAILED; the log says: Failed to load resource: net::ERR_FAILED
        \\image Aborted: net::ERR_ABORTED, canceled
        \\image BlockedByClient: net::ERR_BLOCKED_BY_CLIENT.Inspector, blocked by inspector; the log says: Failed to load resource: net::ERR_BLOCKED_BY_CLIENT.Inspector
        \\image BlockedByResponse: net::ERR_BLOCKED_BY_RESPONSE, blocked by other; the log says: Failed to load resource: net::ERR_BLOCKED_BY_RESPONSE
        \\script Failed: net::ERR_FAILED; the log says: Failed to load resource: net::ERR_FAILED
        \\script Aborted: net::ERR_ABORTED, canceled
        \\script BlockedByClient: net::ERR_BLOCKED_BY_CLIENT.Inspector, blocked by inspector; the log says: Failed to load resource: net::ERR_BLOCKED_BY_CLIENT.Inspector
        \\script BlockedByResponse: net::ERR_BLOCKED_BY_RESPONSE, blocked by other; the log says: Failed to load resource: net::ERR_BLOCKED_BY_RESPONSE
        \\sheet Failed: net::ERR_FAILED; the log says: Failed to load resource: net::ERR_FAILED
        \\sheet Aborted: net::ERR_ABORTED, canceled
        \\sheet BlockedByClient: net::ERR_BLOCKED_BY_CLIENT.Inspector, blocked by inspector; the log says: Failed to load resource: net::ERR_BLOCKED_BY_CLIENT.Inspector
        \\sheet BlockedByResponse: net::ERR_BLOCKED_BY_RESPONSE, blocked by other; the log says: Failed to load resource: net::ERR_BLOCKED_BY_RESPONSE
        \\frame Failed: net::ERR_FAILED
        \\frame Aborted: net::ERR_ABORTED, canceled
        \\frame BlockedByClient: net::ERR_BLOCKED_BY_CLIENT, blocked by inspector
        \\frame BlockedByResponse: net::ERR_BLOCKED_BY_RESPONSE, blocked by other
        \\
    , out.written());
}

test "a client hears the same of a worker's request, on the worker's session, and the log of the page says nothing of it" {
    var gpa: replay.LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    const allocator = gpa.allocator();
    var page = try Page.open(allocator);
    defer page.close();
    const rec = &page.fx.rec;
    page.site.script = "onmessage = (e) => fetch(e.data).catch(() => 0);";
    _ = try rec.result(try rec.send("Target.setAutoAttach", "{\"autoAttach\":true,\"waitForDebuggerOnStart\":true,\"flatten\":true}", page.session));
    const start = rec.log.items.len;
    try page.run(page.session, "globalThis.w = new Worker('/script.js'); 0");
    const attached = try rec.awaitEvent("Target.attachedToTarget", page.session, start, &.{.{ .path = "params.targetInfo.type", .equals = "worker" }});
    const worker = try replay.dupeAt(allocator, rec.at(attached), "params.sessionId");
    defer allocator.free(worker);
    _ = try rec.result(try rec.send("Network.enable", "{}", worker));
    _ = try rec.result(try rec.send("Runtime.runIfWaitingForDebugger", "{}", worker));
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    for (four) |reason| try page.expectTold(&out.writer, "a worker's fetch", "w.postMessage('@')", reason, worker);
    try testing.expectEqualStrings(
        \\a worker's fetch Failed: net::ERR_FAILED
        \\a worker's fetch Aborted: net::ERR_ABORTED, canceled
        \\a worker's fetch BlockedByClient: net::ERR_BLOCKED_BY_CLIENT.Inspector, blocked by inspector
        \\a worker's fetch BlockedByResponse: net::ERR_BLOCKED_BY_RESPONSE, blocked by other
        \\
    , out.written());
}

test "a page whose document fails is told of as a frame is, and its log says nothing" {
    var gpa: replay.LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var page = try Page.open(gpa.allocator());
    defer page.close();
    const rec = &page.fx.rec;
    for ([_]struct { reason: []const u8, text: []const u8, canceled: bool = false, blocked: ?[]const u8 = null }{
        .{ .reason = "Aborted", .text = "net::ERR_ABORTED", .canceled = true },
        .{ .reason = "BlockedByClient", .text = "net::ERR_BLOCKED_BY_CLIENT", .blocked = "inspector" },
        .{ .reason = "ConnectionRefused", .text = "net::ERR_CONNECTION_REFUSED" },
    }) |one| {
        errdefer std.debug.print("{s}\n", .{one.reason});
        const start = rec.log.items.len;
        var url: [96]u8 = undefined;
        var params: [256]u8 = undefined;
        const asked = try rec.send("Page.navigate", try std.fmt.bufPrint(&params, "{{\"url\":\"{s}\"}}", .{try page.site.url(&url, "/x")}), page.session);
        const paused = rec.at(try rec.awaitEvent("Fetch.requestPaused", page.session, start, &.{.{ .path = "params.resourceType", .equals = "Document" }}));
        _ = try rec.result(try rec.send("Fetch.failRequest", try std.fmt.bufPrint(&params, "{{\"requestId\":\"{s}\",\"errorReason\":\"{s}\"}}", .{ cdp.stringAt(paused, "params.requestId").?, one.reason }), page.session));
        const failed = rec.at(try rec.awaitEvent("Network.loadingFailed", page.session, start, &.{.{ .path = "params.requestId", .equals = cdp.stringAt(paused, "params.networkId").? }}));
        try testing.expectEqualStrings(one.text, cdp.stringAt(failed, "params.errorText").?);
        try testing.expectEqual(one.canceled, (cdp.at(failed, "params.canceled") orelse return error.CanceledIsNotSaid).bool);
        if (one.blocked) |why| try testing.expectEqualStrings(why, cdp.stringAt(failed, "params.blockedReason") orelse "(none)") else try testing.expect(cdp.at(failed, "params.blockedReason") == null);
        _ = try rec.result(asked);
        try page.run(page.session, "0");
        try testing.expectEqual(@as(usize, 0), rec.countEvents("Log.entryAdded", page.session, start, &.{.{ .path = "params.entry.networkRequestId", .equals = cdp.stringAt(paused, "params.networkId").? }}));
    }
}
