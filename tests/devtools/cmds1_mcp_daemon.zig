//! A browser as `crane` starts it (GitHub #1509): its MCP port is on, it opens a page by itself, and MCP clients come to the port and go, or
//! never come. What the browser's pages do meanwhile is asked of the site that they load from, and which of them a DevTools client is
//! attached to of the browser's own list of targets.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const devtools = @import("devtools");
const give_up = @import("give_up");
const events = @import("page_events.zig");
const TestClock = @import("mcp_test_clock.zig").TestClock;
const mcp = devtools.mcp;

const LeakChecked = @import("root").poisoning.DebugAllocator(.{ .thread_safe = true });

pub const Daemon = struct {
    gpa: LeakChecked = .init,
    /// What the server's idle time is measured on.
    clock: TestClock = .{},
    arena: std.heap.ArenaAllocator = undefined,
    site: *events.Site = undefined,
    host: *browser_mod.BrowserHost = undefined,
    server: *devtools.Server = undefined,
    http: *mcp.http.HttpServer = undefined,
    /// A DevTools client that asks for the targets, and attaches to none.
    looker: mcp.client.Client = undefined,
    /// The browser's own first tab.
    tab: u64 = 0,
    origin: []const u8 = "",

    pub fn start(self: *Daemon, pages: []const events.Page, options: mcp.server.Options) !void {
        const allocator = self.gpa.allocator();
        self.arena = .init(allocator);
        errdefer self.arena.deinit();
        self.site = try events.Site.start(allocator, pages);
        errdefer self.site.stop();
        self.origin = try self.format("http://127.0.0.1:{d}", .{self.site.listener.port()});
        self.host = try browser_mod.BrowserHost.start(allocator, .{});
        errdefer self.host.stop();
        self.tab = (try self.host.listTabs(self.arena.allocator()))[0].id;
        self.server = try devtools.Server.start(allocator, .{ .default_host = self.host });
        errdefer self.server.stop();
        self.looker = .{ .allocator = allocator, .link = try self.server.openLocal() };
        errdefer self.looker.link.close();
        self.http = try mcp.http.HttpServer.start(allocator, self.server, .{ .mcp = options, .clock = self.clock.tickClock(), .max_requests_per_token = 0, .reap_interval_ms = 5 });
    }

    pub fn stop(self: *Daemon) void {
        self.site.letGo();
        self.http.stop();
        self.looker.link.close();
        self.server.stop();
        self.host.stop();
        self.site.stop();
        self.arena.deinit();
        testing.expect(self.gpa.deinit() == .ok) catch @panic("leak");
    }

    pub fn format(self: *Daemon, comptime text: []const u8, args: anytype) ![]const u8 {
        return std.fmt.allocPrint(self.arena.allocator(), text, args);
    }

    /// The browser's own tab goes to `path`, as it does for an address on the command line.
    pub fn open(self: *Daemon, path: []const u8) !void {
        const url = try self.format("{s}{s}", .{ self.origin, path });
        const allocator = self.gpa.allocator();
        allocator.free(try self.host.navigate(allocator, self.tab, url, .{ .wait = .complete, .timeout_ms = give_up.hostCall(give_up.default_ms) }));
    }

    /// Whether a DevTools client is attached to the page at `path`, once there is one.
    pub fn attached(self: *Daemon, path: []const u8) !bool {
        const waiting: give_up.Deadline = .default();
        while (true) {
            if (try self.look(path)) |is| return is;
            try waiting.check(path);
        }
    }

    fn look(self: *Daemon, path: []const u8) !?bool {
        var answer = try self.looker.call("Target.getTargets", "{}", "", give_up.default_ms);
        defer answer.deinit();
        for (answer.result().?.object.get("targetInfos").?.array.items) |info| {
            if (!std.mem.eql(u8, info.object.get("type").?.string, "page") or !std.mem.endsWith(u8, info.object.get("url").?.string, path)) continue;
            return info.object.get("attached").?.bool;
        }
        return null;
    }

    /// How many pages the browser has, one that waits to begin among them.
    pub fn pageCount(self: *Daemon) !usize {
        var answer = try self.looker.call("Target.getTargets", "{}", "", give_up.default_ms);
        defer answer.deinit();
        var count: usize = 0;
        for (answer.result().?.object.get("targetInfos").?.array.items) |info| {
            if (std.mem.eql(u8, info.object.get("type").?.string, "page")) count += 1;
        }
        return count;
    }

    /// Until nobody is attached to the page at `path` any more.
    pub fn untilLeft(self: *Daemon, path: []const u8) !void {
        const waiting: give_up.Deadline = .default();
        while (try self.attached(path)) try waiting.check("the MCP server to let go of the page");
    }

    /// Until nothing that the pages have said waits for the MCP server.
    pub fn untilRead(self: *Daemon) !void {
        const waiting: give_up.Deadline = .default();
        while (self.http.mcp_server.link.queued() != 0) {
            try waiting.check("the MCP server to read what the pages said");
            std.Io.sleep(testing.io, .fromMilliseconds(1), .awake) catch {};
        }
    }

    pub fn asked(self: *Daemon, path: []const u8) !void {
        if (!self.site.awaitAsked(path)) return error.NeverAsked;
    }
};

/// A client at the port: with a session of its own (2025-11-25), or without (2026-07-28).
pub const Client = struct {
    daemon: *Daemon,
    session: []const u8 = "",
    modern: bool = false,
    next_id: u32 = 1,

    /// One comes, and says who it is.
    pub fn come(daemon: *Daemon) !Client {
        var self: Client = .{ .daemon = daemon };
        const said = try self.post(try self.message("initialize", "{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{},\"clientInfo\":{\"name\":\"test\",\"version\":\"1\"}}"));
        self.session = said.session;
        try testing.expect(self.session.len != 0);
        return self;
    }

    /// It ends its session.
    pub fn leave(self: *Client) !void {
        const said = try self.exchange(try self.daemon.format("DELETE /mcp HTTP/1.1\r\n{s}\r\n", .{try self.head()}));
        try testing.expectEqualStrings("200", said.status);
        self.session = "";
    }

    /// The text of `tool`'s answer.
    pub fn run(self: *Client, tool: []const u8, arguments: []const u8) ![]const u8 {
        const said = try self.post(try self.message("tools/call", try self.daemon.format("{{\"name\":\"{s}\",\"arguments\":{s}}}", .{ tool, arguments })));
        const answer = try std.json.parseFromSliceLeaky(std.json.Value, self.daemon.arena.allocator(), said.body, .{});
        const result = answer.object.get("result") orelse {
            std.debug.print("{s}: {s}\n", .{ tool, said.body });
            return error.NoResult;
        };
        return result.object.get("content").?.array.items[0].object.get("text").?.string;
    }

    /// `tool`'s answer has `words` in it.
    pub fn expect(self: *Client, words: []const u8, tool: []const u8, arguments: []const u8) !void {
        const text = try self.run(tool, arguments);
        if (std.mem.indexOf(u8, text, words) != null) return;
        std.debug.print("{s} says nothing of \"{s}\": {s}\n", .{ tool, words, text[0..@min(text.len, 2000)] });
        return error.NotSaid;
    }

    fn message(self: *Client, method: []const u8, params: []const u8) ![]const u8 {
        const id = self.next_id;
        self.next_id += 1;
        const all = if (self.modern) try self.daemon.format("{{\"_meta\":{{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\",\"io.modelcontextprotocol/clientCapabilities\":{{}}}},{s}", .{params[1..]}) else params;
        return self.daemon.format("{{\"jsonrpc\":\"2.0\",\"id\":{d},\"method\":\"{s}\",\"params\":{s}}}", .{ id, method, all });
    }

    fn head(self: *Client) ![]const u8 {
        const http = self.daemon.http;
        const session = if (self.modern) "MCP-Protocol-Version: 2026-07-28\r\n" else if (self.session.len == 0) "" else try self.daemon.format("Mcp-Session-Id: {s}\r\n", .{self.session});
        return self.daemon.format("Host: 127.0.0.1:{d}\r\nAuthorization: Bearer {s}\r\nAccept: application/json\r\n{s}Connection: close\r\n", .{ http.boundPort(), http.bearerToken(), session });
    }

    const Said = struct { status: []const u8, session: []const u8, body: []const u8 };

    fn post(self: *Client, text: []const u8) !Said {
        const said = try self.exchange(try self.daemon.format("POST /mcp HTTP/1.1\r\n{s}Content-Type: application/json\r\nContent-Length: {d}\r\n\r\n{s}", .{ try self.head(), text.len, text }));
        testing.expectEqualStrings("200", said.status) catch |err| {
            std.debug.print("{s}\n", .{said.body});
            return err;
        };
        return said;
    }

    /// A request, on a connection of its own, and its answer.
    fn exchange(self: *Client, request: []const u8) !Said {
        const connection = std.c.socket(std.c.AF.INET, std.c.SOCK.STREAM, 0);
        if (connection < 0) return error.SocketFailed;
        defer _ = std.c.close(connection);
        var address: std.c.sockaddr.in = .{ .port = std.mem.nativeToBig(u16, self.daemon.http.boundPort()), .addr = std.mem.nativeToBig(u32, 0x7f000001) };
        if (std.c.connect(connection, @ptrCast(&address), @sizeOf(std.c.sockaddr.in)) != 0) return error.ConnectFailed;
        var rest = request;
        while (rest.len > 0) {
            const n = std.c.write(connection, rest.ptr, rest.len);
            if (n <= 0) return error.WriteFailed;
            rest = rest[@intCast(n)..];
        }
        var all: std.ArrayList(u8) = .empty;
        const waiting: give_up.Deadline = .default();
        while (true) {
            var fds = [_]std.c.pollfd{.{ .fd = connection, .events = std.c.POLL.IN, .revents = 0 }};
            if (std.c.poll(&fds, 1, 20) <= 0) {
                try waiting.check("the MCP server's answer");
                continue;
            }
            var chunk: [16384]u8 = undefined;
            const n = std.c.recv(connection, &chunk, chunk.len, 0);
            if (n <= 0) break;
            try all.appendSlice(self.daemon.arena.allocator(), chunk[0..@intCast(n)]);
        }
        const end = std.mem.indexOf(u8, all.items, "\r\n\r\n") orelse return error.NoAnswer;
        const top = all.items[0..end];
        var session: []const u8 = "";
        var lines = std.mem.splitSequence(u8, top, "\r\n");
        while (lines.next()) |line| if (std.ascii.startsWithIgnoreCase(line, "mcp-session-id:")) {
            session = std.mem.trim(u8, line["mcp-session-id:".len..], " ");
        };
        return .{ .status = top[9..12], .session = session, .body = all.items[end + 4 ..] };
    }
};
