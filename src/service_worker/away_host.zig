//! Where the workers of a browser context run whose pages have a process each (GitHub #691): in the homes of their sites (html.worker_processes),
//! beside those of its shared workers. This is the Manager's `Host` that asks for them there, and the browser's list of what runs in which. What a
//! worker's thread has to say comes back through its home's relay (away.zig) as the Manager's `Report`s.
//!
//! A home that goes, however it does, ends every worker in it: whoever waited for one of them hears so as for a worker that was terminated, the
//! registrations stay, and the next event that needs a worker of the site starts it in a new home.
//!
//! In Chrome a version runs in a renderer of its site that ServiceWorkerProcessManager finds or starts (content/browser/service_worker/
//! service_worker_process_manager.cc AllocateWorkerProcess), in Firefox in a content process that RemoteWorkerManager selects (dom/workers/
//! remoteworkers/RemoteWorkerManager.cpp), in WebKit behind the site's context connection (Source/WebCore/workers/service/server/SWServer.cpp
//! runServiceWorkerIfNecessary, createContextConnection).

const std = @import("std");
const Allocator = std.mem.Allocator;
const invariant = @import("invariant");
const cookiestore = @import("cookiestore");
const ipc = @import("ipc");
const html = @import("html");
const FunctionalEvent = @import("functional_event.zig").FunctionalEvent;
const messages = @import("away_messages.zig");
const manager_mod = @import("manager.zig");
const registry_mod = @import("registry.zig");
const ServiceWorkerRelay = @import("away.zig").ServiceWorkerRelay;
const WorkerProcesses = html.worker_processes.WorkerProcesses;
const Home = WorkerProcesses.Home;
const Manager = manager_mod.Manager;
const Started = manager_mod.Started;
const ToProcess = messages.ToProcess;

const log = std.log.scoped(.service_worker);

/// The Manager's from its first process on (`Manager.useProcesses`). But for `start` each step is called with its lock held.
pub const host: manager_mod.Host = .{
    .fetch = @import("run.zig").host.fetch,
    .start = start,
    .dispatch = dispatch,
    .post_message = postMessage,
    .dispatch_fetch = dispatchFetch,
    .dispatch_functional = dispatchFunctional,
    .terminate = terminate,
    .let_go = letGo,
};

/// A service worker that the Manager has started, until that lets go of it (`Started.handle`).
const Run = struct {
    /// Null: the browser context goes.
    processes: ?*ServiceWorkerProcesses,
    allocator: Allocator,
    worker: u64,
    /// Its home's number.
    home: u64 = 0,
    /// What its home is told as soon as that has its process: a `ToProcess`. OWNED; null: it was told.
    start: ?[]u8,

    fn of(started: Started) *Run {
        return @ptrCast(@alignCast(started.handle.?));
    }

    fn destroy(self: *Run) void {
        if (self.start) |bytes| self.allocator.free(bytes);
        self.allocator.destroy(self);
    }
};

/// The service workers' part of a browser context's processes. Under the lock of its list of homes, which is taken with the Manager's held, or without.
pub const ServiceWorkerProcesses = struct {
    /// (runtime.BrowserScope.ScopeOwner.)
    pub const scope_owner = .profile;

    /// Thread-safe.
    allocator: Allocator,
    /// The browser context's, both, there from the first process on, and after this.
    homes: ?*WorkerProcesses = null,
    manager: ?*Manager = null,
    /// The browser's ends of all its processes, by their numbers.
    relays: std.AutoArrayHashMapUnmanaged(u64, *ServiceWorkerRelay) = .empty,
    /// By the service workers' numbers.
    runs: std.AutoArrayHashMapUnmanaged(u64, *Run) = .empty,
    /// The Manager's lock's: what the processes were told.
    has_registrations: bool = false,

    pub fn init(allocator: Allocator) ServiceWorkerProcesses {
        return .{ .allocator = allocator };
    }

    /// Every process of the context has gone. (The Manager, which is older, ends after this.)
    pub fn deinit(self: *ServiceWorkerProcesses) void {
        invariant.assert(self.relays.count() == 0, @src());
        if (self.manager) |manager| manager.forgetProcesses();
        if (self.homes) |homes| {
            homes.lock();
            defer homes.unlock();
            homes.others = null;
            for (self.runs.values()) |run| run.processes = null;
        }
        self.runs.deinit(self.allocator);
        self.relays.deinit(self.allocator);
    }

    /// The Manager's lock held: `relay`'s process is one of them.
    pub fn add(self: *ServiceWorkerProcesses, manager: *Manager, relay: *ServiceWorkerRelay) Allocator.Error!void {
        const homes = relay.shared.processes;
        homes.lock();
        defer homes.unlock();
        try self.relays.put(self.allocator, relay.processNumber(), relay);
        self.homes = homes;
        self.manager = manager;
        homes.others = .{ .context = self, .began = began, .ended = ended };
        if (self.has_registrations) relay.tell(.{ .has_registrations = true });
    }

    pub fn remove(self: *ServiceWorkerProcesses, relay: *ServiceWorkerRelay) void {
        const homes = self.homes.?;
        homes.lock();
        defer homes.unlock();
        _ = self.relays.swapRemove(relay.processNumber());
    }

    /// The Manager's lock held: whether it has any registration.
    pub fn noteRegistrations(self: *ServiceWorkerProcesses, any: bool) void {
        if (any == self.has_registrations) return;
        self.has_registrations = any;
        const homes = self.homes.?;
        homes.lock();
        defer homes.unlock();
        for (self.relays.values()) |relay| relay.tell(.{ .has_registrations = any });
    }

    /// Whether the process `number` is the home that has `worker`.
    pub fn runsIn(self: *ServiceWorkerProcesses, worker: u64, number: u64) bool {
        const homes = self.homes.?;
        homes.lock();
        defer homes.unlock();
        return self.runIn(worker, number) != null;
    }

    fn runIn(self: *ServiceWorkerProcesses, worker: u64, number: u64) ?*Run {
        const run = self.runs.get(worker) orelse return null;
        const home = self.homes.?.homes.get(run.home) orelse return null;
        const relay = home.relay orelse return null;
        return if (relay.number == number) run else null;
    }

    /// The thread of `worker` has ended in the process `number`. False: it had none there.
    pub fn hasEnded(self: *ServiceWorkerProcesses, worker: u64, number: u64) bool {
        const homes = self.homes.?;
        homes.lock();
        defer homes.unlock();
        self.sayEnded(self.runIn(worker, number) orelse return false);
        return true;
    }

    /// The browser's end of `run`'s home; null: that has no process yet, or no more.
    fn relayOf(self: *ServiceWorkerProcesses, run: *const Run) ?*ServiceWorkerRelay {
        const home = self.homes.?.homes.get(run.home) orelse return null;
        return self.relays.get((home.relay orelse return null).number);
    }

    fn sayStart(self: *ServiceWorkerProcesses, run: *Run) void {
        const bytes = run.start orelse return;
        const relay = self.relayOf(run) orelse return;
        _ = relay.channel.send(.service_workers, bytes);
        self.allocator.free(bytes);
        run.start = null;
    }

    /// (`WorkerProcesses.Others`.)
    fn began(context: *anyopaque, home: *Home) void {
        const self: *ServiceWorkerProcesses = @ptrCast(@alignCast(context));
        for (self.runs.values()) |run| if (run.home == home.number) self.sayStart(run);
    }

    fn ended(context: *anyopaque, home: *Home) void {
        const self: *ServiceWorkerProcesses = @ptrCast(@alignCast(context));
        for (self.runs.values()) |run| if (run.home == home.number) self.sayEnded(run);
    }

    /// The Manager lets go of `run` when it hears this.
    fn sayEnded(self: *ServiceWorkerProcesses, run: *const Run) void {
        self.manager.?.report(.{ .ended = .{ .worker = run.worker, .handle = run } });
    }

    /// Say `what` to `run`'s home. False: it has gone, and the Manager hears of that.
    fn tell(run: *const Run, what: ToProcess) bool {
        const self = run.processes orelse return false;
        const homes = self.homes.?;
        homes.lock();
        defer homes.unlock();
        const relay = self.relayOf(run) orelse return false;
        relay.tell(what);
        return true;
    }
};

/// Run Service Worker steps 7 to 9: its start status comes back as `Report.evaluated`.
fn start(manager: *Manager, values: *const manager_mod.WorkerStart) anyerror!Started {
    const self = manager.processes orelse return error.NoProcesses;
    const allocator = self.allocator;
    const homes = self.homes.?;
    var arena_state: std.heap.ArenaAllocator = .init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const site = try html.agent_clusters.siteOf(arena, registry_mod.storageKeyOrigin(values.storage_key));
    const bytes = try ipc.wire.encode(allocator, ToProcess, .{ .start = try .of(arena, values) });
    errdefer allocator.free(bytes);
    if (bytes.len > ipc.max_frame) return error.TooLong;
    const run = try allocator.create(Run);
    errdefer allocator.destroy(run);
    homes.lock();
    defer homes.unlock();
    try self.runs.ensureUnusedCapacity(allocator, 1);
    const home = try homes.homeOf(site) orelse return error.NoHome;
    run.* = .{ .processes = self, .allocator = allocator, .worker = values.worker_id, .home = home.number, .start = bytes };
    home.service_workers += 1;
    self.runs.putAssumeCapacity(run.worker, run);
    self.sayStart(run);
    return .{ .link = null, .handle = run };
}

fn dispatch(manager: *Manager, started: Started, event: registry_mod.LifecycleEvent, op: u64) void {
    const run: *Run = .of(started);
    if (!ServiceWorkerProcesses.tell(run, .{ .lifecycle = .{ .worker = run.worker, .event = event, .op = op } })) manager.report(.{ .lifecycle_done = .{ .op = op, .failed = true } });
}

/// (One whose home has gone is over: the Manager hears of the end.)
fn postMessage(_: *Manager, started: Started, message: *manager_mod.WorkerMessage, worker_id: u64, generation: u64) void {
    defer message.destroy();
    const run: *Run = .of(started);
    const self = run.processes orelse return;
    const homes = self.homes.?;
    homes.lock();
    defer homes.unlock();
    if (self.relayOf(run)) |relay| relay.tellMessage(worker_id, message, generation);
}

fn dispatchFunctional(manager: *Manager, started: Started, event: *FunctionalEvent, worker_id: u64, generation: u64) void {
    defer event.destroy();
    const lists = &event.kind.cookie_change;
    var arena: std.heap.ArenaAllocator = .init(manager.allocator);
    defer arena.deinit();
    const changed = itemsOf(arena.allocator(), lists.changed) catch &.{};
    const deleted = itemsOf(arena.allocator(), lists.deleted) catch &.{};
    _ = ServiceWorkerProcesses.tell(.of(started), .{ .cookie_change = .{ .worker = worker_id, .generation = generation, .registration = event.registration_id, .changed = changed, .deleted = deleted } });
}

/// Borrowed of `items`.
fn itemsOf(arena: Allocator, items: []const cookiestore.CookieListItem) Allocator.Error![]const messages.CookieItem {
    const said = try arena.alloc(messages.CookieItem, items.len);
    for (said, items) |*out, item| out.* = .{ .name = item.name, .value = item.value, .has_value = item.has_value };
    return said;
}

fn dispatchFetch(manager: *Manager, _: Started, fetch_dispatch: *manager_mod.FetchDispatch, worker_id: u64, generation: u64) void {
    fetch_dispatch.fail();
    manager.report(.{ .fetch_done = .{ .worker = worker_id, .generation = generation } });
}

fn terminate(_: *Manager, started: Started) void {
    const run: *Run = .of(started);
    const self = run.processes orelse return;
    const homes = self.homes.?;
    homes.lock();
    defer homes.unlock();
    if (self.relayOf(run)) |relay| return relay.tell(.{ .terminate = run.worker });
    // Its home has no process yet, and it never runs; or no more, and the Manager hears of that.
    const bytes = run.start orelse return;
    self.allocator.free(bytes);
    run.start = null;
    self.sayEnded(run);
}

fn letGo(_: *Manager, started: Started) void {
    const run: *Run = .of(started);
    defer run.destroy();
    const self = run.processes orelse return;
    const homes = self.homes.?;
    homes.lock();
    defer homes.unlock();
    _ = self.runs.swapRemove(run.worker);
    const home = homes.homes.get(run.home) orelse return;
    home.service_workers -= 1;
    homes.endIfIdle(home);
}
