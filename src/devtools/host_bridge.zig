//! What the remote end uses of the host API (CDP part 1 phase P0c, lane
//! cdph: src/browser/BrowserHost.zig and the Browser's tab operations), in
//! one place.
//!
//! TODO(cdph P0c): until the host API lands on this branch, each name here
//! falls back to a stub that fails with `error.HostApiMissing`; the real one
//! is used as soon as `browser` declares it (`@hasDecl`), with the exact
//! signatures lane cdph gave (main, 2026-11-21 6:04 PM ET):
//! - thread-safe `browser.BrowserHost`: start(allocator, config) !*BrowserHost,
//!   stop(self), post(self, ctx, run, drop) bool, call(self, ctx, run)
//!   error{BrowserGone, WrongThread}!void, isBrowserThread(self) bool;
//! - on the Browser thread, `browser.Browser`: TabId = u64,
//!   createTab(self, CreateTabOptions{url, background, hold_first_navigation})
//!   !TabId, closeTab(self, tab, CloseTabOptions{prompt_unload}) !void,
//!   releaseTab(self, tab), activateTab(self, tab) !void, listTabs(self,
//!   allocator) ![]TabInfo, freeTabs(allocator, tabs), tabRealm(self, tab),
//!   addListener/removeListener(self, host_events.Listener);
//! - `browser.host_events`: Listener{context, on_event}, Event = union
//!   {tab_created, tab_destroyed, frame_created, frame_destroyed,
//!   navigation: *const Milestone (lane life1's navigation observer)}.
//! When it lands, this file shrinks to aliases.

const std = @import("std");
const browser = @import("browser");

pub const Browser = browser.Browser;
pub const BrowserConfig = browser.BrowserConfig;
pub const Profile = browser.Profile;
pub const RendererPool = browser.RendererPool;

/// Whether the host API is on this branch yet.
pub const have_host_api = @hasDecl(browser, "BrowserHost");
pub const have_host_events = @hasDecl(browser, "host_events");

pub const Error = error{HostApiMissing};

/// A Browser on its own thread with a thread-safe command queue.
pub const BrowserHost = if (have_host_api) browser.BrowserHost else StubHost;

/// A top-level traversable: its top-level BrowsingContext's id.
pub const TabId = u64;
/// Who opened a tab: the tab whose page did, and the navigable in it.
pub const OpenedBy = @import("html").window.browsing_context.OpenedBy;

pub const RunFn = *const fn (?*anyopaque, *Browser) void;
pub const DropFn = *const fn (?*anyopaque) void;
/// Whether a message that goes beside dialogs may (runtime.BrowserPause.Ready).
pub const ReadyFn = @import("runtime").BrowserPause.Ready;
pub const always = @import("runtime").BrowserPause.always;

/// The stand-in until lane cdph's BrowserHost lands: it starts nothing.
const StubHost = struct {
    engine_trace: @import("browser").EngineTrace = .{},

    pub fn start(allocator: std.mem.Allocator, config: BrowserConfig) (Error || std.mem.Allocator.Error)!*StubHost {
        _ = .{ allocator, config };
        return error.HostApiMissing;
    }
    pub fn stop(self: *StubHost) void {
        _ = self;
    }
    pub fn post(self: *StubHost, ctx: ?*anyopaque, run: RunFn, drop: DropFn) bool {
        _ = .{ self, run };
        drop(ctx);
        return false;
    }
    pub fn call(self: *StubHost, ctx: ?*anyopaque, run: RunFn) error{ BrowserGone, WrongThread }!void {
        _ = .{ self, ctx, run };
        return error.BrowserGone;
    }
    pub fn isBrowserThread(self: *StubHost) bool {
        _ = self;
        return false;
    }
    pub fn abortTabScript(self: *StubHost, tab: TabId) void {
        _ = .{ self, tab };
    }
    pub fn setGlobalPrivacyControl(self: *StubHost, asked: bool) bool {
        _ = .{ self, asked };
        return false;
    }
    pub fn setTrace(self: *StubHost, recorder: ?*@import("dom").trace.Recorder) void {
        _ = .{ self, recorder };
    }
    pub fn abortDocumentScript(self: *StubHost, tab: TabId, document: u64) void {
        _ = .{ self, tab, document };
    }
    pub fn abortAnyScript(self: *StubHost) void {
        _ = self;
    }
    pub fn forgetTabAbort(self: *StubHost, tab: TabId) void {
        _ = .{ self, tab };
    }
    pub fn abortTabEnd(self: *StubHost, tab: TabId, page_has_ms: i64, since_ns: u64) void {
        _ = .{ self, tab, page_has_ms, since_ns };
    }
    pub fn renewTabAbort(self: *StubHost, tab: TabId) bool {
        _ = .{ self, tab };
        return false;
    }
    pub fn leaveUserPrompt(self: *StubHost, tab: TabId, how: DialogLeave) bool {
        _ = .{ self, tab, how };
        return false;
    }
    pub fn goUnseen(self: *StubHost) void {
        _ = self;
    }
    pub fn postSessionMessageBesideDialogs(self: *StubHost, ctx: ?*anyopaque, run: RunFn, drop: DropFn, _: ReadyFn) bool {
        return self.post(ctx, run, drop);
    }
    pub fn postSessionMessageOfInput(self: *StubHost, ctx: ?*anyopaque, run: RunFn, drop: DropFn) bool {
        return self.post(ctx, run, drop);
    }
    pub fn postSessionMessageUrgent(self: *StubHost, ctx: ?*anyopaque, run: RunFn, drop: DropFn) bool {
        return self.post(ctx, run, drop);
    }
    // No host, no watch: nothing waits on these.
    pub const follow_ms: i64 = 0;
    pub const abort_renew_ms: i64 = 0;
    pub const abort_renew_for_ms: i64 = 0;
    pub const abort_takes_ms: i64 = 0;
};

/// Post a page session's message to `host`'s Browser: inside the nested
/// loop the Browser thread runs while it is paused (a `debugger;` statement
/// or breakpoint - V8's runMessageLoopOnPause - or a simple dialog's wait),
/// else as an ordinary command (lane cdph's BrowserHost.postSessionMessage;
/// Blink's MainThreadDebugger ClientMessageLoop pumps the session's messages
/// the same way). Until it lands: `post`.
pub fn postSessionMessage(host: *BrowserHost, ctx: ?*anyopaque, run: RunFn, drop: DropFn) bool {
    if (comptime @hasDecl(BrowserHost, "postSessionMessage")) return host.postSessionMessage(ctx, run, drop);
    return host.post(ctx, run, drop);
}

/// `postSessionMessage` for a message that an open dialog does not hold up,
/// for it asks nothing of the page (BrowserHost's of the same name).
pub fn postSessionMessageBesideDialogs(host: *BrowserHost, ctx: ?*anyopaque, run: RunFn, drop: DropFn, ready: ReadyFn) bool {
    return host.postSessionMessageBesideDialogs(ctx, run, drop, ready);
}

/// `postSessionMessage` for a client's input, which a page's own scheduler does not hold up (BrowserHost's of the same name).
pub fn postSessionMessageOfInput(host: *BrowserHost, ctx: ?*anyopaque, run: RunFn, drop: DropFn) bool {
    return host.postSessionMessageOfInput(ctx, run, drop);
}

/// `postSessionMessage` for a message that starts a navigation, which
/// Chrome's browser process answers without the renderer (Page.navigate,
/// Page.reload, Page.navigateToHistoryEntry; and the hang watch's marker
/// ahead of Page.navigate): its turn runs at the Browser loop's next task
/// boundary, after the session's earlier messages, not behind the page's
/// queued tasks (BrowserHost.postSessionMessageUrgent; GH #220).
pub fn postSessionMessageUrgent(host: *BrowserHost, ctx: ?*anyopaque, run: RunFn, drop: DropFn) bool {
    return host.postSessionMessageUrgent(ctx, run, drop);
}

/// How long after one look at a tab that is on its way the next one is (BrowserHost.follow_ms).
pub const follow_ms: i64 = BrowserHost.follow_ms;
/// How an abort that is undecided is renewed: BrowserHost's (GH #130, #220).
pub const abort_renew_ms: i64 = BrowserHost.abort_renew_ms;
pub const abort_renew_for_ms: i64 = BrowserHost.abort_renew_for_ms;
pub const abort_takes_ms: i64 = BrowserHost.abort_takes_ms;

pub const CreateTabOptions = struct {
    url: ?[]const u8 = null,
    background: bool = false,
    /// waitForDebuggerOnStart: the tab's first navigation waits for
    /// `releaseTab` (life1's hold_first_navigation).
    hold_first_navigation: bool = false,
    /// The id the tab takes, reserved earlier (`reserveTabId`): its target
    /// was made and announced before the tab (GH #130).
    reserved_id: ?TabId = null,
    /// A crashed tab's saved session history, restored in place of the new
    /// tab's initial entry, and what its current entry keeps (GH #420 B3;
    /// Browser.CreateTabOptions.restore). Borrowed.
    restore: ?*const Browser.SavedHistory = null,
    restore_current: Browser.RestoreCurrent = .kept,
    /// What such a tab had in its session storage (Browser.CreateTabOptions.session_storage).
    session_storage: @FieldType(Browser.CreateTabOptions, "session_storage") = .none,
    /// The page transition its first navigation's history step takes
    /// (Browser.CreateTabOptions.transition): auto_toplevel for
    /// Target.createTarget.
    transition: ?Browser.PageTransition = null,
    /// Its window's bounds (Browser.CreateTabOptions.window).
    window: ?viewport.WindowChange = null,
};

const viewport = @import("browser").viewport;

/// Browser thread. A host-opened tab in a new browsing context group.
pub fn createTab(b: *Browser, options: CreateTabOptions) !TabId {
    if (comptime @hasDecl(Browser, "createTab")) {
        return b.createTab(.{ .url = options.url, .background = options.background, .hold_first_navigation = options.hold_first_navigation, .reserved_id = options.reserved_id, .restore = options.restore, .restore_current = options.restore_current, .session_storage = options.session_storage, .transition = options.transition, .window = options.window });
    }
    return error.HostApiMissing;
}

/// Any thread: the id of a tab to be made later (`CreateTabOptions.
/// reserved_id`) - a top-level traversable's, which names its page target.
pub fn reserveTabId() TabId {
    return @import("html").window.browsing_context.reserveContextId();
}

/// Any thread: what the person asks from now on (BrowserHost.setGlobalPrivacyControl). False: the Browser has ended.
pub fn setGlobalPrivacyControl(host: *BrowserHost, asked: bool) bool {
    return host.setGlobalPrivacyControl(asked);
}

/// Any thread: stop the script `tab` runs now, if it runs one - never
/// another tab's (BrowserHost.abortTabScript; GH #130). `document`: only while the tab is on
/// its way from that one (`shownBy`); null: whichever it shows.
pub fn abortTabScript(host: *BrowserHost, tab: TabId, document: ?u64) void {
    if (document) |number| host.abortDocumentScript(tab, number) else host.abortTabScript(tab);
}

/// Any thread, for one who closes `tab`: stop what keeps its page from its
/// end, and the page itself once it has had `page_has_ms` for what it does
/// about it. Its end was asked for at `since_ns` (BrowserHost.abortTabEnd).
pub fn abortTabEnd(host: *BrowserHost, tab: TabId, page_has_ms: i64, since_ns: u64) void {
    host.abortTabEnd(tab, page_has_ms, since_ns);
}

/// Any thread: an abort asked for `tab` until now stops nothing any more
/// (BrowserHost.forgetTabAbort).
pub fn forgetTabAbort(host: *BrowserHost, tab: TabId) void {
    host.forgetTabAbort(tab);
}

/// Any thread: interrupt `tab`'s running script again while its abort is
/// still undecided (BrowserHost.renewTabAbort): false once it is.
pub fn renewTabAbort(host: *BrowserHost, tab: TabId) bool {
    return host.renewTabAbort(tab);
}

/// Any thread: whether `host`'s Browser crashed (BrowserHost.crashReason;
/// GH #418) - its tabs are gone, and every command posted since is dropped.
pub fn hostCrashed(host: *BrowserHost) bool {
    // hasdecl: the stand-in host (no host API on the branch) never crashes.
    if (comptime @hasDecl(BrowserHost, "crashReason")) return host.crashReason() != null;
    return false;
}

/// Any thread but the Browser's: until `host`'s Browser has ended - its
/// thread is done with everything of it, and what it held is let go (a
/// crashed Browser ends on its own thread: BrowserHost.waitEnded; GH #420).
pub fn waitBrowserEnded(host: *BrowserHost) void {
    // hasdecl: the stand-in host starts no Browser.
    if (comptime @hasDecl(BrowserHost, "waitEnded")) host.waitEnded();
}

/// Any thread: stop whatever script the Browser runs now - it is going
/// (BrowserHost.abortAnyScript).
pub fn abortAnyScript(host: *BrowserHost) void {
    host.abortAnyScript();
}

/// Browser thread. Close `tab`; with `prompt_unload` false nobody is asked
/// (Target.closeTarget), true runs "prompt to unload" (Page.close).
pub fn closeTab(b: *Browser, tab: TabId, prompt_unload: bool) !void {
    if (comptime @hasDecl(Browser, "closeTab")) return b.closeTab(tab, .{ .prompt_unload = prompt_unload });
    // Today's traversable view (Browser.zig "The host's view of its
    // top-level traversables") closes without a prompt.
    return b.closeTraversable(tab);
}

/// Browser thread. The documents of `tab` are asked whether it may be closed
/// (beforeunload), and that is all: false when they, or the client, want it to
/// stay.
pub fn asksToUnload(b: *Browser, tab: TabId) bool {
    if (comptime @hasDecl(Browser, "asksToUnload")) return b.asksToUnload(tab);
    return true;
}

/// Browser thread. Let a held tab's first navigation start
/// (Runtime.runIfWaitingForDebugger).
pub fn releaseTab(b: *Browser, tab: TabId) void {
    if (comptime @hasDecl(Browser, "releaseTab")) return b.releaseTab(tab);
}

/// Browser thread. Whether tabs a page opens (window.open, a target=_blank
/// link) start held at life1's hold point until `releaseTab` (Target.
/// setAutoAttach {waitForDebuggerOnStart} on a browser session: Chrome's
/// TargetHandler throttle pauses popups too).
pub fn holdTabsOpenedByPages(b: *Browser, hold: bool) void {
    if (comptime @hasDecl(Browser, "holdTabsOpenedByPages")) return b.holdTabsOpenedByPages(hold);
}

/// Browser thread. `tab` is to be closed: no window.open() waits for it any
/// longer, nor in a script of it. Whether one did: the tab closes when that script
/// has ended.
pub fn endOpenWaits(b: *Browser, tab: TabId) bool {
    if (comptime @hasDecl(Browser, "endOpenWaits")) return b.endOpenWaits(tab);
    return false;
}

/// Browser thread. Whether the debugger has paused a script of `tab`.
pub fn standsAtBreakpoint(b: *const Browser, tab: TabId) bool {
    if (comptime @hasField(Browser, "debugged_tab")) return b.debugged_tab == tab;
    return false;
}

/// What a tab shows: a number that no other document of its Browser has (0: none), and whether the
/// tab is on its way to another page - a navigation has begun, or a traversal or a reload is queued, and has not ended.
pub const Shown = struct { document: u64 = 0, leaves: bool = false };

/// Browser thread. What `tab` shows now.
pub fn shownBy(b: *Browser, tab: TabId) Shown {
    if (comptime !@hasDecl(Browser, "traversableState")) return .{};
    const state = b.traversableState(tab) orelse return .{};
    return .{ .document = state.document_generation, .leaves = state.navigating };
}

/// Browser thread. Make `tab` the active one (Target.activateTarget).
pub fn activateTab(b: *Browser, tab: TabId) !void {
    if (comptime @hasDecl(Browser, "activateTab")) return b.activateTab(tab);
}

pub const TabInfo = struct {
    id: TabId,
    /// OWNED by the list.
    url: []u8,
    /// OWNED by the list.
    title: []u8,
    /// Who opened it (window.open, a target=_blank link); null: the host.
    opened_by: ?OpenedBy,
    /// Whether it can reach who opened it, as `window.opener`.
    has_opener: bool,
};

/// Browser thread. Every open tab, in the host's order. Free with `freeTabs`.
pub fn listTabs(b: *Browser, allocator: std.mem.Allocator) ![]TabInfo {
    if (comptime @hasDecl(Browser, "listTabs")) {
        const tabs = try b.listTabs(allocator);
        defer Browser.freeTabs(allocator, tabs);
        const out = try allocator.alloc(TabInfo, tabs.len);
        var made: usize = 0;
        errdefer {
            for (out[0..made]) |t| {
                allocator.free(t.url);
                allocator.free(t.title);
            }
            allocator.free(out);
        }
        for (tabs, 0..) |t, i| {
            const url = try allocator.dupe(u8, t.url);
            errdefer allocator.free(url);
            out[i] = .{
                .id = t.id,
                .url = url,
                .title = try allocator.dupe(u8, t.title),
                .opened_by = t.opened_by,
                .has_opener = t.opener != null,
            };
            made += 1;
        }
        return out;
    }
    // Today's traversable view: ids and URLs, no titles.
    var ids: [64]u64 = undefined;
    const count = @min(b.traversableIds(&ids), ids.len);
    const out = try allocator.alloc(TabInfo, count);
    var made: usize = 0;
    errdefer {
        for (out[0..made]) |t| {
            allocator.free(t.url);
            allocator.free(t.title);
        }
        allocator.free(out);
    }
    for (ids[0..count], 0..) |id, i| {
        const url = try b.traversableUrl(allocator, id);
        errdefer allocator.free(url);
        out[i] = .{ .id = id, .url = url, .title = try allocator.alloc(u8, 0), .opened_by = null, .has_opener = false };
        made += 1;
    }
    return out;
}

pub fn freeTabs(allocator: std.mem.Allocator, tabs: []TabInfo) void {
    for (tabs) |t| {
        allocator.free(t.url);
        allocator.free(t.title);
    }
    allocator.free(tabs);
}

/// The host's events, as the remote end consumes them (Browser thread, in
/// order, no script inside).
pub const HostEvent = if (have_host_events) browser.host_events.Event else StubEvent;
pub const Listener = if (have_host_events) browser.host_events.Listener else StubListener;

/// Lane life1's navigation milestone (src/html/navigation/observer.zig),
/// as the host events carry it.
pub const Milestone = @import("html").navigation.observer.Milestone;
pub const MilestoneEvent = @import("html").navigation.observer.Event;
pub const MilestoneDocument = @import("html").navigation.observer.DocumentRef;

const StubEvent = union(enum) {
    tab_created: struct { tab: TabId, opener: ?TabId, opened_by: ?OpenedBy },
    tab_destroyed: struct { tab: TabId },
    frame_created: struct { navigable: u64, parent: ?u64 },
    frame_destroyed: struct { navigable: u64 },
    navigation: *const Milestone,
};
const StubListener = struct {
    context: *anyopaque,
    on_event: *const fn (*anyopaque, *const StubEvent) void,
};

/// A simple dialog's answer (lane cdph's host_events.DialogAnswer, agreed
/// 2026-11-21 7:58 PM ET): callable from any thread, effective once; false
/// when the dialog has closed already. The devtools thread answers
/// Page.handleJavaScriptDialog through it while the Browser thread waits in
/// the dialog, as Chrome's browser process does (content/browser/devtools/
/// protocol/page_handler.cc PageHandler::HandleJavaScriptDialog).
pub const DialogAnswer = if (have_host_events and @hasDecl(browser.host_events, "DialogAnswer")) browser.host_events.DialogAnswer else struct {
    context: *anyopaque,
    answer: *const fn (context: *anyopaque, accept: bool, prompt_text: []const u8) bool,
};

/// Answer the simple dialog open on `tab`, from ANY thread (lane cdph's
/// BrowserHost.answerUserPrompt: the same call as the dialog's
/// DialogAnswer). False when none is open, or it was answered already.
pub fn answerUserPrompt(host: *BrowserHost, tab: TabId, accept: bool, prompt_text: []const u8) ?bool {
    if (comptime @hasDecl(BrowserHost, "answerUserPrompt")) return host.answerUserPrompt(tab, accept, prompt_text);
    return null;
}

/// How a client's command leaves a tab, for a dialog that is in the way of that.
pub const DialogLeave = browser.host_events.DialogLeave;

/// `tab` is left as `how` says, from ANY thread: the dialog that it stands in, if it is in the way of that, is answered no.
pub fn leaveUserPrompt(host: *BrowserHost, tab: TabId, how: DialogLeave) void {
    _ = host.leaveUserPrompt(tab, how);
}

/// `host`'s tab is another process's from now on, and its page goes on where nobody sees it, from ANY thread (BrowserHost.goUnseen).
pub fn goUnseen(host: *BrowserHost) void {
    host.goUnseen();
}

/// Dismiss the simple dialog open in the Browser, if any (any thread): the
/// answer a closing remote end gives one nobody else will (Chrome's
/// PageHandler::Disable answers a pending dialog false when no dialog
/// manager takes it).
pub fn dismissUserPrompt(host: *BrowserHost, allocator: std.mem.Allocator) void {
    if (comptime @hasDecl(BrowserHost, "userPromptOf") and @hasDecl(BrowserHost, "answerUserPrompt")) {
        const info = (host.userPromptOf(allocator) catch return) orelse return;
        defer info.deinit(allocator);
        _ = host.answerUserPrompt(info.tab, false, "");
    }
}

/// Browser thread. Start delivering host events to `listener`.
pub fn addListener(b: *Browser, listener: Listener) !void {
    if (comptime have_host_events) return b.addListener(listener);
}

pub fn removeListener(b: *Browser, listener: Listener) void {
    if (comptime have_host_events) return b.removeListener(listener);
}

/// Browser thread. Every call of the Browser's fetch observer reaches
/// `listener` from now on (null: nobody's) - the Browser keeps its thread's
/// slot of its network context (browser.FetchDispatch; GitHub #529).
pub fn setFetchListener(b: *Browser, listener: ?@import("fetch").network.observer.Observer) !void {
    return b.setFetchListener(listener);
}
