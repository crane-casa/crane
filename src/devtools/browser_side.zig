//! The remote end's record of one Browser (one browser context), on that
//! Browser's thread.
//!
//! It holds the Browser's attached page sessions, listens to the host's
//! events (tabs made and closed, frames, lane life1's navigation milestones)
//! and passes them on: milestones to every page session's handlers
//! (`onNavigation`), tab events to the devtools thread, whose target registry
//! turns them into Target.targetCreated / targetDestroyed / targetInfoChanged
//! and auto-attaches (Chrome: TargetHandler observes its
//! DevToolsAgentHosts the same way, content/browser/devtools/protocol/
//! target_handler.cc).
//!
//! Made by the devtools thread when it adopts a Browser; `install` and
//! `uninstall` run on the Browser thread (a posted task, then a blocking
//! call before the Browser stops), so no session outlives it.
//!
//! Reference counted (GH #199): the server holds the record for its
//! context's life, and every task posted to the Browser's thread that names
//! it holds it until the task has run or been dropped - the devtools
//! thread's, and the Browser thread's own (a navigation's end, domains/
//! page.zig NavigationEnd: GH #634).
//! The uninstall is a session message, which a pause of the Browser's
//! thread (the CPU throttle's debt, the debugger) runs ahead of the tasks
//! posted before it, and a task the devtools thread runs after the server's
//! StopTask can post one after it; either then runs after the server has
//! let go of the record. Blink's InspectorTaskRunner does the same: each
//! task it posts holds the runner (WrapRefCounted(this)), and once it is
//! disposed a task that runs does nothing (third_party/blink/renderer/core/
//! inspector/inspector_task_runner.cc, AppendTask and
//! TakeNextInterruptingTask; BSD-3, reproduced, not copied). Here a task
//! that runs after the uninstall (`uninstalled`, read on the Browser's
//! thread, where the uninstall runs) reaches neither the server nor the
//! Browser's listeners.

const std = @import("std");
const Allocator = std.mem.Allocator;
const invariant = @import("invariant");
const host_bridge = @import("host_bridge.zig");
const page_domains = @import("domains/page_domains.zig");
const PageSession = @import("page_session.zig").PageSession;
const WalkedList = @import("walked_list.zig").WalkedList;
const SessionLink = @import("outbound.zig").SessionLink;
const fetch_observer = @import("fetch_observer.zig");
const contexts = @import("contexts.zig");
const log_domain = @import("domains/log.zig");
const issues = @import("issues.zig");
const dom = @import("dom");
const platform = @import("platform");
const trace_events = @import("trace_events.zig");
const trace_pictures = @import("trace_pictures.zig");
const console_stamps = dom.console_stamps;
const console_messages = dom.console_messages;
const page_domain = @import("domains/page.zig");
const downloads_domain = @import("domains/downloads.zig");
const fetch_interception = @import("fetch_interception.zig");
const held_commands = @import("held_commands.zig");
const protocol = @import("protocol/root.zig");
const dispatch = @import("dispatch.zig");
const dom_events = @import("dom_events.zig");
const cookiestore = @import("cookiestore");
const worker_relay = @import("worker_relay.zig");
const frames = @import("frames.zig");
const worker_inspection = @import("html").worker_inspection;
const RemoteRenderer = @import("remote_renderer.zig").RemoteRenderer;
const held_tab = @import("held_tab.zig");

const log = std.log.scoped(.devtools);

/// What the devtools thread hears about a Browser's tabs.
pub const TargetEvent = union(enum) {
    /// `has_opener`: it can reach who opened it, as `window.opener`. `held`: it waits
    /// until the remote end releases it. `behind`: OWNED with a reference each, the links of the page halves whose thread has opened it, which
    /// wait for this to be heard as `navigated.held` do.
    tab_created: struct { tab: host_bridge.TabId, opened_by: ?host_bridge.OpenedBy, has_opener: bool, held: bool = false, behind: []*SessionLink = &.{} },
    tab_destroyed: struct { tab: host_bridge.TabId },
    /// A navigable's URL changed (a commit, or a same-document navigation):
    /// the devtools thread updates the target whose tab it is
    /// (Target.targetInfoChanged). `url` is OWNED by the event (allocated
    /// with the side's allocator).
    /// `page`: a tab's, the number of the page that it shows now among the tab's
    /// pages, those that the back/forward cache keeps included (frames.zig
    /// `Record.group`), and whether the one that it left is gone.
    /// `held`: OWNED with a reference each, the links of its tab's page halves that wait for this
    /// to be heard (outbound.zig `SessionLink.hold`): `drop` lets them go.
    /// `document`: the number of the one that the tab shows with it (host_bridge.shownBy); 0: it is a frame's, or shows no other one.
    navigated: struct { navigable: u64, url: []u8, cross_document: bool = true, document: u64 = 0, page: ?struct { number: u16, left_is_gone: bool } = null, held: []*SessionLink = &.{} },
    /// A tab's document title is known or changed (read when the parser
    /// pops its title element, as script changes it, at its document's
    /// DOMContentLoaded and load, and of a tab already open when the remote
    /// end came): the target's title in Target.getTargets, which no event
    /// tells (Chrome sends targetInfoChanged for a commit only). `title` is
    /// OWNED by the event.
    title_changed: struct { tab: host_bridge.TabId, title: []u8 },
    /// A page's process carried out Target.createTarget's making of `tab`: which tab it
    /// made (null: none). In one process that is a task of its own
    /// (browser_target.CreatedTab).
    tab_made: struct { tab: host_bridge.TabId, made: ?host_bridge.TabId },
    /// What a page of a process of its own logs (renderer_messages.zig). `text` is OWNED by the
    /// event.
    log: struct { tab: host_bridge.TabId, text: []u8 },
    /// The network's news for the sessions of a page of another renderer: of the script of a
    /// shared worker that it made in this one, a process of its own. `params` is OWNED by the event.
    page_hears: struct { page: worker_inspection.PageElsewhere, method: []const u8, params: []u8 },
    /// What its pages did, as a client records it (tracing.zig): a piece of dom.trace's, OWNED by the event. `is_last`: it
    /// writes no more. `thread`: for which recording (tracing.Asked).
    traced: struct { thread: u64, bytes: []u8, is_last: bool },
    /// A page's process has gone, however it went, and the thread that heard it ends:
    /// it is to be joined (Server.joinRenderer). A reference, the event's.
    process_gone: @import("ipc").Only(*RemoteRenderer),
    /// A page session's Runtime.runIfWaitingForDebugger: one of the tab's
    /// waiting sessions is done waiting (the hold is released when all are).
    run_if_waiting: struct { tab: host_bridge.TabId, session_id: [32]u8 },
    /// A simple dialog opened in the tab; the Browser thread waits in it.
    dialog_opening: struct { tab: host_bridge.TabId, answer: host_bridge.DialogAnswer },
    /// The tab's dialog closed (whoever answered it).
    dialog_closed: struct { tab: host_bridge.TabId },
    /// The tab closes, whoever has closed it, and its page's `pagehide` comes now (`Server.watchClosing`).
    tab_closes: struct { tab: host_bridge.TabId },
    /// A download of a page began, went on or ended. OWNED by the event.
    download: *downloads_domain.Change,
    /// The Browser crashed (host_events `crashed`; GH #418): every tab of it
    /// is gone. The devtools thread marks its page targets crashed and tells
    /// their sessions and discoverers (Inspector.targetCrashed,
    /// Target.targetCrashed). Nothing more of this Browser follows: the
    /// record stopped listening (`endWithCrashedBrowser`). It carries what
    /// the browser keeps of a crashed renderer (`CrashKeep`; GH #420), OWNED
    /// by the event: the devtools thread takes out of it what it wants. Null
    /// when there was no memory for it.
    crashed: ?*CrashKeep,

    /// What it carries goes with it: the devtools thread has heard it, or hears nothing any more.
    pub fn deinit(self: TargetEvent, allocator: Allocator) void {
        switch (self) {
            .navigated => |e| {
                allocator.free(e.url);
                BrowserSide.letGo(allocator, e.held);
            },
            .title_changed => |e| allocator.free(e.title),
            .log => |l| allocator.free(l.text),
            .traced => |t| allocator.free(t.bytes),
            .page_hears => |e| allocator.free(e.params),
            .download => |change| change.destroy(),
            .process_gone => |remote| remote.release(),
            .crashed => |keep| if (keep) |k| k.destroy(),
            .tab_created => |e| BrowserSide.letGo(allocator, e.behind),
            .tab_destroyed, .tab_made, .run_if_waiting, .dialog_opening, .dialog_closed, .tab_closes => {},
        }
    }
};

/// What Chrome's browser process keeps of a renderer that crashed, and so
/// the devtools thread keeps of a crashed Browser (GH #420): each tab's
/// history (the NavigationController) and window, and the cookies (the
/// browser context's). Made on the crashed Browser's thread before the
/// crash is posted (`make`), plain data in the side's allocator - nothing of
/// the crashed Browser's heap.
pub const CrashKeep = struct {
    const SessionAreas = @import("storage").SessionAreas;

    allocator: Allocator,
    tabs: std.ArrayListUnmanaged(Tab) = .empty,
    /// What the page's process said of its sessions' domains, by the line of each (GitHub #691).
    /// In one process each half has its own already (PageSession.keepAll).
    sessions: std.ArrayListUnmanaged(Session) = .empty,
    /// The Browser's cookies: its Profile's jar, which outlives it (BORROWED:
    /// the context holds the Profile), or a copy of its own jar (OWNED,
    /// `jar_owned`), installed into the Browser that replaces it.
    jar: ?*cookiestore.CookieJar = null,
    jar_owned: bool = false,
    /// How it ended, in the words of `Target.targetCrashed`.
    end: End = .{},
    /// Why a Browser of this process crashed.
    reason: CrashReason = .out_of_memory,

    pub const CrashReason = host_bridge.Browser.CrashReason;

    /// A Browser that reached its memory limit, as a renderer of Chrome's that did.
    pub const End = struct {
        status: []const u8 = "crashed",
        code: i32 = 5,

        /// The signals that Chrome 160's renderer ends by for each (December 28, 2026, on Linux).
        pub fn of(reason: CrashReason) End {
            return switch (reason) {
                .out_of_memory, .by_command => .{},
                .at_crash_address => .{ .code = 11 },
                .at_kill_address => .{ .status = "killed", .code = 15 },
            };
        }
    };

    pub const Session = struct { line: u64, kept: page_domains.Kept };

    pub const Tab = struct {
        tab: host_bridge.TabId,
        /// Page.getNavigationHistory's entries (strings OWNED).
        entries: []host_bridge.Browser.NavigationHistoryEntry,
        current: usize,
        window: ?@import("browser").viewport.WindowBounds,
        /// The tab's session history, saved past its documents
        /// (Browser.SavedHistory, OWNED): restored into the tab that revives
        /// it (B3; [rulings crash420-7, -8]). Null when it could not be
        /// saved: the revived tab starts on a history of its own.
        history: ?host_bridge.Browser.SavedHistory = null,
        /// What its pages had in their session storage, OWNED, for the same tab. Null: nothing.
        session_storage: ?*SessionAreas = null,
    };

    /// Browser thread, the Browser crashed: what it keeps.
    pub fn make(allocator: Allocator, browser: *host_bridge.Browser) ?*CrashKeep {
        const self = allocator.create(CrashKeep) catch return null;
        const reason = browser.crashed().?;
        self.* = .{ .allocator = allocator, .end = .of(reason), .reason = reason };
        const listed: ?[]host_bridge.TabInfo = host_bridge.listTabs(browser, allocator) catch null;
        defer if (listed) |tabs| host_bridge.freeTabs(allocator, tabs);
        for (listed orelse &.{}) |t| {
            // Saved first: the frames have gone with their documents, and the
            // steps of those that script made with them, so what is listed
            // here is what the revived tab lists. (One that is not kept is
            // loaded by its address.)
            var saved = browser.saveSessionHistory(t.id, allocator) catch continue;
            const kept = held_tab.listed(allocator, &saved) catch {
                saved.deinit(allocator);
                continue;
            };
            const one: Tab = .{ .tab = t.id, .entries = kept.entries, .current = kept.current, .window = @import("browser").viewport.windowBounds(browser.scope, t.id), .history = saved, .session_storage = browser.saveSessionStorage(t.id, allocator) catch null };
            self.tabs.append(allocator, one) catch freeTab(allocator, one);
        }
        // A Profile's jar outlives the Browser; a Browser's own is copied.
        if (browser.scope.profile != null) {
            self.jar = browser.cookie_jar;
        } else {
            self.jar = copyJar(allocator, browser.cookie_jar);
            self.jar_owned = self.jar != null;
        }
        return self;
    }

    fn freeEntry(allocator: Allocator, e: host_bridge.Browser.NavigationHistoryEntry) void {
        allocator.free(e.url);
        allocator.free(e.title);
        allocator.free(e.user_typed_url);
    }

    fn copyJar(allocator: Allocator, from: *cookiestore.CookieJar) ?*cookiestore.CookieJar {
        const jar = allocator.create(cookiestore.CookieJar) catch return null;
        jar.* = cookiestore.CookieJar.init(allocator);
        from.lock();
        defer from.unlock();
        var cookies = from.snapshot() catch {
            jar.deinit();
            allocator.destroy(jar);
            return null;
        };
        defer cookies.deinit(from.allocator);
        // (A jar keeps a copy of what it is given.)
        for (cookies.items) |*c| {
            defer c.deinit();
            jar.store(c.*) catch {};
        }
        return jar;
    }

    pub fn freeEntryOf(allocator: Allocator, e: host_bridge.Browser.NavigationHistoryEntry) void {
        freeEntry(allocator, e);
    }

    /// Free a tab's kept history (taken from a keep: `tabOf`).
    pub fn freeTab(allocator: Allocator, tab: Tab) void {
        for (tab.entries) |e| freeEntry(allocator, e);
        allocator.free(tab.entries);
        var history = tab.history;
        if (history) |*h| h.deinit(allocator);
        if (tab.session_storage) |areas| areas.release();
    }

    /// Free a kept jar this keep owned (taken from it).
    pub fn freeJar(allocator: Allocator, jar: *cookiestore.CookieJar) void {
        jar.deinit();
        allocator.destroy(jar);
    }

    /// The devtools thread: what the page's process said of the session whose half here `page` is.
    pub fn giveState(self: *CrashKeep, page: *PageSession) void {
        for (self.sessions.items) |*of| {
            if (of.line != page.line) continue;
            for (std.enums.values(page_domains.Keeps)) |domain| {
                const said = of.kept.messages.get(domain) orelse continue;
                if (page.kept.messages.get(domain)) |before| page.allocator.free(before);
                page.kept.messages.set(domain, said);
                of.kept.messages.set(domain, null);
            }
        }
    }

    pub fn tabOf(self: *CrashKeep, tab: host_bridge.TabId) ?*Tab {
        for (self.tabs.items) |*t| if (t.tab == tab) return t;
        return null;
    }

    pub fn destroy(self: *CrashKeep) void {
        for (self.tabs.items) |t| freeTab(self.allocator, t);
        self.tabs.deinit(self.allocator);
        for (self.sessions.items) |*s| s.kept.deinit(self.allocator);
        self.sessions.deinit(self.allocator);
        if (self.jar_owned) if (self.jar) |jar| {
            jar.deinit();
            self.allocator.destroy(jar);
        };
        self.allocator.destroy(self);
    }
};

/// The devtools thread's door: `post` may be called from any thread and
/// takes ownership of the event's slices.
pub const TargetSink = struct {
    context: *anyopaque,
    post: *const fn (context: *anyopaque, side: *BrowserSide, event: TargetEvent) void,
};

pub const BrowserSide = struct {
    /// Thread-safe.
    allocator: Allocator,
    /// The server's reference and one per task posted to the Browser's
    /// thread that names the record, from any thread (`retain`, `release`).
    refs: std.atomic.Value(u32) = .init(1),
    /// Browser thread only: `uninstall` has run. The server may be gone; a
    /// task that runs now reaches neither it nor the Browser's listeners.
    uninstalled: bool = false,
    host: *host_bridge.BrowserHost,
    /// The page's process this renderer is, in place of a Browser of `host`'s (GitHub
    /// #691): the tasks below are said to it. A reference. Set by the server before
    /// anything is posted.
    remote: ?@import("ipc").Only(*RemoteRenderer) = null,
    /// This Browser's half of every frame id (ids.zig), which one that takes its place has too: a tab
    /// keeps its id (Server.reviveRenderer).
    token: u64,
    /// Its half of what else its pages name - documents, requests, style sheets - which none has that
    /// takes its place: its client had the last page's, and would take the next one's for the same.
    /// Set before anything is posted.
    own_token: u64,
    /// The browser context id CDP names this Browser by.
    context_id: [32]u8,
    sink: TargetSink,
    /// Browser thread only: the attached page sessions.
    sessions: WalkedList(*PageSession) = .{},
    browser: ?*host_bridge.Browser = null,
    listening: bool = false,
    /// Whether the client asked for new tabs to wait for the debugger
    /// (Target.setAutoAttach {waitForDebuggerOnStart}); the devtools thread
    /// writes it, the Browser thread reads it when a page opens a tab.
    wait_for_debugger: std.atomic.Value(bool) = .init(false),
    /// Whether some client hears of the targets as they change (Target.setDiscoverTargets). The devtools thread sets it.
    is_discovered: std.atomic.Value(bool) = .init(false),
    /// Browser thread only: the fetch observer's state (fetch_observer.zig).
    fetch_state: fetch_observer.State = .{},
    /// Browser thread only: each tab's kept Log entries (domains/log.zig).
    log_storage: log_domain.Storage = .{},
    /// The tabs' issues, for an Audits.enable that comes (issues.zig).
    issues: issues.Storage = .{},
    /// Any thread (locked): the requests a session holds
    /// (fetch_interception.zig) - the devtools thread answers them.
    interceptions: fetch_interception.Table = .{},
    /// Browser thread only: each navigable's cross-document navigations in
    /// flight, whose sessions hold the commands the page answers until they
    /// end (held_commands.zig; Chrome's RenderFrameDevToolsAgentHost::
    /// navigation_requests_). domains/page.zig onBrowserMilestone keeps it.
    navigations: held_commands.InFlight = .{},
    /// Browser thread only: which navigables load now (domains/page.zig
    /// keeps it).
    loading: page_domain.Loading = .{},
    /// Any thread (locked): the tabs that a client is leaving.
    departures: Departures = .{},
    /// Browser thread only: the dialog open now is one of a tab that a client is leaving,
    /// answered as it opened: no session hears of it (domains/page.zig).
    dialog_unheard: bool = false,
    /// Browser thread only: the sessions whose DOM domain is enabled, which
    /// the DOM's probes reach through the Browser's sink (dom_events.zig).
    dom_agents: dom_events.Agents = .{},
    /// Browser thread only: the sessions whose Accessibility domain is
    /// enabled, which the same probes reach (dom_events.zig; lane a11y1).
    ax_agents: dom_events.Agents = .{},
    /// Browser thread only: the sessions whose DOMSnapshot domain is
    /// enabled, which the insertion and character data probes reach
    /// (dom_events.zig; lane cdp2a, GitHub #503).
    snapshot_agents: dom_events.Agents = .{},
    /// The sessions that watch their page's documents (document_watch.zig).
    watching: dom_events.Agents = .{},
    /// Its Browser's workers' door (worker_relay.zig), installed on the
    /// Browser's scope with this side (html.worker_inspection.Slot). A
    /// reference; the server gives it before the install (a side a test
    /// makes has none, and its Browser's workers are no targets).
    worker_door: ?*worker_relay.WorkerDoor = null,
    /// Browser thread only: 0-based (line, column) source start of parser-created
    /// `<style>` elements (keyed by `@intFromPtr(element)` with slab generation
    /// guard; cleared on `uninstall`/`destroy`).
    style_starts: std.AutoArrayHashMapUnmanaged(usize, StyleStart) = .empty,

    /// Any thread (locked): the streams that its tabs' commands made for a client to read
    /// (IO.read, on the devtools thread).
    streams: @import("streams.zig").Streams = .{},

    /// Any thread: who writes down what its pages do, while a client records them (tracing.zig).
    tracer: dom.trace.Recorder,
    /// Its last recording (tracing.Asked's `thread`). Of the thread that says `record` alone.
    recording: u64 = 0,
    /// The pictures of the trace that is written, on the Browser's thread.
    pictures: ?trace_pictures.Pictures = null,

    pub const StyleStart = struct {
        generation: u64,
        start_line: u32,
        start_col: u32,
    };

    pub fn recordStyleStart(self: *BrowserSide, element: *@import("runtime").Instance, start_line: u32, start_col: u32) void {
        const key = @intFromPtr(element);
        const gen = @import("runtime").SlabAllocator.generationOf(element);
        self.style_starts.put(self.allocator, key, .{
            .generation = gen,
            .start_line = start_line,
            .start_col = start_col,
        }) catch {};
    }

    pub fn styleStartOf(self: *const BrowserSide, element: *@import("runtime").Instance) ?StyleStart {
        const entry = self.style_starts.get(@intFromPtr(element)) orelse return null;
        if (entry.generation != @import("runtime").SlabAllocator.generationOf(element)) return null;
        return entry;
    }

    pub fn create(allocator: Allocator, host: *host_bridge.BrowserHost, token: u64, context_id: [32]u8, sink: TargetSink) Allocator.Error!*BrowserSide {
        const self = try allocator.create(BrowserSide);
        self.* = .{ .allocator = allocator, .host = host, .token = token, .own_token = token, .context_id = context_id, .sink = sink, .tracer = .{ .allocator = allocator } };
        return self;
    }

    /// Any thread: one more holder of the record - a task posted to its
    /// Browser's thread that names it, until that task has run or been
    /// dropped.
    pub fn retain(self: *BrowserSide) *BrowserSide {
        _ = self.refs.fetchAdd(1, .monotonic);
        return self;
    }

    /// Any thread: a holder lets go, and the last one frees the record -
    /// the server at its context's end (Server.freeContext), or the last
    /// task that named it, on the Browser's thread or wherever a dropped
    /// one is dropped. `uninstall` has run by then (or `install` never did).
    pub fn release(self: *BrowserSide) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        self.free();
    }

    fn free(self: *BrowserSide) void {
        invariant.assert(self.sessions.items.len == 0, @src());
        self.interceptions.deinit(self.allocator);
        self.streams.deinit(self.allocator);
        self.tracer.deinit();
        self.sessions.deinit(self.allocator);
        self.dom_agents.deinit(self.allocator);
        self.ax_agents.deinit(self.allocator);
        self.snapshot_agents.deinit(self.allocator);
        self.watching.deinit(self.allocator);
        self.style_starts.deinit(self.allocator);
        self.departures.deinit(self.allocator);
        if (self.worker_door) |door| door.release();
        if (self.remote) |remote| remote.release();
        self.allocator.destroy(self);
    }

    /// Browser thread: start listening to `browser`'s host events.
    pub fn install(self: *BrowserSide, browser: *host_bridge.Browser) !void {
        self.browser = browser;
        try host_bridge.addListener(browser, self.listener());
        self.listening = true;
        // The Browser's fetch listener: Network events, Fetch interception
        // (the Browser's fetch observer passes each call on; GitHub #529).
        try host_bridge.setFetchListener(browser, fetch_observer.observerFor(self));
        // The DOM's probes reach this Browser's DOM-enabled sessions.
        try dom_events.install(self, browser.scope);
        // What the browser itself says in its pages' consoles is a Log entry.
        (try browser.scope.of(console_messages.Slot)).listener = log_domain.listener(self);
        (try browser.scope.of(console_stamps.Slot)).listener = @import("domains/performance.zig").listener(self);
        // Its workers that start from now on are targets (GH #87).
        if (self.worker_door) |door| (try browser.scope.of(worker_inspection.Slot)).install(door.htmlDoor());
        // The tabs that exist already (the console's first tab, a WebDriver
        // session's): the devtools thread hears of them as of new ones.
        const tabs = try host_bridge.listTabs(browser, self.allocator);
        defer host_bridge.freeTabs(self.allocator, tabs);
        for (tabs) |t| {
            self.sink.post(self.sink.context, self, .{ .tab_created = .{ .tab = t.id, .opened_by = t.opened_by, .has_opener = t.has_opener } });
            // It has committed its document already: its URL and title.
            self.postNavigated(t.id, t.url, .there, &.{});
            if (t.title.len > 0) self.postTitle(t.id, t.title);
        }
        // And their realms are the inspector's from now on.
        contexts.onServed(self);
        page_domain.onServed(self);
    }

    /// Browser thread: the Browser crashed and ends right after this (GH
    /// #418): `uninstall`, but its sessions are ended with the Browser
    /// (PageSession.endWithBrowser) and not freed - the devtools thread
    /// still holds each, and frees it through DetachTask's drop once it lets
    /// go (exactly once, as for a session whose Browser went first).
    fn endWithCrashedBrowser(self: *BrowserSide) void {
        while (self.sessions.items.len > 0) {
            self.sessions.items[self.sessions.items.len - 1].endWithBrowser();
        }
        self.uninstall();
    }

    /// Browser thread: detach every session and stop listening.
    pub fn uninstall(self: *BrowserSide) void {
        self.uninstalled = true;
        if (self.browser) |b| {
            b.scope.trace.store(null, .release);
            self.host.engine_trace.drop(b);
            trace_pictures.end(self);
        }
        self.tracer.stop();
        while (self.sessions.items.len > 0) {
            self.sessions.items[self.sessions.items.len - 1].detach();
        }
        if (self.listening) {
            if (self.browser) |b| {
                host_bridge.removeListener(b, self.listener());
                host_bridge.setFetchListener(b, null) catch {};
                dom_events.uninstall(b.scope);
                if (b.scope.existing(console_messages.Slot)) |slot| slot.listener = null;
                if (b.scope.existing(console_stamps.Slot)) |slot| slot.listener = null;
                if (b.scope.existing(worker_inspection.Slot)) |slot| slot.uninstall();
            }
            self.listening = false;
        }
        self.fetch_state.deinit(self.allocator);
        self.fetch_state = .{};
        // Every session detached (its holds let go); none is left. The
        // table itself goes with the record (`free`): `uninstallAndWait` on
        // the devtools thread still lets go of blocking holds until this has
        // run, and a fetch task this uninstall overtook still looks in it.
        fetch_interception.release(self, null, .any);
        self.log_storage.deinit(self.allocator);
        self.issues.deinit(self.allocator);
        // No session is left to hold for a navigation still in flight.
        self.navigations.deinit(self.allocator);
        self.loading.deinit(self.allocator);
    }

    /// Any thread: what its pages do is written down as `asked`, or null, no more. The pieces go to the devtools thread, or
    /// to the browser's process, as the other news of its do.
    pub fn record(self: *BrowserSide, asked: ?@import("tracing.zig").Asked) void {
        const its = asked orelse {
            self.host.setTrace(null);
            // What the engine says it says on its page's thread, which may have to be asked to end.
            if (!self.tracer.wants(.profile_chunk) and !self.tracer.wants(.minor_gc)) self.tracer.stop();
            return trace_events.EngineTask.post(self, self.recording, false, null);
        };
        self.recording = its.thread;
        self.tracer.start(.{ .process = platform.currentProcessNumber(), .thread = its.thread, .frames = self.token, .others = self.own_token }, its.kinds, .{ .context = self, .take = traced });
        self.host.setTrace(&self.tracer);
        trace_events.EngineTask.post(self, its.thread, true, if (its.pictures) |pictures| trace_pictures.of(pictures) else null);
        if (its.names_frames) trace_events.FramesTask.post(self);
    }

    /// Who writes down what its pages do, if a client wants `kind` of it now. Browser thread.
    pub fn recorderOf(self: *const BrowserSide, kind: dom.trace.Kind) ?*dom.trace.Recorder {
        return dom.trace.on((self.browser orelse return null).scope, kind);
    }

    fn traced(context: *anyopaque, thread: u64, bytes: []u8, is_last: bool) void {
        const self: *BrowserSide = @ptrCast(@alignCast(context));
        self.sink.post(self.sink.context, self, .{ .traced = .{ .thread = thread, .bytes = bytes, .is_last = is_last } });
    }

    fn listener(self: *BrowserSide) host_bridge.Listener {
        return .{ .context = self, .on_event = onHostEvent };
    }

    fn onHostEvent(context: *anyopaque, event: *const host_bridge.HostEvent) void {
        const self: *BrowserSide = @ptrCast(@alignCast(context));
        switch (event.*) {
            .tab_created => |created| self.sink.post(self.sink.context, self, .{ .tab_created = .{
                .tab = created.tab,
                .opened_by = created.opened_by,
                .has_opener = created.opener != null,
                .held = created.held,
                .behind = if (created.opened_by != null) self.holdForOpened() else &.{},
            } }),
            .tab_destroyed => |destroyed| {
                log_domain.tabGone(self, destroyed.tab);
                self.issues.forget(self.allocator, destroyed.tab);
                // A tab closed while it navigated: its navigations go with
                // it (its sessions detach, dropping what they held).
                self.navigations.forget(destroyed.tab);
                self.streams.closeAllOf(self.allocator, destroyed.tab);
                // (Another tab in its process may end that, and what is not sent yet with it.)
                self.tracer.flush();
                self.sink.post(self.sink.context, self, .{ .tab_destroyed = .{ .tab = destroyed.tab } });
            },
            .navigation => |milestone| self.fanOutNavigation(milestone),
            // Script reached a frame on its initial about:blank: in a tab with
            // no session, its context is made known now (contexts.onServedTouch).
            .frame_touched => |touched| @import("contexts.zig").onServedTouch(self, touched.navigable),
            // The Browser crashed and ends on this thread right after: the
            // devtools thread hears it once, and nothing after - its end's
            // tab_destroyed would remove targets Chrome keeps listed.
            .crashed => {
                // Nothing more of the dead page reaches the client - its
                // inspector's end would answer pending evaluations - and the
                // ids each page half still awaits are final when the
                // devtools thread takes them to wait for the tab's reload
                // (Server.rendererCrashed; GH #420): every half's link ends
                // before the crash is posted.
                // Each session's state as it is now, kept to restore on the
                // tab's new Browser (PageSession.keepAll) - before anything
                // of it ends.
                for (self.sessions.items) |s| s.keepAll();
                for (self.sessions.items) |s| s.link.end();
                const keep: ?*CrashKeep = if (self.browser) |b| CrashKeep.make(self.allocator, b) else null;
                self.sink.post(self.sink.context, self, .{ .crashed = keep });
                self.endWithCrashedBrowser();
            },
            // The host ended the Browser's pages at a shutdown, and the
            // Browser ends on this thread right after (BrowserHost.endPages;
            // GH #161): what this side keeps here goes now, as at a crash -
            // the uninstall the devtools thread posts from now on is dropped
            // - and nothing is told: a renderer terminated at shutdown is no
            // crash.
            .ended_by_host => self.endWithCrashedBrowser(),
            // Lane cdph's dialog events (named, so this compiles before they
            // exist): the devtools thread keeps the open dialog's answer.
            inline else => |payload, tag| {
                if (comptime std.mem.eql(u8, @tagName(tag), "download")) {
                    const change = downloads_domain.Change.copy(self.allocator, payload) catch return;
                    self.sink.post(self.sink.context, self, .{ .download = change });
                } else if (comptime std.mem.eql(u8, @tagName(tag), "dialog_opening")) {
                    // This listener hears first: the sessions' were added after it.
                    self.dialog_unheard = self.departures.answers(payload.tab, payload.kind, payload.closing);
                    if (self.dialog_unheard) {
                        payload.claim.* = .clients;
                        _ = payload.answer.answer(payload.answer.context, false, "");
                        return;
                    }
                    self.sink.post(self.sink.context, self, .{ .dialog_opening = .{ .tab = payload.tab, .answer = payload.answer } });
                } else if (comptime std.mem.eql(u8, @tagName(tag), "dialog_closed")) {
                    // The page's user has it stay.
                    if (payload.kind == .beforeunload and !payload.accepted) @import("domains/runtime.zig").arrived(self, payload.tab);
                    if (self.dialog_unheard) return;
                    self.sink.post(self.sink.context, self, .{ .dialog_closed = .{ .tab = payload.tab } });
                }
            },
        }
    }

    /// Every attached page session's handlers hear the milestone, in order.
    /// A handler compares the milestone's navigable with its session's tab.
    /// A commit or a same-document navigation then tells the devtools thread
    /// the navigable's new URL (Target.targetInfoChanged), after the
    /// sessions' own events for it: Chrome 157 sends a commit's
    /// targetInfoChanged after Page.frameNavigated (TargetHandler hears
    /// DevToolsAgentHostNavigated from DidFinishNavigation, once the frame
    /// has committed; tests/devtools/mcp1_target_title_test.zig).
    fn fanOutNavigation(self: *BrowserSide, milestone: *const host_bridge.Milestone) void {
        fetch_observer.onMilestone(self, milestone);
        log_domain.onMilestone(self, milestone);
        issues.onMilestone(self, milestone);
        page_domain.onBrowserMilestone(self, milestone);
        trace_events.onMilestone(self, milestone);
        switch (milestone.event) {
            // A top-level document's title, once its parser has had the
            // <title>, for Target.getTargets (Chrome's WebContents title;
            // no event tells it). The parser's pop of the title element
            // reports it sooner (dom.inspector_probes.titleMayHaveChanged).
            // Of a document that is shown again, at the entry it is shown at
            // (GitHub #567).
            .dom_content_loaded => |d| self.postTitleOf(milestone.navigable_id, d.document),
            .load => |d| self.postTitleOf(milestone.navigable_id, d.document),
            .reactivated => |d| self.postTitleOf(milestone.navigable_id, d.document),
            else => {},
        }
        // The devtools thread ends the sessions on the workers of the page that was left, and says so first (GitHub #1967).
        const held: []*SessionLink = if (milestone.event == .committed) self.holdForWorkers(milestone.navigable_id) else &.{};
        // (A handler may detach its session: a tab's close.)
        var walk: WalkedList(*PageSession).Walk = undefined;
        self.sessions.begin(&walk);
        defer walk.over();
        while (walk.next()) |session| {
            inline for (@typeInfo(page_domains.Handlers).@"struct".decl_names) |name| {
                const H = @field(page_domains.Handlers, name);
                if (comptime @hasDecl(H, "onNavigation")) H.onNavigation(session, milestone);
            }
        }
        switch (milestone.event) {
            // A tab that a page opened has no URL for a client before its first
            // page, as in Chrome.
            // What the page says behind this, its load event among it, waits until the clients have heard of the target's new address
            // (GitHub #1757).
            .committed => |c| if (c.kind != .initialization or self.popup(milestone.navigable_id) == null) self.postNavigated(milestone.navigable_id, c.url, .committed, self.holdForTarget(milestone.navigable_id, held)) else letGo(self.allocator, held),
            .stayed => |c| self.postNavigated(milestone.navigable_id, c.url, .stayed, self.holdForTarget(milestone.navigable_id, &.{})),
            .same_document => |c| if (if (self.popup(milestone.navigable_id)) |bc| !frames.isNew(bc) else true) self.postNavigated(milestone.navigable_id, c.url, .same_document, self.holdForTarget(milestone.navigable_id, &.{})),
            .navigable_destroyed => |gone| contexts.onServedEnd(self, milestone.navigable_id, gone.with),
            .unloading => {
                for (self.sessions.items) |session| {
                    if (session.tab == milestone.navigable_id) session.leaving = true;
                }
                self.sink.post(self.sink.context, self, .{ .tab_closes = .{ .tab = milestone.navigable_id } });
            },
            .unloaded => for (self.sessions.items) |session| {
                if (session.tab == milestone.navigable_id) session.link.end();
            },
            else => {},
        }
        page_domain.onBrowserMilestoneTold(self, milestone);
    }

    /// Navigable `id`, if it is a tab that a page opened.
    fn popup(self: *BrowserSide, id: u64) ?*frames.BrowsingContext {
        const b = self.browser orelse return null;
        const navigables = @import("dom").browser_state.existingNavigablesIn(b.scope) orelse return null;
        const bc = navigables.byId(id) orelse return null;
        return if (bc.parent == null and bc.is_created_by_web_content) bc else null;
    }

    /// The links of tab `navigable`'s page halves that have sessions on its workers, held. OWNED (`letGo`).
    fn holdForWorkers(self: *BrowserSide, navigable: u64) []*SessionLink {
        var links: std.ArrayListUnmanaged(*SessionLink) = .empty;
        for (self.sessions.items) |session| {
            // (Of a page in a process of its own the browser's knows it: `SessionLink.Away.hold`.)
            if (session.tab != navigable or session.link.away == null and !session.link.has_workers.load(.acquire)) continue;
            links.append(self.allocator, session.link) catch break;
            session.link.retain().hold();
        }
        return links.toOwnedSlice(self.allocator) catch {
            for (links.items) |link| {
                link.letGo();
                link.release();
            }
            links.deinit(self.allocator);
            return &.{};
        };
    }

    /// The links of all page halves of tab `navigable`, held, and `held`, taken, where a client hears of its target. OWNED (`letGo`).
    fn holdForTarget(self: *BrowserSide, navigable: u64, held: []*SessionLink) []*SessionLink {
        if (!self.is_discovered.load(.acquire)) return held;
        var on_it: usize = 0;
        for (self.sessions.items) |session| on_it += @intFromBool(session.tab == navigable);
        if (on_it == 0) return held;
        const all = self.allocator.alloc(*SessionLink, held.len + on_it) catch return held;
        @memcpy(all[0..held.len], held);
        self.allocator.free(held);
        var at = held.len;
        for (self.sessions.items) |session| if (session.tab == navigable) {
            all[at] = session.link.retain();
            session.link.hold();
            at += 1;
        };
        return all;
    }

    /// A page has opened a tab: the links of this thread's page halves, held. What a page says next reaches a client behind the news of the
    /// tab, which the devtools thread tells (GitHub #2137). None in a page's process, for which the browser's does it (remote_renderer.zig).
    /// OWNED (`letGo`).
    fn holdForOpened(self: *BrowserSide) []*SessionLink {
        var links: std.ArrayListUnmanaged(*SessionLink) = .empty;
        for (self.sessions.items) |session| {
            if (session.link.away != null) continue;
            links.append(self.allocator, session.link) catch break;
            session.link.retain().hold();
        }
        return links.toOwnedSlice(self.allocator) catch {
            for (links.items) |link| {
                link.letGo();
                link.release();
            }
            links.deinit(self.allocator);
            return &.{};
        };
    }

    /// `held` (`holdForWorkers`, `holdForTarget`, `holdForOpened`), taken.
    pub fn letGo(allocator: Allocator, held: []*SessionLink) void {
        for (held) |link| {
            link.letGo();
            link.release();
        }
        allocator.free(held);
    }

    /// `held` is taken.
    fn postNavigated(self: *BrowserSide, navigable: u64, url: []const u8, how: enum { there, committed, stayed, same_document }, held: []*SessionLink) void {
        const owned = self.allocator.dupe(u8, url) catch return letGo(self.allocator, held);
        const records = if (self.browser) |b| @import("frames.zig").of(b) else null;
        self.sink.post(self.sink.context, self, .{ .navigated = .{
            .navigable = navigable,
            .url = owned,
            .cross_document = how != .same_document,
            .document = if (how == .committed) if (self.browser) |b| host_bridge.shownBy(b, navigable).document else 0 else 0,
            .page = if (records) |known| switch (how) {
                .there => .{ .number = known.groupOf(navigable), .left_is_gone = false },
                .committed => .{ .number = known.groupOf(navigable), .left_is_gone = known.turn.tab == navigable and !known.turn.left_is_kept },
                .stayed, .same_document => null,
            } else null,
            .held = held,
        } });
    }

    fn postTitle(self: *BrowserSide, tab: host_bridge.TabId, title: []const u8) void {
        const owned = self.allocator.dupe(u8, title) catch return;
        self.sink.post(self.sink.context, self, .{ .title_changed = .{ .tab = tab, .title = owned } });
    }

    /// The title of `ref`, a tab's active document (a frame's is no
    /// target's), for the devtools thread, which reports it when it moved.
    fn postTitleOf(self: *BrowserSide, navigable: u64, ref: host_bridge.MilestoneDocument) void {
        const b = self.browser orelse return;
        const navigables = @import("dom").browser_state.existingNavigablesIn(b.scope) orelse return;
        const bc = navigables.byId(navigable) orelse return;
        if (bc.parent != null) return;
        const document: *@import("runtime").Instance = @ptrCast(@alignCast(ref.document));
        if (@import("runtime").SlabAllocator.generationOf(document) != ref.generation) return;
        if (bc.getActiveDocument() != ref.document) return;
        var title = @import("interfaces").Document.get_title(document) catch return;
        defer title.deinit(document.ctx.allocator);
        // The browser's record of the tab's current history step too (CDP
        // Page.getNavigationHistory's title: Chrome's entry title).
        b.recordNavigationEntryTitle(navigable, title.asSlice());
        self.postTitle(navigable, title.asSlice());
    }

    /// dom.inspector_probes.titleMayHaveChanged: `document`'s title element
    /// or its text changed. A tab's active document's title goes to the
    /// devtools thread, which keeps it for the target's info (Blink:
    /// Document::UpdateTitle -> LocalFrameClient::DispatchDidReceiveTitle ->
    /// WebContents title, which Target.getTargets reads); a frame's is no
    /// target's.
    pub fn documentTitleMayHaveChanged(self: *BrowserSide, document: *@import("runtime").Instance) void {
        const b = self.browser orelse return;
        const navigables = @import("dom").browser_state.existingNavigablesIn(b.scope) orelse return;
        for (navigables.contexts()) |bc| {
            if (bc.parent != null or bc.is_closed) continue;
            if (bc.getActiveDocument() != @as(*anyopaque, @ptrCast(document))) continue;
            var title = @import("interfaces").Document.get_title(document) catch return;
            defer title.deinit(document.ctx.allocator);
            b.recordNavigationEntryTitle(bc.id, title.asSlice());
            self.postTitle(bc.id, title.asSlice());
            return;
        }
    }

    /// The attached sessions on `tab`, into `out`; returns how many.
    pub fn sessionsOn(self: *BrowserSide, tab: host_bridge.TabId, out: []*PageSession) usize {
        var n: usize = 0;
        for (self.sessions.items) |s| {
            if (s.tab != tab) continue;
            if (n < out.len) out[n] = s;
            n += 1;
        }
        return @min(n, out.len);
    }
};

// ============================================================================
// Tasks the devtools thread posts to the Browser (host_bridge.BrowserHost.post)
// ============================================================================

/// Install `side` on its Browser.
pub const InstallTask = struct {
    side: *BrowserSide,

    pub fn post(side: *BrowserSide) !void {
        // A page's process has a record of its own, and installs that.
        if (side.remote != null) return;
        const task = try side.allocator.create(InstallTask);
        task.* = .{ .side = side.retain() };
        if (!side.host.post(task, run, drop)) return error.BrowserGone;
    }

    fn run(context: ?*anyopaque, browser: *host_bridge.Browser) void {
        const task: *InstallTask = @ptrCast(@alignCast(context.?));
        const side = task.side;
        side.allocator.destroy(task);
        defer side.release();
        // Disposed before it got here (its uninstall, a session message,
        // overtook it in a pause): nothing to listen for.
        if (side.uninstalled) return;
        side.install(browser) catch |err| log.warn("devtools: listening to the Browser's events failed: {t}", .{err});
    }

    fn drop(context: ?*anyopaque) void {
        const task: *InstallTask = @ptrCast(@alignCast(context.?));
        const side = task.side;
        side.allocator.destroy(task);
        side.release();
    }
};

/// Install `side` on its Browser and wait until it has: the remote end's
/// start (Server.start), from a thread that is not the Browser's. `install`
/// posts a tab_created for every tab that exists already, so those reach
/// the devtools thread's inbox before any connection is accepted - a
/// client's first Target.setAutoAttach finds the console's first tab as an
/// existing target, attached not waiting and before its reply, as Chrome's
/// browser process knows its tabs when the client connects (lane cdpr's
/// Playwright replay: posted and not waited for, the tab could arrive after
/// setAutoAttach and be attached as a new, held target). A session message
/// (host_bridge.postSessionMessage), so a Browser already sitting in a
/// simple dialog's or a pause's nested loop runs it.
pub fn installAndWait(side: *BrowserSide) void {
    const Wait = struct {
        side: *BrowserSide,
        /// 1 once the install ran, or the Browser went without it.
        done: std.atomic.Value(u32) = .init(0),

        fn run(context: ?*anyopaque, browser: *host_bridge.Browser) void {
            const self: *@This() = @ptrCast(@alignCast(context.?));
            self.side.install(browser) catch |err| log.warn("devtools: listening to the Browser's events failed: {t}", .{err});
            self.signal();
        }

        fn drop(context: ?*anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(context.?));
            self.signal();
        }

        fn signal(self: *@This()) void {
            self.done.store(1, .release);
            futexIo().futexWake(u32, &self.done.raw, 1);
        }
    };
    var wait: Wait = .{ .side = side };
    // False: the Browser has gone, and `drop` ran already.
    if (!host_bridge.postSessionMessage(side.host, &wait, Wait.run, Wait.drop)) {
        log.warn("devtools: the Browser did not take the remote end's listener: it has gone", .{});
        return;
    }
    while (wait.done.load(.acquire) == 0) {
        futexIo().futexWaitTimeout(u32, &wait.done.raw, 0, .{ .duration = .{ .raw = .fromMilliseconds(20), .clock = .awake } }) catch {};
    }
}

/// Attach an allocated session.
///
/// A session's attach (AttachTask), its messages (MessageTask) and its
/// detach (DetachTask) all go as session messages (host_bridge.
/// postSessionMessage), so they run in the order they were posted - and
/// inside a debugger pause, whose nested loop runs session messages and no
/// other task. Posted as ordinary tasks, an attach or a detach waited out the
/// pause while the session's messages and the server's uninstall ran inside
/// it: a message found its session not attached yet and went unanswered, and
/// a detach ran after the uninstall had freed its session (CDP part 1 gap 6).
/// Blink orders them the same way: "devtools relies on a disconnect handler
/// for detaching and is sensitive to reordering of detach and attach", so a
/// session's attach goes to the task runner its messages use, through the
/// InspectorTaskRunner that interrupts a paused or busy V8
/// (third_party/blink/renderer/core/inspector/devtools_agent.cc,
/// IOAgent::AttachDevToolsSession, DevToolsAgent::AttachDevToolsSessionImpl).
pub const AttachTask = struct {
    session: *PageSession,
    /// Held (`retain` at the post, `release` once run or dropped), as by
    /// every task posted to the Browser's thread that names the record (GH
    /// #199, #634). Unheld, it relied on an order: every attach is posted
    /// by the devtools thread for a session of a live context, and the
    /// server's stop and a context's disposal end every session (their
    /// queued attaches with them, PendingTab.forget) and mark the context
    /// disposed - whose later tab events it drops - before they post the
    /// uninstall, so no attach was queued behind it. Held, it needs none.
    side: *BrowserSide,

    pub fn post(side: *BrowserSide, session: *PageSession) !void {
        if (side.remote) |remote| return remote.attach(session);
        const task = try side.allocator.create(AttachTask);
        task.* = .{ .session = session, .side = side.retain() };
        if (!host_bridge.postSessionMessage(side.host, task, run, drop)) return error.BrowserGone;
    }

    fn run(context: ?*anyopaque, browser: *host_bridge.Browser) void {
        const task: *AttachTask = @ptrCast(@alignCast(context.?));
        const side = task.side;
        const session = task.session;
        // The task goes before the record it is allocated from may.
        side.allocator.destroy(task);
        defer side.release();
        // The record stopped listening - the Browser crashed and ends now
        // (`endWithCrashedBrowser`), or the server let go: the session stays
        // unattached, and its DetachTask's drop frees it.
        if (side.uninstalled) return;
        session.attach(side, browser) catch {
            log.warn("devtools: out of memory attaching a session", .{});
        };
    }

    fn drop(context: ?*anyopaque) void {
        // The Browser went before the attach ran: the detach that follows
        // (posted later) frees the session through its own drop.
        const task: *AttachTask = @ptrCast(@alignCast(context.?));
        const side = task.side;
        side.allocator.destroy(task);
        side.release();
    }
};

/// The tabs that a client is leaving: a navigation, a reload or a history step of its (`MessageTask.postUrgent`), the close of the page
/// or a stop (browser_target.zig `CloseTabTask.ask`, `StopLoadingTask`) is on its way to the Browser's thread, which may stand in a
/// dialog of the tab, or come to one before it gets there - a script with a second question, a command sent before. The command would
/// wait behind each of them, for good where nobody answers (GitHub #1897, #1864): so the open one is answered no, as at
/// Target.closeTarget, and one that opens meanwhile is as it opens, where it is in the way of what the client asks for
/// (user_prompts.zig `Leave`). That one no session hears of: a client that answered it would be told that there is none.
///
/// Chrome 160 takes the page away at once in the first case, and in the second answers the command and leaves the page standing. The
/// question whether the page may be left for an address stays there when that navigation has ended, and the next answer to it is that of
/// a later command which has one to ask. Here it goes with its navigation, and the later command asks its own ([ruling cmds1-63]). Once
/// the command runs the page's questions are the sessions' again, beforeunload's of this very navigation among them.
const Departures = struct {
    mutex: std.Io.Mutex = .init,
    /// One for each command.
    entries: std.ArrayListUnmanaged(Entry) = .empty,

    const Entry = struct { tab: host_bridge.TabId, how: host_bridge.DialogLeave };

    fn add(self: *Departures, allocator: Allocator, entry: Entry) Allocator.Error!void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        try self.entries.append(allocator, entry);
    }

    fn remove(self: *Departures, entry: Entry) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        for (self.entries.items, 0..) |its, i| if (std.meta.eql(its, entry)) {
            _ = self.entries.swapRemove(i);
            return;
        };
    }

    /// Whether a dialog of `kind` that opens in `tab` is answered no by one of them.
    fn answers(self: *Departures, tab: host_bridge.TabId, kind: @import("browser").host_events.DialogKind, closing: bool) bool {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        for (self.entries.items) |its| if (its.tab == tab and its.how.answers(kind, closing)) return true;
        return false;
    }

    fn has(self: *Departures, entry: Entry) bool {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        for (self.entries.items) |its| if (std.meta.eql(its, entry)) return true;
        return false;
    }

    fn deinit(self: *Departures, allocator: Allocator) void {
        self.entries.deinit(allocator);
    }
};

/// One of the `Departures`, for as long as its command is on its way: `end` it once, whatever becomes of the command.
pub const Departure = struct {
    /// Held; null: over, or there was no memory for it.
    side: ?*BrowserSide = null,
    tab: host_bridge.TabId = 0,
    how: host_bridge.DialogLeave = .goes,

    /// A client leaves `tab` as `how` says. First the tab is listed, and then the dialog that is open is answered: one that opens between
    /// the two is answered by either.
    pub fn begin(side: *BrowserSide, tab: host_bridge.TabId, how: host_bridge.DialogLeave) Departure {
        var self: Departure = .{ .tab = tab, .how = how };
        if (side.departures.add(side.allocator, .{ .tab = tab, .how = how })) self.side = side.retain() else |_| {}
        host_bridge.leaveUserPrompt(side.host, tab, how);
        return self;
    }

    /// Whether one like it is on its way.
    pub fn isBegun(side: *BrowserSide, tab: host_bridge.TabId, how: host_bridge.DialogLeave) bool {
        return side.departures.has(.{ .tab = tab, .how = how });
    }

    /// Stop the script that `tab` runs now, for a navigation that its page's thread does not come to: while the tab is on its way from
    /// `document` (host_bridge.shownBy; null: in any case) - or while the navigation still waits for the thread, and the tab is not on
    /// its way at all. A script may begin to stand behind the word that goes ahead of a navigation and before the navigation itself
    /// (server.zig `watchNavigate`): then nothing had begun yet, and nobody stopped it (GitHub #2275).
    pub fn abortScript(side: *BrowserSide, tab: host_bridge.TabId, document: ?u64) void {
        host_bridge.abortTabScript(side.host, tab, if (isBegun(side, tab, .goes)) null else document);
    }

    /// The Browser's thread has come to it, or never will.
    pub fn end(self: *Departure) void {
        const side = self.side orelse return;
        self.side = null;
        side.departures.remove(.{ .tab = self.tab, .how = self.how });
        side.release();
    }
};

/// One client message for a session; `raw` is OWNED by the task.
pub const MessageTask = struct {
    session: *PageSession,
    raw: []u8,
    allocator: Allocator,
    /// Until the message runs or is dropped.
    departs: Departure = .{},
    /// It asks nothing of the page, and may run between two steps of a script of it, for which nothing changes meanwhile.
    is_beside: bool = false,

    pub fn post(side: *BrowserSide, session: *PageSession, raw: []const u8) !void {
        if (side.remote) |remote| return remote.message(session, .in_order, raw);
        const task = try make(side, session, raw);
        // Into the Browser thread's nested loop while it is paused (the
        // debugger, a dialog), else in order with every other command.
        if (!host_bridge.postSessionMessage(side.host, task, run, drop)) return error.BrowserGone;
    }

    /// `post` for a message that asks nothing of the page
    /// (Server.goesBesideDialogs): one that stands in a dialog does not hold
    /// it up. A client asks for the history first when it goes back.
    pub fn postBesideDialogs(side: *BrowserSide, session: *PageSession, raw: []const u8) !void {
        if (side.remote) |remote| return remote.message(session, .beside_dialogs, raw);
        const task = try make(side, session, raw);
        task.is_beside = true;
        if (!host_bridge.postSessionMessageBesideDialogs(side.host, task, run, drop, isAttached)) return error.BrowserGone;
    }

    /// The Browser's thread: whether the session's attach, which waits as any other, was before it. (It went before that where the page
    /// stood as its client came, and nobody answered it.)
    fn isAttached(context: ?*anyopaque) bool {
        const task: *const MessageTask = @ptrCast(@alignCast(context.?));
        return task.session.attached;
    }

    /// `post` for the client's input (host_bridge.postSessionMessageOfInput).
    pub fn postInput(side: *BrowserSide, session: *PageSession, raw: []const u8) !void {
        if (side.remote) |remote| return remote.message(session, .input, raw);
        const task = try make(side, session, raw);
        if (!host_bridge.postSessionMessageOfInput(side.host, task, run, drop)) return error.BrowserGone;
    }

    /// `post` for a message that starts a navigation (Page.navigate,
    /// Page.reload, Page.navigateToHistoryEntry): its turn runs at the
    /// Browser loop's next task boundary, after the session's earlier
    /// messages, not behind the page's queued tasks
    /// (host_bridge.postSessionMessageUrgent; GH #220). No dialog of the
    /// tab holds it (`Departures`).
    pub fn postUrgent(side: *BrowserSide, session: *PageSession, raw: []const u8) !void {
        if (side.remote) |remote| return remote.message(session, .navigation, raw);
        const task = try make(side, session, raw);
        task.departs = .begin(side, session.tab, .goes);
        if (!host_bridge.postSessionMessageUrgent(side.host, task, run, drop)) return error.BrowserGone;
    }

    /// The task, its copy of `raw` made. A post that is refused has run
    /// `drop` already, which frees both: the callers undo nothing after it
    /// (an errdefer freed the task a second time when the Browser had gone -
    /// a crashed one's, GH #420).
    fn make(side: *BrowserSide, session: *PageSession, raw: []const u8) Allocator.Error!*MessageTask {
        const task = try side.allocator.create(MessageTask);
        errdefer side.allocator.destroy(task);
        task.* = .{ .session = session, .raw = try side.allocator.dupe(u8, raw), .allocator = side.allocator };
        return task;
    }

    fn run(context: ?*anyopaque, browser: *host_bridge.Browser) void {
        const task: *MessageTask = @ptrCast(@alignCast(context.?));
        defer drop(context);
        task.departs.end();
        // Its tab closing: dropped, as the session's detach will be (GH #130).
        if (task.session.closing.load(.acquire)) return;
        // What another page had written to localStorage before the client sent this is there, where no task of the page has come to it as
        // well: at a breakpoint, and in the pauses of a page whose processor is slowed down for a client (GitHub #2204).
        if (!task.is_beside) @import("dom").storage_events.hearNow(browser.scope);
        if (task.session.attached) task.session.handleMessage(task.raw);
    }

    fn drop(context: ?*anyopaque) void {
        const task: *MessageTask = @ptrCast(@alignCast(context.?));
        task.departs.end();
        const allocator = task.allocator;
        allocator.free(task.raw);
        allocator.destroy(task);
    }
};

/// The cookies a crashed Browser had of its own (CrashKeep.jar, OWNED by the
/// task) stored into the Browser that replaces it (GH #420).
pub const JarTask = struct {
    jar: *cookiestore.CookieJar,
    allocator: Allocator,

    pub fn post(side: *BrowserSide, jar: *cookiestore.CookieJar) void {
        const task = side.allocator.create(JarTask) catch return CrashKeep.freeJar(side.allocator, jar);
        task.* = .{ .jar = jar, .allocator = side.allocator };
        _ = side.host.post(task, run, drop);
    }

    fn run(context: ?*anyopaque, browser: *host_bridge.Browser) void {
        const task: *JarTask = @ptrCast(@alignCast(context.?));
        defer drop(context);
        task.jar.lock();
        var cookies = task.jar.snapshot() catch {
            task.jar.unlock();
            return;
        };
        task.jar.unlock();
        defer cookies.deinit(task.jar.allocator);
        const into = browser.cookie_jar;
        into.lock();
        defer into.unlock();
        for (cookies.items) |*c| {
            defer c.deinit();
            into.store(c.*) catch {};
        }
    }

    fn drop(context: ?*anyopaque) void {
        const task: *JarTask = @ptrCast(@alignCast(context.?));
        CrashKeep.freeJar(task.allocator, task.jar);
        task.allocator.destroy(task);
    }
};

/// A crashed tab's Page.reload on its new renderer (GH #420): after the
/// attaches of its sessions (session messages before this one), the tab -
/// made again with the crashed tab's session history (B3,
/// Browser.CreateTabOptions.restore) - reloads its current entry, or - made
/// again at the crashed tab's URL when no history was kept, held before its
/// fetch - is let go; then the reload is answered {} on the reloading
/// session, if it stays - Chrome answers a crashed frame's reload in the
/// browser (content/browser/devtools/protocol/page_handler.cc
/// PageHandler::Reload: sendSuccess after NavigationController::Reload).
pub const ReviveReloadTask = struct {
    tab: host_bridge.TabId,
    /// Null when the reloading session went before the tab was made.
    session: ?*PageSession,
    id: i64,
    /// The tab took the crashed tab's history: it is reloaded here.
    reload: bool,
    allocator: Allocator,

    pub fn post(side: *BrowserSide, tab: host_bridge.TabId, session: ?*PageSession, id: i64, reload: bool) !void {
        if (side.remote) |remote| return remote.tell(.{ .revive = .{ .tab = tab, .line = if (session) |s| s.line else 0, .command = id, .reloads = reload } });
        const task = try side.allocator.create(ReviveReloadTask);
        task.* = .{ .tab = tab, .session = session, .id = id, .reload = reload, .allocator = side.allocator };
        if (!host_bridge.postSessionMessage(side.host, task, run, drop)) return error.BrowserGone;
    }

    fn run(context: ?*anyopaque, browser: *host_bridge.Browser) void {
        const task: *ReviveReloadTask = @ptrCast(@alignCast(context.?));
        defer task.allocator.destroy(task);
        host_bridge.releaseTab(browser, task.tab);
        // The reload of the restored current entry, as Page.reload reloads
        // a live tab (domains/page.zig `reload`) - after the attaches, so
        // its sessions hear its request and events (a reload's population
        // is never held before its fetch: HTMLIFrameElement
        // startFetchUnlessHeld). Its navigation type is "reload", Chrome's
        // for Page.reload of a crashed tab: performance navigation type
        // reload, navigation.activation "reload", the entry's transition
        // "reload" (wpt-results/lanes/crash420/evidence/probe/
        // result2-chrome-history.txt, result2-chrome-keys.txt) - where
        // HTML's "apply the history step" 12.8.1 would say back_forward for
        // an entry with no document: the spec does not model a renderer
        // crash, and Chrome is CDP's only implementer ([ruling
        // crash420-7]). The entry's document state starts afresh
        // (joint_history RestoreCurrent.afresh, result2-chrome-keys.txt).
        if (task.reload) browser.reloadTraversable(task.tab) catch {};
        // The session's detach, if it came, runs after this (one channel).
        const session = task.session orelse return;
        if (!session.attached) return;
        const reply: dispatch.Reply(protocol.Page.reload) = .{ .link = session.link.retain(), .id = task.id };
        reply.ok(.{});
    }

    fn drop(context: ?*anyopaque) void {
        const task: *ReviveReloadTask = @ptrCast(@alignCast(context.?));
        task.allocator.destroy(task);
    }
};

/// Detach and free a session: a session message, after the session's own
/// (AttachTask says why).
pub const DetachTask = struct {
    session: *PageSession,
    allocator: Allocator,

    pub fn post(side: *BrowserSide, session: *PageSession) void {
        if (side.remote) |remote| return remote.detach(session);
        const task = side.allocator.create(DetachTask) catch {
            // No memory for the task: the session stays attached until its
            // Browser's uninstall detaches it.
            return;
        };
        task.* = .{ .session = session, .allocator = side.allocator };
        _ = host_bridge.postSessionMessage(side.host, task, run, drop);
    }

    fn run(context: ?*anyopaque, browser: *host_bridge.Browser) void {
        _ = browser;
        const task: *DetachTask = @ptrCast(@alignCast(context.?));
        defer task.allocator.destroy(task);
        task.session.detach();
    }

    fn drop(context: ?*anyopaque) void {
        const task: *DetachTask = @ptrCast(@alignCast(context.?));
        defer task.allocator.destroy(task);
        // The Browser is gone. Its uninstall detached the session if it had
        // attached; otherwise free it here.
        if (!task.session.attached) task.session.discard();
    }
};

/// Target.closeTarget is to close a tab, once the script that runs has ended: what
/// that script may stand in ends. That is window.open(), waiting for the tab or in a
/// script of it (Browser.waitForRelease), and the debugger's pause in the tab, which
/// ends with the tab's sessions, as Chrome's does. A session message, for each of
/// the two runs nothing else.
pub const TabClosesTask = struct {
    side: *BrowserSide,
    tab: host_bridge.TabId,

    pub fn post(side: *BrowserSide, tab: host_bridge.TabId) void {
        if (side.remote) |remote| return remote.tell(.{ .tab_closes = tab }) catch {};
        const task = side.allocator.create(TabClosesTask) catch return;
        task.* = .{ .side = side.retain(), .tab = tab };
        _ = host_bridge.postSessionMessage(side.host, task, run, drop);
    }

    fn run(context: ?*anyopaque, browser: *host_bridge.Browser) void {
        const task: *TabClosesTask = @ptrCast(@alignCast(context.?));
        defer drop(context);
        _ = host_bridge.endOpenWaits(browser, task.tab);
        if (!host_bridge.standsAtBreakpoint(browser, task.tab)) return;
        var on_it: [16]*PageSession = undefined;
        while (true) {
            const count = task.side.sessionsOn(task.tab, &on_it);
            if (count == 0) return;
            for (on_it[0..count]) |session| session.endWithBrowser();
        }
    }

    fn drop(context: ?*anyopaque) void {
        const task: *TabClosesTask = @ptrCast(@alignCast(context.?));
        const side = task.side;
        side.allocator.destroy(task);
        side.release();
    }
};

/// A dialog of `tab` is open, and a client that heard of it may have gone: if none is left that hears of it, nobody is to answer it
/// (GitHub #1845).
pub const DialogLeftTask = struct {
    side: *BrowserSide,
    tab: host_bridge.TabId,

    pub fn post(side: *BrowserSide, tab: host_bridge.TabId) void {
        if (side.remote) |remote| return remote.tell(.{ .dialog_left = tab }) catch {};
        const task = side.allocator.create(DialogLeftTask) catch return;
        task.* = .{ .side = side.retain(), .tab = tab };
        _ = host_bridge.postSessionMessageBesideDialogs(side.host, task, run, drop, host_bridge.always);
    }

    fn run(context: ?*anyopaque, browser: *host_bridge.Browser) void {
        const task: *DialogLeftTask = @ptrCast(@alignCast(context.?));
        defer drop(context);
        for (task.side.sessions.items) |session| if (session.tab == task.tab and session.hearsDialogs()) return;
        browser.abandonDialog(task.tab);
    }

    fn drop(context: ?*anyopaque) void {
        const task: *DialogLeftTask = @ptrCast(@alignCast(context.?));
        const side = task.side;
        side.allocator.destroy(task);
        side.release();
    }
};

/// Tell the Browser whether tabs its pages open start held
/// (host_bridge.holdTabsOpenedByPages).
pub const HoldPopupsTask = struct {
    side: *BrowserSide,
    hold: bool,

    pub fn post(side: *BrowserSide, hold: bool) void {
        side.wait_for_debugger.store(hold, .release);
        if (side.remote) |remote| return remote.tell(.{ .hold_popups = hold }) catch {};
        const task = side.allocator.create(HoldPopupsTask) catch return;
        task.* = .{ .side = side.retain(), .hold = hold };
        _ = side.host.post(task, run, drop);
    }

    fn run(context: ?*anyopaque, browser: *host_bridge.Browser) void {
        const task: *HoldPopupsTask = @ptrCast(@alignCast(context.?));
        const side = task.side;
        const hold = task.hold;
        side.allocator.destroy(task);
        defer side.release();
        // After the uninstall no remote end will release a held popup.
        host_bridge.holdTabsOpenedByPages(browser, hold and !side.uninstalled);
    }

    fn drop(context: ?*anyopaque) void {
        const task: *HoldPopupsTask = @ptrCast(@alignCast(context.?));
        const side = task.side;
        side.allocator.destroy(task);
        side.release();
    }
};

/// Run `uninstall` on the Browser thread and wait for it (before the
/// Browser stops, or the server does) - without ever blocking on the page
/// (CDP part 1 gap 6):
/// - it goes as a page session's message does (host_bridge.
///   postSessionMessage): in order with the sessions' messages, and inside
///   the nested loop of a debugger pause, where detaching the sessions ends
///   the V8 inspector session, which resumes the paused agent (V8's
///   V8DebuggerAgentImpl::disable continues a paused program; Blink runs a
///   session's detach as an interrupting task of the paused loop the same
///   way);
/// - while it waits, a simple dialog the Browser thread sits in is
///   dismissed - Chrome's PageHandler::Disable answers a pending dialog
///   false when no dialog manager takes it (headless; content/browser/
///   devtools/protocol/page_handler.cc) - and a request a blocking fetch
///   waits on a holder for is let go (the interceptor's Detach:
///   fetch_interception.release), each again if another opens before the
///   uninstall runs;
/// - and a page's script that has run `abort_after_ms` without returning is
///   stopped, whichever tab's (host_bridge.abortAnyScript, each round after
///   that): a Browser that ends with the context (0: at once), as Chrome
///   ends a context's renderers with it; a Browser that stays (the
///   console's own, after the server's stop), only once its script has
///   held the thread that long. Before this a looping tab held the DEVTOOLS
///   thread here for good - Target.disposeBrowserContext and the server's
///   stop never returned, and every session of every context waited (GH
///   #130).
pub fn uninstallAndWait(side: *BrowserSide) void {
    uninstallAndWaitAborting(side, 1000, null, null);
}

/// `uninstallAndWait`, a page's script stopped once it has held the
/// Browser's thread `abort_after_ms` (0: at once). `kept` ends with the other
/// sessions and is not freed: the devtools thread still needs its link, and
/// discards it later.
pub fn uninstallAndWaitAborting(side: *BrowserSide, abort_after_ms: u32, kept: ?*PageSession, leaves: ?*const std.atomic.Value(bool)) void {
    // Its process ends, and all that listened with it: nothing to wait for.
    if (side.remote) |remote| return remote.leave();
    // Its thread runs on in its page, and has the record for as long as the process lives (`free` is after `uninstall`).
    defer if (side.host.leaveBehindIfStuck()) {
        _ = side.retain();
    };
    const Wait = struct {
        side: *BrowserSide,
        kept: ?*PageSession,
        /// 1 once the uninstall ran, or the Browser went without it.
        done: std.atomic.Value(u32) = .init(0),

        fn run(context: ?*anyopaque, browser: *host_bridge.Browser) void {
            _ = browser;
            const self: *@This() = @ptrCast(@alignCast(context.?));
            if (self.kept) |session| session.endWithBrowser();
            self.side.uninstall();
            self.signal();
        }

        fn drop(context: ?*anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(context.?));
            self.signal();
        }

        fn signal(self: *@This()) void {
            self.done.store(1, .release);
            futexIo().futexWake(u32, &self.done.raw, 1);
        }
    };
    var wait: Wait = .{ .side = side, .kept = kept };
    // False: the Browser has gone, and `drop` ran already.
    if (!host_bridge.postSessionMessage(side.host, &wait, Wait.run, Wait.drop)) return;
    const round_ms = 20;
    var waited_ms: u32 = 0;
    while (wait.done.load(.acquire) == 0) {
        host_bridge.dismissUserPrompt(side.host, side.allocator);
        fetch_interception.release(side, null, .blocking);
        if (waited_ms >= abort_after_ms) host_bridge.abortAnyScript(side.host);
        // What waits for a thread that is left behind is dropped, this too.
        if (leaves) |its| if (its.load(.acquire)) {
            side.host.endsWithProcess();
            _ = side.host.leaveBehindIfStuck();
        };
        futexIo().futexWaitTimeout(u32, &wait.done.raw, 0, .{ .duration = .{ .raw = .fromMilliseconds(round_ms), .clock = .awake } }) catch {};
        waited_ms +|= round_ms;
    }
}

fn futexIo() std.Io {
    return std.Io.Threaded.global_single_threaded.io();
}
