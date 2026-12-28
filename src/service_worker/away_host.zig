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
const fetch = @import("fetch");
const away_fetch = @import("away_fetch.zig");
const Call = fetch.internal.service_worker_fetch.Call;
const BodyRelay = fetch.internal.service_worker_fetch.BodyRelay;
const FetchDispatch = manager_mod.FetchDispatch;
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
    .dispatch = dispatchLifecycle,
    .post_message = postMessage,
    .dispatch_fetch = dispatchFetch,
    .dispatch_functional = dispatchFunctional,
    .terminate = terminate,
    .let_go = letGo,
};

/// A service worker that the Manager has started, until that lets go of it (`Started.handle`).
const Run = struct {
    /// Null: the browser context goes (`ServiceWorkerProcesses.leave`). The Manager's lock's.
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
    /// The browser context's, both, there from the first process on, the same until this goes, and after this.
    homes: ?*WorkerProcesses = null,
    manager: ?*Manager = null,
    /// The browser's ends of all its processes, by their numbers.
    relays: std.AutoArrayHashMapUnmanaged(u64, *ServiceWorkerRelay) = .empty,
    /// By the service workers' numbers.
    runs: std.AutoArrayHashMapUnmanaged(u64, *Run) = .empty,
    /// The fetches of one process that another one's worker answers, by the browser's own numbers.
    fetches: std.AutoArrayHashMapUnmanaged(u64, Between) = .empty,
    /// The same, by who asks and what that calls them.
    asked: std.AutoArrayHashMapUnmanaged(Asked, u64) = .empty,
    /// And who hears of those that no worker is told of any more.
    failing: std.AutoArrayHashMapUnmanaged(u64, *Failing) = .empty,
    last_fetch: u64 = 0,
    /// The Manager's lock's: what the processes were told.
    has_registrations: bool = false,

    /// A process, by its number, and its own number for a fetch.
    const Asked = struct { process: u64, number: u64 };

    /// One fetch: of what crosses it has nothing but what came before its worker ran.
    const Between = struct {
        allocator: Allocator,
        /// Who asks (`Asked`).
        asker: u64,
        asked_as: u64,
        /// The client that is reserved for it, the registry's; 0: none.
        reserved: u64,
        /// The process of its worker, once that is told of it; 0: not yet.
        home: u64 = 0,
        /// The `FromProcess.fetch`, and what came of its body since, until that. OWNED.
        message: []u8,
        pieces: std.ArrayListUnmanaged(Piece) = .empty,
        kept: usize = 0,
        /// What it is, should its worker go without an answer.
        left: manager_mod.LeftFetch,
        /// Which of the two bodies may still come.
        has_request_body: bool,
        has_answer_body: bool = false,
        is_answered: bool = false,

        const Piece = struct { bytes: []u8, end: BodyRelay.End };

        fn isDone(self: *const Between) bool {
            return self.is_answered and !self.has_request_body and !self.has_answer_body;
        }

        /// A piece of the request's body, whose worker is not there yet. No more of them come unread (`Outgoing`).
        fn keep(self: *Between, said: *const messages.Piece) ipc.wire.Error!void {
            self.kept += said.bytes.len;
            if (self.kept > away_fetch.window + away_fetch.piece) return error.Malformed;
            const bytes = try self.allocator.dupe(u8, said.bytes);
            errdefer self.allocator.free(bytes);
            try self.pieces.append(self.allocator, .{ .bytes = bytes, .end = said.end });
        }

        fn dropMessage(self: *Between) void {
            self.allocator.free(self.message);
            self.message = &.{};
            for (self.pieces.items) |its| self.allocator.free(its.bytes);
            self.pieces.clearAndFree(self.allocator);
        }
    };

    pub fn init(allocator: Allocator) ServiceWorkerProcesses {
        return .{ .allocator = allocator };
    }

    /// Every process of the context has gone. (The Manager, which is older, ends after this, and its thread goes on until then: a worker may be
    /// on its way to a home that never comes, and a fetch wait for it.)
    pub fn deinit(self: *ServiceWorkerProcesses) void {
        invariant.assert(self.relays.count() == 0, @src());
        if (self.manager) |manager| manager.forgetProcesses();
        self.failing.deinit(self.allocator);
        self.runs.deinit(self.allocator);
        self.relays.deinit(self.allocator);
        for (self.fetches.values()) |*between| between.dropMessage();
        self.fetches.deinit(self.allocator);
        self.asked.deinit(self.allocator);
    }

    /// The Manager's lock held: nothing of its, nor of the list of homes, leads here from now on.
    pub fn leave(self: *ServiceWorkerProcesses) void {
        const homes = self.homes.?;
        homes.lock();
        defer homes.unlock();
        homes.others = null;
        for (self.runs.values()) |run| run.processes = null;
        for (self.failing.values()) |its| its.processes = null;
    }

    /// The Manager's lock held: `relay`'s process is one of them.
    pub fn add(self: *ServiceWorkerProcesses, manager: *Manager, relay: *ServiceWorkerRelay) Allocator.Error!void {
        const homes = relay.shared.processes;
        homes.lock();
        defer homes.unlock();
        try self.relays.put(self.allocator, relay.processNumber(), relay);
        // Written once, by the first process, before it says anything: whoever wants the lock of `homes` reads it with none.
        if (self.homes == null) {
            self.homes = homes;
            self.manager = manager;
            homes.others = .{ .context = self, .began = began, .ended = ended };
        }
        if (self.has_registrations) relay.tell(.{ .has_registrations = true });
    }

    pub fn remove(self: *ServiceWorkerProcesses, relay: *ServiceWorkerRelay) void {
        // (Before that of the homes: `answerOfNobody` reads the registry.)
        const manager = self.manager.?;
        manager.lock();
        defer manager.unlock();
        const homes = self.homes.?;
        homes.lock();
        defer homes.unlock();
        const number = relay.processNumber();
        _ = self.relays.swapRemove(number);
        // Its workers have ended with it, and the Manager knows before anybody hears of that whose next fetch is for the next run (Registry.workerStopping):
        // each is `ended` as soon as its home is no more.
        for (self.runs.values()) |run| if (homes.homes.get(run.home)) |home| if (home.relay == relay.shared) {
            manager.report(.{ .stopping = .{ .worker = run.worker } });
        };
        // Its fetches go; and those that a worker in it was to answer have none that does.
        var i = self.fetches.count();
        while (i > 0) {
            i -= 1;
            const between = &self.fetches.values()[i];
            if (between.asker != number and between.home != number) continue;
            const its = self.fetches.keys()[i];
            if (between.asker == number) {
                if (self.relays.get(between.home)) |home| home.tell(.{ .fetch_cancelled = .{ .asks = false, .number = its } });
            } else if (self.relays.get(between.asker)) |asker| {
                const name: messages.FetchName = .{ .asks = true, .number = between.asked_as };
                if (!between.is_answered) self.answerOfNobody(asker, between, .unknown);
                if (between.has_answer_body) asker.tell(.{ .body = .{ .of = name, .bytes = "", .end = .errored } });
                if (between.has_request_body) asker.tell(.{ .fetch_cancelled = name });
            }
            self.dropFetch(its);
        }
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
        run.allocator.free(bytes);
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

    // ------------------------------------------------------------------
    // Fetches between two processes
    // ------------------------------------------------------------------

    /// Both locks held: `asker` hears that no service worker answers `between` any more.
    fn answerOfNobody(self: *ServiceWorkerProcesses, asker: *ServiceWorkerRelay, between: *const Between, respond_with: manager_mod.RespondWith) void {
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        const answer: away_fetch.WireAnswer = switch (manager_mod.answerOfNobody(between.left, respond_with)) {
            .fallback => .fallback,
            else => .network_error,
        };
        // (The document that the network's answer makes is a client of the registration's all the same.)
        const facts = if (between.reserved != 0) self.manager.?.reservedFactsNow(arena.allocator(), between.reserved) catch null else null;
        asker.tell(.{ .fetch_answer = .{ .number = between.asked_as, .reserved = facts, .answer = answer } });
    }

    fn dropFetch(self: *ServiceWorkerProcesses, number: u64) void {
        var gone = self.fetches.fetchSwapRemove(number) orelse return;
        _ = self.asked.swapRemove(.{ .process = gone.value.asker, .number = gone.value.asked_as });
        gone.value.dropMessage();
    }

    fn dropIfDone(self: *ServiceWorkerProcesses, number: u64) void {
        if (self.fetches.getPtr(number)) |between| if (between.isDone()) self.dropFetch(number);
    }

    /// The Manager's lock not held: `relay`'s process asks for a fetch that the service worker of `facts` answers. `message`: what it said, `new`, whose
    /// `request` (taken) the Manager has looked at. `reserved`: the registry's environment for its client; 0: none is reserved.
    pub fn beginFetch(self: *ServiceWorkerProcesses, manager: *Manager, relay: *ServiceWorkerRelay, new: *const messages.NewFetch, message: []const u8, request: *?*fetch.internal.InternalRequest, facts: *Manager.FetchEventFacts, reserved: u64) ipc.wire.Error!void {
        const dispatch = try self.listFetch(manager, relay, new, message, request, facts, reserved);
        manager.report(.{ .fetch = dispatch });
    }

    fn listFetch(self: *ServiceWorkerProcesses, manager: *Manager, relay: *ServiceWorkerRelay, new: *const messages.NewFetch, message: []const u8, request: *?*fetch.internal.InternalRequest, facts: *Manager.FetchEventFacts, reserved: u64) ipc.wire.Error!*FetchDispatch {
        const allocator = self.allocator;
        const homes = self.homes.?;
        homes.lock();
        defer homes.unlock();
        const asked: Asked = .{ .process = relay.processNumber(), .number = new.number };
        if (self.asked.contains(asked)) return error.Malformed;
        try self.asked.ensureUnusedCapacity(allocator, 1);
        try self.fetches.ensureUnusedCapacity(allocator, 1);
        try self.failing.ensureUnusedCapacity(allocator, 1);
        const kept = try allocator.dupe(u8, message);
        errdefer allocator.free(kept);
        const failing = try manager.allocator.create(Failing);
        errdefer manager.allocator.destroy(failing);
        const call = try Call.create(manager.allocator);
        errdefer manager.allocator.destroy(call);
        const dispatch = try FetchDispatch.create(manager.allocator, call, request.*.?, facts, new.replaces_client_id, new.timing_start);
        request.* = null;
        self.last_fetch += 1;
        const number = self.last_fetch;
        self.asked.putAssumeCapacityNoClobber(asked, number);
        self.fetches.putAssumeCapacityNoClobber(number, .{
            .allocator = allocator,
            .asker = asked.process,
            .asked_as = asked.number,
            .reserved = reserved,
            .message = kept,
            .left = .of(dispatch.request),
            .has_request_body = new.request.body == .parts or new.request.body == .stream,
        });
        failing.* = .{ .allocator = manager.allocator, .processes = self, .number = number };
        self.failing.putAssumeCapacityNoClobber(number, failing);
        call.asker_elsewhere = .{ .context = failing, .answered = Failing.answered, .drop = Failing.drop };
        // (The fetching side's reference: `self.fetches` stands for it.)
        call.release();
        dispatch.elsewhere = number;
        if (facts.race) relay.tell(.{ .fetch_races = new.number });
        return dispatch;
    }

    /// A fetch whose worker is never told of it (`FetchDispatch.fail`).
    const Failing = struct {
        allocator: Allocator,
        /// Null: the browser context goes, and nobody hears of it. (Whoever has the dispatch has the Manager's lock, or comes after `leave`.)
        processes: ?*ServiceWorkerProcesses,
        number: u64,

        /// `FetchDispatch.fail`, under the Manager's lock; or `drop`, which has none.
        fn answered(context: *anyopaque, value: Call.Answer) void {
            const self: *Failing = @ptrCast(@alignCast(context));
            fetch.internal.service_worker_fetch.freeAnswer(value);
            defer self.allocator.destroy(self);
            const number = self.number;
            const processes = self.processes orelse return;
            const homes = processes.homes.?;
            homes.lock();
            defer homes.unlock();
            _ = processes.failing.swapRemove(number);
            const between = processes.fetches.getPtr(number) orelse return;
            if (processes.relays.get(between.asker)) |asker| {
                if (value == .fallback) processes.answerOfNobody(asker, between, .not_called) else asker.tell(.{ .fetch_answer = .{ .number = between.asked_as, .reserved = null, .answer = .network_error } });
                if (between.has_request_body) asker.tell(.{ .fetch_cancelled = .{ .asks = true, .number = between.asked_as } });
            }
            processes.dropFetch(number);
        }

        fn drop(context: *anyopaque) void {
            const self: *Failing = @ptrCast(@alignCast(context));
            defer self.allocator.destroy(self);
            const processes = self.processes orelse return;
            const homes = processes.homes.?;
            homes.lock();
            defer homes.unlock();
            _ = processes.failing.swapRemove(self.number);
        }
    };

    const Told = enum { told, given_up, no_home };

    /// The home of `run`'s worker is told of the fetch `number`, and of what came of its request's body meanwhile.
    fn tellFetch(self: *ServiceWorkerProcesses, run: *const Run, dispatch: *const FetchDispatch, generation: u64) (Allocator.Error || error{Malformed})!Told {
        const homes = self.homes.?;
        homes.lock();
        defer homes.unlock();
        const number = dispatch.elsewhere;
        const between = self.fetches.getPtr(number) orelse return .given_up;
        const relay = self.relayOf(run) orelse return .no_home;
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        const said = (try ipc.wire.decode(between.message, arena.allocator(), messages.FromProcess)).fetch;
        relay.tell(.{ .fetch = .{
            .worker = run.worker,
            .generation = generation,
            .number = number,
            .registration = dispatch.registration_id,
            .soft_update = dispatch.soft_update,
            .request = said.request,
            .client_id = dispatch.client_id,
            .resulting_client_id = dispatch.resulting_client_id,
            .replaces_client_id = dispatch.replaces_client_id,
            .preload_header = dispatch.preload_header,
            .timing_start = dispatch.timing_start,
        } });
        between.home = relay.processNumber();
        for (between.pieces.items) |its| relay.tell(.{ .body = .{ .of = .{ .asks = false, .number = number }, .bytes = its.bytes, .end = its.end } });
        between.dropMessage();
        return .told;
    }

    /// Whose fetch `of` is, as `from` calls it.
    fn numberOf(self: *ServiceWorkerProcesses, from: *const ServiceWorkerRelay, of: messages.FetchName) ?u64 {
        const process = from.processNumber();
        if (of.asks) return self.asked.get(.{ .process = process, .number = of.number });
        return if ((self.fetches.get(of.number) orelse return null).home == process) of.number else null;
    }

    /// Any of the four: what is of no fetch is of one that has ended meanwhile.
    pub fn passBody(self: *ServiceWorkerProcesses, from: *ServiceWorkerRelay, said: *const messages.Piece) ipc.wire.Error!void {
        const homes = self.homes.?;
        homes.lock();
        defer homes.unlock();
        const number = self.numberOf(from, said.of) orelse return;
        const between = self.fetches.getPtr(number).?;
        if (said.of.asks) {
            if (said.end != .open) between.has_request_body = false;
            if (self.relays.get(between.home)) |home| {
                home.tell(.{ .body = .{ .of = .{ .asks = false, .number = number }, .bytes = said.bytes, .end = said.end } });
            } else try between.keep(said);
        } else {
            if (said.end != .open) between.has_answer_body = false;
            if (self.relays.get(between.asker)) |asker| asker.tell(.{ .body = .{ .of = .{ .asks = true, .number = between.asked_as }, .bytes = said.bytes, .end = said.end } });
        }
        self.dropIfDone(number);
    }

    pub fn passTaken(self: *ServiceWorkerProcesses, from: *const ServiceWorkerRelay, of: messages.FetchName, bytes: u64) void {
        const homes = self.homes.?;
        homes.lock();
        defer homes.unlock();
        const number = self.numberOf(from, of) orelse return;
        const other, const name = self.otherOf(number, of) orelse return;
        other.tell(.{ .body_taken = .{ .of = name, .bytes = bytes } });
    }

    /// The other process of the fetch `number`, and what the fetch is called there.
    fn otherOf(self: *ServiceWorkerProcesses, number: u64, of: messages.FetchName) ?struct { *ServiceWorkerRelay, messages.FetchName } {
        const between = self.fetches.getPtr(number).?;
        if (of.asks) return .{ self.relays.get(between.home) orelse return null, .{ .asks = false, .number = number } };
        return .{ self.relays.get(between.asker) orelse return null, .{ .asks = true, .number = between.asked_as } };
    }

    pub fn passCancel(self: *ServiceWorkerProcesses, from: *const ServiceWorkerRelay, of: messages.FetchName) void {
        const homes = self.homes.?;
        homes.lock();
        defer homes.unlock();
        const number = self.numberOf(from, of) orelse return;
        if (self.otherOf(number, of)) |both| both[0].tell(.{ .fetch_cancelled = both[1] });
        // Whoever asked wants nothing more of it; whoever answers, nothing of the request's body.
        if (of.asks) return self.dropFetch(number);
        self.fetches.getPtr(number).?.has_request_body = false;
        self.dropIfDone(number);
    }

    /// `from`, which has the worker, has answered the fetch `number`.
    pub fn passAnswer(self: *ServiceWorkerProcesses, from: *const ServiceWorkerRelay, arena: Allocator, number: u64, said: *const away_fetch.WireAnswer) Allocator.Error!void {
        const homes = self.homes.?;
        const reserved = reserved: {
            homes.lock();
            defer homes.unlock();
            const its = self.numberOf(from, .{ .asks = false, .number = number }) orelse return;
            break :reserved self.fetches.get(its).?.reserved;
        };
        // (Its document or its script is made by this answer: the client is taken over then.)
        const facts = if (reserved != 0) try self.manager.?.reservedFacts(arena, reserved) else null;
        homes.lock();
        defer homes.unlock();
        const between = self.fetches.getPtr(number) orelse return;
        if (between.is_answered) return;
        between.is_answered = true;
        between.has_answer_body = said.* == .response and said.response.has_body;
        if (self.relays.get(between.asker)) |asker| asker.tell(.{ .fetch_answer = .{ .number = between.asked_as, .reserved = facts, .answer = said.* } });
        self.dropIfDone(number);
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
    const allocator = manager.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const site = try html.agent_clusters.siteOf(arena, registry_mod.storageKeyOrigin(values.storage_key));
    const bytes = try ipc.wire.encode(allocator, ToProcess, .{ .start = try .of(arena, values) });
    errdefer allocator.free(bytes);
    if (bytes.len > ipc.max_frame) return error.TooLong;
    const run = try allocator.create(Run);
    errdefer allocator.destroy(run);
    // (As for each of the other steps: the browser context's processes may go at any time.)
    manager.lock();
    defer manager.unlock();
    const self = manager.processes orelse return error.NoProcesses;
    const homes = self.homes.?;
    homes.lock();
    defer homes.unlock();
    try self.runs.ensureUnusedCapacity(self.allocator, 1);
    const home = try homes.homeOf(site) orelse return error.NoHome;
    run.* = .{ .processes = self, .allocator = allocator, .worker = values.worker_id, .home = home.number, .start = bytes };
    home.service_workers += 1;
    self.runs.putAssumeCapacity(run.worker, run);
    self.sayStart(run);
    return .{ .link = null, .handle = run };
}

fn dispatchLifecycle(manager: *Manager, started: Started, event: registry_mod.LifecycleEvent, op: u64) void {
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

fn dispatchFetch(manager: *Manager, started: Started, dispatch: *FetchDispatch, worker_id: u64, generation: u64) void {
    const run: *Run = .of(started);
    const self = run.processes orelse return dispatch.fail();
    const told = self.tellFetch(run, dispatch, generation) catch return dispatch.fail();
    switch (told) {
        .told => dispatch.destroy(),
        // Nobody asks any more: its event is not fired, and is over (fetch_event.fire).
        .given_up => {
            dispatch.destroy();
            manager.report(.{ .fetch_done = .{ .worker = worker_id, .generation = generation } });
        },
        // (The Manager hears of the home's end.)
        .no_home => dispatch.fail(),
    }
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
    run.allocator.free(bytes);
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
