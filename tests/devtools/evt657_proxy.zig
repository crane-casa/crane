//! An HTTP proxy and the https sites behind it, for the tests of what a page
//! gets through one (evt657_proxy_tunnel_test.zig; GitHub #1288, #1296): and a
//! tab of a browser context that goes through it, with a client's session.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const cdp = @import("cdp_client.zig");
const fixture = @import("f3_worker_fixture.zig");
const header = @import("page_events.zig").header;

const Fixture = fixture.Fixture;

/// The proxy, and the sites that it reaches: each connection a thread. What a
/// host is called says how the proxy answers for it.
pub const Proxy = struct {
    allocator: std.mem.Allocator,
    listener: platform.DevtoolsListener,
    wake: platform.DevtoolsWake,
    tls: platform.DevtoolsTlsServerInfo,
    acceptor: ?std.Thread = null,
    mutex: std.Io.Mutex = .init,
    connections: std.ArrayListUnmanaged(std.Thread) = .empty,
    /// The requests' heads that the proxy was sent, and those that the sites
    /// were, behind it.
    of_proxy: std.ArrayListUnmanaged(u8) = .empty,
    of_sites: std.ArrayListUnmanaged(u8) = .empty,

    pub const password = "Proxy-Authorization: Basic dTpw";
    const page = "<!doctype html><title>of the site</title><link rel=icon href=data:,>";
    const own_page = "<!doctype html><title>of the proxy</title><link rel=icon href=data:,>";
    const own_fields = "Content-Type: text/html\r\nX-One: of the proxy\r\nSet-Cookie: of=the-proxy\r\n";

    pub fn start(allocator: std.mem.Allocator) !*Proxy {
        const self = try allocator.create(Proxy);
        errdefer allocator.destroy(self);
        const wake = try platform.devtoolsWakeNew();
        errdefer platform.devtoolsWakeClose(wake);
        const listener = try platform.devtoolsListenAddress(platform.Str.from("127.0.0.1"), 0);
        errdefer platform.devtoolsCloseListener(listener);
        const tls = try platform.devtoolsTlsServerNew(allocator, &.{});
        errdefer platform.devtoolsTlsServerClose(tls.handle);
        self.* = .{ .allocator = allocator, .listener = listener, .wake = wake, .tls = tls };
        self.acceptor = try std.Thread.spawn(.{}, accept, .{self});
        return self;
    }

    pub fn stop(self: *Proxy) void {
        platform.devtoolsWake(self.wake);
        self.acceptor.?.join();
        for (self.connections.items) |thread| thread.join();
        self.connections.deinit(self.allocator);
        self.of_proxy.deinit(self.allocator);
        self.of_sites.deinit(self.allocator);
        platform.devtoolsTlsServerClose(self.tls.handle);
        platform.devtoolsCloseListener(self.listener);
        platform.devtoolsWakeClose(self.wake);
        self.allocator.destroy(self);
    }

    fn accept(self: *Proxy) void {
        while (true) {
            const stream = (platform.devtoolsAccept(self.listener, self.wake) catch return) orelse return;
            const thread = std.Thread.spawn(.{}, serve, .{ self, stream }) catch {
                platform.devtoolsClose(stream);
                continue;
            };
            self.lock();
            defer self.unlock();
            self.connections.append(self.allocator, thread) catch @panic("out of memory in a test's server");
        }
    }

    fn lock(self: *Proxy) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
    }

    fn unlock(self: *Proxy) void {
        std.Io.Threaded.mutexUnlock(&self.mutex);
    }

    fn note(self: *Proxy, list: *std.ArrayListUnmanaged(u8), head: []const u8) void {
        self.lock();
        defer self.unlock();
        list.appendSlice(self.allocator, head) catch @panic("out of memory in a test's server");
    }

    /// How many of the proxy's requests start with `first` and have `field`.
    pub fn asked(self: *Proxy, first: []const u8, field: []const u8) usize {
        self.lock();
        defer self.unlock();
        var count: usize = 0;
        var heads = std.mem.splitSequence(u8, self.of_proxy.items, "\r\n\r\n");
        while (heads.next()) |head| {
            if (std.mem.startsWith(u8, head, first) and std.ascii.findIgnoreCase(head, field) != null) count += 1;
        }
        return count;
    }

    /// No site was told of the proxy's password.
    pub fn expectKeptFromSites(self: *Proxy) !void {
        self.lock();
        defer self.unlock();
        try testing.expect(self.of_sites.items.len > 0);
        try testing.expectEqual(@as(?usize, null), std.ascii.findIgnoreCase(self.of_sites.items, "proxy-authorization"));
    }

    /// A connection, plain or in TLS.
    const Wire = union(enum) {
        plain: platform.DevtoolsStream,
        tls: *platform.DevtoolsTlsStream,

        fn read(self: Wire, buffer: []u8, wake: platform.DevtoolsWake) ?usize {
            const got = switch (self) {
                .plain => |stream| platform.devtoolsReadOrWake(stream, buffer, wake) catch null,
                .tls => |stream| platform.devtoolsTlsRead(stream, buffer, wake) catch null,
            } orelse return null;
            return if (got == 0) null else got;
        }

        fn write(self: Wire, bytes: []const u8) bool {
            switch (self) {
                .plain => |stream| platform.devtoolsWrite(stream, platform.Bytes.from(bytes)) catch return false,
                .tls => |stream| platform.devtoolsTlsWrite(stream, platform.Bytes.from(bytes)) catch return false,
            }
            return true;
        }

        /// The next request's head, which nothing follows. Null at the end.
        fn head(self: Wire, buffer: []u8, wake: platform.DevtoolsWake) ?[]const u8 {
            var len: usize = 0;
            while (!std.mem.endsWith(u8, buffer[0..len], "\r\n\r\n")) {
                if (len == buffer.len) return null;
                len += self.read(buffer[len..], wake) orelse return null;
            }
            return buffer[0..len];
        }

        fn answer(self: Wire, status: []const u8, fields: []const u8, body: []const u8) bool {
            var buffer: [1024]u8 = undefined;
            return self.write(std.fmt.bufPrint(&buffer, "HTTP/1.1 {s}\r\n{s}Content-Length: {d}\r\n\r\n{s}", .{ status, fields, body.len, body }) catch return false);
        }
    };

    fn serve(self: *Proxy, stream: platform.DevtoolsStream) void {
        defer platform.devtoolsClose(stream);
        const wire: Wire = .{ .plain = stream };
        var buffer: [8192]u8 = undefined;
        while (wire.head(&buffer, self.wake)) |head| {
            self.note(&self.of_proxy, head);
            const connects = std.mem.startsWith(u8, head, "CONNECT ");
            const asks = std.mem.indexOf(u8, head[0 .. std.mem.indexOfScalar(u8, head, '\r') orelse head.len], "asks.test") != null;
            if (asks and std.mem.indexOf(u8, head, password) == null) {
                if (!wire.answer("407 Proxy Authentication Required", "Proxy-Authenticate: Basic realm=\"the proxy\"\r\n" ++ own_fields, own_page)) return;
                continue;
            }
            // An http: URL: the proxy hands the site's answer on.
            if (!connects) {
                if (!wire.answer("200 OK", "Content-Type: text/html\r\nSet-Cookie: seen=1\r\n", page)) return;
                continue;
            }
            if (std.mem.startsWith(u8, head, "CONNECT refuses.test")) {
                _ = wire.answer("403 Forbidden", own_fields, own_page);
                return;
            }
            const named = std.mem.startsWith(u8, head, "CONNECT named.test");
            if (!wire.write(if (named) "HTTP/1.1 200 OK\r\n" ++ own_fields ++ "\r\n" else "HTTP/1.1 200 Connection established\r\n\r\n")) return;
            const tls = (platform.devtoolsTlsAccept(self.allocator, self.tls.handle, stream, self.wake) catch return) orelse return;
            defer platform.devtoolsTlsClose(tls);
            return self.serveSite(.{ .tls = tls });
        }
    }

    fn serveSite(self: *Proxy, wire: Wire) void {
        var buffer: [8192]u8 = undefined;
        while (wire.head(&buffer, self.wake)) |head| {
            self.note(&self.of_sites, head);
            if (std.mem.startsWith(u8, head, "GET /socket ")) return self.serveSocket(wire, head, "hello");
            if (std.mem.startsWith(u8, head, "GET /socket-site ")) return self.serveSocket(wire, head, header(head, "Sec-Fetch-Site") orelse "none given");
            const answered = if (std.mem.startsWith(u8, head, "GET /read "))
                wire.answer("200 OK", "Content-Type: text/plain\r\nAccess-Control-Allow-Origin: *\r\nAccess-Control-Expose-Headers: X-One\r\nX-One: one\r\n", "read")
            else
                wire.answer("200 OK", "Content-Type: text/html\r\nSet-Cookie: seen=1\r\n", page);
            if (!answered) return;
        }
    }

    /// RFC 6455 4.2.2 and one text frame, `says` of fewer than 126 bytes; then
    /// what the client says, until it ends.
    fn serveSocket(self: *Proxy, wire: Wire, head: []const u8, says: []const u8) void {
        const key = header(head, "Sec-WebSocket-Key") orelse return;
        var hash = std.crypto.hash.Sha1.init(.{});
        hash.update(key);
        hash.update("258EAFA5-E914-47DA-95CA-C5AB0DC85B11");
        var digest: [20]u8 = undefined;
        hash.final(&digest);
        var encoded: [28]u8 = undefined;
        var buffer: [256]u8 = undefined;
        const reply = std.fmt.bufPrint(&buffer, "HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Accept: {s}\r\n\r\n\x81{c}{s}", .{ std.base64.standard.Encoder.encode(&encoded, &digest), @as(u8, @intCast(says.len)), says }) catch return;
        if (!wire.write(reply)) return;
        while (wire.read(&buffer, self.wake)) |_| {}
    }
};

/// A tab of a browser context whose proxy is `Proxy`, with a client's session.
pub const Tab = struct {
    fx: Fixture,
    proxy: *Proxy,
    session_buffer: [64]u8 = undefined,
    session: []const u8 = "",

    pub fn open(self: *Tab, allocator: std.mem.Allocator) !void {
        self.* = .{ .proxy = try Proxy.start(allocator), .fx = undefined };
        errdefer self.proxy.stop();
        self.fx = try Fixture.open(allocator, .{});
        errdefer self.fx.close();
        try self.openContext();
        // The sites' certificate is the server's own.
        try self.fx.ok("Security.setIgnoreCertificateErrors", "{\"ignore\":true}", self.session);
    }

    /// Go on in a new context's tab.
    pub fn openContext(self: *Tab) !void {
        var params: [160]u8 = undefined;
        const context = try self.fx.call("Target.createBrowserContext", try std.fmt.bufPrint(&params, "{{\"proxyServer\":\"http://127.0.0.1:{d}\"}}", .{self.proxy.listener.port}), "");
        defer context.deinit();
        const target = try self.fx.call("Target.createTarget", try std.fmt.bufPrint(&params, "{{\"url\":\"about:blank\",\"browserContextId\":\"{s}\"}}", .{cdp.stringAt(context.value, "result.browserContextId") orelse return error.NoContext}), "");
        defer target.deinit();
        const attached = try self.fx.call("Target.attachToTarget", try std.fmt.bufPrint(&params, "{{\"targetId\":\"{s}\",\"flatten\":true}}", .{cdp.stringAt(target.value, "result.targetId") orelse return error.NoTarget}), "");
        defer attached.deinit();
        const session = cdp.stringAt(attached.value, "result.sessionId") orelse return error.NoSession;
        @memcpy(self.session_buffer[0..session.len], session);
        self.session = self.session_buffer[0..session.len];
        try self.fx.ok("Page.enable", "{}", self.session);
        try self.fx.ok("Network.enable", "{}", self.session);
    }

    pub fn close(self: *Tab) void {
        self.fx.close();
        self.proxy.stop();
    }

    /// `url` in the tab, to its end: the error that Page.navigate answers with,
    /// "" for none. OWNED.
    pub fn navigate(self: *Tab, url: []const u8) ![]u8 {
        var params: [160]u8 = undefined;
        const answer = try self.fx.call("Page.navigate", try std.fmt.bufPrint(&params, "{{\"url\":\"{s}\"}}", .{url}), self.session);
        defer answer.deinit();
        const loaded = try self.fx.awaitEvent("Page.loadEventFired", self.session, null);
        loaded.deinit();
        return self.fx.allocator.dupe(u8, cdp.stringAt(answer.value, "result.errorText") orelse "");
    }

    pub fn expectNavigate(self: *Tab, url: []const u8, expected: []const u8) !void {
        errdefer std.debug.print("to {s}\n", .{url});
        const got = try self.navigate(url);
        defer self.fx.allocator.free(got);
        try testing.expectEqualStrings(expected, got);
    }

    /// `url` in the tab with a client that gives the proxy a password when it is
    /// asked for one, as Puppeteer's page.authenticate() does: `passwords` in
    /// their order, for the user "u". How often it was asked.
    pub fn navigateAnswering(self: *Tab, url: []const u8, passwords: []const []const u8) !usize {
        var params: [256]u8 = undefined;
        try self.fx.ok("Fetch.enable", "{\"handleAuthRequests\":true,\"patterns\":[{\"urlPattern\":\"*\"}]}", self.session);
        _ = try self.fx.sendOnly("Page.navigate", try std.fmt.bufPrint(&params, "{{\"url\":\"{s}\"}}", .{url}), self.session);
        var asked: usize = 0;
        while (true) {
            const event = try self.fx.awaitFirstOf(&.{ "Fetch.requestPaused", "Fetch.authRequired", "Page.loadEventFired" }, self.session, null);
            defer event.deinit();
            const method = cdp.stringAt(event.value, "method").?;
            if (std.mem.eql(u8, method, "Page.loadEventFired")) break;
            const id = cdp.stringAt(event.value, "params.requestId").?;
            if (std.mem.eql(u8, method, "Fetch.requestPaused")) {
                try self.fx.ok("Fetch.continueRequest", try std.fmt.bufPrint(&params, "{{\"requestId\":\"{s}\"}}", .{id}), self.session);
                continue;
            }
            try testing.expectEqualStrings("Proxy", cdp.stringAt(event.value, "params.authChallenge.source").?);
            try testing.expectEqualStrings("the proxy", cdp.stringAt(event.value, "params.authChallenge.realm").?);
            if (asked == passwords.len) return error.AskedAgain;
            try self.fx.ok("Fetch.continueWithAuth", try std.fmt.bufPrint(&params, "{{\"requestId\":\"{s}\",\"authChallengeResponse\":{{\"response\":\"ProvideCredentials\",\"username\":\"u\",\"password\":\"{s}\"}}}}", .{ id, passwords[asked] }), self.session);
            asked += 1;
        }
        try self.fx.ok("Fetch.disable", "{}", self.session);
        return asked;
    }

    /// `source` evaluated on the page, its promise awaited, is the string
    /// `expected`.
    pub fn expectEvaluate(self: *Tab, source: []const u8, expected: []const u8) !void {
        const params = try std.fmt.allocPrint(self.fx.allocator, "{f}", .{std.json.fmt(.{ .expression = source, .awaitPromise = true, .returnByValue = true }, .{})});
        defer self.fx.allocator.free(params);
        const answer = try self.fx.call("Runtime.evaluate", params, self.session);
        defer answer.deinit();
        try testing.expectEqualStrings(expected, cdp.stringAt(answer.value, "result.result.value") orelse return error.NoString);
    }
};
