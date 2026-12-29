//! The page side's execution contexts: when the realms of a tab's documents
//! - main world and isolated worlds, frames included - are made known to the
//! engine's inspector, and with what (lane cdph, P4; the inspector bridge
//! itself is lane cdpw's, through the engine protocol's inspector operations,
//! capability inspector_protocol - user ruling D3, 2026-11-21).
//!
//! Chrome's order at a cross-document commit, which the runners depend on
//! (tmp/plans/cdp1-evidence/seq-vue-e2e-one.txt; design 1.2):
//! `Runtime.executionContextsCleared`, `Page.lifecycleEvent` init,
//! `Page.frameNavigated`, then `Runtime.executionContextCreated` for the
//! main world and for each world. Blink: MainThreadDebugger::
//! DidClearContextsForFrame (resetContextGroup) as the old document goes,
//! InspectorPageAgent's frameNavigated in DidCommitLoad, and
//! LocalWindowProxy::Initialize -> MainThreadDebugger::ContextCreated as the
//! new document's main world context is made. A Crane realm is made BEFORE
//! its document commits (HTML "create and initialize a Document object"
//! step 7), so registering realms as they are made would put
//! executionContextCreated before executionContextsCleared - and Playwright
//! drops a context its frame's clear arrives after. So the host registers at
//! commit: the first session on the tab resets the group before the Page
//! events (`beforeCommit`), the last registers the new realms after them
//! (`afterCommit`).
//!
//! The inspector's groups are pages (Blink: one per local root frame, and
//! each page has its own): a session sees the realms of the page its tab
//! shows. A page that the back/forward cache keeps stays in its group, with
//! its contexts, the messages its console has had and its scripts, and the
//! tab's sessions go over to the next page's (`Frames.Turn`, runtime.zig
//! `goOnIn`) - as Chrome attaches them to the frame host that the tab shows
//! now, each with its saved state. When the page is shown again they come
//! back, and the inspector tells each what its domains know of the page:
//! Runtime the contexts and the messages, Debugger the scripts. auxData is
//! Chrome's: {"isDefault":..,"type":"default"|"isolated","frameId":".."}.
//!
//! Until the engine has the inspector operations (lane cdpw), everything
//! here compiles to nothing.

const std = @import("std");
const Allocator = std.mem.Allocator;
const engine = @import("engine");
const runtime = @import("runtime");
const browser_mod = @import("browser");
const frames = @import("frames.zig");
const host_bridge = @import("host_bridge.zig");
const runtime_domain = @import("domains/runtime.zig");
const json_rpc = @import("json_rpc.zig");
const told_contexts = @import("told_contexts.zig");
const PageSession = @import("page_session.zig").PageSession;
const BrowserSide = @import("browser_side.zig").BrowserSide;

const log = std.log.scoped(.devtools);

/// Whether the engine protocol has the inspector operations yet, and the
/// engine supports them.
pub const have_inspector = @hasDecl(engine, "inspectorContextCreated") and @hasDecl(engine, "inspectorResetGroup") and
    @hasDecl(engine, "inspectorContextId") and inspectorSupported();

fn inspectorSupported() bool {
    return if (@hasField(engine.Capabilities, "inspector_protocol")) @field(engine.capabilities, "inspector_protocol") != .unsupported else false;
}

/// The inspector group of the page that `session`'s tab shows.
pub fn groupOf(session: *const PageSession) u64 {
    return frames.inspectorGroupOf(session.browser.?.scope, session.tab);
}

/// A world realm's name, when the engine has worlds; "" for the main world.
fn worldNameOf(realm: runtime.Context) ?[]const u8 {
    if (comptime !@hasDecl(engine, "worldInfoOf")) return null;
    const info = engine.worldInfoOf(realm) orelse return null;
    return info.name;
}

/// Register `realm` - `bc`'s main world, or one of its world realms - with
/// the inspector, unless it is already. Its execution context id, or null.
pub fn register(session: *const PageSession, realm: runtime.Context, bc: *frames.BrowsingContext) ?i64 {
    if (comptime have_inspector) return registerLive(session, realm, bc);
    return null;
}

/// `register` with the engine's inspector operations (lane cdpw's bridge):
/// analysed only when the engine protocol has them.
fn registerLive(session: *const PageSession, realm: runtime.Context, bc: *frames.BrowsingContext) ?i64 {
    return registerWithToken(session.side.?.token, realm, bc);
}

/// `registerLive` for a Browser whose devtools token is `token` (ids.zig:
/// the first half of its frame ids).
fn registerWithToken(token: u64, realm: runtime.Context, bc: *frames.BrowsingContext) ?i64 {
    if (engine.inspectorContextId(realm)) |known| return known;
    const scope = realm.browser_scope orelse return null;
    // Its clients may have been told of it before it was made (told_contexts.zig).
    const world = if (engine.worldInfoOf(realm)) |info| info.world else engine.main_world;
    const known_as = if (engine.mainRealmOf(realm) == frames.mainRealmOf(bc)) told_contexts.nameFor(scope, bc, world) else null;
    defer if (known_as) |name| told_contexts.forget(scope, name.id);
    var buffer: [1024]u8 = undefined;
    var arena_state = std.heap.FixedBufferAllocator.init(&buffer);
    const arena = arena_state.allocator();
    const its = describe(arena, token, bc, worldNameOf(realm)) catch return null;
    const aux = std.fmt.allocPrint(arena, "{{\"isDefault\":{},\"type\":\"{s}\",\"frameId\":\"{s}\"}}", .{ its.is_main, its.type, its.frame_id.slice() }) catch return null;
    const top = bc.getTop();
    const id = engine.inspectorContextCreated(&.{
        .realm = realm,
        .group = frames.inspectorGroupOf(scope, top.id),
        .name = its.name,
        .origin = its.origin,
        .aux_data = aux,
        .known_as = known_as,
        // The GROUP's default - where Runtime.evaluate, callFunctionOn
        // without objectId, compileScript and runScript run when they name
        // no context (V8's ensureContext asks ensureDefaultContextInGroup) -
        // is the tab's top-level main world alone: Blink answers the group's
        // local root frame's main world (third_party/blink/renderer/core/
        // inspector/main_thread_debugger.cc ensureDefaultContextInGroup and
        // ContextGroupId: frame->LocalFrameRoot(); Chromium 461c62b66d,
        // BSD-3, reproduced, not copied), never a child frame's. With every
        // frame's main world marked, the adapter's first marked realm of the
        // group - in a list every tab of the agent shares, whose removals
        // swap the last entry into the freed slot - could be a loading
        // frame's once another tab's realm went (GH #213).
        .is_default = its.is_main and top == bc,
    }) catch return null;
    // What names it when the frame leaves the document (`forgetDocument`).
    if (its.is_main and top != bc) if (frames.ofScope(scope)) |records| records.noteContext(bc, id);
    return id;
}

/// What a client is told of a context (Runtime.ExecutionContextDescription), but for
/// what names it.
pub const Description = struct {
    /// auxData's isDefault: every frame's main world, as Blink's
    /// MainThreadDebugger::ContextCreated says it.
    is_main: bool,
    type: []const u8,
    frame_id: @import("ids.zig").Token,
    name: []const u8,
    origin: []const u8,
};

/// The description of `bc`'s context: its main world's, or that of the world with the
/// name `world`. In `arena`, but for the name.
pub fn describe(arena: Allocator, token: u64, bc: *frames.BrowsingContext, world: ?[]const u8) Allocator.Error!Description {
    return .{
        .is_main = world == null,
        .type = if (world == null) "default" else "isolated",
        .frame_id = @import("ids.zig").frameId(token, bc.id),
        .name = world orelse "",
        .origin = try originOf(arena, bc),
    };
}

fn originOf(arena: Allocator, bc: *frames.BrowsingContext) Allocator.Error![]const u8 {
    const window = frames.windowOf(bc) orelse return "";
    const text = @import("interfaces").Window.get_origin(window) catch return "";
    defer window.ctx.allocator.free(text);
    // Chrome gives an opaque origin as "://".
    if (std.mem.eql(u8, text, "null")) return "://";
    return arena.dupe(u8, text[0..@min(text.len, 256)]);
}

/// `realm`, `bc`'s, is made known, for told_contexts.zig: its number.
pub fn registerTold(token: u64, realm: runtime.Context, bc: *frames.BrowsingContext) ?i64 {
    if (comptime have_inspector) return registerWithToken(token, realm, bc);
    return null;
}

/// Every live realm of `bc` and its frames - main worlds and world realms -
/// made known to the inspector (Runtime.enable replays what is known, so it
/// asks this first).
pub fn registerTree(session: *const PageSession, bc: *frames.BrowsingContext) void {
    if (comptime have_inspector) return registerTreeLive(session, bc);
    return;
}

/// `registerTree` with the engine's inspector operations (lane cdpw's bridge):
/// analysed only when the engine protocol has them.
fn registerTreeLive(session: *const PageSession, bc: *frames.BrowsingContext) void {
    registerNavigable(session, bc);
    for (bc.children.items) |child| {
        if (child.is_closed or child.active_window == null) continue;
        child.inspector_unheard = false;
        registerTree(session, child);
    }
}

/// `bc`'s main world realm, then its world realms, made known.
pub fn registerNavigable(session: *const PageSession, bc: *frames.BrowsingContext) void {
    if (comptime have_inspector) return registerNavigableLive(session, bc);
    return;
}

/// `registerNavigable` with the engine's inspector operations (lane cdpw's bridge):
/// analysed only when the engine protocol has them.
fn registerNavigableLive(session: *const PageSession, bc: *frames.BrowsingContext) void {
    if (frames.mainRealmOf(bc)) |main| if (waits(session.side.?, main, bc)) return;
    registerOne(session.side.?.token, bc);
}

/// A cross-document commit of the session's tab, before its Page events: the
/// tab's contexts are cleared (`Runtime.executionContextsCleared` to every
/// session of the tab). Its group's are forgotten, or, when the back/forward
/// cache keeps the page that is left, the sessions go over to the next page's
/// group. The commands that waited in them are answered in Chrome's words, the
/// same in both cases (runtime.zig `Leaving`, `goOnIn`). Asked by the FIRST
/// session on the tab only.
pub fn beforeCommit(session: *const PageSession) void {
    if (comptime have_inspector) return beforeCommitLive(session);
    return;
}

/// `beforeCommit` with the engine's inspector operations (lane cdpw's bridge):
/// analysed only when the engine protocol has them.
fn beforeCommitLive(session: *const PageSession) void {
    const browser = session.browser orelse return;
    const agent = browser.agent orelse return;
    const side = session.side orelse return;
    const turn = turnOf(browser, session.tab);
    if (frames.navigable(session, session.tab)) |bc| told_contexts.leavePage(browser.scope, bc, turn);
    if (turn.left == turn.shown) {
        for (side.sessions.items) |other| if (other.tab == session.tab) runtime_domain.leaving(other, true);
        engine.inspectorResetGroup(agent, groupOf(session));
        for (side.sessions.items) |other| if (other.tab == session.tab) runtime_domain.leaving(other, false);
        return;
    }
    for (side.sessions.items) |other| {
        if (other.tab == session.tab) runtime_domain.goOnIn(other, groupOf(session));
    }
}

/// Frame `navigable` has left the document whose main world is execution context
/// `context`, or is gone with it: the context goes, and then those of its
/// isolated worlds - executionContextDestroyed of each, and the answers of the
/// commands that wait in it - as Blink disposes a frame's WindowProxies with
/// the document. (The realms may live on: script may hold them.)
pub fn forgetDocument(side: *const BrowserSide, navigable: u64, context: i64) void {
    if (comptime !(have_inspector and @hasDecl(engine, "inspectorContextDestroyed") and @hasDecl(engine, "inspectorRealmOfContextId"))) return;
    if (side.browser) |browser| forgetDocumentLive(browser, context);
    told_contexts.leaveFrame(side, navigable);
}

/// `forgetDocument` with the engine's inspector operations: analysed only when
/// the engine protocol has them.
fn forgetDocumentLive(browser: *host_bridge.Browser, context: i64) void {
    const agent = browser.agent orelse return;
    // Null: the realm has ended, and its worlds before it.
    const main = engine.inspectorRealmOfContextId(agent, context) orelse return;
    const worlds = worldsOf(main);
    defer main.allocator.free(worlds);
    engine.inspectorContextDestroyed(main);
    for (worlds) |world| engine.inspectorContextDestroyed(world);
}

/// `main`'s world realms, in the order they were made. OWNED (`main`'s
/// allocator).
fn worldsOf(main: runtime.Context) []runtime.Context {
    if (comptime !@hasDecl(engine, "worldRealmsOf")) return &.{};
    const count = engine.worldRealmsOf(main, &.{});
    if (count == 0) return &.{};
    const worlds = main.allocator.alloc(runtime.Context, count) catch return &.{};
    _ = engine.worldRealmsOf(main, worlds);
    return worlds;
}

/// The isolated worlds that a frame had in the document it left are the next one's
/// too, whose main world realm is `main`: Blink's frame keeps its WindowProxies, one
/// for each world, and makes their contexts again with the document's. Here the clients
/// are told of each. A tab's page has none of the last one's: Chrome shows it in a
/// frame of its own.
pub fn haveWorldsAgain(session: *const PageSession, bc: *frames.BrowsingContext, main: runtime.Context) void {
    const scope = main.browser_scope orelse return;
    const worlds = browser_mod.isolated_worlds.existing(scope) orelse return;
    const ids = worlds.idsOf(main.allocator, bc.id) catch return;
    defer main.allocator.free(ids);
    for (ids) |id| _ = worldOf(session.side orelse return, bc, main, id);
}

/// The number of the execution context that world `id` has in `bc`'s document, whose main
/// world realm is `main`: made known if it is there, else told (told_contexts.zig).
fn worldOf(side: *const BrowserSide, bc: *frames.BrowsingContext, main: runtime.Context, id: engine.WorldId) ?i64 {
    if (comptime !have_inspector) return null;
    if (!main.waitsForEngine()) if (engine.worldRealmFor(main, id)) |realm| return registerWithToken(side.token, realm, bc);
    return told_contexts.tell(side, bc, id);
}

/// The same commit after every session's Page events: the new document's
/// realms made known (`Runtime.executionContextCreated`). Asked by the LAST
/// session on the tab only.
pub fn afterCommit(session: *const PageSession, bc: *frames.BrowsingContext) void {
    registerNavigable(session, bc);
}

/// Whether `main`, the realm of `bc`'s document, waits for the engine, and so does
/// what the inspector is told of it: Blink tells its own of a context as it makes one
/// (LocalWindowProxy::Initialize). What asks for the realm later makes it known
/// (BrowsingContext.touchedByScript). A client that has Runtime enabled in the tab hears of
/// it now, as it does in the other browsers, and it waits still (told_contexts.zig).
fn waits(side: *const BrowserSide, main: runtime.Context, bc: *frames.BrowsingContext) bool {
    if (!main.waitsForEngine()) {
        // The document of a page has come in its place.
        if (!bc.inspector_unheard) bc.inspector_pending = false;
        return false;
    }
    bc.inspector_pending = true;
    const tab = bc.getTop().id;
    if (comptime have_inspector) for (side.sessions.items) |session| if (session.tab == tab and session.states.Runtime.enabled) {
        _ = told_contexts.tell(side, bc, engine.main_world);
        break;
    };
    return true;
}

/// `session` enables Runtime, or takes it up again: the contexts of its tab's document
/// `bc` and of the frames in it, where they wait, are such that clients are told of.
/// (`tellAll` does.)
pub fn tellWaiting(session: *const PageSession, bc: *frames.BrowsingContext) void {
    if (comptime !have_inspector) return;
    if (frames.mainRealmOf(bc)) |main| if (main.waitsForEngine()) {
        _ = told_contexts.tell(session.side.?, bc, engine.main_world);
    };
    for (bc.children.items) |child| if (!child.is_closed and child.active_window != null) tellWaiting(session, child);
}

/// `session` hears of the contexts that wait in the page that its tab shows, once the
/// inspector has told it of the others.
pub fn tellAll(session: *PageSession) void {
    if (comptime have_inspector) told_contexts.tellAll(session);
}

/// `bc`'s own context is made, if it waits, and known to the inspector.
pub fn makeWaiting(session: *const PageSession, bc: *frames.BrowsingContext) void {
    const main = frames.mainRealmOf(bc) orelse return;
    if (!main.waitsForEngine()) return;
    // (It is made known by whom it wakes: BrowsingContext.touchedByScript.)
    if (main.engineContext() != null) registerNavigable(session, bc);
}

/// `command`, for the inspector, finds the context that it needs in its tab `bc`: one that
/// it names, by number or unique id, or the page's own, which V8 takes where it names
/// none.
pub fn makeFor(session: *const PageSession, bc: *frames.BrowsingContext, command: *const json_rpc.Command) void {
    if (comptime !have_inspector) return;
    if (!bc.inspector_pending and !told_contexts.any(session)) return;
    // These are about the session, or about an object that has its context.
    inline for (.{
        "getProperties",                   "releaseObject", "releaseObjectGroup",  "awaitPromise",          "queryObjects",           "getHeapUsage",
        "getIsolateId",                    "removeBinding", "getExceptionDetails", "discardConsoleEntries", "setAsyncCallStackDepth", "setMaxCallStackSizeToCapture",
        "setCustomObjectFormatterEnabled",
    }) |name| if (std.mem.eql(u8, command.method, "Runtime." ++ name)) return;
    if (command.params == .object) {
        const params = &command.params.object;
        if (params.get("contextId") orelse params.get("executionContextId")) |id| if (id == .integer) return told_contexts.makeNumber(session, id.integer);
        if (params.get("uniqueContextId")) |id| if (id == .string) return told_contexts.makeUnique(session, id.string);
        // callFunctionOn takes the object's.
        if (params.get("objectId") != null) return;
    }
    // What is bound for every context comes to each as it is made.
    if (std.mem.eql(u8, command.method, "Runtime.addBinding")) return;
    makeWaiting(session, bc);
}

/// The realm of execution context `id` of `session`'s tab, which is made if a client was
/// only told of it.
pub fn realmNamed(session: *const PageSession, id: i64) ?runtime.Context {
    if (comptime !have_inspector) return null;
    const agent = (session.browser orelse return null).agent orelse return null;
    told_contexts.makeNumber(session, id);
    return engine.inspectorRealmOfContextId(agent, id);
}

/// The execution context of the world `name` that `bc`'s frame has, or has from now on
/// (browser.isolated_worlds), in its document: its number.
pub fn worldContext(session: *const PageSession, bc: *frames.BrowsingContext, name: []const u8, universal_access: bool) ?i64 {
    const main = frames.mainRealmOf(bc) orelse return null;
    const side = session.side orelse return null;
    _ = waits(side, main, bc);
    const worlds = browser_mod.isolated_worlds.of(main.browser_scope orelse return null) catch return null;
    return worldOf(side, bc, main, worlds.ensure(bc.id, name, universal_access) catch return null);
}

/// What the last commit in `tab` did to its inspector groups.
fn turnOf(browser: *host_bridge.Browser, tab: u64) frames.Frames.Turn {
    const turn = if (frames.of(browser)) |records| records.turn else frames.Frames.Turn{};
    return if (turn.tab == tab) turn else .{};
}

/// The back/forward cache shows a page again in the session's tab: the session
/// goes over to the page's group, and hears of its contexts, its console and
/// its scripts. Asked by each session on the tab, in turn; the last one makes
/// known what the inspector did not know of the page - kept before a devtools
/// server served its Browser - and forgets the page that was left, if the
/// cache did not keep that one.
pub fn showAgain(session: *PageSession, bc: *frames.BrowsingContext) void {
    if (comptime have_inspector) return showAgainLive(session, bc);
}

/// `showAgain` with the engine's inspector operations: analysed only when the
/// engine protocol has them.
fn showAgainLive(session: *PageSession, bc: *frames.BrowsingContext) void {
    const browser = session.browser orelse return;
    const agent = browser.agent orelse return;
    const turn = turnOf(browser, session.tab);
    if (isEdgeSession(session, .first)) told_contexts.leavePage(browser.scope, bc, turn);
    if (turn.left != turn.shown) {
        runtime_domain.goOnIn(session, groupOf(session));
    } else if (isEdgeSession(session, .first)) engine.inspectorResetGroup(agent, groupOf(session));
    if (!isEdgeSession(session, .last)) return;
    registerShown(session.side.?, bc);
    if (turn.left != turn.shown and !turn.left_is_kept) engine.inspectorResetGroup(agent, host_bridge.Browser.inspectorGroup(session.tab, turn.left));
}

// ============================================================================
// A served Browser's tabs with no session (Chrome's inspector knows every
// context from its making)
// ============================================================================

/// A cross-document commit in a Browser a devtools server serves (it has a
/// BrowserSide), in a tab NO page session is attached to: the tab's contexts
/// are kept as Chrome's are, so a session that attaches later finds them and
/// V8 replays them - and the console messages logged in them, which V8 stores
/// only for a context it knows (V8ConsoleMessageStorage; ConsoleHelper::
/// reportCall drops a call of a context in no group) - on its Runtime.enable.
///
/// Blink tells its inspector of every context as it is made, session or none:
/// LocalWindowProxy::Initialize -> MainThreadDebugger::ContextCreated, and
/// MainThreadDebugger::DidClearContextsForFrame resets the context group
/// (V8Inspector::resetContextGroup, which drops the group's stored messages)
/// as a main frame's document goes (third_party/blink/renderer/core/inspector/
/// main_thread_debugger.cc, BSD-3; reproduced, not copied). So here: a
/// top-level commit resets the tab's group, then the new document's main
/// world realm is made known; a frame's commit makes its new realm known
/// (its old realm is forgotten when it ends). A child's initial about:blank
/// waits for script to reach it (BrowsingContext.touchedByScript), as with a
/// session. Nothing is sent: no session listens. A tab with a session is
/// left to its sessions (`beforeCommit` / `afterCommit`), whose order the
/// runners depend on. A Browser no devtools server serves has no BrowserSide
/// and none of this: nothing could ever attach to it.
///
/// And in every tab, with a session or without: the inspector forgets the
/// pages that the back/forward cache has let go, and those of a tab that is
/// gone (a frame that is gone: `onServedEnd`).
pub fn onServedMilestone(side: *const BrowserSide, milestone: *const frames.Milestone) void {
    if (comptime have_inspector) onServedMilestoneLive(side, milestone);
}

/// `onServedMilestone` with the engine's inspector operations: analysed only
/// when the engine protocol has them.
fn onServedMilestoneLive(side: *const BrowserSide, milestone: *const frames.Milestone) void {
    const browser = side.browser orelse return;
    const gone: ?u64 = switch (milestone.event) {
        .committed => null,
        .navigable_destroyed => milestone.navigable_id,
        else => return,
    };
    if (gone) |navigable| told_contexts.forgetTab(browser.scope, navigable);
    if (browser.agent) |agent| if (frames.of(browser)) |records| {
        while (records.nextGone(gone)) |page| {
            told_contexts.forgetPage(browser.scope, page.tab, page.group);
            engine.inspectorResetGroup(agent, host_bridge.Browser.inspectorGroup(page.tab, page.group));
        }
    };
    onServedCommitLive(side, milestone);
}

/// Navigable `navigable` is gone, and every session has heard so
/// (Page.frameDetached): a frame's contexts go now, as in Chrome. `with`: the
/// navigable whose document it went with (observer's `navigable_destroyed`).
/// When that is a tab, the page's contexts are cleared together
/// (`beforeCommit`), or are those of a page that the back/forward cache let go
/// (`onServedMilestone`).
pub fn onServedEnd(side: *const BrowserSide, navigable: u64, with: ?u64) void {
    const browser = side.browser orelse return;
    const records = frames.of(browser) orelse return;
    const context = records.forget(navigable) orelse return;
    if (with) |left| if (frames.isTab(browser.scope, left)) return;
    forgetDocument(side, navigable, context);
}

fn onServedCommitLive(side: *const BrowserSide, milestone: *const frames.Milestone) void {
    const committed = switch (milestone.event) {
        .committed => |c| c,
        else => return,
    };
    const browser = side.browser orelse return;
    const navigables = @import("dom").browser_state.existingNavigablesIn(browser.scope) orelse return;
    const bc = navigables.byId(milestone.navigable_id) orelse return;
    if (bc.is_closed or bc.active_window == null) return;
    const tab = bc.getTop().id;
    if (sessionOnTab(side, tab)) return;
    if (bc.id == tab) {
        const agent = browser.agent orelse return;
        const turn = turnOf(browser, tab);
        told_contexts.leavePage(browser.scope, bc, turn);
        if (!turn.left_is_kept) engine.inspectorResetGroup(agent, host_bridge.Browser.inspectorGroup(tab, turn.left));
        // The frames of a page that is shown again too, if they are not known.
        if (committed.restored) return registerShown(side, bc);
    } else if (milestone.navigation_id == 0) {
        // A child's initial about:blank: made known when script reaches it
        // (`onServedTouch`), as page.zig marks it for a tab with sessions.
        bc.inspector_pending = true;
        bc.inspector_unheard = true;
        return;
    } else bc.inspector_unheard = false;
    const main = frames.mainRealmOf(bc) orelse return;
    if (waits(side, main, bc)) return;
    _ = registerWithToken(side.token, main, bc);
}

/// Every realm of the page in `bc`, its frames' and their worlds', made known.
fn registerShown(side: *const BrowserSide, bc: *frames.BrowsingContext) void {
    if (if (frames.mainRealmOf(bc)) |main| !waits(side, main, bc) else false) registerOne(side.token, bc);
    for (bc.children.items) |child| {
        if (child.is_closed or child.active_window == null or child.inspector_unheard) continue;
        registerShown(side, child);
    }
}

/// The main world realm of `bc`'s document and its world realms made known.
fn registerOne(token: u64, bc: *frames.BrowsingContext) void {
    const main = frames.mainRealmOf(bc) orelse return;
    _ = registerWithToken(token, main, bc);
    const worlds = worldsOf(main);
    defer main.allocator.free(worlds);
    for (worlds) |world| _ = registerWithToken(token, world, bc);
}

/// Script reached, for the first time, the Window of a frame still on its
/// initial about:blank (the host's frame_touched event, BrowsingContext.
/// touchedByScript) in a served Browser's tab NO session is attached to: its
/// main world context is made known now, as Blink makes it then
/// (LocalWindowProxy::Initialize -> MainThreadDebugger::ContextCreated), so
/// a session that attaches later finds it and the console messages logged in
/// it. A tab with a session is left to its sessions (page.zig frameTouched).
pub fn onServedTouch(side: *const BrowserSide, navigable: u64) void {
    if (comptime have_inspector) onServedTouchLive(side, navigable);
}

/// `onServedTouch` with the engine's inspector operations: analysed only
/// when the engine protocol has them.
fn onServedTouchLive(side: *const BrowserSide, navigable: u64) void {
    const browser = side.browser orelse return;
    const navigables = @import("dom").browser_state.existingNavigablesIn(browser.scope) orelse return;
    const bc = navigables.byId(navigable) orelse return;
    if (bc.is_closed or bc.active_window == null) return;
    if (sessionOnTab(side, bc.getTop().id)) return;
    const main = frames.mainRealmOf(bc) orelse return;
    _ = registerWithToken(side.token, main, bc);
}

/// A Browser becomes served (BrowserSide.install): the live realms it shows
/// already - a tab loaded before the server started, its frames, their
/// worlds - are made known now, as `onServedCommit` makes each later
/// commit's: from the moment a devtools server can reach the Browser, its
/// inspector knows every context, as Blink's does from the context's making.
/// A session that attaches finds them: Runtime.evaluate and Debugger's pauses
/// reach a loaded page before (or with no) Runtime.enable - with only
/// Runtime.enable registering them, an attach to a tab loaded before the
/// server answered "Cannot find default execution context" and never paused
/// (lane tpg: cdpt2_browser_test's gap 6). One path with `onServedCommit`
/// and the sessions' `afterCommit`: `registerWithToken`, which knows a realm
/// once. A child's initial about:blank waits for script to reach it, as
/// there; nothing is sent - V8 tells a session of its contexts only once its
/// Runtime is enabled.
pub fn onServed(side: *const BrowserSide) void {
    if (comptime have_inspector) onServedLive(side);
}

/// `onServed` with the engine's inspector operations: analysed only when the
/// engine protocol has them.
fn onServedLive(side: *const BrowserSide) void {
    const browser = side.browser orelse return;
    const navigables = @import("dom").browser_state.existingNavigablesIn(browser.scope) orelse return;
    // From the tabs down: a frame of a page that the back/forward cache keeps
    // is on the list too, and is no page's that is shown.
    const records = frames.of(browser);
    for (navigables.contexts()) |bc| {
        if (bc.parent != null or bc.is_closed or bc.active_window == null) continue;
        // The page has a record now: the next commit asks what becomes of it.
        if (records) |r| _ = r.loaderOf(bc);
        registerShown(side, bc);
    }
}

/// Whether a page session is attached to tab `tab` of `side`'s Browser.
fn sessionOnTab(side: *const BrowserSide, tab: u64) bool {
    for (side.sessions.items) |s| {
        if (s.tab == tab) return true;
    }
    return false;
}

/// Whether `session` is the first (`first`) or the last attached session on
/// its tab, in the order milestones reach them (BrowserSide's fan-out
/// order).
pub fn isEdgeSession(session: *const PageSession, comptime which: enum { first, last }) bool {
    const side = session.side orelse return true;
    var seen_first = false;
    var last: ?*const PageSession = null;
    for (side.sessions.items) |s| {
        if (s.tab != session.tab) continue;
        if (!seen_first) {
            seen_first = true;
            if (which == .first) return s == session;
        }
        last = s;
    }
    return last == session;
}

// ============================================================================
// World realms made on demand (the engine's world observer)
// ============================================================================

/// What the page side keeps per Browser to register world realms as they
/// are made: a world realm can be made without anything of CDP asking -
/// script of a world reaching another frame's Window makes that frame's
/// realm of the world - and Chrome announces it then
/// (Runtime.executionContextCreated, from MainThreadDebugger::ContextCreated
/// as Blink's WindowProxyManager makes an isolated world's context). The
/// engine's world observer (engine.installWorldObserver) tells it; explicit
/// registration at a commit or Runtime.enable stays, and a realm already
/// known is not registered twice. A supplement of the Browser's scope.
pub const WorldWatch = struct {
    /// The Browser's devtools token (ids.zig), set when the first page
    /// session attaches.
    token: u64 = 0,
    installed: bool = false,
    observer: engine.WorldObserver = .{ .created = worldCreated, .destroyed = worldDestroyed },

    pub fn init(allocator: std.mem.Allocator) WorldWatch {
        _ = allocator;
        return .{};
    }

    pub fn deinit(self: *WorldWatch) void {
        _ = self;
    }
};

/// The session's Browser has its world realms registered as they are made,
/// from now on (installed once, by the first page session that attaches).
pub fn watchWorlds(session: *const PageSession) void {
    if (comptime !have_inspector or !@hasDecl(engine, "installWorldObserver")) return;
    const browser = session.browser orelse return;
    const agent = browser.agent orelse return;
    const watch = browser.scope.of(WorldWatch) catch return;
    watch.token = session.side.?.token;
    if (watch.installed) return;
    engine.installWorldObserver(agent, &watch.observer, watch);
    watch.installed = true;
}

fn worldCreated(host: ?*anyopaque, world_realm: runtime.Context) void {
    if (comptime have_inspector) worldCreatedLive(host, world_realm);
}

fn worldCreatedLive(host: ?*anyopaque, world_realm: runtime.Context) void {
    const watch: *WorldWatch = @ptrCast(@alignCast(host orelse return));
    const main = engine.mainRealmOf(world_realm);
    const record = main.getRealm() orelse return;
    const window: *runtime.Instance = @ptrCast(@alignCast(record.global_object orelse return));
    const bc = @import("dom").browser_state.browsingContextOf(window) orelse return;
    _ = registerWithToken(watch.token, world_realm, bc);
}

fn worldDestroyed(host: ?*anyopaque, world_realm: runtime.Context) void {
    _ = host;
    if (comptime have_inspector) {
        if (engine.inspectorContextId(world_realm) != null) engine.inspectorContextDestroyed(world_realm);
    }
}
