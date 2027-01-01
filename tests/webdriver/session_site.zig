//! What the tests of a WebDriver session share (cmds1_session_test.zig): a site of a few pages on this machine, and a session's client that
//! says its commands as an HTTP client does, one after the other.

const std = @import("std");
const testing = std.testing;
const webdriver = @import("webdriver");
const in_process = @import("webdriver_in_process");
const platform = @import("platform");
const devtools = @import("devtools");
const give_up = @import("give_up");
const LoopbackListener = @import("loopback_listener").LoopbackListener;

/// The path, the body, and lines of the head. An empty body with a "HTTP/1.1 ..." line in the head's place is that answer.
pub const Page = [3][]const u8;

pub const Site = struct {
    pages: []const Page,
    listener: LoopbackListener,
    thread: std.Thread = undefined,
    /// "/held" is answered from `release` on.
    released: std.Io.Event = .unset,

    pub fn start(self: *Site, pages: []const Page) !void {
        self.* = .{ .pages = pages, .listener = try .open(.{}) };
        errdefer self.listener.close();
        self.thread = try .spawn(.{}, serve, .{self});
    }

    pub fn release(self: *Site) void {
        self.released.set(testing.io);
    }

    pub fn stop(self: *Site) void {
        self.release();
        self.listener.stop();
        self.thread.join();
        self.listener.close();
    }

    fn serve(self: *Site) void {
        while (self.listener.accept()) |stream| {
            self.answer(stream) catch {};
            stream.close(testing.io);
        }
    }

    fn answer(self: *Site, stream: std.Io.net.Stream) !void {
        var input: [4096]u8 = undefined;
        var reader = stream.reader(testing.io, &input);
        while (std.mem.indexOf(u8, reader.interface.buffered(), "\r\n\r\n") == null) try reader.interface.fillMore();
        var parts = std.mem.tokenizeScalar(u8, reader.interface.buffered(), ' ');
        _ = parts.next() orelse return;
        const path = parts.next() orelse return;
        if (std.mem.eql(u8, path, "/held")) self.released.waitUncancelable(testing.io);
        var output: [1024]u8 = undefined;
        var writer = stream.writer(testing.io, &output);
        const out = &writer.interface;
        for (self.pages) |page| if (std.mem.eql(u8, page[0], path)) {
            if (std.mem.startsWith(u8, page[2], "HTTP/1.1 ")) try out.print("{s}Content-Length: 0\r\nConnection: close\r\n\r\n", .{page[2]}) else try out.print("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n{s}Content-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ page[2], page[1].len, page[1] });
            return out.flush();
        };
        try out.writeAll("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        return out.flush();
    }
};

/// A session and its client.
pub const Client = struct {
    arena: std.heap.ArenaAllocator,
    here: in_process.Options = .{},
    /// Of `Form.program`.
    apart: if (platform.capabilities.page_processes == .unsupported) void else webdriver.child.Options = undefined,
    sessions: webdriver.SessionManager,
    site: Site,
    id: []const u8 = "",
    /// What New Session said of it.
    capabilities: std.json.Value = .null,

    /// Where the session's pages are: threads of this program, or processes of their own, each this program again
    /// (tests/test_runner/runner.zig). With `program` its browser is one, as crane-webdriver has it (GitHub #2610).
    pub const Form = enum { threads, processes, program };
    pub const forms: []const Form = if (platform.capabilities.page_processes == .unsupported) &.{.threads} else &.{ .threads, .processes };

    pub fn start(self: *Client, form: Form, pages: []const Page) !void {
        return self.startWith(form, pages, "{}");
    }

    /// A session of the capabilities `always` (JSON).
    pub fn startWith(self: *Client, form: Form, pages: []const Page, always: []const u8) !void {
        self.arena = .init(testing.allocator);
        errdefer self.arena.deinit();
        self.here = .{};
        if (comptime platform.capabilities.page_processes != .unsupported) if (form == .processes) {
            self.here.page_processes = .{};
        };
        if (comptime platform.capabilities.page_processes != .unsupported) {
            if (form == .program) self.apart = .{ .program = try std.process.executablePathAlloc(testing.io, self.arena.allocator()) };
            self.sessions = .init(testing.allocator, if (form == .program) self.apart.starter() else self.here.starter());
        } else self.sessions = .init(testing.allocator, self.here.starter());
        errdefer self.sessions.deinit();
        try self.site.start(pages);
        errdefer self.site.stop();
        self.id = "";
        const made = try self.ask(.POST, "/session", try self.format("{{\"capabilities\":{{\"alwaysMatch\":{s}}}}}", .{always}));
        self.capabilities = made.object.get("value").?.object.get("capabilities") orelse return error.NoSession;
        self.id = made.object.get("value").?.object.get("sessionId").?.string;
        try self.expect("null", .POST, "/timeouts", try self.format("{{\"pageLoad\":{d},\"script\":{d}}}", .{ give_up.default_ms, give_up.default_ms }));
    }

    pub fn stop(self: *Client) void {
        self.sessions.deinit();
        self.site.stop();
        self.arena.deinit();
    }

    pub fn format(self: *Client, comptime text: []const u8, args: anytype) ![]const u8 {
        return std.fmt.allocPrint(self.arena.allocator(), text, args);
    }

    /// `method path` with `body` (JSON): the "value" of the answer, as JSON text; an error's is its code.
    pub fn say(self: *Client, method: std.http.Method, path: []const u8, body: []const u8) ![]const u8 {
        const answer = try self.ask(method, try self.format("/session/{s}{s}", .{ self.id, path }), body);
        const value = answer.object.get("value") orelse return error.NoValue;
        if (value == .object) if (value.object.get("stacktrace") != null) return value.object.get("error").?.string;
        return std.json.Stringify.valueAlloc(self.arena.allocator(), value, .{});
    }

    /// The whole answer to a command of the server's.
    pub fn ask(self: *Client, method: std.http.Method, path: []const u8, body: []const u8) !std.json.Value {
        const arena = self.arena.allocator();
        const answer = try webdriver.commands.handleCommand(.{ .allocator = testing.allocator, .sessions = &self.sessions, .method = method, .path = path, .body = body });
        defer testing.allocator.free(answer.body);
        return std.json.parseFromSliceLeaky(std.json.Value, arena, try arena.dupe(u8, answer.body), .{});
    }

    pub fn expect(self: *Client, expected: []const u8, method: std.http.Method, path: []const u8, body: []const u8) !void {
        errdefer std.debug.print("{t} {s} {s}\n", .{ method, path, body });
        try testing.expectEqualStrings(expected, try self.say(method, path, body));
    }

    /// Navigate To the site's `path`.
    pub fn go(self: *Client, path: []const u8) !void {
        try self.expect("null", .POST, "/url", try self.format("{{\"url\":\"http://127.0.0.1:{d}{s}\"}}", .{ self.site.listener.port(), path }));
    }

    /// What the function body `script` returns.
    pub fn run(self: *Client, script: []const u8) ![]const u8 {
        return self.say(.POST, "/execute/sync", try self.format("{{\"script\":{f},\"args\":[]}}", .{std.json.fmt(script, .{})}));
    }

    pub fn expectRun(self: *Client, expected: []const u8, script: []const u8) !void {
        errdefer std.debug.print("{s}\n", .{script});
        try testing.expectEqualStrings(expected, try self.run(script));
    }

    /// The reference of the first element that `selector` matches.
    pub fn find(self: *Client, selector: []const u8) ![]const u8 {
        const found = try self.say(.POST, "/element", try self.format("{{\"using\":\"css selector\",\"value\":{f}}}", .{std.json.fmt(selector, .{})}));
        const value = try std.json.parseFromSliceLeaky(std.json.Value, self.arena.allocator(), found, .{});
        return if (value == .object) value.object.values()[0].string else error.NoSuchElement;
    }

    /// The handles of the windows, in order.
    pub fn handles(self: *Client) ![]const []const u8 {
        return std.json.parseFromSliceLeaky([]const []const u8, self.arena.allocator(), try self.say(.GET, "/window/handles", ""), .{});
    }

    pub fn switchTo(self: *Client, handle: []const u8) !void {
        try self.expect("null", .POST, "/window", try self.format("{{\"handle\":\"{s}\"}}", .{handle}));
    }

    /// A DevTools client of the session's own server, which `se:cdp` names, crashes the current window's page.
    pub fn crashCurrent(self: *Client) !void {
        const session = self.sessions.getSession(self.id).?;
        const handle = try std.fmt.parseInt(u64, std.mem.trim(u8, try self.say(.GET, "/window", ""), "\""), 10);
        const link = try in_process.serverOf(&session.browser).openLocal();
        defer link.close();
        var client: devtools.mcp.client.Client = .{ .allocator = testing.allocator, .link = link };
        var listed = try client.call("Target.getTargets", "{}", "", give_up.default_ms);
        defer listed.deinit();
        for (listed.result().?.object.get("targetInfos").?.array.items) |info| {
            const target = info.object.get("targetId").?.string;
            if (devtools.ids.parseFrameId(target).?.navigable_id != handle or !std.mem.eql(u8, info.object.get("type").?.string, "page")) continue;
            var attached = try client.call("Target.attachToTarget", try self.format("{{\"targetId\":\"{s}\",\"flatten\":true}}", .{target}), "", give_up.default_ms);
            defer attached.deinit();
            return client.post("Page.crash", "{}", attached.result().?.object.get("sessionId").?.string);
        }
        return error.NoSuchTarget;
    }
};
