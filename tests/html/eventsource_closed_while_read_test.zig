//! What an EventSource reads is not touched any more once a task of its own has closed it.
//!
//! A source queues a task for each thing that it has to say, on its realm's event loop. A loop may drop a task as it is queued, and a dropped
//! task closes the source: its fetch ends, and the response goes with the pipe that its body came by. The step that queued it was reading that
//! response. It stops when the source was closed meanwhile, and gives the bytes back through the allocator that made them.
//! And the fetch that tells of its body goes on with its own step after the news, so it is ended in the agent's next turn, not from in there.
//!
//! The page's loop here drops the source's tasks from the n-th on. std.testing.allocator has written over what is read after it was freed.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const runtime = @import("runtime");
const LoopbackListener = @import("loopback_listener").LoopbackListener;
const h = @import("tl1_pending_timer_helpers.zig");

/// Answers each request with a stream of two messages, whose end comes once `may_end` is set.
const Server = struct {
    may_end: std.Io.Event = .unset,
    listener: LoopbackListener,
    thread: ?std.Thread = null,

    fn start() !*Server {
        const self = try testing.allocator.create(Server);
        errdefer testing.allocator.destroy(self);
        self.* = .{ .listener = try LoopbackListener.open(.{}) };
        errdefer self.listener.close();
        self.thread = try std.Thread.spawn(.{}, serve, .{self});
        return self;
    }

    fn stop(self: *Server) void {
        self.may_end.set(testing.io);
        self.listener.stop();
        self.thread.?.join();
        self.listener.close();
        testing.allocator.destroy(self);
    }

    fn serve(self: *Server) void {
        while (self.listener.accept()) |stream| {
            defer stream.close(testing.io);
            self.reply(stream) catch {};
        }
    }

    fn reply(self: *Server, stream: std.Io.net.Stream) !void {
        var input: [4096]u8 = undefined;
        var reader = stream.reader(testing.io, &input);
        while (!std.mem.eql(u8, try reader.interface.takeDelimiterInclusive('\n'), "\r\n")) {}
        var output: [512]u8 = undefined;
        var writer = stream.writer(testing.io, &output);
        const body = "data: one\n\ndata: two\n\n";
        try writer.interface.print("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n{x}\r\n{s}\r\n", .{ body.len, body });
        try writer.interface.flush();
        self.may_end.waitUncancelable(testing.io);
        try writer.interface.writeAll("0\r\n\r\n");
        try writer.interface.flush();
    }
};

/// `inner`, but for the tasks of one task source: from the `last`-th on each is dropped as it is queued.
const ClosingLoop = struct {
    inner: runtime.EventLoop,
    source: runtime.EventLoopTask.Source = .remote_event,
    last: usize,
    seen: usize = 0,
    dropped: usize = 0,

    fn queueTask(context: *anyopaque, task: runtime.EventLoopTask) void {
        const self = of(context);
        if (task.source == self.source) self.seen += 1;
        if (self.seen < self.last) return self.inner.vtable.queueTask(self.inner.ptr, task);
        self.dropped += 1;
        if (task.drop) |drop| drop(task.context);
    }
    fn queueMicrotask(context: *anyopaque, task: runtime.EventLoopMicrotask) void {
        const inner = of(context).inner;
        inner.vtable.queueMicrotask(inner.ptr, task);
    }
    fn runMicrotasks(context: *anyopaque) void {
        const inner = of(context).inner;
        inner.vtable.runMicrotasks(inner.ptr);
    }
    fn runOnce(context: *anyopaque) bool {
        const inner = of(context).inner;
        return inner.vtable.runOnce(inner.ptr);
    }
    fn promiseAllocator(context: *anyopaque) std.mem.Allocator {
        const inner = of(context).inner;
        return inner.vtable.promiseAllocator(inner.ptr);
    }
    fn of(context: *anyopaque) *ClosingLoop {
        return @ptrCast(@alignCast(context));
    }

    const vtable: runtime.EventLoop.VTable = .{
        .queueTask = queueTask,
        .queueMicrotask = queueMicrotask,
        .runMicrotasks = runMicrotasks,
        .runOnce = runOnce,
        .promiseAllocator = promiseAllocator,
    };
};

/// The source's tasks: the first says that the connection is there, the second has the first message.
fn closedAt(comptime task: usize) !void {
    try h.onFreshThread(struct {
        fn body() !void {
            const server = try Server.start();
            defer server.stop();
            var url: [64]u8 = undefined;
            const page = try h.Page.open("<!doctype html><body></body>", try std.fmt.bufPrint(&url, "http://127.0.0.1:{d}/", .{server.listener.port()}));
            defer page.close();
            const realm = try page.realm();
            const own = realm.event_loop.?;
            var closing: ClosingLoop = .{ .inner = own, .last = task };
            realm.event_loop = .{ .ptr = &closing, .vtable = &ClosingLoop.vtable };
            defer realm.event_loop = own;
            try page.run("globalThis.state = 'pending'; globalThis.said = ''; const source = globalThis.source = new EventSource('/events'); for (const type of ['open', 'message', 'error']) source.addEventListener(type, () => { said += type; });");
            const waiting: give_up.Deadline = .default();
            while (closing.dropped == 0 and waiting.on("a task of the source")) try page.turn(10);
            realm.event_loop = own;
            // Closed for good, and nothing more is said: the one task that was dropped was the last that the source queued.
            try page.run("setTimeout(() => { state = source.readyState + said; }, 0);");
            try page.waitForState("2");
            try testing.expectEqual(task, closing.seen);
        }
    }.body);
}

/// The source has said what it had to say, and its stream ends: the task that would read the end is dropped.
fn closedAtTheEnd() !void {
    try h.onFreshThread(struct {
        fn body() !void {
            const server = try Server.start();
            defer server.stop();
            var url: [64]u8 = undefined;
            const page = try h.Page.open("<!doctype html><body></body>", try std.fmt.bufPrint(&url, "http://127.0.0.1:{d}/", .{server.listener.port()}));
            defer page.close();
            const realm = try page.realm();
            const own = realm.event_loop.?;
            var closing: ClosingLoop = .{ .inner = own, .source = .networking, .last = std.math.maxInt(usize) };
            realm.event_loop = .{ .ptr = &closing, .vtable = &ClosingLoop.vtable };
            defer realm.event_loop = own;
            try page.run("globalThis.state = 'pending'; globalThis.said = ''; const source = globalThis.source = new EventSource('/events'); for (const type of ['open', 'message', 'error']) source.addEventListener(type, () => { said += type; if (said === 'openmessagemessage') state = 'read'; });");
            try page.waitForState("read");
            closing.last = closing.seen + 1;
            server.may_end.set(testing.io);
            const waiting: give_up.Deadline = .default();
            while (closing.dropped == 0 and waiting.on("the end of the stream")) try page.turn(10);
            realm.event_loop = own;
            try page.run("state = 'pending'; setTimeout(() => { state = source.readyState + said; }, 0);");
            try page.waitForState("2openmessagemessage");
        }
    }.body);
}

test "a source that is closed by the task that says it is open leaves its response alone" {
    try closedAt(1);
}

test "a source that is closed by the task of a message leaves the bytes of the next one, and their pipe, alone" {
    try closedAt(2);
}

test "a source that is closed by the task of its stream's end lets its fetch finish the step that brought the end" {
    try closedAtTheEnd();
}
