//! What cmds1_first_page_test.zig and cmds1_between_clients_test.zig start their MCP server with: a browser whose command line names a page of
//! a site that takes its time (GitHub #2067).

const std = @import("std");
const testing = std.testing;
const Harness = @import("mcp1_harness.zig").Harness;
const LoopbackListener = @import("loopback_listener").LoopbackListener;

/// A site whose `/first` and `/nothing` are answered when it is told to, or never.
pub const Site = struct {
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

pub const Client = struct {
    site: Site,
    h: Harness,
    here: []const u8,

    pub fn start(self: *Client, path: []const u8, answers: bool, server_first: bool) !void {
        try self.site.start(answers);
        errdefer self.site.stop();
        var buffer: [64]u8 = undefined;
        const url = try std.fmt.bufPrint(&buffer, "http://127.0.0.1:{d}{s}", .{ self.site.listener.port(), path });
        self.h = .{ .first = .{ .url = url, .goes = if (server_first) .behind_server else .before_server } };
        try self.h.start();
        self.h.first = null;
        self.here = try std.fmt.allocPrint(self.h.arena.allocator(), "http://127.0.0.1:{d}", .{self.site.listener.port()});
    }

    pub fn stop(self: *Client) void {
        self.h.stop();
        self.site.stop();
    }

    /// The first tool: a script that tells the site that it ran, and where it did.
    pub fn where(self: *Client, more: []const u8) ![]const u8 {
        const arena = self.h.arena.allocator();
        const said = try self.h.tool("evaluate_script", try std.fmt.allocPrint(arena, "{{\"pageId\":1{s},\"function\":\"() => {{ fetch('{s}/called', {{ mode: 'no-cors' }}); return location.href + ' ' + document.readyState; }}\"}}", .{ more, self.here }));
        return said.text;
    }

    /// `where` came by what the browser said, and not by a time that was up: no more of the tool's waits ran out than do on a page that is
    /// there (it looks for a moment whether its script goes elsewhere).
    pub fn expectNoLimit(self: *Client) !void {
        const session = self.h.mcp_server.session;
        const first = session.given_up_waits;
        session.given_up_waits = 0;
        _ = try self.where("");
        try testing.expectEqual(session.given_up_waits, first);
    }

    pub fn expectIn(self: *Client, text: []const u8, comptime format: []const u8, args: anytype) !void {
        errdefer std.debug.print("{s}\n", .{text});
        try testing.expect(std.mem.indexOf(u8, text, try std.fmt.allocPrint(self.h.arena.allocator(), format, args)) != null);
    }
};
