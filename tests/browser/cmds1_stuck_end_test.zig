//! A program that ends while the thread of a page of its, or of a worker, does not come back from what it runs (GitHub #2053). There are such
//! scripts: V8 takes every check for a request to stop out of a loop around an array that it fills itself (GitHub #1613). The end goes on
//! without that thread.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const browser_mod = @import("browser");
const Browser = browser_mod.Browser;
const BrowserHost = browser_mod.BrowserHost;
const give_up = @import("give_up");
const LoopbackListener = @import("loopback_listener").LoopbackListener;
/// It sees memory that is given back twice.
const Checked = @import("root").poisoning.DebugAllocator(.{ .thread_safe = true, .stack_trace_frames = 0 });

/// The loop is in the optimizing compiler's code when the page asks for /loops, and has an end far off, for the test to end behind it.
const loops =
    \\const loop = n => { for (let i = 0; i < n; i++) new Array(100).fill(0); };
    \\for (let i = 0; i < 300; i++) loop(20000);
;
/// Asked from a task of its own: what the task before it wrote has left the page by then.
const page = "<!doctype html><script>localStorage.kept = 'yes'; setTimeout(() => fetch('/written'))</script>";
const page_of_worker = "<!doctype html><script>localStorage.kept = 'yes'; new Worker('/worker.js')</script>";
const worker = loops ++ "\nfetch('/loops').then(() => loop(5e7));";
const reads = "<!doctype html><script>fetch(localStorage.kept === 'yes' ? '/kept' : '/lost')</script>";

/// A site of these pages, which counts what it is asked for.
const Site = struct {
    listener: LoopbackListener,
    thread: std.Thread = undefined,
    asked: [4]std.atomic.Value(u32) = @splat(.init(0)),

    const What = enum { written, loops, kept, lost };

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

/// What the Browser's thread stands in while the test lets it: a script that nothing stops, without V8's part.
const Stands = struct {
    is_there: std.Io.Event = .unset,
    may_go: std.Io.Event = .unset,

    fn run(context: ?*anyopaque, _: *Browser) void {
        const self: *Stands = @ptrCast(@alignCast(context.?));
        self.is_there.set(testing.io);
        self.may_go.waitUncancelable(testing.io);
    }

    /// `BrowserHost.call`, on a thread of the caller's own.
    fn call(self: *Stands, host: *BrowserHost, answer: *?anyerror) void {
        host.call(self, run) catch |err| {
            answer.* = err;
        };
    }
};

/// A command that comes behind one that stands.
const Behind = struct {
    ran: u32 = 0,
    dropped: u32 = 0,

    fn run(context: ?*anyopaque, _: *Browser) void {
        const self: *Behind = @ptrCast(@alignCast(context.?));
        self.ran += 1;
    }

    fn drop(context: ?*anyopaque) void {
        const self: *Behind = @ptrCast(@alignCast(context.?));
        self.dropped += 1;
    }
};

fn endsWithout(who: enum { page, worker }) !void {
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

    // What ends with its process gives nothing back: nobody asks this one for what is left, and its own memory stays too.
    const checked = try std.heap.page_allocator.create(Checked);
    checked.* = .init;
    const host = try BrowserHost.start(checked.allocator(), .{ .profile_dir = dir });
    var stands: Stands = .{};
    var behind: Behind = .{};
    try open(host, &site, if (who == .page) "/page" else "/page-of-worker");
    try site.wait(&.{if (who == .page) .written else .loops});
    var answer: ?anyerror = null;
    var caller: ?std.Thread = null;
    if (who == .page) {
        caller = try .spawn(.{}, Stands.call, .{ &stands, host, &answer });
        stands.is_there.waitUncancelable(testing.io);
        try testing.expect(host.post(&behind, Behind.run, Behind.drop));
    }
    const thread = host.thread.?;
    host.endsWithProcess();
    try testing.expectEqual(who == .page, host.leaveBehindIfStuck());
    if (caller) |waits| {
        // It stands there still, and what is asked of it is answered at once: it is gone.
        try testing.expectError(error.BrowserGone, open(host, &site, "/reads"));
        // So is the call that it stands in, and what waited behind that.
        waits.join();
        try testing.expect(answer != null and answer.? == error.BrowserGone);
        try testing.expectEqual(1, behind.dropped);
    }
    host.stop();
    try copy(tmp.dir, other.dir);
    // (The process goes on, for once.)
    stands.may_go.set(testing.io);
    if (who == .page) platform.joinThread(thread);
    try testing.expectEqual(0, behind.ran);
    try testing.expectEqual(@intFromBool(who == .page), behind.dropped);

    const next = try BrowserHost.start(testing.allocator, .{ .profile_dir = other_dir });
    defer next.stop();
    try open(next, &site, "/reads");
    try site.wait(&.{ .kept, .lost });
    try testing.expectEqual(1, site.count(.kept));
}

test "a program ends without a page's thread that nothing brings back, tells who waits for it, and has what the page kept" {
    try endsWithout(.page);
}

test "a program ends without the worker whose script nothing stops, and has what the page kept" {
    // (A script that came late to the optimizing compiler is stopped as any other, and the end is the same.)
    try endsWithout(.worker);
}
