//! One MCP client's view of the browser (chrome-devtools-mcp's McpContext,
//! src/McpContext.ts at chrome-devtools-mcp-v1.13.0): the pages it knows,
//! each with an id it hands out in order of discovery (McpContext's
//! `nextPageId`), the selected page, and what each page's collectors have
//! seen. It attaches as Puppeteer does on connecting - target discovery and
//! flat auto-attach on the browser session - and keeps its records from the
//! events that come (client.EventSink).
//!
//! It is attached while the server has a client, and no longer (`attach`,
//! `detach`; GitHub #1509): a browser that a person starts has the server with
//! it, and its pages owe nothing to one that nobody uses. Of a page that it is
//! not attached to it knows what a client may know it by: its number, its
//! address and its title.

const std = @import("std");
const invariant = @import("invariant");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const json_value = @import("json_value.zig");
const client_mod = @import("client.zig");
const Client = client_mod.Client;
const LocalLink = @import("../server.zig").LocalLink;
const collectors = @import("collectors.zig");
const console = @import("console.zig");
const network = @import("network.zig");
const keyboard_mod = @import("keyboard.zig");
const snapshot_mod = @import("snapshot.zig");
const paths_mod = @import("paths.zig");
const logpoints_mod = @import("logpoints.zig");
const heap_snapshot_mod = @import("heap_snapshot.zig");
const tools_mod = @import("tools.zig");
const downloads_mod = @import("downloads.zig");
const happenings_mod = @import("happenings.zig");
const Watcher = @import("watcher.zig").Watcher;
const trace_report = @import("trace_report.zig");
const Request = @import("protocol.zig").Request;
const url_policy_mod = @import("url_policy.zig");
const TickClock = @import("tick_clock.zig").TickClock;

const log = std.log.scoped(.mcp);

/// How long a command may take before the tool reports a timeout.
pub const command_timeout_ms: u32 = 30_000;

/// A dialog open on a page (Page.javascriptDialogOpening).
/// McpPage.emulationSettings, the settings Crane applies. Strings OWNED.
pub const Emulation = struct {
    network_conditions: ?[]u8 = null,
    cpu_throttling_rate: f64 = 1,
    geolocation: ?Geolocation = null,
    viewport: ?Viewport = null,
    user_agent: ?[]u8 = null,
    color_scheme: ?[]u8 = null,
    forced_colors: ?[]u8 = null,
    prefers_contrast: ?[]u8 = null,
    prefers_reduced_motion: ?[]u8 = null,

    pub const Geolocation = struct {
        latitude: f64,
        longitude: f64,
    };

    /// McpPage's NAVIGATION_TIMEOUT (10 s) scaled by network conditions and CPU throttling.
    pub const base_navigation_timeout_ms: u32 = 10_000;

    /// chrome-devtools-mcp's getNetworkMultiplierFromString
    /// (src/utils/WaitForHelper.ts, chrome-devtools-mcp-v1.13.0, Apache-2.0).
    pub fn networkMultiplier(network_conditions: ?[]const u8) f64 {
        const name = network_conditions orelse return 1;
        if (std.mem.eql(u8, name, "Fast 4G")) return 1;
        if (std.mem.eql(u8, name, "Slow 4G")) return 2.5;
        if (std.mem.eql(u8, name, "Fast 3G")) return 5;
        if (std.mem.eql(u8, name, "Slow 3G")) return 10;
        return 1;
    }

    /// McpPage.updateTimeouts' defaultNavigationTimeout (ms):
    /// `NAVIGATION_TIMEOUT * networkMultiplier * cpuMultiplier`.
    pub fn defaultNavigationTimeoutMs(network_conditions: ?[]const u8, cpu_throttling_rate: f64) u32 {
        const cpu_mult = if (cpu_throttling_rate > 1) cpu_throttling_rate else 1;
        return json_value.whole(u32, @as(f64, @floatFromInt(base_navigation_timeout_ms)) * networkMultiplier(network_conditions) * cpu_mult);
    }

    /// viewportTransform's object spread over McpPage's defaults.
    pub const Viewport = struct {
        width: i64,
        height: i64,
        /// Null when the text named none: zod keeps the undefined key,
        /// which the spread over the default of 1 then carries.
        scale: ?f64 = null,
        mobile: bool = false,
        landscape: bool = false,
        touch: bool = false,
    };

    pub fn deinit(self: *Emulation, allocator: Allocator) void {
        inline for (.{ "network_conditions", "user_agent", "color_scheme", "forced_colors", "prefers_contrast", "prefers_reduced_motion" }) |field| {
            if (@field(self, field)) |s| allocator.free(s);
        }
        self.* = .{};
    }
};

pub const Dialog = struct {
    /// alert, confirm, prompt or beforeunload. OWNED.
    type: []u8,
    message: []u8,
    default_prompt: []u8,
};

/// What a tool's action led to, while WaitForHelper.waitForEventsAfterAction
/// watches (chrome-devtools-mcp src/utils/WaitForHelper.ts; wait.zig).
pub const Watch = struct {
    page: *Page,
    /// handleDialog: one action for every dialog, or one per type
    /// (alert, confirm, prompt, beforeunload); null: none, the wait ends.
    dialog_action: DialogAction = .{},
    /// frameStartedNavigating (not same-document) or
    /// frameRequestedNavigation for the main frame.
    navigation_started: bool = false,
    /// Page.frameNavigated for the main frame: a new document.
    loaded_new_document: bool = false,
    /// The new document's load (waitForNavigation's 'load'), or a page that
    /// the back/forward cache showed again.
    navigation_finished: bool = false,
    dialog_detected: bool = false,
    dialog_handled: bool = false,
    /// A dialog no action answers: the waits end ("Action interrupted by a
    /// dialog").
    aborted: bool = false,
    /// Pages the action opened (Puppeteer's 'popup').
    opened: std.ArrayList(*Page) = .empty,

    pub const DialogAction = struct {
        /// "accept", "dismiss" or a prompt's text, for every type.
        all: ?[]const u8 = null,
        beforeunload: ?[]const u8 = null,

        fn forType(self: DialogAction, kind: []const u8) ?[]const u8 {
            if (self.all) |a| return a;
            if (std.mem.eql(u8, kind, "beforeunload")) return self.beforeunload;
            return null;
        }
    };
};

/// Puppeteer's UTILITY_WORLD_NAME (puppeteer-core 25.17.0
/// lib/puppeteer/common/util.js): the isolated world its queries run in.
pub const utility_world_name = "__puppeteer_utility_world__25.17.0";

pub const World = enum { main, utility };

/// An execution context of one of a page's frames.
pub const FrameContext = struct {
    id: i64,
    /// OWNED.
    frame_id: []u8,
    world: World,
    /// The utility world's objects wait_for keeps (Puppeteer's
    /// puppeteerUtil, injected once per context, and its document): their
    /// remote object ids, OWNED; they go with the context.
    util_object: ?[]u8 = null,
    document_object: ?[]u8 = null,

    pub fn deinit(self: *FrameContext, allocator: Allocator) void {
        allocator.free(self.frame_id);
        if (self.util_object) |o| allocator.free(o);
        if (self.document_object) |o| allocator.free(o);
    }
};

/// McpPage.textSnapshot: what its uids name, kept until the next snapshot.
pub const TextSnapshot = struct {
    arena: std.heap.ArenaAllocator,
    /// idToNode, by uid (in `arena`).
    targets: std.StringArrayHashMapUnmanaged(snapshot_mod.Target) = .empty,
};

/// One configured network mock on a page (chrome-devtools-mcp v1.13.0
/// `NetworkOverrideManager`). OWNED by the Session's allocator.
pub const NetworkMock = struct {
    pub const Kind = enum { file, upstream };

    id: u32,
    url_pattern: []u8,
    resource_type: ?[]u8 = null,
    kind: Kind,
    /// For `.file`: canonical local path; for `.upstream`: absolute HTTP(S) URL.
    target: []u8,
    /// For `.file`: inferred Content-Type; empty for `.upstream`.
    content_type: []u8,
    hits: u64 = 0,
    errors: u64 = 0,
    navigations: u64 = 0,
    last_error: ?[]u8 = null,

    pub fn deinit(self: *NetworkMock, allocator: Allocator) void {
        allocator.free(self.url_pattern);
        if (self.resource_type) |rt| allocator.free(rt);
        allocator.free(self.target);
        allocator.free(self.content_type);
        if (self.last_error) |e| allocator.free(e);
    }
};

/// Per-page network mock state (`NetworkOverrideManager`).
pub const NetworkMocks = struct {
    overrides: std.ArrayList(NetworkMock) = .empty,
    next_id: u32 = 1,
    active: bool = false,
    cache_disabled: bool = false,

    pub fn deinit(self: *NetworkMocks, allocator: Allocator) void {
        for (self.overrides.items) |*m| m.deinit(allocator);
        self.overrides.deinit(allocator);
        self.* = .{};
    }
};

/// `Page.new_document`: how far the main frame's newest document has come.
pub const NewDocument = enum { none, committed, loaded };

/// How a page ended that no client closed, as Target.targetCrashed says it.
pub const End = struct {
    why: enum {
        out_of_memory,
        /// Somebody else ended its process, by a signal: the system, most often.
        ended,
        /// Its process ended by a signal of its own.
        fault,
        exit,
    } = .out_of_memory,
    /// The signal's number, or the process's exit code.
    code: i64 = 0,

    fn of(status: []const u8, code: i64) End {
        if (std.mem.eql(u8, status, "killed")) return .{ .why = .ended, .code = code };
        // (5: what a page is told to have ended by whose heap is full, whatever its process did.)
        if (std.mem.eql(u8, status, "crashed")) return .{ .why = if (code == 5) .out_of_memory else .fault, .code = code };
        return .{ .why = .exit, .code = code };
    }
};

pub const Page = struct {
    /// The MCP page id (McpPage.id).
    id: u32,
    target_id: []u8,
    /// Empty while the server is not attached (`Session.detach`).
    session_id: []u8,
    url: []u8,
    title: []u8,
    browser_context_id: []u8,
    /// The isolated context's name it was opened in (new_page isolatedContext).
    isolated_context: ?[]u8 = null,
    /// Page, Runtime, Network and Log enabled on its session (`initPages`).
    initialized: bool = false,
    closed: bool = false,
    /// The last call that had begun by then (`Session.calls`).
    closed_at: u64 = 0,
    /// A tool has asked the browser to close it, and has no answer yet: it is not there for who counts the pages that stay.
    closing: bool = false,
    /// A tool works on it (tools.zig `Context.use`).
    in_use: bool = false,
    /// The wait that tool's action runs under (wait.zig), if any.
    watch: ?*Watch = null,
    /// Its heap snapshot capture (tools/memory.zig), if any.
    heap_capture: ?*HeapCapture = null,
    /// Its file-chooser interception wait (tools/input.zig), if any.
    file_chooser: ?*FileChooserWait = null,
    /// The page was there before this client, and may load still: that of the
    /// command line, say, whose site has not answered yet (GitHub #2067).
    /// `asked`: a tool asks the browser. `loads`: it does, and
    /// `Crane._craneLoaded` will say when it is over. tools/pages.zig
    /// `awaitStart` has it.
    start: enum { unknown, asked, loads, over } = .over,
    /// Its page has ended, and not by a client's wish: the browser holds what
    /// it is asked until it is reloaded or navigated (GitHub #831).
    crashed: bool = false,
    /// Why, while it is `crashed`.
    end: End = .{},
    /// How often it crashed: whether it did in a call (tools.zig `call`).
    crashes: u32 = 0,
    dialog: ?Dialog = null,
    /// How many it has opened: whether one is still that one.
    dialogs: u32 = 0,
    /// The page of the same thread in whose dialog that thread stands (`Crane._craneHeld`): one that this page has opened, say, or that has
    /// opened it. As long as a tool that is at work there has not answered it, this one answers nothing either (`standsIn`).
    held_by: ?*Page = null,
    /// The loaderId of the main frame's newest document (Page.frameNavigated's),
    /// the one `new_document` is about; null before the first. OWNED.
    loader_id: ?[]u8 = null,
    /// A main-frame Page.navigatedWithinDocument seen since it was last
    /// cleared: what ends Puppeteer's waitForNavigation for a same-document
    /// navigation (LifecycleWatcher's sameDocumentNavigation).
    same_document_navigated: bool = false,
    /// How far the main frame's newest document has come since this was
    /// last cleared: what ends Puppeteer's waitForNavigation for a
    /// cross-document navigation. Its LifecycleWatcher (waitUntil "load")
    /// ends once the frame has a new loaderId - the lifecycle "init" sent
    /// before each Page.frameNavigated of a new document, `committed` here -
    /// and its lifecycle has reached "load" since: at the load event
    /// (Page.loadEventFired), or when the frame stops loading
    /// (Page.frameStoppedLoading, to which Frame._onLoadingStopped adds
    /// "load"), `loaded` here. A page that the back/forward cache shows again
    /// loads nothing: the watcher's frame was swapped, which its
    /// Page.frameNavigated says by its type, and it is `loaded` with that
    /// (puppeteer aee14430ade2, packages/puppeteer-core/src/cdp/
    /// LifecycleWatcher.ts #frameSwapped and #checkLifecycleComplete, Frame.ts
    /// _onLifecycleEvent and _onLoadingStopped; GitHub #534, #567).
    new_document: NewDocument = .none,
    /// The console's next id when the main frame's contexts were last
    /// cleared, for a document that Page.frameNavigated is still to name:
    /// what has come since is that document's. A page that the back/forward
    /// cache shows again tells its console and its style sheets first.
    next_document_from: ?u32 = null,
    /// McpPage.init's focus emulation was asked for.
    focus_emulated: bool = false,
    /// The emulate tool's state Puppeteer keeps per page: a user agent
    /// override applied (NetworkManager #userAgentOverrideApplied), a
    /// viewport override active and its mobile and touch
    /// (EmulationManager's viewport state, #emulatingMobile, #hasTouch).
    user_agent_emulated: bool = false,
    viewport_emulated: bool = false,
    emulating_mobile: bool = false,
    emulating_touch: bool = false,
    /// McpPage.emulationSettings: what the last emulate call set, which
    /// McpResponse prints for a page tool's answer ("Emulating ...").
    emulation: Emulation = .{},
    /// McpPage's DevTools universe: the second session on the page
    /// (logpoints.initUniverse), its Debugger enabled. OWNED; a tool asks for
    /// `universe`.
    debugger_session_id: ?[]u8 = null,
    /// The one that is over, whose end is told before the page's own where a page closes: a question that was asked on it waits for that
    /// (`Session.fateOf`). OWNED.
    former_debugger_session_id: ?[]u8 = null,
    /// set_logpoints' scripts and logpoints (logpoints.zig).
    logpoints: logpoints_mod.State = .{},
    /// configure_webauthn's authenticator (McpPage's #webAuthnEnabled,
    /// #webAuthnAuthenticator; tools/webauthn.zig).
    webauthn: @import("tools/webauthn.zig").State = .{},
    /// The main frame's id (Page.frameNavigated without a parentId).
    main_frame_id: ?[]u8 = null,
    /// The frames' execution contexts Puppeteer keeps (FrameManager
    /// #onExecutionContextCreated): each frame's main world (Runtime's
    /// isDefault), where console calls are heard (registerWorldListeners
    /// for MAIN_WORLD) and evaluations run, and its utility world
    /// (PUPPETEER_WORLD, named `utility_world_name`).
    contexts: std.ArrayList(FrameContext) = .empty,
    /// The main frame's main-world context (Puppeteer's mainFrame() world
    /// that page.evaluate runs in).
    main_context_id: ?i64 = null,
    /// McpPage.textSnapshot: the last snapshot's uids and their nodes.
    text_snapshot: ?*TextSnapshot = null,
    /// McpPage.uniqueBackendNodeIdToMcpId.
    uids: snapshot_mod.UidMap = .{},
    /// ConsoleCollector: console messages and uncaught errors.
    console: collectors.Collector(console.Message) = .{ .max_per_navigation = console.max_per_navigation },
    /// NetworkCollector: the requests.
    network: network.Collector = .{},
    /// What has happened on it since a client came, for a wait (tools/events.zig).
    happenings: happenings_mod.Log = .{},
    /// Its open WebSockets' addresses, by request id. OWNED, both.
    sockets: std.StringArrayHashMapUnmanaged([]u8) = .empty,
    /// Moved by each change of its documents that the page tells of (domains/document_watch.zig) while somebody watches, and by each new document.
    document_changes: u64 = 1,
    /// How many calls look for something in its documents.
    watching_changes: u32 = 0,
    /// How many clients hear of its document (resources.zig).
    watching_content: u32 = 0,
    /// Each another number when a read of its console, its requests or its document may give something else.
    console_state: u64 = 1,
    network_state: u64 = 1,
    content_state: u64 = 1,
    /// How many calls work on it: it is there until the last of them is done, closed or not. A call that rests lets others in, and one of them
    /// may close it.
    held: u32 = 0,
    /// NetworkOverrideManager (`mock_network` / `remove_network_mock`).
    network_mocks: NetworkMocks = .{},
    /// Puppeteer's page.keyboard: the keys held.
    keyboard: keyboard_mod.Keyboard = .{},
    /// CDP CSS.styleSheetAdded headers kept for `get_css_styles`.
    css_enabled: bool = false,
    css_sheets: std.StringArrayHashMapUnmanaged(CssSheetHeader) = .empty,

    pub const CssSheetHeader = struct {
        source_url: []u8,
        origin: []u8,
        start_line: i64 = 0,
        start_col: i64 = 0,
        is_inline: bool = false,
        is_constructed: bool = false,

        pub fn deinit(self: *CssSheetHeader, allocator: Allocator) void {
            allocator.free(self.source_url);
            allocator.free(self.origin);
        }
    };

    /// PageCollector's maxNavigationSaved, for both collectors.
    pub fn keepNavigations(self: *Page, n: u32) void {
        self.console.max_navigations = n;
        self.network.requests.max_navigations = n;
    }

    /// Network.webSocketCreated and webSocketClosed.
    fn socketOpened(self: *Page, allocator: Allocator, id: []const u8, url: []const u8) !void {
        if (self.sockets.count() == most_sockets or self.sockets.contains(id)) return;
        try self.sockets.ensureUnusedCapacity(allocator, 1);
        const key = try allocator.dupe(u8, id);
        errdefer allocator.free(key);
        self.sockets.putAssumeCapacity(key, try allocator.dupe(u8, url));
    }

    fn socketClosed(self: *Page, allocator: Allocator, id: []const u8) void {
        const gone = self.sockets.fetchSwapRemove(id) orelse return;
        allocator.free(gone.key);
        allocator.free(gone.value);
    }

    /// Whose addresses are kept: a page can open them without end.
    const most_sockets = 1000;

    pub fn clearCssSheets(self: *Page, allocator: Allocator) void {
        for (self.css_sheets.keys()) |k| allocator.free(k);
        for (self.css_sheets.values()) |*v| v.deinit(allocator);
        self.css_sheets.clearRetainingCapacity();
    }

    pub fn putCssSheet(self: *Page, allocator: Allocator, id: []const u8, hdr: CssSheetHeader) !void {
        if (self.css_sheets.getPtr(id)) |existing| {
            existing.deinit(allocator);
            existing.* = hdr;
            return;
        }
        const owned_key = try allocator.dupe(u8, id);
        errdefer allocator.free(owned_key);
        try self.css_sheets.put(allocator, owned_key, hdr);
    }

    fn dropCssSheet(self: *Page, allocator: Allocator, id: []const u8) void {
        var gone = self.css_sheets.fetchOrderedRemove(id) orelse return;
        allocator.free(gone.key);
        gone.value.deinit(allocator);
    }

    fn deinit(self: *Page, allocator: Allocator) void {
        allocator.free(self.target_id);
        allocator.free(self.session_id);
        allocator.free(self.url);
        allocator.free(self.title);
        allocator.free(self.browser_context_id);
        if (self.isolated_context) |n| allocator.free(n);
        if (self.main_frame_id) |id| allocator.free(id);
        if (self.loader_id) |id| allocator.free(id);
        self.clearDialog(allocator);
        self.console.deinit(allocator);
        self.network.deinit(allocator);
        self.happenings.deinit(allocator);
        for (self.sockets.keys(), self.sockets.values()) |id, url| {
            allocator.free(id);
            allocator.free(url);
        }
        self.sockets.deinit(allocator);
        self.network_mocks.deinit(allocator);
        self.keyboard.deinit(allocator);
        self.clearCssSheets(allocator);
        self.css_sheets.deinit(allocator);
        for (self.contexts.items) |*c| c.deinit(allocator);
        self.contexts.deinit(allocator);
        self.dropSnapshot(allocator);
        self.uids.deinit(allocator);
        self.emulation.deinit(allocator);
        if (self.debugger_session_id) |id| allocator.free(id);
        if (self.former_debugger_session_id) |id| allocator.free(id);
        self.logpoints.deinit(allocator);
        self.webauthn.deinit(allocator);
    }

    /// The server lets go of it: everything that its session told goes, and what
    /// a tool set on it (the browser takes that back with the session).
    fn forget(self: *Page, allocator: Allocator) void {
        var old = self.*;
        self.* = .{
            .id = old.id,
            .target_id = old.target_id,
            .session_id = &.{},
            .url = old.url,
            .title = old.title,
            .browser_context_id = old.browser_context_id,
            .isolated_context = old.isolated_context,
            .held = old.held,
        };
        self.keepNavigations(@intCast(old.console.max_navigations));
        old.target_id = &.{};
        old.url = &.{};
        old.title = &.{};
        old.browser_context_id = &.{};
        old.isolated_context = null;
        old.deinit(allocator);
    }

    /// Replace the page's snapshot (null: none).
    pub fn setSnapshot(self: *Page, allocator: Allocator, next: ?*TextSnapshot) void {
        self.dropSnapshot(allocator);
        self.text_snapshot = next;
    }

    fn dropSnapshot(self: *Page, allocator: Allocator) void {
        if (self.text_snapshot) |s| {
            s.arena.deinit();
            allocator.destroy(s);
        }
        self.text_snapshot = null;
    }

    /// The execution context of `frame_id`'s `world`, if Puppeteer would
    /// have one.
    pub fn contextOf(self: *Page, frame_id: []const u8, world: World) ?*FrameContext {
        for (self.contexts.items) |*c| if (c.world == world and std.mem.eql(u8, c.frame_id, frame_id)) return c;
        return null;
    }

    fn isMainWorld(self: *const Page, id: i64) bool {
        for (self.contexts.items) |c| if (c.id == id and c.world == .main) return true;
        return false;
    }

    fn removeContext(self: *Page, allocator: Allocator, id: i64) void {
        for (self.contexts.items, 0..) |*c, at| if (c.id == id) {
            c.deinit(allocator);
            _ = self.contexts.orderedRemove(at);
            return;
        };
    }

    /// The session of its DevTools universe, in `arena`. The page's own goes when that session is over, which the browser says while a tool
    /// still asks for things there (GitHub #1851).
    pub fn universe(self: *const Page, arena: Allocator) Allocator.Error!?[]const u8 {
        return if (self.debugger_session_id) |id| try arena.dupe(u8, id) else null;
    }

    /// Whether a frame of this id is one of the page's.
    fn hasFrame(self: *const Page, id: []const u8) bool {
        if (std.mem.eql(u8, id, self.mainFrameId())) return true;
        for (self.contexts.items) |c| if (std.mem.eql(u8, c.frame_id, id)) return true;
        return false;
    }

    /// Puppeteer's mainFrame()._id: the main frame's id, which is the
    /// page target's id until a frameNavigated names it.
    pub fn mainFrameId(self: *const Page) []const u8 {
        return self.main_frame_id orelse self.target_id;
    }

    /// The page whose open dialog this one stands in: itself, or another of its thread. Null where it goes on.
    pub fn standsIn(self: *const Page) ?*const Page {
        if (self.dialog != null) return self;
        const other = self.held_by orelse return null;
        return if (other.dialog != null and !other.closed and !other.crashed) other else null;
    }

    /// Which dialog that is, for a tool that has to end. Null: none is open.
    pub fn dialogText(self: *const Page, arena: Allocator) Allocator.Error!?[]const u8 {
        const page = self.standsIn() orelse return null;
        const dialog = page.dialog.?;
        if (page == self) return try std.fmt.allocPrint(arena, "A dialog is open ({s}: {s}).", .{ dialog.type, dialog.message });
        return try std.fmt.allocPrint(arena, "A dialog is open on page {d} ({s}: {s}).", .{ page.id, dialog.type, dialog.message });
    }

    pub fn clearDialog(self: *Page, allocator: Allocator) void {
        if (self.dialog) |d| {
            allocator.free(d.type);
            allocator.free(d.message);
            allocator.free(d.default_prompt);
        }
        self.dialog = null;
    }
};

/// Active `take_heapsnapshot` chunk sink (tools/memory.zig): collects
/// `HeapProfiler.addHeapSnapshotChunk` events for `session_id` while
/// `HeapProfiler.takeHeapSnapshot` is in flight.
pub const HeapCapture = struct {
    session_id: []const u8,
    allocator: Allocator,
    chunks: std.ArrayList(u8) = .empty,
    failed: bool = false,
};

/// Active `upload_file` file-chooser wait (tools/input.zig): records
/// `Page.fileChooserOpened` while `Page.setInterceptFileChooserDialog` is on.
pub const FileChooserWait = struct {
    session_id: []const u8,
    opened: bool = false,
    is_multiple: bool = false,
    backend_node_id: ?i64 = null,
};

/// A trace on its way.
pub const Recording = struct {
    /// The number of the page that it is of.
    page: u32,
    /// Tracing.tracingComplete has come: the stream to read, and whether nothing is lost.
    stream: std.ArrayList(u8) = .empty,
    is_over: bool = false,
    is_whole: bool = true,
};

pub const Session = struct {
    allocator: Allocator,
    client: Client,
    pages: std.ArrayList(*Page) = .empty,
    selected: ?*Page = null,
    next_page_id: u32 = 1,
    /// The selection the last snapshot replaced (McpContext's
    /// `#selectedPageFallback`): reported once.
    selection_fallback: ?struct { was_closed: bool } = null,
    /// new_page's isolated contexts by name: the browserContextId.
    isolated_contexts: std.StringArrayHashMapUnmanaged([]u8) = .empty,
    next_isolated_context: u32 = 1,
    /// Test builds only: how many `waitUntil` calls reached their deadline
    /// with their event still to come - what a test reads to assert that a
    /// wait ended at its event, not at its timeout (an order, counted:
    /// tests/AGENTS.md "Tests check instruction counts and events, never
    /// elapsed time").
    given_up_waits: if (builtin.is_test) u32 else void = if (builtin.is_test) 0 else {},
    /// The tools that are at work, each by its number (`beginWork`): what one of them may still have a pointer to stays.
    at_work: std.ArrayList(u64) = .empty,
    calls: u64 = 0,
    /// How a tool that waits lets the server's other clients at the session (`Watcher.turns`). Null: it has the session to itself.
    turns: ?Client.Turns = null,
    /// A tool makes an isolated context: another one that asks for it by its name waits for that.
    makes_context: bool = false,
    /// What the server says of its tools, once a client has asked
    /// (`definitions`).
    made_definitions: ?tools_mod.Definitions = null,
    /// TextSnapshot.nextSnapshotId: one count for the server, every page's
    /// snapshots numbered from it.
    next_snapshot_id: u32 = 1,
    /// Where tools may read and write files (paths.zig: the configured
    /// roots, the client's, the OS temp directory).
    paths: paths_mod.Policy,
    /// Whether `--memoryDebugging` / `--memory-debugging` is enabled.
    memory_debugging: bool = false,
    /// Whether `--categoryNetworkMocks` is enabled (`mock_network`, `remove_network_mock`).
    category_network_mocks: bool = false,
    /// Whether `--categoryExperimentalThirdParty` is enabled
    /// (`list_3p_developer_tools`, `execute_3p_developer_tool`).
    category_experimental_third_party: bool = false,
    /// Whether `--experimentalVision` is enabled (`click_at`).
    experimental_vision: bool = false,
    /// Whether `--categoryWebauthn` is enabled (`configure_webauthn`).
    category_webauthn: bool = false,
    /// `--screenshotFormat` (take_screenshot's listed default). Borrowed
    /// from the server's options.
    screenshot_format: ?[]const u8 = null,
    /// `--screenshotQuality`, `--screenshotMaxWidth`, `--screenshotMaxHeight`.
    screenshot_quality: ?u32 = null,
    screenshot_max_width: ?u32 = null,
    screenshot_max_height: ?u32 = null,
    /// `--experimentalStructuredContent`: results carry structuredContent.
    experimental_structured_content: bool = false,
    /// The server's clock (server.Options.clock): what the input tools'
    /// locator measures its timeout on.
    clock: TickClock = .{},
    /// Whether `--slim` mode is enabled (`navigate`, `evaluate`, `screenshot`).
    slim: bool = false,
    /// `--javascriptEvaluation` (server.Options.javascript_evaluation).
    javascript_evaluation: bool = true,
    /// `--fileNavigations`.
    file_navigations: bool = true,
    /// `--pageIdRouting`.
    page_id_routing: bool = true,
    /// `--maxNavigationSaved`: each new page's collectors keep this many
    /// navigations.
    max_navigation_saved: u32 = 3,
    /// `--redactNetworkHeaders`.
    redact_network_headers: bool = false,
    /// `--sourceMaps`.
    source_maps: bool = true,
    /// The default-on tool categories (`--no-category-<name>`).
    categories: tools_mod.Categories = .{},
    /// Loaded and cached heap snapshots (HeapSnapshotManager).
    heap_snapshots: heap_snapshot_mod.Cache = .{},
    /// The trace that a tool records (tools/performance.zig), and the last that one has recorded.
    recording: ?Recording = null,
    traced: ?trace_report.Report = null,
    /// How long performance_start_trace lets a page that has loaded go on, where it ends the trace by itself.
    trace_rest_ms: u32 = 5000,
    /// What the pages have downloaded.
    downloads: downloads_mod.Downloads = .{},
    /// `--blockedUrlPattern` / `--allowedUrlPattern` (url_policy.zig): the
    /// rules every page session gets, as Puppeteer's TargetManager sends
    /// them. OWNED (its compiled patterns).
    url_policy: url_policy_mod.Policy = .{},
    /// The initial auto-attach is running (TargetManager's
    /// #initialAttachDone false): a target whose URL the policy refuses is
    /// detached, not made a page.
    initial_attach: bool = false,
    /// A client has said something (`clientCame`), and one is still there.
    client_came: bool = false,
    /// The pages have a session of the server's each (`attach`).
    attached: bool = false,
    /// Who brings the session up to date while nobody uses it. Null: nobody does, and a call that waits has the session to itself.
    watcher: ?*Watcher = null,
    /// Another number with each page that comes or goes, and `pages_state` with each address and title as well.
    list_state: u64 = 1,
    pages_state: u64 = 1,
    /// One of the states has moved since the watcher looked (feed.zig).
    moved: bool = false,

    /// A session over `link` that is attached to nothing yet. Takes `policy`.
    pub fn createWithPolicy(allocator: Allocator, link: *LocalLink, policy: url_policy_mod.Policy) !*Session {
        const self = allocator.create(Session) catch |err| {
            var refused = policy;
            refused.deinit();
            return err;
        };
        self.* = .{ .allocator = allocator, .client = .{ .allocator = allocator, .link = link }, .paths = .{ .allocator = allocator }, .url_policy = policy };
        self.client.sink = .{ .context = self, .on_event = onEvent, .fate = fateOf };
        return self;
    }

    /// Attach to the browser's pages as Puppeteer's connect does, each new one
    /// as it comes. A page from before keeps its number.
    ///
    /// Puppeteer attaches to their workers as well, and has each new page and
    /// worker wait until it has been told its rules. Nothing else here uses a
    /// worker's session, so without rules there is none, and nothing waits.
    pub fn attach(self: *Session) !void {
        if (self.attached) return;
        self.attached = true;
        errdefer self.attached = false;
        var discovers = try self.client.call("Target.setDiscoverTargets", "{\"discover\":true}", "", command_timeout_ms);
        discovers.deinit();
        self.initial_attach = true;
        defer self.initial_attach = false;
        var attaches = try self.client.call("Target.setAutoAttach", if (self.url_policy.active())
            "{\"autoAttach\":true,\"waitForDebuggerOnStart\":true,\"flatten\":true}"
        else
            "{\"autoAttach\":true,\"waitForDebuggerOnStart\":false,\"flatten\":true,\"filter\":[{\"type\":\"page\"}]}", "", command_timeout_ms);
        attaches.deinit();
        // Those that were closed while nobody was attached.
        for (self.pages.items) |page| if (page.session_id.len == 0) self.pageClosed(page);
        self.snapshot();
        self.selection_fallback = null;
        if (self.watcher) |watcher| watcher.attend();
    }

    /// Let go of the pages: nothing of them is told, kept or held for the server
    /// any more. No call works on one.
    pub fn detach(self: *Session) void {
        if (!self.attached) return;
        self.attached = false;
        if (self.watcher) |watcher| watcher.leave();
        // It ends the pages' own sessions with it.
        self.tell("Target.setAutoAttach", "{\"autoAttach\":false,\"waitForDebuggerOnStart\":false,\"flatten\":true}");
        self.tell("Target.setDiscoverTargets", "{\"discover\":false}");
        for (self.pages.items) |page| {
            if (page.closed) continue;
            if (page.debugger_session_id) |id| self.letGoOf(id);
            page.forget(self.allocator);
        }
        self.dropClosed();
        // What its tools had read, and what the client allowed them to.
        self.heap_snapshots.deinit(self.allocator);
        self.heap_snapshots = .{};
        self.paths.forgetClient();
    }

    fn letGoOf(self: *Session, session_id: []const u8) void {
        var buffer: [128]u8 = undefined;
        const params = std.fmt.bufPrint(&buffer, "{{\"sessionId\":{f}}}", .{std.json.fmt(session_id, .{})}) catch return;
        self.tell("Target.detachFromTarget", params);
    }

    /// A command to the browser whose answer says nothing: that it has been done.
    fn tell(self: *Session, method: []const u8, params: []const u8) void {
        var answer = self.client.call(method, params, "", command_timeout_ms) catch |err| return log.warn("mcp: {s}: {t}", .{ method, err });
        answer.deinit();
    }

    pub fn destroy(self: *Session) void {
        for (self.pages.items) |p| {
            p.deinit(self.allocator);
            self.allocator.destroy(p);
        }
        self.pages.deinit(self.allocator);
        self.at_work.deinit(self.allocator);
        self.client.expected.deinit(self.allocator);
        var it = self.isolated_contexts.iterator();
        while (it.next()) |e| {
            self.allocator.free(e.key_ptr.*);
            self.allocator.free(e.value_ptr.*);
        }
        self.isolated_contexts.deinit(self.allocator);
        if (self.made_definitions) |*made| made.deinit(self.allocator);
        self.heap_snapshots.deinit(self.allocator);
        self.forgetRecording();
        if (self.traced) |*report| report.deinit();
        self.downloads.deinit(self.allocator);
        self.paths.deinit();
        self.url_policy.deinit();
        self.allocator.destroy(self);
    }

    // ------------------------------------------------------------------
    // Pages
    // ------------------------------------------------------------------

    /// McpContext.createPagesSnapshot: when the selected page is gone,
    /// select the first open one and remember the change. Closed pages stay
    /// listed (as closed) until the next call starts (`dropClosed`): this
    /// call's response may still point at them.
    pub fn snapshot(self: *Session) void {
        if (self.selected != null and !self.selected.?.closed) return;
        const live = self.firstLive();
        if (self.selected) |old| {
            if (live != null) self.selection_fallback = .{ .was_closed = old.closed };
        }
        self.selected = live;
    }

    /// McpContext.getTargetInfos: the pages' titles as Target.getTargets
    /// gives them now (formatPage reads a fresh TargetInfo's title).
    pub fn refreshTitles(self: *Session) void {
        var r = self.client.call("Target.getTargets", "{}", "", command_timeout_ms) catch return;
        defer r.deinit();
        const result = r.result() orelse return;
        const infos = result.object.get("targetInfos") orelse return;
        if (infos != .array) return;
        for (infos.array.items) |info| {
            if (info != .object or !std.mem.eql(u8, str(info.object.get("type")), "page")) continue;
            const page = self.pageByTarget(str(info.object.get("targetId"))) orelse continue;
            replace(self.allocator, &page.title, str(info.object.get("title"))) catch {};
        }
    }

    /// The tool flags this session runs under (tools.offered's input).
    pub fn listOptions(self: *const Session) tools_mod.ListOptions {
        return .{
            .memory_debugging = self.memory_debugging,
            .category_network_mocks = self.category_network_mocks,
            .category_experimental_third_party = self.category_experimental_third_party,
            .experimental_vision = self.experimental_vision,
            .slim = self.slim,
            .javascript_evaluation = self.javascript_evaluation,
            .page_id_routing = self.page_id_routing,
            .max_navigation_saved = self.max_navigation_saved,
            .categories = self.categories,
            .category_webauthn = self.category_webauthn,
            .screenshot_format = self.screenshot_format,
            .structured_content = self.experimental_structured_content,
        };
    }

    /// The definitions of the tools that this session's flags offer.
    pub fn definitions(self: *Session) !*const tools_mod.Definitions {
        if (self.made_definitions == null) self.made_definitions = try .init(self.allocator, self.listOptions());
        return &self.made_definitions.?;
    }

    /// `--maxNavigationSaved`: every page's collectors keep `n` navigations
    /// from now on (the pages attached before the flags were set included).
    pub fn setMaxNavigationSaved(self: *Session, n: u32) void {
        self.max_navigation_saved = n;
        for (self.pages.items) |page| page.keepNavigations(n);
    }

    /// The pages of a browser context - null: the default one - save what they download from
    /// now on, and this client hears of it (domains/downloads.zig).
    pub fn saveDownloads(self: *Session, context_id: ?[]const u8) !void {
        const options = &self.downloads.options;
        var params: std.Io.Writer.Allocating = .init(self.allocator);
        defer params.deinit();
        try std.json.Stringify.value(.{
            .browserContextId = context_id,
            .downloadPath = options.path,
            .maxFiles = options.max_files,
            .maxBytes = options.max_bytes,
        }, .{ .emit_null_optional_fields = false }, &params.writer);
        var answer = try self.client.call("Browser._craneSaveDownloads", params.written(), "", command_timeout_ms);
        defer answer.deinit();
        if (answer.errorMessage()) |message| log.warn("mcp: downloads are not saved: {s}", .{message});
    }

    /// Free the closed pages (at a call's start) that no call works on, or may know of.
    pub fn dropClosed(self: *Session) void {
        var i: usize = 0;
        while (i < self.pages.items.len) {
            const p = self.pages.items[i];
            if (p.closed and p != self.selected and p.held == 0 and !self.mayBeKnown(p)) {
                _ = self.pages.orderedRemove(i);
                for (self.pages.items) |other| if (other.held_by == p) {
                    other.held_by = null;
                };
                p.deinit(self.allocator);
                self.allocator.destroy(p);
                continue;
            }
            i += 1;
        }
    }

    fn firstLive(self: *Session) ?*Page {
        for (self.pages.items) |p| if (!p.closed) return p;
        return null;
    }

    /// Whether `page` may be closed: another one stays.
    pub fn staysWithout(self: *const Session, page: *const Page) bool {
        for (self.pages.items) |p| if (p != page and !p.closed and !p.closing) return true;
        return false;
    }

    /// The open pages, in id order.
    pub fn livePages(self: *Session, arena: Allocator) ![]*Page {
        var out: std.ArrayList(*Page) = .empty;
        for (self.pages.items) |p| if (!p.closed) try out.append(arena, p);
        return out.items;
    }

    /// McpContext.getPageById: error.NoSuchPage when it is unknown or closed.
    pub fn pageById(self: *Session, id: i64) ?*Page {
        for (self.pages.items) |p| if (!p.closed and p.id == id) return p;
        return null;
    }

    pub fn select(self: *Session, page: *Page) void {
        self.selected = page;
        self.selection_fallback = null;
    }

    /// Every page is set up that is not yet (`initPage`).
    pub fn initPages(self: *Session) !void {
        for (self.pages.items) |page| if (!page.closed) try self.initPage(page);
    }

    /// Enable on a new page's session what the collectors read (as Puppeteer's
    /// page initialisation does: Page, Runtime, Network, Log).
    ///
    /// Nobody waits for it: what a tool asks the page comes after it and is
    /// answered after it, and a page whose script runs without end holds up no
    /// other's tool. (FrameManager.initialize asks for the frame tree too, for
    /// the main frame's id, which is the target's: `Page.mainFrameId`.)
    ///
    /// One that the server has let go of (`detach`) has no session, and is set up
    /// when it has one again: this is reached between the two as well, by a look
    /// that the server's thread was about to take as the last client went
    /// (watcher.zig `main`; GitHub #1809).
    fn initPage(self: *Session, page: *Page) !void {
        if (page.initialized or page.session_id.len == 0) return;
        page.initialized = true;
        // TargetManager #onAttachedToTarget and #maybeSetupNetworkConditions,
        // before the page's initialisation: the rules, and the page's workers,
        // which wait until they have them (`attachWorker`; CDP worker targets,
        // GH #87).
        const rules = try self.url_policy.ruleParams(self.allocator);
        defer if (rules) |params| self.allocator.free(params);
        if (rules) |params| {
            try self.client.post("Target.setAutoAttach", "{\"autoAttach\":true,\"waitForDebuggerOnStart\":true,\"flatten\":true}", page.session_id);
            try self.client.post("Network.emulateNetworkConditionsByRule", params, page.session_id);
        }
        const network_params = if (self.client_came) "{}" else keep_no_bodies;
        for ([_][2][]const u8{ .{ "Page.enable", "{}" }, .{ "Runtime.enable", "{}" }, .{ "Network.enable", network_params }, .{ "Log.enable", "{}" } }) |command| {
            try self.client.post(command[0], command[1], page.session_id);
        }
        // It waited for its rules.
        if (rules != null) try self.client.post("Runtime.runIfWaitingForDebugger", "{}", page.session_id);
    }

    /// Network.enable for a session whose requests are told and whose bodies are
    /// not kept.
    const keep_no_bodies = "{\"maxTotalBufferSize\":0,\"maxResourceBufferSize\":0}";

    /// A client has said something (protocol.Handler.heard): the server is
    /// attached to the pages from the first time on, until the last client has
    /// gone (`clientsGone`).
    ///
    /// With URL rules it is attached before: they hold for whoever uses the
    /// browser. Its sessions keep no body of a request until there is a client,
    /// for a page may read hundreds of megabytes while the browser is open, and
    /// they would be there for one that never comes (GitHub #1473).
    pub fn clientCame(context: *anyopaque) void {
        const self: *Session = @ptrCast(@alignCast(context));
        const first = !self.client_came;
        self.client_came = true;
        if (!self.attached) return self.attach() catch |err| log.warn("mcp: the pages are not attached to: {t}", .{err});
        if (first) self.keepBodies("{}");
    }

    /// Nobody uses the server any more.
    pub fn clientsGone(self: *Session) void {
        if (!self.client_came) return;
        self.client_came = false;
        if (self.url_policy.active()) self.keepBodies(keep_no_bodies) else self.detach();
    }

    fn keepBodies(self: *Session, limits: []const u8) void {
        // One that has crashed as well: its session goes on with its next page.
        for (self.pages.items) |page| {
            if (page.closed or !page.initialized) continue;
            self.client.post("Network.enable", limits, page.session_id) catch |err| log.warn("mcp: Network.enable on page {d}: {t}", .{ page.id, err });
        }
    }

    // ------------------------------------------------------------------
    // Events
    // ------------------------------------------------------------------

    /// A worker target attached (on a page's session, a worker's, or the
    /// browser's), as one is while there are URL rules: Puppeteer's TargetManager
    /// #onAttachedToTarget for it (chrome-devtools-mcp 1.13.0's bundle,
    /// out/Default/gen/src/third_party/index.js). Its own auto-attach (its nested
    /// workers), the URL rules (#maybeSetupNetworkConditions: Network.enable, then
    /// Network.emulateNetworkConditionsByRule), then
    /// Runtime.runIfWaitingForDebugger - sent in that order, not awaited one
    /// by one. Workers are no pages: list_pages never shows them.
    fn attachWorker(self: *Session, target_type: []const u8, worker_session: []const u8) !void {
        const rules = try self.url_policy.ruleParams(self.allocator) orelse return;
        defer self.allocator.free(rules);
        if (!std.mem.eql(u8, target_type, "service_worker")) {
            try self.client.post("Target.setAutoAttach", "{\"autoAttach\":true,\"waitForDebuggerOnStart\":true,\"flatten\":true}", worker_session);
        }
        // For the rules alone: no tool asks a worker's session for a body.
        try self.client.post("Network.enable", keep_no_bodies, worker_session);
        try self.client.post("Network.emulateNetworkConditionsByRule", rules, worker_session);
        try self.client.post("Runtime.runIfWaitingForDebugger", "{}", worker_session);
    }

    /// Everything that the pages have said so far is recorded, each new one is
    /// set up, and those that went are let go: a browser may open and close
    /// thousands while its MCP client says nothing.
    pub fn catchUp(self: *Session) !void {
        _ = try self.client.pump(0);
        try self.initPages();
        self.dropClosed();
        for (self.pages.items) |page| page.logpoints.trim(self.allocator);
    }

    /// The page of a TargetInfo, listed with the next number.
    fn addPage(self: *Session, info: std.json.ObjectMap, session_id: []const u8) !*Page {
        const page = try self.allocator.create(Page);
        page.* = .{ .id = self.next_page_id, .target_id = &.{}, .session_id = &.{}, .url = &.{}, .title = &.{}, .browser_context_id = &.{} };
        errdefer {
            page.deinit(self.allocator);
            self.allocator.destroy(page);
        }
        page.target_id = try self.allocator.dupe(u8, str(info.get("targetId")));
        page.session_id = try self.allocator.dupe(u8, session_id);
        page.url = try self.allocator.dupe(u8, str(info.get("url")));
        page.title = try self.allocator.dupe(u8, str(info.get("title")));
        page.browser_context_id = try self.allocator.dupe(u8, str(info.get("browserContextId")));
        page.keepNavigations(self.max_navigation_saved);
        try self.pages.append(self.allocator, page);
        self.next_page_id += 1;
        self.move(&self.list_state);
        self.move(&self.pages_state);
        return page;
    }

    /// The call that serves `request` sleeps until something may have changed, or for `most_ms` at most, and lets others use the session
    /// meanwhile. What it knew of a page is old afterwards, and the page is there only if the call holds it. It is between the watcher's
    /// `attend` and `leave`. error.Cancelled: its client is gone.
    pub fn rest(self: *Session, most_ms: i64, request: *const Request) !void {
        // What is there already - an earlier call may have taken it out of the queue and not come to it - may be what it waits for. Beside a page
        // that speaks all the time others have their turn even so.
        const came = try self.client.pump(0);
        if (came) try self.initPages();
        if (self.watcher) |watcher| {
            const turns = self.client.turns;
            self.client.turns = null;
            defer self.client.turns = turns;
            return watcher.rest(if (came) @min(most_ms, 1) else most_ms, request.idle);
        }
        if (came) return;
        const ms: u64 = @intCast(@min(@max(most_ms, 1), 10));
        _ = try self.client.pump(ms * std.time.ns_per_ms);
        try self.initPages();
    }

    /// A call begins to look for something in `page`'s documents, or ends: the page tells of their changes (`document_changes`) as long as one does.
    pub fn lookInto(self: *Session, page: *Page, begins: bool) !void {
        if (begins) page.watching_changes += 1 else page.watching_changes -= 1;
        if (page.watching_changes == @intFromBool(begins)) try self.watchDocument(page);
    }

    /// `count` clients hear of `page`'s document now. One that has no session
    /// (`initPage`) is asked for it once it has one.
    pub fn readContent(self: *Session, page: *Page, count: u32) !void {
        if (page.session_id.len == 0) return;
        const before = page.watching_content;
        page.watching_content = count;
        if ((before == 0) != (count == 0)) try self.watchDocument(page);
    }

    /// Say to `page` what of its documents it is to tell. Posted: what is asked after it is answered after it.
    fn watchDocument(self: *Session, page: *Page) !void {
        if (page.closed or page.crashed) return;
        var buffer: [64]u8 = undefined;
        const params = std.fmt.bufPrint(&buffer, "{{\"changes\":{},\"content\":{}}}", .{ page.watching_changes != 0, page.watching_content != 0 }) catch |err| invariant.unexpected(err, @src());
        try self.client.post("Crane._craneWatchDocument", params, page.session_id);
    }

    /// `page` is there no more: a tool has closed it, or the browser says so.
    pub fn pageClosed(self: *Session, page: *Page) void {
        if (page.closed) return;
        page.closed = true;
        // (Its trace went with its session.)
        if (self.recording) |*its| if (its.page == page.id) self.forgetRecording();
        page.closed_at = self.calls;
        self.move(&self.list_state);
        self.move(&self.pages_state);
    }

    /// Nothing is recorded any more, or nobody waits for it.
    pub fn forgetRecording(self: *Session) void {
        if (self.recording) |*its| its.stream.deinit(self.allocator);
        self.recording = null;
    }

    /// A read of one of the resources may give something else.
    fn move(self: *Session, state: *u64) void {
        state.* += 1;
        self.moved = true;
    }

    /// Something has happened on `page` that a client may wait for.
    fn happened(self: *Session, page: *Page, kind: happenings_mod.Kind, ref: u32, url: ?[]const u8, text: ?[]const u8) !void {
        if (self.client_came) try page.happenings.add(self.allocator, kind, ref, url, text);
    }

    /// Page.javascriptDialogOpening, and what has become of it.
    fn dialogOpened(self: *Session, page: *Page, params: std.json.ObjectMap, end: []const u8) !void {
        const words = try std.fmt.allocPrint(self.allocator, "{s}: {s}{s}", .{ str(params.get("type")), str(params.get("message")), end });
        defer self.allocator.free(words);
        return self.happened(page, .dialog, 0, null, words);
    }

    /// Of a message that a collector has just taken.
    fn heard(self: *Session, page: *Page, message: *console.Message) !void {
        try page.console.add(self.allocator, message);
        self.move(&page.console_state);
        try self.happened(page, .console, message.id, null, null);
    }

    /// A request has its answer whole, or has failed.
    fn requestDone(self: *Session, page: *Page, params: std.json.ObjectMap) !void {
        const request = page.network.byRequestId(str(params.get("requestId"))) orelse return;
        try self.happened(page, .request, request.id, null, null);
    }

    fn onEvent(context: *anyopaque, method: []const u8, params: std.json.Value, session_id: []const u8) void {
        const self: *Session = @ptrCast(@alignCast(context));
        self.event(method, params, session_id) catch |err| log.warn("mcp: event {s}: {t}", .{ method, err });
    }

    /// What has become of the page of `session_id`: its own, or its universe's, the one it had included.
    fn fateOf(context: *anyopaque, session_id: []const u8) client_mod.Fate {
        const self: *const Session = @ptrCast(@alignCast(context));
        for (self.pages.items) |page| {
            for ([_]?[]const u8{ page.session_id, page.debugger_session_id, page.former_debugger_session_id }) |its| if (std.mem.eql(u8, its orelse continue, session_id))
                return if (page.closed) .closed else if (page.crashed) .crashed else if (page.dialog != null) .stands else if (page.standsIn() != null) .held else .open;
        }
        return .open;
    }

    fn event(self: *Session, method: []const u8, params: std.json.Value, session_id: []const u8) !void {
        if (params != .object) return;
        const p = params.object;
        // The browser session's: every context's downloads (`saveDownloads`).
        if (std.mem.eql(u8, method, "Browser.downloadWillBegin")) return self.downloads.began(self.allocator, p);
        if (std.mem.eql(u8, method, "Browser.downloadProgress")) {
            const ended = try self.downloads.progress(self.allocator, p) orelse return;
            var arena_state: std.heap.ArenaAllocator = .init(self.allocator);
            defer arena_state.deinit();
            const words = try self.downloads.line(arena_state.allocator(), ended, false);
            for (self.pages.items) |page| if (!page.closed and page.hasFrame(ended.frame_id)) return self.happened(page, .download, 0, ended.url, words);
            return;
        }
        // (What was on its way as the server let go of the pages.)
        if (!self.attached) return;
        if (std.mem.eql(u8, method, "Target.attachedToTarget")) {
            const info = (p.get("targetInfo") orelse return).object;
            const target_type = str(info.get("type"));
            if (std.mem.eql(u8, target_type, "worker") or std.mem.eql(u8, target_type, "shared_worker") or std.mem.eql(u8, target_type, "service_worker")) {
                return self.attachWorker(target_type, str(p.get("sessionId")));
            }
            if (!std.mem.eql(u8, target_type, "page")) return;
            if (self.pageByTarget(str(info.get("targetId")))) |known| {
                // A second session on a page's target is its DevTools universe
                // (logpoints.initUniverse), not a page.
                if (known.session_id.len != 0) return;
                // One from before the server let go of it.
                try replace(self.allocator, &known.session_id, str(p.get("sessionId")));
                try replace(self.allocator, &known.url, str(info.get("url")));
                try replace(self.allocator, &known.title, str(info.get("title")));
                known.start = .unknown;
                return self.initPage(known);
            }
            // TargetManager #onAttachedToTarget: during the initial attach,
            // a target on a URL the policy refuses is detached silently.
            if (self.initial_attach and self.url_policy.active()) {
                var arena_state = std.heap.ArenaAllocator.init(self.allocator);
                defer arena_state.deinit();
                if (!try self.url_policy.isUrlAllowed(arena_state.allocator(), str(info.get("url")))) {
                    const detach_params = try std.fmt.allocPrint(arena_state.allocator(), "{{\"sessionId\":{f}}}", .{std.json.fmt(str(p.get("sessionId")), .{})});
                    try self.client.post("Target.detachFromTarget", detach_params, "");
                    return;
                }
            }
            const page = try self.addPage(info, str(p.get("sessionId")));
            if (self.initial_attach) page.start = .unknown;
            const opener = str(info.get("openerId"));
            if (self.pageByTarget(opener)) |by| {
                if (by.watch) |w| try w.opened.append(self.allocator, page);
                try self.happened(by, .page, page.id, null, null);
            }
            // At once: it may wait for its rules, and a tool for it.
            return self.initPage(page);
        }
        if (std.mem.eql(u8, method, "Target.targetInfoChanged")) {
            const info = (p.get("targetInfo") orelse return).object;
            const page = self.pageByTarget(str(info.get("targetId"))) orelse return;
            const same = std.mem.eql(u8, page.url, str(info.get("url"))) and std.mem.eql(u8, page.title, str(info.get("title")));
            try replace(self.allocator, &page.url, str(info.get("url")));
            try replace(self.allocator, &page.title, str(info.get("title")));
            if (!same) self.move(&self.pages_state);
            return;
        }
        // It comes behind Inspector.targetCrashed on the page's session, and it alone says how.
        if (std.mem.eql(u8, method, "Target.targetCrashed")) {
            const page = self.pageByTarget(str(p.get("targetId"))) orelse return;
            page.crashed = true;
            page.crashes += 1;
            page.end = .of(str(p.get("status")), if (p.get("errorCode")) |code| if (code == .integer) code.integer else 0 else 0);
            return;
        }
        if (std.mem.eql(u8, method, "Target.detachedFromTarget") or std.mem.eql(u8, method, "Target.targetDestroyed")) {
            const target = str(p.get("targetId"));
            const by_session = str(p.get("sessionId"));
            // The universe's session going leaves the page.
            if (by_session.len != 0) for (self.pages.items) |page| {
                const universe = page.debugger_session_id orelse continue;
                if (!std.mem.eql(u8, universe, by_session)) continue;
                if (page.former_debugger_session_id) |former| self.allocator.free(former);
                page.former_debugger_session_id = universe;
                page.debugger_session_id = null;
                return;
            };
            // Let go of (`detach`), and as open as before.
            if (!self.attached and std.mem.eql(u8, method, "Target.detachedFromTarget")) return;
            for (self.pages.items) |page| {
                if ((target.len != 0 and std.mem.eql(u8, page.target_id, target)) or (by_session.len != 0 and std.mem.eql(u8, page.session_id, by_session))) self.pageClosed(page);
            }
            return;
        }
        // The universe's events: set_logpoints' scripts and resolutions.
        if (session_id.len != 0) for (self.pages.items) |universe_page| {
            const universe = universe_page.debugger_session_id orelse continue;
            if (!std.mem.eql(u8, universe, session_id)) continue;
            return universe_page.logpoints.debuggerEvent(self.allocator, method, p, universe_page.url, &self.paths);
        };
        // A page session's events.
        const page = self.pageBySession(session_id) orelse return;
        // Told without Inspector.enable, as Chrome tells it, and before the
        // reload's answer.
        if (std.mem.eql(u8, method, "Inspector.targetReloadedAfterCrash")) {
            page.crashed = false;
            page.document_changes += 1;
            self.move(&page.content_state);
            if (page.watching_changes != 0 or page.watching_content != 0) try self.watchDocument(page);
            return;
        }
        if (std.mem.eql(u8, method, "Crane._craneLoaded")) {
            if (page.start != .unknown) page.start = .over;
            return;
        }
        if (std.mem.eql(u8, method, "Crane._craneHeld")) {
            page.held_by = self.pageByTarget(str(p.get("by")));
            return;
        }
        if (std.mem.eql(u8, method, "Crane._craneDocumentChanged")) {
            if (std.mem.eql(u8, str(p.get("what")), "content")) self.move(&page.content_state) else page.document_changes += 1;
            return;
        }
        if (std.mem.eql(u8, method, "HeapProfiler.addHeapSnapshotChunk")) {
            if (page.heap_capture) |cap| {
                if (std.mem.eql(u8, cap.session_id, session_id) and !cap.failed) {
                    cap.chunks.appendSlice(cap.allocator, str(p.get("chunk"))) catch {
                        cap.failed = true;
                    };
                }
            }
            return;
        }
        if (std.mem.eql(u8, method, "Tracing.tracingComplete")) {
            if (self.recording) |*its| if (its.page == page.id) {
                if (its.stream.items.len == 0) try its.stream.appendSlice(self.allocator, str(p.get("stream")));
                its.is_whole = if (p.get("dataLossOccurred")) |lost| lost != .bool or !lost.bool else true;
                its.is_over = true;
            };
            return;
        }
        if (std.mem.eql(u8, method, "Page.javascriptDialogOpening")) {
            if (page.watch) |w| {
                w.dialog_detected = true;
                if (w.dialog_action.forType(str(p.get("type")))) |action| {
                    // Dialog.accept/dismiss, not awaited; a handled dialog is
                    // no longer the page's open one (McpPage.getDialog).
                    w.dialog_handled = true;
                    const answer = if (std.mem.eql(u8, action, "dismiss"))
                        "{\"accept\":false}"
                    else if (std.mem.eql(u8, action, "accept"))
                        "{\"accept\":true}"
                    else
                        try std.fmt.allocPrint(self.allocator, "{{\"accept\":true,\"promptText\":{f}}}", .{std.json.fmt(action, .{})});
                    defer if (!std.mem.eql(u8, action, "dismiss") and !std.mem.eql(u8, action, "accept")) self.allocator.free(answer);
                    try self.client.post("Page.handleJavaScriptDialog", answer, page.session_id);
                    return self.dialogOpened(page, p, if (std.mem.eql(u8, action, "dismiss")) " (dismissed by the tool that was running)" else " (accepted by the tool that was running)");
                }
                w.aborted = true;
            }
            page.clearDialog(self.allocator);
            page.dialogs += 1;
            page.dialog = .{
                .type = try self.allocator.dupe(u8, str(p.get("type"))),
                .message = try self.allocator.dupe(u8, str(p.get("message"))),
                .default_prompt = try self.allocator.dupe(u8, str(p.get("defaultPrompt"))),
            };
            try self.dialogOpened(page, p, "");
            return;
        }
        if (std.mem.eql(u8, method, "Page.javascriptDialogClosed")) {
            page.clearDialog(self.allocator);
            // It can be looked into again.
            page.document_changes += 1;
            return;
        }
        if (std.mem.eql(u8, method, "Page.fileChooserOpened")) {
            if (page.file_chooser) |fc| {
                if (std.mem.eql(u8, fc.session_id, session_id) and !fc.opened) {
                    fc.opened = true;
                    fc.is_multiple = std.mem.eql(u8, str(p.get("mode")), "selectMultiple");
                    if (p.get("backendNodeId")) |bid| if (bid == .integer) {
                        fc.backend_node_id = bid.integer;
                    };
                }
            }
            return;
        }
        if (std.mem.eql(u8, method, "Page.loadEventFired")) {
            if (page.new_document == .committed) page.new_document = .loaded;
            if (page.watch) |w| if (w.loaded_new_document) {
                w.navigation_finished = true;
            };
            return;
        }
        if (std.mem.eql(u8, method, "Page.frameStoppedLoading")) {
            // Puppeteer's Frame._onLoadingStopped: the main frame's
            // lifecycle has "load" - which ends a wait for a new document's
            // load (`new_document`).
            if (!std.mem.eql(u8, str(p.get("frameId")), page.mainFrameId())) return;
            if (page.new_document == .committed) page.new_document = .loaded;
            if (page.watch) |w| if (w.loaded_new_document) {
                w.navigation_finished = true;
            };
            return;
        }
        if (std.mem.eql(u8, method, "Page.frameStartedNavigating") or std.mem.eql(u8, method, "Page.frameRequestedNavigation")) {
            const w = page.watch orelse return;
            if (!std.mem.eql(u8, str(p.get("frameId")), page.mainFrameId())) return;
            const kind = str(p.get("navigationType"));
            if (std.mem.eql(u8, method, "Page.frameStartedNavigating") and (std.mem.eql(u8, kind, "sameDocument") or std.mem.eql(u8, kind, "historySameDocument"))) return;
            w.navigation_started = true;
            return;
        }
        if (std.mem.eql(u8, method, "Page.navigatedWithinDocument")) {
            // The main frame's URL moves (Puppeteer's Frame
            // _navigatedWithinDocument, which page.url() reads).
            if (!std.mem.eql(u8, str(p.get("frameId")), page.mainFrameId())) return;
            try replace(self.allocator, &page.url, str(p.get("url")));
            page.same_document_navigated = true;
            self.move(&self.pages_state);
            try self.happened(page, .navigation, 0, page.url, null);
            return;
        }
        if (std.mem.eql(u8, method, "Page.frameNavigated")) {
            const frame = (p.get("frame") orelse return).object;
            if (frame.get("parentId") != null) return;
            // The main frame names the page's URL; its new document starts
            // the collectors' next navigation (PageCollector's
            // 'framenavigated' for the main frame - a same-document
            // navigation is Page.navigatedWithinDocument, which keeps it).
            try replace(self.allocator, &page.url, str(frame.get("url")));
            const frame_id = str(frame.get("id"));
            if (page.main_frame_id == null or !std.mem.eql(u8, page.main_frame_id.?, frame_id)) {
                const copy = try self.allocator.dupe(u8, frame_id);
                if (page.main_frame_id) |old| self.allocator.free(old);
                page.main_frame_id = copy;
            }
            const from = page.next_document_from;
            page.next_document_from = null;
            try page.console.split(self.allocator, if (from) |id| page.console.indexFrom(id) else null);
            try page.network.split(self.allocator, page.mainFrameId());
            for ([_]*u64{ &page.console_state, &page.network_state, &page.content_state, &self.pages_state }) |state| self.move(state);
            if (from == null) page.clearCssSheets(self.allocator);
            // A new document: its "load" is still to come (`new_document`).
            const shown_again = std.mem.eql(u8, str(p.get("type")), "BackForwardCacheRestore");
            page.new_document = if (shown_again) .loaded else .committed;
            const loader_id = try self.allocator.dupe(u8, str(frame.get("loaderId")));
            if (page.loader_id) |old| self.allocator.free(old);
            page.loader_id = loader_id;
            if (page.watch) |w| {
                w.loaded_new_document = true;
                w.navigation_started = true;
                if (shown_again) w.navigation_finished = true;
            }
            try self.happened(page, .navigation, 0, page.url, null);
            return;
        }
        if (std.mem.eql(u8, method, "Runtime.executionContextCreated")) {
            const context = (p.get("context") orelse return).object;
            const aux = context.get("auxData") orelse return;
            if (aux != .object) return;
            const id = context.get("id") orelse return;
            if (id != .integer) return;
            // FrameManager #onExecutionContextCreated: the main world by
            // isDefault, the utility world by its name; no other.
            const is_default = if (aux.object.get("isDefault")) |d| d == .bool and d.bool else false;
            // A new document, in one of its frames.
            if (is_default) page.document_changes += 1;
            const world: World = if (is_default) .main else if (std.mem.eql(u8, str(context.get("name")), utility_world_name)) .utility else return;
            try self.addContext(page, id.integer, str(aux.object.get("frameId")), world);
            return;
        }
        if (std.mem.eql(u8, method, "Runtime.executionContextDestroyed")) {
            const id = p.get("executionContextId") orelse return;
            if (id != .integer) return;
            page.removeContext(self.allocator, id.integer);
            if (page.main_context_id == id.integer) page.main_context_id = null;
            page.logpoints.contextDestroyed(self.allocator, id.integer);
            return;
        }
        if (std.mem.eql(u8, method, "Runtime.executionContextsCleared")) {
            for (page.contexts.items) |*c| c.deinit(self.allocator);
            page.contexts.clearRetainingCapacity();
            page.main_context_id = null;
            page.logpoints.contextsCleared(self.allocator);
            page.next_document_from = page.console.next_id;
            page.clearCssSheets(self.allocator);
            return;
        }
        if (std.mem.eql(u8, method, "Runtime.consoleAPICalled")) {
            const id = p.get("executionContextId") orelse return;
            if (id != .integer or !page.isMainWorld(id.integer)) return;
            if (try console.fromConsoleApi(self.allocator, p)) |message| try self.heard(page, message);
            return;
        }
        if (std.mem.eql(u8, method, "CSS.styleSheetRemoved")) return page.dropCssSheet(self.allocator, str(p.get("styleSheetId")));
        if (std.mem.eql(u8, method, "CSS.styleSheetAdded")) {
            const header_val = p.get("header") orelse return;
            if (header_val != .object) return;
            const h = header_val.object;
            const sid = str(h.get("styleSheetId"));
            if (sid.len == 0) return;
            const url = try self.allocator.dupe(u8, str(h.get("sourceURL")));
            errdefer self.allocator.free(url);
            const origin = try self.allocator.dupe(u8, str(h.get("origin")));
            errdefer self.allocator.free(origin);
            const start_line = json_value.integer(h.get("startLine")) orelse 0;
            const start_col = json_value.integer(h.get("startColumn")) orelse 0;
            const is_inline = if (h.get("isInline")) |v| v == .bool and v.bool else false;
            const is_constructed = if (h.get("isConstructed")) |v| v == .bool and v.bool else false;
            try page.putCssSheet(self.allocator, sid, .{
                .source_url = url,
                .origin = origin,
                .start_line = start_line,
                .start_col = start_col,
                .is_inline = is_inline,
                .is_constructed = is_constructed,
            });
            return;
        }
        if (std.mem.eql(u8, method, "Log.entryAdded")) {
            if (try console.fromLogEntry(self.allocator, p)) |message| try self.heard(page, message);
            return;
        }
        if (std.mem.eql(u8, method, "Fetch.requestPaused")) {
            return @import("tools/network.zig").handleRequestPaused(self, page, p);
        }
        if (std.mem.startsWith(u8, method, "Network.")) {
            const name = method["Network.".len..];
            const known = [_][]const u8{ "requestWillBeSent", "responseReceived", "responseReceivedExtraInfo", "loadingFailed" };
            for (known) |listed| if (std.mem.eql(u8, name, listed)) self.move(&page.network_state);
            if (std.mem.eql(u8, name, "requestWillBeSent")) return page.network.requestWillBeSent(self.allocator, p);
            if (std.mem.eql(u8, name, "requestWillBeSentExtraInfo")) return page.network.requestWillBeSentExtraInfo(self.allocator, p);
            if (std.mem.eql(u8, name, "responseReceived")) return page.network.responseReceived(self.allocator, p);
            if (std.mem.eql(u8, name, "responseReceivedExtraInfo")) return page.network.responseReceivedExtraInfo(self.allocator, p);
            if (std.mem.eql(u8, name, "loadingFinished")) {
                page.network.loadingFinished(p);
                return self.requestDone(page, p);
            }
            if (std.mem.eql(u8, name, "loadingFailed")) {
                try page.network.loadingFailed(self.allocator, p);
                return self.requestDone(page, p);
            }
            if (std.mem.eql(u8, name, "webSocketCreated")) return page.socketOpened(self.allocator, str(p.get("requestId")), str(p.get("url")));
            if (std.mem.eql(u8, name, "webSocketClosed")) return page.socketClosed(self.allocator, str(p.get("requestId")));
            if (std.mem.eql(u8, name, "webSocketFrameReceived")) {
                const frame = p.get("response") orelse return;
                if (frame != .object) return;
                return self.happened(page, .websocket, 0, page.sockets.get(str(p.get("requestId"))) orelse "", str(frame.object.get("payloadData")));
            }
            if (std.mem.eql(u8, name, "eventSourceMessageReceived")) {
                const request = page.network.byRequestId(str(p.get("requestId")));
                const words = try std.fmt.allocPrint(self.allocator, "{s}: {s}", .{ str(p.get("eventName")), str(p.get("data")) });
                defer self.allocator.free(words);
                return self.happened(page, .eventsource, 0, if (request) |r| r.url else "", words);
            }
            return;
        }
        if (std.mem.eql(u8, method, "Runtime.exceptionThrown")) {
            if (try console.fromException(self.allocator, p)) |message| try self.heard(page, message);
            return;
        }
    }

    /// Record context `id` of `frame_id`'s `world` (once: the answer to
    /// Page.createIsolatedWorld and its executionContextCreated name the
    /// same one).
    pub fn addContext(self: *Session, page: *Page, id: i64, frame_id: []const u8, world: World) !void {
        for (page.contexts.items) |c| if (c.id == id) return;
        const frame = try self.allocator.dupe(u8, frame_id);
        errdefer self.allocator.free(frame);
        try page.contexts.append(self.allocator, .{ .id = id, .frame_id = frame, .world = world });
        if (world == .main and std.mem.eql(u8, frame_id, page.mainFrameId())) page.main_context_id = id;
    }

    pub fn pageByTarget(self: *Session, target_id: []const u8) ?*Page {
        for (self.pages.items) |page| if (!page.closed and std.mem.eql(u8, page.target_id, target_id)) return page;
        return null;
    }

    fn pageBySession(self: *Session, session_id: []const u8) ?*Page {
        if (session_id.len == 0) return null;
        for (self.pages.items) |page| if (std.mem.eql(u8, page.session_id, session_id)) return page;
        return null;
    }

    /// Wait up to `timeout_ms` of wall time until `done` holds, pumping
    /// events. The deadline is the clock's, whatever comes meanwhile
    /// (client.Deadline; GH #120).
    pub fn waitUntil(self: *Session, timeout_ms: u32, context: anytype, comptime done: fn (@TypeOf(context)) bool) !bool {
        const deadline = client_mod.Deadline.after(timeout_ms);
        while (!done(context)) {
            const left_ns = deadline.leftNs() orelse {
                if (builtin.is_test) self.given_up_waits += 1;
                return false;
            };
            try self.pause(left_ns);
        }
        return true;
    }

    /// Who waits for something looks again after this: what the pages have said is recorded, and the server's other clients have had
    /// their turn, for ten milliseconds or for `most_ns`. What the caller knew of another page than its own may be old afterwards.
    pub fn pause(self: *Session, most_ns: u64) !void {
        const slice_ns: u64 = 10 * std.time.ns_per_ms;
        if (self.client.turns == null) {
            _ = try self.client.pump(@min(most_ns, slice_ns));
            return;
        }
        // Beside a page that speaks all the time others have their turn even so.
        self.client.rest(if (try self.client.pump(0)) 1 else @min(most_ns, slice_ns));
    }

    /// A tool begins, or what reads a page as one does, until `endWork`: while it waits the server's other clients have their
    /// turns (Client.Turns), and no page that it may know of is freed.
    pub fn beginWork(self: *Session) !u64 {
        try self.at_work.append(self.allocator, self.calls + 1);
        self.calls += 1;
        self.client.turns = self.turns;
        return self.calls;
    }

    pub fn endWork(self: *Session, call: u64) void {
        self.client.turns = null;
        for (self.at_work.items, 0..) |one, i| if (one == call) {
            _ = self.at_work.swapRemove(i);
            return;
        };
    }

    /// Whether a tool is at work that began before `page` was closed.
    fn mayBeKnown(self: *const Session, page: *const Page) bool {
        for (self.at_work.items) |call| if (call <= page.closed_at) return true;
        return false;
    }
};

/// A JSON string's value, or "" for anything else.
pub fn str(value: ?std.json.Value) []const u8 {
    const v = value orelse return "";
    return if (v == .string) v.string else "";
}

fn replace(allocator: Allocator, field: *[]u8, value: []const u8) !void {
    if (std.mem.eql(u8, field.*, value)) return;
    const copy = try allocator.dupe(u8, value);
    allocator.free(field.*);
    field.* = copy;
}
