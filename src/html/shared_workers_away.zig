//! Shared workers of pages in processes of their own (GitHub #691, docs/research/a-process-for-each-page.md). HTML's shared worker manager is the user
//! agent's; what it looks up - a constructor's storage key, URL and name - is of one site, and so is the process that has the site's shared workers
//! (worker_processes.zig). The manager is there, the one that one process has (shared_worker_manager.zig), with the owner sets, the suspensions and the
//! extended lifetimes.
//!
//! - The SharedWorker constructor's step 11 is said to that process (`connect`), with the port and all that a new worker takes of the page's settings
//!   (OutsideSettings): the worker's own thread fetches its script there, under its creator's policies. What breaks them is reported at home.
//! - A Document that has asked for a worker is one of the owners there, by its process's number and its own. Its end, its rest in the back/forward cache
//!   and its return are said to every home that its process has asked. A worker stands still, and goes on, as the home hears of the last two, and not as its
//!   Browser's thread comes to them: what a client says to the worker next takes another way (GitHub #2392).
//! - How the worker's start ends is said once to each SharedWorker that waits for it.
//! - A page's process that ends takes its Documents out of the owner sets.
//! - What a client gives a tab for its workers as they run - a time zone, a locale, no network - is said to every home that its process has asked, in the
//!   order given: each worker has it before anything that its page posts to it after (GitHub #2346). What else it has given the tab, the user agent, the
//!   languages, the headers, a worker takes as it is asked for (OutsideSettings), in one message, as in one process.
//!
//! The browser's process passes this on and reads no more of it than whom it is for.
//!
//! Chrome's SharedWorkerServiceImpl is in the browser process and starts the worker in a renderer (content/browser/worker_host/); Firefox's
//! SharedWorkerService in the parent process, the worker in a content process (dom/workers/sharedworkers/); WebKit's WebSharedWorkerServer in the
//! networking process, the worker in a web process of its site (Source/WebKit/NetworkProcess/SharedWorker/). There the list of the workers outlives the
//! process that runs them; here it goes with them, for a worker whose process has ended is none that a page could connect to.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ipc = @import("ipc");
const csp = @import("csp");
const fetch = @import("fetch");
const runtime = @import("runtime");
const dom = @import("dom");
const html_core = @import("html_core");
const worker_host = @import("worker_host.zig");
const PortLink = dom.port_links.PortLink;
const WirePort = dom.port_links.WirePort;
const End = dom.port_channels.End;
const OutsideSettings = @import("outside_settings.zig").OutsideSettings;
const SharedWorkerManager = @import("shared_worker_manager.zig").SharedWorkerManager;
const WorkerProcesses = @import("worker_processes.zig").WorkerProcesses;
const WorkerRegistry = @import("worker_registry.zig").WorkerRegistry;
const OwnerWorker = worker_host.OwnerWorker;
const workers = html_core.workers;

const log = std.log.scoped(.shared_workers);

/// How long a site may be that has shared workers: a scheme and a host, which has 253 characters at the most where it is a name that DNS knows.
const longest_site = 1024;

/// The constructor's step 11, for a SharedWorker of a page in another process. (Public, with the messages, for the tests of the browser's end.)
pub const Connect = struct {
    /// The Document that asks, by its process's number for it.
    owner: u64,
    port: WirePort,
    url: []const u8,
    name: []const u8,
    worker_type: workers.WorkerType,
    credentials: workers.RequestCredentials,
    extended_lifetime: bool,
    creation_time_ns: ?i64,
    /// The script of a blob URL, as the constructor's process has it.
    blob: ?struct { source: []const u8, final_url: []const u8, content_type: []const u8, same_origin: bool },
    outside: OutsideSettings,
    /// (worker_host.SharedAsk.owner_facts.)
    owner_facts: ?[]const u8 = null,
};

pub const Outcome = enum {
    started,
    start_failed,
    /// It ended before it started, and did not fail.
    ended,
};

/// `WorkerRegistry.Given`, for the workers of `tab`.
const Given = struct {
    tab: u64,
    what: union(enum) { region: struct { time_zone: ?[]const u8, locale: ?[]const u8 }, off_line: bool },

    fn value(self: *const Given) WorkerRegistry.Given {
        return switch (self.what) {
            // (A name that is too long names none.)
            .region => |*region| .{ .region = .{ .time_zone = if (region.time_zone) |name| .of(name) else null, .locale = if (region.locale) |name| .of(name) else null } },
            .off_line => |off_line| .{ .off_line = off_line },
        };
    }
};

const Violation = struct {
    policy: fetch.internal.WirePolicy,
    effective_directive: []const u8,
    resource: csp.violation_events.Resource,
    sample: []const u8,
    location: ?csp.violation_events.SourceLocation,
};

pub const FromProcess = union(enum) {
    /// A page's: `number` is its own for the SharedWorker.
    connect: struct { site: []const u8, number: u64, what: Connect },
    owner: struct { owner: u64, state: SharedWorkerManager.OwnerState },
    given: Given,
    /// A home's.
    outcome: struct { client: u64, number: u64, outcome: Outcome },
    violation: struct { client: u64, number: u64, violation: Violation },
    /// A Document that the back/forward cache keeps with a worker here is not to be shown again.
    evict: struct { client: u64, owner: u64, reason: dom.bfcache.Reason },
    /// No worker is here any more, and it was asked for one so many times.
    idle: u64,
};

pub const ToProcess = union(enum) {
    /// To a home. `client`: the process that asks.
    connect: struct { client: u64, number: u64, what: Connect },
    owner: struct { client: u64, owner: u64, state: SharedWorkerManager.OwnerState },
    /// `frame_token`: that of the process whose tab it is said to be (OutsideSettings.frame_token). The workers that another
    /// process's page made are not given it.
    given: struct {
        frame_token: ?u64,
        what: Given,

        /// Its page asked for a worker before it was given this, and `outside` is still to be said: the worker begins with it, and what the
        /// page posts to it from here on finds it so (GitHub #2346).
        fn givesTo(self: *const @This(), outside: *OutsideSettings) void {
            if (outside.traversable != self.what.tab or outside.frame_token != self.frame_token) return;
            switch (self.what.what) {
                .region => |region| {
                    outside.time_zone = region.time_zone;
                    outside.locale = region.locale;
                },
                .off_line => |off_line| outside.is_off_line = off_line,
            }
        }
    },
    client_gone: u64,
    /// To a page's.
    outcome: struct { number: u64, outcome: Outcome },
    violation: struct { number: u64, violation: Violation },
    evict: struct { owner: u64, reason: dom.bfcache.Reason },
};

/// The browser's end, for one process: a page's, which asks, or a home, which is asked.
pub const SharedWorkerRelay = struct {
    /// Thread-safe.
    allocator: Allocator,
    /// The browser context's. BORROWED: there after every relay.
    processes: *WorkerProcesses,
    /// The process's. BORROWED: as `channel`.
    ports: *PortLink,
    channel: *ipc.Channel,
    /// Under the list's lock, as what follows.
    number: u64,
    /// The home that this process is.
    home: ?*WorkerProcesses.Home = null,
    /// The homes that this process has asked, by their numbers.
    asked: std.AutoArrayHashMapUnmanaged(u64, void) = .empty,
    /// The half of its frames' DevTools ids that it has (OutsideSettings.frame_token). Set before `channel` runs.
    frame_token: ?u64 = null,

    /// What a home is told as soon as its process is there: a `ToProcess`, and the port of a `connect`, whose own names it no more.
    pub const Waiting = struct {
        /// OWNED, both.
        bytes: []u8,
        end: ?*End,

        pub fn free(self: Waiting, allocator: Allocator) void {
            allocator.free(self.bytes);
            if (self.end) |end| end.discard();
        }
    };

    /// Before `channel` runs. It is let go (`destroy`) once that runs no more.
    pub fn create(allocator: Allocator, processes: *WorkerProcesses, ports: *PortLink, channel: *ipc.Channel) Allocator.Error!*SharedWorkerRelay {
        const self = try allocator.create(SharedWorkerRelay);
        errdefer allocator.destroy(self);
        processes.lock();
        defer processes.unlock();
        self.* = .{ .allocator = allocator, .processes = processes, .ports = ports, .channel = channel, .number = processes.newNumber() };
        try processes.ends.put(processes.allocator, self.number, self);
        channel.listen(.workers, .{ .context = self, .heard = heard });
        return self;
    }

    /// Its process has gone.
    pub fn destroy(self: *SharedWorkerRelay) void {
        const processes = self.processes;
        processes.lock();
        _ = processes.ends.swapRemove(self.number);
        if (self.home) |home| processes.homeEnded(home);
        for (self.asked.keys()) |number| if (processes.homes.get(number)) |home| self.tellHome(home, .{ .client_gone = self.number }, null);
        processes.unlock();
        self.asked.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    /// The list's lock held: this process is `home` from here on, and hears what it was asked meanwhile.
    pub fn beHome(self: *SharedWorkerRelay, home: *WorkerProcesses.Home) void {
        self.home = home;
        home.relay = self;
        const allocator = self.processes.allocator;
        defer home.waiting.clearAndFree(allocator);
        defer for (home.waiting.items) |its| allocator.free(its.bytes);
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        const said = arena.allocator().alloc(ToProcess, home.waiting.items.len) catch return self.cannotSay(home.waiting.items);
        for (home.waiting.items, said) |its, *one| one.* = ipc.wire.decode(its.bytes, arena.allocator(), ToProcess) catch return self.cannotSay(home.waiting.items);
        for (said, 0..) |*one, i| if (one.* == .given) for (said[0..i]) |*earlier| if (earlier.* == .connect) one.given.givesTo(&earlier.connect.what.outside);
        for (home.waiting.items, said) |its, one| self.tell(one, its.end);
    }

    fn cannotSay(self: *SharedWorkerRelay, waiting: []const Waiting) void {
        for (waiting) |its| if (its.end) |end| end.discard();
        self.noMemory();
    }

    /// The list's lock held: the SharedWorker `number` of this page's process waits for a worker that will not be.
    pub fn couldNotStart(self: *SharedWorkerRelay, number: u64) void {
        _ = self.channel.tell(.workers, ToProcess, .{ .outcome = .{ .number = number, .outcome = .start_failed } });
    }

    /// Say `what` to this process; `end` (taken) is the port of a `connect`.
    fn tell(self: *SharedWorkerRelay, what: ToProcess, end: ?*End) void {
        const given = end orelse {
            _ = self.channel.tell(.workers, ToProcess, what);
            return;
        };
        var parcel = self.ports.parcel();
        defer parcel.close();
        var said = what;
        said.connect.what.port = parcel.port(given) catch return parcel.giveUp();
        _ = self.channel.tell(.workers, ToProcess, said);
    }

    /// The list's lock held: `tell` for the process of `home`, now or as soon as it is there.
    fn tellHome(self: *SharedWorkerRelay, home: *WorkerProcesses.Home, what: ToProcess, end: ?*End) void {
        if (home.relay) |relay| return relay.tell(what, end);
        const allocator = self.processes.allocator;
        const bytes = ipc.wire.encode(allocator, ToProcess, what) catch {
            if (end) |its| its.discard();
            return self.noMemory();
        };
        const waiting: Waiting = .{ .bytes = bytes, .end = end };
        home.waiting.append(allocator, waiting) catch {
            waiting.free(allocator);
            self.noMemory();
        };
    }

    fn noMemory(self: *SharedWorkerRelay) void {
        log.err("no memory for what a page asks of a shared worker", .{});
        self.channel.close();
    }

    fn heard(context: *anyopaque, _: *ipc.Channel, message: ipc.Message) ipc.wire.Error!void {
        const self: *SharedWorkerRelay = @ptrCast(@alignCast(context));
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        const processes = self.processes;
        switch (try ipc.wire.decode(message.bytes, arena.allocator(), FromProcess)) {
            .connect => |its| {
                const end = try self.ports.unpackPort(its.what.port);
                processes.lock();
                defer processes.unlock();
                if (its.site.len == 0 or self.home != null) {
                    end.discard();
                    return error.Malformed;
                }
                if (its.site.len > longest_site) {
                    end.discard();
                    return self.couldNotStart(its.number);
                }
                self.connect(its.site, its.number, its.what, end) catch {
                    self.couldNotStart(its.number);
                };
            },
            .owner => |its| {
                processes.lock();
                defer processes.unlock();
                for (self.asked.keys()) |number| if (processes.homes.get(number)) |home| self.tellHome(home, .{ .owner = .{ .client = self.number, .owner = its.owner, .state = its.state } }, null);
            },
            .given => |its| {
                processes.lock();
                defer processes.unlock();
                for (self.asked.keys()) |number| if (processes.homes.get(number)) |home| self.tellHome(home, .{ .given = .{ .frame_token = self.frame_token, .what = its } }, null);
            },
            .outcome => |its| {
                processes.lock();
                defer processes.unlock();
                // (One that was idle when it was last heard of is no home any more.)
                const home = self.home orelse return;
                for (home.unanswered.items, 0..) |asked, i| if (asked.client == its.client and asked.number == its.number) {
                    _ = home.unanswered.swapRemove(i);
                    break;
                };
                const page = self.askerOf(home, its.client) orelse return;
                _ = page.channel.tell(.workers, ToProcess, .{ .outcome = .{ .number = its.number, .outcome = its.outcome } });
            },
            .violation => |its| {
                processes.lock();
                defer processes.unlock();
                const page = self.askerOf(self.home orelse return, its.client) orelse return;
                _ = page.channel.tell(.workers, ToProcess, .{ .violation = .{ .number = its.number, .violation = its.violation } });
            },
            .evict => |its| {
                processes.lock();
                defer processes.unlock();
                const page = self.askerOf(self.home orelse return, its.client) orelse return;
                _ = page.channel.tell(.workers, ToProcess, .{ .evict = .{ .owner = its.owner, .reason = its.reason } });
            },
            .idle => |asked| {
                processes.lock();
                defer processes.unlock();
                processes.homeIsIdle(self.home orelse return, asked);
            },
        }
    }

    /// The list's lock held: the process that this one, `home`, speaks to of its workers, if that asked it for one. A
    /// process says nothing to any other.
    fn askerOf(self: *SharedWorkerRelay, home: *const WorkerProcesses.Home, client: u64) ?*SharedWorkerRelay {
        const page = self.processes.ends.get(client) orelse return null;
        return if (page.asked.contains(home.number)) page else null;
    }

    /// The list's lock held. `end` is taken, whatever happens. An error: no worker comes of it.
    fn connect(self: *SharedWorkerRelay, site: []const u8, number: u64, what: Connect, end: *End) error{ OutOfMemory, NoHome }!void {
        const processes = self.processes;
        const home = home: {
            errdefer end.discard();
            const home = try processes.homeOf(site) orelse return error.NoHome;
            try self.asked.put(self.allocator, home.number, {});
            try home.unanswered.append(processes.allocator, .{ .client = self.number, .number = number });
            break :home home;
        };
        home.asked += 1;
        home.has_shared = true;
        var said = what;
        said.outside.frame_token = self.frame_token;
        self.tellHome(home, .{ .connect = .{ .client = self.number, .number = number, .what = said } }, end);
    }
};

/// A process's end: what its pages ask, and, in a home, what is asked of it. Its Browser's thread, but where it says so.
pub const SharedWorkerChannel = struct {
    /// Thread-safe.
    allocator: Allocator,
    /// BORROWED: the process's, both.
    channel: *ipc.Channel,
    ports: *PortLink,
    /// The Browser's, once it has them (`serve`). BORROWED: it is there as long as the channel runs.
    manager: ?*SharedWorkerManager = null,
    scope: ?*runtime.BrowserScope = null,
    /// Its loop's inbox, a reference: any thread.
    sink: std.atomic.Value(?*runtime.TaskSink) = .init(null),
    timers: ?runtime.TimerInterface = null,

    // -- What pages of this process have asked for: under `mutex`, any thread -
    mutex: std.Io.Mutex = .init,
    /// The Documents that have asked, by their realms, compared alone. (Every realm's end looks here, a worker's on its own thread.)
    owners: std.AutoArrayHashMapUnmanaged(*const anyopaque, u64) = .empty,
    last_owner: u64 = 0,
    /// The SharedWorkers that wait to hear how their worker's start ends. Each holds its loop's inbox.
    asked: std.AutoArrayHashMapUnmanaged(u64, OwnerWorker) = .empty,
    last_number: u64 = 0,

    // -- What others have asked for of this one, a home -----------------------
    /// Protects the two tables below. Taken before the manager's lock and the registry's.
    home_mutex: std.Io.Mutex = .init,
    /// The Documents of other processes that own a worker here. The key's copy is what the manager knows one by. Changed by the Browser's thread.
    away_owners: std.AutoArrayHashMapUnmanaged(AwayOwner, *AwayOwner) = .empty,
    /// What was heard last of such a Document, for as long as a word of it waits for the Browser's thread: a `connect` ahead of that may bring it a
    /// worker which has to hear it too.
    shown: std.AutoArrayHashMapUnmanaged(AwayOwner, Shown) = .empty,
    last_shown: u64 = 0,
    /// How often it was asked.
    connects: u64 = 0,

    const AwayOwner = struct { client: u64, owner: u64 };
    /// Whether its page is shown, or in the back/forward cache; and the number of the word that said so.
    const Shown = struct { is: bool, number: u64 };
    /// The workers whose extended lifetime begins with a word, each a reference (`countTime`).
    const Later = std.ArrayListUnmanaged(SharedWorkerManager.Inactive);

    /// Before `channel` runs.
    pub fn create(allocator: Allocator, ports: *PortLink, channel: *ipc.Channel) Allocator.Error!*SharedWorkerChannel {
        const self = try allocator.create(SharedWorkerChannel);
        self.* = .{ .allocator = allocator, .channel = channel, .ports = ports };
        channel.listen(.workers, .{ .context = self, .heard = heard });
        return self;
    }

    /// `channel` runs no more, and the Browser has ended.
    pub fn destroy(self: *SharedWorkerChannel) void {
        for (self.asked.values()) |waiting| if (waiting.sink) |sink| sink.release();
        self.asked.deinit(self.allocator);
        self.owners.deinit(self.allocator);
        for (self.away_owners.values()) |owner| self.allocator.destroy(owner);
        self.away_owners.deinit(self.allocator);
        self.shown.deinit(self.allocator);
        if (self.sink.load(.acquire)) |sink| sink.release();
        self.allocator.destroy(self);
    }

    /// `manager` is of the Browser of this process from now on, whose loop has `sink` and `timers`. Before there is a page.
    pub fn serve(self: *SharedWorkerChannel, manager: *SharedWorkerManager, scope: *runtime.BrowserScope, sink: *runtime.TaskSink, timers: ?runtime.TimerInterface) void {
        manager.away = .{ .context = self, .connect = connect, .owner = ownerIs, .give = give };
        self.manager = manager;
        self.scope = scope;
        self.timers = timers;
        self.sink.store(sink.retain(), .release);
    }

    fn lock(self: *SharedWorkerChannel) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
    }

    fn unlock(self: *SharedWorkerChannel) void {
        std.Io.Threaded.mutexUnlock(&self.mutex);
    }

    // ------------------------------------------------------------------
    // Asking: a page's process
    // ------------------------------------------------------------------

    /// (`SharedWorkerManager.Away.connect`.)
    fn connect(context: *anyopaque, ask: *worker_host.SharedAsk) bool {
        const self: *SharedWorkerChannel = @ptrCast(@alignCast(context));
        return self.say(ask) catch |err| {
            log.warn("a shared worker could not be asked for: {t}", .{err});
            return false;
        };
    }

    fn say(self: *SharedWorkerChannel, ask: *worker_host.SharedAsk) error{OutOfMemory}!bool {
        const outside = try ask.settings();
        // (An opaque origin is a site of its own: its storage key names it.)
        const site = @import("agent_clusters.zig").siteOf(ask.arena, outside.origin) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => outside.storage_key,
        };
        if (site.len > longest_site) return false;
        const owner, const number = numbers: {
            self.lock();
            defer self.unlock();
            try self.asked.ensureUnusedCapacity(self.allocator, 1);
            const owner = try self.owners.getOrPut(self.allocator, ask.owner.realm);
            if (!owner.found_existing) {
                self.last_owner += 1;
                owner.value_ptr.* = self.last_owner;
            }
            self.last_number += 1;
            self.asked.putAssumeCapacityNoClobber(self.last_number, ask.owner_worker);
            if (ask.owner_worker.sink) |sink| _ = sink.retain();
            break :numbers .{ owner.value_ptr.*, self.last_number };
        };
        var parcel = self.ports.parcel();
        defer parcel.close();
        const port = parcel.port(@ptrCast(@alignCast(ask.takeEnd()))) catch |err| {
            parcel.giveUp();
            return err;
        };
        // Nobody hears it: the browser has gone, and this process ends.
        _ = self.channel.tell(.workers, FromProcess, .{ .connect = .{ .site = site, .number = number, .what = .{
            .owner = owner,
            .port = port,
            .url = ask.url,
            .name = ask.name,
            .worker_type = ask.worker_type,
            .credentials = ask.credentials,
            .extended_lifetime = ask.extended_lifetime,
            .creation_time_ns = ask.creation_time_ns,
            .blob = if (ask.blob_entry) |script| .{ .source = script.source, .final_url = script.final_url, .content_type = script.content_type, .same_origin = script.same_origin } else null,
            .outside = outside,
            .owner_facts = ask.ownerFacts(),
        } } });
        return true;
    }

    /// (`SharedWorkerManager.Away.owner`.)
    fn ownerIs(context: *anyopaque, realm: *const anyopaque, state: SharedWorkerManager.OwnerState) void {
        const self: *SharedWorkerChannel = @ptrCast(@alignCast(context));
        const owner = owner: {
            self.lock();
            defer self.unlock();
            const known = self.owners.get(realm) orelse return;
            // Its realm's place may be another's soon.
            if (state == .gone) _ = self.owners.swapRemove(realm);
            break :owner known;
        };
        _ = self.channel.tell(.workers, FromProcess, .{ .owner = .{ .owner = owner, .state = state } });
    }

    /// (`SharedWorkerManager.Away.give`.)
    fn give(context: *anyopaque, tab: u64, given: WorkerRegistry.Given) void {
        const self: *SharedWorkerChannel = @ptrCast(@alignCast(context));
        _ = self.channel.tell(.workers, FromProcess, .{ .given = .{ .tab = tab, .what = switch (given) {
            .region => |*region| .{ .region = .{ .time_zone = if (region.time_zone) |*name| name.slice() else null, .locale = if (region.locale) |*name| name.slice() else null } },
            .off_line => |off_line| .{ .off_line = off_line },
        } } });
    }

    // ------------------------------------------------------------------
    // Hearing: the channel's thread
    // ------------------------------------------------------------------

    fn heard(context: *anyopaque, _: *ipc.Channel, message: ipc.Message) ipc.wire.Error!void {
        const self: *SharedWorkerChannel = @ptrCast(@alignCast(context));
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        const said = try ipc.wire.decode(message.bytes, arena.allocator(), ToProcess);
        switch (said) {
            .outcome => |its| {
                const owner = self.takeAsked(its.number) orelse return;
                defer if (owner.sink) |sink| sink.release();
                owner.hearOutcome(self.allocator, switch (its.outcome) {
                    .started => .started,
                    .start_failed => .start_failed,
                    .ended => .ended,
                });
            },
            .violation => |its| {
                const owner = self.askedOf(its.number) orelse return;
                defer if (owner.sink) |sink| sink.release();
                const policy = try its.violation.policy.parse(arena.allocator());
                owner.hearViolation(self.allocator, &.{
                    .policy = &policy,
                    .effective_directive = its.violation.effective_directive,
                    .resource = its.violation.resource,
                    .sample = its.violation.sample,
                    .location = its.violation.location,
                });
            },
            .connect, .owner, .given, .client_gone, .evict => {
                const sink = self.sink.load(.acquire) orelse return error.Malformed;
                // Those that run have it now, ahead of what their page or a client says to them next, and so has each whose `connect` waits there, from its
                // beginning on. The task behind those says no more than that they are there.
                var later: Later = .empty;
                const number = switch (said) {
                    .given => |*its| try self.giveHere(its.frame_token, &its.what),
                    .owner => |its| if (its.state == .gone) 0 else try self.showHere(.{ .client = its.client, .owner = its.owner }, its.state == .restored, &later),
                    else => 0,
                };
                try AskedTask.post(self, sink, message.bytes, if (said == .connect) try self.ports.unpackPort(said.connect.what.port) else null, number, later);
            },
        }
    }

    fn takeAsked(self: *SharedWorkerChannel, number: u64) ?OwnerWorker {
        self.lock();
        defer self.unlock();
        return (self.asked.fetchSwapRemove(number) orelse return null).value;
    }

    /// Its inbox's reference is the caller's.
    fn askedOf(self: *SharedWorkerChannel, number: u64) ?OwnerWorker {
        self.lock();
        defer self.unlock();
        const owner = self.asked.get(number) orelse return null;
        if (owner.sink) |sink| _ = sink.retain();
        return owner;
    }

    // ------------------------------------------------------------------
    // Being asked: a home, on its Browser's thread
    // ------------------------------------------------------------------

    /// What was said to a home, or to a page's Document, as a task of its Browser's loop, in the order said.
    const AskedTask = struct {
        away: *SharedWorkerChannel,
        /// OWNED, both.
        bytes: []u8,
        end: ?*End,
        /// Of a `given` (WorkerRegistry.giveAhead), and of a page that was kept or shown again (`showHere`), which have been done.
        number: u64,
        /// OWNED.
        later: Later,

        fn post(away: *SharedWorkerChannel, sink: *runtime.TaskSink, bytes: []const u8, end: ?*End, number: u64, later: Later) Allocator.Error!void {
            var its_later = later;
            errdefer away.forget(&its_later);
            errdefer if (end) |its| its.discard();
            const copy = try away.allocator.dupe(u8, bytes);
            errdefer away.allocator.free(copy);
            const self = try away.allocator.create(AskedTask);
            self.* = .{ .away = away, .bytes = copy, .end = end, .number = number, .later = later };
            // (A closed inbox drops it: the Browser ends, and the process.)
            _ = sink.post(.{ .run = run, .drop = drop, .data = self, .source = .dom_manipulation });
        }

        fn run(data: ?*anyopaque) void {
            const self: *AskedTask = @ptrCast(@alignCast(data.?));
            const away = self.away;
            const end = self.end;
            self.end = null;
            defer drop(self);
            var arena: std.heap.ArenaAllocator = .init(away.allocator);
            defer arena.deinit();
            const said = ipc.wire.decode(self.bytes, arena.allocator(), ToProcess) catch {
                if (end) |its| its.discard();
                return away.channel.close();
            };
            switch (said) {
                .connect => |its| {
                    away.connects += 1;
                    away.connectHere(arena.allocator(), its.client, its.number, &its.what, end.?);
                },
                .owner => |its| if (its.state == .gone) away.ownerLeft(.{ .client = its.client, .owner = its.owner }) else {
                    away.countTime(&self.later);
                    away.hasShown(.{ .client = its.client, .owner = its.owner }, self.number);
                },
                .given => |*its| if (away.scope.?.existing(WorkerRegistry)) |registry| registry.settled(its.what.tab, its.frame_token, self.number),
                .client_gone => |client| {
                    var i = away.away_owners.count();
                    while (i > 0) {
                        i -= 1;
                        if (i < away.away_owners.count() and away.away_owners.keys()[i].client == client) away.ownerLeft(away.away_owners.keys()[i]);
                    }
                },
                .evict => |its| return away.evictHere(its.owner, its.reason),
                .outcome, .violation => {},
            }
            away.sayIfIdle();
        }

        fn drop(data: ?*anyopaque) void {
            const self: *AskedTask = @ptrCast(@alignCast(data.?));
            const allocator = self.away.allocator;
            if (self.end) |end| end.discard();
            self.away.forget(&self.later);
            allocator.free(self.bytes);
            allocator.destroy(self);
        }
    };

    fn connectHere(self: *SharedWorkerChannel, arena: Allocator, client: u64, number: u64, what: *const Connect, end: *End) void {
        self.beHome();
        const elsewhere: OwnerWorker.Elsewhere = .{ .context = self, .client = client, .number = number, .said = saidOf };
        const owner = self.awayOwner(.{ .client = client, .owner = what.owner }) catch {
            end.discard();
            return saidOf(self, client, number, .start_failed);
        };
        var blob: ?workers.FetchedScript = if (what.blob) |script| .{ .allocator = arena, .source = script.source, .final_url = script.final_url, .content_type = script.content_type, .same_origin = script.same_origin } else null;
        var ask: worker_host.SharedAsk = .{
            .allocator = self.allocator,
            .arena = arena,
            .url = what.url,
            .name = what.name,
            .worker_type = what.worker_type,
            .credentials = what.credentials,
            .extended_lifetime = what.extended_lifetime,
            .owner = .{ .realm = owner },
            .owner_worker = .ofElsewhere(elsewhere),
            .outside = .{ .elsewhere = &what.outside },
            .owner_facts = what.owner_facts,
            .inside_end = end,
            .creation_time_ns = what.creation_time_ns,
            .blob_entry = if (blob) |*script| script else null,
        };
        defer ask.discardEnd();
        if (!ask.connect(self.manager.?)) saidOf(self, client, number, .start_failed);
        self.hasShown(owner.*, null);
    }

    /// The channel's thread.
    fn giveHere(self: *SharedWorkerChannel, frame_token: ?u64, given: *const Given) Allocator.Error!u64 {
        return (try self.scope.?.of(WorkerRegistry)).giveAhead(given.tab, frame_token, given.value());
    }

    /// The channel's thread: the page of `key` is shown from here on, or is not. Its workers here stand still at once if no other page needs them, or go on.
    /// The word's number, for the task behind it (`hasShown`), and the workers whose time that has counted.
    fn showHere(self: *SharedWorkerChannel, key: AwayOwner, is: bool, later: *Later) Allocator.Error!u64 {
        std.Io.Threaded.mutexLockUncancelable(&self.home_mutex);
        defer std.Io.Threaded.mutexUnlock(&self.home_mutex);
        try self.shown.put(self.allocator, key, .{ .is = is, .number = self.last_shown + 1 });
        self.last_shown += 1;
        if (self.away_owners.get(key)) |owner| later.* = worker_host.sharedWorkerOwnerElsewhereIs(self.manager.?, self.allocator, owner, is);
        return self.last_shown;
    }

    /// The Browser's thread: what was heard last of `key`'s page is true of the workers that it has got meanwhile. `number`: it has come to that word, and
    /// nothing waits behind the last one.
    fn hasShown(self: *SharedWorkerChannel, key: AwayOwner, number: ?u64) void {
        std.Io.Threaded.mutexLockUncancelable(&self.home_mutex);
        defer std.Io.Threaded.mutexUnlock(&self.home_mutex);
        const shown = self.shown.get(key) orelse return;
        if (self.away_owners.get(key)) |owner| {
            var later = worker_host.sharedWorkerOwnerElsewhereIs(self.manager.?, self.allocator, owner, shown.is);
            self.countTime(&later);
        }
        if (number == shown.number) _ = self.shown.swapRemove(key);
    }

    /// The Browser's thread, whose loop has the timers.
    fn countTime(self: *SharedWorkerChannel, later: *Later) void {
        worker_host.suspendOnceTimeIsUp(self.manager.?, later.items);
        later.clearAndFree(self.allocator);
    }

    fn forget(self: *SharedWorkerChannel, later: *Later) void {
        for (later.items) |item| item.link.release();
        later.clearAndFree(self.allocator);
    }

    /// The page of a Document of this process has a worker elsewhere that is given up with it.
    fn evictHere(self: *SharedWorkerChannel, owner: u64, reason: dom.bfcache.Reason) void {
        const realm = realm: {
            self.lock();
            defer self.unlock();
            for (self.owners.keys(), self.owners.values()) |realm, number| if (number == owner) break :realm realm;
            return;
        };
        const realms = [_]*const anyopaque{realm};
        // (False: it is shown again.)
        if (dom.bfcache.doomRealms(self.scope.?, &realms, reason)) dom.bfcache.queueRealmEvictions(self.scope.?, self.sink.load(.acquire).?, &realms, reason);
    }

    /// (`SharedWorkerManager.owners_elsewhere`: any thread.)
    fn evictElsewhere(context: *anyopaque, owners: []const *const anyopaque, reason: dom.bfcache.Reason) void {
        const self: *SharedWorkerChannel = @ptrCast(@alignCast(context));
        for (owners) |one| {
            const owner: *const AwayOwner = @ptrCast(@alignCast(one));
            _ = self.channel.tell(.workers, FromProcess, .{ .evict = .{ .client = owner.client, .owner = owner.owner, .reason = reason } });
        }
    }

    /// The Browser of this process has shared workers: each lives in its scope, as a Profile's in the Profile's.
    fn beHome(self: *SharedWorkerChannel) void {
        const manager = self.manager.?;
        if (manager.home != null) return;
        manager.owners_elsewhere = .{ .context = self, .evict = evictElsewhere };
        manager.home = .{ .scope = self.scope.?, .sink = self.sink.load(.acquire).?, .timers = .{ .context = self, .arm = armTimer, .cancel = cancelTimer } };
    }

    fn armTimer(context: *anyopaque, ms: u64, run: *const fn (?*anyopaque) void, data: ?*anyopaque, drop: *const fn (?*anyopaque) void) u64 {
        const self: *SharedWorkerChannel = @ptrCast(@alignCast(context));
        const timers = self.timers orelse return 0;
        return timers.setTimeoutOwned(ms, run, data, drop);
    }

    fn cancelTimer(context: *anyopaque, id: u64) bool {
        const self: *SharedWorkerChannel = @ptrCast(@alignCast(context));
        return (self.timers orelse return false).clearTimeout(id);
    }

    /// What the manager knows the Document `key` by, made at its first `connect`. The Browser's thread. (Public for tests/html/shared_workers_away_test.zig.)
    pub fn awayOwner(self: *SharedWorkerChannel, key: AwayOwner) Allocator.Error!*AwayOwner {
        std.Io.Threaded.mutexLockUncancelable(&self.home_mutex);
        defer std.Io.Threaded.mutexUnlock(&self.home_mutex);
        if (self.away_owners.get(key)) |known| return known;
        const owner = try self.allocator.create(AwayOwner);
        errdefer self.allocator.destroy(owner);
        owner.* = key;
        try self.away_owners.put(self.allocator, key, owner);
        return owner;
    }

    fn ownerLeft(self: *SharedWorkerChannel, key: AwayOwner) void {
        const owner = owner: {
            std.Io.Threaded.mutexLockUncancelable(&self.home_mutex);
            defer std.Io.Threaded.mutexUnlock(&self.home_mutex);
            _ = self.shown.swapRemove(key);
            break :owner (self.away_owners.fetchSwapRemove(key) orelse return).value;
        };
        worker_host.sharedWorkerOwnerLeft(self.manager.?, owner, null);
        self.allocator.destroy(owner);
    }

    /// (`OwnerWorker.Elsewhere.said`: any thread.)
    fn saidOf(context: *anyopaque, client: u64, number: u64, what: OwnerWorker.Elsewhere.What) void {
        const self: *SharedWorkerChannel = @ptrCast(@alignCast(context));
        switch (what) {
            .started => self.tellOutcome(client, number, .started),
            .start_failed => self.tellOutcome(client, number, .start_failed),
            // (The home's own thread: OwnerEnd.ended.) Whoever has heard of its start hears nothing more.
            .ended => |had_started| {
                if (had_started) self.tellOutcome(client, number, .ended);
                self.sayIfIdle();
            },
            .violation => |violation| {
                var arena: std.heap.ArenaAllocator = .init(self.allocator);
                defer arena.deinit();
                const policy = fetch.internal.WirePolicy.of(arena.allocator(), violation.policy) catch return;
                _ = self.channel.tell(.workers, FromProcess, .{ .violation = .{ .client = client, .number = number, .violation = .{
                    .policy = policy,
                    .effective_directive = violation.effective_directive,
                    .resource = violation.resource,
                    .sample = violation.sample,
                    .location = violation.location,
                } } });
            },
        }
    }

    fn tellOutcome(self: *SharedWorkerChannel, client: u64, number: u64, outcome: Outcome) void {
        _ = self.channel.tell(.workers, FromProcess, .{ .outcome = .{ .client = client, .number = number, .outcome = outcome } });
    }

    /// With no worker left the process can end, unless something is on its way to it: the browser knows.
    fn sayIfIdle(self: *SharedWorkerChannel) void {
        if (self.connects == 0 or self.manager.?.count() != 0) return;
        _ = self.channel.tell(.workers, FromProcess, .{ .idle = self.connects });
    }
};
