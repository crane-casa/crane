//! A signal that asks crane to end loses nothing that a page has kept (GitHub #1844).
//!
//! What a page writes to localStorage is in its profile up to five seconds later, a cookie up to thirty: crane's end writes the rest.
//! `crane --mcp` had no end for a signal. SIGTERM is what an MCP client sends to a server that does not end when its stdin closes, and
//! a cookie that a login had just made was gone with it.
//!
//! Each test runs a whole crane in this process, on a profile directory of its own, and sends this process the signal. Where crane has
//! no end for it, the test's process ends by it. A second crane on the directory has a page say what it finds.

const std = @import("std");
const testing = std.testing;
const posix = std.posix;
const crane = @import("crane");
const browser_cli = crane.browser_cli;
const devtools = @import("devtools");
const give_up = @import("give_up");
const cli_fixtures = @import("cli_fixtures");
const Site = @import("md1_site.zig").Site;

/// Said from a task of its own: what the task before it wrote has left the page by then.
const writes =
    \\<!doctype html><script>localStorage.kept = 'yes'; document.cookie = 'kept=yes; max-age=9999'; setTimeout(() => fetch('/written'));</script>
;
const reads =
    \\<!doctype html><script>fetch(localStorage.kept === 'yes' ? '/storage-kept' : '/storage-lost'); fetch(document.cookie === 'kept=yes' ? '/cookie-kept' : '/cookie-lost');</script>
;
const site_routes = [_]@import("md1_site.zig").Route{
    .{ .path = "/writes", .body = writes },
    .{ .path = "/reads", .body = reads },
    .{ .path = "/written" },
    .{ .path = "/storage-kept" },
    .{ .path = "/storage-lost" },
    .{ .path = "/cookie-kept" },
    .{ .path = "/cookie-lost" },
    .{ .path = "/called" },
};

fn waitFor(site: *Site, paths: []const []const u8) !void {
    const deadline: give_up.Deadline = .default();
    while (true) {
        var had: u32 = 0;
        for (paths) |path| had += site.count(path);
        if (had > 0) return;
        if (deadline.expired()) {
            std.debug.print("\nno request for {s} came\n", .{paths[0]});
            return error.PageSaidNothing;
        }
        try testing.io.sleep(.fromMilliseconds(5), .awake);
    }
}

const Way = enum { daemon, mcp };

/// A crane on a thread of this process, as the program runs it.
const Crane = struct {
    way: Way,
    options: crane.Options = .{},
    said: std.Io.Writer.Allocating = .init(testing.allocator),
    thread: std.Thread = undefined,
    code: anyerror!u8 = error.StillRuns,
    /// The client's ends of an MCP server's stdin and stdout, and this process's own meanwhile.
    client: [2]posix.fd_t = .{ -1, -1 },
    own: [2]posix.fd_t = .{ -1, -1 },
    /// What the signals did in this process before.
    before: [signals.len]posix.Sigaction = undefined,

    const signals = [_]posix.SIG{ .INT, .TERM, .HUP };

    fn start(self: *Crane, way: Way, dir: []const u8, url: []const u8) !void {
        self.* = .{ .way = way };
        const profile = try std.fmt.allocPrint(testing.allocator, "--user-data-dir={s}", .{dir});
        defer testing.allocator.free(profile);
        var bad: []const u8 = "";
        self.options = try crane.parseOptions(switch (way) {
            .daemon => &.{ "--remote-debugging-port=0", "--mcp-port=0", profile, url },
            .mcp => &.{ "--mcp", profile, url },
        }, &bad);
        self.options.user_data_dir = dir;
        // A loaded host's end is slow, and no hang.
        self.options.end_limit_ms = 4 * give_up.default_ms;
        if (way == .mcp) {
            var in: [2]posix.fd_t = undefined;
            var out: [2]posix.fd_t = undefined;
            if (std.c.pipe(&in) != 0 or std.c.pipe(&out) != 0) return error.NoPipe;
            for (&self.own, [_]posix.fd_t{ 0, 1 }, [_]posix.fd_t{ in[0], out[1] }) |*own, number, pipe_end| {
                own.* = std.c.dup(number);
                _ = std.c.dup2(pipe_end, number);
                _ = std.c.close(pipe_end);
            }
            self.client = .{ in[1], out[0] };
        }
        // A shell gives a job in the background a SIGINT that is ignored, and nohup a SIGHUP; crane starts as from a terminal.
        const default: posix.Sigaction = .{ .handler = .{ .handler = posix.SIG.DFL }, .mask = posix.sigemptyset(), .flags = 0 };
        for (signals, &self.before) |sig, *before| posix.sigaction(sig, &default, before);
        self.thread = try .spawn(.{}, run, .{self});
    }

    fn run(self: *Crane) void {
        self.code = switch (self.way) {
            .daemon => crane.serveDaemon(testing.allocator, self.options, .{}, &self.said.writer),
            .mcp => browser_cli.serveMcpStdio(testing.allocator, "crane", self.options, &self.said.writer),
        };
    }

    /// One message of the client's.
    fn send(self: *Crane, message: []const u8) !void {
        for ([_][]const u8{ message, "\n" }) |bytes| if (std.c.write(self.client[0], bytes.ptr, bytes.len) != bytes.len) return error.NotSent;
    }

    /// Ask it to end, and wait until it has.
    fn end(self: *Crane, sig: posix.SIG) !void {
        try posix.kill(std.c.getpid(), sig);
        self.thread.join();
        for (signals, &self.before) |signal, *before| posix.sigaction(signal, before, null);
        defer self.said.deinit();
        if (self.way == .mcp) for (self.own, [_]posix.fd_t{ 0, 1 }) |own, number| {
            _ = std.c.dup2(own, number);
            _ = std.c.close(own);
        };
        if (self.way == .mcp) for (self.client) |fd| {
            _ = std.c.close(fd);
        };
        errdefer std.debug.print("\ncrane said:\n{s}\n", .{self.said.written()});
        try testing.expectEqual(@as(u8, 0), try self.code);
    }
};

/// A page has just written, and the signal comes.
fn keepsWhatPagesKept(way: Way, sig: posix.SIG) !void {
    if (!devtools.enabled) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(dir);
    const site = try Site.start(testing.allocator, &site_routes);
    defer site.stop();
    const one_url = try site.url(testing.allocator, "/writes");
    defer testing.allocator.free(one_url);
    const other_url = try site.url(testing.allocator, "/reads");
    defer testing.allocator.free(other_url);

    var one: Crane = undefined;
    try one.start(way, dir, one_url);
    try waitFor(site, &.{"/written"});
    try one.end(sig);

    var other: Crane = undefined;
    try other.start(.daemon, dir, other_url);
    try waitFor(site, &.{ "/storage-kept", "/storage-lost" });
    try waitFor(site, &.{ "/cookie-kept", "/cookie-lost" });
    try other.end(.TERM);
    try testing.expectEqual(@as(u32, 1), site.count("/storage-kept"));
    try testing.expectEqual(@as(u32, 1), site.count("/cookie-kept"));
}

test "crane --mcp that SIGTERM ends has kept what its page wrote last" {
    try keepsWhatPagesKept(.mcp, .TERM);
}

test "crane --mcp that SIGINT ends has kept what its page wrote last" {
    try keepsWhatPagesKept(.mcp, .INT);
}

test "crane --mcp that SIGHUP ends has kept what its page wrote last" {
    try keepsWhatPagesKept(.mcp, .HUP);
}

test "crane that SIGHUP ends has kept what its page wrote last, as one that SIGTERM or SIGINT ends" {
    for ([_]posix.SIG{ .TERM, .INT, .HUP }) |sig| try keepsWhatPagesKept(.daemon, sig);
}

test "a tool call whose script never returns does not hold the end of crane --mcp up" {
    if (!devtools.enabled) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(dir);
    const site = try Site.start(testing.allocator, &site_routes);
    defer site.stop();
    const url = try site.url(testing.allocator, "/writes");
    defer testing.allocator.free(url);

    var one: Crane = undefined;
    try one.start(.mcp, dir, url);
    try waitFor(site, &.{"/written"});
    try one.send(
        \\{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}
    );
    try one.send(
        \\{"jsonrpc":"2.0","method":"notifications/initialized"}
    );
    try one.send(
        \\{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"evaluate_script","arguments":{"pageId":1,"function":"() => { const x = new XMLHttpRequest(); x.open('GET', '/called', false); x.send(); while (true); }"}}}
    );
    try waitFor(site, &.{"/called"});
    try one.end(.TERM);
}

/// The program that ends when it is asked to (end_fixture.zig), and what it has said.
const Asked = struct {
    child: std.process.Child,
    said: std.ArrayList(u8) = .empty,

    fn start(how: []const u8) !Asked {
        return .{ .child = try std.process.spawn(testing.io, .{ .argv = &.{ cli_fixtures.end_fixture, how }, .stdin = .ignore, .stdout = .pipe, .stderr = .pipe }) };
    }

    fn deinit(self: *Asked) void {
        self.child.kill(testing.io);
        self.said.deinit(testing.allocator);
    }

    fn signal(self: *Asked, sig: posix.SIG) !void {
        try posix.kill(self.child.id.?, sig);
    }

    /// Read on until all that it said is `text`.
    fn expectSaid(self: *Asked, text: []const u8) !void {
        while (self.said.items.len < text.len) {
            var bytes: [64]u8 = undefined;
            const n = std.c.read(self.child.stdout.?.handle, &bytes, @min(bytes.len, text.len - self.said.items.len));
            if (n <= 0) break;
            try self.said.appendSlice(testing.allocator, bytes[0..@intCast(n)]);
        }
        try testing.expectEqualStrings(text, self.said.items);
    }

    /// How it ended, and the last of what it said on stderr.
    fn wait(self: *Asked, stderr: *std.ArrayList(u8)) !std.process.Child.Term {
        while (true) {
            var bytes: [256]u8 = undefined;
            const n = std.c.read(self.child.stderr.?.handle, &bytes, bytes.len);
            if (n <= 0) break;
            try stderr.appendSlice(testing.allocator, bytes[0..@intCast(n)]);
        }
        return self.child.wait(testing.io);
    }
};

test "a second signal of the same kind ends crane at once, one of another kind asks for the same end again" {
    var one: Asked = try .start("never");
    defer one.deinit();
    try one.expectSaid("ready\n");
    try one.signal(.INT);
    try one.expectSaid("ready\nheard\nasked by SIGINT\n");
    try one.signal(.TERM);
    try one.expectSaid("ready\nheard\nasked by SIGINT\nheard\n");
    try one.signal(.INT);
    var stderr: std.ArrayList(u8) = .empty;
    defer stderr.deinit(testing.allocator);
    try testing.expectEqual(std.process.Child.Term{ .signal = .INT }, try one.wait(&stderr));
}

test "an end that takes longer than its limit is cut short, says so, and is one by the signal" {
    var one: Asked = try .start("at-the-limit");
    defer one.deinit();
    try one.expectSaid("ready\n");
    try one.signal(.TERM);
    var stderr: std.ArrayList(u8) = .empty;
    defer stderr.deinit(testing.allocator);
    try testing.expectEqual(std.process.Child.Term{ .signal = .TERM }, try one.wait(&stderr));
    try testing.expectEqualStrings("crane: its end took longer than 1 s and is cut short: what its pages kept last may be lost\n", stderr.items);
}

test "an end in order has status 0, and a crane that nohup started hears of no hangup" {
    for ([_][]const u8{ "in-order", "past-a-hangup" }, [_][]const posix.SIG{ &.{.HUP}, &.{ .HUP, .TERM } }, [_][]const u8{ "HUP", "TERM" }) |how, signals, asked_by| {
        var one: Asked = try .start(how);
        defer one.deinit();
        try one.expectSaid("ready\n");
        for (signals) |sig| try one.signal(sig);
        const text = try std.fmt.allocPrint(testing.allocator, "ready\nheard\nasked by SIG{s}\nended in order\n", .{asked_by});
        defer testing.allocator.free(text);
        try one.expectSaid(text);
        var stderr: std.ArrayList(u8) = .empty;
        defer stderr.deinit(testing.allocator);
        try testing.expectEqual(std.process.Child.Term{ .exited = 0 }, try one.wait(&stderr));
    }
}
