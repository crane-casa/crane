//! A page's `no-cors` request is answered when the engine has parsed the answer, though the page's loop sleeps by then (GitHub #1285).
//!
//! Fetch lets a script see an opaque response only if its body reads as a script (HTTP fetch 4.4, step 15 of the check), and the engine
//! parses it on a thread of its own. The loop turned once a millisecond while a request was open, and so found the parse's end by
//! itself. It sleeps now: an end that came after its last look was not heard of, and the page's promise stood open for good.
//!
//! The parse is kept back here until the loop goes to sleep, so its end always comes after the last look; and what ends that sleep is
//! counted, not timed: the loop also wakes for steps of its own (the heap's), which would find the answer a second or two late.
const std = @import("std");
const testing = std.testing;
const io = std.testing.io;
const give_up = @import("give_up");
const runtime = @import("runtime");
const Browser = @import("browser").Browser;
const LoopbackListener = @import("loopback_listener").LoopbackListener;

extern fn crane_test_hold_script_streams(agent: *anyopaque, hold: ?*const runtime.task_sink.Hold) void;

/// One answer a connection: /whole is a script that ends, /open stops being one at its first letter and never ends.
const Site = struct {
    listener: LoopbackListener,
    thread: std.Thread,
    open: ?std.Io.net.Stream = null,

    fn start(self: *Site) !void {
        self.* = .{ .listener = try LoopbackListener.open(.{}), .thread = undefined };
        errdefer self.listener.close();
        self.thread = try std.Thread.spawn(.{}, run, .{self});
    }

    fn stop(self: *Site) void {
        self.listener.stop();
        self.thread.join();
        if (self.open) |stream| stream.close(io);
        self.listener.close();
    }

    fn run(self: *Site) void {
        while (self.listener.accept()) |stream| {
            if (serve(stream) catch false) self.open = stream else stream.close(io);
        }
    }

    /// Whether the connection stays open.
    fn serve(stream: std.Io.net.Stream) !bool {
        var input: [4096]u8 = undefined;
        var reader = stream.reader(io, &input);
        while (std.mem.indexOf(u8, reader.interface.buffered(), "\r\n\r\n") == null) try reader.interface.fillMore();
        var output: [256]u8 = undefined;
        var writer = stream.writer(io, &output);
        const open = std.mem.startsWith(u8, reader.interface.buffered(), "GET /open ");
        try writer.interface.writeAll(if (open) "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nConnection: close\r\n\r\n................................................................" else "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 4\r\nConnection: close\r\n\r\ndata");
        try writer.interface.flush();
        return open;
    }
};

/// Lets a parse run once the page's loop goes to sleep, and remembers how often the loop had been woken until then.
const Sleep = struct {
    browser: *Browser,
    waits_for_parse: std.atomic.Value(bool) = .init(false),
    asleep: std.atomic.Value(bool) = .init(false),
    woken_before: u64 = 0,

    /// Shorter waits are the loop's own, on its way to sleep.
    const long_ns = 200 * std.time.ns_per_ms;

    fn beforeWait(context: *anyopaque, wait_ns: u64) void {
        const self: *Sleep = @ptrCast(@alignCast(context));
        if (wait_ns < long_ns or !self.waits_for_parse.load(.acquire) or self.asleep.load(.monotonic)) return;
        self.woken_before = self.woken();
        self.asleep.store(true, .release);
    }

    fn beforeParse(context: *anyopaque) void {
        const self: *Sleep = @ptrCast(@alignCast(context));
        self.waits_for_parse.store(true, .release);
        const waiting: give_up.Deadline = .default();
        while (!self.asleep.load(.acquire)) {
            if (!waiting.on("the page's loop to go to sleep")) return;
            std.Io.sleep(io, .fromMilliseconds(1), .awake) catch {};
        }
    }

    fn woken(self: *Sleep) u64 {
        return self.browser.event_loop.?.sink.probe.notifies.load(.acquire);
    }
};

test "evt657 parsed answer: the end of a parse wakes the page that waits for it, whether the answer has ended or not" {
    var site: Site = undefined;
    try site.start();
    defer site.stop();
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigate("data:text/html,<!doctype html><link rel=icon href=data:,>", .window);
    const loop = browser.event_loop.?;
    // What the page does once after its load.
    _ = try browser.runEventLoopBlocking(100);
    for ([_][]const u8{ "whole", "open" }) |path| {
        var sleep: Sleep = .{ .browser = browser };
        loop.before_wait = .{ .context = &sleep, .run = Sleep.beforeWait };
        defer loop.before_wait = null;
        crane_test_hold_script_streams(browser.getAgent().?, &.{ .context = &sleep, .call = Sleep.beforeParse });
        defer crane_test_hold_script_streams(browser.getAgent().?, null);
        const page = browser.current_context.?;
        const script = try std.fmt.allocPrint(testing.allocator,
            \\globalThis.heard = '';
            \\fetch('http://127.0.0.1:{d}/{s}', {{ mode: 'no-cors' }}).then((r) => {{ heard = r.type; }}, (e) => {{ heard = 'threw ' + e; }});
        , .{ site.listener.port(), path });
        defer testing.allocator.free(script);
        try page.runScript(script);
        const waiting: give_up.Deadline = .default();
        while (true) {
            const heard = try page.evaluateScriptToString("heard", testing.allocator);
            defer testing.allocator.free(heard);
            if (heard.len != 0) {
                try testing.expectEqualStrings("opaque", heard);
                break;
            }
            if (!waiting.on(path)) return error.TestUnexpectedResult;
            _ = try browser.runEventLoopBlocking(give_up.default_ms);
        }
        // Parsed only once the loop slept, and heard of by a wake.
        try testing.expect(sleep.asleep.load(.acquire));
        if (sleep.woken() == sleep.woken_before) {
            std.debug.print("{s}: nothing woke the loop when the parse ended\n", .{path});
            return error.TestUnexpectedResult;
        }
    }
}
