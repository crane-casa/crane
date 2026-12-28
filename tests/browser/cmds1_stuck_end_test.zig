//! A program that ends while a page of its runs a script that nothing stops (GitHub #2053, #1613). V8 takes every check for a request to stop out
//! of a loop around an array that it fills itself; the Browser's thread, or a worker's, then stays in it, and the end goes on without it.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const browser_mod = @import("browser");
const Browser = browser_mod.Browser;
const BrowserHost = browser_mod.BrowserHost;
const storage = @import("storage");
const give_up = @import("give_up");
const LoopbackListener = @import("loopback_listener").LoopbackListener;

/// The loop is in the optimizing compiler's code when the page asks for /loops, and has an end far off, for the test to end behind it.
const loops =
    \\const loop = n => { for (let i = 0; i < n; i++) new Array(100).fill(0); };
    \\for (let i = 0; i < 300; i++) loop(20000);
;
const page = "<!doctype html><script>" ++ loops ++
    \\localStorage.kept = 'yes'; document.cookie = 'kept=yes; max-age=9999';
    \\onmessage = () => { const x = new XMLHttpRequest(); x.open('GET', '/loops', false); x.send(); loop(5e7); };
    \\setTimeout(() => postMessage(1));</script>
;
const page_of_worker = "<!doctype html><script>localStorage.kept = 'yes'; new Worker('/worker.js')</script>";
const worker = loops ++ "\nfetch('/loops').then(() => loop(5e7));";
const reads = "<!doctype html><script>fetch(localStorage.kept === 'yes' ? '/kept' : '/lost')</script>";

/// A site of these pages, which counts what it is asked for.
const Site = struct {
    listener: LoopbackListener,
    thread: std.Thread = undefined,
    asked: [3]std.atomic.Value(u32) = @splat(.init(0)),

    const What = enum { loops, kept, lost };

    fn start(self: *Site) !void {
        self.* = .{ .listener = try .open(.{}) };
        errdefer self.listener.close();
        self.thread = try .spawn(.{}, serve, .{self});
    }

    fn stop(self: *Site) void {
        self.listener.stop();
        self.thread.join();
        self.listener.close();
    }

    fn serve(self: *Site) void {
        while (self.listener.accept()) |stream| {
            defer stream.close(testing.io);
            self.answer(stream) catch {};
        }
    }

    fn answer(self: *Site, stream: std.Io.net.Stream) !void {
        var input: [4096]u8 = undefined;
        var reader = stream.reader(testing.io, &input);
        while (std.mem.indexOf(u8, reader.interface.buffered(), "\r\n\r\n") == null) try reader.interface.fillMore();
        var words = std.mem.tokenizeScalar(u8, reader.interface.buffered(), ' ');
        _ = words.next();
        const path = words.next() orelse return;
        const body = if (std.mem.eql(u8, path, "/page")) page else if (std.mem.eql(u8, path, "/page-of-worker")) page_of_worker else if (std.mem.eql(u8, path, "/worker.js")) worker else if (std.mem.eql(u8, path, "/reads")) reads else "";
        var output: [512]u8 = undefined;
        var writer = stream.writer(testing.io, &output);
        try writer.interface.print("HTTP/1.1 200 OK\r\nContent-Type: {s}\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ if (body.ptr == worker.ptr) "text/javascript" else "text/html", body.len, body });
        try writer.interface.flush();
        if (std.meta.stringToEnum(What, path[1..])) |what| _ = self.asked[@backingInt(what)].fetchAdd(1, .acq_rel);
    }

    fn count(self: *Site, what: What) u32 {
        return self.asked[@backingInt(what)].load(.acquire);
    }

    /// Until the site has been asked for one of `these`.
    fn wait(self: *Site, these: []const What) !void {
        const deadline: give_up.Deadline = .default();
        while (true) {
            for (these) |what| if (self.count(what) != 0) return;
            if (deadline.expired()) return error.PageNeverAsked;
            try testing.io.sleep(.fromMilliseconds(2), .awake);
        }
    }
};

/// Open `path` of `site` in the first tab.
fn open(host: *BrowserHost, site: *Site, path: []const u8) !void {
    const Open = struct {
        url: []const u8,
        err: ?anyerror = null,

        fn run(context: ?*anyopaque, browser: *Browser) void {
            const self: *@This() = @ptrCast(@alignCast(context.?));
            const id = browser.hostTraversableId() orelse return;
            browser.navigateTraversable(id, self.url) catch |err| {
                self.err = err;
            };
        }
    };
    var buffer: [80]u8 = undefined;
    var its: Open = .{ .url = try std.fmt.bufPrint(&buffer, "http://127.0.0.1:{d}{s}", .{ site.listener.port(), path }) };
    try host.call(&its, Open.run);
    if (its.err) |err| return err;
}

/// `from`'s files, as they are now: the profile that a thread of this process still has open is another one's then.
fn copy(from: std.Io.Dir, to: std.Io.Dir) !void {
    var walker = try from.walk(testing.allocator);
    defer walker.deinit();
    while (try walker.next(testing.io)) |entry| switch (entry.kind) {
        .directory => try to.createDirPath(testing.io, entry.path),
        .file => try from.copyFile(entry.path, to, entry.path, testing.io, .{}),
        else => {},
    };
}

fn endsWithout(path: []const u8, is_page: bool) !void {
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var other = testing.tmpDir(.{});
    defer other.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(dir);
    const other_dir = try other.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(other_dir);
    var site: Site = undefined;
    try site.start();
    defer site.stop();

    // What ends with its process gives nothing back: no allocator that looks for leaks.
    const host = try BrowserHost.start(std.heap.page_allocator, .{ .profile_dir = dir });
    try open(host, &site, path);
    try site.wait(&.{.loops});
    const thread = host.thread.?;
    host.endsWithProcess();
    try testing.expectEqual(is_page, host.leaveBehindIfStuck());
    // It runs still, and what is asked of it is answered at once: it is gone.
    if (is_page) try testing.expectError(error.BrowserGone, open(host, &site, "/reads"));
    host.stop();
    try copy(tmp.dir, other.dir);
    // (The process goes on, for once: until that loop has come to its own end.)
    if (is_page) platform.joinThread(thread);

    const next = try BrowserHost.start(testing.allocator, .{ .profile_dir = other_dir });
    defer next.stop();
    try open(next, &site, "/reads");
    try site.wait(&.{ .kept, .lost });
    try testing.expectEqual(1, site.count(.kept));
}

test "a program ends without the page whose script nothing stops, and has what the page kept" {
    try endsWithout("/page", true);
}

test "a program ends without the worker whose script nothing stops, and has what the page kept" {
    try endsWithout("/page-of-worker", false);
}
