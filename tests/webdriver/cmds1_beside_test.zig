//! Two sessions of one WebDriver server, whose clients ask at the same time (GitHub #1858): what one session's command waits for, no other
//! session's waits for.

const std = @import("std");
const testing = std.testing;
const webdriver = @import("webdriver");
const in_process = @import("webdriver_in_process");
const platform = @import("platform");
const give_up = @import("give_up");
const LoopbackListener = @import("loopback_listener").LoopbackListener;
const forms = @import("session_site.zig").Client.forms;

/// A site that answers when it is told to.
const Site = struct {
    listener: LoopbackListener,
    asked: std.Io.Event = .unset,
    released: std.Io.Event = .unset,

    fn serve(self: *Site) void {
        while (self.listener.accept()) |stream| {
            defer stream.close(testing.io);
            self.asked.set(testing.io);
            self.released.waitUncancelable(testing.io);
            var buffer: [64]u8 = undefined;
            var writer = stream.writer(testing.io, &buffer);
            writer.interface.writeAll("HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n") catch continue;
            writer.interface.flush() catch continue;
        }
    }
};

/// The body of the answer to one request, by a client of its own. In `arena`.
fn ask(arena: std.mem.Allocator, port: u16, method: std.http.Method, path: []const u8, body: []const u8) ![]const u8 {
    const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(port) };
    const stream = try address.connect(testing.io, .{ .mode = .stream });
    defer stream.close(testing.io);
    var output: [1024]u8 = undefined;
    var writer = stream.writer(testing.io, &output);
    try writer.interface.print("{t} {s} HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: {d}\r\n\r\n{s}", .{ method, path, body.len, body });
    try writer.interface.flush();
    var input: [1024]u8 = undefined;
    var reader = stream.reader(testing.io, &input);
    const text = try reader.interface.allocRemaining(arena, .unlimited);
    return text[(std.mem.indexOf(u8, text, "\r\n\r\n") orelse return error.NoAnswer) + 4 ..];
}

/// The path of a new session.
fn newSession(arena: std.mem.Allocator, port: u16) ![]const u8 {
    const made = try std.json.parseFromSliceLeaky(std.json.Value, arena, try ask(arena, port, .POST, "/session", "{\"capabilities\":{}}"), .{});
    const path = try std.fmt.allocPrint(arena, "/session/{s}", .{made.object.get("value").?.object.get("sessionId").?.string});
    _ = try ask(arena, port, .POST, try std.fmt.allocPrint(arena, "{s}/timeouts", .{path}), std.fmt.comptimePrint("{{\"script\":{d}}}", .{give_up.floor_ms}));
    return path;
}

/// A client that waits for a script.
const Waiting = struct {
    arena: std.heap.ArenaAllocator = .init(testing.allocator),
    port: u16,
    path: []const u8,
    script: []const u8,
    answer: []const u8 = "",
    has_answer: std.atomic.Value(bool) = .init(false),

    fn main(self: *Waiting) void {
        self.answer = ask(self.arena.allocator(), self.port, .POST, self.path, self.script) catch |err| @errorName(err);
        self.has_answer.store(true, .release);
    }
};

fn take(server: *webdriver.Server) void {
    server.take() catch {};
}

test "a command of one session waits for no other session's" {
    for (forms) |form| {
        errdefer std.debug.print("{t}\n", .{form});
        var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        var here: in_process.Options = .{};
        if (comptime platform.capabilities.page_processes != .unsupported) if (form == .processes) {
            here.page_processes = .{};
        };
        var server: webdriver.Server = .init(testing.allocator, .{ .port = 0 }, here.starter());
        defer server.deinit();
        try server.listen();
        const port = server.port();
        const taker: std.Thread = try .spawn(.{}, take, .{&server});
        defer taker.join();
        defer server.stop();
        const slow = try newSession(arena, port);
        const other = try newSession(arena, port);

        var site: Site = .{ .listener = try .open(.{}) };
        defer site.listener.close();
        const serving: std.Thread = try .spawn(.{}, Site.serve, .{&site});
        defer serving.join();
        defer site.listener.stop();
        var waiting: Waiting = .{
            .port = port,
            .path = try std.fmt.allocPrint(arena, "{s}/execute/async", .{slow}),
            .script = try std.fmt.allocPrint(arena, "{{\"script\":\"fetch('http://127.0.0.1:{d}/', {{mode: 'no-cors'}}).then(() => arguments[0]('over'))\",\"args\":[]}}", .{site.listener.port()}),
        };
        defer waiting.arena.deinit();
        const client: std.Thread = try .spawn(.{}, Waiting.main, .{&waiting});
        {
            defer client.join();
            defer site.released.set(testing.io);
            site.asked.waitUncancelable(testing.io);
            // The script waits for the site, and its client for the script.
            try testing.expectEqualStrings("{\"value\":\"\"}", try ask(arena, port, .GET, try std.fmt.allocPrint(arena, "{s}/title", .{other}), ""));
            try testing.expect(std.mem.indexOf(u8, try ask(arena, port, .GET, "/status", ""), "\"ready\":true") != null);
            const third = try newSession(arena, port);
            try testing.expectEqualStrings("{\"value\":null}", try ask(arena, port, .DELETE, third, ""));
            try testing.expect(!waiting.has_answer.load(.acquire));
        }
        try testing.expectEqualStrings("{\"value\":\"over\"}", waiting.answer);
        // It is over, for each client that names it.
        try testing.expectEqualStrings("{\"value\":null}", try ask(arena, port, .DELETE, slow, ""));
        try testing.expect(std.mem.indexOf(u8, try ask(arena, port, .GET, try std.fmt.allocPrint(arena, "{s}/title", .{slow}), ""), "invalid session id") != null);
        try testing.expectEqualStrings("{\"value\":\"\"}", try ask(arena, port, .GET, try std.fmt.allocPrint(arena, "{s}/title", .{other}), ""));
    }
}
