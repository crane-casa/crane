//! Network.clearBrowserCache over a page session (GitHub #195): what the
//! browser context has stored, what is on its way, and the CORS preflights
//! that it remembers are asked of the server again; another context keeps
//! its own; and the browser session does not know the command.
//!
//! Each expectation is what Chrome 160.0.8195.19 did with the same requests
//! on 2026-12-24 (a page's fetch()es, the server counting them).
//! NetworkHandler::ClearBrowserCache asks the BrowsingDataRemover for
//! DATA_TYPE_CACHE over all time.
const std = @import("std");
const give_up = @import("give_up");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const browser_mod = @import("browser");
const devtools = @import("devtools");
const cdp = @import("cdp_client.zig");
const LoopbackListener = @import("loopback_listener").LoopbackListener;

const LeakChecked = @import("root").poisoning.DebugAllocator(.{ .thread_safe = true });

/// The loopback site: a page, two answers fresh for ten minutes - the second
/// one's body half sent until the test lets the rest go - and one that needs
/// a preflight, remembered for as long. It counts what it is asked.
const Site = struct {
    allocator: Allocator,
    listener: LoopbackListener,
    thread: ?std.Thread = null,
    active: std.atomic.Value(u32) = .init(0),
    stored: std.atomic.Value(u32) = .init(0),
    slow: std.atomic.Value(u32) = .init(0),
    preflights: std.atomic.Value(u32) = .init(0),
    released: std.atomic.Value(bool) = .init(false),

    fn start(allocator: Allocator) !*Site {
        const self = try allocator.create(Site);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .listener = try LoopbackListener.open(.{}) };
        errdefer self.listener.close();
        self.thread = try std.Thread.spawn(.{}, serve, .{self});
        return self;
    }

    fn stop(self: *Site) void {
        self.released.store(true, .release);
        self.listener.stop();
        self.thread.?.join();
        self.listener.close();
        while (self.active.load(.acquire) != 0) std.Thread.yield() catch {};
        self.allocator.destroy(self);
    }

    fn serve(self: *Site) void {
        while (self.listener.accept()) |stream| {
            _ = self.active.fetchAdd(1, .acq_rel);
            const thread = std.Thread.spawn(.{}, answerAndClose, .{ self, stream }) catch {
                _ = self.active.fetchSub(1, .acq_rel);
                stream.close(testing.io);
                continue;
            };
            thread.detach();
        }
    }

    fn answerAndClose(self: *Site, stream: std.Io.net.Stream) void {
        defer _ = self.active.fetchSub(1, .acq_rel);
        defer stream.close(testing.io);
        self.answer(stream) catch {};
    }

    fn answer(self: *Site, stream: std.Io.net.Stream) !void {
        var input: [8192]u8 = undefined;
        var reader = stream.reader(testing.io, &input);
        while (std.mem.indexOf(u8, reader.interface.buffered(), "\r\n\r\n") == null) try reader.interface.fillMore();
        const head = reader.interface.buffered();
        var parts = std.mem.tokenizeScalar(u8, head[0 .. std.mem.indexOf(u8, head, "\r\n") orelse return], ' ');
        const method = parts.next() orelse return;
        const path = parts.next() orelse return;
        var output: [1024]u8 = undefined;
        var writer = stream.writer(testing.io, &output);
        const out = &writer.interface;
        if (std.mem.eql(u8, method, "OPTIONS")) {
            _ = self.preflights.fetchAdd(1, .acq_rel);
            try out.writeAll("HTTP/1.1 204 No Content\r\nAccess-Control-Allow-Origin: *\r\nAccess-Control-Allow-Headers: x-a\r\nAccess-Control-Max-Age: 600\r\nConnection: close\r\n\r\n");
            return out.flush();
        }
        const is_page = std.mem.eql(u8, path, "/page.html");
        const is_slow = std.mem.eql(u8, path, "/slow");
        if (std.mem.eql(u8, path, "/stored")) _ = self.stored.fetchAdd(1, .acq_rel);
        const fresh = is_slow or std.mem.eql(u8, path, "/stored");
        const body = if (is_page) "<!doctype html><title>page</title><p>page" else "0123456789";
        try out.print("HTTP/1.1 200 OK\r\nContent-Type: {s}\r\nContent-Length: {d}\r\nCache-Control: {s}\r\nAccess-Control-Allow-Origin: *\r\nConnection: close\r\n\r\n", .{ if (is_page) "text/html" else "text/plain", body.len, if (fresh) "max-age=600" else "no-store" });
        if (!is_slow) {
            try out.writeAll(body);
            return out.flush();
        }
        try out.writeAll(body[0..5]);
        try out.flush();
        _ = self.slow.fetchAdd(1, .acq_rel);
        const waiting: give_up.Deadline = .default();
        while (!self.released.load(.acquire) and !waiting.expired()) try std.Io.sleep(testing.io, .fromMilliseconds(1), .awake);
        try out.writeAll(body[5..]);
        try out.flush();
    }
};

/// A Browser with the remote end on it, the site, and a client of its
/// browser target.
const Fixture = struct {
    arena: Allocator,
    site: *Site,
    client: *cdp.Client,

    /// A page of the context (none: the default one) at the site: its session.
    fn page(self: *Fixture, context: ?[]const u8) ![]const u8 {
        const params = if (context) |c| try std.fmt.allocPrint(self.arena, "{{\"url\":\"about:blank\",\"browserContextId\":\"{s}\"}}", .{c}) else "{\"url\":\"about:blank\"}";
        const made = try self.client.call("Target.createTarget", params, "");
        defer made.deinit();
        const attached = try self.client.call("Target.attachToTarget", try std.fmt.allocPrint(self.arena, "{{\"targetId\":\"{s}\",\"flatten\":true}}", .{cdp.stringAt(made.value, "result.targetId").?}), "");
        defer attached.deinit();
        const session = try self.arena.dupe(u8, cdp.stringAt(attached.value, "result.sessionId").?);
        (try self.client.call("Page.enable", "{}", session)).deinit();
        const navigate = try std.fmt.allocPrint(self.arena, "{{\"url\":\"http://127.0.0.1:{d}/page.html\"}}", .{self.site.listener.port()});
        (try self.client.call("Page.navigate", navigate, session)).deinit();
        (try self.client.waitEventOn("Page.loadEventFired", session)).deinit();
        return session;
    }

    /// `expression`'s string in the session's page, its promise awaited.
    fn text(self: *Fixture, session: []const u8, expression: []const u8) ![]const u8 {
        const params = try std.fmt.allocPrint(self.arena, "{{\"expression\":{f},\"returnByValue\":true,\"awaitPromise\":true}}", .{std.json.fmt(expression, .{})});
        const answer = try self.client.call("Runtime.evaluate", params, session);
        defer answer.deinit();
        return self.arena.dupe(u8, cdp.stringAt(answer.value, "result.result.value") orelse "<none>");
    }

    /// The page asks for `path`; how often the server has been asked for it then.
    fn asked(self: *Fixture, session: []const u8, path: []const u8, count: *const std.atomic.Value(u32)) !u32 {
        try testing.expectEqualStrings("0123456789", try self.text(session, try std.fmt.allocPrint(self.arena, "fetch('{s}').then(r => r.text())", .{path})));
        return count.load(.acquire);
    }

    /// The preflights that a cross-origin fetch with a header of its own has had.
    fn preflights(self: *Fixture, session: []const u8) !u32 {
        const url = try std.fmt.allocPrint(self.arena, "fetch('http://localhost:{d}/cross', {{headers: {{'X-A': '1'}}}}).then(r => r.text())", .{self.site.listener.port()});
        try testing.expectEqualStrings("0123456789", try self.text(session, url));
        return self.site.preflights.load(.acquire);
    }

    fn clear(self: *Fixture, session: []const u8) !void {
        const answer = try self.client.call("Network.clearBrowserCache", "{}", session);
        defer answer.deinit();
        if (cdp.stringAt(answer.value, "error.message")) |message| {
            std.debug.print("Network.clearBrowserCache: {s}\n", .{message});
            return error.Refused;
        }
        try testing.expectEqual(@as(usize, 0), cdp.at(answer.value, "result").?.object.count());
    }
};

fn run(comptime body: fn (*Fixture) anyerror!void) !void {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    const allocator = gpa.allocator();
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const site = try Site.start(allocator);
    defer site.stop();
    const host = try browser_mod.BrowserHost.start(allocator, .{});
    defer host.stop();
    const server = try devtools.Server.start(allocator, .{ .port = 0, .default_host = host });
    defer server.stop();
    var version = try cdp.httpGet(allocator, server.port, "/json/version", &.{"Host: 127.0.0.1"});
    defer version.deinit();
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, version.body, .{});
    defer parsed.deinit();
    const ws = parsed.value.object.get("webSocketDebuggerUrl").?.string;
    const client = try cdp.Client.openWebSocket(allocator, server.port, ws[std.mem.indexOf(u8, ws, "/devtools/").?..], null);
    defer client.close();
    if (client.upgrade_status != 101) return error.UpgradeRefused;
    var fixture: Fixture = .{ .arena = arena_state.allocator(), .site = site, .client = client };
    try body(&fixture);
}

test "Network.clearBrowserCache: what was stored, and the preflights that were remembered, are asked of the server again, once (GitHub #195)" {
    try run(struct {
        fn body(f: *Fixture) !void {
            const page = try f.page(null);
            for ([_]u32{ 1, 1 }) |n| try testing.expectEqual(n, try f.asked(page, "/stored", &f.site.stored));
            for ([_]u32{ 1, 1 }) |n| try testing.expectEqual(n, try f.preflights(page));
            try f.clear(page);
            for ([_]u32{ 2, 2 }) |n| try testing.expectEqual(n, try f.asked(page, "/stored", &f.site.stored));
            for ([_]u32{ 2, 2 }) |n| try testing.expectEqual(n, try f.preflights(page));
            // The cookies' command leaves the cache as it is.
            (try f.client.call("Network.clearBrowserCookies", "{}", page)).deinit();
            try testing.expectEqual(@as(u32, 2), try f.asked(page, "/stored", &f.site.stored));
        }
    }.body);
}

test "Network.clearBrowserCache: a response that is on its way is not stored when it has come (GitHub #195)" {
    try run(struct {
        fn body(f: *Fixture) !void {
            const page = try f.page(null);
            _ = try f.text(page, "globalThis.slow = fetch('/slow').then(r => r.text()); 'started'");
            const waiting: give_up.Deadline = .default();
            while (f.site.slow.load(.acquire) == 0) {
                if (waiting.expired()) return error.NeverAsked;
                try std.Io.sleep(testing.io, .fromMilliseconds(1), .awake);
            }
            try f.clear(page);
            f.site.released.store(true, .release);
            // The page that asked for it has it all the same.
            try testing.expectEqualStrings("0123456789", try f.text(page, "slow"));
            for ([_]u32{ 2, 2 }) |n| try testing.expectEqual(n, try f.asked(page, "/slow", &f.site.slow));
        }
    }.body);
}

test "Network.clearBrowserCache is the page's browser context's: another context keeps its cache, and the browser session has no such command (GitHub #195)" {
    try run(struct {
        fn body(f: *Fixture) !void {
            const context = try f.client.call("Target.createBrowserContext", "{}", "");
            defer context.deinit();
            const one = try f.page(null);
            const other = try f.page(cdp.stringAt(context.value, "result.browserContextId").?);
            try testing.expectEqual(@as(u32, 1), try f.asked(one, "/stored", &f.site.stored));
            try testing.expectEqual(@as(u32, 2), try f.asked(other, "/stored", &f.site.stored));
            try f.clear(one);
            try testing.expectEqual(@as(u32, 2), try f.asked(other, "/stored", &f.site.stored));
            try testing.expectEqual(@as(u32, 3), try f.asked(one, "/stored", &f.site.stored));
            const refused = try f.client.call("Network.clearBrowserCache", "{}", "");
            defer refused.deinit();
            try testing.expectEqualStrings("'Network.clearBrowserCache' wasn't found", cdp.stringAt(refused.value, "error.message").?);
        }
    }.body);
}
