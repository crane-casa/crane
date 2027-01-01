//! The Page domain on page sessions: frames, navigation, lifecycle events,
//! scripts on new documents, isolated worlds, document content (lane cdph,
//! P4; design 1.2, 1.4 and 3.3).
//!
//! Every command reaches the page through the path a browser has (design
//! 3.1): Page.navigate is HTML navigate with user involvement "browser UI"
//! (Browser.navigateNavigable), reload the browser's reload, close HTML
//! close prompting to unload, setDocumentContent the document's
//! open/write/close steps (Blink Document::SetContent). Events come from
//! the Browser's navigation observer (lane life1's html.navigation.observer)
//! at the spec step, as Blink's InspectorPageAgent probes do
//! (third_party/blink/renderer/core/inspector/inspector_page_agent.cc and, for
//! what the browser process answers, content/browser/devtools/protocol/
//! page_handler.cc, both at 0df9dbc6bf4b, BSD-3-Clause). This follows both
//! (THIRD_PARTY_NOTICES.md). Chrome's orders, which the runners depend on,
//! are the measured ones (tmp/plans/cdp1-evidence/seq-vue-e2e-one.txt,
//! seq-svelte.txt):
//! - Page.navigate answers when the navigation is ready to commit, before
//!   frameNavigated (Chrome answers from NavigationRequest's ready-to-commit);
//! - at a cross-document commit: lifecycle "init", executionContextsCleared,
//!   frameNavigated, then executionContextCreated (contexts.zig);
//! - DOMContentLoaded: domContentEventFired, then lifecycle
//!   "DOMContentLoaded"; load: loadEventFired, then lifecycle "load"; then
//!   frameStoppedLoading;
//! - setLifecycleEventsEnabled replays commit, DOMContentLoaded, load,
//!   networkAlmostIdle and networkIdle for each frame's current document
//!   (InspectorPageAgent::setLifecycleEventsEnabled).

const std = @import("std");
const Allocator = std.mem.Allocator;
const engine = @import("engine");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const platform = @import("platform");
const PageSession = @import("../page_session.zig").PageSession;
const BrowserSide = @import("../browser_side.zig").BrowserSide;
const protocol = @import("../protocol/root.zig");
const Reply = @import("../dispatch.zig").Reply;
const host_bridge = @import("../host_bridge.zig");
const downloads_domain = @import("downloads.zig");
const frames = @import("../frames.zig");
const contexts = @import("../contexts.zig");
const ids = @import("../ids.zig");
const document_watch = @import("document_watch.zig");
const DownloadStore = @import("html").downloads.Store;
const printing = @import("printing.zig");
const browser_page_picture = @import("browser").page_picture;
const Cast = @import("../screencast.zig").Cast;
const Asked = @import("../screencast.zig").Asked;
const P = protocol.Page;

const log = std.log.scoped(.devtools);

/// Per-session state of the domain.
pub const State = struct {
    enabled: bool = false,
    /// Page.setLifecycleEventsEnabled.
    lifecycle_events: bool = false,
    /// Page.addScriptToEvaluateOnNewDocument's scripts, in the order added.
    scripts: std.ArrayListUnmanaged(Script) = .empty,
    next_script: u64 = 1,
    /// Where they ran (`Started`), by navigable.
    started: std.ArrayListUnmanaged(Started) = .empty,
    /// The navigations that frames have scheduled, until each has come or is given up.
    scheduled: std.ArrayListUnmanaged(Scheduled) = .empty,
    /// Page.navigate calls waiting for their navigation to be ready to
    /// commit (or to end).
    pending: std.ArrayListUnmanaged(Pending) = .empty,
    /// Page.captureScreenshot calls that wait for the page's next frame.
    pictures: std.ArrayListUnmanaged(*PictureWait) = .empty,
    /// Page.printToPDF calls that wait for what the page loads for them.
    prints: printing.Waiting = .empty,
    /// Page.startScreencast's, OWNED; and how many there have been.
    cast: ?*Cast = null,
    casts: i64 = 0,
    /// While this session's Page.navigate runs: same-document navigations
    /// it makes wait here, so its answer goes first (Chrome answers a
    /// fragment navigation before navigatedWithinDocument).
    navigating: bool = false,
    deferred: std.ArrayListUnmanaged(Deferred) = .empty,
    /// Page.setInterceptFileChooserDialog: intercept `<input type="file">`
    /// pickers and emit Page.fileChooserOpened instead of showing native UI.
    intercept_file_chooser: bool = false,
    intercept_file_chooser_cancel: bool = false,
    /// Page.setBypassCSP; and whether the tab counts this session among those that
    /// bypass its pages' policies (`countBypass`).
    bypass_csp: bool = false,
    bypasses: bool = false,
    /// It has said something of the context's downloads (setDownloadBehavior).
    says_downloads: bool = false,
    /// Page.reload's scriptToEvaluateOnLoad, until the tab's next document
    /// commits; and then of that page. OWNED.
    script_on_next_load: ?[]u8 = null,
    script_on_load: ?[]u8 = null,
};

/// A navigatedWithinDocument held until Page.navigate has answered, and the
/// frameStoppedLoading after it (`stops`).
const Deferred = struct {
    navigable: u64,
    /// OWNED.
    url: []u8,
    kind: @import("html").navigation.observer.SameDocumentKind,
    stops: bool,
};

/// A navigation that a document of `navigable` has asked for (`schedule`). `navigation_id`: 0 while a refresh waits.
const Scheduled = struct { navigable: u64, navigation_id: u64 };
/// The `navigation_id` of what stays in the page, a place in it or a script's address, and has none.
const in_the_page: u64 = std.math.maxInt(u64);

const Script = struct {
    identifier: u64,
    /// OWNED (the session's allocator).
    source: []u8,
    /// OWNED; null: the main world.
    world_name: ?[]u8,
};

/// The Window of a navigable that the session's new-document scripts ran in last, and the last of them that did. A page that
/// takes over the Window of the about:blank before it has had them (GitHub #887): Blink runs them as it makes a main world's
/// context, once (InspectorPageAgent::DidCreateMainWorldContext). A script added since then has not.
const Started = struct {
    navigable: u64,
    /// By its slab generation.
    window: u64,
    through: u64,
};

const Pending = struct {
    navigation_id: u64,
    navigable: u64,
    reply: Reply(P.navigate),
};

fn state(session: *PageSession) *State {
    return &session.states.Page;
}

/// The session hears each new document of the Browser as it starts
/// (host_events' document_start), to run its new-document scripts there,
/// and each simple dialog as it opens and closes.
pub fn sessionStarted(session: *PageSession) void {
    const browser = session.browser orelse return;
    browser.addListener(documentStartListener(session)) catch {};
}

fn documentStartListener(session: *PageSession) @import("browser").host_events.Listener {
    return .{ .context = session, .on_event = onHostEvent };
}

fn onHostEvent(context: *anyopaque, event: *const @import("browser").host_events.Event) void {
    const session: *PageSession = @ptrCast(@alignCast(context));
    // It has ended, and a command of it runs still (PageSession.enter).
    if (!session.attached) return;
    switch (event.*) {
        .document_start => |start| documentStarted(session, start),
        .dialog_opening => |opening| dialogOpening(session, opening),
        .dialog_closed => |closed| dialogClosed(session, closed),
        .window_open => |opened| windowOpened(session, opened),
        .download => |change| downloadChanged(session, change),
        .frame_touched => |touched| frameTouched(session, touched.navigable),
        .file_chooser_opening => |opening| fileChooserOpening(session, opening),
        else => {},
    }
}

/// A simple dialog opens in the session's tab: with Page enabled the
/// session hears Page.javascriptDialogOpening and claims the dialog - Chrome
/// then waits for Page.handleJavaScriptDialog (which lane cdpt's devtools
/// thread answers through the dialog's DialogAnswer while this thread is
/// paused; Chrome's PageHandler in the browser process).
///
/// hasBrowserHandler: "true iff browser is capable showing or acting on the
/// given dialog", whether somebody but this client can answer it. DevTools
/// dismisses at once a dialog that comes without it (ResourceTreeModel's
/// PageDispatcher): nobody but a person at DevTools could, and the page would
/// stand still. Crane shows nobody a dialog, so it is true where another
/// session of the tab hears of it too, and false for one that is alone
/// ([ruling cmds1-42], GitHub #1686). Chrome 160 says true in every case, and a
/// page of its headless mode does stand still.
fn dialogOpening(session: *PageSession, opening: *const @import("browser").host_events.DialogOpening) void {
    if (!state(session).enabled or opening.tab != session.tab or isUnheard(session)) return;
    const frame_id = session.frameId(opening.navigable);
    session.emit(P.javascriptDialogOpening, .{
        .url = opening.url,
        .frameId = frame_id.slice(),
        .message = opening.message,
        .type = switch (opening.kind) {
            .alert => .alert,
            .confirm => .confirm,
            .prompt => .prompt,
            .beforeunload => .beforeunload,
        },
        .hasBrowserHandler = isHeardByAnother(session),
        .defaultPrompt = if (opening.kind == .prompt) opening.default_prompt else null,
    });
    if (opening.claim.* == .nobody) opening.claim.* = .clients;
}

/// Whether a session on the tab beside `session` hears of its dialogs too.
fn isHeardByAnother(session: *PageSession) bool {
    const side = session.side orelse return false;
    for (side.sessions.items) |other| if (other != session and other.tab == session.tab and state(other).enabled) return true;
    return false;
}

/// Whether the dialog is one that opened while a client was leaving its tab, and is answered already
/// (browser_side.zig `Departures`).
fn isUnheard(session: *PageSession) bool {
    const side = session.side orelse return false;
    return side.dialog_unheard;
}

/// The dialog closed, whoever answered: Page.javascriptDialogClosed.
fn dialogClosed(session: *PageSession, closed: *const @import("browser").host_events.DialogClosed) void {
    if (!state(session).enabled or closed.tab != session.tab or isUnheard(session)) return;
    const frame_id = session.frameId(closed.navigable);
    session.emit(P.javascriptDialogClosed, .{
        .frameId = frame_id.slice(),
        .result = closed.accepted,
        .userInput = closed.user_input,
    });
}

/// Script reached a frame of the tab still on its initial about:blank: its
/// main world context is announced now (Blink makes it then:
/// LocalWindowProxy::Initialize -> DidCreateMainWorldContext), by the last
/// session on the tab, as a commit's are (contexts.zig).
fn frameTouched(session: *PageSession, navigable: u64) void {
    if (!frames.inTab(session, navigable) or !contexts.isEdgeSession(session, .last)) return;
    const bc = frames.navigable(session, navigable) orelse return;
    contexts.registerNavigable(session, bc);
}

/// A page of the session's tab asks for a new window, before it is made:
/// Page.windowOpen (Blink's InspectorPageAgent::WindowOpen, from
/// probe::WindowOpen in CreateNewWindow), so it precedes the new tab's
/// Target events. Playwright reads its features for the popup's size.
fn windowOpened(session: *PageSession, opened: *const @import("browser").host_events.WindowOpen) void {
    if (!state(session).enabled or opened.tab != session.tab) return;
    session.emit(P.windowOpen, .{
        .url = opened.url,
        .windowName = opened.name,
        .windowFeatures = opened.features,
        .userGesture = opened.user_gesture,
    });
}

/// A download of the session's tab began, went on or ended: Page.downloadWillBegin and
/// Page.downloadProgress (Chrome's PageHandler), the older of the two pairs of events
/// (domains/downloads.zig has the Browser domain's), which need no asking for.
fn downloadChanged(session: *PageSession, change: *const @import("browser").host_events.Download) void {
    if (!state(session).enabled or change.tab != session.tab) return;
    // No client hears that one is asked for, and that none comes of it.
    if (change.state == .asked or change.state == .given_up) return;
    if (change.state == .begins) {
        const frame_id = session.frameId(change.navigable);
        return session.emit(P.downloadWillBegin, .{ .frameId = frame_id.slice(), .guid = change.guid, .url = change.url, .suggestedFilename = change.suggested_filename });
    }
    session.emit(P.downloadProgress, .{
        .guid = change.guid,
        .totalBytes = @floatFromInt(change.total),
        .receivedBytes = @floatFromInt(change.received),
        .state = switch (downloads_domain.progressOf(change.state)) {
            inline else => |its| @field(@FieldType(P.downloadProgress.Params, "state"), @tagName(its)),
        },
    });
}

/// A download of tab `tab`'s went on, or ended, in the browser's process, which brings it to its end without this one
/// (domains/downloads.zig `Carried`): the sessions of the tab hear of it here. On the Browser's thread.
pub const WentOnTask = struct {
    side: *BrowserSide,
    tab: host_bridge.TabId,
    guid: [36]u8,
    state: @FieldType(@import("browser").host_events.Download, "state"),
    received: u64,
    total: u64,

    pub fn post(self: WentOnTask) error{OutOfMemory}!void {
        const task = try self.side.allocator.create(WentOnTask);
        task.* = self;
        _ = self.side.retain();
        _ = host_bridge.postSessionMessage(self.side.host, task, run, drop);
    }

    fn run(context: ?*anyopaque, _: *host_bridge.Browser) void {
        const task: *WentOnTask = @ptrCast(@alignCast(context.?));
        defer drop(context);
        for (task.side.sessions.items) |session| downloadChanged(session, &.{
            .guid = &task.guid,
            .navigable = task.tab,
            .tab = task.tab,
            .url = "",
            .suggested_filename = "",
            .state = task.state,
            .received = task.received,
            .total = task.total,
        });
    }

    fn drop(context: ?*anyopaque) void {
        const task: *WentOnTask = @ptrCast(@alignCast(context.?));
        const side = task.side;
        defer side.release();
        side.allocator.destroy(task);
    }
};

/// Browser.setDownloadBehavior for the session's context, as older clients send it on the
/// page (Selenium's users for a headless Chrome). It ends with the session too.
pub fn setDownloadBehavior(session: *PageSession, params: P.setDownloadBehavior.Params) !P.setDownloadBehavior.Result {
    const saves = params.behavior == .allow;
    if (saves and params.downloadPath == null) return session.failWithCode(.invalid_params, "downloadPath not provided");
    const store = try session.browser.?.scope.of(DownloadStore);
    const folder = if (saves) params.downloadPath.? else "";
    try store.ask(switch (params.behavior) {
        .default => null,
        .deny => .deny,
        .allow => .allow,
    }, folder, downloadClient(session));
    state(session).says_downloads = true;
    return .{};
}

/// The session as the context's download store knows it.
fn downloadClient(session: *const PageSession) DownloadStore.Client {
    return ids.Token.of(0, @intFromPtr(session)).text;
}

/// An `<input type="file">` opens a file chooser in the session's tab:
/// when Page.setInterceptFileChooserDialog is enabled, intercept it and emit
/// Page.fileChooserOpened (Blink's InspectorPageAgent::InterceptFileChooserDialog).
fn fileChooserOpening(session: *PageSession, opening: *const @import("browser").host_events.FileChooserOpening) void {
    const s = state(session);
    if (!s.intercept_file_chooser or opening.tab != session.tab) return;
    opening.intercepted.* = true;
    if (s.intercept_file_chooser_cancel) opening.cancel.* = true;
    const frame_id = session.frameId(opening.navigable);
    const input: *runtime.Instance = @ptrCast(@alignCast(opening.input));
    const backend_id = @import("dom.zig").backendNodeIdFor(session, input);
    session.emit(P.fileChooserOpened, .{
        .frameId = frame_id.slice(),
        .mode = if (opening.multiple) .selectMultiple else .selectSingle,
        .backendNodeId = backend_id,
    });
}

/// A new document of the session's tab is ready for host scripts, before any
/// of its own (Blink's InspectorPageAgent::DidCreateMainWorldContext): the
/// session's new-document scripts run in it, each in its world.
///
/// A frame's isolated worlds come first, those that it had in the document it
/// left, made by the first session on the tab.
fn documentStarted(session: *PageSession, start: *const @import("browser").host_events.DocumentStart) void {
    if (!frames.inTab(session, start.navigable_id)) return;
    const bc = frames.navigable(session, start.navigable_id) orelse return;
    const realm: runtime.Context = @ptrCast(@alignCast(start.realm));
    if (bc.parent != null and contexts.isEdgeSession(session, .first)) contexts.haveWorldsAgain(session, bc, realm);
    runNewDocumentScriptsIn(session, bc, realm);
}

pub fn sessionEnded(session: *PageSession) void {
    const s = state(session);
    if (session.browser) |browser| {
        browser.removeListener(documentStartListener(session));
        if (s.says_downloads) if (browser.scope.existing(DownloadStore)) |store| store.forget(downloadClient(session));
    }
    for (s.scripts.items) |script| freeScript(session.allocator, script);
    s.scripts.deinit(session.allocator);
    s.started.deinit(session.allocator);
    s.scheduled.deinit(session.allocator);
    for (s.pending.items) |pending| pending.reply.drop();
    s.pending.deinit(session.allocator);
    for (s.pictures.items) |wait| {
        wait.coming.drop();
        wait.reply.drop();
        session.allocator.destroy(wait);
    }
    s.pictures.deinit(session.allocator);
    printing.sessionEnded(session, &s.prints);
    endCast(session);
    for (s.deferred.items) |d| session.allocator.free(d.url);
    s.deferred.deinit(session.allocator);
    for ([_]?[]u8{ s.script_on_next_load, s.script_on_load }) |script| if (script) |source| session.allocator.free(source);
    s.bypass_csp = false;
    countBypass(session);
    s.* = .{};
}

fn freeScript(allocator: Allocator, script: Script) void {
    allocator.free(script.source);
    if (script.world_name) |name| allocator.free(name);
}

// ============================================================================
// Commands
// ============================================================================

pub fn enable(session: *PageSession, params: P.enable.Params) !P.enable.Result {
    _ = params;
    state(session).enabled = true;
    countBypass(session);
    return .{};
}

pub fn disable(session: *PageSession, params: P.disable.Params) !P.disable.Result {
    _ = params;
    const s = state(session);
    s.enabled = false;
    session.disables_page.store(false, .release);
    s.lifecycle_events = false;
    s.intercept_file_chooser = false;
    s.intercept_file_chooser_cancel = false;
    s.bypass_csp = false;
    countBypass(session);
    endCast(session);
    return .{};
}

/// The tab's pages from the next on have no Content Security Policy, whatever their
/// responses and `<meta>` elements say, while a session asks for it: Playwright's
/// `bypassCSP`, Puppeteer's `setBypassCSP()` (GitHub #1001).
pub fn setBypassCSP(session: *PageSession, params: P.setBypassCSP.Params) !P.setBypassCSP.Result {
    state(session).bypass_csp = params.enabled;
    countBypass(session);
    return .{};
}

/// Tell the session's tab whether the session bypasses its pages' policies: it has
/// asked for it, and its Page domain is enabled (Chrome's PageHandler::ShouldBypassCSP).
fn countBypass(session: *PageSession) void {
    const s = state(session);
    const does = s.enabled and s.bypass_csp;
    if (does == s.bypasses) return;
    const tab = frames.navigable(session, session.tab) orelse return;
    s.bypasses = does;
    const count = &tab.getTop().host_overrides.csp_bypasses;
    if (does) count.* += 1 else count.* -= 1;
}

/// Page.setInterceptFileChooserDialog (Blink's InspectorPageAgent::
/// setInterceptFileChooserDialog): intercept `<input type="file">` pickers
/// on this session's tab and emit Page.fileChooserOpened instead.
pub fn setInterceptFileChooserDialog(session: *PageSession, params: P.setInterceptFileChooserDialog.Params) !P.setInterceptFileChooserDialog.Result {
    const s = state(session);
    s.intercept_file_chooser = params.enabled;
    s.intercept_file_chooser_cancel = if (params.enabled) (params.cancel orelse false) else false;
    return .{};
}

/// The tab's frames (InspectorPageAgent::getFrameTree).
pub fn getFrameTree(session: *PageSession, params: P.getFrameTree.Params, reply: Reply(P.getFrameTree)) !void {
    _ = params;
    const top = frames.navigable(session, session.tab) orelse return session.fail("No frame for given id found");
    var arena_state = std.heap.ArenaAllocator.init(session.allocator);
    defer arena_state.deinit();
    const tree = try frames.tree(session, arena_state.allocator(), top);
    reply.ok(.{ .frameTree = tree });
}

/// Lifecycle events on or off; turned on, each frame's current document's
/// lifecycle so far is replayed (Blink's setLifecycleEventsEnabled: commit,
/// DOMContentLoaded, load, networkAlmostIdle, networkIdle - each that has
/// happened).
pub fn setLifecycleEventsEnabled(session: *PageSession, params: P.setLifecycleEventsEnabled.Params) !P.setLifecycleEventsEnabled.Result {
    state(session).lifecycle_events = params.enabled;
    if (!params.enabled) return .{};
    const top = frames.navigable(session, session.tab) orelse return .{};
    replayLifecycle(session, top);
    return .{};
}

/// Whether the session's tab, which a page opened, has shown no page yet.
fn isNewTab(session: *const PageSession) bool {
    return frames.isNew(frames.navigable(session, session.tab) orelse return false);
}

fn replayLifecycle(session: *PageSession, bc: *frames.BrowsingContext) void {
    if (frames.isNew(bc)) return emitLifecycle(session, bc, "commit");
    if (frames.documentOf(bc)) |document| {
        const ready = interfaces.Document.get_readyState(document) catch ._loading_;
        emitLifecycle(session, bc, "commit");
        if (ready != ._loading_) emitLifecycle(session, bc, "DOMContentLoaded");
        if (ready == ._complete_) emitLifecycle(session, bc, "load");
        // The idleness reached so far: Blink's replay reads the frame's
        // IdlenessDetector - GetNetworkAlmostIdleTime / GetNetworkIdleTime,
        // the quiet periods' start times, set as each quiet begins (before
        // its event fires) - here the engine's (Browser.networkQuietStarts;
        // GitHub #529). A document past its DOMContentLoaded whose detector
        // never started - one that fires no DOMContentLoaded, a frame's
        // initial about:blank - starts one now (IdlenessDetector::
        // StartIfNeeded, as Crane's DevTools always did).
        if (ready != ._loading_) if (session.browser) |b| {
            b.requestNetworkIdle(bc.id);
            if (b.networkQuietStarts(bc.id)) |starts| {
                if (starts.almost_idle) |at| emitLifecycleAt(session, bc, "networkAlmostIdle", at);
                if (starts.idle) |at| emitLifecycleAt(session, bc, "networkIdle", at);
            }
        };
    }
    for (bc.children.items) |child| {
        if (child.is_closed or child.active_window == null) continue;
        replayLifecycle(session, child);
    }
}

fn emitLifecycle(session: *PageSession, bc: *frames.BrowsingContext, name: []const u8) void {
    emitLifecycleTimed(session, bc, name, frames.monotonicSeconds());
}

/// A lifecycle event stamped with the monotonic moment `at_ns`.
fn emitLifecycleAt(session: *PageSession, bc: *frames.BrowsingContext, name: []const u8, at_ns: i64) void {
    emitLifecycleTimed(session, bc, name, @as(f64, @floatFromInt(at_ns)) / std.time.ns_per_s);
}

fn emitLifecycleTimed(session: *PageSession, bc: *frames.BrowsingContext, name: []const u8, timestamp: f64) void {
    const frame_id = session.frameId(bc.id);
    const loader = if (frames.of(session.browser.?)) |f| f.loaderOf(bc) else 0;
    const loader_id = frames.loaderToken(session, loader);
    session.emit(P.lifecycleEvent, .{
        .frameId = frame_id.slice(),
        .loaderId = loader_id.slice(),
        .name = name,
        .timestamp = timestamp,
    });
}

/// A milestone of the Browser's navigables, whether or not a session
/// listens (BrowserSide.fanOutNavigation, before the sessions' handlers).
/// A frame's network idleness is the engine's: its detector runs whether or
/// not DevTools listens (src/browser/network_idleness.zig; GitHub #529),
/// and its milestones reach the sessions as any other (`onMilestone`).
pub fn onBrowserMilestone(side: *BrowserSide, milestone: *const frames.Milestone) void {
    // A served tab with no session keeps its contexts known, as Chrome's
    // inspector does, and what a page left there goes with the page
    // (contexts.zig onServedMilestone).
    contexts.onServedMilestone(side, milestone);
    noteNavigationInFlight(side, milestone);
    switch (milestone.event) {
        .started => side.loading.navigables.put(side.allocator, milestone.navigable_id, {}) catch {},
        .same_document => if (side.browser) |b| if (frames.of(b)) |records| {
            side.loading.within = records.synthetic();
        },
        else => {},
    }
}

/// `onBrowserMilestone`, once every session has heard it.
pub fn onBrowserMilestoneTold(side: *BrowserSide, milestone: *const frames.Milestone) void {
    const navigable = milestone.navigable_id;
    switch (milestone.event) {
        // A page that the back/forward cache shows again loads nothing.
        .committed => |committed| {
            if (committed.restored) side.loading.end(navigable);
            @import("runtime.zig").arrived(side, navigable);
        },
        .aborted => @import("runtime.zig").arrived(side, navigable),
        .ready_to_commit => |ready| if (ready.outcome == .no_document or ready.outcome == .download) @import("runtime.zig").arrived(side, navigable),
        // Its document's load may be over already: the interception is what
        // the navigable loads now.
        .same_document => |same| if (same.kind == .intercept) side.loading.navigables.put(side.allocator, navigable, {}) catch {},
        .stopped_loading, .navigable_destroyed => {
            side.loading.end(navigable);
            for (side.sessions.items) |session| if (session.tab == navigable) document_watch.stoppedLoading(session);
        },
        else => {},
    }
}

/// A Browser becomes served: its navigables that load already.
pub fn onServed(side: *BrowserSide) void {
    const browser = side.browser orelse return;
    const navigables = @import("dom").browser_state.existingNavigablesIn(browser.scope) orelse return;
    for (navigables.contexts()) |bc| {
        if (bc.is_closed or bc.active_window == null) continue;
        const document = frames.documentOf(bc) orelse continue;
        const loaded = (interfaces.Document.get_readyState(document) catch continue) == ._complete_;
        if (loaded and !@import("dom").content_navigables.isNavigating(document)) continue;
        side.loading.navigables.put(side.allocator, bc.id, {}) catch {};
    }
}

/// Which of a Browser's navigables load now: each is between its
/// Page.frameStartedLoading and its frameStoppedLoading, as Chrome's
/// FrameTreeNode::IsLoading has it (PageHandler::DidChangeFrameLoadingState).
/// Not every document that loads is one: what document.open() writes has a
/// load event and no such events.
pub const Loading = struct {
    navigables: std.AutoArrayHashMapUnmanaged(u64, void) = .empty,
    /// The loader id of the same-document navigation that the sessions hear
    /// of now, when it has one of its own (`emitWithinDocument`).
    within: u64 = 0,

    fn end(self: *Loading, navigable: u64) void {
        _ = self.navigables.swapRemove(navigable);
    }

    pub fn deinit(self: *Loading, allocator: Allocator) void {
        self.navigables.deinit(allocator);
        self.* = .{};
    }
};

pub fn isLoading(session: *const PageSession, navigable: u64) bool {
    const side = session.side orelse return false;
    return side.loading.navigables.contains(navigable);
}

/// The Browser's record of the tabs' cross-document navigations in flight
/// (BrowserSide.navigations), whose sessions hold the commands the page
/// answers (held_commands.zig): from a navigation's request start until its
/// commit or its end without one reaches the sessions' channel
/// (`NavigationEnd`), or its tab goes. Chrome keeps it on the page's agent
/// host, for its frame only (RenderFrameDevToolsAgentHost::
/// DidStartNavigation returns for another frame tree node's navigation):
/// a frame's navigation holds nothing. When a tab's last one ends, its
/// sessions' held commands go, from a session message of their own
/// (PageSession.scheduleRelease) - after the commit, in the new document.
///
/// The start is recorded here, on the Browser's thread, when the request
/// starts. A command posted before it that the thread reaches after it is
/// held, and runs in the new document. Chrome decides at the command's
/// arrival on its UI thread, so it would send such a command to the
/// document being replaced. Holding it is the safe side: no command runs in
/// a document that is going. Page.navigate's own turn runs the session's
/// earlier messages first (host_bridge.postSessionMessageUrgent), so a
/// navigation CDP starts is exact. Only one the page starts itself can meet
/// the difference (docs/deviations.md). The end goes through the channel,
/// as Chrome orders it (held_commands.InFlight; GH #613).
fn noteNavigationInFlight(side: *BrowserSide, milestone: *const frames.Milestone) void {
    const navigable = milestone.navigable_id;
    switch (milestone.event) {
        .request_started => {
            const b = side.browser orelse return;
            if (!frames.isTab(b.scope, navigable)) return;
            side.navigations.begin(side.allocator, navigable, milestone.navigation_id) catch {
                log.warn("out of memory: the commands of tab {d} are not held for its navigation", .{navigable});
            };
        },
        .committed => if (milestone.navigation_id != 0) NavigationEnd.post(side, navigable, milestone.navigation_id),
        .aborted => NavigationEnd.post(side, navigable, milestone.navigation_id),
        .navigable_destroyed => side.navigations.forget(navigable),
        else => {},
    }
}

/// A tab's navigation ended on the Browser's thread: its end reaches the
/// sessions in their channel, behind every message posted to them before it
/// (held_commands.InFlight says why). Until it runs, the tab holds: a
/// command that came before the end is held, and a detach that came before
/// it drops what its session held. When it runs, the navigation leaves the
/// record and, if it was the tab's last, the sessions' held commands go.
///
/// It holds the record (`BrowserSide.retain`) until it has run or been
/// dropped, as every task posted to the Browser's thread that names the
/// record does (GH #199) - though the Browser's own thread posts it. The
/// channel is shared: the server's stop queues the record's uninstall in it
/// (browser_side.uninstallAndWaitAborting) and lets go of the record once
/// that has run (Server.freeContext), while the embedder's Browser runs on.
/// A navigation that ends between the uninstall's post and its run queues
/// its end behind it, so the end runs - or, when the Browser ends first, is
/// dropped - after the server let go. Unheld, it read the freed record's
/// allocator to free itself (GH #634). Chrome posts no such task: the
/// navigation's end reaches the sessions on the UI thread at once
/// (RenderFrameDevToolsAgentHost::DidFinishNavigation calls each session's
/// ResumeSendingMessagesToAgent, and the held messages live in the
/// session's own pending_messages_, freed with it), and where its record
/// may end within a call it holds it (`protect = this`, a scoped_refptr;
/// content/browser/devtools/render_frame_devtools_agent_host.cc, chromium
/// df2800ae4ad8). Gecko's posted debugger runnables hold their record the
/// same way (dom/workers/WorkerDebugger.cpp PostDebuggerMessageRunnable's
/// nsMainThreadPtrHandle<WorkerDebugger>, firefox 59ad67f0633a); WebKit's
/// carry only a copy of their message and find the controller when they
/// run (Source/WebCore/workers/WorkerInspectorProxy.cpp
/// sendMessageToWorkerInspectorController, WebKit 5dcdbdf5bfac). Crane's
/// end holds the record, as Chrome's and Gecko's do: a copy would not do,
/// since it needs the record's navigations and sessions when it runs, and
/// the record's `uninstalled` says they are gone.
///
/// The document that has come may stand in a dialog by then, which its first
/// script opened: that does not hold up the end, and what needs nothing of the
/// page is answered beside the dialog (`Server.goesBesideDialogs`; GitHub
/// #1951). A command that was posted before the end is overtaken there: it runs
/// in the document that has come, once the dialog is answered, as it would held.
const NavigationEnd = struct {
    /// Held: `retain` at the post, `release` once run or dropped.
    side: *BrowserSide,
    navigable: u64,
    navigation_id: u64,

    fn post(side: *BrowserSide, navigable: u64, navigation_id: u64) void {
        if (!side.navigations.markEnded(navigable, navigation_id)) return;
        const task = side.allocator.create(NavigationEnd) catch {
            // No memory for the task: the end goes now, as it would at the
            // front of the channel.
            log.warn("out of memory: tab {d}'s navigation ends ahead of its sessions' queued commands", .{navigable});
            return endNow(side, navigable, navigation_id);
        };
        task.* = .{ .side = side.retain(), .navigable = navigable, .navigation_id = navigation_id };
        // Refused, the Browser ends: `drop` ran and let go of the record.
        _ = host_bridge.postSessionMessageBesideDialogs(side.host, task, run, drop, host_bridge.always);
    }

    fn run(context: ?*anyopaque, browser: *host_bridge.Browser) void {
        _ = browser;
        const task: *NavigationEnd = @ptrCast(@alignCast(context.?));
        const side = task.side;
        const navigable = task.navigable;
        const navigation_id = task.navigation_id;
        // The task goes before the record it is allocated from may.
        side.allocator.destroy(task);
        defer side.release();
        // The record stopped listening (a crash, the server's uninstall): no
        // session is left to release.
        if (side.uninstalled) return;
        endNow(side, navigable, navigation_id);
    }

    fn drop(context: ?*anyopaque) void {
        const task: *NavigationEnd = @ptrCast(@alignCast(context.?));
        const side = task.side;
        side.allocator.destroy(task);
        side.release();
    }

    fn endNow(side: *BrowserSide, navigable: u64, navigation_id: u64) void {
        if (!side.navigations.end(navigable, navigation_id)) return;
        for (side.sessions.items) |session| {
            if (session.tab == navigable) session.scheduleRelease();
        }
    }
};

/// A script to run in every new document of the tab, in its main world or
/// in the world `worldName` (made for each document that needs it), before
/// any of the document's own scripts (Blink's InspectorPageAgent::
/// DidCreateMainWorldContext); `runImmediately` also runs it now in each
/// frame's current document.
pub fn addScriptToEvaluateOnNewDocument(session: *PageSession, params: P.addScriptToEvaluateOnNewDocument.Params, reply: Reply(P.addScriptToEvaluateOnNewDocument)) !void {
    const s = state(session);
    const source = try session.allocator.dupe(u8, params.source);
    errdefer session.allocator.free(source);
    const world_name: ?[]u8 = if (params.worldName) |name| (if (name.len > 0) try session.allocator.dupe(u8, name) else null) else null;
    errdefer if (world_name) |name| session.allocator.free(name);
    const identifier = s.next_script;
    try s.scripts.append(session.allocator, .{ .identifier = identifier, .source = source, .world_name = world_name });
    s.next_script += 1;
    var buffer: [24]u8 = undefined;
    const text = std.fmt.bufPrint(&buffer, "{d}", .{identifier}) catch unreachable;
    session.beforeAnswer(P.addScriptToEvaluateOnNewDocument.method);
    reply.ok(.{ .identifier = text });
    if (params.runImmediately orelse false) {
        runScriptInTree(session, session.tab, identifier);
    }
}

pub fn removeScriptToEvaluateOnNewDocument(session: *PageSession, params: P.removeScriptToEvaluateOnNewDocument.Params) !P.removeScriptToEvaluateOnNewDocument.Result {
    const s = state(session);
    const identifier = std.fmt.parseInt(u64, params.identifier, 10) catch return session.fail("Script not found");
    for (s.scripts.items, 0..) |script, i| {
        if (script.identifier != identifier) continue;
        freeScript(session.allocator, s.scripts.orderedRemove(i));
        return .{};
    }
    return session.fail("Script not found");
}

/// The frame's world named `worldName` - made the first time the name is
/// asked for in the frame, kept across its navigations (Blink's
/// InspectorPageAgent::EnsureDOMWrapperWorld; browser.isolated_worlds) -
/// realized for the frame's current document, and its execution context id.
pub fn createIsolatedWorld(session: *PageSession, params: P.createIsolatedWorld.Params) !P.createIsolatedWorld.Result {
    const bc = frames.frameNamed(session, params.frameId) orelse return session.fail("No frame for given id found");
    if (frames.mainRealmOf(bc) == null) return session.fail("No frame for given id found");
    // A session targeting a frame on its initial about:blank: its main world
    // is announced first, if it was not (a lazy context, as Blink's).
    if (bc.inspector_unheard) {
        bc.inspector_unheard = false;
        contexts.registerNavigable(session, bc);
    }
    const id = contexts.worldContext(session, bc, params.worldName orelse "", params.grantUniveralAccess orelse false) orelse
        return session.fail("Could not create isolated world");
    return .{ .executionContextId = id };
}

/// A report of the type "test" for the tab's main frame: Reporting 7.1, as WebDriver's command of it
/// makes one.
pub fn generateTestReport(session: *PageSession, params: P.generateTestReport.Params) !P.generateTestReport.Result {
    const bc = frames.frameNamed(session, null) orelse return session.fail("No frame for given id found");
    const window = frames.windowOf(bc) orelse return session.fail("No frame for given id found");
    try @import("dom").reporting.generateTest(window, params.message, params.group);
    return .{};
}

/// HTML navigate the frame (the tab's main frame by default) as the
/// browser's UI does, answered when the navigation is ready to commit: its
/// loaderId, or errorText for a navigation that fails or does not begin,
/// isDownload for one handed to a download; at once, with no loaderId, for a
/// navigation that stays in the document (Chrome's same-document navigation).
pub fn navigate(session: *PageSession, params: P.navigate.Params, reply: Reply(P.navigate)) !void {
    const browser = session.browser orelse return session.fail("No frame for given id found");
    const bc = frames.frameNamed(session, params.frameId) orelse return session.fail("No frame with given id found");
    const navigable = bc.id;
    // Chrome's PageHandler::Navigate maps transitionType to a page
    // transition (absent: typed); a main frame must commit a main-frame
    // one, so a subframe type is refused there (Chromium 8c826ff54421,
    // 2026-12-07, "Reject subframe transitionType for main frames in
    // Page.navigate": Chrome 160 answered and never committed - the newer
    // Chrome is followed, [ruling cdp450-2]). A frame's own step takes its
    // top-level step's transition whatever is named.
    const transition = pageTransitionOf(params.transitionType);
    if (bc.parent == null and transition == null) return session.failWithCode(.invalid_params, "Subframe transitionType cannot be used for a main frame");
    const s = state(session);
    // A same-document navigation's events wait until the answer has gone.
    s.navigating = true;
    defer {
        s.navigating = false;
        flushDeferred(session);
    }
    const outcome = browser.navigateNavigable(navigable, params.url, .{
        .referrer = params.referrer,
        .referrer_policy = referrerPolicyOf(params.referrerPolicy),
        .transition = transition,
    }) catch |err| switch (err) {
        error.InvalidUrl => return session.fail("Cannot navigate to invalid URL"),
        error.NoSuchTab => return session.fail("No frame with given id found"),
        else => return err,
    };
    const frame_id = session.frameId(navigable);
    switch (outcome) {
        .started => |navigation_id| {
            try s.pending.append(session.allocator, .{ .navigation_id = navigation_id, .navigable = navigable, .reply = reply });
            // That call asks the page whether it may be left: the navigation may have ended in it - its user stays, another has taken its
            // place, its frame has gone - when none of the waiting ones was it yet (GitHub #1864).
            if (!browser.hasNavigation(navigation_id)) return answerPending(session, navigation_id, .network_error, "net::ERR_ABORTED");
            if (navigable == session.tab) leaveBreakpoint(session);
        },
        .same_document => reply.ok(.{ .frameId = frame_id.slice() }),
        // Refused, or a javascript: address's (Chrome 160 answers those so whatever the script
        // does): a client must not take it for one that has gone through.
        .none => reply.ok(.{ .frameId = frame_id.slice(), .errorText = "net::ERR_ABORTED" }),
    }
}

/// The tab is on its way to another document, which its client has asked for. A script that stands at a breakpoint below this keeps nothing
/// from coming: it goes on (GitHub #1266).
fn leaveBreakpoint(session: *PageSession) void {
    const browser = session.browser orelse return;
    if (host_bridge.standsAtBreakpoint(browser, session.tab)) @import("runtime.zig").leaveBreakpoint(session.side.?, session.tab);
}

/// The navigatedWithinDocument events a Page.navigate held, after its answer.
fn flushDeferred(session: *PageSession) void {
    const s = state(session);
    for (s.deferred.items) |d| {
        defer session.allocator.free(d.url);
        if (s.enabled) endWithinDocument(session, d.navigable, d.url, d.kind, d.stops);
    }
    s.deferred.clearRetainingCapacity();
}

/// A navigation inside the document of `navigable`, as Chrome tells it
/// (Chrome 160, wpt-results/lanes/str652/old3-evidence/chrome160-kinds.txt):
/// one that starts in the browser - a traversal, or Page.navigate to a
/// fragment - has a frameStartedNavigating with a loader id of its own, and
/// each is something that the frame loads for as long as it takes, unless it
/// loads already.
fn emitWithinDocument(session: *PageSession, navigable: u64, same: anytype) void {
    const s = state(session);
    const frame_id = session.frameId(navigable);
    if (same.traverses or same.initiator == .browser_ui) {
        const loader_id = frames.loaderToken(session, session.side.?.loading.within);
        session.emit(P.frameStartedNavigating, .{
            .frameId = frame_id.slice(),
            .url = same.url,
            .loaderId = loader_id.slice(),
            .navigationType = if (same.traverses) .historySameDocument else .sameDocument,
        });
    }
    const starts = !isLoading(session, navigable);
    if (starts) session.emit(P.frameStartedLoading, .{ .frameId = frame_id.slice() });
    // What the navigation API intercepted goes on (`stopped_loading`). Chrome
    // sends its start a second time after navigatedWithinDocument, and one
    // stop; here a start has its stop ([ruling str652-57], docs/deviations.md).
    const stops = starts and same.kind != .intercept;
    if (s.navigating) {
        // This session's Page.navigate made it: the rest after its answer.
        const url = session.allocator.dupe(u8, same.url) catch return;
        s.deferred.append(session.allocator, .{ .navigable = navigable, .url = url, .kind = same.kind, .stops = stops }) catch session.allocator.free(url);
        return;
    }
    endWithinDocument(session, navigable, same.url, same.kind, stops);
}

fn endWithinDocument(session: *PageSession, navigable: u64, url: []const u8, kind: @import("html").navigation.observer.SameDocumentKind, stops: bool) void {
    const frame_id = session.frameId(navigable);
    session.emit(P.navigatedWithinDocument, .{
        .frameId = frame_id.slice(),
        .url = url,
        .navigationType = switch (kind) {
            // A traversal's too, to whatever kind of entry (Chrome).
            .fragment, .traverse => .fragment,
            .push, .replace, .open => .historyApi,
            .intercept => .other,
        },
    });
    if (stops) session.emit(P.frameStoppedLoading, .{ .frameId = frame_id.slice() });
}

/// The page transition Page.navigate's `transitionType` names for the
/// browser's record of the history step (PageHandler::Navigate, Chromium
/// 5a8465c2f0d8): absent and `other` are typed; `address_bar` is
/// PAGE_TRANSITION_FROM_ADDRESS_BAR, a qualifier, whose core type is LINK;
/// the rest name their own core type. Null for a subframe type, which no
/// top-level step takes.
fn pageTransitionOf(transition_type: ?P.TransitionType) ?host_bridge.Browser.PageTransition {
    const given = transition_type orelse return .typed;
    return switch (given) {
        .link, .address_bar => .link,
        .typed, .other => .typed,
        .auto_bookmark => .auto_bookmark,
        .generated => .generated,
        .auto_toplevel => .auto_toplevel,
        .form_submit => .form_submit,
        .reload => .reload,
        .keyword => .keyword,
        .keyword_generated => .keyword_generated,
        .auto_subframe, .manual_subframe => null,
    };
}

/// The browser's record of a history step's transition as CDP names it
/// (TransitionTypeName in page_handler.cc: the core type).
pub fn transitionTypeOf(transition: host_bridge.Browser.PageTransition) P.TransitionType {
    return switch (transition) {
        .link => .link,
        .typed => .typed,
        .auto_bookmark => .auto_bookmark,
        .generated => .generated,
        .auto_toplevel => .auto_toplevel,
        .form_submit => .form_submit,
        .reload => .reload,
        .keyword => .keyword,
        .keyword_generated => .keyword_generated,
    };
}

/// CDP's ReferrerPolicy as Fetch's.
fn referrerPolicyOf(policy: ?P.ReferrerPolicy) @import("fetch").internal.ReferrerPolicy {
    const given = policy orelse return .empty;
    return switch (given) {
        .noReferrer => .no_referrer,
        .noReferrerWhenDowngrade => .no_referrer_when_downgrade,
        .origin => .origin,
        .originWhenCrossOrigin => .origin_when_cross_origin,
        .sameOrigin => .same_origin,
        .strictOrigin => .strict_origin,
        .strictOriginWhenCrossOrigin => .strict_origin_when_cross_origin,
        .unsafeUrl => .unsafe_url,
    };
}

/// HTML "reload" of the tab as the browser's reload button does, or, with
/// `ignoreCache`, its Shift+Reload. `scriptToEvaluateOnLoad` runs in each
/// document of the page that comes, before its own scripts, and in none after
/// (Blink's InspectorPageAgent::reload, script_to_evaluate_on_load_once_).
/// `loaderId`: only while the tab shows that document.
pub fn reload(session: *PageSession, params: P.reload.Params) !P.reload.Result {
    const browser = session.browser orelse return session.fail("Not attached to an active page");
    if (params.loaderId) |given| {
        const bc = frames.navigable(session, session.tab) orelse return session.fail("Not attached to an active page");
        const records = frames.of(browser) orelse return error.OutOfMemory;
        if (!std.mem.eql(u8, given, frames.loaderToken(session, records.loaderOf(bc)).slice()))
            return session.failWithCode(.invalid_params, "Reload was discarded because the page already navigated");
    }
    const s = state(session);
    const script: ?[]u8 = if (params.scriptToEvaluateOnLoad) |source| (if (source.len > 0) try session.allocator.dupe(u8, source) else null) else null;
    if (s.script_on_next_load) |old| session.allocator.free(old);
    s.script_on_next_load = script;
    browser.reloadTraversableWith(session.tab, .{ .ignore_cache = params.ignoreCache orelse false }) catch return session.fail("Not attached to an active page");
    leaveBreakpoint(session);
    return .{};
}

/// Of a tab that was not made when the client asked; the server answers it otherwise
/// (Server.handleMessage).
pub fn stopLoading(session: *PageSession, params: P.stopLoading.Params) !P.stopLoading.Result {
    _ = params;
    const browser = session.browser orelse return .{};
    @import("../browser_target.zig").StopLoadingTask.carryOut(session.side.?, browser, session.tab);
    return .{};
}

/// Chrome's PageHandler::GetNavigationHistory
/// (content/browser/devtools/protocol/page_handler.cc): the tab's
/// NavigationController entries - here, each step of the traversable's
/// joint session history with the browser's record of it
/// (Browser.navigationHistory; joint_history.NavigationEntryRecord) - and
/// the current one's index.
pub fn getNavigationHistory(session: *PageSession, params: P.getNavigationHistory.Params) !P.getNavigationHistory.Result {
    _ = params;
    const browser = session.browser orelse return session.fail("Not attached to an active page");
    const arena = session.arena.?;
    const history = browser.navigationHistory(session.tab, arena) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return session.fail("Not attached to an active page"),
    };
    const entries = try arena.alloc(P.NavigationEntry, history.entries.len);
    for (history.entries, entries) |e, *out| out.* = .{
        .id = @intCast(e.id),
        .url = e.url,
        .userTypedURL = e.user_typed_url,
        .title = e.title,
        .transitionType = transitionTypeOf(e.transition),
    };
    return .{ .currentIndex = @intCast(history.current), .entries = entries };
}

/// Chrome's PageHandler::NavigateToHistoryEntry: the entry with that id,
/// gone to as NavigationController::GoToIndex goes, in place of whatever is
/// on its way (Browser.traverseHistoryToEntry); the page that is shown stays,
/// and stops loading (NavigateToExistingPendingEntry drops a navigation to the
/// last committed entry). InvalidParams "No entry with passed id" when the tab
/// has none.
pub fn navigateToHistoryEntry(session: *PageSession, params: P.navigateToHistoryEntry.Params) !P.navigateToHistoryEntry.Result {
    const browser = session.browser orelse return session.fail("Not attached to an active page");
    const entry = std.math.cast(u64, params.entryId) orelse return session.failWithCode(.invalid_params, "No entry with passed id");
    const known = browser.traverseHistoryToEntry(session.tab, entry) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return session.fail("Not attached to an active page"),
    };
    if (!known) return session.failWithCode(.invalid_params, "No entry with passed id");
    if (browser.isOfAnotherDocument(session.tab, entry)) leaveBreakpoint(session);
    return .{};
}

/// Chrome's PageHandler::ResetNavigationHistory: every entry but the
/// committed one goes (NavigationController::PruneAllButLastCommitted;
/// Browser.pruneNavigationHistory), or "History cannot be pruned" when it
/// cannot now.
pub fn resetNavigationHistory(session: *PageSession, params: P.resetNavigationHistory.Params) !P.resetNavigationHistory.Result {
    _ = params;
    const browser = session.browser orelse return session.fail("Not attached to an active page");
    const pruned = browser.pruneNavigationHistory(session.tab) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return session.fail("Not attached to an active page"),
    };
    if (!pruned) return session.fail("History cannot be pruned");
    return .{};
}

/// Close the tab, prompting to unload (Chrome: Page.close runs beforeunload,
/// where Target.closeTarget does not). It is answered at once, and what comes of
/// it after: the page's dialog, which the client answers when its command is done,
/// and the tab's end or its stay (GitHub #1309; Chrome's PageHandler::Close starts
/// the unload and returns). The browser's own thread answers it as a rule, whatever the page's
/// does (Server.closePage): this is for a tab that was not made yet when it was sent.
pub fn close(session: *PageSession, params: P.close.Params) !P.close.Result {
    _ = params;
    if (session.browser == null) return .{};
    @import("../browser_target.zig").CloseTabTask.ask(session.side.?, session.tab, null);
    return .{};
}

pub fn bringToFront(session: *PageSession, params: P.bringToFront.Params) !P.bringToFront.Result {
    _ = params;
    const browser = session.browser orelse return .{};
    // The page hears of its focus: not while a script of it stands in a dialog.
    if (browser.scope.existing(runtime.BrowserPause)) |pause| if (pause.isPaused()) {
        @import("../browser_target.zig").ActivateTabTask.post(session.side.?, session.tab);
        return .{};
    };
    host_bridge.activateTab(browser, session.tab) catch {};
    return .{};
}

/// Replace the frame's document's content: document.open(), write(html),
/// close() on it, in its realm (Blink's Document::SetContent, which the
/// DevTools agent calls for setDocumentContent).
pub fn setDocumentContent(session: *PageSession, params: P.setDocumentContent.Params) !P.setDocumentContent.Result {
    const bc = frames.frameNamed(session, params.frameId) orelse return session.fail("No frame for given id found");
    const document = frames.documentOf(bc) orelse return session.fail("No Document instance to set HTML for");
    var call: SetContent = .{ .document = document, .html = params.html };
    engine.runInRealm(document.ctx, SetContent.steps, &call) catch return session.fail("No Document instance to set HTML for");
    if (call.failed) return session.fail("No Document instance to set HTML for");
    return .{};
}

const SetContent = struct {
    document: *runtime.Instance,
    html: []const u8,
    failed: bool = false,

    fn steps(data: ?*anyopaque) void {
        const self: *SetContent = @ptrCast(@alignCast(data.?));
        const Document = interfaces.Document;
        // open()'s two optional arguments, not passed; write()'s one string.
        const OptString = @typeInfo(@TypeOf(Document.call_open)).@"fn".param_types[1].?;
        const WriteText = @typeInfo(@typeInfo(@TypeOf(Document.call_write)).@"fn".param_types[1].?).pointer.child;
        _ = Document.call_open(self.document, OptString.notPassed(), OptString.notPassed()) catch {
            self.failed = true;
            return;
        };
        const text = [_]WriteText{.{ .domstring = runtime.DOMString.initInterned(self.html) }};
        Document.call_write(self.document, &text) catch {
            self.failed = true;
        };
        Document.call_close(self.document) catch {
            self.failed = true;
        };
    }
};

/// Fonts are the renderer's: with none there is no font family to set
/// (acknowledged, design 1.4 "A"; Playwright sends it only for a UA naming
/// "Headless").
pub fn setFontFamilies(session: *PageSession, params: P.setFontFamilies.Params) !P.setFontFamilies.Result {
    _ = session;
    _ = params;
    return .{};
}

pub fn setFontSizes(session: *PageSession, params: P.setFontSizes.Params) !P.setFontSizes.Result {
    _ = session;
    _ = params;
    return .{};
}

/// The viewports: as large as the page itself says (innerWidth, innerHeight: a
/// size that a client gave it, the platform's window, or the one that a page has
/// with neither), where the page is scrolled to; and the size of what can be
/// scrolled, which is never smaller than the viewport (Blink's
/// InspectorPageAgent::getLayoutMetrics). With no layout, the page is at its
/// start and no larger than the viewport.
pub fn getLayoutMetrics(session: *PageSession, params: P.getLayoutMetrics.Params) !P.getLayoutMetrics.Result {
    _ = params;
    if (frames.navigable(session, session.tab) == null) return session.fail("No frame for given id found");
    const m = metricsOf(@import("dom.zig").topDocument(session));
    const width = std.math.lossyCast(i64, @round(m.width));
    const height = std.math.lossyCast(i64, @round(m.height));
    const content: protocol.DOM.Rect = .{ .x = 0, .y = 0, .width = m.page_width, .height = m.page_height };
    const layout: P.LayoutViewport = .{ .pageX = std.math.lossyCast(i64, @round(m.x)), .pageY = std.math.lossyCast(i64, @round(m.y)), .clientWidth = width, .clientHeight = height };
    const seen = visualViewport(session, .{ .width = m.width, .height = m.height, .scale = 1 });
    const visual: P.VisualViewport = .{ .offsetX = 0, .offsetY = 0, .pageX = m.x, .pageY = m.y, .clientWidth = seen.width, .clientHeight = seen.height, .scale = seen.scale, .zoom = 1 };
    return .{ .layoutViewport = layout, .visualViewport = visual, .contentSize = content, .cssLayoutViewport = layout, .cssVisualViewport = visual, .cssContentSize = content };
}

/// In CSS pixels: a page's viewport, how far it is scrolled, and the whole page, which is no smaller.
const Metrics = struct { width: f64, height: f64, x: f64 = 0, y: f64 = 0, page_width: f64, page_height: f64 };

fn metricsOf(shown: ?*runtime.Instance) Metrics {
    const html = @import("html");
    const w, const h = (if (shown) |document| html.visible_area.viewportOf(document) else null) orelse .{ 0, 0 };
    var m: Metrics = .{ .width = w, .height = h, .page_width = w, .page_height = h };
    const document = shown orelse return m;
    const layout_reads = html.layout_reads;
    // The root element's scrolling area is the viewport's (CSSOM View 6).
    if (interfaces.Document.get_documentElement(document) catch null) |root| if (layout_reads.layoutBox(root)) |area| {
        m.page_width = @max(w, @round(area.scroll_width));
        m.page_height = @max(h, @round(area.scroll_height));
    };
    if (layout_reads.viewportScrollPosition(document)) |at| {
        m.x = at.x;
        m.y = at.y;
    }
    return m;
}

/// What of the tab's page is seen: `whole`, its layout viewport, but on a phone that a
/// client has it emulate, which shows it larger or smaller (html.window.viewport_tag).
fn visualViewport(session: *PageSession, whole: @import("html").window.viewport_tag.Layout) @import("html").window.viewport_tag.Layout {
    const bc = frames.navigable(session, session.tab) orelse return whole;
    const phone = bc.phone orelse return whole;
    const size = phone.visual();
    return .{ .width = size.width, .height = size.height, .scale = phone.scale };
}

/// Chrome's kDefaultScreenshotQuality, of a JPEG and a WebP that names none or one that there is not (page_handler.cc).
const screenshot_quality = 80;

/// A picture of the page as a file (GitHub #717): what the window shows, or of a `clip`, in the coordinates of the page, or with
/// `captureBeyondViewport` the whole page. PageHandler::CaptureScreenshot, whose words and sizes these are (Chrome 160, measured:
/// wpt-results/lanes/cmds1/evidence/hunt/capture.py), but for three things:
/// - A clip has what is there, whether the window shows it or not: Chrome draws nothing outside of the window unless `captureBeyondViewport` is set.
/// - There are no scroll bars, for the page has none.
/// - A clip with a scale of 0 or less is refused; Chrome never answers.
///
/// `fromSurface` and `optimizeForSpeed` change nothing: there is one surface, and one way to make a file.
///
/// Where the page has a frame coming, the picture is that frame's.
pub fn captureScreenshot(session: *PageSession, params: P.captureScreenshot.Params, reply: Reply(P.captureScreenshot)) !void {
    const allocator = session.allocator;
    if (session.browser) |browser| wait: {
        const waiting = &session.states.Page.pictures;
        try waiting.ensureUnusedCapacity(allocator, 1);
        const wait = try allocator.create(PictureWait);
        errdefer allocator.destroy(wait);
        // (Nothing in them is the message's: numbers and names alone.)
        wait.* = .{ .session = session, .reply = reply, .params = params, .coming = undefined };
        wait.coming = try browser_page_picture.Coming.of(browser, session.tab, allocator, wait, PictureWait.over) orelse {
            allocator.destroy(wait);
            break :wait;
        };
        return waiting.appendAssumeCapacity(wait);
    }
    const data = try pictureOf(session, params);
    defer allocator.free(data);
    reply.ok(.{ .data = data });
}

/// A Page.captureScreenshot that waits for the page's next frame.
const PictureWait = struct {
    session: *PageSession,
    reply: Reply(P.captureScreenshot),
    params: P.captureScreenshot.Params,
    coming: *browser_page_picture.Coming,

    fn over(context: *anyopaque) void {
        const wait: *PictureWait = @ptrCast(@alignCast(context));
        const session = wait.session;
        const waiting = &session.states.Page.pictures;
        _ = waiting.swapRemove(std.mem.indexOfScalar(*PictureWait, waiting.items, wait).?);
        defer session.allocator.destroy(wait);
        const data = pictureOf(session, wait.params) catch |err| return switch (err) {
            error.Protocol => wait.reply.fail(@fromBackingInt(session.failure.code), session.failure.message()),
            else => wait.reply.fail(.server_error, @errorName(err)),
        };
        defer session.allocator.free(data);
        wait.reply.ok(.{ .data = data });
    }
};

/// The picture as text, OWNED by the session's allocator.
fn pictureOf(session: *PageSession, params: P.captureScreenshot.Params) ![]const u8 {
    const unable = "Unable to capture screenshot";
    const browser = session.browser orelse return session.fail(unable);
    const document = @import("dom.zig").topDocument(session) orelse return session.fail(unable);
    const m = metricsOf(document);
    const seen = seenOf(session, document);
    const device_scale = if (interfaces.Document.get_defaultView(document) catch null) |window| interfaces.Window.get_devicePixelRatio(window) catch 1 else 1;
    var scale = device_scale;
    // Of the viewport, as the picture is asked for.
    var area: platform.Rect = .{ .width = seen.width, .height = seen.height };
    if (params.clip) |clip| {
        if (!(clip.width > 0)) return session.fail("Cannot take screenshot with 0 width.");
        if (!(clip.height > 0)) return session.fail("Cannot take screenshot with 0 height.");
        if (!(clip.scale > 0)) return session.fail("Cannot take screenshot with a scale of 0.");
        area = .{ .x = clip.x - m.x, .y = clip.y - m.y, .width = clip.width, .height = clip.height };
        scale *= clip.scale;
    } else if (params.captureBeyondViewport orelse false) {
        area = .{ .x = -m.x, .y = -m.y, .width = m.page_width, .height = m.page_height };
    } else scale *= seen.scale;
    // A client's numbers are any there are: what no picture has is refused, and a place further away than any page reaches is brought nearer, to where a
    // display list's numbers (f32) still tell two pixels apart.
    const furthest = 1 << 24;
    const too_large = "The screenshot is too large for its format.";
    if (!(area.width <= furthest and area.height <= furthest)) return session.fail(too_large);
    if (!(@round(area.width * scale) * @round(area.height * scale) <= @import("html").page_picture.most_pixels)) return session.fail(too_large);
    area.x = std.math.clamp(area.x, -furthest, furthest);
    area.y = std.math.clamp(area.y, -furthest, furthest);

    const format = params.format orelse .png;
    const file = browser_page_picture.ofTraversable(browser, session.tab, session.allocator, .{
        .area = area,
        .scale = scale,
        .device_scale = device_scale,
        .background = groundOf(session),
        .mime_type = switch (format) {
            .png => "image/png",
            .jpeg => "image/jpeg",
            .webp => "image/webp",
        },
        .quality = qualityOf(params.quality),
    }) catch |err| {
        switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // Of the whole (html.page_picture.most_pixels), or of a side in a format that has a limit.
            error.TooLarge => return session.fail(too_large),
            else => log.warn("no screenshot: {t}", .{err}),
        }
        return session.fail(unable);
    };
    defer session.allocator.free(file);
    return base64Of(session.allocator, file);
}

fn base64Of(allocator: Allocator, file: []const u8) Allocator.Error![]const u8 {
    const encoder = std.base64.standard.Encoder;
    return encoder.encode(try allocator.alloc(u8, encoder.calcSize(file.len)), file);
}

/// The page on paper (printing.zig).
pub const printToPDF = printing.printToPDF;

/// 0 to 1.
fn qualityOf(asked: ?i64) f64 {
    const quality = asked orelse -1;
    return @as(f64, @floatFromInt(if (quality < 0 or quality > 100) screenshot_quality else quality)) / 100;
}

/// What is under a page that has no ground of its own, in this session's pictures.
fn groundOf(session: *const PageSession) platform.display_list.Color {
    const color = session.states.Emulation.background orelse return .white;
    return .{
        .red = @as(f32, @floatFromInt(std.math.clamp(color.r, 0, 255))) / 255,
        .green = @as(f32, @floatFromInt(std.math.clamp(color.g, 0, 255))) / 255,
        .blue = @as(f32, @floatFromInt(std.math.clamp(color.b, 0, 255))) / 255,
        .alpha = @floatCast(std.math.clamp(color.a orelse 1, 0, 1)),
    };
}

/// How far the tab's page, `document`, is scrolled, and what of it is seen: in its own pixels, each of which is shown `scale` of the window's wide.
pub const Seen = struct { x: f64, y: f64, width: f64, height: f64, scale: f64 };

pub fn seenOf(session: *PageSession, document: *runtime.Instance) Seen {
    const m = metricsOf(document);
    const seen = visualViewport(session, .{ .width = m.width, .height = m.height, .scale = 1 });
    return .{ .x = m.x, .y = m.y, .width = seen.width, .height = seen.height, .scale = seen.scale };
}

/// A picture of what the window shows, for a client that sees every frame (screencast.zig).
pub const Picture = struct {
    session: *PageSession,
    area: platform.Rect,
    list: html_picture.Picture,

    const html_picture = @import("html").page_picture;

    /// Null: there is nothing to be seen.
    pub fn of(session: *PageSession, document: *runtime.Instance, area: platform.Rect) !?Picture {
        return .{ .session = session, .area = area, .list = (try html_picture.of(document, area, session.allocator)) orelse return null };
    }

    pub fn deinit(self: *Picture) void {
        self.list.deinit();
    }

    /// `scale` pixels to one of the page's, as text; where that is less than one, the sides of its boxes are on whole ones of the page's. OWNED by the session's allocator.
    pub fn encode(self: *const Picture, scale: f64, mime_type: []const u8, quality: f64) ![]const u8 {
        const file = try browser_page_picture.encoded(&self.list, self.area, self.session.allocator, .{ .scale = scale, .device_scale = 1, .background = groundOf(self.session), .mime_type = mime_type, .quality = quality });
        defer self.session.allocator.free(file);
        return base64Of(self.session.allocator, file);
    }
};

/// The page as it changes, until `stopScreencast` (screencast.zig). PageHandler::StartScreencast, whose words these are.
pub fn startScreencast(session: *PageSession, params: P.startScreencast.Params) !P.startScreencast.Result {
    const s = state(session);
    if (s.cast != null) return session.fail("Screencast is already active");
    if (params.maxFramesInFlight) |most| if (most <= 0) return session.failWithCode(.invalid_params, "maxFramesInFlight must be a positive integer");
    if (params.everyNthFrame) |nth| if (nth <= 0) return session.failWithCode(.invalid_params, "everyNthFrame must be a positive integer");
    const document = @import("dom.zig").topDocument(session) orelse return session.fail("Internal error");
    s.casts += 1;
    session.emit(P.screencastVisibilityChanged, .{ .visible = isVisible(document) });
    s.cast = try .start(session, document, .{
        .number = s.casts,
        .is_jpeg = params.format == .jpeg,
        .quality = qualityOf(params.quality),
        .max_width = params.maxWidth orelse 0,
        .max_height = params.maxHeight orelse 0,
        .every_nth = params.everyNthFrame orelse 1,
        .most_in_flight = params.maxFramesInFlight orelse 3,
    });
    return .{};
}

pub fn stopScreencast(session: *PageSession, params: P.stopScreencast.Params) !P.stopScreencast.Result {
    _ = params;
    endCast(session);
    // (A command that begins with "stop" is taken for one that changes nothing that is kept.)
    session.changed(.Page);
    return .{};
}

/// `sessionId`: the cast's number, which each of its frames says. One that is over counts none.
pub fn screencastFrameAck(session: *PageSession, params: P.screencastFrameAck.Params) !P.screencastFrameAck.Result {
    const cast = state(session).cast orelse return .{};
    if (cast.asked.number == params.sessionId) cast.acknowledged(@import("dom.zig").topDocument(session));
    return .{};
}

fn endCast(session: *PageSession) void {
    const s = state(session);
    const cast = s.cast orelse return;
    s.cast = null;
    cast.stop(@import("dom.zig").topDocument(session));
}

fn isVisible(document: *runtime.Instance) bool {
    return (interfaces.Document.get_visibilityState(document) catch return true) == ._visible_;
}

// ============================================================================
// The navigation observer's milestones
// ============================================================================

pub fn onNavigation(session: *PageSession, milestone: *const frames.Milestone) void {
    const navigable = milestone.navigable_id;
    const s = state(session);
    switch (milestone.event) {
        // Settled replies first: they need no frame to exist any more.
        .ready_to_commit => |ready| {
            // (Who has enabled Crane's own domain hears why no page comes of a reload or of a step of the history too, which no command of Chrome's protocol says.)
            if (ready.outcome == .network_error and navigable == session.tab and session.states.Crane.webdriver.is_enabled) session.emit(@import("crane_webdriver.zig").NavigationFailed, .{ .errorText = failureOf(ready.error_text) });
            return answerPending(session, milestone.navigation_id, ready.outcome, ready.error_text);
        },
        .aborted => {
            unschedule(session, navigable, milestone.navigation_id);
            return answerPending(session, milestone.navigation_id, .network_error, "net::ERR_ABORTED");
        },
        // A page's frames go with it, and Chrome says nothing of them: its
        // frame host is gone.
        .navigable_destroyed => |gone| {
            for (s.started.items, 0..) |started, i| if (started.navigable == navigable) {
                _ = s.started.swapRemove(i);
                break;
            };
            for (s.scheduled.items, 0..) |scheduled, i| if (scheduled.navigable == navigable) {
                _ = s.scheduled.swapRemove(i);
                break;
            };
            if (s.enabled and navigable != session.tab and gone.with != session.tab and frames.inTab(session, navigable)) {
                const frame_id = session.frameId(navigable);
                if (isLoading(session, navigable)) session.emit(P.frameStoppedLoading, .{ .frameId = frame_id.slice() });
                session.emit(P.frameDetached, .{ .frameId = frame_id.slice(), .reason = .remove });
            }
            return;
        },
        // A child navigable is made before its initial about:blank, so it
        // has no Window yet for frames.inTab to find: its parent says
        // whether it is in the session's tab.
        .navigable_created => |created| {
            const parent = created.parent_id orelse return;
            if (!s.enabled or !frames.inTab(session, parent)) return;
            const frame_id = session.frameId(navigable);
            const parent_id = session.frameId(parent);
            session.emit(P.frameAttached, .{ .frameId = frame_id.slice(), .parentFrameId = parent_id.slice() });
            return;
        },
        else => {},
    }
    if (!frames.inTab(session, navigable)) return;
    const frame_id = session.frameId(navigable);
    switch (milestone.event) {
        .navigable_created => unreachable,
        .started => |started| if (s.enabled) {
            const loader_id = frames.loaderToken(session, milestone.navigation_id);
            // A frame's first navigation away from its initial about:blank
            // is Chrome's kInitialFrameNavigation (an iframe's src as it is
            // inserted: HTMLFrameOwnerElement::LoadOrRedirectSubframe), in a
            // page that a traversal loaded too. A document asks for no other
            // traversal: its History asks the browser, which starts it.
            const initial_frame = navigable != session.tab and if (frames.navigable(session, navigable)) |bc| (if (frames.documentOf(bc)) |document| @import("dom").document_lifecycle.lendsItsWindow(document) else true) else false;
            const asked = started.initiator == .document and (initial_frame or started.kind != .traverse);
            // Chrome schedules a form's once it has asked for it, and no frame's first and no
            // window.open(): those go at once.
            const schedules = asked and !initial_frame and started.reason != .window_open;
            const of_form = started.reason == .form_get or started.reason == .form_post;
            if (schedules and !of_form) schedule(session, navigable, milestone.navigation_id, started.reason, started.url);
            if (asked) session.emit(P.frameRequestedNavigation, .{
                .frameId = frame_id.slice(),
                .reason = if (initial_frame) .initialFrameNavigation else clientReason(started.reason),
                .url = started.url,
                .disposition = .currentTab,
            });
            if (schedules and of_form) schedule(session, navigable, milestone.navigation_id, started.reason, started.url);
            session.emit(P.frameStartedNavigating, .{
                .frameId = frame_id.slice(),
                .url = started.url,
                .loaderId = loader_id.slice(),
                .navigationType = if (session.browser.?.cache_reloads.covers(navigable)) .reloadBypassingCache else switch (started.kind) {
                    .navigate => .differentDocument,
                    .traverse => .historyDifferentDocument,
                    .reload => .reload,
                },
            });
            session.emit(P.frameStartedLoading, .{ .frameId = frame_id.slice() });
        },
        .refresh_scheduled => |refresh| if (s.enabled) {
            session.emit(P.frameScheduledNavigation, .{ .frameId = frame_id.slice(), .delay = @as(f64, @floatFromInt(refresh.delay_ms)) / std.time.ms_per_s, .reason = clientReason(refresh.reason), .url = refresh.url });
            s.scheduled.append(session.allocator, .{ .navigable = navigable, .navigation_id = 0 }) catch {};
        },
        .refresh_given_up => unschedule(session, navigable, 0),
        .script_address => |address| if (s.enabled) {
            schedule(session, navigable, in_the_page, address.reason, address.url);
            unschedule(session, navigable, in_the_page);
        },
        .committed => |committed| {
            const bc = frames.navigable(session, navigable) orelse return;
            // (Chrome shows each page in a widget of its own, which says so.)
            if (navigable == session.tab and s.cast != null) if (frames.documentOf(bc)) |document| session.emit(P.screencastVisibilityChanged, .{ .visible = isVisible(document) });
            unschedule(session, navigable, null);
            if (navigable == session.tab) {
                if (s.script_on_load) |old| session.allocator.free(old);
                s.script_on_load = s.script_on_next_load;
                s.script_on_next_load = null;
            }
            // A page that the back/forward cache shows again: nothing loads
            // any more. What the other domains know of it follows - Runtime,
            // Debugger, CSS and Log, each as its agent restores in Blink -
            // and frameNavigated only once it has had its pageshow
            // (`reactivated`).
            if (committed.restored) {
                if (s.enabled) session.emit(P.frameStoppedLoading, .{ .frameId = frame_id.slice() });
                return;
            }
            // Chrome's order (its Puppeteer log, lane cdpr): lifecycle
            // "init" for every session of the tab, then the tab's contexts
            // cleared (contexts.zig), then each session's frameNavigated -
            // the first session does the first two for all.
            if (contexts.isEdgeSession(session, .first)) {
                if (session.side) |side| for (side.sessions.items) |other| {
                    if (other.tab == session.tab and state(other).lifecycle_events) emitLifecycle(other, bc, "init");
                };
                if (navigable == session.tab) contexts.beforeCommit(session);
            }
            // A child's initial about:blank (no navigation made it): Chrome
            // sends its lifecycle init and no frameNavigated (lane cdpr's
            // vue-e2e-browser log l.392-405).
            const initial_child = milestone.navigation_id == 0 and navigable != session.tab;
            // Its context waits for the first script to reach it
            // (BrowsingContext.touchedByScript) or a session to target it.
            bc.inspector_unheard = initial_child;
            if (initial_child) bc.inspector_pending = true;
            if (s.enabled and !initial_child) {
                var arena_state = std.heap.ArenaAllocator.init(session.allocator);
                defer arena_state.deinit();
                const frame = frames.describe(session, arena_state.allocator(), bc) catch return;
                session.emit(P.frameNavigated, .{ .frame = frame, .type = .Navigation });
                if (committed.not_restored) |why| emitNotRestored(session, arena_state.allocator(), milestone.navigation_id, committed.url, why) catch {};
            }
        },
        .reactivated => {
            const bc = frames.navigable(session, navigable) orelse return;
            // InspectorPageAgent's and InspectorDOMAgent's
            // DidRestoreFromBackForwardCache, in Chrome's order.
            @import("dom.zig").shownAgain(session);
            if (s.enabled) {
                emitShownAgain(session, bc);
                for (bc.children.items) |child| tellFrame(session, child);
            }
            @import("runtime.zig").endHold(session);
            if (s.lifecycle_events) replayLoaded(session, bc);
        },
        // A tab that a page opened stays at its first about:blank: every session
        // on it is told, by the first.
        .stayed => {
            const bc = frames.navigable(session, navigable) orelse return;
            if (contexts.isEdgeSession(session, .first)) if (frames.documentOf(bc)) |document| tellStays(session, bc, document, .other);
        },
        // document.open() says so itself (`document_opened`).
        .same_document => |same| if (s.enabled and same.kind != .open and !(navigable == session.tab and isNewTab(session))) {
            if (same.reason) |reason| schedule(session, navigable, in_the_page, reason, same.url);
            emitWithinDocument(session, navigable, same);
            if (same.reason != null) unschedule(session, navigable, in_the_page);
        },
        .dom_content_loaded => {
            const bc = frames.navigable(session, navigable) orelse return;
            if (s.enabled and navigable == session.tab) session.emit(P.domContentEventFired, .{ .timestamp = frames.monotonicSeconds() });
            if (s.lifecycle_events) emitLifecycle(session, bc, "DOMContentLoaded");
        },
        .load => {
            const bc = frames.navigable(session, navigable) orelse return;
            if (s.enabled and navigable == session.tab) session.emit(P.loadEventFired, .{ .timestamp = frames.monotonicSeconds() });
            if (s.lifecycle_events) emitLifecycle(session, bc, "load");
        },
        // (PaintTiming::SetFirstPaintPresentation and its like for the content.)
        .painted => |painted| if (s.lifecycle_events) {
            const bc = frames.navigable(session, navigable) orelse return;
            emitLifecycleAt(session, bc, switch (painted.what) {
                .first => "firstPaint",
                .contentful => "firstContentfulPaint",
            }, painted.at_ns);
        },
        // The engine's detector (LocalFrame::NetworkBecameAlmostIdle /
        // NetworkBecameIdle -> InspectorPageAgent::LifecycleEvent), stamped
        // with when the quiet began.
        .network_almost_idle => |quiet| if (s.lifecycle_events) {
            const bc = frames.navigable(session, navigable) orelse return;
            emitLifecycleAt(session, bc, "networkAlmostIdle", quiet.at_ns);
        },
        .network_idle => |quiet| if (s.lifecycle_events) {
            const bc = frames.navigable(session, navigable) orelse return;
            emitLifecycleAt(session, bc, "networkIdle", quiet.at_ns);
        },
        // (A restore's was told as the page was shown.)
        .stopped_loading => if (s.enabled and isLoading(session, navigable)) session.emit(P.frameStoppedLoading, .{ .frameId = frame_id.slice() }),
        // document.open(): InspectorPageAgent::DidOpenDocument -
        // documentOpened with the frame as it now is, then lifecycle init.
        .document_opened => {
            const bc = frames.navigable(session, navigable) orelse return;
            if (s.enabled) {
                var arena_state = std.heap.ArenaAllocator.init(session.allocator);
                defer arena_state.deinit();
                const frame = frames.describe(session, arena_state.allocator(), bc) catch return;
                session.emit(P.documentOpened, .{ .frame = frame });
            }
            if (s.lifecycle_events) emitLifecycle(session, bc, "init");
        },
        else => {},
    }
}

/// A document of frame `navigable` asks for a navigation, which goes at once: Page.frameScheduledNavigation - but for a refresh, which told of
/// itself as it began to wait. (Blink's FrameLoader::StartNavigation, for each navigation with a ClientNavigationReason.)
fn schedule(session: *PageSession, navigable: u64, navigation_id: u64, reason: Reason, url: []const u8) void {
    const s = state(session);
    if (reason == .meta_refresh or reason == .header_refresh) {
        for (s.scheduled.items) |*scheduled| if (scheduled.navigable == navigable and scheduled.navigation_id == 0) {
            scheduled.navigation_id = navigation_id;
            return;
        };
    }
    const frame_id = session.frameId(navigable);
    session.emit(P.frameScheduledNavigation, .{ .frameId = frame_id.slice(), .delay = 0, .reason = clientReason(reason), .url = url });
    s.scheduled.append(session.allocator, .{ .navigable = navigable, .navigation_id = navigation_id }) catch {};
}

/// The navigation `navigation_id` that frame `navigable` had scheduled has come, or is given up; null: whichever there is.
/// Page.frameClearedScheduledNavigation, once. (Chrome says it twice where a refresh waited as the frame went elsewhere.)
fn unschedule(session: *PageSession, navigable: u64, navigation_id: ?u64) void {
    const s = state(session);
    var i: usize = 0;
    var cleared = false;
    while (i < s.scheduled.items.len) {
        const scheduled = s.scheduled.items[i];
        if (scheduled.navigable == navigable and (navigation_id == null or scheduled.navigation_id == navigation_id.?)) {
            _ = s.scheduled.swapRemove(i);
            cleared = true;
        } else i += 1;
    }
    if (!cleared or !s.enabled) return;
    const frame_id = session.frameId(navigable);
    session.emit(P.frameClearedScheduledNavigation, .{ .frameId = frame_id.slice() });
}

const Reason = @import("html").navigation.observer.Reason;

fn clientReason(reason: Reason) P.ClientNavigationReason {
    return switch (reason) {
        .script => .scriptInitiated,
        .hyperlink => .anchorClick,
        .form_get => .formSubmissionGet,
        .form_post => .formSubmissionPost,
        .meta_refresh => .metaTagRefresh,
        .header_refresh => .httpHeaderRefresh,
        .window_open => .other,
        .reload => .reload,
    };
}

// ----------------------------------------------------------------------------
// A page that the back/forward cache shows again
// ----------------------------------------------------------------------------

/// frameNavigated for the document that `bc` shows again, under its own
/// loader id.
fn emitShownAgain(session: *PageSession, bc: *frames.BrowsingContext) void {
    var arena_state = std.heap.ArenaAllocator.init(session.allocator);
    defer arena_state.deinit();
    const frame = frames.describe(session, arena_state.allocator(), bc) catch return;
    session.emit(P.frameNavigated, .{ .frame = frame, .type = .BackForwardCacheRestore });
}

/// `bc`, a frame that came back with its page, and the frames in it.
///
/// Not Chrome's, stated ([ruling str652-55]; docs/deviations.md; GitHub #884):
/// Chrome sends the main frame's frameNavigated and no more. A client forgets
/// a page's frames when its main frame navigates - Playwright
/// (FrameManager.frameCommittedNewDocumentNavigation) and Puppeteer
/// (FrameManager #onFrameNavigated) both do - and waits to hear of the new
/// document's, so with Chrome's list alone the frames of the page are there
/// and nobody can reach them. Each is told as a new one is, attached and then
/// navigated, and its contexts after it: a client drops the context of a frame
/// it does not know.
fn tellFrame(session: *PageSession, bc: *frames.BrowsingContext) void {
    if (bc.is_closed or bc.active_window == null) return;
    const frame_id = session.frameId(bc.id);
    const parent_id = session.frameId(bc.parent.?.id);
    session.emit(P.frameAttached, .{ .frameId = frame_id.slice(), .parentFrameId = parent_id.slice() });
    // One on its way from its initial about:blank document was never told to
    // navigate; one that stayed there was (`tellStays`).
    const on_its_way = if (frames.documentOf(bc)) |document| @import("dom").document_lifecycle.lendsItsWindow(document) else true;
    if (!on_its_way) emitShownAgain(session, bc);
    @import("runtime.zig").tellContextsOf(session, bc.id);
    for (bc.children.items) |child| tellFrame(session, child);
}

/// How far the documents of `bc` and its frames have come, as
/// `setLifecycleEventsEnabled` tells it of a page that is there already. Not
/// Chrome's either (`tellFrame`): a client that waits for the "load" of the
/// document it saw navigate - Playwright's goBack() and goForward() - would
/// wait for one that was long before.
fn replayLoaded(session: *PageSession, bc: *frames.BrowsingContext) void {
    if (frames.documentOf(bc)) |document| {
        const ready = interfaces.Document.get_readyState(document) catch ._loading_;
        if (ready != ._loading_) emitLifecycle(session, bc, "DOMContentLoaded");
        if (ready == ._complete_) emitLifecycle(session, bc, "load");
    }
    for (bc.children.items) |child| {
        if (child.is_closed or child.active_window == null) continue;
        replayLoaded(session, child);
    }
}

// ----------------------------------------------------------------------------
// Page.backForwardCacheNotUsed
// ----------------------------------------------------------------------------

const Why = P.BackForwardCacheNotRestoredExplanation;
const NotRestoredReasons = @import("html").navigation.observer.NotRestoredReasons;

/// The traversal `navigation_id` loaded the tab's document again, at `url`,
/// for the reasons `why` (Chrome's PageHandler::BackForwardCacheNotUsed, from
/// BackForwardCacheMetrics::DidCommitNavigation; content/browser/devtools/
/// protocol/page_handler.cc, Chromium 160.0.8195.19): every reason of the
/// page and its frames, and the tree that says whose each is.
fn emitNotRestored(session: *PageSession, arena: Allocator, navigation_id: u64, url: []const u8, why: *const NotRestoredReasons) !void {
    var all: std.ArrayListUnmanaged(Why) = .empty;
    var tree = try explain(arena, why, url, &all);
    if (all.items.len == 0) {
        // Nobody knows (Chrome's kUnknown, the root's).
        try all.append(arena, explanationOf(.masked));
        tree.explanations = all.items;
    }
    const frame_id = session.frameId(session.tab);
    const loader_id = frames.loaderToken(session, navigation_id);
    session.emit(P.backForwardCacheNotUsed, .{
        .frameId = frame_id.slice(),
        .loaderId = loader_id.slice(),
        .notRestoredExplanations = all.items,
        .notRestoredExplanationsTree = tree,
    });
}

fn explain(arena: Allocator, node: *const NotRestoredReasons, url: []const u8, all: *std.ArrayListUnmanaged(Why)) Allocator.Error!P.BackForwardCacheNotRestoredExplanationTree {
    var own: std.ArrayListUnmanaged(Why) = .empty;
    for (node.reasons orelse &.{}) |reason| {
        // What the page is told in place of a cross-origin frame's reasons,
        // which are here at the frame.
        if (reason == .masked and node.hidesReasons()) continue;
        const given = explanationOf(reason);
        try own.append(arena, given);
        for (all.items) |known| {
            if (known.reason == given.reason) break;
        } else try all.append(arena, given);
    }
    const children = node.children orelse &.{};
    const trees = try arena.alloc(P.BackForwardCacheNotRestoredExplanationTree, children.len);
    for (children, trees) |*child, *tree| tree.* = try explain(arena, child, child.url orelse "", all);
    return .{ .url = url, .explanations = own.items, .children = trees };
}

/// Chrome's name and type of a not restored reason (page_handler.cc
/// NotRestoredReasonToProtocol, BlocklistedFeatureToProtocol,
/// MapNotRestoredReasonToType, MapBlocklistedFeatureToType).
fn explanationOf(reason: @import("html").navigation.not_restored_reasons.Reason) Why {
    return switch (reason) {
        .fetch => .{ .type = .PageSupportNeeded, .reason = .OutstandingNetworkRequestFetch },
        .navigation_failure => .{ .type = .Circumstantial, .reason = .ErrorDocument },
        .parser_aborted => .{ .type = .PageSupportNeeded, .reason = .ParserAborted },
        .websocket => .{ .type = .SupportPending, .reason = .WebSocket },
        .lock => .{ .type = .SupportPending, .reason = .WebLocks },
        .broadcastchannel_message => .{ .type = .Circumstantial, .reason = .BroadcastChannelOnMessage },
        .navigating => .{ .type = .Circumstantial, .reason = .Loading },
        .outstanding_network_request => .{ .type = .PageSupportNeeded, .reason = .OutstandingNetworkRequestOthers },
        .rtc => .{ .type = .PageSupportNeeded, .reason = .WebRTC },
        .sharedworker => .{ .type = .PageSupportNeeded, .reason = .SharedWorker },
        .unload_listener => .{ .type = .PageSupportNeeded, .reason = .UnloadHandlerExistsInMainFrame },
        .webtransport => .{ .type = .PageSupportNeeded, .reason = .WebTransport },
        .weblocks_contention => .{ .type = .PageSupportNeeded, .reason = .WebLocksContention },
        .serviceworker_claimed => .{ .type = .Circumstantial, .reason = .ServiceWorkerClaim },
        .serviceworker_postmessage => .{ .type = .Circumstantial, .reason = .ServiceWorkerPostMessage },
        .serviceworker_version_activated => .{ .type = .Circumstantial, .reason = .ServiceWorkerVersionActivation },
        .serviceworker_unregistered => .{ .type = .Circumstantial, .reason = .ServiceWorkerUnregistration },
        .non_trivial_browsing_context_group => .{ .type = .Circumstantial, .reason = .RelatedActiveContentsExist },
        .request_method_not_get => .{ .type = .Circumstantial, .reason = .HTTPMethodNotGET },
        .response_cache_control_no_store => .{ .type = .Circumstantial, .reason = .MainResourceHasCacheControlNoStore },
        .response_scheme_not_http_or_https => .{ .type = .Circumstantial, .reason = .SchemeNotHTTPOrHTTPS },
        .cache_disabled => .{ .type = .Circumstantial, .reason = .BackForwardCacheDisabled },
        .cache_limit => .{ .type = .Circumstantial, .reason = .CacheLimit },
        .timeout => .{ .type = .Circumstantial, .reason = .Timeout },
        .moderate_memory_pressure => .{ .type = .Circumstantial, .reason = .CacheLimitPrunedOnModerateMemoryPressure },
        .critical_memory_pressure => .{ .type = .Circumstantial, .reason = .CacheLimitPrunedOnCriticalMemoryPressure },
        .ignored_event => .{ .type = .Circumstantial, .reason = .IgnoreEventAndEvict },
        .renderer_crashed => .{ .type = .Circumstantial, .reason = .RendererProcessCrashed },
        .masked => .{ .type = .SupportPending, .reason = .Unknown },
    };
}

fn failureOf(error_text: []const u8) []const u8 {
    return if (error_text.len != 0) error_text else "net::ERR_FAILED";
}

/// Answer the Page.navigate waiting for navigation `navigation_id`, if any.
fn answerPending(session: *PageSession, navigation_id: u64, outcome: @import("html").navigation.observer.ReadyOutcome, error_text: []const u8) void {
    if (navigation_id == 0) return;
    const s = state(session);
    var i: usize = 0;
    while (i < s.pending.items.len) {
        const pending = s.pending.items[i];
        if (pending.navigation_id != navigation_id) {
            i += 1;
            continue;
        }
        _ = s.pending.orderedRemove(i);
        const frame_id = session.frameId(pending.navigable);
        const loader_id = frames.loaderToken(session, navigation_id);
        switch (outcome) {
            // isDownload always present, as Chrome's PageHandler::Navigate
            // answers.
            .document => pending.reply.ok(.{ .frameId = frame_id.slice(), .loaderId = loader_id.slice(), .isDownload = false }),
            .network_error => pending.reply.ok(.{ .frameId = frame_id.slice(), .loaderId = loader_id.slice(), .errorText = failureOf(error_text), .isDownload = false }),
            // A 204/205: no document, the navigation ends without one.
            .no_document => pending.reply.ok(.{ .frameId = frame_id.slice(), .loaderId = loader_id.slice(), .errorText = "net::ERR_ABORTED", .isDownload = false }),
            .download => pending.reply.ok(.{ .frameId = frame_id.slice(), .loaderId = loader_id.slice(), .errorText = "net::ERR_ABORTED", .isDownload = true }),
        }
    }
}

// ============================================================================
// Scripts on new documents (html.navigation.document_start, after the
// commit's contexts were registered by the Runtime glue)
// ============================================================================

/// Run the session's new-document scripts in the document whose main world
/// realm is `main`, each in its world, and once in each Window (`Started`).
fn runNewDocumentScriptsIn(session: *PageSession, bc: *frames.BrowsingContext, main: runtime.Context) void {
    const s = state(session);
    // A frame that stays at its initial about:blank: its context is made
    // known before a script runs in it, as Blink's is. That of a tab's first
    // document waits until one does (told_contexts.zig).
    if (bc.inspector_unheard) {
        bc.inspector_unheard = false;
        if (frames.documentOf(bc)) |document| if (@import("dom").document_lifecycle.lendsItsWindow(document)) tellStays(session, bc, document, .initialFrameNavigation);
        contexts.registerNavigable(session, bc);
    } else if (bc.inspector_pending and !main.waitsForEngine()) {
        bc.inspector_pending = false;
        contexts.registerNavigable(session, bc);
    }
    const had = startedThrough(session, bc);
    noteStarted(session, bc, s.next_script - 1);
    // A script may stand at a breakpoint, and what comes meanwhile takes others
    // out, adds one, or ends the session: the next one is looked for after each,
    // and so is the frame.
    session.enter();
    defer session.leave();
    const navigable = bc.id;
    const end = s.next_script;
    var after = had orelse 0;
    while (scriptAfter(session, after)) |script| {
        if (script.identifier >= end or !session.attached) break;
        const here = frames.navigable(session, navigable) orelse return;
        if (frames.mainRealmOf(here) != main) return;
        after = script.identifier;
        runScript(session, here, main, script);
    }
    if (had != null or !session.attached) return;
    const here = frames.navigable(session, navigable) orelse return;
    if (frames.mainRealmOf(here) != main) return;
    if (s.script_on_load) |source| runScript(session, here, main, .{ .identifier = 0, .source = source, .world_name = null });
}

/// The first of the session's new-document scripts that came after `identifier`.
fn scriptAfter(session: *PageSession, identifier: u64) ?Script {
    for (state(session).scripts.items) |script| if (script.identifier > identifier) return script;
    return null;
}

/// Frame `bc`, or the session's own tab that a page opened (GitHub #1245), stays
/// at its initial about:blank, whose load begins (GitHub #885). Chrome navigates
/// it to about:blank once more, and commits it there and then: every session of
/// the tab hears who asked for it, another loader's "init", frameNavigated and
/// frameStartedLoading, before the document's context. Its frameStartedNavigating
/// is not sent: the commit asks nobody.
fn tellStays(session: *PageSession, bc: *frames.BrowsingContext, document: *runtime.Instance, reason: P.ClientNavigationReason) void {
    const side = session.side orelse return;
    if (frames.of(session.browser.?)) |records| records.renewLoader(bc);
    side.loading.navigables.put(side.allocator, bc.id, {}) catch {};
    var arena_state = std.heap.ArenaAllocator.init(session.allocator);
    defer arena_state.deinit();
    const url = frames.documentUrl(arena_state.allocator(), document) catch return;
    for (side.sessions.items) |other| {
        if (other.tab != session.tab) continue;
        const s = state(other);
        const frame_id = other.frameId(bc.id);
        if (s.enabled) other.emit(P.frameRequestedNavigation, .{
            .frameId = frame_id.slice(),
            .reason = reason,
            .url = url,
            .disposition = .currentTab,
        });
        if (s.lifecycle_events) emitLifecycle(other, bc, "init");
        if (!s.enabled) continue;
        const frame = frames.describeAt(other, arena_state.allocator(), bc, url) catch continue;
        other.emit(P.frameNavigated, .{ .frame = frame, .type = .Navigation });
        other.emit(P.frameStartedLoading, .{ .frameId = frame_id.slice() });
    }
}

/// The last of the session's new-document scripts that ran in `bc`'s Window, by its identifier (0: there was none to run); null when they have not run there.
fn startedThrough(session: *PageSession, bc: *frames.BrowsingContext) ?u64 {
    const window = frames.windowOf(bc) orelse return null;
    const generation = runtime.SlabAllocator.generationOf(window);
    for (state(session).started.items) |started| if (started.navigable == bc.id and started.window == generation) return started.through;
    return null;
}

/// They have run there up to `through`. Out of memory forgets it: a page that takes the Window over has them again.
fn noteStarted(session: *PageSession, bc: *frames.BrowsingContext, through: u64) void {
    const window = frames.windowOf(bc) orelse return;
    const s = state(session);
    const now: Started = .{ .navigable = bc.id, .window = runtime.SlabAllocator.generationOf(window), .through = through };
    for (s.started.items) |*started| if (started.navigable == bc.id) {
        started.* = now;
        return;
    };
    s.started.append(session.allocator, now) catch {};
}

/// Run the new-document script `identifier` in frame `navigable` and in those in it. Each is looked for when its turn comes, and the script too:
/// where it ran before it may have taken frames out, or have stood at a breakpoint while its client took it back.
fn runScriptInTree(session: *PageSession, navigable: u64, identifier: u64) void {
    {
        const bc = frames.navigable(session, navigable) orelse return;
        // It runs with the others in a frame whose scripts wait (BrowsingContext.waiting_start).
        if (bc.waiting_start != null) return;
        const script = scriptAfter(session, identifier - 1) orelse return;
        if (script.identifier != identifier or !session.attached) return;
        if ((startedThrough(session, bc) orelse 0) + 1 == identifier) noteStarted(session, bc, identifier);
        if (frames.mainRealmOf(bc)) |main| runScript(session, bc, main, script);
    }
    const bc = frames.navigable(session, navigable) orelse return;
    const children = session.allocator.alloc(u64, bc.children.items.len) catch return;
    defer session.allocator.free(children);
    for (bc.children.items, children) |child, *id| id.* = child.id;
    for (children) |child| runScriptInTree(session, child, identifier);
}

fn runScript(session: *PageSession, bc: *frames.BrowsingContext, main: runtime.Context, script: Script) void {
    // With nothing in it, it only asks for its world: a client's own, of which
    // every new document has one. (A client that debugs hears of the script.)
    const runs = has_code: {
        if (script.source.len == 0) break :has_code false;
        break :has_code session.states.Runtime.is_debugging or hasCode(script.source);
    };
    const realm = if (script.world_name) |name| blk: {
        // With universal access, as InspectorPageAgent::
        // EvaluateScriptOnNewDocument asks EnsureDOMWrapperWorld(frame,
        // world_name, /*grant_universal_access=*/true).
        if (!runs) {
            _ = contexts.worldContext(session, bc, name, true);
            return;
        }
        const made = @import("browser").isolated_worlds.createIsolatedWorld(main, bc.id, name, true) catch |err| {
            log.debug("the world '{s}' of a new-document script was not made: {}", .{ name, err });
            return;
        };
        _ = contexts.register(session, made, bc);
        break :blk made;
    } else main;
    if (!runs) return;
    engine.runClassicScript(realm, .{ .utf8 = script.source }, "", null, .{ .report = reportToPage, .host = frames.windowOf(bc) }) catch {};
}

/// Whether script `source` has anything but white space and comments: false only
/// where it surely has not.
fn hasCode(source: []const u8) bool {
    var rest = source;
    while (true) {
        rest = std.mem.trimStart(u8, rest, " \t\r\n");
        if (rest.len == 0) return false;
        if (std.mem.startsWith(u8, rest, "//")) {
            const line = rest[0 .. std.mem.indexOfAny(u8, rest, "\r\n") orelse rest.len];
            // U+2028 and U+2029 end a line too.
            if (std.mem.indexOf(u8, line, "\xe2\x80") != null) return true;
            rest = rest[line.len..];
        } else if (std.mem.startsWith(u8, rest, "/*")) {
            const end = std.mem.indexOfPos(u8, rest, 2, "*/") orelse return true;
            rest = rest[end + 2 ..];
        } else return true;
    }
}

test "a script of white space and comments has no code" {
    for ([_][]const u8{ "", " \r\n\t", "//# sourceURL=its:internal", "// a\n /* b\n*/\t// c\n", "/**/" }) |source| try std.testing.expect(!hasCode(source));
    for ([_][]const u8{ "1", "// a\n1", "/* a */ 1", "/* a", "// a\u{2028}1", "/a/", "'use strict'", "<!-- a", "\u{feff}" }) |source| try std.testing.expect(hasCode(source));
}

/// What a new-document script throws is the page's to report, as for any
/// of its scripts (HTML "report an exception"; Chrome reports it to the
/// console as uncaught).
fn reportToPage(host: ?*anyopaque, info: *const engine.ErrorInfo) void {
    const window: *runtime.Instance = @ptrCast(@alignCast(host orelse return));
    const report_exception = @import("html").report_exception;
    // The realm whose script threw: a world's new-document script's
    // exception is that world's, and fires no error event at the page
    // (engine section 4.2a; lane cdpw's world-scoped error events).
    const extracted = report_exception.errorInfoOf(info, info.realm);
    _ = report_exception.reportErrorInfo(window, &extracted, .{});
}

// ============================================================================
// What the browser keeps for the tab's next page (GH #420, #691; page_domains.Kept)
// ============================================================================

/// InspectorPageAgent's state: the domain and its events, what it does in the page's
/// place, and the scripts for its new documents under the identifiers that the client
/// was given.
pub const Kept = struct {
    enabled: bool = false,
    lifecycle_events: bool = false,
    intercept_file_chooser: bool = false,
    intercept_file_chooser_cancel: bool = false,
    bypass_csp: bool = false,
    scripts: []const Script = &.{},
    next_script: u64 = 1,
    cast: ?Asked = null,
    casts: i64 = 0,
};

pub fn keep(session: *PageSession, _: Allocator) Allocator.Error!Kept {
    const s = state(session);
    return .{
        .enabled = s.enabled,
        .lifecycle_events = s.lifecycle_events,
        .intercept_file_chooser = s.intercept_file_chooser,
        .intercept_file_chooser_cancel = s.intercept_file_chooser_cancel,
        .bypass_csp = s.bypass_csp,
        .scripts = s.scripts.items,
        .next_script = s.next_script,
        .cast = if (s.cast) |cast| cast.asked else null,
        .casts = s.casts,
    };
}

/// The flags back, and the scripts: the session's document-start listener
/// (`sessionStarted`) runs them in each new document from now on.
pub fn restore(session: *PageSession, kept: *const Kept) void {
    const s = state(session);
    s.enabled = kept.enabled;
    s.lifecycle_events = kept.lifecycle_events;
    s.intercept_file_chooser = kept.intercept_file_chooser;
    s.intercept_file_chooser_cancel = kept.intercept_file_chooser_cancel;
    s.bypass_csp = kept.bypass_csp;
    countBypass(session);
    s.casts = kept.casts;
    endCast(session);
    if (kept.cast) |asked| if (@import("dom.zig").topDocument(session)) |document| {
        session.emit(P.screencastVisibilityChanged, .{ .visible = isVisible(document) });
        s.cast = Cast.start(session, document, asked) catch null;
    };
    s.next_script = kept.next_script;
    for (s.scripts.items) |script| freeScript(session.allocator, script);
    s.scripts.clearRetainingCapacity();
    s.scripts.ensureTotalCapacity(session.allocator, kept.scripts.len) catch return;
    for (kept.scripts) |script| s.scripts.appendAssumeCapacity(copyScript(session.allocator, script) catch return);
}

fn copyScript(allocator: Allocator, script: Script) Allocator.Error!Script {
    const source = try allocator.dupe(u8, script.source);
    errdefer allocator.free(source);
    return .{ .identifier = script.identifier, .source = source, .world_name = if (script.world_name) |name| try allocator.dupe(u8, name) else null };
}
