//! The ServiceWorker domain of a page's session (GitHub #2659), on the devtools thread: after `ServiceWorker.enable` a client hears in `workerRegistrationUpdated` which
//! service workers are registered in the browser context of the page, for whatever site, and then of each registration that comes or goes, wherever the page is by
//! then, until `ServiceWorker.disable` or the session's end.
//!
//! As Chrome's ServiceWorkerHandler answers it in the browser's process, which was asked from outside (wpt-results/lanes/driver/evidence/swdomain-chrome160.txt):
//! one event behind the answer with all that there are, the latest first, and a session that has it enabled hears nothing new of enabling it once more. Chrome's has those among
//! them that were deleted since it started; here it is what there is. Firefox and Safari have no such protocol.
//!
//! The domain's other event, `workerVersionUpdated`, with what each worker does, and its commands that make a worker do something are not there: no client has asked for them.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Manager = @import("service_worker").Manager;
const Watcher = @import("service_worker").manager.Watcher;
const protocol = @import("../protocol/root.zig");
const dispatch = @import("../dispatch.zig");
const json_rpc = @import("../json_rpc.zig");
const targets = @import("../targets.zig");
const host_bridge = @import("../host_bridge.zig");
const SessionLink = @import("../outbound.zig").SessionLink;
const S = protocol.ServiceWorker;

const Method = enum { @"ServiceWorker.enable", @"ServiceWorker.disable" };

pub fn takes(method: []const u8) bool {
    return std.meta.stringToEnum(Method, method) != null;
}

/// dispatch.zig's raw entry: a page's session alone has the domain.
pub fn dispatchRaw(session: *targets.Session, _: Allocator, command: *const json_rpc.Command) bool {
    const method = std.meta.stringToEnum(Method, command.method) orelse return false;
    if (session.kind != .page) return false;
    switch (method) {
        .@"ServiceWorker.enable" => if (session.registrations == null) {
            enable(session, .{ .link = session.link.retain(), .id = command.id }) catch |err| dispatch.sendError(session.link, command.id, @backingInt(json_rpc.Code.internal_error), @errorName(err), null);
            return true;
        },
        .@"ServiceWorker.disable" => sessionEnded(session),
    }
    const reply: dispatch.Reply(S.enable) = .{ .link = session.link.retain(), .id = command.id };
    reply.ok(.{});
    return true;
}

fn enable(session: *targets.Session, reply: dispatch.Reply(S.enable)) !void {
    errdefer reply.drop();
    const context = (session.target orelse return error.NoTarget).context.group();
    const allocator = session.link.allocator;
    const watch = try allocator.create(Watch);
    watch.* = .{ .allocator = allocator, .link = session.link.retain(), .reply = reply };
    errdefer watch.release();
    if (context.profile) |profile| {
        try watch.start(try profile.scope.of(Manager));
    } else {
        // A Browser that has its registrations to itself is asked for them on its own thread, and answers.
        _ = host_bridge.postSessionMessage(context.side.host, watch.retain(), Watch.run, Watch.drop);
    }
    session.registrations = watch;
}

/// The session ends, or hears nothing more.
pub fn sessionEnded(session: *targets.Session) void {
    const watch = session.registrations orelse return;
    session.registrations = null;
    watch.stop();
    watch.release();
}

/// What a session hears, from whichever thread a registration comes or goes on.
pub const Watch = struct {
    allocator: Allocator,
    refs: std.atomic.Value(u32) = .init(1),
    link: *SessionLink,
    /// The answer to `ServiceWorker.enable`, which goes before the first event.
    reply: ?dispatch.Reply(S.enable),
    /// Protects the two below. Taken before the manager's lock, never with it held.
    lock: std.Io.Mutex = .init,
    /// Who tells it. BORROWED: it says when it ends (`forgotten`).
    manager: ?*Manager = null,
    is_over: bool = false,

    fn retain(self: *Watch) *Watch {
        _ = self.refs.fetchAdd(1, .monotonic);
        return self;
    }

    fn release(self: *Watch) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        self.link.release();
        self.allocator.destroy(self);
    }

    fn start(self: *Watch, manager: *Manager) Allocator.Error!void {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        if (self.is_over) return self.answer();
        try manager.watch(.{ .context = self, .changed = changed, .forgotten = forgotten });
        self.manager = manager;
        // The manager's own reference.
        _ = self.retain();
    }

    fn stop(self: *Watch) void {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        self.is_over = true;
        // (Where it is told at this moment that the manager ends, the reference goes with that.)
        if (self.manager) |manager| if (manager.unwatch(self)) self.release();
        self.manager = null;
    }

    fn answer(self: *Watch) void {
        const reply = self.reply orelse return;
        self.reply = null;
        reply.ok(.{});
    }

    /// Watcher.changed.
    fn changed(context: *anyopaque, notices: []const Watcher.Notice) void {
        const self: *Watch = @ptrCast(@alignCast(context));
        self.answer();
        self.tell(notices) catch |err| std.log.scoped(.devtools).warn("devtools: a client does not hear of a service worker's registration: {t}", .{err});
    }

    fn tell(self: *Watch, notices: []const Watcher.Notice) Allocator.Error!void {
        var arena_state: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const registrations = try arena.alloc(S.ServiceWorkerRegistration, notices.len);
        for (notices, registrations) |notice, *one| one.* = .{ .registrationId = try std.fmt.allocPrint(arena, "{d}", .{notice.id}), .scopeURL = notice.scope_url, .isDeleted = notice.is_gone };
        self.link.send(try json_rpc.encodeEvent(self.link.allocator, S.workerRegistrationUpdated, .{ .registrations = registrations }, self.link.sessionId()));
    }

    /// Watcher.forgotten.
    fn forgotten(context: *anyopaque) void {
        const self: *Watch = @ptrCast(@alignCast(context));
        defer self.release();
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        self.manager = null;
    }

    /// On the thread of a Browser that shares nothing.
    fn run(context: ?*anyopaque, browser: *host_bridge.Browser) void {
        const self: *Watch = @ptrCast(@alignCast(context.?));
        defer self.release();
        self.start(browser.scope.of(Manager) catch return self.fail("Out of memory")) catch self.fail("Out of memory");
    }

    fn drop(context: ?*anyopaque) void {
        const self: *Watch = @ptrCast(@alignCast(context.?));
        defer self.release();
        self.fail("Internal error");
    }

    fn fail(self: *Watch, message: []const u8) void {
        const reply = self.reply orelse return;
        self.reply = null;
        reply.fail(.internal_error, message);
    }
};
