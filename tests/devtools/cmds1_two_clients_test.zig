//! Two clients of one MCP server, over HTTP (GitHub #1847). A tool of one waits for no tool of the other, unless both work on the same page; and
//! one client's tools come one after the other, as it called them. The server ran one tool at a time, for all of its clients together.
//!
//! What waits here is told to go on by what must not wait for it, so no clock says which came first: a server that serves one after the other
//! comes to the first one's limit. (chrome-devtools-mcp has one client. Chrome, Firefox and Safari have no MCP server.)

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const browser_mod = @import("browser");
const devtools = @import("devtools");
const HttpServer = devtools.mcp.http.HttpServer;
const Site = @import("mcp_timeout_site.zig").Site;
const give_up = @import("give_up");

const LeakChecked = @import("root").poisoning.DebugAllocator(.{ .thread_safe = true });
const io = testing.io;

const Fixture = struct {
    gpa: LeakChecked = .init,
    arena: std.heap.ArenaAllocator = undefined,
    site: *Site = undefined,
    host: *browser_mod.BrowserHost = undefined,
    server: *devtools.Server = undefined,
    http: *HttpServer = undefined,

    fn start(self: *Fixture) !void {
        const allocator = self.gpa.allocator();
        self.arena = .init(std.heap.page_allocator);
        self.site = try .start(allocator);
        self.host = try .start(allocator, .{});
        self.server = try .start(allocator, .{ .default_host = self.host });
        self.http = try .start(allocator, self.server, .{});
    }

    fn stop(self: *Fixture) void {
        self.http.stop();
        self.server.stop();
        self.host.stop();
        self.site.stop();
        self.arena.deinit();
        testing.expect(self.gpa.deinit() == .ok) catch @panic("leak");
    }

    /// The whole answer to `body`, by a connection of its own. In `arena`.
    fn post(self: *Fixture, arena: Allocator, session: ?[]const u8, body: []const u8) ![]const u8 {
        const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(self.http.boundPort()) };
        const stream = try address.connect(io, .{ .mode = .stream });
        defer stream.close(io);
        var output: [4096]u8 = undefined;
        var writer = stream.writer(io, &output);
        const out = &writer.interface;
        try out.print("POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:{d}\r\nAuthorization: Bearer {s}\r\nContent-Type: application/json\r\nContent-Length: {d}\r\nConnection: close\r\n", .{ self.http.boundPort(), self.http.bearerToken(), body.len });
        if (session) |id| try out.print("Mcp-Session-Id: {s}\r\nMCP-Protocol-Version: 2025-11-25\r\n", .{id});
        try out.print("\r\n{s}", .{body});
        try out.flush();
        var input: [4096]u8 = undefined;
        var reader = stream.reader(io, &input);
        return reader.interface.allocRemaining(arena, .unlimited);
    }

    /// A client: its session's id.
    fn client(self: *Fixture) ![]const u8 {
        const said = try self.post(self.arena.allocator(), null, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{}}}");
        const name = "mcp-session-id: ";
        const at = (std.ascii.findIgnoreCase(said, name) orelse return error.NoSession) + name.len;
        return said[at..][0..32];
    }
};

/// One tool's call, on a thread of its own.
const Call = struct {
    fx: *Fixture,
    session: []const u8,
    body: []const u8,
    arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator),
    thread: std.Thread = undefined,
    said: anyerror![]const u8 = error.StillRuns,

    /// `of`: the client; `page`: null for a tool of no page. `self` stays where it is until `expect`.
    fn begin(self: *Call, fx: *Fixture, of: []const u8, tool: []const u8, page: ?u32, arguments: []const u8) !void {
        const arena = fx.arena.allocator();
        const its_page = if (page) |id| try std.fmt.allocPrint(arena, "\"pageId\":{d},", .{id}) else "";
        self.* = .{ .fx = fx, .session = of, .body = try std.fmt.allocPrint(arena, "{{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{{\"name\":\"{s}\",\"arguments\":{{{s}\"timeout\":{d},{s}}}}}}}", .{ tool, its_page, give_up.floor_ms, arguments }) };
        self.thread = try .spawn(.{}, run, .{self});
    }

    fn run(self: *Call) void {
        self.said = self.fx.post(self.arena.allocator(), self.session, self.body);
    }

    /// It has ended, and its answer has `text`.
    fn expect(self: *Call, text: []const u8) !void {
        self.thread.join();
        defer self.arena.deinit();
        const said = try self.said;
        errdefer std.debug.print("{s}\n{s}\n", .{ self.body, said });
        try testing.expect(std.mem.indexOf(u8, said, text) != null);
    }
};

/// The call, and its answer.
fn expect(fx: *Fixture, of: []const u8, tool: []const u8, page: ?u32, arguments: []const u8, text: []const u8) !void {
    var call: Call = undefined;
    try call.begin(fx, of, tool, page, arguments);
    try call.expect(text);
}

fn function(comptime source: []const u8) []const u8 {
    return "\"waitForStableDom\":false,\"function\":\"" ++ source ++ "\"";
}

/// `fx` has two clients, and the pages 1 and 2 of one site, each of which hears what the other says: page 2 when page 1 has begun, page 1 when
/// it may go on.
fn pages(fx: *Fixture) !void {
    const one = try fx.client();
    const url = try fx.site.url(fx.arena.allocator(), "/ok.html");
    const to = try std.fmt.allocPrint(fx.arena.allocator(), "\"url\":\"{s}\"", .{url});
    try expect(fx, one, "navigate_page", 1, to, "Successfully navigated");
    try expect(fx, one, "new_page", null, to, "2: ");
    try expect(fx, one, "evaluate_script", 2, function("() => { ch = new BroadcastChannel('c'); begun = new Promise(d => ch.onmessage = d); return 'hears' }"), "hears");
    try expect(fx, one, "evaluate_script", 1, function("() => { ch = new BroadcastChannel('c'); go = new Promise(d => ch.onmessage = d); go.then(() => document.body.append('it goes on')); return 'hears' }"), "hears");
}

const says_that_it_has_begun_and_waits = function("async () => { ch.postMessage('begun'); await go; await new Promise(d => setTimeout(d, 50)); localStorage.ended = window.ended = 'yes'; return 'went on' }");
const lets_it_go_on = function("async () => { await begun; ch.postMessage('go'); return 'told' }");

test "a client's tool is answered while another client's waits, for a script and for a text" {
    for ([_][2][]const u8{ .{ "evaluate_script", says_that_it_has_begun_and_waits }, .{ "wait_for", "\"text\":[\"it goes on\"]" } }, [_][]const u8{ "went on", "found" }) |slow, its_answer| {
        errdefer std.debug.print("{s}\n", .{slow[0]});
        var fx: Fixture = .{};
        try fx.start();
        defer fx.stop();
        try pages(&fx);
        const one = try fx.client();
        const other = try fx.client();
        var waits: Call = undefined;
        try waits.begin(&fx, one, slow[0], 1, slow[1]);
        // (Nothing says that wait_for has begun. A call that came before it would be answered in any case.)
        const says_nothing = std.mem.eql(u8, slow[0], "wait_for");
        if (says_nothing) try io.sleep(.fromMilliseconds(200), .awake);
        try expect(&fx, other, "evaluate_script", 2, if (says_nothing) function("() => { ch.postMessage('go'); return 'told' }") else lets_it_go_on, "told");
        try waits.expect(its_answer);
    }
}

test "one client's tools come one after the other, on two pages too" {
    var fx: Fixture = .{};
    try fx.start();
    defer fx.stop();
    try pages(&fx);
    const one = try fx.client();
    const other = try fx.client();
    var first: Call = undefined;
    try first.begin(&fx, one, "evaluate_script", 1, says_that_it_has_begun_and_waits);
    try expect(&fx, other, "evaluate_script", 2, function("async () => { await begun; return 'it has begun' }"), "it has begun");
    var second: Call = undefined;
    try second.begin(&fx, one, "evaluate_script", 2, function("() => 'ended: ' + localStorage.ended"));
    try io.sleep(.fromMilliseconds(100), .awake);
    try expect(&fx, other, "evaluate_script", 2, function("() => { ch.postMessage('go'); return 'told' }"), "told");
    try first.expect("went on");
    try second.expect("ended: yes");
}

test "a tool waits for another client's that works on the same page" {
    var fx: Fixture = .{};
    try fx.start();
    defer fx.stop();
    try pages(&fx);
    const one = try fx.client();
    const other = try fx.client();
    var first: Call = undefined;
    try first.begin(&fx, one, "evaluate_script", 1, says_that_it_has_begun_and_waits);
    try expect(&fx, other, "evaluate_script", 2, function("async () => { await begun; return 'it has begun' }"), "it has begun");
    var second: Call = undefined;
    try second.begin(&fx, other, "evaluate_script", 1, function("() => 'ended: ' + window.ended"));
    try io.sleep(.fromMilliseconds(100), .awake);
    const third = try fx.client();
    try expect(&fx, third, "evaluate_script", 2, function("() => { ch.postMessage('go'); return 'told' }"), "told");
    try first.expect("went on");
    try second.expect("ended: yes");
}
