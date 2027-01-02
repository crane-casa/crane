//! A page session over a site of its own, and the events that it hears, a line
//! each in the form of the probe that asked Chrome
//! (wpt-results/lanes/str652/*-evidence/chrome160-*.txt): a loader's, a
//! frame's and a context's ids are the names L1, F1 and C1 in the order they
//! come. For tests that compare the two (str652_restore_events_test.zig,
//! str652_frame_events_test.zig).

const std = @import("std");
const platform = @import("platform");
const testing = std.testing;
const give_up = @import("give_up");
const Allocator = std.mem.Allocator;
const browser_mod = @import("browser");
const devtools = @import("devtools");
const dom = @import("dom");
const interfaces = @import("interfaces");
const cdp = @import("cdp_client.zig");
const replay = @import("cdpr_replay.zig");
const page_ways = @import("page_ways.zig");
const page_look = @import("root").page_look;
const LoopbackListener = @import("loopback_listener").LoopbackListener;

// ============================================================================
// The pages
// ============================================================================

/// The probe's page: it says when it runs, is shown and is left.
pub fn markup(comptime name: []const u8, comptime more: []const u8) []const u8 {
    return "<!doctype html><title>" ++ name ++ "</title><script>console.log('" ++ name ++ " runs');" ++
        "addEventListener('pageshow', e => console.log('" ++ name ++ " pageshow', e.persisted));" ++
        "addEventListener('pagehide', e => console.log('" ++ name ++ " pagehide', e.persisted));</script><p>" ++ name ++ "</p>" ++ more;
}

/// One page of a site.
pub const Page = struct { []const u8, []const u8, []const u8 };

/// The body of a page that says what its request was: it answers with the
/// request's own head.
pub const echo = "the head of the request";

/// The body of a page that there is none of: its answer is a 204.
pub const nothing = "no document";

/// The body of an address that a WebSocket connects to: the socket gets one message, the head of its own handshake, and ends (`holdHalf`: once `letGo` is called).
pub const socket = "the head of a socket's handshake";

/// The first header line of a page whose status is no 200: `status_line ++ "404 Not Found\r\n"`.
pub const status_line = "X-Status: ";

/// The header line of a page that the site is asked for again when somebody goes back to it, as a test wants it that holds that answer, or counts it: a page
/// that is not kept comes from the HTTP cache then, whatever its age (GitHub #2214), but this answer matches no other request (RFC 9111 section 4.1).
pub const asked_again = "Vary: *\r\n";

/// The header lines of a page that the cache asks about before it gives it again, and that is never another one: the site answers 304.
pub const unchanged = "ETag: \"unchanged\"\r\nCache-Control: no-cache\r\n";
const not_modified = "HTTP/1.1 304 Not Modified\r\n" ++ unchanged ++ "Connection: close\r\n\r\n";
/// How long that answer's head is.
pub const not_modified_head = not_modified.len;

/// The header lines of a page that the site gives to "user" with the password "right" alone, and to anybody else as a 401 without a body.
pub const for_the_user = "WWW-Authenticate: Basic realm=\"the site\"\r\n";

/// The value of `head`'s header `name`: a request's, as an `echo` page has it.
pub fn header(head: []const u8, name: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, head, '\n');
    _ = lines.next();
    while (lines.next()) |line| {
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        if (std.ascii.eqlIgnoreCase(line[0..colon], name)) return std.mem.trim(u8, line[colon + 1 ..], " \r");
    }
    return null;
}

/// `head`, a request as the server got it, has one line of `name`, with `value`; null: it has none.
pub fn expectHeader(head: []const u8, name: []const u8, value: ?[]const u8) !void {
    errdefer std.debug.print("the header {s} of\n{s}\n", .{ name, head });
    try std.testing.expectEqualDeep(value, header(head, name));
    var count: usize = 0;
    var lines = std.mem.splitScalar(u8, head, '\n');
    while (lines.next()) |line| {
        if (line.len > name.len and line[name.len] == ':' and std.ascii.startsWithIgnoreCase(line, name)) count += 1;
    }
    try std.testing.expectEqual(@intFromBool(value != null), count);
}

/// A loopback server of `pages` - path, body and more header lines, each
/// ended "\r\n", a redirect's first `Location:` - each request on a thread
/// of its own with `Connection: close` (cdp450_site.zig's shape).
pub const Site = struct {
    allocator: Allocator,
    pages: []const Page,
    /// What was asked for, in order: a line each, the path, the cache's headers
    /// and `x-from`, a test's own.
    asked: std.ArrayListUnmanaged(u8) = .empty,
    /// Of these headers, where a test wants more of each request: behind its path its method, those that it has, and its body.
    /// Set before anything is asked for.
    tells: ?[]const []const u8 = null,
    /// The page whose answer waits (`hold`), one beside it (`holdToo`), and how many
    /// requests do.
    held: ?[]const u8 = null,
    held_too: ?[]const u8 = null,
    waiting: u32 = 0,
    /// The page whose answer stops in the middle of its body (`holdHalf`), and whether it
    /// ends there.
    halved: ?[]const u8 = null,
    cut: bool = false,
    /// How long every answer takes, for a test that must not count on a quick one.
    takes_ms: std.atomic.Value(u32) = .init(0),
    lock: std.Io.Mutex = .init,
    listener: LoopbackListener,
    thread: ?std.Thread = null,
    active: std.atomic.Value(u32) = .init(0),
    /// Connections that were made, whether anything was asked on them or not.
    connections: std.atomic.Value(u32) = .init(0),

    pub fn start(allocator: Allocator, pages: []const Page) !*Site {
        const self = try allocator.create(Site);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .pages = pages, .listener = try LoopbackListener.open(.{}) };
        errdefer self.listener.close();
        self.thread = try std.Thread.spawn(.{}, serve, .{self});
        return self;
    }

    pub fn stop(self: *Site) void {
        self.letGo();
        self.listener.stop();
        self.thread.?.join();
        self.listener.close();
        while (self.active.load(.acquire) != 0) std.Thread.yield() catch {};
        self.asked.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    fn serve(self: *Site) void {
        while (self.listener.accept()) |stream| {
            _ = self.connections.fetchAdd(1, .acq_rel);
            _ = self.active.fetchAdd(1, .acq_rel);
            const thread = std.Thread.spawn(.{}, answerAndClose, .{ self, stream }) catch {
                _ = self.active.fetchSub(1, .acq_rel);
                stream.close(std.testing.io);
                continue;
            };
            thread.detach();
        }
    }

    fn answerAndClose(self: *Site, stream: std.Io.net.Stream) void {
        defer _ = self.active.fetchSub(1, .acq_rel);
        defer stream.close(std.testing.io);
        self.answer(stream) catch {};
    }

    fn answer(self: *Site, stream: std.Io.net.Stream) !void {
        // (No head that a test asks with is longer.)
        const input = try self.allocator.alloc(u8, 96 * 1024);
        defer self.allocator.free(input);
        var reader = stream.reader(std.testing.io, input);
        while (std.mem.indexOf(u8, reader.interface.buffered(), "\r\n\r\n") == null) try reader.interface.fillMore();
        const head_len = std.mem.indexOf(u8, reader.interface.buffered(), "\r\n\r\n").? + 4;
        const head = try self.allocator.dupe(u8, reader.interface.buffered()[0..head_len]);
        defer self.allocator.free(head);
        // A request's body, before the answer, however long: nobody reads it but `tells`.
        const body_len = try std.fmt.parseInt(usize, header(head, "Content-Length") orelse "0", 10);
        reader.interface.toss(head_len);
        const sent = if (self.tells != null) try reader.interface.readAllocAll(self.allocator, body_len) else none: {
            try reader.interface.discardAll(body_len);
            break :none "";
        };
        defer if (self.tells != null) self.allocator.free(sent);
        var parts = std.mem.tokenizeScalar(u8, head[0..std.mem.indexOf(u8, head, "\r\n").?], ' ');
        const method = parts.next() orelse return;
        const target = parts.next() orelse return;
        const path = if (std.mem.indexOfScalar(u8, target, '?')) |q| target[0..q] else target;
        try self.note(target, head, method, sent);
        self.waitFor(path);
        const takes = self.takes_ms.load(.acquire);
        if (takes != 0) std.Io.sleep(std.testing.io, .fromMilliseconds(takes), .awake) catch {};
        var output: [2048]u8 = undefined;
        var writer = stream.writer(std.testing.io, &output);
        const out = &writer.interface;
        for (self.pages) |page| if (std.mem.eql(u8, page[0], path)) {
            if (std.mem.indexOf(u8, page[1], own_request)) |at| {
                // A page that says which request it answers, whatever the order that they came in.
                const line = try self.lineOf(target, head);
                defer self.allocator.free(line);
                try out.print("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: {d}\r\n{s}Connection: close\r\n\r\n{s}{s}{s}", .{ page[1].len - own_request.len + line.len, page[2], page[1][0..at], line, page[1][at + own_request.len ..] });
                return out.flush();
            }
            if (std.mem.eql(u8, page[1], nothing)) {
                try out.writeAll("HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n");
                return out.flush();
            }
            if (std.mem.eql(u8, page[1], socket)) {
                try answerSocket(out, head);
                while (self.isHalved(path) != null) std.Io.sleep(std.testing.io, .fromMilliseconds(1), .awake) catch {};
                return;
            }
            if (std.mem.eql(u8, page[2], unchanged) and header(head, "If-None-Match") != null) {
                try out.writeAll(not_modified);
                return out.flush();
            }
            if (std.mem.eql(u8, page[2], for_the_user) and !std.mem.eql(u8, header(head, "Authorization") orelse "", "Basic dXNlcjpyaWdodA==")) {
                try out.writeAll("HTTP/1.1 401 Unauthorized\r\nContent-Type: text/plain\r\nContent-Length: 0\r\n" ++ for_the_user ++ "Connection: close\r\n\r\n");
                return out.flush();
            }
            const body = if (std.mem.eql(u8, page[1], echo)) head else page[1];
            const status = if (std.mem.startsWith(u8, page[2], status_line)) page[2][status_line.len..std.mem.indexOfScalar(u8, page[2], '\r').?] else if (std.mem.startsWith(u8, page[2], "Location: ")) "302 Found" else "200 OK";
            const half = body.len / 2;
            // Asked before the first byte goes: from there on a client is told of the answer, and the test may let it go at any moment (GitHub #2203).
            const halved = self.isHalved(path);
            try out.print("HTTP/1.1 {s}\r\n", .{status});
            if (!std.mem.startsWith(u8, page[2], "Content-Type: ")) try out.print("Content-Type: {s}\r\n", .{if (std.mem.endsWith(u8, path, ".js")) "text/javascript" else "text/html"});
            try out.print("Content-Length: {d}\r\n{s}Connection: close\r\n\r\n{s}", .{ body.len, page[2], body[0..half] });
            if (halved) |end| {
                try out.flush();
                while (self.isHalved(path) != null) std.Io.sleep(std.testing.io, .fromMilliseconds(1), .awake) catch {};
                if (end == .cut) return;
            }
            try out.writeAll(body[half..]);
            return out.flush();
        };
        // No error for a favicon: a failed resource is a Log entry.
        try out.writeAll(if (std.mem.eql(u8, path, "/favicon.ico")) "HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n" else "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        return out.flush();
    }

    /// RFC 6455 4.2.2, step 5.4, and one text frame (5.2) of up to 65,535 bytes.
    fn answerSocket(out: *std.Io.Writer, head: []const u8) !void {
        var hash = std.crypto.hash.Sha1.init(.{});
        hash.update(header(head, "Sec-WebSocket-Key") orelse return);
        hash.update("258EAFA5-E914-47DA-95CA-C5AB0DC85B11");
        var digest: [20]u8 = undefined;
        hash.final(&digest);
        var encoded: [28]u8 = undefined;
        try out.print("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {s}\r\n\r\n", .{std.base64.standard.Encoder.encode(&encoded, &digest)});
        try out.writeAll(&.{ 0x81, 126 });
        try out.writeInt(u16, @intCast(head.len), .big);
        try out.writeAll(head);
        return out.flush();
    }

    /// In a page's markup: the line that `asked` has of the request that it
    /// answers.
    pub const own_request = "%request%";

    fn note(self: *Site, target: []const u8, head: []const u8, method: []const u8, sent: []const u8) !void {
        if (std.mem.eql(u8, target, "/favicon.ico")) return;
        const line = try self.lineOf(target, head);
        defer self.allocator.free(line);
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        try self.asked.appendSlice(self.allocator, line);
        if (self.tells) |names| {
            try self.asked.print(self.allocator, " {s}", .{method});
            for (names) |name| if (header(head, name)) |value| try self.asked.print(self.allocator, " {s}: {s}", .{ name, value });
            if (sent.len != 0) try self.asked.print(self.allocator, " {s}", .{sent});
        }
        try self.asked.append(self.allocator, '\n');
    }

    /// The path and the cache's headers of a request. Caller frees.
    fn lineOf(self: *Site, target: []const u8, head: []const u8) ![]u8 {
        var out: std.ArrayListUnmanaged(u8) = .empty;
        errdefer out.deinit(self.allocator);
        try out.appendSlice(self.allocator, target);
        var lines = std.mem.splitSequence(u8, head, "\r\n");
        while (lines.next()) |line| for ([_][]const u8{ "cache-control: ", "pragma: ", "if-none-match: ", "x-from: " }) |name| {
            if (std.ascii.startsWithIgnoreCase(line, name)) try out.print(self.allocator, " {s}{s}", .{ name, line[name.len..] });
        };
        return out.toOwnedSlice(self.allocator);
    }

    /// From now on a request for `path` is answered once `letGo` is called.
    /// `path` is BORROWED until then.
    pub fn hold(self: *Site, path: []const u8) void {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        self.held = path;
    }

    pub fn letGo(self: *Site) void {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        self.held = null;
        self.held_too = null;
        self.halved = null;
    }

    /// `hold` for a second page: which of the two comes first is the test's to say
    /// (`letGoOf`). `path` is BORROWED until then.
    pub fn holdToo(self: *Site, path: []const u8) void {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        self.held_too = path;
    }

    /// `letGo` for `path` alone, which is held.
    pub fn letGoOf(self: *Site, path: []const u8) void {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        for ([_]*?[]const u8{ &self.held, &self.held_too }) |held| {
            if (std.mem.eql(u8, held.* orelse continue, path)) held.* = null;
        }
    }

    /// From now on an answer for `path` has half of its body, and the rest once `letGo` is
    /// called - or, with `cut`, ends there then. `path` is BORROWED until then.
    pub fn holdHalf(self: *Site, path: []const u8, cut: bool) void {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        self.halved = path;
        self.cut = cut;
    }

    /// How an answer for `path` that stops in the middle of its body goes on; null: it does not stop.
    fn isHalved(self: *Site, path: []const u8) ?enum { rest, cut } {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        if (!std.mem.eql(u8, self.halved orelse return null, path)) return null;
        return if (self.cut) .cut else .rest;
    }

    /// Until a request waits for its answer. False when none came.
    pub fn awaitHeld(self: *Site) bool {
        const waiting = give_up.Deadline.default();
        while (waiting.on("a request to wait for its answer")) {
            if (self.holds(null)) return true;
            std.Io.sleep(std.testing.io, .fromMilliseconds(1), .awake) catch {};
        }
        return false;
    }

    /// Until `path` was asked for, since the last `takeAsked`. False when it was
    /// not.
    pub fn awaitAsked(self: *Site, path: []const u8) bool {
        return self.awaitNoted(path, true);
    }

    /// `awaitAsked`, for one of whose requests `asked` has just this line.
    pub fn awaitLine(self: *Site, line: []const u8) bool {
        return self.awaitNoted(line, false);
    }

    fn awaitNoted(self: *Site, wanted: []const u8, is_path: bool) bool {
        const waiting = give_up.Deadline.default();
        while (waiting.on(wanted)) {
            if (self.wasNoted(wanted, is_path)) return true;
            std.Io.sleep(std.testing.io, .fromMilliseconds(1), .awake) catch {};
        }
        return false;
    }

    fn wasNoted(self: *Site, wanted: []const u8, is_path: bool) bool {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        var lines = std.mem.tokenizeScalar(u8, self.asked.items, '\n');
        while (lines.next()) |line| {
            const have = if (is_path) line[0 .. std.mem.indexOfScalar(u8, line, ' ') orelse line.len] else line;
            if (std.mem.eql(u8, have, wanted)) return true;
        }
        return false;
    }

    /// Whether `path` is held; with none, whether a request waits.
    fn holds(self: *Site, path: ?[]const u8) bool {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        const asked_for = path orelse return self.waiting > 0;
        for ([_]?[]const u8{ self.held, self.held_too }) |held| if (std.mem.eql(u8, held orelse continue, asked_for)) return true;
        return false;
    }

    fn waitFor(self: *Site, path: []const u8) void {
        if (!self.holds(path)) return;
        self.count(1);
        defer self.count(-1);
        while (self.holds(path)) std.Io.sleep(std.testing.io, .fromMilliseconds(1), .awake) catch {};
    }

    fn count(self: *Site, by: i32) void {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        self.waiting = @intCast(@as(i32, @intCast(self.waiting)) + by);
    }

    /// What was asked for since the last call. OWNED (`allocator`).
    pub fn takeAsked(self: *Site, allocator: Allocator) ![]u8 {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        defer self.asked.clearRetainingCapacity();
        return allocator.dupe(u8, self.asked.items);
    }
};

// ============================================================================
// A page session and what it hears
// ============================================================================

pub const memory_limit = 24 * 1024 * 1024;

pub const ServerOptions = @FieldType(devtools.Server, "options");

/// Whether each page has a process of its own (`Fixture.own_processes`; GitHub #691): a client is told the same in both forms.
pub const forms: []const bool = if (platform.capabilities.page_processes == .unsupported) &.{false} else &.{ false, true };

/// A Browser with one tab, the remote end on it - with room for the renderer
/// that a crashed tab is loaded again in - a client, and a session on the tab.
pub const Fixture = struct {
    /// Whether the Browser shares its Profile with every renderer of its context; else it
    /// has its state alone, as an embedder's that gives none.
    shares: bool = true,
    /// Each page has a process of its own (GitHub #691): the server's pages, and none of `host`. Null: as the run has them (`inProcesses`). On a
    /// platform without such processes `start` skips the test that asks for them.
    own_processes: ?bool = null,
    /// The server's options of the same names.
    unread_limit: ?usize = null,
    /// How long a page that closes has for its handlers: a test whose handlers all return gives them as long as it waits itself, for a machine that is busy.
    close_wait_ms: ?i64 = null,
    /// How long a page has that its client takes elsewhere (page_ways.zig).
    limits: page_ways.Limits = .{},
    /// Who stands between the browser and the first page's process, with `own_processes`.
    between: ?devtools.remote_renderer.Program.Between = null,
    /// How many threads, or processes, the pages may have. A page that stands in a dialog has every other of its thread stand too.
    renderer_limit: u32 = 2,
    pipe: ?ServerOptions.Pipe = null,
    /// The browser's window, as its command line has it.
    first_window: ServerOptions.Window = .{},
    /// The server's own, over `gpa`'s, for a test that has it wait where it takes memory.
    server_allocator: ?std.mem.Allocator = null,
    gpa: replay.LeakChecked = .init,
    arena_state: std.heap.ArenaAllocator = undefined,
    site: *Site = undefined,
    profile: *browser_mod.Profile = undefined,
    /// The Browser that the pages are in, but for `own_processes`: `browserHost`.
    host: *browser_mod.BrowserHost = undefined,
    /// The number of the first tab in its Browser.
    tab: browser_mod.Browser.TabId = 0,
    /// With `own_processes`: who looks into the pages.
    looker: *page_look.Looker = undefined,
    page_arguments: [2][]const u8 = undefined,
    server: *devtools.Server = undefined,
    client: *cdp.Client = undefined,
    rec: replay.Recorder = undefined,
    origin: []const u8 = "",
    target: []const u8 = "",
    session: []const u8 = "",
    /// How much of the log `heard` has told.
    told: usize = 0,
    /// A loader's, a frame's and a context's ids as they are first told: L1,
    /// L2; F1; C1.
    names: std.StringArrayHashMapUnmanaged([]const u8) = .empty,

    pub fn start(self: *Fixture, config: browser_mod.BrowserConfig, pages: []const Page) !void {
        // Asked here, for every test that wants them: one that did not ask itself ended its process in a build without them (GitHub #2484).
        if (comptime platform.capabilities.page_processes == .unsupported) if (self.inProcesses()) return error.SkipZigTest;
        // (What the pages of several processes share is their Profile's.)
        if (self.inProcesses() and !self.shares) return error.SkipZigTest;
        const allocator = self.gpa.allocator();
        self.arena_state = .init(allocator);
        errdefer self.arena_state.deinit();
        self.site = try Site.start(allocator, pages);
        errdefer self.site.stop();
        self.profile = try browser_mod.Profile.create(allocator, .{ .third_party_storage_partitioning = config.third_party_storage_partitioning });
        errdefer self.profile.release();
        var own = config;
        if (self.shares) own.profile = self.profile;
        if (@hasField(browser_mod.BrowserConfig, "busy_ms")) @field(own, "busy_ms") = @intCast(self.limits.busy_ms);
        self.host = try browser_mod.BrowserHost.start(allocator, own);
        errdefer self.host.stop();
        self.tab = try self.host.createTab(.{});
        var options: ServerOptions = .{ .port = 0, .pipe = self.pipe, .default_host = if (self.inProcesses()) null else self.host, .default_profile = if (self.shares) self.profile else null, .renderer_limit = self.renderer_limit, .first_window = self.first_window, .context_config = config };
        if (self.inProcesses()) {
            self.looker = try .start(allocator);
            self.page_arguments = .{ devtools.renderer_process.argument, self.looker.told };
            options.page_processes = if (self.between) |between| page_ways.startedBehind(between, .{ .arguments = &self.page_arguments }) else page_ways.program(true, .{ .arguments = &self.page_arguments });
        }
        errdefer if (self.inProcesses()) self.looker.stop();
        if (@hasField(ServerOptions, "unread_limit")) if (self.unread_limit) |limit| {
            @field(options, "unread_limit") = limit;
        };
        self.limits.put(&options);
        if (self.close_wait_ms) |wait| {
            options.close_wait_ms = wait;
            // What its handlers send has as long to leave.
            if (@hasField(browser_mod.BrowserConfig, "send_wait_ms")) @field(options.context_config, "send_wait_ms") = @intCast(wait);
        }
        self.server = try devtools.Server.start(self.server_allocator orelse allocator, options);
        errdefer self.server.stop();
        const arena = self.arena_state.allocator();
        self.client = try cdp.Client.openWebSocket(allocator, self.server.port, try std.fmt.allocPrint(arena, "/devtools/browser/{s}", .{self.server.browser_id.slice()}), null);
        errdefer self.client.close();
        self.rec = .init(allocator, self.client);
        self.origin = try std.fmt.allocPrint(arena, "http://127.0.0.1:{d}", .{self.site.listener.port()});
        if (self.inProcesses()) _ = try self.rec.result(try self.rec.send("Target.createTarget", "{\"url\":\"about:blank\"}", ""));
        const targets = try self.rec.result(try self.rec.send("Target.getTargets", "{}", ""));
        for (targets.object.get("targetInfos").?.array.items) |info| {
            if (std.mem.eql(u8, info.object.get("type").?.string, "page")) self.target = info.object.get("targetId").?.string;
        }
        if (self.inProcesses()) self.tab = devtools.ids.parseFrameId(self.target).?.navigable_id;
        self.session = try self.attach();
    }

    pub fn inProcesses(self: *const Fixture) bool {
        return self.own_processes orelse (page_ways.ofFixtures() == .processes);
    }

    pub fn attach(self: *Fixture) ![]const u8 {
        const arena = self.arena_state.allocator();
        const attached = try self.rec.result(try self.rec.send("Target.attachToTarget", try std.fmt.allocPrint(arena, "{{\"targetId\":\"{s}\",\"flatten\":true}}", .{self.target}), ""));
        return arena.dupe(u8, attached.object.get("sessionId").?.string);
    }

    pub fn stop(self: *Fixture) void {
        self.rec.deinit();
        self.client.close();
        self.server.stop();
        if (self.inProcesses()) self.looker.stop();
        self.host.stop();
        self.profile.release();
        self.site.stop();
        self.arena_state.deinit();
        testing.expect(self.gpa.deinit() == .ok) catch @panic("leak");
    }

    /// `method`'s result on the session.
    pub fn call(self: *Fixture, method: []const u8, params: []const u8) !std.json.Value {
        return self.rec.result(try self.rec.send(method, params, self.session));
    }

    /// The domains of the probe's session.
    pub fn enable(self: *Fixture) !void {
        for ([_][]const u8{ "Page.enable", "Runtime.enable" }) |method| _ = try self.call(method, "{}");
        _ = try self.call("Page.setLifecycleEventsEnabled", "{\"enabled\":true}");
        try self.skip();
        // The first page's are the first that a test names.
        self.names.clearRetainingCapacity();
    }

    pub fn evaluate(self: *Fixture, expression: []const u8) ![]const u8 {
        const arena = self.arena_state.allocator();
        const answer = try self.call("Runtime.evaluate", try std.fmt.allocPrint(arena, "{{\"expression\":{f},\"returnByValue\":true}}", .{std.json.fmt(expression, .{})}));
        if (cdp.at(answer, "exceptionDetails")) |details| {
            std.debug.print("{s}: {f}\n", .{ expression, std.json.fmt(details, .{}) });
            return error.ScriptThrew;
        }
        return arena.dupe(u8, cdp.stringAt(answer, "result.value") orelse "");
    }

    /// Run `expression` and wait until the tab has stopped loading.
    pub fn run(self: *Fixture, expression: []const u8) !void {
        _ = try self.evaluate(expression);
        try self.settle();
    }

    pub fn navigate(self: *Fixture, to: []const u8) !void {
        const arena = self.arena_state.allocator();
        const url = if (to[0] == '/') try std.fmt.allocPrint(arena, "{s}{s}", .{ self.origin, to }) else to;
        _ = try self.call("Page.navigate", try std.fmt.allocPrint(arena, "{{\"url\":\"{s}\"}}", .{url}));
        try self.settle();
    }

    /// Read until the tab is at rest (`Rest`), and what its load left to be done is
    /// done: a task of the page's own, after a timer's, comes behind it. What the
    /// client is told of all that is in the log then. A page that goes on by timers
    /// of its own is waited for by what it does.
    pub fn settle(self: *Fixture) !void {
        const waiting: give_up.Deadline = .default();
        while (waiting.on("the tab to come to rest")) {
            // The document that it runs in may go meanwhile: again.
            if (try self.atRest() and try self.turns() and try self.atRest()) {
                _ = try self.turns();
                return;
            }
            std.Io.sleep(std.testing.io, .fromMilliseconds(1), .awake) catch {};
        }
        return error.NeverSettled;
    }

    /// Whether the page ran two timers of its own, one after the other.
    fn turns(self: *Fixture) !bool {
        const id = try self.rec.send("Runtime.evaluate", "{\"expression\":\"new Promise(done => setTimeout(() => setTimeout(done)))\",\"awaitPromise\":true}", self.session);
        return cdp.at(self.rec.at(try self.rec.awaitResponse(id)), "result.result") != null;
    }

    fn atRest(self: *Fixture) !bool {
        var rest: Rest = .{ .tab = self.tab };
        try self.inside(&rest, Rest.look);
        return rest.is;
    }

    /// `function` runs on `context`, plain data, on the thread of the Browser that the first tab's page is in.
    pub fn inside(self: *Fixture, context: anytype, function: *const fn (?*anyopaque, *browser_mod.Browser) void) !void {
        if (!self.inProcesses()) return self.host.call(context, function);
        return self.looker.look(try self.processOf(self.target), context, function);
    }

    /// The system's number of the process that the page of `target` is in.
    pub fn processOf(self: *Fixture, target: []const u8) !i64 {
        const Ask = struct {
            target: []const u8,
            found: ?i64 = null,
            is_over: std.Io.Event = .unset,

            const Self = @This();
            const Task = struct {
                ask: *Self,

                pub fn run(task: *const Task, server: *devtools.Server) void {
                    for (server.target_list.items) |t| if (t.type == .page and t.id.eql(task.ask.target)) if (t.context.side.remote) |remote| {
                        task.ask.found = remote.processId();
                    };
                    task.ask.is_over.set(testing.io);
                }
            };
        };
        var ask: Ask = .{ .target = target };
        if (!self.server.postTask(Ask.Task, .{ .ask = &ask })) return error.OutOfMemory;
        ask.is_over.waitUncancelable(testing.io);
        return ask.found orelse error.NoProcess;
    }

    /// The Browser that the pages are in, for a test that does more than look: skipped where they are in processes.
    pub fn browserHost(self: *const Fixture) !*browser_mod.BrowserHost {
        return page_ways.inside(browser_mod.BrowserHost, if (self.inProcesses()) null else self.host);
    }

    // ------------------------------------------------------------------------

    /// What came so far is told: its ids have their names, and nothing of it
    /// is in the next `expectHeard`.
    pub fn skip(self: *Fixture) !void {
        _ = try self.heard(.{});
    }

    pub const Only = struct {
        /// The events whose lines begin with one of these, or every one. A page's
        /// icon that is still loading when the page is left ends as
        /// `loadingFailed Other`, or not: name `loadingFailed Document`.
        methods: []const []const u8 = &.{},
        /// The session, or the fixture's.
        session: ?[]const u8 = null,
    };

    /// The events since the last call, a line each, as the probe writes them.
    pub fn heard(self: *Fixture, only: Only) ![]const u8 {
        const arena = self.arena_state.allocator();
        var out: std.ArrayList(u8) = .empty;
        defer self.told = self.rec.log.items.len;
        for (self.rec.log.items[self.told..]) |message| {
            const method = cdp.stringAt(message.value, "method") orelse continue;
            if (!std.mem.eql(u8, cdp.stringAt(message.value, "sessionId") orelse "", only.session orelse self.session)) continue;
            const text = try self.line(method, message.value) orelse continue;
            if (only.methods.len > 0) for (only.methods) |wanted| {
                if (std.mem.startsWith(u8, text, wanted)) break;
            } else continue;
            if (out.items.len > 0) try out.append(arena, '\n');
            try out.appendSlice(arena, text);
        }
        return out.items;
    }

    pub fn name(self: *Fixture, kind: u8, id: []const u8) ![]const u8 {
        const arena = self.arena_state.allocator();
        const key = try std.fmt.allocPrint(arena, "{c}{s}", .{ kind, id });
        const slot = try self.names.getOrPut(arena, key);
        if (!slot.found_existing) {
            var count: usize = 0;
            for (self.names.keys()) |other| count += @intFromBool(other[0] == kind);
            slot.value_ptr.* = try std.fmt.allocPrint(arena, "{c}{d}", .{ kind, count });
        }
        return slot.value_ptr.*;
    }

    pub fn path(self: *Fixture, url: []const u8) []const u8 {
        return if (std.mem.startsWith(u8, url, self.origin)) url[self.origin.len..] else url;
    }

    fn line(self: *Fixture, method: []const u8, message: std.json.Value) !?[]const u8 {
        const arena = self.arena_state.allocator();
        const short = method[std.mem.indexOfScalar(u8, method, '.').? + 1 ..];
        const Is = struct {
            fn one(what: []const u8, of: []const []const u8) bool {
                for (of) |other| if (std.mem.eql(u8, what, other)) return true;
                return false;
            }
        };
        const text = struct {
            fn at(from: std.json.Value, comptime field: []const u8) []const u8 {
                return cdp.stringAt(from, "params." ++ field) orelse "";
            }
        }.at;
        if (std.mem.eql(u8, short, "lifecycleEvent")) {
            if (Is.one(text(message, "name"), &.{ "networkAlmostIdle", "networkIdle", "firstPaint", "firstContentfulPaint" })) return null;
            return try std.fmt.allocPrint(arena, "lifecycle {s} {s} {s}", .{ text(message, "name"), try self.name('L', text(message, "loaderId")), try self.name('F', text(message, "frameId")) });
        }
        if (std.mem.eql(u8, short, "frameNavigated"))
            return try std.fmt.allocPrint(arena, "frameNavigated {s} {s} {s} {s}", .{ text(message, "type"), try self.name('F', text(message, "frame.id")), try self.name('L', text(message, "frame.loaderId")), self.path(text(message, "frame.url")) });
        if (std.mem.eql(u8, short, "frameStartedNavigating"))
            return try std.fmt.allocPrint(arena, "frameStartedNavigating {s} {s} {s} {s}", .{ text(message, "navigationType"), try self.name('F', text(message, "frameId")), try self.name('L', text(message, "loaderId")), self.path(text(message, "url")) });
        if (std.mem.eql(u8, short, "frameRequestedNavigation"))
            return try std.fmt.allocPrint(arena, "frameRequestedNavigation {s} {s} {s}", .{ text(message, "reason"), try self.name('F', text(message, "frameId")), self.path(text(message, "url")) });
        if (Is.one(short, &.{ "frameStartedLoading", "frameStoppedLoading", "frameAttached", "frameDetached" }))
            return try std.fmt.allocPrint(arena, "{s} {s}", .{ short, try self.name('F', text(message, "frameId")) });
        if (std.mem.eql(u8, short, "executionContextCreated"))
            return try std.fmt.allocPrint(arena, "contextCreated {s} {s}{s}", .{ try self.name('C', text(message, "context.uniqueId")), try self.name('F', text(message, "context.auxData.frameId")), if (cdp.at(message, "params.context.auxData.isDefault").?.bool) "" else " other world" });
        if (std.mem.eql(u8, short, "executionContextDestroyed"))
            return try std.fmt.allocPrint(arena, "contextDestroyed {s}", .{try self.name('C', text(message, "executionContextUniqueId"))});
        if (std.mem.eql(u8, short, "consoleAPICalled")) {
            var said: std.ArrayList(u8) = .empty;
            try said.appendSlice(arena, "console");
            for (cdp.at(message, "params.args").?.array.items) |arg| switch (cdp.at(arg, "value") orelse .null) {
                .string => |s| try said.print(arena, " {s}", .{s}),
                .bool => |b| try said.print(arena, " {}", .{b}),
                else => {},
            };
            return said.items;
        }
        if (std.mem.eql(u8, short, "navigatedWithinDocument"))
            return try std.fmt.allocPrint(arena, "navigatedWithinDocument {s} {s}", .{ text(message, "navigationType"), self.path(text(message, "url")) });
        if (std.mem.eql(u8, short, "scriptParsed")) return try std.fmt.allocPrint(arena, "scriptParsed {s}", .{self.path(text(message, "url"))});
        if (std.mem.eql(u8, short, "entryAdded")) return try std.fmt.allocPrint(arena, "log entry {s} {s}", .{ text(message, "entry.source"), text(message, "entry.text") });
        if (std.mem.eql(u8, short, "styleSheetAdded")) return "styleSheetAdded";
        if (std.mem.eql(u8, short, "loadingFailed"))
            return try std.fmt.allocPrint(arena, "loadingFailed {s} {s}{s}", .{ text(message, "type"), text(message, "errorText"), if (cdp.at(message, "params.canceled")) |canceled| (if (canceled.bool) " canceled" else "") else "" });
        if (std.mem.eql(u8, short, "backForwardCacheNotUsed")) {
            var said: std.ArrayList(u8) = .empty;
            try said.print(arena, "backForwardCacheNotUsed {s} {s}", .{ try self.name('F', text(message, "frameId")), try self.name('L', text(message, "loaderId")) });
            for (cdp.at(message, "params.notRestoredExplanations").?.array.items) |why| try said.print(arena, " {s} {s}", .{ cdp.stringAt(why, "type").?, cdp.stringAt(why, "reason").? });
            try said.appendSlice(arena, " tree");
            try self.tree(&said, cdp.at(message, "params.notRestoredExplanationsTree").?);
            return said.items;
        }
        if (Is.one(short, &.{ "executionContextsCleared", "domContentEventFired", "loadEventFired", "documentUpdated", "documentOpened" })) return try arena.dupe(u8, short);
        return null;
    }

    fn tree(self: *Fixture, said: *std.ArrayList(u8), node: std.json.Value) !void {
        const arena = self.arena_state.allocator();
        try said.print(arena, " {s}", .{self.path(cdp.stringAt(node, "url").?)});
        for (cdp.at(node, "explanations").?.array.items) |why| try said.print(arena, " {s}", .{cdp.stringAt(why, "reason").?});
        for (cdp.at(node, "children").?.array.items) |child| {
            try said.appendSlice(arena, " [");
            try self.tree(said, child);
            try said.appendSlice(arena, " ]");
        }
    }

    /// The events since the last call are `chrome`'s, with the "+" lines
    /// between them.
    pub fn expectHeard(self: *Fixture, chrome: []const u8, only: Only) !void {
        const arena = self.arena_state.allocator();
        var expected: std.ArrayList(u8) = .empty;
        var lines = std.mem.splitScalar(u8, chrome, '\n');
        while (lines.next()) |one| {
            if (expected.items.len > 0) try expected.append(arena, '\n');
            try expected.appendSlice(arena, if (std.mem.startsWith(u8, one, "+ ")) one[2..] else one);
        }
        try testing.expectEqualStrings(expected.items, try self.heard(only));
    }

    /// Page.getNavigationHistory's entries: the current one with a star, each
    /// "<path> <title>".
    pub fn history(self: *Fixture) ![]const u8 {
        const arena = self.arena_state.allocator();
        const answer = try self.call("Page.getNavigationHistory", "{}");
        var out: std.ArrayList(u8) = .empty;
        for (answer.object.get("entries").?.array.items, 0..) |entry, i| {
            if (i > 0) try out.appendSlice(arena, ", ");
            try out.print(arena, "{s}{s} {s}", .{ if (@as(i64, @intCast(i)) == answer.object.get("currentIndex").?.integer) "*" else "", self.path(cdp.stringAt(entry, "url").?), cdp.stringAt(entry, "title").? });
        }
        return out.items;
    }

    pub fn goToEntry(self: *Fixture, from_current: i64) !void {
        const arena = self.arena_state.allocator();
        const answer = try self.call("Page.getNavigationHistory", "{}");
        const index: usize = @intCast(answer.object.get("currentIndex").?.integer + from_current);
        const id = answer.object.get("entries").?.array.items[index].object.get("id").?.integer;
        _ = try self.call("Page.navigateToHistoryEntry", try std.fmt.allocPrint(arena, "{{\"entryId\":{d}}}", .{id}));
        try self.settle();
    }
};

/// Whether nothing is on its way in a tab: no traversal waits or runs, no page and no
/// frame of it is left for another document, and all of them have loaded. Looked at on
/// the Browser's thread, between two of its tasks, for nothing that the page or the
/// client can ask says it: the page that is being left answers as before until the next
/// one is there.
const Rest = struct {
    tab: browser_mod.Browser.TabId,
    is: bool = false,

    fn look(context: ?*anyopaque, browser: *browser_mod.Browser) void {
        const self: *Rest = @ptrCast(@alignCast(context.?));
        self.is = isAtRest(browser, self.tab);
    }

    fn isAtRest(browser: *browser_mod.Browser, tab: browser_mod.Browser.TabId) bool {
        const window = browser.traversableWindow(tab) orelse return false;
        const own = dom.browser_state.browsingContextOf(window) orelse return false;
        if (own.traversal_queue) |queue| if (queue.running != null or queue.items.items.len != 0) return false;
        const document = interfaces.Window.get_document(window) catch return false;
        if (dom.navigables.navigationPlanned(document)) return false;
        const allocator = document.ctx.allocator;
        var shown = dom.navigables.inclusiveDescendantDocuments(document, allocator);
        defer shown.deinit(allocator);
        for (shown.items) |entry| {
            if (dom.navigables.isOnItsWay(entry.document)) return false;
            if ((interfaces.Document.get_readyState(entry.document) catch return false) != ._complete_) return false;
        }
        return true;
    }
};
