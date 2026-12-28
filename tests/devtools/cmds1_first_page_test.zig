//! The first tools of an MCP client of `crane --mcp <url>` (GitHub #2067): the client is answered at once, and the page is still on its way. A tool
//! ran in the empty document that every tab begins with then; it waits for the page, as `navigate_page` does for the one that it goes to.

const std = @import("std");
const testing = std.testing;
const Harness = @import("mcp1_harness.zig").Harness;
const LoopbackListener = @import("loopback_listener").LoopbackListener;

/// A site whose `/first` and `/nothing` are answered when it is told to, or never.
const Site = struct {
    listener: LoopbackListener,
    thread: std.Thread = undefined,
    others: std.Thread = undefined,
    called: std.Io.Event = .unset,
    may_answer: std.Io.Event = .unset,
    answers: bool = true,
    /// Its connections' threads.
    active: std.atomic.Value(u32) = .init(0),

    fn start(self: *Site, answers: bool) !void {
        self.* = .{ .listener = try .open(.{}), .answers = answers };
        errdefer self.listener.close();
        self.thread = try .spawn(.{}, serve, .{self});
        self.others = try .spawn(.{}, release, .{self});
    }

    fn stop(self: *Site) void {
        self.called.set(testing.io);
        self.may_answer.set(testing.io);
        self.listener.stop();
        self.thread.join();
        self.others.join();
        self.listener.close();
        while (self.active.load(.acquire) != 0) std.Thread.yield() catch {};
    }

    /// The first page is answered behind a script that ran before it, or, where none does, after a moment: that the tool is there by then
    /// changes nothing in what it has to answer.
    fn release(self: *Site) void {
        self.called.waitTimeout(testing.io, .{ .duration = .{ .raw = .fromMilliseconds(300), .clock = .awake } }) catch {};
        if (self.answers) self.may_answer.set(testing.io);
    }

    fn serve(self: *Site) void {
        while (self.listener.accept()) |stream| {
            _ = self.active.fetchAdd(1, .acq_rel);
            const thread = std.Thread.spawn(.{}, answer, .{ self, stream }) catch {
                _ = self.active.fetchSub(1, .acq_rel);
                stream.close(testing.io);
                continue;
            };
            thread.detach();
        }
    }

    fn answer(self: *Site, stream: std.Io.net.Stream) void {
        defer _ = self.active.fetchSub(1, .acq_rel);
        defer stream.close(testing.io);
        self.answerTo(stream) catch {};
    }

    fn answerTo(self: *Site, stream: std.Io.net.Stream) !void {
        var input: [4096]u8 = undefined;
        var reader = stream.reader(testing.io, &input);
        while (std.mem.indexOf(u8, reader.interface.buffered(), "\r\n\r\n") == null) try reader.interface.fillMore();
        var words = std.mem.tokenizeScalar(u8, reader.interface.buffered(), ' ');
        _ = words.next();
        const path = words.next() orelse return;
        if (std.mem.eql(u8, path, "/called")) self.called.set(testing.io);
        const waits = std.mem.eql(u8, path, "/first") or std.mem.eql(u8, path, "/nothing");
        if (waits) self.may_answer.waitUncancelable(testing.io);
        var output: [512]u8 = undefined;
        var writer = stream.writer(testing.io, &output);
        const body = "<!doctype html><title>its title</title><p id=p>its text";
        if (std.mem.eql(u8, path, "/nothing")) {
            try writer.interface.writeAll("HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n");
        } else try writer.interface.print("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ body.len, body });
        try writer.interface.flush();
    }
};

const Client = struct {
    site: Site,
    h: Harness,
    here: []const u8,

    fn start(self: *Client, path: []const u8, answers: bool, server_first: bool) !void {
        try self.site.start(answers);
        errdefer self.site.stop();
        var buffer: [64]u8 = undefined;
        const url = try std.fmt.bufPrint(&buffer, "http://127.0.0.1:{d}{s}", .{ self.site.listener.port(), path });
        self.h = .{ .first = .{ .url = url, .goes = if (server_first) .behind_server else .before_server } };
        try self.h.start();
        self.h.first = null;
        self.here = try std.fmt.allocPrint(self.h.arena.allocator(), "http://127.0.0.1:{d}", .{self.site.listener.port()});
    }

    fn stop(self: *Client) void {
        self.h.stop();
        self.site.stop();
    }

    /// The first tool: a script that tells the site that it ran, and where it did.
    fn where(self: *Client, more: []const u8) ![]const u8 {
        const arena = self.h.arena.allocator();
        const said = try self.h.tool("evaluate_script", try std.fmt.allocPrint(arena, "{{\"pageId\":1{s},\"function\":\"() => {{ fetch('{s}/called', {{ mode: 'no-cors' }}); return location.href + ' ' + document.readyState; }}\"}}", .{ more, self.here }));
        return said.text;
    }

    /// `where` came by what the browser said, and not by a time that was up: no more of the tool's waits ran out than do on a page that is
    /// there (it looks for a moment whether its script goes elsewhere).
    fn expectNoLimit(self: *Client) !void {
        const session = self.h.mcp_server.session;
        const first = session.given_up_waits;
        session.given_up_waits = 0;
        _ = try self.where("");
        try testing.expectEqual(session.given_up_waits, first);
    }

    fn expectIn(self: *Client, text: []const u8, comptime format: []const u8, args: anytype) !void {
        errdefer std.debug.print("{s}\n", .{text});
        try testing.expect(std.mem.indexOf(u8, text, try std.fmt.allocPrint(self.h.arena.allocator(), format, args)) != null);
    }
};

test "a tool waits for the page of the command line, whether the server started before it or behind it" {
    for ([_]bool{ false, true }) |server_first| {
        errdefer std.debug.print("the server first: {}\n", .{server_first});
        var client: Client = undefined;
        try client.start("/first", true, server_first);
        defer client.stop();
        const said = try client.where("");
        try client.expectIn(said, "{s}/first complete", .{client.here});
        try client.expectNoLimit();
    }
}

test "a list of the pages names the page of the command line that is on its way" {
    for ([_]bool{ false, true }) |server_first| {
        errdefer std.debug.print("the server first: {}\n", .{server_first});
        var client: Client = undefined;
        try client.start("/first", true, server_first);
        defer client.stop();
        const said = try client.h.tool("list_pages", "{}");
        try client.expectIn(said.text, "{s}/first", .{client.here});
        try testing.expectEqual(0, client.h.mcp_server.session.given_up_waits);
    }
}

test "navigate_page waits for no page of the command line that never comes, and a tool says that it has not" {
    for ([_]bool{ false, true }) |server_first| {
        errdefer std.debug.print("the server first: {}\n", .{server_first});
        var client: Client = undefined;
        try client.start("/first", false, server_first);
        defer client.stop();
        const none = try client.where(",\"timeout\":50");
        try client.expectIn(none, "The page that the browser was started with has not come after 50 ms", .{});
        const session = client.h.mcp_server.session;
        session.given_up_waits = 0;
        const went = try client.h.tool("navigate_page", try std.fmt.allocPrint(client.h.arena.allocator(), "{{\"pageId\":1,\"url\":\"{s}/other\"}}", .{client.here}));
        try client.expectIn(went.text, "Successfully navigated to {s}/other.", .{client.here});
        try testing.expectEqual(0, session.given_up_waits);
        const said = try client.where("");
        try client.expectIn(said, "{s}/other complete", .{client.here});
    }
}

test "where the address of the command line gives no page, a tool has the empty one at once" {
    for ([_]bool{ false, true }) |server_first| {
        errdefer std.debug.print("the server first: {}\n", .{server_first});
        var client: Client = undefined;
        try client.start("/nothing", true, server_first);
        defer client.stop();
        const said = try client.where("");
        try client.expectIn(said, "about:blank complete", .{});
        try client.expectNoLimit();
    }
}
