//! The Runtime domain on page sessions: the engine's inspector (user ruling
//! D3, 2026-11-21: V8's inspector for the JavaScript domains, "scoped
//! through our js engine protocol" - capability inspector_protocol; the
//! bridge is lane cdpw's). Chrome's architecture: Blink's DevToolsSession
//! hands every method V8InspectorSession::canDispatchMethod accepts to V8
//! (third_party/blink/renderer/core/inspector/devtools_session.cc) - here
//! `dispatchRaw` passes Runtime's to the session's inspector session, which
//! answers in CDP through `session.sendRaw`. Crane acts itself where it must
//! (lane cdph, P4; design 3.4):
//! - Runtime.runIfWaitingForDebugger releases the tab's start hold
//!   (`session.runIfWaitingForDebugger`, cdpt's throttle; Chrome:
//!   V8InspectorClient::runIfWaitingForDebugger reaches the same);
//! - Runtime.enable first makes every live realm of the tab known
//!   (contexts.registerTree), so V8's replay of executionContextCreated has
//!   them all - but for a first document's that wait: Crane tells of those,
//!   and a command that needs one has it made (told_contexts.zig);
//! - at each cross-document commit, the last session on the tab registers
//!   the new document's realms after every session's Page events
//!   (contexts.zig); each session's new-document scripts then run at the
//!   document-start hook (page.zig);
//! - a page that the back/forward cache keeps has an inspector group of its
//!   own, and the session goes on in the group of the page that is shown
//!   (`goOnIn`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const invariant = @import("invariant");
const engine = @import("engine");
const PageSession = @import("../page_session.zig").PageSession;
const protocol = @import("../protocol/root.zig");
const dispatch = @import("../dispatch.zig");
const json_rpc = @import("../json_rpc.zig");
const SessionLink = @import("../outbound.zig").SessionLink;
const frames = @import("../frames.zig");
const contexts = @import("../contexts.zig");
const R = protocol.Runtime;

const log = std.log.scoped(.devtools);

/// Whether the engine protocol has inspector sessions (lane cdpw's bridge).
pub const have_sessions = contexts.have_inspector and @hasDecl(engine, "inspectorConnect") and
    @hasDecl(engine, "inspectorDispatch") and @hasDecl(engine, "inspectorDisconnect");

const SessionHandle = if (have_sessions) ?*engine.InspectorSession else ?*anyopaque;

/// Per-session state of the domain.
pub const State = struct {
    /// The session's own inspector session (Blink: a V8InspectorSession per
    /// DevToolsSession), connected while the page session is attached.
    inspector: SessionHandle = null,
    /// The client has Runtime enabled: it hears of each context of its tab, of
    /// one that waits too (contexts.zig, `waits`).
    enabled: bool = false,
    /// It has Debugger enabled: it hears of each script.
    is_debugging: bool = false,
    /// The commands that the inspector has not answered: their script's
    /// promise is not settled yet.
    waiting: std.ArrayListUnmanaged(i64) = .empty,
    /// The command the inspector has now - the innermost one, for a pause of
    /// its script runs others.
    dispatching: ?*Dispatching = null,
    /// While the tab's page is left and its contexts are cleared: a command
    /// that the inspector answers now was waiting in it.
    leaving: bool = false,
    /// While the session goes over to a page that is shown again: the
    /// executionContextCreated messages of the page's frames, held until the
    /// client has heard of the frames (`tellContextsOf`). Null: nothing is
    /// held.
    held: ?std.ArrayListUnmanaged(HeldContext) = null,
    /// The inspector tells the client of the page's contexts now, one after the other.
    /// Behind the last of them, and before what the page has said to its console, it
    /// hears of those that wait (`tellRest`).
    telling: bool = false,
    /// The tab leaves a breakpoint for another document, and its script stops at none (`leaveBreakpoint`).
    passes_breakpoints: bool = false,
    /// Its client's own Debugger.setSkipAllPauses.
    skips_pauses: bool = false,
    /// The inspector has a command of the browser's own now (`tellInspector`).
    answers_browser: bool = false,

    const HeldContext = struct {
        frame: u64,
        /// OWNED (the session's allocator).
        message: []u8,
    };

    /// On the stack of `passToInspector`.
    const Dispatching = struct {
        outer: ?*Dispatching,
        /// Whether the command may change what the browser keeps of the session (`Kept`).
        changes: bool,
        answered: bool = false,
        /// The session ended meanwhile, and is freed: a detach is one of the
        /// messages that a pause runs.
        ended: bool = false,
    };
};

/// The tab stands at a breakpoint and is on its way to another document, which a client has asked for: its script goes on, and stops at none
/// that it comes to before the tab is there (`arrived`; GitHub #1266). In Chrome 160 the page's DevTools agent goes with it, and the
/// script goes on without one.
pub fn leaveBreakpoint(side: *@import("../browser_side.zig").BrowserSide, tab: u64) void {
    for (side.sessions.items) |session| if (session.tab == tab and !session.states.Runtime.passes_breakpoints) {
        session.states.Runtime.passes_breakpoints = true;
        tellInspector(session, "{\"id\":1,\"method\":\"Debugger.setSkipAllPauses\",\"params\":{\"skip\":true}}");
    };
    // One that has the domain enabled takes it; the others are refused.
    for (side.sessions.items) |session| if (session.tab == tab) tellInspector(session, "{\"id\":1,\"method\":\"Debugger.resume\"}");
}

/// The tab has come to the document that it was on its way to, or never will: breakpoints stop its page again.
pub fn arrived(side: *@import("../browser_side.zig").BrowserSide, tab: u64) void {
    for (side.sessions.items) |session| if (session.tab == tab and session.states.Runtime.passes_breakpoints) {
        session.states.Runtime.passes_breakpoints = false;
        if (!session.states.Runtime.skips_pauses) tellInspector(session, "{\"id\":1,\"method\":\"Debugger.setSkipAllPauses\",\"params\":{\"skip\":false}}");
    };
}

/// `raw`, a command of the browser's own: the client hears no answer.
fn tellInspector(session: *PageSession, raw: []const u8) void {
    if (comptime !have_sessions) return;
    const s = &session.states.Runtime;
    const inspector = s.inspector orelse return;
    s.answers_browser = true;
    defer s.answers_browser = false;
    engine.inspectorDispatch(inspector, raw);
}

pub fn sessionStarted(session: *PageSession) void {
    if (comptime have_sessions) return sessionStartedLive(session);
    return;
}

/// `sessionStarted` with the engine's inspector operations (lane cdpw's bridge):
/// analysed only when the engine protocol has them.
fn sessionStartedLive(session: *PageSession) void {
    // World realms made on demand are registered as they are made.
    contexts.watchWorlds(session);
    const browser = session.browser orelse return;
    const agent = browser.agent orelse return;
    const channel = channelOf(session);
    // A session that a page before this one had in the tab (GH #420): it takes up its
    // saved state - Runtime enabled again tells executionContextsCleared and
    // the tab's realms, made known to the inspector first as Runtime.enable
    // makes them.
    if (comptime @hasDecl(engine, "inspectorConnectWithState")) {
        var arena_state = std.heap.ArenaAllocator.init(session.allocator);
        defer arena_state.deinit();
        const kept: Kept = session.kept.get(.Runtime, arena_state.allocator()) orelse .{};
        if (kept.state.len > 0) {
            const top = frames.navigable(session, session.tab);
            if (top) |bc| contexts.registerTree(session, bc);
            if (kept.enabled) if (top) |bc| contexts.tellWaiting(session, bc);
            session.states.Runtime.telling = kept.enabled;
            session.states.Runtime.inspector = engine.inspectorConnectWithState(agent, contexts.groupOf(session), channel, kept.state) catch |err| blk: {
                log.warn("devtools: no inspector session for a page session that goes on: {}", .{err});
                break :blk null;
            };
            tellRest(session);
            session.states.Runtime.enabled = kept.enabled;
            session.states.Runtime.is_debugging = kept.is_debugging;
            return;
        }
    }
    session.states.Runtime.inspector = engine.inspectorConnect(agent, contexts.groupOf(session), channel) catch |err| blk: {
        log.warn("devtools: no inspector session for a page session: {}", .{err});
        break :blk null;
    };
}

fn channelOf(session: *PageSession) engine.InspectorChannel {
    return .{ .context = session, .send = sendToClient };
}

pub fn sessionEnded(session: *PageSession) void {
    if (comptime have_sessions) return sessionEndedLive(session);
    return;
}

/// `sessionEnded` with the engine's inspector operations (lane cdpw's bridge):
/// analysed only when the engine protocol has them.
fn sessionEndedLive(session: *PageSession) void {
    const s = &session.states.Runtime;
    if (s.inspector) |inspector| engine.inspectorDisconnect(inspector);
    s.inspector = null;
    var dispatching = s.dispatching;
    while (dispatching) |command| : (dispatching = command.outer) command.ended = true;
    s.dispatching = null;
    s.waiting.clearAndFree(session.allocator);
    if (s.held) |*held| {
        for (held.items) |context| session.allocator.free(context.message);
        held.deinit(session.allocator);
    }
    s.held = null;
}

/// The tab's page is left for good, and the inspector clears its contexts now
/// (`is_leaving`), or has. It answers the commands that waited in them
/// "Execution context was destroyed.", which Chrome's client hears of a frame
/// alone: for a page the browser answers first (`target_gone`).
pub fn leaving(session: *PageSession, is_leaving: bool) void {
    session.states.Runtime.leaving = is_leaving;
}

/// The answer to a command that a page has not given when it goes
/// (content/browser/devtools/devtools_session.cc AttachToAgent,
/// kTargetClosedMessage).
const target_gone = "Inspected target navigated or closed";

fn refuseWaiting(session: *PageSession, id: i64) void {
    dispatch.sendError(session.link, id, @backingInt(dispatch.Code.server_error), target_gone, null);
}

/// The session goes on in inspector group `group`, that of another page: the
/// page its tab showed is kept by the back/forward cache in its own group, or
/// one that was kept is shown again. A new inspector session takes up the
/// state of this one, as in Chrome, where the browser attaches a DevTools
/// session to the frame host that the tab shows now with the state it saved
/// (content/browser/devtools/devtools_session.cc AttachToAgent): what the
/// client enabled is enabled again, and Runtime tells executionContextsCleared,
/// the group's contexts and the messages its console has had.
///
/// The commands that waited for a promise of the page that is left are
/// answered now, in Chrome's words (the same function, for the commands of
/// TerminateOnCrossProcessNavigation): their page may be shown again, but
/// their session is gone.
pub fn goOnIn(session: *PageSession, group: u64) void {
    if (comptime have_sessions and @hasDecl(engine, "inspectorConnectWithState")) goOnInLive(session, group);
}

fn goOnInLive(session: *PageSession, group: u64) void {
    const s = &session.states.Runtime;
    const inspector = s.inspector orelse return;
    // A document commits from a task of its own, inside no command's script:
    // this session is the engine's to end.
    invariant.assert(s.dispatching == null, @src());
    const browser = session.browser orelse return;
    const agent = browser.agent orelse return;
    const state: ?[]u8 = engine.inspectorSessionState(inspector, session.allocator) catch null;
    defer if (state) |bytes| session.allocator.free(bytes);
    engine.inspectorDisconnect(inspector);
    s.inspector = null;
    for (s.waiting.items) |id| refuseWaiting(session, id);
    s.waiting.clearRetainingCapacity();
    const channel = channelOf(session);
    s.telling = s.enabled;
    s.inspector = (if (state) |bytes| engine.inspectorConnectWithState(agent, group, channel, bytes) else engine.inspectorConnect(agent, group, channel)) catch |err| blk: {
        log.warn("devtools: a page session has no inspector session after a navigation: {}", .{err});
        break :blk null;
    };
    tellRest(session);
}

/// What the inspector sends this session's client: a CDP response or event,
/// with the session's id added.
fn sendToClient(context: ?*anyopaque, message: []const u8) void {
    const session: *PageSession = @ptrCast(@alignCast(context orelse return));
    const s = &session.states.Runtime;
    if (s.telling and !tellsOfContexts(message)) tellRest(session);
    if (SessionLink.responseId(message)) |id| {
        if (s.answers_browser) return;
        if (std.mem.indexOfScalar(i64, s.waiting.items, id)) |i| {
            _ = s.waiting.swapRemove(i);
            if (s.leaving) return refuseWaiting(session, id);
        } else if (s.dispatching) |command| {
            command.answered = true;
            if (command.changes) session.changedByCommand(.Runtime);
        }
    } else if (s.held != null and holdContext(session, message)) return;
    session.sendRaw(message);
}

/// Whether `message` is one of those by which the inspector tells of a page's contexts.
fn tellsOfContexts(message: []const u8) bool {
    return std.mem.startsWith(u8, message, "{\"method\":\"Runtime.executionContext");
}

/// The inspector has told of the page's contexts: the client hears of those that wait.
fn tellRest(session: *PageSession) void {
    const s = &session.states.Runtime;
    if (!s.telling) return;
    s.telling = false;
    contexts.tellAll(session);
}

/// The session hears `message`, an event that Crane says in the inspector's place
/// (told_contexts.zig), as one of the inspector's.
pub fn hear(session: *PageSession, message: []const u8) void {
    sendToClient(session, message);
}

/// Hold `message` if it is a frame's executionContextCreated.
fn holdContext(session: *PageSession, message: []const u8) bool {
    if (!std.mem.startsWith(u8, message, "{\"method\":\"Runtime.executionContextCreated\"")) return false;
    // auxData is what contexts.zig gave the inspector: the last member.
    const key = "\"frameId\":\"";
    const start = (std.mem.lastIndexOf(u8, message, key) orelse return false) + key.len;
    const end = std.mem.indexOfScalarPos(u8, message, start, '"') orelse return false;
    const frame = session.navigableOf(message[start..end]) orelse return false;
    if (frame == session.tab) return false;
    const copy = session.allocator.dupe(u8, message) catch return false;
    session.states.Runtime.held.?.append(session.allocator, .{ .frame = frame, .message = copy }) catch {
        session.allocator.free(copy);
        return false;
    };
    return true;
}

/// The client has heard of frame `frame` of the page that is shown again: its
/// contexts.
pub fn tellContextsOf(session: *PageSession, frame: u64) void {
    const held = session.states.Runtime.held orelse return;
    for (held.items) |*context| {
        if (context.frame != frame or context.message.len == 0) continue;
        session.sendRaw(context.message);
        session.allocator.free(context.message);
        context.message = &.{};
    }
}

/// Nothing is held any more: the contexts of frames that the client was not
/// told of, if there are any, go out now.
pub fn endHold(session: *PageSession) void {
    const s = &session.states.Runtime;
    var held = s.held orelse return;
    s.held = null;
    defer held.deinit(session.allocator);
    for (held.items) |context| {
        if (context.message.len == 0) continue;
        session.sendRaw(context.message);
        session.allocator.free(context.message);
    }
}

/// Release the tab's start hold (Target.setAutoAttach
/// {waitForDebuggerOnStart}): its first navigation goes on.
pub fn runIfWaitingForDebugger(session: *PageSession, params: R.runIfWaitingForDebugger.Params) !R.runIfWaitingForDebugger.Result {
    _ = params;
    session.runIfWaitingForDebugger();
    return .{};
}

/// Every other Runtime method: the inspector's.
pub fn dispatchRaw(session: *PageSession, _: Allocator, command: *const json_rpc.Command) bool {
    const s = &session.states.Runtime;
    if (std.mem.eql(u8, command.method, "Runtime.disable")) {
        s.enabled = false;
    } else if (frames.navigable(session, session.tab)) |top| if (std.mem.eql(u8, command.method, "Runtime.enable")) {
        contexts.registerTree(session, top);
        if (!s.enabled) contexts.tellWaiting(session, top);
        s.telling = !s.enabled;
        s.enabled = true;
    } else contexts.makeFor(session, top, command);
    return passToInspector(session, command);
}

/// Hand `command` to the session's inspector session, for a
/// method the engine's inspector implements. False when it has none: the
/// dispatcher answers "'<method>' wasn't found".
pub fn passToInspector(session: *PageSession, command: *const json_rpc.Command) bool {
    if (comptime have_sessions) return passToInspectorLive(session, command);
    return false;
}

/// `passToInspector` with the engine's inspector operations (lane cdpw's bridge):
/// analysed only when the engine protocol has them.
fn passToInspectorLive(session: *PageSession, command: *const json_rpc.Command) bool {
    const s = &session.states.Runtime;
    const inspector = s.inspector orelse return false;
    if (std.mem.eql(u8, command.method, "Debugger.setSkipAllPauses")) {
        s.skips_pauses = if (command.params == .object) if (command.params.object.get("skip")) |skip| skip == .bool and skip.bool else false else false;
    }
    if (@hasDecl(engine, "inspectorCanDispatch") and !engine.inspectorCanDispatch(command.method)) return false;
    var its: State.Dispatching = .{ .outer = s.dispatching, .changes = session.keeper != null and !onlyAsks(command.method) };
    s.dispatching = &its;
    engine.inspectorDispatch(inspector, command.raw);
    if (its.ended) return true;
    s.dispatching = its.outer;
    if (!its.answered and awaits(command.method)) s.waiting.append(session.allocator, command.id) catch {};
    return true;
}

/// The Runtime methods that may be answered later, once a promise settles.
fn awaits(method: []const u8) bool {
    inline for (.{ "Runtime.evaluate", "Runtime.callFunctionOn", "Runtime.awaitPromise", "Runtime.runScript" }) |name| {
        if (std.mem.eql(u8, method, name)) return true;
    }
    return false;
}

/// The Runtime methods that change nothing of the session's own: a client's pages are
/// spoken to by these.
fn onlyAsks(method: []const u8) bool {
    if (awaits(method)) return true;
    inline for (.{ "Runtime.getProperties", "Runtime.releaseObject", "Runtime.releaseObjectGroup", "Runtime.compileScript", "Runtime.globalLexicalScopeNames", "Runtime.queryObjects", "Runtime.getHeapUsage", "Runtime.getIsolateId" }) |name| {
        if (std.mem.eql(u8, method, name)) return true;
    }
    return false;
}

pub fn onNavigation(session: *PageSession, milestone: *const frames.Milestone) void {
    switch (milestone.event) {
        .committed => |committed| {
            if (!frames.inTab(session, milestone.navigable_id)) return;
            // The page's own contexts, in its own group. Its frames' wait for
            // the frames, which a session with Page enabled is told of next
            // (page.zig, at `reactivated`).
            if (committed.restored) {
                const bc = frames.navigable(session, milestone.navigable_id) orelse return;
                endHold(session);
                if (session.states.Page.enabled) session.states.Runtime.held = @as(std.ArrayListUnmanaged(State.HeldContext), .empty);
                return contexts.showAgain(session, bc);
            }
            endHold(session);
            // After every session's Page events for this commit: the last
            // session on the tab registers its realms, then each session's
            // scripts run in them.
            if (!contexts.isEdgeSession(session, .last)) return;
            const bc = frames.navigable(session, milestone.navigable_id) orelse return;
            // A child's initial about:blank: no executionContextCreated, as
            // Chrome (its context is made when script first touches it;
            // lane cdpr's vue-e2e-browser log l.392-405).
            if (milestone.navigation_id == 0 and milestone.navigable_id != session.tab) return;
            contexts.afterCommit(session, bc);
            // The sessions' new-document scripts run next, at the
            // document-start hook (page.zig), in the contexts made known here.
        },
        else => {},
    }
}

/// Runtime.terminateExecution on a page's session, answered on the DEVTOOLS
/// thread (server.zig): Chrome sends it "on IO" (held_commands.zig
/// sent_on_io), so it reaches a renderer whose script never returns, and
/// answers {} at once. The tab's running script, if it runs one now, is
/// stopped - never another tab's, and nothing later when it runs none
/// (host_bridge.abortTabScript). Its Runtime.evaluate then fails as V8's
/// inspector reports a terminated one, -32000 "Execution was terminated".
/// Chrome 157, tmp/probes/hungtab/result-chrome-2.txt (GH #130, lane
/// cdpworker1).
pub const DevtoolsThread = struct {
    const targets = @import("../targets.zig");

    pub fn terminateExecution(session: *targets.Session, _: R.terminateExecution.Params) !R.terminateExecution.Result {
        const target = session.target orelse return .{};
        const server: *@import("../server.zig").Server = @ptrCast(@alignCast(session.server.?));
        server.abortScript(target.context, target.tab);
        return .{};
    }
};

// ============================================================================
// What the browser keeps for the tab's next page (GH #420, #691; page_domains.Kept)
// ============================================================================

/// The engine's inspector session's state (engine.inspectorSessionState:
/// V8InspectorSession::state() - Runtime, Debugger, Profiler and
/// HeapProfiler, what is enabled, bindings, breakpoints), which the session
/// on the tab's next page connects with (`sessionStartedLive`), as Chrome
/// hands a new renderer the session's state cookie. Empty: a new session's.
pub const Kept = struct { state: []const u8 = "", enabled: bool = false, is_debugging: bool = false };

pub fn keep(session: *PageSession, arena: Allocator) Allocator.Error!Kept {
    if (comptime have_sessions and @hasDecl(engine, "inspectorSessionState")) {
        const inspector = session.states.Runtime.inspector orelse return .{};
        const s = &session.states.Runtime;
        return .{ .state = engine.inspectorSessionState(inspector, arena) catch return error.OutOfMemory, .enabled = s.enabled, .is_debugging = s.is_debugging };
    }
    return .{};
}

/// `sessionStarted` has taken it up already.
pub fn restore(_: *PageSession, _: *const Kept) void {}
