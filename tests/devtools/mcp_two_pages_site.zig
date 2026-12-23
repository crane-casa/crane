//! Two pages whose loads come in one order, whatever the machine does (mcp_crashed_page_test.zig): the first page's load event comes while the
//! second page is on its way, and before it is there.
//!
//! - `/first.html`: a page with an image, `/image`, that is answered once a second page is asked for; its load listener asks for `/loaded`.
//! - `/crash.html`, `/hang.html`: second pages, answered once `/loaded` was asked for. The first fills the heap as it loads. The second has an image
//!   that is never answered, so it never loads.
//! - `/crash.html?go`: the same, answered once `/go` was asked for; `/asked` is answered once a second page was.
//! - `/plain.html`: a page.
//!
//! The shape of mcp_timeout_site.zig, on tests/support/loopback_listener.zig.

const std = @import("std");
const Allocator = std.mem.Allocator;
const LoopbackListener = @import("loopback_listener").LoopbackListener;

pub const Site = struct {
    allocator: Allocator,
    listener: LoopbackListener,
    thread: ?std.Thread = null,
    active: std.atomic.Value(u32) = .init(0),
    /// The site is stopping: every held answer ends.
    stopping: std.atomic.Value(bool) = .init(false),
    /// `/image` was asked for: the first page is there, and still loads.
    first_loads: std.atomic.Value(bool) = .init(false),
    second_asked: std.atomic.Value(bool) = .init(false),
    first_loaded: std.atomic.Value(bool) = .init(false),
    go: std.atomic.Value(bool) = .init(false),

    pub fn start(allocator: Allocator) !*Site {
        const self = try allocator.create(Site);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .listener = try LoopbackListener.open(.{}) };
        errdefer self.listener.close();
        self.thread = try std.Thread.spawn(.{}, serve, .{self});
        return self;
    }

    pub fn stop(self: *Site) void {
        self.stopping.store(true, .release);
        self.listener.stop();
        self.thread.?.join();
        self.listener.close();
        while (self.active.load(.acquire) != 0) std.Thread.yield() catch {};
        self.allocator.destroy(self);
    }

    /// `http://127.0.0.1:<port><path>`, in `arena`.
    pub fn url(self: *const Site, arena: Allocator, path: []const u8) ![]const u8 {
        return std.fmt.allocPrint(arena, "http://127.0.0.1:{d}{s}", .{ self.listener.port(), path });
    }

    /// Wait until `flag` is set, or the site stops.
    pub fn wait(self: *const Site, flag: *const std.atomic.Value(bool)) void {
        while (!flag.load(.acquire) and !self.stopping.load(.acquire)) std.Io.sleep(std.testing.io, .fromMilliseconds(2), .awake) catch {};
    }

    fn serve(self: *Site) void {
        while (self.listener.accept()) |stream| {
            _ = self.active.fetchAdd(1, .acq_rel);
            const thread = std.Thread.spawn(.{}, answerAndClose, .{ stream, self }) catch {
                _ = self.active.fetchSub(1, .acq_rel);
                stream.close(std.testing.io);
                continue;
            };
            thread.detach();
        }
    }

    fn answerAndClose(stream: std.Io.net.Stream, self: *Site) void {
        defer _ = self.active.fetchSub(1, .acq_rel);
        defer stream.close(std.testing.io);
        self.answer(stream) catch {};
    }

    fn answer(self: *Site, stream: std.Io.net.Stream) !void {
        var input: [16384]u8 = undefined;
        var reader = stream.reader(std.testing.io, &input);
        while (std.mem.indexOf(u8, reader.interface.buffered(), "\r\n\r\n") == null) try reader.interface.fillMore();
        const head = reader.interface.buffered();
        var parts = std.mem.tokenizeScalar(u8, head[0 .. std.mem.indexOf(u8, head, "\r\n") orelse return], ' ');
        _ = parts.next() orelse return;
        const path = parts.next() orelse return;
        const crash = std.mem.startsWith(u8, path, "/crash.html");
        if (std.mem.eql(u8, path, "/image")) {
            self.first_loads.store(true, .release);
            self.wait(&self.second_asked);
        } else if (std.mem.eql(u8, path, "/loaded")) {
            self.first_loaded.store(true, .release);
        } else if (std.mem.eql(u8, path, "/asked")) {
            self.wait(&self.second_asked);
        } else if (std.mem.eql(u8, path, "/go")) {
            self.go.store(true, .release);
        } else if (std.mem.eql(u8, path, "/never")) {
            self.wait(&self.stopping);
        } else if (crash or std.mem.eql(u8, path, "/hang.html")) {
            self.second_asked.store(true, .release);
            self.wait(if (std.mem.endsWith(u8, path, "?go")) &self.go else &self.first_loaded);
        }
        const body: []const u8 = if (std.mem.eql(u8, path, "/first.html"))
            "<!doctype html><title>first</title><img src=/image><script>addEventListener('load', () => fetch('/loaded'))</script>"
        else if (crash)
            "<!doctype html><title>crash</title><script>const keep = []; for (let i = 0; ; i++) keep.push({ i, s: 'x' + i });</script>"
        else if (std.mem.eql(u8, path, "/hang.html"))
            "<!doctype html><title>hang</title><img src=/never>"
        else if (std.mem.eql(u8, path, "/plain.html"))
            "<!doctype html><title>plain</title>"
        else
            "";
        var output: [4096]u8 = undefined;
        var writer = stream.writer(std.testing.io, &output);
        try writer.interface.print("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: {d}\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n{s}", .{ body.len, body });
        try writer.interface.flush();
    }
};
