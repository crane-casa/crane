//! A browser with Crane's MCP server, and a client that speaks to it over one of its own transports (GitHub #1494): stdio over two pipes,
//! as `crane --mcp` serves it, or HTTP, each request on a connection of its own. A request can be sent and its answer be read later, so
//! that one test runs over both while a call waits.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const browser_mod = @import("browser");
const devtools = @import("devtools");
const give_up = @import("give_up");
const Stdio = devtools.mcp.server.Stdio;
const HttpServer = devtools.mcp.http.HttpServer;
pub const TestClock = @import("mcp_test_clock.zig").TestClock;

const LeakChecked = @import("root").poisoning.DebugAllocator(.{ .thread_safe = true });

pub const Transport = enum { stdio, http };

/// A request that was sent: its answer is read by `Rig.answer`.
pub const Sent = struct { id: u32, connection: std.c.fd_t = -1, message: []const u8 };

pub const Rig = struct {
    transport: Transport,
    /// What the client says it can take over HTTP.
    accept: []const u8 = "application/json, text/event-stream",
    /// The client speaks 2026-07-28: no session, and its version in each request.
    modern: bool = false,
    clock: TestClock = .{},
    gpa: LeakChecked = .init,
    arena: std.heap.ArenaAllocator = undefined,
    host: *browser_mod.BrowserHost = undefined,
    server: *devtools.Server = undefined,
    next_id: u32 = 1,
    http: ?*HttpServer = null,
    session_id: []const u8 = "",
    stdio: ?*Stdio = null,
    serving: ?std.Thread = null,
    served: anyerror!void = {},
    serving_ended: std.atomic.Value(bool) = .init(false),
    to_server: [2]c_int = .{ -1, -1 },
    to_client: [2]c_int = .{ -1, -1 },
    /// The stream on which the server tells an HTTP client of itself, and what of it has not been read.
    stream: std.c.fd_t = -1,
    heard: std.ArrayList(u8) = .empty,
    /// What has come over stdio, and the whole lines of it that nobody has asked for.
    unread: std.ArrayList(u8) = .empty,
    lines: std.ArrayList([]const u8) = .empty,

    pub fn start(self: *Rig) !void {
        const allocator = self.gpa.allocator();
        self.arena = .init(allocator);
        self.host = try browser_mod.BrowserHost.start(allocator, .{});
        self.server = try devtools.Server.start(allocator, .{ .default_host = self.host });
        switch (self.transport) {
            .stdio => {
                if (std.c.pipe(&self.to_server) != 0 or std.c.pipe(&self.to_client) != 0) return error.PipeFailed;
                self.stdio = try Stdio.start(allocator, .{ .read = .{ .handle = self.to_server[0] }, .write = .{ .handle = self.to_client[1] } });
                self.serving = try std.Thread.spawn(.{}, serve, .{self});
            },
            .http => self.http = try HttpServer.start(allocator, self.server, .{ .clock = self.clock.tickClock(), .max_requests_per_token = 0 }),
        }
        if (self.modern) return;
        const first = try self.call("initialize", "{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{},\"clientInfo\":{\"name\":\"test\",\"version\":\"1\"}}");
        if (first != .object) return error.NotInitialized;
    }

    fn serve(self: *Rig) void {
        self.served = devtools.mcp.server.serveStdio(self.gpa.allocator(), self.server, self.stdio.?, .{ .clock = self.clock.tickClock() });
        // The process would end: its client reads the end of what it says.
        _ = std.c.close(self.to_client[1]);
        self.serving_ended.store(true, .release);
    }

    pub fn stop(self: *Rig) void {
        if (self.stream >= 0) _ = std.c.close(self.stream);
        self.heard.deinit(self.gpa.allocator());
        if (self.stdio) |stdio| {
            self.closeInput();
            self.serving.?.join();
            self.served catch |err| std.debug.panic("serveStdio: {t}", .{err});
            stdio.deinit();
            _ = std.c.close(self.to_server[0]);
            self.closeOutput();
        }
        if (self.http) |http| http.stop();
        self.server.stop();
        self.host.stop();
        self.unread.deinit(self.gpa.allocator());
        self.lines.deinit(self.gpa.allocator());
        self.arena.deinit();
        testing.expect(self.gpa.deinit() == .ok) catch @panic("leak");
    }

    /// The client has nothing more to say.
    pub fn closeInput(self: *Rig) void {
        if (self.to_server[1] >= 0) _ = std.c.close(self.to_server[1]);
        self.to_server[1] = -1;
    }

    /// The client reads no more, over stdio.
    pub fn closeOutput(self: *Rig) void {
        if (self.to_client[0] >= 0) _ = std.c.close(self.to_client[0]);
        self.to_client[0] = -1;
    }

    /// Send a request, and do not wait for its answer.
    pub fn send(self: *Rig, method: []const u8, params: []const u8) !Sent {
        const id = self.next_id;
        self.next_id += 1;
        const a = self.arena.allocator();
        const meta = "\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\",\"io.modelcontextprotocol/clientCapabilities\":{}}";
        const all = if (!self.modern) params else if (params.len == 2) "{" ++ meta ++ "}" else try std.fmt.allocPrint(a, "{{{s},{s}", .{ meta, params[1..] });
        const message = try std.fmt.allocPrint(a, "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"method\":\"{s}\",\"params\":{s}}}", .{ id, method, all });
        return .{ .id = id, .connection = try self.post(message), .message = message };
    }

    /// What the server says of itself.
    pub const Told = struct { method: []const u8, params: std.json.Value };

    /// An HTTP client opens the stream of its session. Over stdio there is one channel for everything.
    pub fn openStream(self: *Rig) !void {
        if (self.transport == .stdio) return;
        const http = self.http.?;
        self.stream = try connect(http.boundPort());
        try writeAll(self.stream, try std.fmt.allocPrint(self.arena.allocator(), "GET /mcp HTTP/1.1\r\nHost: 127.0.0.1:{d}\r\nAuthorization: Bearer {s}\r\nAccept: text/event-stream\r\nMcp-Session-Id: {s}\r\n\r\n", .{ http.boundPort(), http.bearerToken(), self.session_id }));
    }

    /// `subscriptions/listen`, 2026-07-28: what is told of it comes on its own response.
    pub fn listen(self: *Rig, notifications: []const u8) !Sent {
        const sent = try self.send("subscriptions/listen", try std.fmt.allocPrint(self.arena.allocator(), "{{\"notifications\":{s}}}", .{notifications}));
        self.stream = sent.connection;
        return sent;
    }

    /// The next thing that the server says of itself.
    pub fn told(self: *Rig) !Told {
        const a = self.arena.allocator();
        const give: give_up.Deadline = .default();
        while (true) {
            if (self.transport == .stdio) {
                for (self.lines.items, 0..) |line, i| {
                    const said = try std.json.parseFromSliceLeaky(std.json.Value, a, line, .{});
                    if (said.object.get("method") == null) continue;
                    _ = self.lines.orderedRemove(i);
                    return toldOf(said);
                }
                if (!try self.readLines()) return error.ServerClosed;
            } else {
                while (std.mem.indexOf(u8, self.heard.items, "\n\n")) |end| {
                    const event = try a.dupe(u8, self.heard.items[0..end]);
                    self.heard.replaceRangeAssumeCapacity(0, end + 2, &.{});
                    const at = std.mem.indexOf(u8, event, "data: {") orelse continue;
                    const said = try std.json.parseFromSliceLeaky(std.json.Value, a, event[at + 6 ..], .{});
                    if (said.object.get("method") != null) return toldOf(said);
                }
                var fds = [_]std.c.pollfd{.{ .fd = self.stream, .events = std.c.POLL.IN, .revents = 0 }};
                if (std.c.poll(&fds, 1, 20) > 0) {
                    var chunk: [4096]u8 = undefined;
                    const n = std.c.recv(self.stream, &chunk, chunk.len, 0);
                    if (n <= 0) return error.ServerClosed;
                    try self.heard.appendSlice(self.gpa.allocator(), chunk[0..@intCast(n)]);
                }
            }
            try give.check("a notification");
        }
    }

    fn toldOf(said: std.json.Value) Told {
        return .{ .method = said.object.get("method").?.string, .params = said.object.get("params") orelse .null };
    }

    /// Until the server has begun with a request that waits: what the client does next is after it. Over HTTP its response has begun,
    /// over stdio the server takes one line after the other.
    pub fn begun(self: *Rig, sent: Sent) !void {
        if (self.transport == .stdio) {
            _ = try self.call("ping", "{}");
            return;
        }
        const give: give_up.Deadline = .default();
        var fds = [_]std.c.pollfd{.{ .fd = sent.connection, .events = std.c.POLL.IN, .revents = 0 }};
        while (std.c.poll(&fds, 1, 20) <= 0) try give.check("the first of a response");
    }

    /// Say something that has no answer.
    pub fn notify(self: *Rig, method: []const u8, params: []const u8) !void {
        const message = try std.fmt.allocPrint(self.arena.allocator(), "{{\"jsonrpc\":\"2.0\",\"method\":\"{s}\",\"params\":{s}}}", .{ method, params });
        const connection = try self.post(message);
        if (connection < 0) return;
        defer _ = std.c.close(connection);
        _ = try self.receive(connection, message);
    }

    fn post(self: *Rig, message: []const u8) !std.c.fd_t {
        const a = self.arena.allocator();
        if (self.transport == .stdio) {
            try writeAll(self.to_server[1], try std.mem.concat(a, u8, &.{ message, "\n" }));
            return -1;
        }
        const http = self.http.?;
        const session = if (self.modern) "MCP-Protocol-Version: 2026-07-28\r\n" else if (self.session_id.len == 0) "" else try std.fmt.allocPrint(a, "Mcp-Session-Id: {s}\r\n", .{self.session_id});
        const request = try std.fmt.allocPrint(a, "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:{d}\r\nAuthorization: Bearer {s}\r\nAccept: {s}\r\nContent-Type: application/json\r\n{s}Content-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ http.boundPort(), http.bearerToken(), self.accept, session, message.len, message });
        const connection = try connect(http.boundPort());
        errdefer _ = std.c.close(connection);
        try writeAll(connection, request);
        return connection;
    }

    /// The answer to a request: its `result` or its `error`, or null where it was ended without one.
    pub fn answer(self: *Rig, sent: Sent) !?std.json.Value {
        const a = self.arena.allocator();
        if (self.transport == .http) {
            defer _ = std.c.close(sent.connection);
            const response = try self.receive(sent.connection, sent.message);
            if (response.session.len != 0) self.session_id = response.session;
            var rest = response.body;
            if (!response.stream) return if (rest.len == 0) null else try outcome(a, rest);
            // An event stream: the answer is one of its events.
            while (std.mem.indexOf(u8, rest, "data: ")) |at| {
                const end = std.mem.indexOfScalarPos(u8, rest, at, '\n') orelse rest.len;
                const said = try std.json.parseFromSliceLeaky(std.json.Value, a, rest[at + 6 .. end], .{});
                if (idOf(said) == sent.id) return outcomeOf(said);
                rest = rest[end..];
            }
            return null;
        }
        const give: give_up.Deadline = .default();
        while (true) {
            for (self.lines.items, 0..) |line, i| {
                const said = try std.json.parseFromSliceLeaky(std.json.Value, a, line, .{});
                if (idOf(said) != sent.id) continue;
                _ = self.lines.orderedRemove(i);
                return outcomeOf(said);
            }
            if (!try self.readLines()) return null;
            try give.check(sent.message);
        }
    }

    /// Read what has come over stdio for a moment. False: the server has closed its end.
    fn readLines(self: *Rig) !bool {
        var fds = [_]std.c.pollfd{.{ .fd = self.to_client[0], .events = std.c.POLL.IN, .revents = 0 }};
        if (std.c.poll(&fds, 1, 20) <= 0) return true;
        var chunk: [4096]u8 = undefined;
        const n = std.c.read(self.to_client[0], &chunk, chunk.len);
        if (n <= 0) return false;
        const allocator = self.gpa.allocator();
        try self.unread.appendSlice(allocator, chunk[0..@intCast(n)]);
        while (std.mem.indexOfScalar(u8, self.unread.items, '\n')) |end| {
            try self.lines.append(allocator, try self.arena.allocator().dupe(u8, self.unread.items[0..end]));
            self.unread.replaceRangeAssumeCapacity(0, end + 1, &.{});
        }
        return true;
    }

    /// A request and its answer.
    pub fn call(self: *Rig, method: []const u8, params: []const u8) !std.json.Value {
        return try self.answer(try self.send(method, params)) orelse error.NoAnswer;
    }

    /// tools/call, sent.
    pub fn begin(self: *Rig, tool: []const u8, arguments: []const u8) !Sent {
        return self.send("tools/call", try std.fmt.allocPrint(self.arena.allocator(), "{{\"name\":\"{s}\",\"arguments\":{s}}}", .{ tool, arguments }));
    }

    /// The text that a tool answers.
    pub fn textOf(self: *Rig, sent: Sent) ![]const u8 {
        const result = try self.answer(sent) orelse return error.NoAnswer;
        return text(result);
    }

    pub fn text(result: std.json.Value) ![]const u8 {
        if (result.object.get("message")) |message| return message.string;
        return result.object.get("content").?.array.items[0].object.get("text").?.string;
    }

    /// tools/call, and the text that it answers.
    pub fn run(self: *Rig, tool: []const u8, arguments: []const u8) ![]const u8 {
        return self.textOf(try self.begin(tool, arguments));
    }

    const Response = struct { stream: bool, session: []const u8, body: []const u8 };

    /// A whole response of the HTTP transport to `message`, which closes the connection after it.
    fn receive(self: *Rig, connection: std.c.fd_t, message: []const u8) !Response {
        const a = self.arena.allocator();
        var all: std.ArrayList(u8) = .empty;
        const give: give_up.Deadline = .default();
        while (true) {
            try give.check(message);
            var fds = [_]std.c.pollfd{.{ .fd = connection, .events = std.c.POLL.IN, .revents = 0 }};
            if (std.c.poll(&fds, 1, 20) <= 0) continue;
            var chunk: [4096]u8 = undefined;
            const n = std.c.recv(connection, &chunk, chunk.len, 0);
            if (n <= 0) break;
            try all.appendSlice(a, chunk[0..@intCast(n)]);
        }
        const head_end = std.mem.indexOf(u8, all.items, "\r\n\r\n") orelse return error.NoResponse;
        const head = all.items[0..head_end];
        return .{ .stream = std.mem.indexOf(u8, head, "text/event-stream") != null, .session = headerOf(head, "Mcp-Session-Id"), .body = all.items[head_end + 4 ..] };
    }

    fn headerOf(head: []const u8, name: []const u8) []const u8 {
        var lines = std.mem.splitSequence(u8, head, "\r\n");
        while (lines.next()) |line| {
            const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
            if (std.ascii.eqlIgnoreCase(line[0..colon], name)) return std.mem.trim(u8, line[colon + 1 ..], " ");
        }
        return "";
    }

    fn outcome(a: std.mem.Allocator, said: []const u8) !std.json.Value {
        return outcomeOf(try std.json.parseFromSliceLeaky(std.json.Value, a, said, .{}));
    }

    fn outcomeOf(said: std.json.Value) std.json.Value {
        return said.object.get("result") orelse said.object.get("error").?;
    }

    fn idOf(said: std.json.Value) ?i64 {
        const id = said.object.get("id") orelse return null;
        return if (id == .integer) id.integer else null;
    }
};

pub fn connect(port: u16) !std.c.fd_t {
    const fd = std.c.socket(std.c.AF.INET, std.c.SOCK.STREAM, 0);
    if (fd < 0) return error.SocketFailed;
    errdefer _ = std.c.close(fd);
    var address: std.c.sockaddr.in = .{ .port = std.mem.nativeToBig(u16, port), .addr = std.mem.nativeToBig(u32, 0x7f000001) };
    if (std.c.connect(fd, @ptrCast(&address), @sizeOf(std.c.sockaddr.in)) != 0) return error.ConnectFailed;
    return fd;
}

fn writeAll(fd: c_int, bytes: []const u8) !void {
    var rest = bytes;
    while (rest.len > 0) {
        const n = std.c.write(fd, rest.ptr, rest.len);
        if (n <= 0) return error.WriteFailed;
        rest = rest[@intCast(n)..];
    }
}
