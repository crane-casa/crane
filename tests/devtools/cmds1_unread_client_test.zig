//! A client that does not read what it is sent (GitHub #1872): what it asked for comes whole, however large it is and however late it is read; it is
//! told of a page only as long as it reads; and neither its page, nor another client, nor the browser's end waits for it.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const browser = @import("browser");
const devtools = @import("devtools");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const tabs = @import("cmds1_tabs.zig");
const Rig = @import("evt657_mcp_rig.zig").Rig;
const LeakChecked = @import("root").poisoning.DebugAllocator(.{ .thread_safe = true });
const Tab = tabs.Tab;
const Client = tabs.Client;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title>", "" },
    .{ "/held", "held", "" },
};

/// The tests' own: 256 MB otherwise.
const limit = 1 << 20;

/// So much of an answer that no connection takes two of them unread.
const large = 8_000_000;

/// `script` has run in the page of `tab`: what it did before this is on its way to every client.
fn settled(tab: Tab, expected: []const u8, expression: []const u8) !void {
    const waiting: give_up.Deadline = .default();
    while (waiting.on(expression)) {
        if (std.mem.eql(u8, expected, try tab.says(expression))) return;
    }
    return error.NeverSettled;
}

/// A tab in a browser context of its own, whose pages no other page stops.
fn tabAlone(fx: *events.Fixture) !Tab {
    const made = try Tab.browser(fx).ok("Target.createBrowserContext", .{});
    return Tab.first(fx).opened("/page", cdp.stringAt(made, "browserContextId").?);
}

/// A page of a context that goes with the connection of `client`: its end says that this has ended.
const Token = struct {
    target: []const u8,

    fn start(fx: *events.Fixture, client: *Client) !Token {
        _ = try Tab.browser(fx).ok("Target.setDiscoverTargets", .{ .discover = true });
        const context = try client.getOf("", "Target.createBrowserContext", "{\"disposeOnDetach\":true}", "result.browserContextId");
        return .{ .target = try client.getOf("", "Target.createTarget", try std.fmt.allocPrint(client.arena, "{{\"url\":\"about:blank\",\"browserContextId\":\"{s}\"}}", .{context}), "result.targetId") };
    }

    fn expectGone(self: Token, fx: *events.Fixture) !void {
        _ = try Tab.browser(fx).hears("Target.targetDestroyed", 0, &.{.{ .path = "params.targetId", .equals = self.target }});
    }
};

/// 20 MB of the page's console, each message with its number before it: the first one while the client reads, and the others when it does not any more.
fn speak(page: Tab, client: *cdp.Client) !void {
    try page.run("console.log('0x')");
    (try client.waitEvent("Runtime.consoleAPICalled")).deinit();
    try page.run("for (let i = 1; i < 400; i++) console.log(i + 'x'.repeat(50000))");
}

/// Read all that is left of a connection. The console's messages come one after the other, without a gap, and not all of them. Maybe none: more than
/// the limit may wait before the server's writer has its first turn, and what waits then is let go (GitHub #2580).
fn expectBegins(client: *cdp.Client) !void {
    var next: usize = 1;
    while (client.receive() catch |err| if (err == error.Closed) null else return err) |text| {
        defer client.allocator.free(text);
        if (std.mem.indexOf(u8, text, "Runtime.consoleAPICalled") == null) continue;
        const parsed = try std.json.parseFromSlice(std.json.Value, client.allocator, text, .{});
        defer parsed.deinit();
        const said = cdp.stringAt(cdp.at(parsed.value, "params.args").?.array.items[0], "value").?;
        try testing.expectEqual(next, try std.fmt.parseInt(usize, said[0..std.mem.indexOfScalar(u8, said, 'x').?], 10));
        next += 1;
    }
    try testing.expect(next < 400);
}

fn expectSaidWhy(client: *cdp.Client) !void {
    try testing.expectEqual(1008, client.last_close);
    try testing.expectEqualStrings("This client does not read what it is sent: over 1 MB waited for it", client.close_reason[0..client.close_reason_len]);
}

test "a client that reads nothing of what a page says loses its connection: what it holds is let go, the others go on, and it reads why" {
    var fx: events.Fixture = .{ .unread_limit = limit };
    try fx.start(.{}, &pages);
    defer fx.stop();
    const stands = try tabAlone(&fx);
    const speaks = try tabAlone(&fx);
    var client: Client = try .start(&fx, stands.target);
    defer client.socket.close();
    const token: Token = try .start(&fx, &client);
    // It holds one page at a breakpoint, and a request of another.
    _ = try client.get("Debugger.enable", "{}", "result");
    const title = try stands.begin("debugger; document.title");
    (try client.socket.waitEvent("Debugger.paused")).deinit();
    client.session = try client.attach(speaks.target);
    _ = try client.get("Fetch.enable", "{\"patterns\":[{\"urlPattern\":\"*/held\"}]}", "result");
    const held = try speaks.begin("fetch('/held').then(r => r.text())");
    (try client.socket.waitEvent("Fetch.requestPaused")).deinit();
    _ = try client.get("Runtime.enable", "{}", "result");

    try speak(speaks, client.socket);
    try token.expectGone(&fx);
    try testing.expectEqualStrings("page", try stands.end(title));
    try testing.expectEqualStrings("held", try speaks.end(held));
    try speaks.expect("page, a timer", "new Promise(done => setTimeout(() => done(document.title + ', a timer')))");

    try expectBegins(client.socket);
    try expectSaidWhy(client.socket);
}

test "what a client asked for comes whole, however much it is and however late it is read" {
    var fx: events.Fixture = .{ .unread_limit = limit };
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page = try tabAlone(&fx);
    var client: Client = try .start(&fx, page.target);
    defer client.socket.close();
    _ = try client.get("Runtime.enable", "{}", "result");
    const text = std.fmt.comptimePrint("{{\"expression\":\"self.made = (self.made || 0) + 1; 'x'.repeat({d})\"}}", .{large});
    try client.tell("Runtime.evaluate", text);
    try client.tell("HeapProfiler.takeHeapSnapshot", "{}");
    try client.tell("Runtime.evaluate", text);
    try settled(page, "2", "self.made");

    var snapshot: std.ArrayList(u8) = .empty;
    defer snapshot.deinit(testing.allocator);
    var answers: usize = 0;
    while (answers < 3) {
        const message = (try client.socket.receive()) orelse return error.ConnectionEnded;
        defer client.socket.allocator.free(message);
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, message, .{});
        defer parsed.deinit();
        if (cdp.stringAt(parsed.value, "params.chunk")) |chunk| try snapshot.appendSlice(testing.allocator, chunk);
        if (parsed.value.object.get("id") == null) continue;
        // The snapshot is a task of its own, which the script after it may overtake.
        if (cdp.at(parsed.value, "result.result") != null) try testing.expectEqual(large, cdp.stringAt(parsed.value, "result.result.value").?.len);
        answers += 1;
    }
    try testing.expect(snapshot.items.len > limit);
    try testing.expect(std.mem.startsWith(u8, snapshot.items, "{\"snapshot\":") and std.mem.endsWith(u8, snapshot.items, "]}"));
}

test "a client that asks and asks and reads none of its answers is not heard until it does, and gets all of them" {
    var fx: events.Fixture = .{ .unread_limit = limit };
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page = try tabAlone(&fx);
    var client: Client = try .start(&fx, page.target);
    defer client.socket.close();
    for (0..3) |_| try client.tell("Runtime.evaluate", std.fmt.comptimePrint("{{\"expression\":\"self.made = (self.made || 0) + 1; 'x'.repeat({d})\"}}", .{large}));
    try settled(page, "3", "self.made");
    for (0..20) |_| try client.tell("Runtime.evaluate", "{\"expression\":\"self.made++\"}");
    // The page does what it hears, and hears nothing.
    for (0..100) |_| try page.expect("3", "self.made");
    for (0..23) |_| client.socket.allocator.free((try client.socket.receive()) orelse return error.ConnectionEnded);
    try page.expect("23", "self.made");
}

const Pipes = struct {
    to_server: [2]std.c.fd_t,
    from_server: [2]std.c.fd_t,

    /// Pipes, which shutdown(2) does nothing to, or a pair of sockets for each, as Node gives them to a child.
    fn open(kind: enum { pipe, sockets }) !Pipes {
        var self: Pipes = undefined;
        for ([_]*[2]std.c.fd_t{ &self.to_server, &self.from_server }) |ends| {
            if (0 != if (kind == .pipe) std.c.pipe(ends) else std.c.socketpair(std.c.AF.UNIX, std.c.SOCK.STREAM, 0, ends)) return error.PipeFailed;
        }
        return self;
    }

    fn servers(self: *const Pipes) events.ServerOptions.Pipe {
        return .{ .read_fd = self.to_server[0], .write_fd = self.from_server[1] };
    }

    fn client(self: *const Pipes, allocator: std.mem.Allocator) !*cdp.Client {
        return cdp.Client.openPipe(allocator, self.from_server[0], self.to_server[1]);
    }
};

test "a pipe's client that does not read finds the pipe's end; the browser goes on until the client closes its own" {
    const pipes: Pipes = try .open(.pipe);
    var fx: events.Fixture = .{ .unread_limit = limit, .pipe = pipes.servers() };
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page = try tabAlone(&fx);
    var client: Client = try .over(fx.arena_state.allocator(), try pipes.client(fx.gpa.allocator()), page.target);
    var open = true;
    defer if (open) client.socket.close();
    const token: Token = try .start(&fx, &client);
    _ = try client.get("Runtime.enable", "{}", "result");
    try speak(page, client.socket);
    try token.expectGone(&fx);
    try expectBegins(client.socket);
    try page.expect("page", "document.title");
    try testing.expect(!fx.server.isClosed());

    open = false;
    client.socket.close();
    const waiting: give_up.Deadline = .default();
    while (!fx.server.isClosed()) {
        try waiting.check("the browser's end after its pipe's");
        std.Io.sleep(testing.io, .fromMilliseconds(5), .awake) catch {};
    }
}

fn stopServer(server: *devtools.Server, stopped: *std.atomic.Value(bool)) void {
    server.stop();
    stopped.store(true, .release);
}

/// `shut_socket`: a client that says that it has nothing more to say, and keeps its socket (Node's `socket.end()`).
fn expectStops(comptime transport: enum { socket, shut_socket, pipe, pipe_of_sockets }) !void {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    const allocator = gpa.allocator();
    var arena_state: std.heap.ArenaAllocator = .init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const host = try browser.BrowserHost.start(allocator, .{});
    defer host.stop();
    _ = try host.createTab(.{});
    const pipes: ?Pipes = switch (transport) {
        .socket, .shut_socket => null,
        .pipe => try .open(.pipe),
        .pipe_of_sockets => try .open(.sockets),
    };
    const server = try devtools.Server.start(allocator, .{ .port = 0, .pipe = if (pipes) |p| p.servers() else null, .default_host = host });
    const path = try std.fmt.allocPrint(arena, "/devtools/browser/{s}", .{server.browser_id.slice()});
    const reads = try cdp.Client.openWebSocket(allocator, server.port, path, null);
    var target: []const u8 = "";
    const listed = try reads.call("Target.getTargets", "{}", "");
    defer listed.deinit();
    for (cdp.at(listed.value, "result.targetInfos").?.array.items) |info| {
        if (std.mem.eql(u8, cdp.stringAt(info, "type").?, "page")) target = cdp.stringAt(info, "targetId").?;
    }
    var client: Client = try .over(arena, if (pipes) |p| try p.client(allocator) else try cdp.Client.openWebSocket(allocator, server.port, path, null), target);
    // A browser context that goes with the client's connection.
    const its = try client.getOf("", "Target.createBrowserContext", "{\"disposeOnDetach\":true}", "result.browserContextId");
    for (0..2) |_| try client.tell("Runtime.evaluate", std.fmt.comptimePrint("{{\"expression\":\"self.made = (self.made || 0) + 1; 'x'.repeat({d})\"}}", .{large}));
    var other: Client = try .over(arena, reads, target);
    const making: give_up.Deadline = .default();
    while (!std.mem.eql(u8, "2", other.get("Runtime.evaluate", "{\"expression\":\"String(self.made)\"}", "result.result.value") catch "none")) try making.check("two answers");
    if (transport == .shut_socket) {
        try client.socket.transport.socket.shutdown(testing.io, .send);
        const hearing: give_up.Deadline = .default();
        while (std.mem.indexOf(u8, try other.getOf("", "Target.getBrowserContexts", "{}", "result.browserContextIds"), its) != null) try hearing.check("the server to hear of it");
    }

    var stopped: std.atomic.Value(bool) = .init(false);
    const stopping = try std.Thread.spawn(.{}, stopServer, .{ server, &stopped });
    const waiting: give_up.Deadline = .default();
    while (!stopped.load(.acquire) and waiting.on("the server's stop")) std.Io.sleep(testing.io, .fromMilliseconds(5), .awake) catch {};
    const in_time = stopped.load(.acquire);
    // A server that waits for its client is let go by the client's end.
    client.socket.close();
    stopping.join();
    reads.close();
    try testing.expect(in_time);
}

test "the browser's end does not wait for a client that does not read" {
    try expectStops(.socket);
    try expectStops(.shut_socket);
    try expectStops(.pipe);
    try expectStops(.pipe_of_sockets);
}

test "an MCP client over stdio that does not read its answer holds up no end either" {
    var rig: Rig = .{ .transport = .stdio };
    try rig.start();
    defer rig.stop();
    _ = try rig.run("new_page", "{\"url\":\"about:blank\"}");
    _ = try rig.begin("evaluate_script", std.fmt.comptimePrint("{{\"pageId\":1,\"function\":\"() => 'x'.repeat({d})\"}}", .{large}));
    // The answer has begun, and the pipe takes little of it.
    var first: [1]u8 = undefined;
    try testing.expectEqual(1, std.c.read(rig.to_client[0], &first, 1));
    rig.stdio.?.stop();
    const waiting: give_up.Deadline = .default();
    while (!rig.serving_ended.load(.acquire) and waiting.on("the end of the MCP server")) std.Io.sleep(testing.io, .fromMilliseconds(5), .awake) catch {};
    const in_time = rig.serving_ended.load(.acquire);
    if (!in_time) {
        rig.closeOutput();
        while (!rig.serving_ended.load(.acquire)) std.Io.sleep(testing.io, .fromMilliseconds(5), .awake) catch {};
        rig.served = {};
    }
    try testing.expect(in_time);
}
