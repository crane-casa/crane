//! A Browser's live workers: a supplement of its scope (runtime.BrowserScope,
//! docs/instances.md rule 2), reached through any realm of the Browser
//! (`ContextData.browser_scope`). A Profile's scope has one too: the shared
//! workers the Profile hosts and the workers they own (html
//! SharedWorkerManager.Home; lane conc1 B6a-1), terminated and joined at the
//! Profile's last release as a Browser's are at its end.
//!
//! Every worker the Browser runs - made by a window, or nested in another
//! worker - has its WorkerLink here from the moment its owner spawns its
//! thread until its end reaches the owner. The Browser's end terminates all
//! of them, then joins every thread (`terminateAll`, `joinAll`), before the
//! page's teardown and before the runtime's allocators go: the slab and arena
//! every platform object comes from must outlive every thread (workers design
//! 2.4). An outer worker's end does the same for the workers it owns
//! (`terminateOwnedBy`, `joinOwnedBy`): Blink's PerformShutdownOnWorkerThread
//! checks `child_threads_.empty()` - an outer worker does not end before its
//! children.

const std = @import("std");
const invariant = @import("invariant");
const Allocator = std.mem.Allocator;
const runtime = @import("runtime");
const engine = @import("engine");
const platform = @import("platform");
const WorkerLink = @import("worker_link.zig").WorkerLink;

const log = std.log.scoped(.worker_registry);

pub const WorkerRegistry = struct {
    allocator: Allocator,
    /// Protects `links` and `closed`. Never held across a join, or across a
    /// link's terminate (which takes the link's own lock).
    mutex: std.Io.Mutex = .init,
    /// Every registered link, each holding a reference.
    links: std.ArrayListUnmanaged(*WorkerLink) = .empty,
    /// The Browser is ending: no worker starts any more.
    closed: bool = false,
    /// The number of the last subtree walk (`markSubtreeLocked`). Under
    /// `mutex`.
    walk: u64 = 0,
    /// How long a terminated worker has for coming out of its script before the process ends without it (`joinThoseThatEnd`). A test makes it shorter.
    stuck_after_ms: u64 = 2000,
    /// What tabs of other processes were given while a worker of theirs may
    /// still wait to be made here (`giveAhead`), the newest of each. Under
    /// `mutex`.
    ahead: std.AutoArrayHashMapUnmanaged(Tab, Ahead) = .empty,
    last_ahead: u64 = 0,

    /// A tab: `WorkerLink.tab` and `WorkerLink.tab_token`.
    const Tab = struct { tab: u64, token: ?u64 };

    const Ahead = struct {
        region: ?@FieldType(Given, "region") = null,
        off_line: ?bool = null,
        /// Of the last word that is in it.
        number: u64 = 0,
    };

    pub fn init(allocator: Allocator) WorkerRegistry {
        return .{ .allocator = allocator };
    }

    /// The scope's end. Every thread was joined (`joinAll`); a link still
    /// registered is let go.
    pub fn deinit(self: *WorkerRegistry) void {
        for (self.links.items) |link| {
            invariant.assert(!link.hasThread(), @src());
            link.release();
        }
        self.links.deinit(self.allocator);
        self.ahead.deinit(self.allocator);
    }

    /// The registry of the Browser `realm` belongs to; null for a realm with
    /// none (a test realm).
    pub fn of(realm: runtime.Context) ?*WorkerRegistry {
        const scope = realm.browser_scope orelse return null;
        return scope.of(WorkerRegistry) catch null;
    }

    /// The registry of the Browser `realm` belongs to, if one was made; never
    /// makes one (a realm's end asks, and most realms never made a worker).
    pub fn existingOf(realm: runtime.Context) ?*WorkerRegistry {
        const scope = realm.browser_scope orelse return null;
        return scope.existing(WorkerRegistry);
    }

    /// Record a worker about to start: the registry takes a reference.
    /// error.Closed once the Browser is ending - the worker must not start.
    ///
    /// A nested worker started by a suspended worker starts suspended: its
    /// only owner is not actively needed, so neither is it (HTML 10.2.3,
    /// "actively needed": an owner that is a WorkerGlobalScope counts only
    /// while it is actively needed). Decided under the lock that
    /// `suspendOwnedByRealm` and `resumeOwnedByRealm` hold while they walk a
    /// worker's descendants, so a worker started while its owner is being
    /// suspended is either walked or sees its owner suspended here.
    pub fn register(self: *WorkerRegistry, link: *WorkerLink) error{ Closed, OutOfMemory }!void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        if (self.closed) return error.Closed;
        try self.links.ensureUnusedCapacity(self.allocator, 1);
        if (self.ownerLinkLocked(link)) |owner| {
            if (owner.isSuspended()) _ = link.suspendExecution();
            // It is of its owner's tab, whose time zone or locale may change as it starts, and
            // which may go off line.
            link.tab = owner.tab;
            link.tab_token = owner.tab_token;
            link.region = owner.regionNow();
            link.tab_off_line.store(owner.tab_off_line.load(.acquire), .release);
        } else if (self.ahead.get(.{ .tab = link.tab, .token = link.tab_token })) |its| {
            // Its page asked for it before it was given these, and they are here already.
            if (its.region) |region| link.region = region;
            if (its.off_line) |off_line| link.tab_off_line.store(off_line, .release);
        }
        self.links.appendAssumeCapacity(link.retain());
    }

    /// What a client gives a tab, or takes from it, for the tab's workers.
    pub const Given = union(enum) {
        /// Its time zone and its locale (html.emulated_region): a worker takes them between two of
        /// its tasks, as Blink's do (TimeZoneController::SetIcuTimeZoneAndNotifyV8 and
        /// LocaleController::UpdateLocale post to every worker thread).
        region: @import("html_core").window.host_overrides.Region,
        /// It is off line, or on line again (html.emulated_network): a worker hears of it in a task of
        /// its own.
        off_line: bool,
    };

    /// `given` is for each worker of the tab `tab`, nested ones too, from here on; `token`: `WorkerLink.tab_token`. Any
    /// thread.
    pub fn give(self: *WorkerRegistry, tab: u64, token: ?u64, given: Given) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        self.giveLocked(tab, token, given);
    }

    /// `give` for a tab of another process, on the thread that hears that process, in the order said: also for each worker that is registered from
    /// here on, until `settled` is told the number that this gives. One lock is held for both, so no worker is between them, and none is
    /// given the older of two words after the newer (GitHub #2346).
    pub fn giveAhead(self: *WorkerRegistry, tab: u64, token: ?u64, given: Given) Allocator.Error!u64 {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        const its = try self.ahead.getOrPutValue(self.allocator, .{ .tab = tab, .token = token }, .{});
        self.last_ahead += 1;
        its.value_ptr.number = self.last_ahead;
        switch (given) {
            .region => |region| its.value_ptr.region = region,
            .off_line => |off_line| its.value_ptr.off_line = off_line,
        }
        self.giveLocked(tab, token, given);
        return self.last_ahead;
    }

    /// Every worker that was asked for before the word `number` was given is registered: the ones that are asked for after it are asked for with what it
    /// says. The table keeps nothing for a tab whose last word that was.
    pub fn settled(self: *WorkerRegistry, tab: u64, token: ?u64, number: u64) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        const key: Tab = .{ .tab = tab, .token = token };
        if ((self.ahead.get(key) orelse return).number == number) _ = self.ahead.swapRemove(key);
    }

    fn giveLocked(self: *WorkerRegistry, tab: u64, token: ?u64, given: Given) void {
        for (self.links.items) |link| if (link.tab == tab and link.tab_token == token) switch (given) {
            .region => |region| link.setRegion(region),
            .off_line => |off_line| link.setTabOffLine(off_line),
        };
    }

    /// The registered link of the worker that owns `link` - the one whose
    /// loop `link` posts to - when its owner is a worker. Under the lock.
    fn ownerLinkLocked(self: *WorkerRegistry, link: *const WorkerLink) ?*WorkerLink {
        for (self.links.items) |registered| {
            if (registered.worker_sink == link.owner_sink) return registered;
        }
        return null;
    }

    // ------------------------------------------------------------------------
    // Suspending workers (HTML 10.2.3-10.2.4)
    // ------------------------------------------------------------------------
    //
    // A dedicated worker's owner set is the Document of the Window that made
    // its Worker object, or - nested - the worker that made it. While that
    // Document is in the back/forward cache it is not fully active, so the
    // worker is not "actively needed", and neither is any worker it owns;
    // they are still "permissible" (their owner sets are not empty), so they
    // are "suspendable", and "run a worker" step 8 suspends them until the
    // Document is fully active again (`resumeOwnedByRealm`) or it is
    // destroyed - its unloading cleanup terminates them
    // (`terminateOwnedByRealm`). Chrome freezes a cached page's dedicated
    // workers the same way (DedicatedWorker::ContextLifecycleStateChanged:
    // kFrozen -> WorkerThread Freeze, kRunning -> Resume); Firefox and
    // Safari keep and restore them too (back-forward-cache/eligibility/
    // dedicated-worker.html passes in all three on wpt.fyi).

    /// Suspend every worker whose Worker object lives in `owner_realm` - a
    /// Window's realm whose Document the back/forward cache keeps - and
    /// every worker those own, transitively. How many it suspended.
    pub fn suspendOwnedByRealm(self: *WorkerRegistry, owner_realm: *const anyopaque) usize {
        return self.markOwnedByRealm(owner_realm, true);
    }

    /// The Document of `owner_realm` is fully active again: every worker it
    /// owns, and theirs, resumes. How many it resumed.
    pub fn resumeOwnedByRealm(self: *WorkerRegistry, owner_realm: *const anyopaque) usize {
        return self.markOwnedByRealm(owner_realm, false);
    }

    /// Suspend (or resume) `root` and every worker it owns, transitively:
    /// a shared worker whose owners are all cached (SharedWorkerManager).
    pub fn markSubtree(self: *WorkerRegistry, root: *WorkerLink, suspend_it: bool) usize {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        return self.markSubtreeLocked(root, suspend_it);
    }

    fn markOwnedByRealm(self: *WorkerRegistry, owner_realm: *const anyopaque, suspend_it: bool) usize {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        var marked: usize = 0;
        for (self.links.items) |link| {
            if (link.owner_realm != owner_realm) continue;
            marked += self.markSubtreeLocked(link, suspend_it);
        }
        return marked;
    }

    /// `root` and its descendants - each link whose owner sink is the worker
    /// sink of a link already in the subtree - suspended or resumed, under
    /// the lock. A link's mark never takes the registry's lock (a flag and a
    /// post), so it is safe here. No memory: each link carries the walk's
    /// number (`WorkerLink.registry_walk`, the registry's, under its lock),
    /// and passes over the list repeat until one adds nothing - nesting is
    /// shallow and a registry holds tens of links.
    fn markSubtreeLocked(self: *WorkerRegistry, root: *WorkerLink, suspend_it: bool) usize {
        self.walk +%= 1;
        const walk = self.walk;
        var marked: usize = 0;
        root.registry_walk = walk;
        if (mark(root, suspend_it)) marked += 1;
        var grew = true;
        while (grew) {
            grew = false;
            for (self.links.items) |link| {
                if (link.registry_walk == walk) continue;
                const owner = self.ownerLinkLocked(link) orelse continue;
                if (owner.registry_walk != walk) continue;
                link.registry_walk = walk;
                if (mark(link, suspend_it)) marked += 1;
                grew = true;
            }
        }
        return marked;
    }

    /// The worker at the top of `link`'s owner chain: `link` itself when its
    /// owner is not a worker - a dedicated worker made by a Window (its
    /// `owner_realm` is the Window's), or a shared worker - else its owner's
    /// root. Retained: the caller releases it. Bounded by the registry's
    /// size, so a chain that loops ends.
    pub fn ownerChainRoot(self: *WorkerRegistry, link: *WorkerLink) *WorkerLink {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        var current = link;
        var steps: usize = 0;
        while (steps <= self.links.items.len) : (steps += 1) {
            current = self.ownerLinkLocked(current) orelse break;
        }
        return current.retain();
    }

    fn mark(link: *WorkerLink, suspend_it: bool) bool {
        return if (suspend_it) link.suspendExecution() else link.resumeFromSuspension();
    }

    /// Where `pastHoldBudget` looks: the workers whose Worker objects live
    /// in a realm (`owned_by`, compared only) and the workers they own,
    /// transitively - or a worker (`root`, a shared one) and those it owns.
    pub const Subtree = union(enum) {
        owned_by: *const anyopaque,
        root: *WorkerLink,
    };

    /// A suspended worker in `subtree` that holds more than its hold budget
    /// (runtime.task_sink `hold_budget_bytes`: its suspension's charges
    /// passed it, so its trip came, answered or not), retained - the caller
    /// releases it; null for none. A page the back/forward cache has just
    /// stored asks it of the workers it keeps suspended: a trip answered
    /// before the page was stored found no page to doom
    /// (html.worker_host.dedicatedWorkersCached, GitHub #670). The walk is
    /// `markSubtreeLocked`'s, marking nothing.
    pub fn pastHoldBudget(self: *WorkerRegistry, subtree: Subtree) ?*WorkerLink {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        self.walk +%= 1;
        const walk = self.walk;
        for (self.links.items) |link| {
            const top = switch (subtree) {
                .owned_by => |realm| link.owner_realm == realm,
                .root => |root| link == root,
            };
            if (!top) continue;
            link.registry_walk = walk;
            if (holdsPastBudget(link)) return link.retain();
        }
        var grew = true;
        while (grew) {
            grew = false;
            for (self.links.items) |link| {
                if (link.registry_walk == walk) continue;
                const owner = self.ownerLinkLocked(link) orelse continue;
                if (owner.registry_walk != walk) continue;
                link.registry_walk = walk;
                if (holdsPastBudget(link)) return link.retain();
                grew = true;
            }
        }
        return null;
    }

    fn holdsPastBudget(link: *WorkerLink) bool {
        return link.isSuspended() and link.worker_sink.heldBytes() > runtime.task_sink.hold_budget_bytes;
    }

    /// The worker has ended and its owner has joined its thread: forget it.
    pub fn unregister(self: *WorkerRegistry, link: *WorkerLink) void {
        const found = blk: {
            std.Io.Threaded.mutexLockUncancelable(&self.mutex);
            defer std.Io.Threaded.mutexUnlock(&self.mutex);
            for (self.links.items, 0..) |registered, i| {
                if (registered == link) {
                    _ = self.links.swapRemove(i);
                    break :blk true;
                }
            }
            break :blk false;
        };
        if (found) link.release();
    }

    /// Whether a registered worker owned by `realm` has not ended. A
    /// snapshot: a worker may start or end as soon as the lock drops.
    pub fn ownsAny(self: *WorkerRegistry, realm: *const anyopaque) bool {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        for (self.links.items) |link| {
            if (link.owner_realm != realm) continue;
            if (link.state.load(.acquire) != .ended) return true;
        }
        return false;
    }

    /// How many workers are registered.
    pub fn count(self: *WorkerRegistry) usize {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        return self.links.items.len;
    }

    // ------------------------------------------------------------------------
    // Memory pressure (docs/platform-protocol.md section 7)
    // ------------------------------------------------------------------------

    /// A critical memory-pressure event reached the Browser: every worker
    /// collects its own agent's garbage, on its own thread - a task posted
    /// to its loop, as blink::MemoryPressureNotificationToAllIsolates posts
    /// one to each worker thread and WebKit's releaseMemory asks each
    /// worker thread (src/browser/platform_events.zig has the evidence).
    /// Any thread - the platform's observer's. How many workers took the
    /// task: a worker that has ended, or is ending, drops it; one still
    /// starting runs it once its loop runs; a suspended one when it resumes.
    ///
    /// Under the lock, as the suspend walk posts: a post takes only the
    /// worker's sink's lock, which no path holds while taking this one.
    ///
    /// The task's data is the link, with NO reference of its own: a task
    /// runs only inside the worker's loop, whose thread holds the worker
    /// side's reference for as long as the loop runs, and a task that never
    /// runs is dropped without touching the link. (A reference here would
    /// be a cycle - the link owns the sink the task waits in - that nothing
    /// ends for a worker whose loop never started.)
    pub fn collectUnderPressure(self: *WorkerRegistry) usize {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        var posted: usize = 0;
        for (self.links.items) |link| {
            if (link.worker_sink.post(.{ .run = collectOnWorkerThread, .drop = dropNothing, .data = link, .source = .internal })) posted += 1;
        }
        return posted;
    }

    /// The worker's task for a critical memory-pressure event, on the
    /// worker's own thread: everything that can be collected is, before it
    /// returns (engine.notifyMemoryPressure). The allocator's free memory is
    /// the process's, returned once, by the window loop's task.
    fn collectOnWorkerThread(data: ?*anyopaque) void {
        const link: *WorkerLink = @ptrCast(@alignCast(data.?));
        if (link.agentOnOwnThread()) |agent| engine.notifyMemoryPressure(agent, .critical);
    }

    fn dropNothing(_: ?*anyopaque) void {}

    /// The Browser's end, first half: no worker starts from now on, and
    /// every running one is terminated ("terminate a worker" - its script
    /// aborted, its loop woken to end).
    pub fn terminateAll(self: *WorkerRegistry) void {
        var links = self.snapshot(null, true) catch return self.terminateEachLocked(null);
        defer self.releaseSnapshot(&links);
        for (links.items) |link| _ = link.terminate();
    }

    /// The Browser's end, second half: join every worker's thread, until none
    /// is left - a worker ending may have started another (before
    /// `terminateAll` closed the registry), and an outer worker joins its
    /// children itself first.
    pub fn joinAll(self: *WorkerRegistry) void {
        while (self.nextWithThread(null)) |link| {
            defer link.release();
            link.join();
        }
    }

    /// `joinAll` for a process that ends behind it: but for the workers that do not end. V8 takes every
    /// check for a request to stop out of some loops (GitHub #1613), and such a worker ends with the
    /// process alone, as in Chrome, Firefox and Safari. So does one that waits in its end for a worker of its own that is such.
    ///
    /// The limit is the script's and nothing else's: a worker that is out of it has its realm and its agent taken apart, which
    /// always ends, and the requests that it wants sent whatever becomes of it are the page's only then (GitHub #1636). On a busy
    /// machine that took more than the two seconds that both had together, and the requests were lost (GitHub #2488).
    pub fn joinThoseThatEnd(self: *WorkerRegistry) void {
        const until_ns = platform.monotonicNow().ns + self.stuck_after_ms * std.time.ns_per_ms;
        while (true) {
            switch (self.whoRuns()) {
                .nobody => return self.joinAll(),
                .in_script => if (platform.monotonicNow().ns >= until_ns) return log.warn("a worker's script cannot be stopped: the browser ends without it", .{}),
                .on_its_way_out => {},
            }
            platform.sleepThread(std.time.ns_per_ms);
        }
    }

    /// Of the workers that have not come to their end: whether one does by itself. `in_script`: each is in its script, or waits for one that is.
    fn whoRuns(self: *WorkerRegistry) enum { nobody, in_script, on_its_way_out } {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        self.walk +%= 1;
        var some_in_script = false;
        for (self.links.items) |link| {
            if (!link.runs() or link.is_out_of_script.load(.acquire)) continue;
            some_in_script = true;
            var above: ?*WorkerLink = link;
            while (above) |one| : (above = self.ownerLinkLocked(one)) one.registry_walk = self.walk;
        }
        for (self.links.items) |link| if (link.runs() and link.registry_walk != self.walk) return .on_its_way_out;
        return if (some_in_script) .in_script else .nobody;
    }

    /// An outer worker's end: terminate the workers whose owner's loop posts
    /// through `owner_sink` - its own.
    pub fn terminateOwnedBy(self: *WorkerRegistry, owner_sink: *runtime.TaskSink) void {
        var links = self.snapshot(owner_sink, false) catch return self.terminateEachLocked(owner_sink);
        defer self.releaseSnapshot(&links);
        for (links.items) |link| _ = link.terminate();
    }

    /// The realm `owner_realm` ends - its document is destroyed, or its
    /// worker has ended: "terminate a worker" for every worker whose Worker
    /// object lives in it (the worker is no longer actively needed - HTML
    /// 10.2.3, and Blink's DedicatedWorker::ContextDestroyed). Their ends
    /// reach the realm's loop, or are dropped with it; their threads are
    /// joined there, or by the Browser's end.
    pub fn terminateOwnedByRealm(self: *WorkerRegistry, owner_realm: *const anyopaque) void {
        var links = self.snapshotByRealm(owner_realm) catch return self.terminateRealmEachLocked(owner_realm);
        defer self.releaseSnapshot(&links);
        for (links.items) |link| _ = link.terminate();
    }

    /// An outer worker's end: join the threads of the workers it owns.
    pub fn joinOwnedBy(self: *WorkerRegistry, owner_sink: *runtime.TaskSink) void {
        while (self.nextWithThread(owner_sink)) |link| {
            defer link.release();
            link.join();
        }
    }

    /// The registered links (each retained) whose owner sink is `owner`, or
    /// all of them; `close` closes the registry in the same critical section.
    fn snapshot(self: *WorkerRegistry, owner: ?*runtime.TaskSink, close: bool) Allocator.Error!std.ArrayListUnmanaged(*WorkerLink) {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        if (close) self.closed = true;
        var list: std.ArrayListUnmanaged(*WorkerLink) = .empty;
        errdefer list.deinit(self.allocator);
        try list.ensureTotalCapacity(self.allocator, self.links.items.len);
        for (self.links.items) |link| {
            if (owner) |sink| if (link.owner_sink != sink) continue;
            list.appendAssumeCapacity(link.retain());
        }
        return list;
    }

    /// The registered links (each retained) whose owner realm is `realm`.
    fn snapshotByRealm(self: *WorkerRegistry, realm: *const anyopaque) Allocator.Error!std.ArrayListUnmanaged(*WorkerLink) {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        var list: std.ArrayListUnmanaged(*WorkerLink) = .empty;
        errdefer list.deinit(self.allocator);
        for (self.links.items) |link| {
            if (link.owner_realm != realm) continue;
            try list.append(self.allocator, link.retain());
        }
        return list;
    }

    fn terminateRealmEachLocked(self: *WorkerRegistry, realm: *const anyopaque) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        for (self.links.items) |link| {
            if (link.owner_realm == realm) _ = link.terminate();
        }
    }

    fn releaseSnapshot(self: *WorkerRegistry, list: *std.ArrayListUnmanaged(*WorkerLink)) void {
        for (list.items) |link| link.release();
        list.deinit(self.allocator);
    }

    /// No memory for a snapshot: terminate under the registry's lock. A
    /// link's terminate takes only the link's own lock, which no path holds
    /// while taking this one.
    fn terminateEachLocked(self: *WorkerRegistry, owner: ?*runtime.TaskSink) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        if (owner == null) self.closed = true;
        for (self.links.items) |link| {
            if (owner) |sink| if (link.owner_sink != sink) continue;
            _ = link.terminate();
        }
    }

    /// A registered link (retained) with a thread nobody has joined.
    fn nextWithThread(self: *WorkerRegistry, owner: ?*runtime.TaskSink) ?*WorkerLink {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        for (self.links.items) |link| {
            if (owner) |sink| if (link.owner_sink != sink) continue;
            if (link.hasThread()) return link.retain();
        }
        return null;
    }
};
