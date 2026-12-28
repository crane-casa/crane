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
    .{ .path = "/writes", .body = writes, .headers = &.{ .{ "Cross-Origin-Opener-Policy", "same-origin" }, .{ "Cross-Origin-Embedder-Policy", "require-corp" } } },
    .{ .path = "/reads", .body = reads },
    .{ .path = "/written" },
    .{ .path = "/storage-kept" },
    .{ .path = "/storage-lost" },
    .{ .path = "/cookie-kept" },
    .{ .path = "/cookie-lost" },
    .{ .path = "/called" },
    .{ .path = "/held", .hang = true },
    .{ .path = "/loops.js", .content_type = "text/javascript", .body = "onmessage = () => { postMessage(1); while (true); }", .headers = &.{ .{ "Cross-Origin-Opener-Policy", "same-origin" }, .{ "Cross-Origin-Embedder-Policy", "require-corp" } } },
    .{ .path = "/waits.js", .content_type = "text/javascript", .body = "onmessage = () => { postMessage(1); Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0); }", .headers = &.{ .{ "Cross-Origin-Opener-Policy", "same-origin" }, .{ "Cross-Origin-Embedder-Policy", "require-corp" } } },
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
    /// Whose memory it is: a crane that leaves with its process gives nothing back.
    allocator: std.mem.Allocator = testing.allocator,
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
        return self.startAs(way, .apart, dir, url);
    }

    /// `ending`: `with_the_process` is the program's own, whose process ends behind it.
    fn startAs(self: *Crane, way: Way, ending: browser_cli.Ending, dir: []const u8, url: []const u8) !void {
        self.* = .{ .way = way, .allocator = if (ending == .apart) testing.allocator else std.heap.page_allocator };
        const profile = try std.fmt.allocPrint(testing.allocator, "--user-data-dir={s}", .{dir});
        defer testing.allocator.free(profile);
        var bad: []const u8 = "";
        self.options = try crane.parseOptions(switch (way) {
            .daemon => &.{ "--remote-debugging-port=0", "--mcp-port=0", profile, url },
            .mcp => &.{ "--mcp", profile, url },
        }, &bad);
        self.options.user_data_dir = dir;
        self.options.ending = ending;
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
            .daemon => crane.serveDaemon(self.allocator, self.options, .{}, &self.said.writer),
            .mcp => browser_cli.serveMcpStdio(self.allocator, "crane", self.options, &self.said.writer),
        };
    }

    /// One message of the client's.
    fn send(self: *Crane, message: []const u8) !void {
        for ([_][]const u8{ message, "\n" }) |bytes| if (std.c.write(self.client[0], bytes.ptr, bytes.len) != bytes.len) return error.NotSent;
    }

    /// The client closes its end: what crane says until it has ended, all of it. OWNED.
    fn endOfInput(self: *Crane) ![]const u8 {
        _ = std.c.close(self.client[0]);
        self.client[0] = -1;
        self.thread.join();
        // Crane's end of the pipe is this process's stdout still.
        _ = std.c.dup2(self.own[1], 1);
        var said: std.ArrayList(u8) = .empty;
        errdefer said.deinit(testing.allocator);
        var bytes: [4096]u8 = undefined;
        while (true) {
            const n = std.c.read(self.client[1], &bytes, bytes.len);
            if (n <= 0) break;
            try said.appendSlice(testing.allocator, bytes[0..@intCast(n)]);
        }
        try self.ended();
        return said.toOwnedSlice(testing.allocator);
    }

    /// Ask it to end, and wait until it has.
    fn end(self: *Crane, sig: posix.SIG) !void {
        try posix.kill(std.c.getpid(), sig);
        self.thread.join();
        try self.ended();
    }

    fn ended(self: *Crane) !void {
        for (signals, &self.before) |signal, *before| posix.sigaction(signal, before, null);
        defer self.said.deinit();
        if (self.way == .mcp) for (self.own, [_]posix.fd_t{ 0, 1 }) |own, number| {
            _ = std.c.dup2(own, number);
            _ = std.c.close(own);
        };
        if (self.way == .mcp) for (self.client) |fd| if (fd >= 0) {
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

/// Tools' calls that never end by themselves while a test runs: each has a limit of an hour, where the tool takes one. `{s}` is the site.
const endless_calls = [_]struct {
    /// What the call has asked the site for once it waits.
    asks: []const u8,
    tool: []const u8,
    arguments: []const u8,
}{
    .{ .asks = "/called", .tool = "evaluate_script", .arguments = "\"function\":\"() => { " ++ calls_site ++ " while (true); }\"" },
    .{ .asks = "/called", .tool = "evaluate_script", .arguments = "\"function\":\"() => { " ++ calls_site ++ " return new Promise(() => {}); }\"" },
    .{ .asks = "/held", .tool = "evaluate_script", .arguments = "\"function\":\"() => { const x = new XMLHttpRequest(); x.open('GET', '/held', false); x.send(); }\"" },
    .{ .asks = "/called", .tool = "evaluate_script", .arguments = "\"function\":\"() => new Promise(() => { const w = new Worker('/loops.js'); w.onmessage = () => fetch('/called'); w.postMessage(1); })\"" },
    .{ .asks = "/called", .tool = "evaluate_script", .arguments = "\"function\":\"() => new Promise(() => { const w = new Worker('/waits.js'); w.onmessage = () => fetch('/called'); w.postMessage(1); })\"" },
    .{ .asks = "/held", .tool = "navigate_page", .arguments = "\"type\":\"url\",\"url\":\"{s}/held\"" },
};
const calls_site = "const x = new XMLHttpRequest(); x.open('GET', '/called', false); x.send();";

/// `one` serves an MCP client, which has asked for `tool`; the call waits.
fn beginCall(one: *Crane, site: *Site, comptime call: @TypeOf(endless_calls[0])) !void {
    const before = site.count(call.asks);
    try one.send(
        \\{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}
    );
    try one.send(
        \\{"jsonrpc":"2.0","method":"notifications/initialized"}
    );
    const origin = try site.url(testing.allocator, "");
    defer testing.allocator.free(origin);
    const arguments = if (comptime std.mem.indexOf(u8, call.arguments, "{s}") != null) try std.mem.replaceOwned(u8, testing.allocator, call.arguments, "{s}", origin) else try testing.allocator.dupe(u8, call.arguments);
    defer testing.allocator.free(arguments);
    const message = try std.fmt.allocPrint(testing.allocator, "{{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{{\"name\":\"{s}\",\"arguments\":{{\"pageId\":1,\"timeout\":3600000,{s}}}}}}}", .{ call.tool, arguments });
    defer testing.allocator.free(message);
    try one.send(message);
    const deadline: give_up.Deadline = .default();
    while (site.count(call.asks) == before) {
        if (deadline.expired()) return error.CallNeverRan;
        try testing.io.sleep(.fromMilliseconds(5), .awake);
    }
}

/// A crane that an MCP client has over stdin and stdout, on a page that has written.
const Served = struct {
    tmp: testing.TmpDir,
    dir: [:0]const u8,
    site: *Site,
    url: []const u8,
    one: Crane,

    fn start(self: *Served, ending: browser_cli.Ending) !void {
        self.tmp = testing.tmpDir(.{});
        errdefer self.tmp.cleanup();
        self.dir = try self.tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
        errdefer testing.allocator.free(self.dir);
        self.site = try Site.start(testing.allocator, &site_routes);
        errdefer self.site.stop();
        self.url = try self.site.url(testing.allocator, "/writes");
        errdefer testing.allocator.free(self.url);
        try self.one.startAs(.mcp, ending, self.dir, self.url);
        try waitFor(self.site, &.{"/written"});
    }

    fn stop(self: *Served) void {
        testing.allocator.free(self.url);
        self.site.stop();
        testing.allocator.free(self.dir);
        self.tmp.cleanup();
    }
};

test "a tool call whose script never returns does not hold the end of crane --mcp up" {
    if (!devtools.enabled) return error.SkipZigTest;
    // Only the signal can end the call: its own limit is an hour away. Where it does not, crane cuts its end short, and this process with it.
    inline for (endless_calls) |call| {
        errdefer std.debug.print("{s} {s}\n", .{ call.tool, call.arguments });
        var served: Served = undefined;
        try served.start(.apart);
        defer served.stop();
        try beginCall(&served.one, served.site, call);
        try served.one.end(.TERM);
    }
}

test "a script that never returns is stopped once the client of crane --mcp has closed its end, and the call answered" {
    if (!devtools.enabled) return error.SkipZigTest;
    var served: Served = undefined;
    try served.start(.apart);
    defer served.stop();
    try beginCall(&served.one, served.site, endless_calls[0]);
    // What was asked before the end is answered too.
    try served.one.send(
        \\{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"evaluate_script","arguments":{"pageId":1,"function":"() => 6 * 7"}}}
    );
    const said = try served.one.endOfInput();
    defer testing.allocator.free(said);
    errdefer std.debug.print("{s}\n", .{said});
    var lines = std.mem.tokenizeScalar(u8, said, '\n');
    _ = lines.next();
    const stopped = lines.next() orelse return error.NoAnswer;
    try testing.expect(std.mem.indexOf(u8, stopped, "\"id\":2") != null and std.mem.indexOf(u8, stopped, "\"isError\":true") != null);
    const next = lines.next() orelse return error.NoAnswer;
    try testing.expect(std.mem.indexOf(u8, next, "\"id\":3") != null and std.mem.indexOf(u8, next, "42") != null);
}

/// A script that nothing stops: V8 takes every check for a request to stop out of this loop once it has optimized it (GitHub #1613).
/// It has an end minutes away, long behind every end that a test waits for.
const unstoppable_call: @TypeOf(endless_calls[0]) = .{
    .asks = "/called",
    .tool = "evaluate_script",
    .arguments = "\"function\":\"() => { const loop = n => { for (let i = 0; i < n; i++) new Array(100).fill(0); }; for (let i = 0; i < 300; i++) loop(20000); " ++ calls_site ++ " loop(2 ** 30 - 1); }\"",
};

test "a script that nothing stops does not hold the end of crane --mcp up" {
    if (!devtools.enabled) return error.SkipZigTest;
    // Its thread stays in the script when crane has ended, as it does until the program's process has.
    var served: Served = undefined;
    try served.start(.with_the_process);
    defer served.stop();
    try beginCall(&served.one, served.site, unstoppable_call);
    try served.one.end(.TERM);
}

test "a script that nothing stops does not hold crane --mcp up once its client has closed its end, and the call is answered" {
    if (!devtools.enabled) return error.SkipZigTest;
    var served: Served = undefined;
    try served.start(.with_the_process);
    defer served.stop();
    try beginCall(&served.one, served.site, unstoppable_call);
    const said = try served.one.endOfInput();
    defer testing.allocator.free(said);
    errdefer std.debug.print("{s}\n", .{said});
    var lines = std.mem.tokenizeScalar(u8, said, '\n');
    _ = lines.next();
    const answer = lines.next() orelse return error.NoAnswer;
    try testing.expect(std.mem.indexOf(u8, answer, "\"id\":2") != null and std.mem.indexOf(u8, answer, "\"isError\":true") != null);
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
