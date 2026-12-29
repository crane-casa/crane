//! The Runtime domain on a worker's session (GitHub #1258): the engine's
//! inspector of the worker's agent, as a page session's is of its Browser's
//! (domains/runtime.zig). Chrome's WorkerInspectorController gives each session
//! on a worker a V8InspectorSession of the worker's WorkerThreadDebugger
//! (third_party/blink/renderer/core/inspector/worker_inspector_controller.cc,
//! worker_thread_debugger.cc; Chromium 160.0.8195.19, BSD-3-Clause:
//! THIRD_PARTY_NOTICES.md).
//!
//! Chrome 160.0.8195.19 (wpt-results/lanes/evt657/clients/
//! worker-runtime-chrome.txt), the same for each kind of worker:
//! - one execution context, id 1, its `origin` the URL that the worker's
//!   script runs at and its `name` the worker's, with no auxData;
//! - Runtime.enable tells of it, and of what the worker logged and threw
//!   before; consoleAPICalled, exceptionThrown and bindingCalled follow on the
//!   worker's session alone;
//! - evaluate, callFunctionOn, getProperties, addBinding and the rest are the
//!   engine's, held to nothing that a page's are not.
//!
//! The inspector knows the worker's realm from its making, before its script is
//! compiled: V8 notes the context of a script as it compiles it, and only that
//! of one it has an id for (src/debug/debug.cc ProcessCompileEvent), so a client
//! that came later would find no script to stop in (GitHub #1234). Blink's
//! WorkerThreadDebugger hears of each worker's context as it is made too. It
//! stays until the worker ends, for what it logged is told to whoever comes
//! next. A command that comes before the worker has its realm waits for it.

const std = @import("std");
const engine = @import("engine");
const runtime = @import("runtime");
const protocol = @import("../protocol/root.zig");
const json_rpc = @import("../json_rpc.zig");
const page_runtime = @import("runtime.zig");
const WorkerRelay = @import("../worker_relay.zig").WorkerRelay;
const WorkerSession = @import("../worker_session.zig").WorkerSession;

const R = protocol.Runtime;
const log = std.log.scoped(.devtools);
const have_sessions = page_runtime.have_sessions;
const SessionHandle = if (have_sessions) ?*engine.InspectorSession else ?*anyopaque;

/// The one group of a worker's agent: its one realm.
const group = 1;

/// A session's, on the worker's thread.
pub const State = struct {
    /// The session's own inspector session, from its attach, or from the
    /// making of the worker's realm, to its detach.
    inspector: SessionHandle = null,
    /// Its commands that came before the worker had its realm, in order.
    /// OWNED.
    early: std.ArrayListUnmanaged([]u8) = .empty,
};

/// A worker's, on its thread (WorkerRelay.runtime).
pub const Worker = struct {
    /// Its realm (inspection.Relay `realmMade`), BORROWED until its end, with
    /// the worker's name and the URL its script runs at. The worker's host's.
    realm: ?runtime.Context = null,
    name: []const u8 = "",
    url: []const u8 = "",
    /// Its agent's inspector knows the realm, and has `client`.
    inspected: bool = false,
    client: engine.InspectorClient = .{},
};

/// This session is done waiting: the devtools thread counts it, and releases
/// the worker's hold when no waiting session is left (Server.doneWaiting).
/// Answered here, on the worker's thread, as Chrome's worker answers it (V8's
/// runIfWaitingForDebugger in the worker's inspector).
pub fn runIfWaitingForDebugger(session: *WorkerSession, _: R.runIfWaitingForDebugger.Params) !R.runIfWaitingForDebugger.Result {
    _ = session.relay.postEvent(.{ .run_if_waiting = .{ .relay = session.relay.retain(), .session_id = session.id.text } });
    return .{};
}

/// Every other Runtime method: the inspector's.
pub fn dispatchRaw(session: *WorkerSession, _: std.mem.Allocator, command: *const json_rpc.Command) bool {
    if (comptime !have_sessions) return false;
    if (!engine.inspectorCanDispatch(command.method)) return false;
    const state = &session.runtime;
    if (state.inspector) |inspector| {
        engine.inspectorDispatch(inspector, command.raw);
        return true;
    }
    // Not yet: the worker's script is on its way.
    if (session.relay.runtime.realm != null or session.relay.ended) return false;
    const copy = session.allocator.dupe(u8, command.raw) catch return false;
    state.early.append(session.allocator, copy) catch {
        session.allocator.free(copy);
        return false;
    };
    return true;
}

/// The Debugger domain of a worker, the engine's as its Runtime (GitHub #1234). A worker that stands at a breakpoint runs its sessions' messages
/// alone (WorkerRelay.standAtBreakpoint).
pub const Debugger = struct {
    pub const dispatchRaw = root.dispatchRaw;
    const root = @import("worker_runtime.zig");
};

/// (InspectorClient's, whose host is the worker's relay.)
fn standAtBreakpoint(host: ?*anyopaque, _: engine.InspectorGroup) void {
    const relay: *WorkerRelay = @ptrCast(@alignCast(host orelse return));
    relay.standAtBreakpoint();
}

fn leaveBreakpoint(host: ?*anyopaque) void {
    const relay: *WorkerRelay = @ptrCast(@alignCast(host orelse return));
    relay.leaveBreakpoint();
}

/// The worker's thread: `session` attached.
pub fn sessionStarted(session: *WorkerSession) void {
    if (comptime !have_sessions) return;
    const relay = session.relay;
    const realm = relay.runtime.realm orelse return;
    connect(realm, session);
}

/// The worker's thread: `session` detaches (WorkerSession `detachOnWorker`).
pub fn sessionEnded(session: *WorkerSession) void {
    const state = &session.runtime;
    if (comptime have_sessions) if (state.inspector) |inspector| engine.inspectorDisconnect(inspector);
    state.inspector = null;
    for (state.early.items) |raw| session.allocator.free(raw);
    state.early.clearAndFree(session.allocator);
}

/// The worker's thread: the worker has its realm. The sessions that are there
/// already have their inspector now, and their first commands their answers.
pub fn realmMade(relay: *WorkerRelay, realm: runtime.Context, name: []const u8, url: []const u8) void {
    relay.runtime.realm = realm;
    relay.runtime.name = name;
    relay.runtime.url = url;
    if (comptime !have_sessions) return;
    makeKnown(relay, realm);
    for (relay.sessions.items) |session| connect(realm, session);
}

/// The worker's thread, its sessions detached: its realm goes.
pub fn workerEnded(relay: *WorkerRelay) void {
    const state = &relay.runtime;
    const realm = state.realm orelse return;
    state.realm = null;
    if (comptime !have_sessions) return;
    if (!state.inspected) return;
    state.inspected = false;
    engine.inspectorContextDestroyed(realm);
    if (realm.agent) |agent| engine.installInspectorClient(agent, null);
}

/// The worker's inspector knows `realm`, and asks the relay what it asks its host.
fn makeKnown(relay: *WorkerRelay, realm: runtime.Context) void {
    const agent = realm.agent orelse return;
    relay.runtime.client = .{
        .host = relay,
        .runMessageLoopOnPause = standAtBreakpoint,
        .quitMessageLoopOnPause = leaveBreakpoint,
        .valueSubtype = @import("browser").inspector_values.valueSubtype,
        .interfaceSubtype = @import("browser").inspector_values.interfaceSubtype,
        .descriptionForValueSubtype = @import("browser").inspector_values.description,
    };
    engine.installInspectorClient(agent, &relay.runtime.client);
    relay.runtime.inspected = true;
    if (engine.inspectorContextCreated(&.{
        .realm = realm,
        .group = group,
        .name = relay.runtime.name,
        .origin = relay.runtime.url,
        .is_default = true,
    })) |_| {} else |err| log.warn("devtools: a worker's realm is unknown to its inspector: {}", .{err});
}

fn connect(realm: runtime.Context, session: *WorkerSession) void {
    const agent = realm.agent orelse return;
    if (session.runtime.inspector != null) return;
    session.runtime.inspector = engine.inspectorConnect(agent, group, .{ .context = session, .send = sendToClient }) catch |err| {
        log.warn("devtools: no inspector session for a worker's session: {}", .{err});
        return;
    };
    // Its first commands.
    var early = session.runtime.early;
    session.runtime.early = .empty;
    defer early.deinit(session.allocator);
    for (early.items) |raw| {
        defer session.allocator.free(raw);
        if (session.runtime.inspector) |inspector| engine.inspectorDispatch(inspector, raw);
    }
}

/// The engine's channel: a whole message of the session's, on the worker's
/// thread.
fn sendToClient(context: ?*anyopaque, message: []const u8) void {
    const session: *WorkerSession = @ptrCast(@alignCast(context orelse return));
    const with_id = json_rpc.appendSessionId(session.link.allocator, message, session.link.sessionId()) catch return;
    session.link.send(with_id);
}
