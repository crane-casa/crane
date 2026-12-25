//! An https site through an HTTP proxy (GitHub #1288). The proxy's answer to
//! CONNECT is no response to the request (RFC 9110 9.3.6), but curl hands its
//! header block on as it does a response's, and Crane took the first block for
//! the response's: the first response on each connection had the proxy's
//! headers, or none. A page's Set-Cookie set no cookie, a CORS read of another
//! host failed, a proxy that refused was the site that refused, and the
//! password of a proxy that asks for one went to the site, which never got it.
//!
//! Chrome 160.0.8195.19, for each case below: a proxy that opens the tunnel is
//! not seen; one that asks for a password (407) is answered in the CONNECT that
//! follows, and with no answer the load fails with ERR_INVALID_AUTH_CREDENTIALS;
//! one that refuses, with ERR_TUNNEL_CONNECTION_FAILED. For an http: URL the
//! proxy's 407 is the response, and is shown.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const cdp = @import("cdp_client.zig");
const fixture = @import("f3_worker_fixture.zig");

const Fixture = fixture.Fixture;
const LeakChecked = fixture.LeakChecked;

/// The proxy, and the sites that it reaches: each connection a thread. What a
/// host is called says how the proxy answers for it.
const Proxy = struct {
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

    const password = "Proxy-Authorization: Basic dTpw";
    const page = "<!doctype html><title>of the site</title><link rel=icon href=data:,>";
    const own_page = "<!doctype html><title>of the proxy</title><link rel=icon href=data:,>";
    const own_fields = "Content-Type: text/html\r\nX-One: of the proxy\r\nSet-Cookie: of=the-proxy\r\n";

    fn start(allocator: std.mem.Allocator) !*Proxy {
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

    fn stop(self: *Proxy) void {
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
    fn asked(self: *Proxy, first: []const u8, field: []const u8) usize {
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
    fn expectKeptFromSites(self: *Proxy) !void {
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
            if (std.mem.startsWith(u8, head, "GET /socket ")) return self.serveSocket(wire, head);
            const answered = if (std.mem.startsWith(u8, head, "GET /read "))
                wire.answer("200 OK", "Content-Type: text/plain\r\nAccess-Control-Allow-Origin: *\r\nAccess-Control-Expose-Headers: X-One\r\nX-One: one\r\n", "read")
            else
                wire.answer("200 OK", "Content-Type: text/html\r\nSet-Cookie: seen=1\r\n", page);
            if (!answered) return;
        }
    }

    /// RFC 6455 4.2.2 and one text frame, "hello"; then what the client says,
    /// until it ends.
    fn serveSocket(self: *Proxy, wire: Wire, head: []const u8) void {
        var lines = std.mem.splitSequence(u8, head, "\r\n");
        const key = while (lines.next()) |line| {
            const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
            if (std.ascii.eqlIgnoreCase(line[0..colon], "Sec-WebSocket-Key")) break std.mem.trim(u8, line[colon + 1 ..], " \t");
        } else return;
        var hash = std.crypto.hash.Sha1.init(.{});
        hash.update(key);
        hash.update("258EAFA5-E914-47DA-95CA-C5AB0DC85B11");
        var digest: [20]u8 = undefined;
        hash.final(&digest);
        var encoded: [28]u8 = undefined;
        var buffer: [256]u8 = undefined;
        const reply = std.fmt.bufPrint(&buffer, "HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Accept: {s}\r\n\r\n\x81\x05hello", .{std.base64.standard.Encoder.encode(&encoded, &digest)}) catch return;
        if (!wire.write(reply)) return;
        while (wire.read(&buffer, self.wake)) |_| {}
    }
};

/// A tab of a browser context whose proxy is `Proxy`, with a client's session.
const Tab = struct {
    fx: Fixture,
    proxy: *Proxy,
    session_buffer: [64]u8 = undefined,
    session: []const u8 = "",

    fn open(self: *Tab, allocator: std.mem.Allocator) !void {
        self.* = .{ .proxy = try Proxy.start(allocator), .fx = undefined };
        errdefer self.proxy.stop();
        self.fx = try Fixture.open(allocator, .{});
        errdefer self.fx.close();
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
        // The sites' certificate is the server's own.
        try self.fx.ok("Security.setIgnoreCertificateErrors", "{\"ignore\":true}", self.session);
        try self.fx.ok("Page.enable", "{}", self.session);
        try self.fx.ok("Network.enable", "{}", self.session);
    }

    fn close(self: *Tab) void {
        self.fx.close();
        self.proxy.stop();
    }

    /// `url` in the tab, to its end: the error that Page.navigate answers with,
    /// "" for none. OWNED.
    fn navigate(self: *Tab, url: []const u8) ![]u8 {
        var params: [160]u8 = undefined;
        const answer = try self.fx.call("Page.navigate", try std.fmt.bufPrint(&params, "{{\"url\":\"{s}\"}}", .{url}), self.session);
        defer answer.deinit();
        const loaded = try self.fx.awaitEvent("Page.loadEventFired", self.session, null);
        loaded.deinit();
        return self.fx.allocator.dupe(u8, cdp.stringAt(answer.value, "result.errorText") orelse "");
    }

    fn expectNavigate(self: *Tab, url: []const u8, expected: []const u8) !void {
        errdefer std.debug.print("to {s}\n", .{url});
        const got = try self.navigate(url);
        defer self.fx.allocator.free(got);
        try testing.expectEqualStrings(expected, got);
    }

    /// `source` evaluated on the page, its promise awaited, is the string
    /// `expected`.
    fn expectEvaluate(self: *Tab, source: []const u8, expected: []const u8) !void {
        const params = try std.fmt.allocPrint(self.fx.allocator, "{f}", .{std.json.fmt(.{ .expression = source, .awaitPromise = true, .returnByValue = true }, .{})});
        defer self.fx.allocator.free(params);
        const answer = try self.fx.call("Runtime.evaluate", params, self.session);
        defer answer.deinit();
        try testing.expectEqualStrings(expected, cdp.stringAt(answer.value, "result.result.value") orelse return error.NoString);
    }
};

/// Ways for a page to reach other hosts.
const ways =
    \\const read = async (url) => { try { const r = await fetch(url); return [r.status, r.headers.get("x-one"), await r.text()].join(" "); } catch (e) { return String(e); } };
    \\const socket = (url) => new Promise((done) => { const s = new WebSocket(url); s.onmessage = (e) => { s.close(); done(e.data); }; s.onerror = () => done("no socket"); });
    \\
;

test "the first response of an https site through a proxy is the site's, whatever the proxy says as it opens the tunnel" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var tab: Tab = undefined;
    try tab.open(gpa.allocator());
    defer tab.close();

    try tab.expectNavigate("https://site.test/", "");
    try tab.expectEvaluate("[document.title, document.cookie].join()", "of the site,seen=1");
    // The first request of a connection each.
    try tab.expectEvaluate(ways ++ "read('https://silent.test/read')", "200 one read");
    try tab.expectEvaluate("read('https://named.test/read')", "200 one read");
    try tab.expectEvaluate("socket('wss://silent.test/socket')", "hello");
    try tab.expectEvaluate("socket('wss://named.test/socket')", "hello");
    try tab.expectNavigate("https://named.test/", "");
    try tab.expectEvaluate("[document.title, document.cookie].join()", "of the site,seen=1");
}

test "a proxy that refuses the tunnel is not the site: the load fails and nothing of its answer is kept" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var tab: Tab = undefined;
    try tab.open(gpa.allocator());
    defer tab.close();

    // One that asks for a password and gets none refuses as well.
    try tab.expectNavigate("https://asks.test/", "net::ERR_INVALID_AUTH_CREDENTIALS");
    try tab.expectNavigate("https://refuses.test/", "net::ERR_TUNNEL_CONNECTION_FAILED");
    for (tab.fx.client.?.queued.items) |text| {
        if (std.mem.indexOf(u8, text, "refuses.test") != null) try testing.expect(std.mem.indexOf(u8, text, "Network.responseReceived\"") == null);
    }
    try tab.expectNavigate("https://site.test/", "");
    try tab.expectEvaluate(ways ++ "read('https://refuses.test/read')", "TypeError: Failed to fetch");
    try tab.expectEvaluate("read('https://asks.test/read')", "TypeError: Failed to fetch");
    const kept = try tab.fx.call("Network.getCookies", "{\"urls\":[\"https://refuses.test/\",\"https://asks.test/\"]}", tab.session);
    defer kept.deinit();
    try testing.expectEqual(@as(usize, 0), cdp.at(kept.value, "result.cookies").?.array.items.len);
}

test "a proxy that asks for a password has it in the CONNECT that follows, and no site ever sees it" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var tab: Tab = undefined;
    try tab.open(gpa.allocator());
    defer tab.close();

    // As Puppeteer's page.authenticate() answers.
    try tab.fx.ok("Fetch.enable", "{\"handleAuthRequests\":true,\"patterns\":[{\"urlPattern\":\"*\"}]}", tab.session);
    _ = try tab.fx.sendOnly("Page.navigate", "{\"url\":\"https://asks.test/\"}", tab.session);
    var asked: usize = 0;
    while (true) {
        const event = try tab.fx.awaitFirstOf(&.{ "Fetch.requestPaused", "Fetch.authRequired", "Page.loadEventFired" }, tab.session, null);
        defer event.deinit();
        const method = cdp.stringAt(event.value, "method").?;
        var params: [256]u8 = undefined;
        if (std.mem.eql(u8, method, "Fetch.requestPaused")) {
            try tab.fx.ok("Fetch.continueRequest", try std.fmt.bufPrint(&params, "{{\"requestId\":\"{s}\"}}", .{cdp.stringAt(event.value, "params.requestId").?}), tab.session);
        } else if (std.mem.eql(u8, method, "Fetch.authRequired")) {
            try testing.expectEqualStrings("Proxy", cdp.stringAt(event.value, "params.authChallenge.source").?);
            try testing.expectEqualStrings("the proxy", cdp.stringAt(event.value, "params.authChallenge.realm").?);
            asked += 1;
            try testing.expect(asked < 3);
            try tab.fx.ok("Fetch.continueWithAuth", try std.fmt.bufPrint(&params, "{{\"requestId\":\"{s}\",\"authChallengeResponse\":{{\"response\":\"ProvideCredentials\",\"username\":\"u\",\"password\":\"p\"}}}}", .{cdp.stringAt(event.value, "params.requestId").?}), tab.session);
        } else break;
    }
    try testing.expectEqual(@as(usize, 1), asked);
    try tab.expectEvaluate("[document.title, document.cookie].join()", "of the site,seen=1");
    try testing.expectEqual(@as(usize, 1), tab.proxy.asked("CONNECT asks.test", Proxy.password));
    try tab.proxy.expectKeptFromSites();
}

test "the 407 of a proxy is the response for an http: URL" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var tab: Tab = undefined;
    try tab.open(gpa.allocator());
    defer tab.close();

    try tab.expectNavigate("http://asks.test/", "");
    try tab.expectEvaluate("document.title", "of the proxy");
    try tab.expectNavigate("http://site.test/", "");
    try tab.expectEvaluate("[document.title, document.cookie].join()", "of the site,seen=1");
}
