//! The network scheduler: an agent's side of its transfers. Each agent - the
//! window agent, and each worker on its own thread - has one
//! (fetch.algorithms.AgentFetches, on the agent's host), and hears its
//! transfers from its event loop's network step, `pump`.
//!
//! The transfers themselves run on the Browser's network thread
//! (`NetworkThread` below, lane netthread1): resolving, connecting, sending and
//! receiving go on while the agent runs script, as every browser's network
//! does (Chromium's network service, Gecko's socket thread, WebKit curl's
//! curlThread). A transfer started here is configured on the agent's thread
//! (curl_backend's Transfer: a request is configured, and its response built,
//! one way on every path) and handed to the thread; what the thread receives
//! it publishes in the transfer's Exchange and lists in this scheduler's
//! Port, which wakes the agent's event loop (`setWake`); `pump` hands each
//! client what arrived, in the order it arrived - never inside a curl call,
//! never on another thread. A request with no network context (a unit
//! test's) runs on a network thread of this scheduler's own.
//!
//! The scheduler's contract is what it was when it drove its own multi handle
//! from the event loop (WebKit's curl port, CurlRequestScheduler, then less
//! its thread): a transfer is finalized exactly once, completed or cancelled;
//! the completion reaches its requester as a separate step - WebKit's
//! callOnMainThread, here the caller's own task queueing.
//!
//! ## The network thread
//!
//! A Browser's network thread: every transfer of the Browser - its windows',
//! its frames' and its workers' - moves here, while their agents run script
//! (lane netthread1, queue items 64 and 86; [ruling netthread1-1]).
//!
//! Fetch runs "in parallel" (Fetch 4.1 main fetch; HTTP-network fetch's
//! "obtain a connection"), and every browser runs its network off the page's
//! thread: Chromium's network service, in process on its dedicated
//! "NetworkService" thread with an IO message pump (content/browser/
//! network_service_instance_impl.cc, GetNetworkServiceDedicatedThread,
//! CreateInProcessNetworkService); Gecko's "Socket Thread"
//! (netwerk/base/nsSocketTransportService2.cpp, nsSocketTransportService::Run
//! -> DoPollIteration -> Poll, woken by a PollableEvent); WebKit's curl port,
//! whose CurlRequestScheduler drives every transfer on one "curlThread"
//! (Source/WebCore/platform/network/curl/CurlRequestScheduler.cpp: add ->
//! startTransfer + startOrWakeUpThread, workerThread's executeTasks / poll /
//! perform / readInfo -> completeTransfer). This is WebKit curl's shape,
//! reproduced, not copied: one curl multi handle per Browser (kit/curl
//! multi.zig), driven only by this thread.
//!
//! What runs here is the TRANSFER: resolving, connecting, TLS, sending,
//! receiving (curl's callbacks: curl_backend's CallbackContext, content
//! codings undone as the body arrives - Chromium's network service does too,
//! URLRequestHttpJob::SetUpSourceStream), the response's head and end read
//! from curl, the Browser's connection slots (a slot given back goes to its
//! destination's oldest waiter, which starts at once), CDP's emulated
//! latency. What an agent hears stays the
//! agent's: every Fetch algorithm and every task run on its own thread, from
//! its event loop's network step (NetworkScheduler.pump).
//!
//! The seam:
//! - an `Exchange` per transfer, counted (the agent's job, the thread, and a
//!   port's list while it holds news): what the thread has PUBLISHED and the
//!   agent not yet taken - the response's head, decoded body bytes, the end -
//!   under its own lock, and what the agent asks (cancelled, its reader
//!   paused);
//! - a `Port` per agent scheduler, counted: the exchanges with news, in the
//!   order the news came, and the agent's wake target (its event loop's
//!   TaskSink), told on the first news since the agent last looked - so a
//!   response that arrives while the loop waits ends the wait (queue 86).
//!
//! Lifetimes ([ruling netthread1-1]; lesson architecture-an-answer-from-
//! another-thread-can-outlive-the-loop-its-owner-waits-on.md): nothing that
//! crosses holds an engine resource - exchanges carry bytes and
//! NetworkResponse values made with the thread's allocator (the Browser's:
//! NetworkContext.allocator, thread-safe), which outlives every agent and
//! the thread. The agent ends its jobs (cancel) and closes its port before
//! it goes; nothing reaches it after that. The thread is the context's,
//! stopped and joined at the context's end, after every agent's.
//!
//! A response's body waits for its agent at most `max_buffered` bytes: past
//! that the thread stops reading it (CURLPAUSE_RECV) until the agent takes
//! what it has - Chromium's network service reads into a 2 MiB data pipe and
//! waits while it is full (services/network/url_loader.cc,
//! URLLoader::ContinueOnResponseStarted, GetDataPipeDefaultAllocationSize(
//! kLargerSizeIfPossible); URLLoader::ReadMore, MOJO_RESULT_SHOULD_WAIT).
//!
//! A body crosses without a copy of its own. Chromium's network service reads
//! straight into the data pipe's shared buffer and the renderer reads straight
//! out of it (mojo's two-phase BeginWriteData / BeginReadData,
//! URLLoader::ReadMore, ResponseBodyLoader); here the buffer curl's writes
//! fill (the transfer's) moves to the exchange whole, the agent hands its
//! client slices of it, and the emptied buffer goes back to the thread to be
//! filled again (`Exchange.spare`). A body's bytes are copied once on each
//! side - into the transfer by curl's write, out by the agent's client - as
//! when the agent drove curl itself, and a steady stream allocates nothing
//! (cost pair costpair-b14b57373: fetch.loopback-stream's instructions 1.292
//! when the exchange copied the body into buffers of its own, grown as it
//! came, and the agent copied each piece again; [ruling netthread1-2]).
//!
//! A turn of the thread looks only at the transfers that something has come
//! for (GitHub #2073): those that curl called back about or says have ended
//! (`news`), whose agents asked something (`poked`), that were handed a
//! connection slot (NetworkContext.tellHanded), or whose time has come (`starts`,
//! `throttles`, `handshakes`, `giving_up`). What depends on the others of a
//! destination is counted there (destinations.zig). The rest wait for nothing
//! but these, and cost a turn nothing: a page may ask for 20,000 images at once.
//! In Debug builds each turn goes through all of them, to find one
//! that would have been forgotten (`missesNone`).

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const platform = @import("platform");
const invariant = @import("invariant");
const curl_backend = @import("curl_backend.zig");
const Lent = @import("../internal/body_pipe.zig").Lent;
const backend = @import("backend.zig");
const Transfer = curl_backend.Transfer;
const NetworkRequest = backend.NetworkRequest;
const Route = backend.Route;
const NetworkResponse = backend.NetworkResponse;
const NetworkError = backend.NetworkError;
const network_context = @import("network_context.zig");
const kit_curl = @import("kit_curl_share");
const Multi = kit_curl.multi.Multi;
const NetworkContext = network_context.NetworkContext;
const NetworkChannel = @import("channel.zig").NetworkChannel;
const Relayed = @import("relayed.zig").Relayed;
const WalkedList = @import("../internal/walked_list.zig").WalkedList;
const destinations_file = @import("destinations.zig");
const Destinations = destinations_file.Destinations;
const Place = destinations_file.Place;

const log = std.log.scoped(.network_scheduler);

/// Each transfer's way through the scheduler and the network thread, one
/// line per step on the `network_scheduler` scope at debug level (lane
/// netpend1, GitHub #119): queued (with a connection slot or waiting for
/// one), handed a slot, added to curl, curl's end, head read, over, and what
/// the agent took when - with the monotonic time in ms, the transfer's
/// address as its name and its destination. A build
/// that enables the scope at debug (`std_options.log_scope_levels`) prints
/// it; every other build compiles the lines out, arguments included: each
/// call stands behind `traced`.
const traced = std.log.logEnabled(.debug, .network_scheduler);

fn traceMs() u64 {
    return platform.monotonicNow().ns / std.time.ns_per_ms;
}

/// The transfer's URL, cut short, for a trace line.
fn traceUrl(ex: *const Exchange) []const u8 {
    const t = ex.transfer orelse return "?";
    return t.url[0..@min(t.url.len, 160)];
}

fn lock(mutex: *std.Io.Mutex) void {
    std.Io.Threaded.mutexLockUncancelable(mutex);
}

fn unlock(mutex: *std.Io.Mutex) void {
    std.Io.Threaded.mutexUnlock(mutex);
}

/// Called once when a transfer ends, with its response or the reason there is
/// none. The response is the callee's. It runs inside `pump`, so it must not
/// block; it may start and cancel other transfers.
pub const Completion = *const fn (context: ?*anyopaque, result: NetworkError!NetworkResponse) void;

/// Who hears a streamed transfer: its response as soon as the headers are
/// in, its body as it arrives, and how it ended. Each runs inside `pump`,
/// never inside a curl call; each may start and cancel transfers, this one
/// included - after cancelling it, nothing more is heard.
pub const StreamClient = struct {
    context: ?*anyopaque,
    /// The response's status and header fields are in. The response has no
    /// body - that comes through `data` - and is the callee's.
    head: *const fn (context: ?*anyopaque, response: NetworkResponse) void,
    /// More of the body. Borrowed for the call.
    data: *const fn (context: ?*anyopaque, bytes: []const u8) void,
    /// The same in a buffer of the network's own, the callee's from here, to give back on this thread once it has read it. Null: it hears of all by `data`.
    lent: ?*const fn (context: ?*anyopaque, lent: Lent) void = null,
    /// The transfer is over: the body ended cleanly, or why not. The last
    /// call. A transfer that failed before its headers were in ends here
    /// without a `head`.
    end: *const fn (context: ?*anyopaque, result: NetworkError!void) void,
    /// How many bytes of the body have arrived so far, before their content
    /// codings were undone (`data` hands on decoded bytes): the body info's
    /// encoded size (HTTP-network fetch 18.1.1.1.8). Called before each
    /// `data` and once more before `end` - the last bytes, a gzip trailer
    /// say, may decode to nothing.
    encoded: ?*const fn (context: ?*anyopaque, total: u64) void = null,
    /// What the network thread read as the transfer ended: called just
    /// before `end`. Fetch's end time is its `at_ns` - every browser stamps
    /// responseEnd where its network reads the body's end, not where the
    /// page's thread gets to it (lane netthread1) - and its `requests_sent`
    /// says whether the network already resent the request
    /// (FetchJob.retryEmptyResponse).
    ended: ?*const fn (context: ?*anyopaque, end: Ended) void = null,

    pub const Ended = struct {
        /// When the network thread saw the transfer end (the monotonic
        /// clock, ns).
        at_ns: u64,
        /// How many times curl sent the request: 2 when libcurl itself
        /// resent a reused connection's request that received nothing
        /// (curl_backend `Transfer.requestsSent`).
        requests_sent: u32,
        /// It went through a proxy that this process does not know of
        /// (`NetworkRelay`), and what failed may be the proxy's.
        by_proxy: bool = false,
        /// How many bytes the body's transfer coding took beside it, for a request
        /// that `tells_details` (curl_backend `Transfer.framingBytes`).
        framing: u64 = 0,
    };
};

pub const NetworkScheduler = struct {
    allocator: Allocator,
    /// Where the network thread lists this agent's news; made on the first
    /// `start` (or `setWake`).
    port: ?*Port = null,
    /// A wake target given before the port was made: the port takes it.
    wake: ?Wake = null,
    /// Every transfer not yet finalized.
    jobs: std.AutoArrayHashMapUnmanaged(*Job, void) = .empty,
    /// The network thread of the requests that carry no network context (a
    /// unit test's): this scheduler's own, made on first use.
    private_thread: ?*NetworkThread = null,
    /// How many `pump`s are running: a client's callback may pump again
    /// (a nested wait). Only the outermost gives delivered buffers back.
    pump_depth: u32 = 0,
    /// What another thread than the network's tells of what it has for the
    /// agent: it wakes whom the network wakes (`setWake`).
    waker: Waker = .{},
    /// The ports of agents that have ended, whose jobs are among `jobs` now
    /// (`join`), each with this scheduler's reference; closed with the last of
    /// its jobs.
    left: std.ArrayListUnmanaged(*Port) = .empty,
    /// A job has left with `port` (`part`), which this agent's end does not
    /// close.
    port_leaves: bool = false,

    /// A wake target: the agent's event loop, whose wait the network ends
    /// when it has something for the agent (`WakeTarget`).
    pub const Wake = WakeTarget;

    /// The agent's record of a transfer the network thread drives, and who
    /// hears it.
    pub const Job = struct {
        /// The caller's allocator, which made this job.
        allocator: Allocator,
        exchange: *Exchange,
        /// Who hears it: the whole response at the end, or a stream.
        client: union(enum) {
            complete: struct { callback: Completion, context: ?*anyopaque },
            stream: StreamClient,
        },
        /// A streamed transfer's `head` has been delivered.
        head_delivered: bool = false,
        /// Its reader asked the network to stop (`pause`).
        paused: bool = false,
    };

    pub fn init(allocator: Allocator) NetworkScheduler {
        return .{ .allocator = allocator };
    }

    /// Cancel every transfer, with no callbacks; close the port, which lets
    /// the wake target go; end this scheduler's own network thread, if it
    /// made one.
    pub fn deinit(self: *NetworkScheduler) void {
        self.waker.set(null);
        while (self.jobs.count() > 0) self.cancel(self.jobs.keys()[self.jobs.count() - 1]);
        self.jobs.deinit(self.allocator);
        for (self.left.items) |port| {
            port.close();
            port.release();
        }
        self.left.deinit(self.allocator);
        if (self.port) |port| {
            if (self.port_leaves) port.setWake(null) else port.close();
            port.release();
            self.port = null;
        }
        if (self.wake) |old| if (old.release) |release| release(old.context);
        self.wake = null;
        if (self.private_thread) |thread| thread.destroy();
        self.private_thread = null;
    }

    /// Who to wake when the network has something for this agent (null:
    /// no one); the previous target is let go.
    pub fn setWake(self: *NetworkScheduler, target: ?Wake) void {
        self.waker.set(target);
        if (self.port) |port| return port.setWake(target);
        if (self.wake) |old| if (old.release) |release| release(old.context);
        self.wake = target;
    }

    /// The port, made on first use with `allocator` - the network thread's
    /// (the Browser's, NetworkContext.allocator): the port's last reference
    /// may go on that thread, with the last exchange that names it.
    fn ensurePort(self: *NetworkScheduler, allocator: Allocator) NetworkError!*Port {
        if (self.port) |port| return port;
        const port = Port.create(allocator) catch return NetworkError.OutOfMemory;
        self.port = port;
        const target = self.wake;
        self.wake = null;
        port.setWake(target);
        return port;
    }

    /// The network thread that a transfer by `route` runs on: its Browser's,
    /// or - with no network context - this scheduler's own.
    /// curl's global state must be initialized first (Transfer.create does).
    fn threadFor(self: *NetworkScheduler, route: *const Route) NetworkError!*NetworkThread {
        if (route.network) |context| return context.networkThread() orelse NetworkError.Unknown;
        if (self.private_thread) |thread| return thread;
        const thread = NetworkThread.create(self.allocator, .{}) catch return NetworkError.OutOfMemory;
        self.private_thread = thread;
        return thread;
    }

    /// Start a transfer for `request` by `route`, whose response `on_complete`
    /// receives.
    /// The job is made with `allocator`; the transfer and the response with
    /// the network thread's. It is under way when this returns, but only
    /// `pump` delivers its end; and neither is needed after this returns -
    /// the transfer copies what curl reads.
    pub fn start(
        self: *NetworkScheduler,
        allocator: Allocator,
        request: *const NetworkRequest,
        route: *const Route,
        on_complete: Completion,
        context: ?*anyopaque,
    ) NetworkError!*Job {
        return self.startJob(allocator, request, route, .{ .complete = .{ .callback = on_complete, .context = context } });
    }

    /// Start a transfer for `request` by `route` whose response `client` hears
    /// as it arrives: headers first, then the body in pieces. Otherwise as `start`.
    pub fn startStreaming(
        self: *NetworkScheduler,
        allocator: Allocator,
        request: *const NetworkRequest,
        route: *const Route,
        client: StreamClient,
    ) NetworkError!*Job {
        return self.startJob(allocator, request, route, .{ .stream = client });
    }

    /// Make what a request to come will need of `request`'s server (`NetworkRequest.early`), by `route`: its connection, or its address. Nobody hears of it, and
    /// it does not count as in flight; it goes on when this agent ends. Nothing is made where the site is being connected to, or has all the connections that
    /// it may.
    pub fn startEarly(self: *NetworkScheduler, request: *const NetworkRequest, route: *const Route) NetworkError!void {
        const context = route.network orelse return;
        // The browser's process has the network of a page's.
        if (context.channel) |far| return far.startEarly(request);
        if (!kit_curl.options.handshakes_observed) return;
        return (try self.ensurePort(context.allocator)).startEarly(context, request, route);
    }

    fn startJob(
        self: *NetworkScheduler,
        allocator: Allocator,
        request: *const NetworkRequest,
        route: *const Route,
        client: @FieldType(Job, "client"),
    ) NetworkError!*Job {
        const thread_allocator = if (route.network) |context| context.allocator else self.allocator;
        const port = try self.ensurePort(thread_allocator);
        // The browser's process has the network of a page's.
        const channel = if (route.network) |context| context.channel else null;
        const ex = if (channel) |far|
            try Exchange.create(far.allocator, .{ .channel = far }, port, request, client == .stream)
        else made: {
            // Configured here, on the agent's thread, with the network thread's
            // allocator (the Browser's: NetworkContext.allocator; a context-less
            // request's, this scheduler's); driven from the hand-over on by the
            // network thread alone. Made first: it takes curl's global state,
            // which the thread's multi handle needs too.
            const transfer = try Transfer.create(thread_allocator, request, route, .{});
            if (client == .stream) transfer.handsOnBody(max_buffered);
            const thread = self.threadFor(route) catch |err| {
                transfer.destroy();
                return err;
            };
            break :made try Exchange.of(thread, transfer, port, request, route, client == .stream);
        };
        // From here the exchange's end frees the transfer.
        errdefer ex.release();

        const job = allocator.create(Job) catch return NetworkError.OutOfMemory;
        errdefer allocator.destroy(job);
        job.* = .{ .allocator = allocator, .exchange = ex, .client = client };
        self.jobs.put(self.allocator, job, {}) catch return NetworkError.OutOfMemory;
        errdefer _ = self.jobs.swapRemove(job);
        ex.job = job;
        switch (ex.far) {
            .thread => ex.handOver() catch return NetworkError.OutOfMemory,
            .channel => |far| far.start(ex, request) catch return NetworkError.OutOfMemory,
        }
        return job;
    }

    /// End `job` now. Its callback never runs, and what it received is
    /// dropped. Safe from a completion callback, including for a job whose
    /// news is listed and not yet delivered. `job` must not have been
    /// delivered: its callback is the end of it.
    pub fn cancel(self: *NetworkScheduler, job: *Job) void {
        if (!self.jobs.contains(job)) return;
        const ex = job.exchange;
        if (traced) log.debug("{d} cancelled {x}", .{ traceMs(), @intFromPtr(ex) });
        lock(&ex.mutex);
        ex.cancelled = true;
        unlock(&ex.mutex);
        ex.far.cancelled(ex);
        self.finalize(job);
    }

    /// `job` is to outlive its agent, which ends (GitHub #1636): it is not
    /// this scheduler's any more. For the network thread nothing changes: it
    /// goes on listing the job's news in the port that it was started with,
    /// which stays open for it. The port wakes nobody, and nothing looks into
    /// it, until the job is another agent's (`join`) or nobody's (`drop`).
    /// Either comes after this scheduler's `deinit`, which ends the port's
    /// other jobs, and all that left with one port go from one thread to
    /// another at once: whoever looks into it reads what each exchange says of
    /// its job. The network thread has to stay too: it is a network context's.
    pub fn part(self: *NetworkScheduler, job: *Job) void {
        invariant.assert(self.private_thread == null or job.exchange.far != .thread or job.exchange.far.thread != self.private_thread, @src());
        invariant.assert(self.jobs.swapRemove(job), @src());
        job.exchange.port.parted += 1;
        self.port_leaves = true;
    }

    /// `jobs`, whose agents have ended (`part`), are this agent's from here
    /// on: `pump` hands out their news with that of its own, which wakes whom
    /// its own wakes. Out of memory, none of them is.
    pub fn join(self: *NetworkScheduler, jobs: []const *Job) NetworkError!void {
        if (jobs.len == 0) return;
        self.jobs.ensureUnusedCapacity(self.allocator, jobs.len) catch return NetworkError.OutOfMemory;
        self.left.ensureUnusedCapacity(self.allocator, jobs.len) catch return NetworkError.OutOfMemory;
        const own = try self.ensurePort(jobs[0].exchange.allocator);
        for (jobs) |job| {
            self.jobs.putAssumeCapacity(job, {});
            const port = job.exchange.port;
            if (std.mem.indexOfScalar(*Port, self.left.items, port) != null) continue;
            self.left.appendAssumeCapacity(port.retain());
            port.setWake(.{ .context = own.retain(), .wake = Port.nudge, .release = Port.letGo });
        }
    }

    /// End `job`, whose agent has ended (`part`) and which joins no other. Its
    /// callback never runs.
    pub fn drop(job: *Job) void {
        const ex = job.exchange;
        if (traced) log.debug("{d} dropped by nobody's {x}", .{ traceMs(), @intFromPtr(ex) });
        lock(&ex.mutex);
        ex.cancelled = true;
        unlock(&ex.mutex);
        ex.far.cancelled(ex);
        ex.job = null;
        // The last of those that left with its port: nobody will look there.
        ex.port.parted -= 1;
        if (ex.port.parted == 0) ex.port.close();
        ex.release();
        job.allocator.destroy(job);
    }

    /// Stop receiving `job`'s body for now - its reader is behind. The
    /// network thread stops reading the socket (CURLPAUSE_RECV), so the peer
    /// is held back by TCP flow control; what arrived already waits in the
    /// exchange until `unpause`.
    pub fn pause(self: *NetworkScheduler, job: *Job) void {
        if (!self.jobs.contains(job) or job.paused) return;
        job.paused = true;
        const ex = job.exchange;
        lock(&ex.mutex);
        ex.reader_paused = true;
        unlock(&ex.mutex);
        ex.far.poke(ex);
    }

    /// Go on receiving after `pause`: what waited in the exchange is listed
    /// for the next `pump`.
    pub fn unpause(self: *NetworkScheduler, job: *Job) void {
        if (!self.jobs.contains(job) or !job.paused) return;
        job.paused = false;
        const ex = job.exchange;
        lock(&ex.mutex);
        ex.reader_paused = false;
        const waiting = ex.taken_head < ex.taken.items.len or ex.body.items.len > 0 or ex.end != null;
        unlock(&ex.mutex);
        if (waiting) ex.port.post(ex);
        ex.far.poke(ex);
    }

    /// Transfers not yet finalized.
    pub fn inFlight(self: *const NetworkScheduler) usize {
        return self.jobs.count();
    }

    /// Whether a navigation's transfer has news for `pump` (Port.
    /// navigation_news).
    pub fn hasNavigationNews(self: *const NetworkScheduler) bool {
        const port = self.port orelse return false;
        return port.hasNavigationNews();
    }

    /// Transfers waiting for a connection slot (counted in `inFlight`).
    pub fn waitingForSlot(self: *const NetworkScheduler) usize {
        var n: usize = 0;
        for (self.jobs.keys()) |job| {
            if (job.exchange.slot_waiting.load(.acquire)) n += 1;
        }
        return n;
    }

    /// Whether the request of `job` has left: its last byte is with the
    /// system. The network thread looks for it from the first time that
    /// anybody asks, and what it finds is news (`waitForSockets`).
    pub fn requestHasLeft(_: *const NetworkScheduler, job: *const Job) bool {
        const ex = job.exchange;
        switch (ex.far) {
            .thread => |thread| if (!ex.asked_sent.swap(true, .acq_rel)) {
                thread.tells_sent.store(true, .release);
                thread.poke();
            },
            // With the browser's process, which sends it whatever becomes of
            // this one (`NetworkChannel.start`).
            .channel => {},
        }
        return ex.sent.load(.acquire);
    }

    /// With nothing to do: wait at most `ms` for the network to have
    /// something for this agent. Returns at once with nothing in flight, or
    /// with news waiting.
    pub fn waitForSockets(self: *NetworkScheduler, ms: u32) void {
        if (self.jobs.count() == 0) return;
        const port = self.port orelse return;
        port.waitForNews(ms);
    }

    /// Whether something of the answer to `job` waits to be delivered: its
    /// request has left, though nobody was told so (`requestHasLeft`).
    pub fn hasAnswer(_: *const NetworkScheduler, job: *const Job) bool {
        const ex = job.exchange;
        lock(&ex.mutex);
        defer unlock(&ex.mutex);
        return ex.head != null or ex.end != null;
    }

    /// How much news there has been for this agent, for `waitForMore`.
    pub fn newsSoFar(self: *const NetworkScheduler) u32 {
        return if (self.port) |port| port.seq.load(.acquire) else 0;
    }

    /// Wait at most `ms` for news behind the `seen` that there were, which
    /// nobody takes meanwhile.
    pub fn waitForMore(self: *NetworkScheduler, seen: u32, ms: u32) void {
        if (self.port) |port| port.waitBehind(seen, ms);
    }

    /// Hand each client what the network thread published since the last
    /// pump, in the order it arrived: a streamed transfer's head, its body,
    /// its end; a whole response at its end. Returns whether any callback
    /// ran.
    pub fn pump(self: *NetworkScheduler) bool {
        const port = self.port orelse return false;
        const delivered = self.pumpPort(port);
        if (self.left.items.len != 0) {
            @branchHint(.unlikely);
            return self.pumpLeft(port) or delivered;
        }
        return delivered;
    }

    /// What came in the ports of agents that have ended (`join`), whose news
    /// `own`, this agent's, was told of. One whose last job is over is closed.
    noinline fn pumpLeft(self: *NetworkScheduler, own: *Port) bool {
        own.forgetNudge();
        var delivered = false;
        var i: usize = 0;
        while (i < self.left.items.len) {
            const port = self.left.items[i];
            if (self.pumpPort(port)) delivered = true;
            const at = std.mem.indexOfScalar(*Port, self.left.items, port) orelse continue;
            const goes_on = for (self.jobs.keys()) |job| {
                if (job.exchange.port == port) break true;
            } else false;
            if (goes_on) {
                i = at + 1;
                continue;
            }
            _ = self.left.orderedRemove(at);
            i = at;
            port.close();
            port.release();
        }
        // The last of them is closed: whatever one told meanwhile, there is
        // nothing to look for (`Port.waitForNews` would not wait).
        if (self.left.items.len == 0) own.forgetNudge();
        return delivered;
    }

    fn pumpPort(self: *NetworkScheduler, port: *Port) bool {
        // News that there was no memory to list, or to take, last time: any
        // transfer may have it.
        if (port.left_behind.load(.acquire)) {
            @branchHint(.unlikely);
            port.left_behind.store(false, .release);
            for (self.jobs.keys()) |job| {
                if (job.exchange.port == port) port.listAgain(job.exchange);
            }
        }
        var news: std.ArrayListUnmanaged(*Exchange) = .empty;
        defer news.deinit(self.allocator);
        // Out of memory: the news stays listed for the next pump.
        port.take(&news, self.allocator) catch {
            port.left_behind.store(true, .release);
            return false;
        };
        self.pump_depth += 1;
        defer self.pump_depth -= 1;
        var delivered = false;
        for (news.items) |ex| {
            // A callback may cancel the job, or any other: the job is looked
            // up afresh before each delivery, and the list's reference keeps
            // the exchange - and the buffer a piece was handed from.
            while (ex.job) |opaque_job| {
                const job: *Job = @ptrCast(@alignCast(opaque_job));
                if (!self.deliverOne(job, ex)) break;
                delivered = true;
            }
            // Every callback that was handed a piece has returned.
            if (self.pump_depth == 1) ex.recycle();
            ex.release();
        }
        return delivered;
    }

    /// Whether news waits that nothing tells of again: there was no memory
    /// to list it or to take it. The loop asks for it again by itself, after
    /// a while (`AgentFetches.sleepBoundMs`).
    pub fn leftNewsBehind(self: *const NetworkScheduler) bool {
        const port = self.port orelse return false;
        for (self.left.items) |left| {
            if (left.left_behind.load(.acquire)) return true;
        }
        return port.left_behind.load(.acquire);
    }

    /// One thing `ex` has for `job`'s client. Whether it delivered one.
    fn deliverOne(self: *NetworkScheduler, job: *Job, ex: *Exchange) bool {
        switch (job.client) {
            .stream => |client| {
                // The buffers handed on before this call are done with: in the
                // outermost pump the callback that read the last piece of each
                // has returned. They go back to the thread at once, so a body
                // that keeps arriving while one pump delivers it reuses them.
                if (self.pump_depth == 1) ex.recycle();
                // The body taken from the exchange, a piece at a time: a reader
                // that falls behind pauses between pieces (its pipe's high-water
                // mark), not a whole take later.
                if (ex.taken_head < ex.taken.items.len) {
                    if (job.paused) return false;
                    // A slice of the buffer the thread filled, not a copy: the
                    // buffer is the exchange's, which outlives a callback that
                    // cancels this very job (the pump holds the exchange), and
                    // it goes back to the thread only once every callback
                    // handed a piece of it has returned (`Exchange.recycle`).
                    const whole = &ex.taken.items[ex.taken_head];
                    if (client.lent) |lend| if (ex.taken_off == 0 and whole.items.len <= delivery_piece) {
                        const lent = ex.lend(whole);
                        ex.taken_head += 1;
                        if (client.encoded) |report| report(client.context, ex.taken_encoded);
                        lend(client.context, lent);
                        return true;
                    };
                    const buffer = whole.items;
                    const n = @min(buffer.len - ex.taken_off, delivery_piece);
                    const piece = buffer[ex.taken_off..][0..n];
                    ex.taken_off += n;
                    if (ex.taken_off == buffer.len) {
                        ex.taken_head += 1;
                        ex.taken_off = 0;
                    }
                    if (client.encoded) |report| report(client.context, ex.taken_encoded);
                    client.data(client.context, piece);
                    return true;
                }
                lock(&ex.mutex);
                if (ex.head) |head| {
                    ex.head = null;
                    unlock(&ex.mutex);
                    job.head_delivered = true;
                    if (traced) log.debug("{d} agent took head {x}", .{ traceMs(), @intFromPtr(ex) });
                    client.head(client.context, head);
                    return true;
                }
                // Its reader is behind: what arrived waits in the exchange (up
                // to `max_buffered`; the thread stopped reading), as a
                // browser's body waits in its data pipe while the page's stream
                // does not read it. `unpause` lists it again.
                if (job.paused) {
                    unlock(&ex.mutex);
                    return false;
                }
                if (ex.body.items.len > 0) {
                    // Out of memory: the body stays published, for the next
                    // pump.
                    ex.taken.appendSlice(ex.allocator, ex.body.items) catch {
                        unlock(&ex.mutex);
                        ex.port.left_behind.store(true, .release);
                        return false;
                    };
                    ex.body.clearRetainingCapacity();
                    const taken = ex.body_len;
                    ex.body_len = 0;
                    ex.taken_encoded = ex.encoded;
                    const drained = ex.buffer_full;
                    ex.buffer_full = false;
                    unlock(&ex.mutex);
                    switch (ex.far) {
                        // The thread stopped reading at its bound: go on.
                        .thread => |thread| if (drained) thread.pokeFor(ex),
                        .channel => |far| far.taken(ex, taken),
                    }
                    return self.deliverOne(job, ex);
                }
                if (ex.end) |end| {
                    ex.end = null;
                    const encoded = ex.encoded;
                    unlock(&ex.mutex);
                    self.finalize(job);
                    if (traced) log.debug("{d} agent took end {x}", .{ traceMs(), @intFromPtr(ex) });
                    if (client.encoded) |report| report(client.context, encoded);
                    if (client.ended) |report| report(client.context, .{ .at_ns = end.at_ns, .requests_sent = end.requests_sent, .by_proxy = end.by_proxy, .framing = end.framing });
                    client.end(client.context, end.result.stream);
                    return true;
                }
                unlock(&ex.mutex);
                return false;
            },
            .complete => |client| {
                lock(&ex.mutex);
                const end = ex.end orelse {
                    unlock(&ex.mutex);
                    return false;
                };
                ex.end = null;
                unlock(&ex.mutex);
                if (traced) log.debug("{d} agent took end {x}", .{ traceMs(), @intFromPtr(ex) });
                self.finalize(job);
                client.callback(client.context, end.result.complete);
                return true;
            },
        }
    }

    /// How much of a body one `data` call hands on at most: a room of the backend's (`body_piece`), which goes on whole.
    const delivery_piece: usize = 64 * 1024;

    /// Take `job` out of the scheduler and free it, before its last callback
    /// runs: the exchange forgets it, and the agent's reference goes.
    fn finalize(self: *NetworkScheduler, job: *Job) void {
        invariant.assert(self.jobs.swapRemove(job), @src());
        const ex = job.exchange;
        ex.job = null;
        ex.release();
        job.allocator.destroy(job);
    }
};

/// Who drives a transfer, for its agent: the network thread of this process, or
/// the browser's process, which has the network of a page's (GitHub #691).
pub const FarEnd = union(enum) {
    thread: *NetworkThread,
    channel: @import("ipc").Only(*NetworkChannel),

    /// The agent wants nothing more of `ex`, which says so.
    fn cancelled(self: FarEnd, ex: *Exchange) void {
        switch (self) {
            .thread => |thread| thread.pokeFor(ex),
            .channel => |channel| channel.cancel(ex),
        }
    }

    /// The agent's reader has stopped, or goes on. The browser's process is
    /// told how much is taken, and nothing else (`NetworkChannel.taken`).
    fn poke(self: FarEnd, ex: *Exchange) void {
        switch (self) {
            .thread => |thread| thread.pokeFor(ex),
            .channel => {},
        }
    }
};

/// The futex calls' Io: a futex wait and wake are plain system calls on an
/// address (runtime.task_sink's choice).
fn futexIo() std.Io {
    return std.Io.Threaded.global_single_threaded.io();
}

fn nowNs() u64 {
    return platform.monotonicNow().ns;
}

/// How many decoded body bytes a transfer holds for its agent before the
/// thread stops reading it: Chromium's data pipe on 64-bit desktop
/// (services/network/public/cpp/loading_params.cc,
/// kLargerDataPipeAllocationSize).
pub const max_buffered: usize = 2 * 1024 * 1024;

/// Who hears that the network has something for an agent: its event loop,
/// whose wait it ends. `wake` from any thread, until the port lets the
/// target go, when it calls `release` (the reference it was handed with).
pub const WakeTarget = struct {
    context: *anyopaque,
    wake: *const fn (context: *anyopaque) void,
    release: ?*const fn (context: *anyopaque) void = null,
};

/// How a thread other than the network's says that it has something for an
/// agent: a service worker's answer, or a piece of a body that crosses threads
/// (service_worker_fetch.zig). It wakes whom the network wakes, the agent's
/// event loop, which then asks each of its fetches (`AgentFetches.pump`).
///
/// The agent's scheduler has it, and whoever tells borrows it: under a lock of
/// its own, beneath which the agent takes it back before its scheduler ends.
pub const Waker = struct {
    mutex: std.Io.Mutex = .init,
    /// BORROWED: the scheduler, or its port, holds the reference.
    target: ?WakeTarget = null,

    /// From any thread.
    pub fn wake(self: *Waker) void {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        if (self.target) |t| t.wake(t.context);
    }

    fn set(self: *Waker, target: ?WakeTarget) void {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        self.target = target;
    }
};

/// An agent scheduler's door from the network thread: the exchanges with
/// news since the agent last looked, in the order the news came.
pub const Port = struct {
    allocator: Allocator,
    refs: std.atomic.Value(u32) = .init(1),
    mutex: std.Io.Mutex = .init,
    /// Each holds a reference (`Exchange.listed` says it is here).
    ready: std.ArrayListUnmanaged(*Exchange) = .empty,
    target: ?WakeTarget = null,
    closed: bool = false,
    /// The browser's side of a page's process has no agent that looks: it takes
    /// the news where there is some, on the network thread (`NetworkRelay`).
    /// Fixed when the port is made.
    taker: ?Taker = null,
    /// Bumped by every news: the word `waitForNews` waits on.
    seq: std.atomic.Value(u32) = .init(0),
    /// How many `waitForNews` are waiting: news wakes the word only then.
    /// The event loop waits in its TaskSink, not here, so most news needs
    /// no futex call at all.
    waiters: std.atomic.Value(u32) = .init(0),
    /// A navigation's exchange has news not taken yet: what the window
    /// loop reads, without the lock, at every task boundary, to hand a
    /// navigation its response then and not once the turn's tasks have all
    /// run (browser/event_loop.zig `runBetweenTasks`; GH #220). Cleared by
    /// `take`, which takes every news with it.
    navigation_news: std.atomic.Value(u32) = .init(0),
    /// There is news that is not listed, or was not taken, for want of
    /// memory: the next pump looks at every transfer of the agent's.
    left_behind: std.atomic.Value(bool) = .init(false),
    /// Under `mutex`: a port that this agent has of one that ended has news
    /// (`NetworkScheduler.join`), and no pump has looked since.
    nudged: bool = false,
    /// How many jobs have left their agent with it (`NetworkScheduler.part`),
    /// less those that ended with no other (`drop`): the last of these closes
    /// it. Theirs who has the jobs.
    parted: u32 = 0,
    /// How many of its early exchanges there are (`NetworkScheduler.startEarly`): a connection each, or a lookup.
    early: [2]std.atomic.Value(u32) = @splat(.init(0)),

    /// How many there may be of each. A page's links name whom they like, and none of them asks anybody: a thousand would open a thousand sockets at once.
    /// Twenty is Firefox's number for a process (network.http.speculative-parallel-limit; nsHttpConnectionMgr::DoSpeculativeConnectionInternal passes the ones
    /// over it by, as here). Chrome begins three at a time and has the others wait (content's PreconnectManagerImpl, kMaxInflightPreresolves), up to its pool's
    /// 256 sockets; WebKit has no number of its own. Of 43 pages of large sites one names sixteen, the others thirteen at most.
    const max_early = 20;

    /// `NetworkScheduler.startEarly` for whoever has this port: an agent, or the browser's end of a page's process.
    pub fn startEarly(self: *Port, context: *NetworkContext, request: *const NetworkRequest, route: *const Route) NetworkError!void {
        if (!kit_curl.options.handshakes_observed) return;
        if (!self.takeEarly(request.early)) return;
        const ex = self.earlyExchange(context, request, route) catch |err| {
            _ = self.earlyOf(request.early).fetchSub(1, .monotonic);
            return err;
        };
        const thread = ex.far.thread;
        defer ex.release();
        const found = network_context.connectionGroupOf(&ex.destination_buf, request.url, request.connection_key) orelse return;
        ex.destination_len = found.len;
        ex.network = context;
        if (request.early == .connection and !(context.tryTakeFreeConnectionSlot(ex.destination(), ex, ex.slot_ask) catch return NetworkError.OutOfMemory)) return;
        if (traced) log.debug("{d} early {x} {t} {s}", .{ traceMs(), @intFromPtr(ex), request.early, ex.destination() });
        thread.submit(ex.retain()) catch {
            ex.releaseSlot();
            // (To one that waits, perhaps, of which the thread is to hear.)
            thread.poke();
            ex.release();
            return NetworkError.OutOfMemory;
        };
    }

    /// Its end takes one from the port's count (`Exchange.destroy`).
    fn earlyExchange(self: *Port, context: *NetworkContext, request: *const NetworkRequest, route: *const Route) NetworkError!*Exchange {
        const transfer = try Transfer.create(context.allocator, request, route, .{});
        errdefer transfer.destroy();
        const thread = context.networkThread() orelse return NetworkError.Unknown;
        const ex = try Exchange.create(thread.allocator, .{ .thread = thread }, self, request, false);
        ex.early = request.early;
        ex.transfer = transfer;
        return ex;
    }

    fn takeEarly(self: *Port, kind: NetworkRequest.Early) bool {
        const count = self.earlyOf(kind);
        if (count.fetchAdd(1, .monotonic) < max_early) return true;
        _ = count.fetchSub(1, .monotonic);
        return false;
    }

    fn earlyOf(self: *Port, kind: NetworkRequest.Early) *std.atomic.Value(u32) {
        return &self.early[@intFromBool(kind == .lookup)];
    }

    pub const Taker = struct {
        context: *anyopaque,
        /// `ex` has news.
        take: *const fn (context: *anyopaque, ex: *Exchange) void,
        /// The port is gone: the last call.
        release: *const fn (context: *anyopaque) void,
    };

    pub fn create(allocator: Allocator) Allocator.Error!*Port {
        const self = try allocator.create(Port);
        self.* = .{ .allocator = allocator };
        return self;
    }

    pub fn retain(self: *Port) *Port {
        _ = self.refs.fetchAdd(1, .monotonic);
        return self;
    }

    pub fn release(self: *Port) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        std.debug.assert(self.ready.items.len == 0);
        self.ready.deinit(self.allocator);
        if (self.taker) |taker| taker.release(taker.context);
        self.allocator.destroy(self);
    }

    /// Who to wake from now on (null: no one); the previous target is let go.
    pub fn setWake(self: *Port, target: ?WakeTarget) void {
        lock(&self.mutex);
        const old = self.target;
        self.target = if (self.closed) null else target;
        unlock(&self.mutex);
        if (old) |t| if (t.release) |r| r(t.context);
        if (self.closed) if (target) |t| if (t.release) |r| r(t.context);
    }

    /// The agent's end: nothing is listed or woken from now on; what was
    /// listed is let go.
    pub fn close(self: *Port) void {
        lock(&self.mutex);
        self.closed = true;
        const old = self.target;
        self.target = null;
        var listed = self.ready;
        self.ready = .empty;
        for (listed.items) |ex| ex.listed = false;
        unlock(&self.mutex);
        if (old) |t| if (t.release) |r| r(t.context);
        for (listed.items) |ex| ex.release();
        listed.deinit(self.allocator);
        self.bump();
    }

    /// The thread: `ex` has news. Listed once until the agent takes it; the
    /// first news since the agent last looked wakes it.
    pub fn post(self: *Port, ex: *Exchange) void {
        if (self.taker) |taker| {
            @branchHint(.unlikely);
            return taker.take(taker.context, ex);
        }
        lock(&self.mutex);
        if (self.closed or ex.listed) {
            unlock(&self.mutex);
            return;
        }
        // Out of memory it is not listed: the agent is told so, and its next
        // pump lists it.
        const first = !self.list(ex) or self.ready.items.len == 1;
        const target = self.target;
        if (first) if (target) |t| t.wake(t.context);
        unlock(&self.mutex);
        self.bump();
    }

    /// The agent: `ex` may have news that is not listed (`left_behind`). It
    /// is asked for by the pump that calls this, so nobody is woken.
    fn listAgain(self: *Port, ex: *Exchange) void {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        if (!self.closed and !ex.listed) _ = self.list(ex);
    }

    /// Under `mutex`: `ex`, with a reference, at the end of `ready`. False
    /// when there is no memory for it (`left_behind`).
    fn list(self: *Port, ex: *Exchange) bool {
        self.ready.append(self.allocator, ex) catch {
            self.left_behind.store(true, .release);
            return false;
        };
        _ = ex.retain();
        ex.listed = true;
        if (ex.navigation) self.navigation_news.store(1, .release);
        return true;
    }

    fn bump(self: *Port) void {
        _ = self.seq.fetchAdd(1, .release);
        // A waiter counts itself before it looks for news (under the mutex
        // the news was listed under): one that counted itself after this
        // read finds the news and does not wait.
        if (self.waiters.load(.seq_cst) == 0) return;
        futexIo().futexWake(u32, &self.seq.raw, std.math.maxInt(u32));
    }

    /// The agent: every exchange listed so far, in order, moved to `out`
    /// with its reference. On OutOfMemory nothing moves.
    pub fn take(self: *Port, out: *std.ArrayListUnmanaged(*Exchange), out_allocator: Allocator) Allocator.Error!void {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        if (self.ready.items.len == 0) return;
        try out.appendSlice(out_allocator, self.ready.items);
        for (self.ready.items) |ex| ex.listed = false;
        self.ready.clearRetainingCapacity();
        self.navigation_news.store(0, .release);
    }

    /// Whether a navigation's exchange has news not taken yet: one atomic
    /// load, any thread.
    pub fn hasNavigationNews(self: *const Port) bool {
        return self.navigation_news.load(.acquire) != 0;
    }

    /// Whether news waits.
    pub fn hasNews(self: *Port) bool {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        return self.ready.items.len > 0 or self.nudged;
    }

    /// The wake target of a port whose agent has ended (`NetworkScheduler.
    /// join`): its news wakes the agent that has it now, which this port is.
    fn nudge(context: *anyopaque) void {
        const self: *Port = @ptrCast(@alignCast(context));
        lock(&self.mutex);
        self.nudged = true;
        if (self.target) |t| t.wake(t.context);
        unlock(&self.mutex);
        self.bump();
    }

    fn letGo(context: *anyopaque) void {
        const self: *Port = @ptrCast(@alignCast(context));
        self.release();
    }

    /// The agent looks into all its ports now.
    fn forgetNudge(self: *Port) void {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        self.nudged = false;
    }

    /// The agent, with nothing to do: wait until news comes or `ms` pass.
    /// Spurious returns are allowed.
    pub fn waitForNews(self: *Port, ms: u32) void {
        const seen = self.seq.load(.acquire);
        _ = self.waiters.fetchAdd(1, .seq_cst);
        defer _ = self.waiters.fetchSub(1, .release);
        if (self.hasNews()) return;
        self.sleep(seen, ms);
    }

    /// Whoever waits looks again (`waitBehind`): a BlockingWait's sleeper.
    pub fn look(context: *anyopaque) void {
        const self: *Port = @ptrCast(@alignCast(context));
        self.bump();
    }

    /// Wait until something has been said since `seq` was `seen`, or `ms` pass.
    /// Spurious returns are allowed.
    pub fn waitBehind(self: *Port, seen: u32, ms: u32) void {
        _ = self.waiters.fetchAdd(1, .seq_cst);
        defer _ = self.waiters.fetchSub(1, .release);
        self.sleep(seen, ms);
    }

    fn sleep(self: *Port, seen: u32, ms: u32) void {
        const timeout: std.Io.Timeout = .{ .duration = .{
            .raw = .fromNanoseconds(@as(u64, ms) * std.time.ns_per_ms),
            .clock = .awake,
        } };
        futexIo().futexWaitTimeout(u32, &self.seq.raw, seen, timeout) catch {};
    }
};

/// One transfer, between the thread that drives it and the agent that hears
/// it. Made by the agent (`create`), handed to the thread (`NetworkThread.
/// submit`), freed with its last reference.
/// The network thread's record, for its current turn, of the connection of
/// each destination that first carried an HTTP/2 request
/// (curl_backend.zig `beforeEachRequest`). Owned by the thread; reset at each turn
/// (`reset`); its destinations are BORROWED from the transfers it drives.
pub const SessionRace = struct {
    allocator: Allocator,
    claims: std.ArrayListUnmanaged(Claim) = .empty,

    const Claim = struct {
        destination: []const u8,
        connection: i64,
    };

    /// Whether `connection` carries this turn's HTTP/2 requests to
    /// `destination`: the first connection to ask does.
    pub fn claim(self: *SessionRace, destination: []const u8, connection: i64) bool {
        for (self.claims.items) |c| {
            if (std.mem.eql(u8, c.destination, destination)) return c.connection == connection;
        }
        // Out of memory: no record, so no request is held back.
        self.claims.append(self.allocator, .{ .destination = destination, .connection = connection }) catch {};
        return true;
    }

    pub fn reset(self: *SessionRace) void {
        self.claims.clearRetainingCapacity();
    }

    pub fn deinit(self: *SessionRace) void {
        self.claims.deinit(self.allocator);
    }
};

pub const Exchange = struct {
    /// The thread's allocator: this, the transfer, and every byte published.
    allocator: Allocator,
    refs: std.atomic.Value(u32) = .init(1),
    /// Who drives it.
    far: FarEnd,
    port: *Port,
    /// Streamed: head, body, end as they come; else only the end, with the
    /// whole response.
    streamed: bool,
    /// A navigation's (NetworkRequest.navigation): its news raises its
    /// port's `navigation_news`.
    navigation: bool = false,
    /// Nobody's: a connection, or an address, for a request to come (NetworkScheduler.startEarly).
    early: NetworkRequest.Early = .no,

    // -- Shared, under `mutex` --------------------------------------------
    mutex: std.Io.Mutex = .init,
    /// The head, published, not taken yet (a streamed transfer's).
    head: ?NetworkResponse = null,
    /// Decoded body bytes published and not taken (a streamed transfer's),
    /// in order: each a buffer the transfer filled, moved here whole
    /// (Transfer.takeBody).
    body: std.ArrayListUnmanaged(Bytes) = .empty,
    /// The bytes in `body`: what `max_buffered` bounds.
    body_len: usize = 0,
    /// Buffers the agent has handed on, emptied with their capacity kept:
    /// the thread gives the transfer the next one to fill. At most
    /// `max_buffered` bytes of capacity wait here; past that a buffer is
    /// freed.
    spare: std.ArrayListUnmanaged(Bytes) = .empty,
    spare_capacity: usize = 0,
    /// The body's encoded size so far (HTTP-network fetch 18.1.1.1.8).
    encoded: u64 = 0,
    /// The end, published, not taken yet.
    end: ?End = null,
    /// The agent wants nothing more: the thread drops the transfer.
    cancelled: bool = false,
    /// The agent's reader is behind (NetworkScheduler.pause).
    reader_paused: bool = false,
    /// The thread stopped reading because `body` reached `max_buffered`.
    buffer_full: bool = false,

    // -- Under the port's mutex --------------------------------------------
    listed: bool = false,

    // -- Under the thread's mutex ------------------------------------------
    /// Its agent has asked something (`NetworkThread.pokeFor`).
    in_poked: WalkedList.Node = .{},
    is_poked: bool = false,

    // -- The thread's alone ------------------------------------------------
    /// The thread's lists, which it goes through instead of all that it drives (GitHub #2073).
    /// `number`: a transfer that was handed over later has a higher one; 0: it is not driven.
    number: u64 = 0,
    /// Where it is in `NetworkThread.driving`.
    index: usize = 0,
    in_looks: WalkedList.Node = .{},
    is_looked_at: bool = false,
    in_news: WalkedList.Node = .{},
    has_news: bool = false,
    /// In the list of those that something ends or begins for by the time: `timed` says which.
    in_timed: WalkedList.Node = .{},
    timed: enum { no, start, throttle, handshake } = .no,
    place: Place = .{},
    transfer: ?*Transfer,
    in_multi: bool = false,
    head_published: bool = false,
    /// Its destination was noted as speaking HTTP/2 (`noteVersion`): from
    /// its connection's handshake, or from its response.
    multiplex_noted: bool = false,
    /// Added to curl waiting for a connection that carries it as one more
    /// HTTP/2 stream (CURLOPT_PIPEWAIT), its destination known to speak
    /// HTTP/2 - since `added_at_ns`. Its wait ends `Keeping.session_wait_ns` later
    /// (`NetworkThread.endThrottles`).
    waits_for_session: bool = false,
    added_at_ns: u64 = 0,
    /// Its wait for a session ended (`NetworkThread.endThrottles`): added
    /// again, it connects when no connection can take it.
    throttle_over: bool = false,
    /// The first of its destination's waiters when their throttle ended:
    /// curl keeps it on the connection it is making, which the others
    /// waited on (`NetworkThread.endThrottles`, `joinSession`).
    makes_connection: bool = false,
    /// The receiving state last applied to the handle.
    receiving: bool = true,
    ended: ?c_uint = null,
    /// Held until then: CDP's emulated latency (Network.emulateNetworkConditions).
    start_at_ns: u64 = 0,
    /// Waiting for one of its destination's connection slots. Set by the
    /// agent before the hand-over, cleared by the thread when it starts: an
    /// atomic, so the agent can count its waiters (`NetworkScheduler.
    /// waitingForSlot`).
    slot_waiting: std.atomic.Value(bool) = .init(false),
    slot_wait_since_ns: u64 = 0,
    /// Which of its destination's limits it is held to - a top-level
    /// navigation's (NetworkRequest.urgent_start) may take a spare
    /// connection past the six and waits ahead of the others (GH #523) -
    /// and its urgency, which orders the others (GH #561).
    slot_ask: network_context.SlotAsk = .normal,
    /// An early connection that a request waits for.
    awaited: bool = false,
    /// It waits for the early connection to its destination, until `start_at_ns` at the latest (`NetworkThread.awaitEarly`).
    awaits_early: bool = false,
    /// Its request has left (`NetworkThread.noteSent`): the thread's word,
    /// which its agent reads.
    sent: std.atomic.Value(bool) = .init(false),
    /// Its agent wants to know (`NetworkScheduler.requestHasLeft`).
    asked_sent: std.atomic.Value(bool) = .init(false),
    network: ?*NetworkContext = null,
    destination_buf: [network_context.max_group_key]u8 = undefined,
    destination_len: usize = 0,

    // -- The agent's alone ---------------------------------------------------
    /// The agent's record of it (NetworkScheduler.Job); null once cancelled.
    job: ?*anyopaque = null,
    /// Buffers taken from `body`: `taken.items[taken_head]` is being handed
    /// on from `taken_off`; those before it are handed on, kept until
    /// `recycle`. Here, not on the job, so that a piece handed to a callback
    /// that ends its job stays valid until the callback returns.
    taken: std.ArrayListUnmanaged(Bytes) = .empty,
    taken_head: usize = 0,
    taken_off: usize = 0,
    /// The encoded size when the agent last took the body.
    taken_encoded: u64 = 0,
    /// Bytes of the body that the agent has taken and the browser's process has
    /// not been told of (`NetworkChannel.taken`).
    owed: usize = 0,

    // -- Between two processes (channel.zig, relay.zig) ----------------------
    /// What the two call it: given by the page's process.
    id: u64 = 0,
    /// Under `mutex`, in the browser's process: the bytes of the body that the
    /// page's was sent and has not said that it took (`NetworkRelay`).
    under_way: usize = 0,
    /// And what else that process has of it. OWNED.
    relayed: ?*Relayed = null,

    /// A body buffer: the transfer's `response_body` (curl_backend), with the
    /// thread's allocator.
    pub const Bytes = std.ArrayList(u8);

    pub const End = struct {
        result: union(enum) {
            stream: NetworkError!void,
            complete: NetworkError!NetworkResponse,
        },
        /// When the thread saw it end (the monotonic clock, ns).
        at_ns: u64,
        /// How many times curl sent the request (`Transfer.requestsSent`):
        /// 2 when libcurl itself resent it; 0 for one never sent.
        requests_sent: u32 = 0,
        /// `StreamClient.Ended`'s.
        by_proxy: bool = false,
        framing: u64 = 0,
    };

    /// One for `request`, whose news goes to `port`.
    pub fn create(allocator: Allocator, far: FarEnd, port: *Port, request: *const NetworkRequest, streamed: bool) NetworkError!*Exchange {
        const self = allocator.create(Exchange) catch return NetworkError.OutOfMemory;
        self.* = .{
            .allocator = allocator,
            .far = far,
            .port = port.retain(),
            .streamed = streamed,
            .navigation = request.navigation,
            .transfer = null,
        };
        return self;
    }

    /// One for `transfer`, which `thread` is to drive (`handOver`). It is the
    /// exchange's from here on, and gone when there is no memory for one.
    pub fn of(thread: *NetworkThread, transfer: *Transfer, port: *Port, request: *const NetworkRequest, route: *const Route, streamed: bool) NetworkError!*Exchange {
        const self = create(thread.allocator, .{ .thread = thread }, port, request, streamed) catch |err| {
            transfer.destroy();
            return err;
        };
        self.transfer = transfer;
        self.slot_ask = .{
            .class = if (request.urgent_start) .urgent else .normal,
            // Its internal priority (Fetch "fetch" step 15), as on the
            // HTTP/2 wire: its place among its destination's waiters.
            .urgency = if (request.priority) |p| p.urgency else network_context.default_urgency,
        };
        // HTTP/1.x connections to one destination under one connection key
        // are limited per Browser (network_context.max_connections_per_host,
        // connectionGroupOf): the context counts them, across its agents.
        if (route.network) |context| {
            if (network_context.connectionGroupOf(&self.destination_buf, request.url, request.connection_key)) |found| {
                self.network = context;
                self.destination_len = found.len;
            }
        }
        // Emulated network latency (CDP Network.emulateNetworkConditions*):
        // the thread holds the transfer until `start_at_ns`.
        if (request.emulated_latency_ms > 0) self.start_at_ns = nowNs() + @as(u64, request.emulated_latency_ms) * std.time.ns_per_ms;
        return self;
    }

    /// To its thread, which has it from here on, with a reference of its own.
    pub fn handOver(self: *Exchange) Allocator.Error!void {
        const now = nowNs();
        // Every slot of its destination is taken (network_context.
        // ConnectionSlots: a freed slot is handed to the oldest waiter at
        // once, so a transfer started later never finds it free): it waits,
        // in order, for the thread to start it. Fetch "obtain a connection"
        // has not begun, so none of its connection timing has either (step
        // 4.1 sets the domain lookup start time when the lookup starts).
        // Asked here, before the thread has it, so that the transfer's place
        // among its destination's waiters is its start's.
        const has_slot = self.takeSlot();
        if (!has_slot) {
            self.slot_wait_since_ns = now;
            self.slot_waiting.store(true, .release);
        }
        if (traced) log.debug("{d} queued {x} slot={s} {s} {s}", .{ now / std.time.ns_per_ms, @intFromPtr(self), if (has_slot) "yes" else "waits", self.destination(), traceUrl(self) });
        self.far.thread.submit(self.retain()) catch |err| {
            self.releaseSlot();
            // (To one that waits, perhaps, of which the thread is to hear.)
            self.far.thread.poke();
            self.release();
            return err;
        };
    }

    pub fn retain(self: *Exchange) *Exchange {
        _ = self.refs.fetchAdd(1, .monotonic);
        return self;
    }

    pub fn release(self: *Exchange) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        self.destroy();
    }

    fn destroy(self: *Exchange) void {
        // The thread destroyed the transfer when it ended or was dropped;
        // one never handed over is destroyed here.
        if (self.transfer) |t| t.destroy();
        if (self.relayed) |its| its.destroy();
        if (self.head) |*h| h.deinit();
        for ([_]*std.ArrayListUnmanaged(Bytes){ &self.body, &self.spare, &self.taken }) |list| {
            for (list.items) |*b| b.deinit(self.allocator);
            list.deinit(self.allocator);
        }
        if (self.end) |*e| switch (e.result) {
            .complete => |*r| if (r.*) |*response| response.deinit() else |_| {},
            .stream => {},
        };
        if (self.early != .no) _ = self.port.earlyOf(self.early).fetchSub(1, .monotonic);
        self.port.release();
        self.allocator.destroy(self);
    }

    /// The agent, or who takes the body in its place (relay.zig `Taker`): `buffer`, which holds a piece of the body, for a reader that gives it back.
    pub fn lend(self: *Exchange, buffer: *Bytes) Lent {
        const lent: Lent = .{ .bytes = buffer.items, .lender = self.retain(), .capacity = buffer.capacity, .takeBack = takeBack };
        buffer.* = .empty;
        return lent;
    }

    /// It is filled again, by this response alone, as those of `recycle`. Any thread.
    fn takeBack(lent: Lent) void {
        const self: *Exchange = @ptrCast(@alignCast(lent.lender));
        defer self.release();
        var buffer: Bytes = .fromOwnedSlice(@constCast(lent.bytes.ptr[0..lent.capacity]));
        lock(&self.mutex);
        const kept = self.spare_capacity + buffer.capacity <= max_buffered and if (self.spare.append(self.allocator, emptied(buffer))) |_| true else |_| false;
        if (kept) self.spare_capacity += buffer.capacity;
        unlock(&self.mutex);
        if (!kept) buffer.deinit(self.allocator);
    }

    /// `buffer` with nothing in it. What it had stays in the memory until it is filled again: `clearRetainingCapacity` would write a pattern over all of it.
    fn emptied(buffer: Bytes) Bytes {
        var empty = buffer;
        empty.items.len = 0;
        return empty;
    }

    /// The agent: give the buffers it has handed on back to the thread, to
    /// be filled again (`spare`), and keep the rest. Only where no callback
    /// handed a piece of them can still be running (NetworkScheduler.pump).
    pub fn recycle(self: *Exchange) void {
        const done = self.taken_head;
        if (done == 0) return;
        const delivered = self.taken.items[0..done];
        var kept: usize = 0;
        lock(&self.mutex);
        for (delivered) |*b| {
            if (self.spare_capacity + b.capacity > max_buffered) break;
            // They are filled again at once, by this response alone. (One that was lent is here no more.)
            if (b.capacity != 0) self.spare.append(self.allocator, emptied(b.*)) catch break;
            self.spare_capacity += b.capacity;
            b.* = .empty;
            kept += 1;
        }
        unlock(&self.mutex);
        for (delivered[kept..]) |*b| b.deinit(self.allocator);
        const rest = self.taken.items.len - done;
        std.mem.copyForwards(Bytes, self.taken.items[0..rest], self.taken.items[done..]);
        self.taken.shrinkRetainingCapacity(rest);
        self.taken_head = 0;
    }

    fn destination(self: *const Exchange) []const u8 {
        return self.destination_buf[0..self.destination_len];
    }

    /// Curl has something for it: its thread publishes that in this turn.
    pub fn touched(self: *Exchange) void {
        if (self.has_news or self.number == 0) return;
        self.has_news = true;
        self.far.thread.news.append(&self.in_news);
    }

    fn startedBefore(comptime field: []const u8) fn (*WalkedList.Node, *WalkedList.Node) bool {
        return struct {
            fn isBefore(a: *WalkedList.Node, b: *WalkedList.Node) bool {
                return @as(*Exchange, @fieldParentPtr(field, a)).number < @as(*Exchange, @fieldParentPtr(field, b)).number;
            }
        }.isBefore;
    }

    fn ofPlace(place: *Place) *Exchange {
        return @fieldParentPtr("place", place);
    }

    /// One of its destination's slots, if one is free or it needs none. Out
    /// of memory it goes ahead: a slot not recorded is a connection too
    /// many, never a transfer that cannot start.
    pub fn takeSlot(self: *Exchange) bool {
        const context = self.network orelse return true;
        return context.tryTakeConnectionSlot(self.destination(), self, self.slot_ask) catch true;
    }

    pub fn releaseSlot(self: *Exchange) void {
        if (self.network) |context| context.releaseConnectionSlot(self);
    }

    /// The transfer's connection speaks `version`: an HTTP/2 destination
    /// shares one connection among all its requests, so they take no slots
    /// from now on, and its waiters start (Chromium's HttpStreamFactory hands
    /// an existing SPDY session's streams out without a socket). Known as the
    /// request goes out on a connection whose handshake chose h2
    /// (`NetworkThread.publish`), and again from the response's head.
    fn noteVersion(self: *Exchange, version: backend.HttpVersion) void {
        if (version != .http_2 or self.multiplex_noted) return;
        self.multiplex_noted = true;
        const context = self.network orelse return;
        if (traced) log.debug("{d} multiplexes {x} {s}", .{ traceMs(), @intFromPtr(self), self.destination() });
        context.noteMultiplexed(self.destination()) catch {};
    }
};

/// The thread and its multi handle.
pub const NetworkThread = struct {
    allocator: Allocator,
    multi: Multi,
    options: Options,
    thread: platform.Thread,
    /// Guards `incoming` and `stopping`.
    mutex: std.Io.Mutex = .init,
    /// Handed over, not yet taken by the thread (each with the reference
    /// the thread keeps).
    incoming: std.ArrayListUnmanaged(*Exchange) = .empty,
    stopping: bool = false,
    /// The thread's: every transfer it drives, until it ends or is dropped, in no order. No turn
    /// goes through them: what one looks at is in the lists below (GitHub #2073).
    driving: std.ArrayListUnmanaged(*Exchange) = .empty,
    /// The last number that a transfer was given.
    last: u64 = 0,
    /// Under `mutex`: those whose agents have asked something, each with a reference.
    poked: WalkedList = .{},
    /// To be started, cancelled, or to have their reading set (`attend`).
    looks_at: WalkedList = .{},
    /// Curl has something for each (`publishAll`).
    news: WalkedList = .{},
    /// By the time that each is waiting for, the soonest first: to start (`Exchange.start_at_ns`);
    /// for a session (`endThrottles`).
    starts: WalkedList = .{},
    throttles: WalkedList = .{},
    /// Those with a TLS handshake under way, as many as there are connections being made.
    handshakes: WalkedList = .{},
    /// What a page's process that has gone kept alive (`Relayed.give_up_at_ns`), the soonest first.
    giving_up: WalkedList = .{},
    destinations: Destinations,
    /// Which connection of each destination first carried an HTTP/2
    /// request in the current turn (`SessionRace`; reset at each
    /// turn): a request of the same race on another new connection is held
    /// back to join it.
    session_race: SessionRace,
    /// Handed over, not yet taken; and the thread's: what else it looks after
    /// (`Attendant`).
    incoming_attendants: std.ArrayListUnmanaged(Attendant) = .empty,
    attendants: std.ArrayListUnmanaged(Attendant) = .empty,
    waits: Waits,
    /// The thread's (`atTurnEnd`).
    turn_ends: std.ArrayListUnmanaged(TurnEnd) = .empty,
    /// An agent asked whether a request has left (NetworkScheduler.
    /// requestHasLeft): each turn looks until it has.
    tells_sent: std.atomic.Value(bool) = .init(false),
    /// Who waits in `sendKept`: the word that is 1 once they all have left. BORROWED, under `mutex`.
    kept_have_left: std.atomic.Value(?*std.atomic.Value(u32)) = .init(null),
    /// The thread's loop turns: a test's probe that an idle thread does not
    /// spin (ruling netthread1-1 (b)).
    turns: std.atomic.Value(u64) = .init(0),
    /// Unit tests only: how many transfers its turns looked at (GitHub #2073).
    looks: std.atomic.Value(u64) = .init(0),
    /// Debug builds: the turns, for `missesNone`.
    checked: if (builtin.mode == .debug) u32 else u0 = 0,

    fn look(self: *NetworkThread) void {
        if (builtin.is_test) _ = self.looks.fetchAdd(1, .monotonic);
    }

    /// How long the thread waits when nothing it drives has a timer: curl
    /// wakes it for its sockets and timers, and a hand-over or a request of
    /// an agent's wakes it (`wakeup`). An idle thread sleeps this long.
    const idle_wait_ms: c_int = std.math.maxInt(c_int);
    /// The shortest wait for a TLS handshake's cap (`waitMs`): its deadline
    /// is checked in the perform that follows the wait, so one already past
    /// waits this long rather than none.
    const handshake_check_floor_ns: u64 = 10 * std.time.ns_per_ms;

    pub const Options = struct {
        /// How many connections a pool of the thread's transfers keeps.
        kept_connections: usize = (network_context.Keeping{}).connections,
        early_wait_ns: u64 = (network_context.Keeping{}).early_wait_ns,
        session_wait_ns: u64 = (network_context.Keeping{}).session_wait_ns,
        tidier: ?Tidier = null,
        /// Whose transfers it drives: its slots are theirs. Null: none has a limit.
        slots: ?*NetworkContext = null,
    };

    /// What closes the connections that a Browser has kept for long enough
    /// (NetworkContext.tidy), on this thread, which sleeps until then.
    pub const Tidier = struct {
        context: *anyopaque,
        /// When it is to look next (the platform's monotonic clock, ns);
        /// `never`: when a transfer has ended again.
        due_ns: *const std.atomic.Value(u64),
        tidy: *const fn (context: *anyopaque, now_ns: u64) void,

        pub const never: u64 = std.math.maxInt(u64);
    };

    /// Something of the network's that is no transfer of curl's: a WebSocket of a
    /// page's process (sockets.zig). The thread asks it at every turn.
    pub const Attendant = struct {
        context: *anyopaque,
        /// Do what can be done now, and add what it waits for to `waits`. When it wants
        /// to be asked again whatever comes (the monotonic clock, ns; `never`: not by
        /// the time), or null: it is over.
        turn: *const fn (context: *anyopaque, now: u64, waits: *Waits) ?u64,
        /// The thread's last call, once it is over or the thread ends.
        gone: *const fn (context: *anyopaque) void,

        pub const never: u64 = std.math.maxInt(u64);
    };

    /// The sockets of the attendants that the thread sleeps on, with curl's own.
    pub const Waits = struct {
        allocator: Allocator,
        list: std.ArrayListUnmanaged(kit_curl.multi.WaitFd) = .empty,

        /// False: no memory for it.
        pub fn add(self: *Waits, waits: []const platform.WebSocketWait) bool {
            self.list.ensureUnusedCapacity(self.allocator, waits.len) catch return false;
            for (waits) |wait| self.list.appendAssumeCapacity(.of(wait.handle, wait.reads, wait.writes));
            return true;
        }
    };

    /// What is done once the thread has gone through all that came: what it told a page's process
    /// goes there then, in one (`NetworkRelay`).
    pub const TurnEnd = struct {
        context: *anyopaque,
        run: *const fn (context: *anyopaque) void,
    };

    /// `end` runs, once, before the thread sleeps. Called by who hears its news (`Port.Taker`,
    /// `Attendant`), on this thread alone. False: no memory, and it does not.
    pub fn atTurnEnd(self: *NetworkThread, end: TurnEnd) bool {
        self.turn_ends.append(self.allocator, end) catch return false;
        return true;
    }

    fn endTurn(self: *NetworkThread) void {
        for (self.turn_ends.items) |end| end.run(end.context);
        self.turn_ends.clearRetainingCapacity();
    }

    /// `attendant` is this thread's from here on. Any thread.
    pub fn attendTo(self: *NetworkThread, attendant: Attendant) Allocator.Error!void {
        lock(&self.mutex);
        self.incoming_attendants.append(self.allocator, attendant) catch |err| {
            unlock(&self.mutex);
            return err;
        };
        unlock(&self.mutex);
        self.multi.wakeup();
    }

    /// Ask every attendant. When the first of them wants to be asked again.
    fn askAttendants(self: *NetworkThread) u64 {
        var soonest = Attendant.never;
        self.waits.list.clearRetainingCapacity();
        var i: usize = 0;
        while (i < self.attendants.items.len) {
            const attendant = self.attendants.items[i];
            const again = attendant.turn(attendant.context, nowNs(), &self.waits) orelse {
                _ = self.attendants.swapRemove(i);
                attendant.gone(attendant.context);
                continue;
            };
            soonest = @min(soonest, again);
            i += 1;
        }
        return soonest;
    }

    /// The thread's stack (2 MiB of address space; pages only as touched):
    /// curl's state machines and BoringSSL's handshakes (with kit/curl's
    /// verifier, Chrome's path builder) run on it.
    const stack_size: usize = 2 * 1024 * 1024;

    /// Start a network thread whose exchanges are made with `allocator`,
    /// which must be safe to call from any thread. curl's global state must
    /// be initialized first.
    pub fn create(allocator: Allocator, options: Options) (Allocator.Error || error{ThreadFailed})!*NetworkThread {
        const self = try allocator.create(NetworkThread);
        errdefer allocator.destroy(self);
        const multi = Multi.create(options.kept_connections) orelse return error.OutOfMemory;
        errdefer multi.destroy();
        self.* = .{ .allocator = allocator, .multi = multi, .options = options, .thread = undefined, .session_race = .{ .allocator = allocator }, .waits = .{ .allocator = allocator }, .destinations = .{ .allocator = allocator } };
        self.thread = platform.spawnThread(.{ .name = .from("crane-network"), .stack_size = stack_size, .qos = .user_initiated }, threadMain, self) catch return error.ThreadFailed;
        return self;
    }

    /// The end: the thread drops what it still drives (with no news) and
    /// its multi handle, and is joined.
    pub fn destroy(self: *NetworkThread) void {
        lock(&self.mutex);
        self.stopping = true;
        unlock(&self.mutex);
        self.multi.wakeup();
        platform.joinThread(self.thread);
        // Never taken: handed over as the thread stopped.
        for (self.incoming.items) |ex| self.drop(ex);
        self.incoming.deinit(self.allocator);
        while (self.poked.popFirst()) |node| @as(*Exchange, @fieldParentPtr("in_poked", node)).release();
        self.driving.deinit(self.allocator);
        self.destinations.deinit();
        for ([_]*std.ArrayListUnmanaged(Attendant){ &self.incoming_attendants, &self.attendants }) |list| {
            for (list.items) |attendant| attendant.gone(attendant.context);
            list.deinit(self.allocator);
        }
        self.waits.list.deinit(self.allocator);
        self.turn_ends.deinit(self.allocator);
        self.session_race.deinit();
        self.multi.destroy();
        self.allocator.destroy(self);
    }

    /// Hand `ex` (made with this thread's allocator; its transfer configured)
    /// to the thread, which takes the reference it is handed with. Any
    /// thread.
    pub fn submit(self: *NetworkThread, ex: *Exchange) Allocator.Error!void {
        lock(&self.mutex);
        self.incoming.append(self.allocator, ex) catch |err| {
            unlock(&self.mutex);
            return err;
        };
        unlock(&self.mutex);
        self.multi.wakeup();
    }

    /// Wait until each request that goes on when its page's process has gone (`Relayed.keepalive`) has left, to its last byte, for at most
    /// `limit_ms`: the Profile that they belong to ends, and what is not with the system by then is lost. Nobody waits for an answer. Any
    /// other thread, one at a time.
    pub fn sendKept(self: *NetworkThread, limit_ms: u32) void {
        var have_left: std.atomic.Value(u32) = .init(0);
        self.waitFor(&have_left);
        self.multi.wakeup();
        const until = nowNs() + @as(u64, limit_ms) * std.time.ns_per_ms;
        while (have_left.load(.acquire) == 0) {
            const now = nowNs();
            if (now >= until) break;
            futexIo().futexWaitTimeout(u32, &have_left.raw, 0, .{ .duration = .{ .raw = .fromNanoseconds(until - now), .clock = .awake } }) catch {};
        }
        // Under the lock: the thread is done with the word.
        self.waitFor(null);
    }

    fn waitFor(self: *NetworkThread, word: ?*std.atomic.Value(u32)) void {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        self.kept_have_left.store(word, .release);
    }

    /// `sendKept` hears of it, if none is left. The thread's, after each turn.
    fn noteKept(self: *NetworkThread) void {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        const word = self.kept_have_left.load(.monotonic) orelse return;
        if (self.incoming.items.len != 0) return;
        for (self.driving.items) |ex| {
            const its = ex.relayed orelse continue;
            if (ex.ended != null) continue;
            // (A preflight, for whose answer a request waits: no other goes on when its page's process has gone.)
            if (its.preflight != null and its.give_up_at_ns.load(.acquire) != 0) return;
            if (!its.keepalive) continue;
            const transfer = ex.transfer orelse continue;
            if (!transfer.requestHasLeft()) return;
        }
        word.store(1, .release);
        futexIo().futexWake(u32, &word.raw, std.math.maxInt(u32));
    }

    /// Turn once more: what the thread looks after beside its transfers has something, or its
    /// time (`Tidier`) has changed. Any thread.
    pub fn poke(self: *NetworkThread) void {
        self.multi.wakeup();
    }

    /// Look at what the agent of `ex` asked (a cancel, a pause, a drained buffer) now. Any thread.
    pub fn pokeFor(self: *NetworkThread, ex: *Exchange) void {
        {
            lock(&self.mutex);
            defer unlock(&self.mutex);
            if (!ex.is_poked) {
                ex.is_poked = true;
                self.poked.append(&ex.in_poked);
                _ = ex.retain();
            }
        }
        self.multi.wakeup();
    }

    fn threadMain(context: ?*anyopaque) callconv(.c) void {
        const self: *NetworkThread = @ptrCast(@alignCast(context.?));
        self.run();
    }

    fn run(self: *NetworkThread) void {
        while (true) {
            _ = self.turns.fetchAdd(1, .monotonic);
            lock(&self.mutex);
            const stopping = self.stopping;
            var incoming = self.incoming;
            self.incoming = .empty;
            // (They stay marked until each is looked at: whoever asks again meanwhile is heard by that.)
            var poked = self.poked;
            self.poked = .{};
            if (self.incoming_attendants.items.len != 0) {
                @branchHint(.unlikely);
                // (Out of memory they wait for the next turn.)
                if (self.attendants.appendSlice(self.allocator, self.incoming_attendants.items)) |_| self.incoming_attendants.clearRetainingCapacity() else |_| {}
            }
            unlock(&self.mutex);
            while (poked.popFirst()) |node| {
                const ex: *Exchange = @fieldParentPtr("in_poked", node);
                lock(&self.mutex);
                ex.is_poked = false;
                unlock(&self.mutex);
                self.lookAt(ex);
                ex.release();
            }
            for (incoming.items) |ex| {
                self.driving.append(self.allocator, ex) catch {
                    // Out of memory: the transfer cannot be driven - its
                    // agent hears it fail.
                    self.failNow(ex, NetworkError.OutOfMemory);
                    continue;
                };
                self.last += 1;
                ex.number = self.last;
                ex.index = self.driving.items.len - 1;
                if (ex.transfer) |t| t.watchFor(ex);
                if (ex.network != null) self.destinations.join(&ex.place, ex.destination());
                self.lookAt(ex);
            }
            incoming.deinit(self.allocator);
            if (stopping) break;

            var again = true;
            while (again) {
                again = false;
                const now = nowNs();
                self.session_race.reset();
                if (self.endThrottles(now)) again = true;
                self.lookAtDue(now);
                self.lookAtHanded();
                self.attend(now);
                _ = self.multi.perform();
                self.noteEnded();
                self.publishAll();
                // A slot that came free this round went to a waiter: start it
                // in this same turn, not after the next wait, which nothing may end.
                self.lookAtHanded();
                if (self.looks_at.len != 0) again = true;
                self.endTurn();
            }
            if (self.tells_sent.load(.acquire)) self.noteSent();
            if (self.kept_have_left.load(.acquire) != null) {
                @branchHint(.unlikely);
                self.noteKept();
            }
            if (self.options.tidier) |tidier| {
                const now = nowNs();
                if (now >= tidier.due_ns.load(.acquire)) tidier.tidy(tidier.context, now);
            }
            self.missesNone();
            var wait = self.waitMs(nowNs());
            const has_attendants = self.attendants.items.len != 0;
            if (has_attendants) {
                @branchHint(.unlikely);
                const look_at = self.askAttendants();
                const ms = (look_at -| nowNs()) / std.time.ns_per_ms;
                wait = @min(wait, std.math.cast(c_int, ms) orelse idle_wait_ms);
            }
            self.endTurn();
            if (has_attendants) self.multi.pollWith(self.waits.list.items, wait) else self.multi.poll(wait);
        }
        self.endTurn();
        // The Browser's end: what is still driven is dropped, with no news.
        while (self.driving.items.len != 0) self.drop(self.driving.items[self.driving.items.len - 1]);
    }

    /// `ex` is attended to in this turn (`attend`): something of what that reads has changed. On this
    /// thread alone; its agent says so by `pokeFor`.
    pub fn lookAt(self: *NetworkThread, ex: *Exchange) void {
        if (ex.is_looked_at or ex.number == 0) return;
        ex.is_looked_at = true;
        self.looks_at.append(&ex.in_looks);
    }

    /// Those whose time has come.
    fn lookAtDue(self: *NetworkThread, now: u64) void {
        while (self.starts.first()) |node| {
            const ex = ofTimed(node);
            if (ex.start_at_ns > now) break;
            self.setTimed(ex, .no);
            self.lookAt(ex);
        }
        while (self.giving_up.first()) |node| {
            const its: *Relayed = @fieldParentPtr("in_giving_up", node);
            if (its.give_up_at_ns.load(.acquire) > now) break;
            const ex = its.given_up_of.?;
            self.stayOn(its);
            self.lookAt(ex);
        }
    }

    /// Those that ConnectionSlots has given a slot to, or needs none for any more.
    fn lookAtHanded(self: *NetworkThread) void {
        const context = self.options.slots orelse return;
        if (!context.tellHanded(self, lookAtHolder)) {
            @branchHint(.unlikely);
            for (self.driving.items) |ex| if (ex.slot_waiting.load(.acquire)) self.lookAt(ex);
        }
    }

    fn lookAtHolder(self: *NetworkThread, holder: *const anyopaque) void {
        // (One that is not driven yet hears so itself, as it is handed over.)
        self.lookAt(@ptrCast(@alignCast(@constCast(holder))));
    }

    fn ofTimed(node: *WalkedList.Node) *Exchange {
        return @fieldParentPtr("in_timed", node);
    }

    fn setTimed(self: *NetworkThread, ex: *Exchange, to: @FieldType(Exchange, "timed")) void {
        if (ex.timed == to) return;
        switch (ex.timed) {
            .no => {},
            .start => self.starts.remove(&ex.in_timed),
            .throttle => self.throttles.remove(&ex.in_timed),
            .handshake => self.handshakes.remove(&ex.in_timed),
        }
        ex.timed = to;
        switch (to) {
            .no => {},
            .start => {
                // (As a rule the last: a page's requests have one latency.)
                var before = self.starts.list.last;
                while (before) |node| : (before = node.prev) if (ofTimed(node).start_at_ns <= ex.start_at_ns) break;
                self.starts.insertBehind(before, &ex.in_timed);
            },
            // Each waits as long as the others.
            .throttle => self.throttles.append(&ex.in_timed),
            .handshake => self.handshakes.append(&ex.in_timed),
        }
    }

    /// `ex` is in none of the thread's lists any more.
    fn leave(self: *NetworkThread, ex: *Exchange) void {
        if (ex.number == 0) return;
        ex.number = 0;
        _ = self.driving.swapRemove(ex.index);
        if (ex.index < self.driving.items.len) self.driving.items[ex.index].index = ex.index;
        if (ex.is_looked_at) self.looks_at.remove(&ex.in_looks);
        ex.is_looked_at = false;
        if (ex.has_news) self.news.remove(&ex.in_news);
        ex.has_news = false;
        self.setTimed(ex, .no);
        if (ex.relayed) |its| self.stayOn(its);
        self.destinations.leave(&ex.place);
    }

    /// Drop `ex` from the thread: off the multi handle, its slot given back,
    /// its transfer destroyed, the thread's reference let go.
    fn drop(self: *NetworkThread, ex: *Exchange) void {
        self.leave(ex);
        if (ex.in_multi) if (ex.transfer) |t| self.multi.remove(t.handle);
        ex.in_multi = false;
        ex.releaseSlot();
        if (ex.transfer) |t| t.destroy();
        ex.transfer = null;
        ex.release();
    }

    /// End `ex` at once with `err` (it was never driven).
    fn failNow(self: *NetworkThread, ex: *Exchange, err: NetworkError) void {
        _ = self;
        ex.releaseSlot();
        if (ex.transfer) |t| t.destroy();
        ex.transfer = null;
        lock(&ex.mutex);
        if (!ex.cancelled) ex.end = .{ .result = if (ex.streamed) .{ .stream = err } else .{ .complete = err }, .at_ns = nowNs() };
        unlock(&ex.mutex);
        if (ex.early == .no) ex.port.post(ex);
        ex.release();
    }

    /// Cancelled ones go; each other one is given its slot, its start, its
    /// receiving state.
    fn attend(self: *NetworkThread, now: u64) void {
        // Those that begin in one turn begin in the order that they were handed over in.
        self.looks_at.sort(Exchange.startedBefore("in_looks"));
        while (self.looks_at.popFirst()) |node| {
            const ex: *Exchange = @fieldParentPtr("in_looks", node);
            ex.is_looked_at = false;
            self.look();
            lock(&ex.mutex);
            const give_up_at = if (ex.relayed) |its| its.give_up_at_ns.load(.acquire) else 0;
            const cancelled = ex.cancelled or (give_up_at != 0 and now >= give_up_at);
            const want_receiving = !(ex.reader_paused or ex.buffer_full);
            unlock(&ex.mutex);
            if (cancelled) {
                if (traced) log.debug("{d} dropped {x} in_curl={} waited_for_slot={}", .{ now / std.time.ns_per_ms, @intFromPtr(ex), ex.in_multi, ex.slot_waiting.load(.acquire) });
                self.drop(ex);
                continue;
            }
            if (give_up_at != 0) self.giveUpLater(ex);
            if (ex.ended != null) continue;
            // Waiting for a connection slot: it starts once it holds one -
            // handed to it, the oldest waiter, when another transfer of the
            // Browser gave one back (network_context.ConnectionSlots).
            if (ex.slot_waiting.load(.acquire)) {
                if (!ex.takeSlot()) continue;
                ex.slot_waiting.store(false, .release);
                if (traced) log.debug("{d} slot {x} after {d} ms", .{ now / std.time.ns_per_ms, @intFromPtr(ex), (now -| ex.slot_wait_since_ns) / std.time.ns_per_ms });
                // Its wait goes with its measurements (Transfer.queue_wait_ms):
                // Resource Timing shows it before domainLookupStart.
                if (ex.transfer) |t| {
                    const waited_ns = now -| ex.slot_wait_since_ns;
                    t.queue_wait_ms = @as(f64, @floatFromInt(waited_ns)) / std.time.ns_per_ms;
                    // Ten pictures of a host that takes no connection would hold their page for two limits, the first six for one and the rest for the next
                    // (270 s in Chrome 160, 110 to 120 s in Firefox 162, more than 330 s in Safari 27.3: GitHub #2190).
                    if (ex.place.destination) |destination| if (destination.ran_out) t.hasWaited(waited_ns / std.time.ns_per_ms);
                }
            }
            if (!ex.in_multi) {
                if (ex.start_at_ns > now) {
                    self.setTimed(ex, .start);
                    continue;
                }
                if (ex.early != .no and ex.place.destination != null and ex.place.destination.?.isConnectedTo()) {
                    ex.ended = kit_curl.multi.code_ok;
                    ex.touched();
                    continue;
                }
                if (self.awaitEarly(ex, now)) continue;
                const t = ex.transfer.?;
                // A destination known to speak HTTP/2: the transfer waits for
                // a connection that can carry it as one more stream - one
                // still being made, or one that frees a stream - rather than
                // open its own (kit_curl.multi.waitForMultiplexing). Chromium
                // lets one job connect to a server it believes speaks HTTP/2
                // and holds the others for that session
                // (HttpStreamFactory::Job::ShouldThrottleConnectForSpdy), and
                // queues streams past the session's limit
                // (SpdySession::pending_create_stream_queues_). Without it
                // curl opened a connection for every transfer added while the
                // destination's connection was full or another was still
                // connecting: 102 TLS connections for 300 images from one
                // host (lane netpend1). A destination not known yet keeps
                // opening up to six at once, as Chromium does for a server of
                // unknown support.
                ex.waits_for_session = false;
                ex.makes_connection = false;
                if (t.joinsSession()) t.rejoin();
                if (ex.throttle_over) {
                    // Its wait for a session ended (`endThrottles`).
                    kit_curl.multi.stopWaitingForMultiplexing(t.handle);
                } else if (ex.network) |context| {
                    if (context.multiplexes(ex.destination())) {
                        kit_curl.multi.waitForMultiplexing(t.handle);
                        ex.waits_for_session = true;
                    }
                }
                if (ex.network != null) t.raceFor(&self.session_race, ex.destination(), !ex.waits_for_session);
                t.beginsAnew();
                // (Before: curl may have something for it as it is added. A lookup makes no connection.)
                if (ex.early != .lookup) ex.place.move(if (ex.waits_for_session) .waiting else .connecting);
                if (ex.early == .connection and !ex.awaited) if (ex.place.destination) |destination| {
                    destination.early = &ex.place;
                };
                if (!self.multi.add(t.handle)) {
                    ex.place.move(.out);
                    ex.ended = kit_curl.multi.code_out_of_memory;
                    ex.touched();
                    continue;
                }
                ex.in_multi = true;
                ex.added_at_ns = now;
                self.setTimed(ex, if (ex.waits_for_session) .throttle else .no);
                ex.receiving = true;
                if (traced) log.debug("{d} added {x}", .{ now / std.time.ns_per_ms, @intFromPtr(ex) });
            }
            if (want_receiving != ex.receiving) {
                kit_curl.multi.setReceiving(ex.transfer.?.handle, want_receiving);
                ex.receiving = want_receiving;
            }
        }
    }

    /// Whether `ex`, a request, waits for the early connection to its site that is being made, which no other waits for: its own would come later. For
    /// `Keeping.early_wait_ns` at most - then it connects by itself. (Chromium's pool gives a connection that is being made ahead to the
    /// first request, which makes none: TransportClientSocketPool::Group::unassigned_job_count.) A site known to speak HTTP/2 needs nothing of it: curl keeps the
    /// request for the connection.
    fn awaitEarly(self: *NetworkThread, ex: *Exchange, now: u64) bool {
        if (ex.early != .no or ex.awaits_early) return false;
        const context = ex.network orelse return false;
        const destination = ex.place.destination orelse return false;
        const early = destination.early orelse return false;
        if (context.multiplexes(ex.destination())) return false;
        destination.early = null;
        destination.awaits_early = &ex.place;
        Exchange.ofPlace(early).awaited = true;
        ex.awaits_early = true;
        ex.start_at_ns = now + self.options.early_wait_ns;
        self.setTimed(ex, .start);
        return true;
    }

    /// The early connection `ex` is made, or cannot be: the request that waits for it goes on.
    fn earlyIsOver(self: *NetworkThread, ex: *const Exchange) void {
        if (!ex.awaited) return;
        const place = (ex.place.destination orelse return).awaits_early orelse return;
        const other = Exchange.ofPlace(place);
        other.start_at_ns = 0;
        self.setTimed(other, .no);
        self.lookAt(other);
    }

    /// Debug builds, the unit tests' and the bug-finding runner's: nothing is there for a transfer that the thread has no list for.
    /// Nothing else would find it: it would stay open for ever.
    fn missesNone(self: *NetworkThread) void {
        if (comptime builtin.mode != .debug) return;
        self.checked +%= 1;
        // (Of very many each turn would cost what the lists are there to save.)
        if (self.driving.items.len > 256 and self.checked % 64 != 0) return;
        invariant.assert(self.looks_at.len == 0 and self.news.len == 0, @src());
        for (self.driving.items, 0..) |ex, index| {
            invariant.assert(ex.index == index and ex.number != 0, @src());
            const t = ex.transfer.?;
            const what: []const u8 = if (ex.ended != null)
                "it has ended"
            else if (!ex.in_multi and !ex.slot_waiting.load(.acquire) and ex.timed != .start)
                "it does not start"
            else if (ex.streamed and !ex.head_published and t.headersComplete())
                "its head has come"
            else if (ex.streamed and ex.head_published and t.hasBody())
                "some of its body has come"
            else if (ex.in_multi and (ex.place.stand == .connecting or ex.place.stand == .waiting) and t.requestIsOut())
                "its request has gone out"
            else if (ex.in_multi and ex.timed == .no and (ex.place.stand == .connecting or ex.place.stand == .waiting) and t.tlsHandshakeDeadlineNs() != null)
                "its handshake has begun"
            else
                continue;
            log.err("a transfer would have been forgotten: {s} ({s})", .{ what, ex.destination() });
            invariant.fail(@src(), "a transfer is in no list of its thread's");
        }
    }

    /// Its page's process has gone, and it has until `Relayed.give_up_at_ns`.
    fn giveUpLater(self: *NetworkThread, ex: *Exchange) void {
        const its = ex.relayed.?;
        if (its.given_up_of != null) return;
        its.given_up_of = ex;
        const at = its.give_up_at_ns.load(.acquire);
        var before = self.giving_up.list.last;
        while (before) |node| : (before = node.prev) if (@as(*Relayed, @fieldParentPtr("in_giving_up", node)).give_up_at_ns.load(.acquire) <= at) break;
        self.giving_up.insertBehind(before, &its.in_giving_up);
    }

    fn stayOn(self: *NetworkThread, its: *Relayed) void {
        if (its.given_up_of == null) return;
        its.given_up_of = null;
        self.giving_up.remove(&its.in_giving_up);
    }

    /// Read what curl says ended. A connection that could not be made ends
    /// the transfer, as in every browser: Chromium returns
    /// ERR_CONNECTION_REFUSED from the connect (OnStreamFailed; HttpNetwork-
    /// Transaction::HandleIOError resends only on a reused socket that failed
    /// before any response, which libcurl does itself); Firefox's
    /// nsSocketTransport recovers only by trying the name's next address.
    /// (Crane retried it twice, 100 ms and 200 ms later, for `wpt serve`
    /// under load - 33b45908c, then 6f4faaef1 - a path no browser has.)
    fn noteEnded(self: *NetworkThread) void {
        while (self.multi.nextDone()) |done| {
            const ex: *Exchange = @ptrCast(@alignCast(kit_curl.options.ownerOf(done.easy) orelse continue));
            self.look();
            if (traced) log.debug("{d} curl ended {x} code={d}", .{ traceMs(), @intFromPtr(ex), done.result });
            self.multi.remove(done.easy);
            ex.in_multi = false;
            if (done.result == kit_curl.multi.code_timed_out and (ex.place.stand == .connecting or ex.place.stand == .waiting) and !ex.transfer.?.requestIsOut()) {
                if (ex.place.destination) |destination| destination.ran_out = true;
            }
            ex.place.move(.out);
            self.setTimed(ex, .no);
            // Held back by its pre-request callback to join its
            // destination's session (`SessionRace`): not an end -
            // `attend` adds it again, to wait for that connection.
            if (ex.transfer.?.joinsSession()) {
                self.lookAt(ex);
                continue;
            }
            ex.ended = done.result;
            ex.touched();
        }
    }

    /// Publish what each transfer received since the last turn - its head,
    /// its body, its end - and let go of those that ended.
    fn publishAll(self: *NetworkThread) void {
        // Their agents hear of them in the order that they were handed over in.
        self.news.sort(Exchange.startedBefore("in_news"));
        while (self.news.popFirst()) |node| {
            const ex: *Exchange = @fieldParentPtr("in_news", node);
            ex.has_news = false;
            self.look();
            self.noteStand(ex);
            const result = self.publish(ex);
            // Its destination speaks HTTP/2 from now on: its waiters start in
            // this same turn, and its transfers still connecting become
            // streams of this connection (`joinSession`).
            if (result.multiplexed) {
                self.joinSession(ex);
            }
            if (!result.over) {
                if (result.news) ex.port.post(ex);
                continue;
            }
            if (ex.early == .connection) self.earlyIsOver(ex);
            self.leave(ex);
            if (traced) log.debug("{d} over {x}", .{ traceMs(), @intFromPtr(ex) });
            // Its connection slot goes back before its agent hears the end,
            // as a browser's socket returns to its pool before the loader
            // completes: a transfer the agent starts on hearing it finds the
            // slot free.
            ex.releaseSlot();
            if (result.news) ex.port.post(ex);
            if (ex.transfer) |t| t.destroy();
            ex.transfer = null;
            ex.release();
        }
    }

    /// Curl had something for `ex`: whether its request has gone out by now, and by what.
    fn noteStand(self: *NetworkThread, ex: *Exchange) void {
        const t = ex.transfer orelse return;
        switch (ex.place.stand) {
            .out, .let_go => return,
            .connecting, .waiting => if (!t.requestIsOut()) {
                // (One that waits for a session is let go before any handshake is too long.)
                if (ex.timed != .throttle) self.setTimed(ex, if (t.tlsHandshakeDeadlineNs() == null) .no else .handshake);
                return;
            },
            .sent, .carried => {},
        }
        self.setTimed(ex, .no);
        ex.place.move(if (t.connectionSpeaksHttp2()) .carried else .sent);
    }

    /// Tell the agents which requests have left since the last turn. Only
    /// where one asked: an agent whose process ends (AgentFetches.sendKept).
    fn noteSent(self: *NetworkThread) void {
        // (Before it looks: whoever asks meanwhile is looked for in the next turn.)
        self.tells_sent.store(false, .release);
        for (self.driving.items) |ex| {
            self.look();
            if (!ex.asked_sent.load(.acquire) or ex.sent.load(.monotonic)) continue;
            const t = ex.transfer orelse continue;
            if (!t.requestHasLeft()) {
                self.tells_sent.store(true, .release);
                continue;
            }
            ex.sent.store(true, .release);
            ex.port.post(ex);
        }
    }

    /// The connection `winner`'s request went out on chose HTTP/2 in its
    /// handshake: every other transfer to its destination whose own
    /// connection is still being made - in curl, its request not sent - is
    /// taken off it, which closes that half-made connection, and the next
    /// `attend` adds it again to wait for a connection that carries it as
    /// one more stream (CURLOPT_PIPEWAIT, the destination now multiplexing).
    ///
    /// Chromium's design (BSD-3; reproduced, not copied): neither it nor
    /// Firefox holds the connections to a server whose HTTP/2 support is not
    /// known yet (net/http/http_stream_factory_job.cc
    /// HttpStreamFactory::Job::ShouldThrottleConnectForSpdy asks
    /// HttpServerProperties::GetSupportsSpdy; Gecko's
    /// ConnectionEntry::RestrictConnections needs mUsingSpdy), so a first
    /// contact starts up to six. When the first handshake chooses h2,
    /// SpdySessionPool::InsertSession posts UpdatePendingRequests
    /// (net/spdy/spdy_session_pool.cc), which hands the session to every
    /// request waiting for that host, and each one's
    /// HttpStreamFactory::Job::OnSpdySessionAvailable closes the connection
    /// it was making ("No need for the connection any more ...
    /// connection_->ResetAndCloseSocket()"). Measured with Chrome 157: six
    /// TCP connections, one TLS handshake, every request of a burst on one
    /// connection; Crane finished all six handshakes and spread the burst
    /// over six (lane net2, queue 221). A transfer already added waiting
    /// for a session is left (it will be one), and so is one whose request
    /// went out: it has its connection.
    fn joinSession(self: *NetworkThread, winner: *Exchange) void {
        const destination = winner.place.destination orelse return;
        var walk: WalkedList.Walk = undefined;
        destination.connecting.begin(&walk);
        while (walk.next()) |node| self.takeOffFor(winner, Exchange.ofPlace(Place.of(node)));
        walk.end();
        // A transfer waiting for a session is left - curl gives it the
        // first connection that can carry it - but the one making the
        // connection the others waited on (`makes_connection`), whose
        // own connection curl keeps it on: Chromium's blocking request
        // takes the session too (UpdatePendingRequests hands it to every
        // request of the key) and its ConnectJob goes. (It was the first of them.)
        if (destination.waiting.first()) |node| {
            const ex = Exchange.ofPlace(Place.of(node));
            if (ex.makes_connection) self.takeOffFor(winner, ex);
        }
    }

    fn takeOffFor(self: *NetworkThread, winner: *Exchange, ex: *Exchange) void {
        self.look();
        const t = ex.transfer orelse return;
        // (One that went out in this turn has a connection, whether the thread has heard of it yet.)
        if (ex == winner or !ex.in_multi or t.requestIsOut()) return;
        if (traced) log.debug("{d} joins the session {x}", .{ traceMs(), @intFromPtr(ex) });
        self.multi.remove(t.handle);
        ex.in_multi = false;
        ex.place.move(.out);
        self.setTimed(ex, .no);
        self.lookAt(ex);
    }

    /// Chromium holds a job for a server it believes speaks HTTP/2 at most
    /// kHTTP2ThrottleMs, 300 ms (net/http/http_stream_factory_job.h): then
    /// HttpStreamFactory::Job::ResumeInitConnection lets it connect too, and
    /// the socket pool keeps the host's connections within its six
    /// (ClientSocketPool's per-group limit). So here: a transfer that has
    /// waited `Keeping.session_wait_ns` for a session, with no request out and no
    /// connection of its destination yet carrying HTTP/2, is taken off curl
    /// to connect on its own (`throttle_over`) - as many as keep the
    /// destination within `max_connections_per_host` connections being
    /// made; the rest wait on, for whichever connection answers first, and
    /// `joinSession` then gathers what is still connecting. Without it every
    /// request to a known HTTP/2 host waited for one slow handshake.
    /// Whether any was taken off.
    fn endThrottles(self: *NetworkThread, now: u64) bool {
        var any = false;
        while (self.throttles.first()) |node| {
            const ex = ofTimed(node);
            if (now -| ex.added_at_ns < self.options.session_wait_ns) break;
            self.look();
            const t = ex.transfer.?;
            // From here on its handshake is what ends its wait, if there is one.
            self.setTimed(ex, if (t.tlsHandshakeDeadlineNs() == null) .no else .handshake);
            ex.throttle_over = true;
            const destination = ex.place.destination orelse continue;
            // The first of its destination's waiters is the one whose
            // connection the others wait on (curl gives a PIPEWAIT transfer
            // that finds no connection a new one; `attend` adds them in this
            // order): it keeps making it, as Chromium's blocking request
            // does (SpdySessionPool::RequestSession's
            // is_blocking_request_for_session).
            if (destination.isFirstToWait(&ex.place)) {
                ex.makes_connection = true;
                continue;
            }
            // Its destination's connections: one already carries HTTP/2 -
            // the transfer waits for a stream of it, as Chromium queues
            // streams past a session's limit (SpdySession::
            // pending_create_stream_queues_) - or count those being made: the
            // one that the waiters wait on, and those of transfers that make
            // their own, the ones that this pass has let go among them.
            if (destination.carried != 0 or 1 + destination.beingMade() >= network_context.max_connections_per_host) continue;
            if (traced) log.debug("{d} throttle over {x}", .{ now / std.time.ns_per_ms, @intFromPtr(ex) });
            self.multi.remove(t.handle);
            ex.in_multi = false;
            self.setTimed(ex, .no);
            ex.place.move(.let_go);
            self.lookAt(ex);
            any = true;
        }
        return any;
    }

    /// `ex`'s news, published (the caller posts it): whether there is any,
    /// and whether the transfer is over.
    fn publish(self: *NetworkThread, ex: *Exchange) struct { news: bool, over: bool, multiplexed: bool = false } {
        _ = self;
        const t = ex.transfer orelse return .{ .news = false, .over = false };
        var news = false;
        var over = false;
        // The request went out on a connection whose handshake chose h2: the
        // destination speaks HTTP/2 from this moment - before any response,
        // as Chromium's session exists from the handshake (HttpStreamFactory::
        // Job builds it from the socket, CreateAvailableSessionFromSocketHandle,
        // and SpdySessionPool::InsertSession hands it to every request waiting
        // for that host, UpdatePendingRequests). Its waiters start in this
        // same turn. From the response's head alone, six requests that had not
        // been answered - a long poll, a slow server - held the destination's
        // six slots and every other request to it waited for one of them to
        // end (lane netpend1, GitHub #119).
        var multiplexed = false;
        if (!ex.multiplex_noted and t.connectionSpeaksHttp2()) {
            ex.noteVersion(.http_2);
            multiplexed = ex.network != null;
        }
        // An early one has no news for anybody.
        if (ex.early != .no) return .{ .news = false, .over = ex.ended != null, .multiplexed = multiplexed };
        if (ex.streamed) {
            if (!ex.head_published and (t.headersComplete() or ex.ended != null)) {
                // A transfer that ended cleanly mid-header-block: the
                // connection's close ends the block. (One that failed - curl
                // refusing a header line with a NUL in it, say - is the
                // failure it is.)
                const closed_cleanly = if (ex.ended) |result| result == kit_curl.multi.code_ok else false;
                if (t.headersComplete() or (closed_cleanly and t.endHeadersAtClose())) {
                    ex.head_published = true;
                    if (traced) log.debug("{d} head {x}", .{ traceMs(), @intFromPtr(ex) });
                    const head = t.head();
                    if (head) |h| ex.noteVersion(h.http_version) else |_| {}
                    lock(&ex.mutex);
                    if (head) |h| {
                        if (ex.cancelled) {
                            var dropped = h;
                            dropped.deinit();
                        } else ex.head = h;
                    } else |err| {
                        if (!ex.cancelled) ex.end = .{ .result = .{ .stream = err }, .at_ns = nowNs(), .requests_sent = t.requestsSent(), .framing = t.framingBytes() };
                        over = true;
                    }
                    unlock(&ex.mutex);
                    news = true;
                }
            }
            if (!over and ex.head_published and t.hasBody()) {
                // Read under the lock: the agent clears it when it takes the
                // body.
                var full = false;
                lock(&ex.mutex);
                if (ex.cancelled) {
                    t.consumeBody();
                } else if (ex.body.ensureUnusedCapacity(ex.allocator, t.bodyBuffers())) |_| {
                    // The transfer's buffers move here whole, and the transfer
                    // goes on in those that the agent has handed on (or a new one).
                    const brought = t.takeBody(&ex.body, &ex.spare);
                    ex.spare_capacity = 0;
                    for (ex.spare.items) |b| ex.spare_capacity += b.capacity;
                    // A new one, for a body still arriving, starts at the size of
                    // what the last perform brought (at most a piece), so that a
                    // stream's seldom grows (each growth a copy) and a small
                    // body's costs a small block: a 64 KiB block for every small
                    // response read fetch.loopback-small's instructions 1.065
                    // (costpair-be6cf4db0-fetch) against 1.044 without one. A
                    // transfer that is over needs none.
                    if (ex.ended == null) t.makeRoom(std.math.ceilPowerOfTwo(usize, brought) catch NetworkScheduler.delivery_piece);
                    ex.body_len += brought;
                    ex.encoded = t.encodedBodyBytes();
                    if (ex.body_len >= max_buffered) ex.buffer_full = true;
                    full = ex.buffer_full;
                } else |_| {
                    t.consumeBody();
                    ex.end = .{ .result = .{ .stream = NetworkError.OutOfMemory }, .at_ns = nowNs() };
                    over = true;
                }
                unlock(&ex.mutex);
                news = true;
                // Past the bound: stop reading now, before the next perform.
                if (full and ex.receiving and ex.in_multi) {
                    kit_curl.multi.setReceiving(t.handle, false);
                    ex.receiving = false;
                }
            }
            if (!over) if (ex.ended) |result| {
                const outcome = t.outcome(result);
                lock(&ex.mutex);
                ex.encoded = t.encodedBodyBytes();
                if (!ex.cancelled) ex.end = .{ .result = .{ .stream = outcome }, .at_ns = nowNs(), .requests_sent = t.requestsSent(), .framing = t.framingBytes() };
                unlock(&ex.mutex);
                over = true;
                news = true;
            };
        } else if (ex.ended) |result| {
            const response = t.finish(result);
            if (response) |r| ex.noteVersion(r.http_version) else |_| {}
            lock(&ex.mutex);
            if (ex.cancelled) {
                if (response) |r| {
                    var dropped = r;
                    dropped.deinit();
                } else |_| {}
            } else ex.end = .{ .result = .{ .complete = response }, .at_ns = nowNs(), .requests_sent = t.requestsSent(), .framing = t.framingBytes() };
            unlock(&ex.mutex);
            over = true;
            news = true;
        }
        return .{ .news = news, .over = over, .multiplexed = multiplexed };
    }

    /// How long the next wait may last: until the next emulated latency
    /// comes due, a TLS handshake under way reaches its cap, or as long as
    /// curl's own sockets and timers say.
    fn waitMs(self: *NetworkThread, now: u64) c_int {
        var wait: u64 = std.math.maxInt(u64);
        if (self.options.tidier) |tidier| {
            const due = tidier.due_ns.load(.acquire);
            if (due != Tidier.never) wait = due -| now;
        }
        if (self.giving_up.first()) |node| wait = @min(wait, @as(*Relayed, @fieldParentPtr("in_giving_up", node)).give_up_at_ns.load(.acquire) -| now);
        // A wait for a session ends at its throttle (`endThrottles`).
        if (self.throttles.first()) |node| wait = @min(wait, (ofTimed(node).added_at_ns +| self.options.session_wait_ns) -| now);
        if (self.starts.first()) |node| wait = @min(wait, ofTimed(node).start_at_ns -| now);
        // A TLS handshake under way ends at its own cap (Chrome's
        // kSSLHandshakeTimeout: backend.tls_handshake_cap_ms), which
        // curl knows nothing of: its next timer is the connect cap,
        // minutes away. The progress callback ends the handshake in the
        // perform after this wait (Transfer.tlsHandshakeDeadlineNs) - a
        // wait of at least `handshake_check_floor_ns`, so that a
        // deadline already past is never a busy loop.
        var node = self.handshakes.first();
        while (node) |its| : (node = its.next) {
            self.look();
            const deadline = ofTimed(its).transfer.?.tlsHandshakeDeadlineNs() orelse continue;
            wait = @min(wait, @max(deadline -| now, handshake_check_floor_ns));
        }
        if (wait == std.math.maxInt(u64)) return idle_wait_ms;
        const ms = (wait + std.time.ns_per_ms - 1) / std.time.ns_per_ms;
        return @intCast(@min(ms, @as(u64, @intCast(idle_wait_ms))));
    }
};
