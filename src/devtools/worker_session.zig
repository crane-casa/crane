//! A session on a worker target: its half on the worker's thread (CDP worker
//! targets, GH #87; tmp/plans/cdp-workers-design.md as ruled).
//!
//! As a page session's half lives on its Browser's thread (page_session.zig),
//! a worker session's lives on its worker's: Chrome's worker targets have
//! their own DevToolsSession and agents, which run on the worker's thread
//! (third_party/blink/renderer/core/inspector/devtools_session.cc in the
//! worker's WorkerInspectorController). The devtools thread allocates a
//! WorkerSession and posts its attach, its commands and its detach through
//! the worker's inspector channel (worker_relay.zig), in that order; the
//! worker's loop runs them between its tasks, and alone while it waits for
//! the debugger. Target.* and Browser.* on a worker session are the devtools
//! thread's (server.zig), as on every session.
//!
//! References: the devtools thread's (its Session's, handed to the detach
//! task), the worker thread's while attached, and each task in flight. The
//! worker can end at any time: its relay's `ending` detaches every attached
//! session on the worker's thread, and a detach task posted later is
//! dropped by the closed channel, letting go of the devtools thread's
//! reference. The last release frees the session, on whichever thread: it
//! owns no engine object.

const std = @import("std");
const Allocator = std.mem.Allocator;
const runtime = @import("runtime");
const json_rpc = @import("json_rpc.zig");
const dispatch_mod = @import("dispatch.zig");
const ids = @import("ids.zig");
const outbound = @import("outbound.zig");
const protocol = @import("protocol/root.zig");
const WorkerRelay = @import("worker_relay.zig").WorkerRelay;
const worker_log = @import("domains/worker_log.zig");
const worker_network = @import("domains/worker_network.zig");
const worker_runtime = @import("domains/worker_runtime.zig");

const log = std.log.scoped(.devtools);

pub const WorkerSession = struct {
    /// Thread-safe (made on the devtools thread, freed on either).
    allocator: Allocator,
    refs: std.atomic.Value(u32) = .init(1),
    /// The session's id and its connection's FIFO. A reference.
    link: *outbound.SessionLink,
    /// The message a handler's `fail` set, for the dispatcher.
    failure: dispatch_mod.Failure = .{},
    /// The current command's arena, set by the dispatcher.
    arena: ?Allocator = null,
    /// Its worker's relay. A reference.
    relay: *WorkerRelay,
    /// What its half in a page's process is known by (GitHub #691; RemoteRenderer.attachWorker):
    /// this one is the browser's then, and never attached. 0: none.
    line: u64 = 0,
    id: ids.Token,
    /// Its place among the worker's sessions in the order they were attached (fetch_interception.Asked).
    place: u64,
    /// The worker's thread only: attached there (its attach task ran, its
    /// detach has not).
    attached: bool = false,
    /// The worker's thread only: the Network domain's state (and the
    /// session's Fetch patterns): domains/worker_network.zig.
    network: worker_network.State = .{},
    /// The worker's thread only: its session of the agent's inspector:
    /// domains/worker_runtime.zig.
    runtime: worker_runtime.State = .{},
    /// The worker's thread only: domains/worker_log.zig.
    log: worker_log.State = .{},

    /// Devtools thread: a session for the worker `relay` names, not yet
    /// attached; the caller's reference. `link` and `relay` are retained.
    pub fn allocate(allocator: Allocator, link: *outbound.SessionLink, relay: *WorkerRelay, id: ids.Token) Allocator.Error!*WorkerSession {
        const self = try allocator.create(WorkerSession);
        self.* = .{ .allocator = allocator, .link = link.retain(), .relay = relay.retain(), .id = id, .place = relay.door.browser_fetch.nextPlace() };
        return self;
    }

    pub fn retain(self: *WorkerSession) *WorkerSession {
        _ = self.refs.fetchAdd(1, .monotonic);
        return self;
    }

    /// The last reference frees the session: its link ends (an answer still
    /// in flight goes nowhere) and its relay is let go.
    pub fn release(self: *WorkerSession) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        std.debug.assert(!self.attached);
        self.link.end();
        self.link.release();
        const relay = self.relay;
        self.allocator.destroy(self);
        relay.release();
    }

    /// The worker's thread: attach.
    fn attach(self: *WorkerSession) void {
        const relay = self.relay;
        if (relay.ended) return;
        const before = relay.sessions.items.len;
        relay.sessions.append(relay.allocator, self.retain()) catch {
            log.warn("devtools: out of memory attaching a worker session", .{});
            self.release();
            return;
        };
        self.attached = true;
        relay.sessionsChanged(before);
        worker_runtime.sessionStarted(self);
        // A worker whose script was evaluated already tells a session at
        // its attach (result-chrome-3.txt: Target.attachToTarget on a
        // running worker).
        if (relay.script_loaded) self.scriptLoaded();
    }

    /// Send event `E` on this session, from the worker's thread.
    pub fn emit(self: *WorkerSession, comptime E: type, params: E.Params) void {
        const message = json_rpc.encodeEvent(self.link.allocator, E, params, self.link.sessionId()) catch return;
        self.link.send(message);
    }

    /// The worker's main script has been evaluated (Chrome's
    /// Inspector.workerScriptLoaded).
    pub fn scriptLoaded(self: *WorkerSession) void {
        self.emit(protocol.Inspector.workerScriptLoaded, .{});
    }

    /// The worker's thread: detach - what the session set goes with it
    /// (Chrome clears a detaching session's own state) - and let go of the
    /// worker thread's reference.
    fn detachOnWorker(self: *WorkerSession) void {
        if (!self.attached) return;
        const relay = self.relay;
        const before = relay.sessions.items.len;
        for (relay.sessions.items, 0..) |s, i| if (s == self) {
            _ = relay.sessions.swapRemove(i);
            break;
        };
        self.attached = false;
        inline for (@typeInfo(Handlers).@"struct".decl_names) |name| {
            const H = @field(Handlers, name);
            // hasdecl: `H` is a handler module of `Handlers` (below); one
            // that clears a session's state declares `pub fn sessionEnded`.
            if (comptime @hasDecl(H, "sessionEnded")) H.sessionEnded(self);
        }
        relay.sessionsChanged(before);
        self.release();
    }

    /// The worker's thread: one message from the client, parsed into an
    /// arena that lives for the call.
    fn handle(self: *WorkerSession, raw: []const u8) void {
        var room: [json_rpc.message_room]u8 = undefined;
        var first: std.heap.BufferFirstAllocator = .init(&room, self.allocator);
        var arena_state = std.heap.ArenaAllocator.init(first.allocator());
        defer arena_state.deinit();
        const parsed = json_rpc.parse(arena_state.allocator(), raw) catch {
            dispatch_mod.sendError(self.link, null, @backingInt(json_rpc.Code.internal_error), "Out of memory", null);
            return;
        };
        switch (parsed) {
            .failure => |f| dispatch_mod.sendError(self.link, f.id, @backingInt(f.code), f.message, null),
            .command => |command| dispatch_mod.dispatch(Handlers, self, arena_state.allocator(), &command),
        }
    }

    /// Fail the current command (dispatch.zig).
    pub fn fail(self: *WorkerSession, message: []const u8) error{Protocol} {
        return self.failure.set(.server_error, message);
    }

    pub fn failWithCode(self: *WorkerSession, code: dispatch_mod.Code, message: []const u8) error{Protocol} {
        return self.failure.set(code, message);
    }
};

/// The worker's thread, its relay ending (WorkerRelay `ending`): every
/// session still attached detaches.
pub fn detachAllOn(relay: *WorkerRelay) void {
    while (relay.sessions.items.len > 0) {
        relay.sessions.items[relay.sessions.items.len - 1].detachOnWorker();
    }
}

/// The domains a worker session answers on its worker's thread; any other
/// method is Chrome's "'<method>' wasn't found" (dispatch.zig).
pub const Handlers = struct {
    pub const Runtime = worker_runtime;
    pub const Debugger = worker_runtime.Debugger;
    pub const Network = worker_network;
    pub const Log = worker_log;
    pub const Emulation = worker_network.Emulation;
    // No Fetch: a shared or service worker's is the devtools thread's
    // (domains/fetch.zig WorkerHandlers), and a dedicated worker's session
    // has none - "'Fetch.x' wasn't found" here (ruling cdpworker1-9).
};

// ============================================================================
// Tasks the devtools thread posts to the worker (its inspector channel)
// ============================================================================

/// Attach `session` on its worker's thread. Carries a reference.
pub const AttachTask = struct {
    session: *WorkerSession,

    /// Whether it was posted (false: the worker is ending).
    pub fn post(session: *WorkerSession) bool {
        if (session.relay.remote) |remote| return remote.attachWorker(session);
        const task = session.allocator.create(AttachTask) catch return false;
        task.* = .{ .session = session.retain() };
        return session.relay.postToWorker(.{ .run = run, .drop = drop, .data = task, .source = .internal });
    }

    fn run(data: ?*anyopaque) void {
        const task: *AttachTask = @ptrCast(@alignCast(data.?));
        const session = task.session;
        session.allocator.destroy(task);
        session.attach();
        session.release();
    }

    fn drop(data: ?*anyopaque) void {
        const task: *AttachTask = @ptrCast(@alignCast(data.?));
        const session = task.session;
        session.allocator.destroy(task);
        session.release();
    }
};

/// One client message for `session`; `raw` is OWNED by the task, which
/// carries a session reference.
pub const MessageTask = struct {
    session: *WorkerSession,
    raw: []u8,

    /// Whether it was posted (false: the worker is ending - its detach
    /// follows, unanswered as Chrome drops what a closing agent was sent).
    /// `order`: `in_order`, or `beside_scripts` for one that does not wait for
    /// the worker's script (held_commands.goesBesideScripts).
    pub fn post(session: *WorkerSession, order: @import("renderer_messages.zig").ToPage.WorkerOrder, raw: []const u8) bool {
        if (session.relay.remote) |remote| return remote.workerMessage(session, order, raw);
        const task = session.allocator.create(MessageTask) catch return false;
        const copy = session.allocator.dupe(u8, raw) catch {
            session.allocator.destroy(task);
            return false;
        };
        task.* = .{ .session = session.retain(), .raw = copy };
        const its: runtime.CrossThreadTask = .{ .run = run, .drop = drop, .data = task, .source = .internal };
        return if (order == .beside_scripts) session.relay.postBesideScripts(its, isAttached) else session.relay.postToWorker(its);
    }

    /// The worker's thread: whether the session's attach was before it.
    fn isAttached(data: ?*anyopaque) bool {
        const task: *const MessageTask = @ptrCast(@alignCast(data.?));
        return task.session.attached;
    }

    fn run(data: ?*anyopaque) void {
        const task: *MessageTask = @ptrCast(@alignCast(data.?));
        if (task.session.attached) task.session.handle(task.raw);
        drop(data);
    }

    fn drop(data: ?*anyopaque) void {
        const task: *MessageTask = @ptrCast(@alignCast(data.?));
        const session = task.session;
        session.allocator.free(task.raw);
        session.allocator.destroy(task);
        session.release();
    }
};

/// Detach `session` on its worker's thread: the task takes the devtools
/// thread's reference. A worker that is ending detached it already.
pub const DetachTask = struct {
    session: *WorkerSession,

    pub fn post(session: *WorkerSession) void {
        if (session.relay.remote) |remote| return remote.detachWorker(session);
        const task = session.allocator.create(DetachTask) catch {
            // No memory for the task: the session stays attached until its
            // worker ends; the devtools thread's reference goes now.
            session.release();
            return;
        };
        task.* = .{ .session = session };
        _ = session.relay.postToWorker(.{ .run = run, .drop = drop, .data = task, .source = .internal });
    }

    fn run(data: ?*anyopaque) void {
        const task: *DetachTask = @ptrCast(@alignCast(data.?));
        const session = task.session;
        session.allocator.destroy(task);
        session.detachOnWorker();
        session.release();
    }

    fn drop(data: ?*anyopaque) void {
        const task: *DetachTask = @ptrCast(@alignCast(data.?));
        const session = task.session;
        session.allocator.destroy(task);
        session.release();
    }
};
