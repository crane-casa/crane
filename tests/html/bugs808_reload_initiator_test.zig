//! What the request of a reload says of who asked for it (GitHub #304,
//! [ruling bugs808-6]): the document that reloads itself is the initiator -
//! its Sec-Fetch-Site, its Strict cookies and its Referer - whatever site the
//! page was first reached from. It was `none`, a user's own navigation's.
const std = @import("std");
const browser_mod = @import("browser");
const helpers = @import("edges_node_holders_helpers.zig");
const loop_settle = @import("loop_settle.zig");
const LoopbackListener = @import("loopback_listener").LoopbackListener;
const testing = std.testing;

/// Every host's server, as the Browser's proxy: a line for each request of /page.html, whose response sets a Strict cookie.
const Site = struct {
    listener: LoopbackListener,
    thread: std.Thread = undefined,
    lock: std.Io.Mutex = .init,
    lines: std.ArrayList(u8) = .empty,

    fn start() !*Site {
        const self = try testing.allocator.create(Site);
        errdefer testing.allocator.destroy(self);
        self.* = .{ .listener = try LoopbackListener.open(.{}) };
        errdefer self.listener.close();
        self.thread = try std.Thread.spawn(.{}, serve, .{self});
        return self;
    }

    fn stop(self: *Site) void {
        self.listener.stop();
        self.thread.join();
        self.listener.close();
        self.lines.deinit(testing.allocator);
        testing.allocator.destroy(self);
    }

    fn serve(self: *Site) void {
        while (self.listener.accept()) |stream| {
            defer stream.close(testing.io);
            self.answer(stream) catch {};
        }
    }

    fn answer(self: *Site, stream: std.Io.net.Stream) !void {
        var input: [16384]u8 = undefined;
        var reader = stream.reader(testing.io, &input);
        const end = while (true) {
            if (std.mem.indexOf(u8, reader.interface.buffered(), "\r\n\r\n")) |at| break at + 4;
            try reader.interface.fillMore();
        };
        const length = std.fmt.parseInt(usize, header(reader.interface.buffered()[0..end], "content-length") orelse "0", 10) catch 0;
        while (reader.interface.buffered().len < end + length) try reader.interface.fillMore();
        const head = reader.interface.buffered()[0..end];
        const page = std.mem.indexOf(u8, head[0..std.mem.indexOf(u8, head, "\r\n").?], "/page.html") != null;
        if (page) {
            std.Io.Threaded.mutexLockUncancelable(&self.lock);
            defer std.Io.Threaded.mutexUnlock(&self.lock);
            try self.lines.print(testing.allocator, "{s} site={s} cookie={s} referer={s} body={s}\n", .{
                head[0..std.mem.indexOfScalar(u8, head, ' ').?],
                header(head, "sec-fetch-site") orelse "-",
                header(head, "cookie") orelse "-",
                header(head, "referer") orelse "-",
                reader.interface.buffered()[end..][0..length],
            });
        }
        var output: [512]u8 = undefined;
        var writer = stream.writer(testing.io, &output);
        const body = "<!doctype html><script>onmessage = () => location.reload()</script><body>a page</body>";
        try writer.interface.print("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nCache-Control: no-store\r\n{s}Content-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ if (page) "Set-Cookie: strict=1; SameSite=Strict\r\n" else "", body.len, body });
        try writer.interface.flush();
    }

    fn header(head: []const u8, name: []const u8) ?[]const u8 {
        var lines = std.mem.splitSequence(u8, head, "\r\n");
        while (lines.next()) |line| {
            const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
            if (std.ascii.eqlIgnoreCase(line[0..colon], name)) return std.mem.trim(u8, line[colon + 1 ..], " ");
        }
        return null;
    }

    /// The requests since the last call are `expected`.
    fn expect(self: *Site, expected: []const u8) !void {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        try testing.expectEqualStrings(expected, self.lines.items);
        self.lines.clearRetainingCapacity();
    }
};

const Fixture = struct {
    site: *Site,
    browser: *browser_mod.Browser,
    proxy_buf: [64]u8 = undefined,

    /// A page of http://first.localhost: a host of another site than http://second.localhost's, and each potentially
    /// trustworthy, so that its requests have the Sec-Fetch headers.
    fn start(self: *Fixture) !void {
        self.site = try Site.start();
        errdefer self.site.stop();
        const proxy = try std.fmt.bufPrint(&self.proxy_buf, "http://127.0.0.1:{d}", .{self.site.listener.port()});
        self.browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = proxy, .no_proxy = "" } } });
        errdefer self.browser.deinit();
        try self.browser.navigate("http://first.localhost/start.html", .window);
    }

    fn stop(self: *Fixture) void {
        self.browser.deinit();
        self.site.stop();
    }

    /// Run `source` in the page and all that follows from it.
    fn run(self: *Fixture, source: []const u8) !void {
        const page = self.browser.current_context orelse return error.NoPage;
        try page.runScript(source);
        try loop_settle.settle(self.browser);
    }
};

const own = "GET site=same-origin cookie=strict=1 referer=http://second.localhost/page.html body=\n";

fn ownReloads() !void {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();
    try fixture.run("location.href = 'http://second.localhost/page.html'");
    try fixture.site.expect("GET site=cross-site cookie=- referer=http://first.localhost/ body=\n");
    for ([_][]const u8{ "location.reload()", "history.go(0)", "navigation.reload()" }) |reload| {
        try fixture.run(reload);
        fixture.site.expect(own) catch |err| {
            std.debug.print("after {s}\n", .{reload});
            return err;
        };
    }
    // The user's reload button: nobody's request but the user's.
    try fixture.browser.reloadTraversable(fixture.browser.hostTraversableId() orelse return error.NoTraversable);
    try loop_settle.settle(fixture.browser);
    try fixture.site.expect("GET site=none cookie=strict=1 referer=- body=\n");
}

test "a page that reloads itself is its request's initiator, whatever site it was reached from" {
    try helpers.onFreshThread(ownReloads);
}

fn postedPage() !void {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();
    try fixture.run(
        \\const form = document.createElement('form');
        \\form.method = 'post';
        \\form.action = 'http://second.localhost/page.html';
        \\form.append(Object.assign(document.createElement('input'), { name: 'x', value: '1' }));
        \\document.body.append(form);
        \\form.submit();
    );
    try fixture.site.expect("POST site=cross-site cookie=- referer=http://first.localhost/ body=x=1\n");
    // Never the POST again as the page's own: with its Strict cookies it would be a request the first site forged.
    try fixture.run("location.reload()");
    try fixture.site.expect(own);
}

test "a page reached by a cross-site POST reloads itself with a GET, not with that POST and its own cookies" {
    try helpers.onFreshThread(postedPage);
}

fn frameOfAnotherSite() !void {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();
    // Its own Strict cookie, from a visit of its own.
    try fixture.run("location.href = 'http://second.localhost/page.html'");
    try fixture.run("location.href = 'http://first.localhost/start.html'");
    try fixture.site.expect("GET site=cross-site cookie=- referer=http://first.localhost/ body=\n");
    try fixture.run("document.body.append(Object.assign(document.createElement('iframe'), { src: 'http://second.localhost/page.html' }))");
    try fixture.site.expect("GET site=cross-site cookie=- referer=http://first.localhost/ body=\n");
    // Reloaded by itself: the page above it keeps its cookies back.
    try fixture.run("frames[0].postMessage('reload', '*')");
    try fixture.site.expect("GET site=same-origin cookie=- referer=http://second.localhost/page.html body=\n");
}

test "a frame of another site sends no Strict cookie, reloaded or not" {
    try helpers.onFreshThread(frameOfAnotherSite);
}
