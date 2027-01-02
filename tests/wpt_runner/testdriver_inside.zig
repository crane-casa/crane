//! testdriver's local end over a browser that is in this program: the client (testdriver_client.zig) is a caller of Crane's shipped remote end, on the
//! Browser's own thread. The bug-finding runner is one, and every test that has a Browser; the production runner drives a program of its own
//! (driven_browser.zig).

const std = @import("std");
const browser_mod = @import("browser");
const webdriver = @import("webdriver_remote");
const testdriver_client = @import("testdriver_client.zig");

const Browser = browser_mod.Browser;
const RemoteEnd = webdriver.RemoteEnd;
const deepCopy = testdriver_client.deepCopy;

pub const Client = testdriver_client.ClientOf(Far);

pub const Far = struct {
    pub const Source = *Browser;
    pub const Request = webdriver.remote_end.Request;
    pub const Completion = webdriver.remote_end.Completion;
    pub const Answer = webdriver.remote_end.Answer;
    pub const Command = webdriver.remote_end.Command;
    pub const ErrorCode = webdriver.protocol.ErrorCode;
    pub const EventSink = webdriver.bidi_log.EventSink;

    allocator: std.mem.Allocator,
    browser: *Browser,
    remote: *RemoteEnd,
    /// Commands queued as tasks and not run yet.
    tasks: std.ArrayListUnmanaged(*CallTask) = .empty,
    bidi_tasks: std.ArrayListUnmanaged(*BidiTask) = .empty,

    pub fn create(allocator: std.mem.Allocator, browser: *Browser) !*Far {
        const self = try allocator.create(Far);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .browser = browser, .remote = try RemoteEnd.create(allocator, browser) };
        return self;
    }

    pub fn destroy(self: *Far) void {
        // A command still queued runs on no remote end.
        for (self.tasks.items) |task| task.far = null;
        self.tasks.deinit(self.allocator);
        for (self.bidi_tasks.items) |task| task.far = null;
        self.bidi_tasks.deinit(self.allocator);
        self.remote.destroy();
        self.allocator.destroy(self);
    }

    /// A test begins in the top-level browsing context `window`, and hears the session's events.
    pub fn begin(self: *Far, window: u64, sink: EventSink) void {
        self.remote.setCurrentTopLevel(window);
        self.remote.setEventSink(sink);
    }

    /// The test is over, and with it every subscription.
    pub fn end(self: *Far) void {
        self.remote.setEventSink(null);
        self.remote.events.unsubscribeAll();
    }

    /// The Browser's event loop runs until `met`, for so long at most.
    pub fn spinUntil(self: *Far, context: *anyopaque, met: *const fn (context: *anyopaque) bool, limit_ms: u64) void {
        _ = self.browser.spinEventLoopUntil(.{ .context = context, .met = met }, limit_ms) catch {};
    }

    /// What the Browser's person asks of every site, after it is `asked`.
    pub fn globalPrivacyControl(self: *Far, asked: ?bool) !bool {
        if (asked) |gpc| self.browser.setGlobalPrivacyControl(gpc);
        return self.browser.globalPrivacyControl();
    }

    /// Queue `request` - its URL variables and parameters copied - as a task
    /// that runs it on the remote end; `completion` hears its answer, or
    /// "the session ended" when the task never runs.
    pub fn run(self: *Far, request: Request, completion: Completion) error{OutOfMemory}!void {
        const loop = self.browser.event_loop orelse {
            self.remote.run(request, completion);
            return;
        };
        const task = try self.allocator.create(CallTask);
        errdefer self.allocator.destroy(task);
        task.* = .{ .far = self, .arena = .init(self.allocator), .request = undefined, .completion = completion };
        errdefer task.arena.deinit();
        const arena = task.arena.allocator();
        task.request = .{
            .command = request.command,
            .id = try arena.dupe(u8, request.id),
            .id2 = try arena.dupe(u8, request.id2),
            .parameters = try deepCopy(arena, request.parameters),
            .timeouts = request.timeouts,
        };
        try self.tasks.append(self.allocator, task);
        loop.eventLoop().queueTask(.{ .callback = CallTask.runTask, .context = task, .drop = CallTask.drop, .source = .internal });
    }

    /// A command on its way to the remote end, as a task. The client's end
    /// orphans it (`far` null): it then answers "the session ended".
    const CallTask = struct {
        far: ?*Far,
        arena: std.heap.ArenaAllocator,
        request: Request,
        completion: Completion,

        fn runTask(context: ?*anyopaque) void {
            const self: *CallTask = @ptrCast(@alignCast(context.?));
            defer self.free();
            const far = self.far orelse return self.endUnrun();
            far.forgetTask(self);
            far.remote.run(self.request, self.completion);
        }

        fn drop(context: ?*anyopaque) void {
            const self: *CallTask = @ptrCast(@alignCast(context.?));
            if (self.far) |far| far.forgetTask(self);
            self.endUnrun();
            self.free();
        }

        fn endUnrun(self: *CallTask) void {
            self.completion.done(self.completion.context, .{ .failure = .{ .code = .unknown_error, .message = "the session ended" } });
        }

        fn free(self: *CallTask) void {
            const allocator = self.arena.child_allocator;
            self.arena.deinit();
            allocator.destroy(self);
        }
    };

    fn forgetTask(self: *Far, task: *CallTask) void {
        for (self.tasks.items, 0..) |item, i| {
            if (item != task) continue;
            _ = self.tasks.swapRemove(i);
            return;
        }
    }

    /// A BiDi command, as a task (as `run` queues a classic one).
    pub fn runBidi(self: *Far, method: []const u8, params: std.json.Value, completion: Completion) error{OutOfMemory}!void {
        const loop = self.browser.event_loop orelse {
            self.remote.runBidi(method, params, completion);
            return;
        };
        const task = try self.allocator.create(BidiTask);
        errdefer self.allocator.destroy(task);
        task.* = .{ .far = self, .arena = .init(self.allocator), .method = undefined, .params = undefined, .completion = completion };
        errdefer task.arena.deinit();
        task.method = try task.arena.allocator().dupe(u8, method);
        task.params = try deepCopy(task.arena.allocator(), params);
        try self.bidi_tasks.append(self.allocator, task);
        loop.eventLoop().queueTask(.{ .callback = BidiTask.runTask, .context = task, .drop = BidiTask.drop, .source = .internal });
    }

    const BidiTask = struct {
        far: ?*Far,
        arena: std.heap.ArenaAllocator,
        method: []const u8,
        params: std.json.Value,
        completion: Completion,

        fn runTask(context: ?*anyopaque) void {
            const self: *BidiTask = @ptrCast(@alignCast(context.?));
            defer self.free();
            const far = self.far orelse return self.endUnrun();
            far.forgetBidiTask(self);
            far.remote.runBidi(self.method, self.params, self.completion);
        }

        fn drop(context: ?*anyopaque) void {
            const self: *BidiTask = @ptrCast(@alignCast(context.?));
            if (self.far) |far| far.forgetBidiTask(self);
            self.endUnrun();
            self.free();
        }

        fn endUnrun(self: *BidiTask) void {
            self.completion.done(self.completion.context, .{ .failure = .{ .code = .unknown_error, .message = "the session ended" } });
        }

        fn free(self: *BidiTask) void {
            const allocator = self.arena.child_allocator;
            self.arena.deinit();
            allocator.destroy(self);
        }
    };

    fn forgetBidiTask(self: *Far, task: *BidiTask) void {
        for (self.bidi_tasks.items, 0..) |item, i| {
            if (item != task) continue;
            _ = self.bidi_tasks.swapRemove(i);
            return;
        }
    }
};
