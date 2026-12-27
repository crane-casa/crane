//! A page's links that name a site (HTML 4.6.8.18 "preconnect", 4.6.8.5 "dns-prefetch"): the connection is made while the page is read, and carries its first
//! request there. What the network does with one: tests/fetch/sites2_early_connection_test.zig.
//!
//! The connections and the requests that a server of the page's own machine has had are counted, never timed.

const std = @import("std");
const testing = std.testing;
const io = std.testing.io;
const give_up = @import("give_up");
const Browser = @import("browser").Browser;
const LoopbackListener = @import("loopback_listener").LoopbackListener;

/// Keeps its connections, and answers every request with the empty style sheet it may be for.
const Site = struct {
    listener: LoopbackListener,
    thread: std.Thread,
    connections: std.atomic.Value(u32) = .init(0),
    requests: std.atomic.Value(u32) = .init(0),
    serving: std.atomic.Value(u32) = .init(0),

    fn start(self: *Site) !void {
        self.* = .{ .listener = try LoopbackListener.open(.{}), .thread = undefined };
        errdefer self.listener.close();
        self.thread = try std.Thread.spawn(.{}, run, .{self});
    }

    /// The Browser has closed its connections before this.
    fn stop(self: *Site) void {
        self.listener.stop();
        self.thread.join();
        self.listener.close();
        while (self.serving.load(.acquire) != 0) std.Thread.yield() catch {};
    }

    fn run(self: *Site) void {
        while (self.listener.accept()) |stream| {
            _ = self.serving.fetchAdd(1, .acq_rel);
            _ = self.connections.fetchAdd(1, .acq_rel);
            const thread = std.Thread.spawn(.{}, serve, .{ self, stream }) catch @panic("no thread");
            thread.detach();
        }
    }

    fn serve(self: *Site, stream: std.Io.net.Stream) void {
        defer _ = self.serving.fetchSub(1, .acq_rel);
        defer stream.close(io);
        var input: [4096]u8 = undefined;
        var reader = stream.reader(io, &input);
        var output: [256]u8 = undefined;
        var writer = stream.writer(io, &output);
        while (true) {
            const end = while (true) {
                if (std.mem.indexOf(u8, reader.interface.buffered(), "\r\n\r\n")) |at| break at;
                reader.interface.fillMore() catch return;
            };
            reader.interface.toss(end + 4);
            _ = self.requests.fetchAdd(1, .acq_rel);
            writer.interface.writeAll("HTTP/1.1 200 OK\r\nContent-Type: text/css\r\nAccess-Control-Allow-Origin: *\r\nContent-Length: 0\r\n\r\n") catch return;
            writer.interface.flush() catch return;
        }
    }

    const Had = struct { connections: u32, requests: u32 };

    fn had(self: *const Site) Had {
        return .{ .connections = self.connections.load(.acquire), .requests = self.requests.load(.acquire) };
    }
};

fn pageWith(markup: []const u8) !*Browser {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    errdefer browser.deinit();
    try load(browser, "http://page.sites2.test/", markup);
    return browser;
}

fn load(browser: *Browser, url: []const u8, markup: []const u8) !void {
    try browser.navigateWithOptions(url, .window, .{ .skip_load = true });
    try (browser.current_context orelse return error.NoPage).loadHTML(markup, .{ .base_url = url });
}

/// The page asks for a style sheet of `site`.
fn askFor(browser: *Browser, site: *const Site, cross: bool) !void {
    var buffer: [512]u8 = undefined;
    const page = browser.current_context orelse return error.NoPage;
    try page.runScript(try std.fmt.bufPrint(&buffer, "{{ const sheet = document.createElement('link'); sheet.rel = 'stylesheet'; sheet.href = 'http://127.0.0.1:{d}/a.css'; if ({}) sheet.crossOrigin = ''; document.head.append(sheet); }}", .{ site.listener.port(), cross }));
}

fn until(browser: *Browser, site: *const Site, wanted: Site.Had) !void {
    const waiting: give_up.Deadline = .default();
    while (!std.meta.eql(site.had(), wanted)) {
        if (!waiting.on("what the site has had")) return testing.expectEqual(wanted, site.had());
        _ = try browser.runEventLoopBlocking(5);
    }
}

test "a link to preconnect makes the connection, and the page's first request there goes out on it" {
    var site: Site = undefined;
    try site.start();
    defer site.stop();
    // In a list with another type, in capitals; with crossorigin the connection is one without credentials, as the requests that say the same.
    for ([_][]const u8{ "", " crossorigin" }) |cross| {
        errdefer std.debug.print("with \"{s}\"\n", .{cross});
        const before = site.had();
        var buffer: [512]u8 = undefined;
        const browser = try pageWith(try std.fmt.bufPrint(&buffer, "<!doctype html><link rel=icon href=data:,><link rel='dns-prefetch PreConnect' href='http://127.0.0.1:{d}/not-asked-for'{s}>", .{ site.listener.port(), cross }));
        defer browser.deinit();
        try until(browser, &site, .{ .connections = before.connections + 1, .requests = before.requests });
        try askFor(browser, &site, cross.len != 0);
        try until(browser, &site, .{ .connections = before.connections + 1, .requests = before.requests + 1 });
    }
}

test "the connection is not one for a request with the other credentials mode, nor for a page of another site" {
    var site: Site = undefined;
    try site.start();
    defer site.stop();
    for ([_]bool{ false, true }) |cross| {
        errdefer std.debug.print("crossorigin: {}\n", .{cross});
        const before = site.had();
        var buffer: [512]u8 = undefined;
        const markup = try std.fmt.bufPrint(&buffer, "<!doctype html><link rel=icon href=data:,><link rel=preconnect href='http://127.0.0.1:{d}/'{s}>", .{ site.listener.port(), if (cross) " crossorigin" else "" });
        const browser = try pageWith(markup);
        defer browser.deinit();
        try until(browser, &site, .{ .connections = before.connections + 1, .requests = before.requests });
        try askFor(browser, &site, !cross);
        try until(browser, &site, .{ .connections = before.connections + 2, .requests = before.requests + 1 });
        // The other site's page has neither: it makes one ahead, as the first did, and its request goes out on that.
        try load(browser, "http://other-page.test/", markup);
        try until(browser, &site, .{ .connections = before.connections + 3, .requests = before.requests + 1 });
        try askFor(browser, &site, cross);
        try until(browser, &site, .{ .connections = before.connections + 3, .requests = before.requests + 2 });
    }
}

test "a link that comes later, or whose address or type changes, is followed then; one in no document, or for another scheme, is not" {
    var sites: [3]Site = undefined;
    for (&sites, 0..) |*site, i| {
        errdefer for (sites[0..i]) |*started| started.stop();
        try site.start();
    }
    defer for (&sites) |*site| site.stop();
    const browser = try pageWith("<!doctype html><link rel=icon href=data:,>");
    defer browser.deinit();
    const page = browser.current_context orelse return error.NoPage;
    var buffer: [512]u8 = undefined;
    try page.runScript(try std.fmt.bufPrint(&buffer, "globalThis.at = (which) => `http://127.0.0.1:${{[{d}, {d}, {d}][which]}}/`; globalThis.hint = document.createElement('link'); hint.rel = 'preconnect'; hint.href = at(0);", .{ sites[0].listener.port(), sites[1].listener.port(), sites[2].listener.port() }));
    try page.runScript("new DOMParser().parseFromString(`<link rel=preconnect href='${at(0)}'>`, 'text/html'); hint.href = at(0).replace('http', 'ftp'); document.head.append(hint);");
    try page.runScript("hint.href = at(1);");
    try until(browser, &sites[1], .{ .connections = 1, .requests = 0 });
    try page.runScript("hint.rel = 'author'; hint.href = at(0); hint.href = at(2); hint.rel = 'author preconnect';");
    try until(browser, &sites[2], .{ .connections = 1, .requests = 0 });
    // (All that would have come before.)
    try testing.expectEqual(Site.Had{ .connections = 0, .requests = 0 }, sites[0].had());
    const supported = try page.evaluateScriptToString("['preconnect', 'dns-prefetch', 'author'].map((type) => hint.relList.supports(type)).join()", testing.allocator);
    defer testing.allocator.free(supported);
    try testing.expectEqualStrings("true,true,false", supported);
}

test "a page's policy that allows a site nowhere keeps the connection from being made" {
    var refused: Site = undefined;
    try refused.start();
    defer refused.stop();
    var allowed: Site = undefined;
    try allowed.start();
    defer allowed.stop();
    var buffer: [512]u8 = undefined;
    const browser = try pageWith(try std.fmt.bufPrint(&buffer, "<!doctype html><link rel=icon href=data:,><meta http-equiv=Content-Security-Policy content=\"default-src 'self'; font-src http://localhost:{d}/fonts/\"><link rel=preconnect href='http://localhost:{d}/'><link rel=preconnect href='http://localhost:{d}/'>", .{ allowed.listener.port(), refused.listener.port(), allowed.listener.port() }));
    defer browser.deinit();
    // (The one that is refused comes first. A source with an address for its host allows nothing: CSP 6.7.2.10.)
    try until(browser, &allowed, .{ .connections = 1, .requests = 0 });
    try testing.expectEqual(Site.Had{ .connections = 0, .requests = 0 }, refused.had());
}
