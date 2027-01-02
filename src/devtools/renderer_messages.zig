//! What the browser's process and a page's say to each other about the page: its
//! start (service `.process`) and the remote end's two halves (service `.devtools`;
//! GitHub #691, docs/research/a-process-for-each-page.md).
//!
//! Each of these messages is what the devtools thread posts to a Browser's thread
//! when both are in one process, and what that thread posts back
//! (browser_side.zig's tasks, its TargetEvents): the same steps, said instead of
//! posted. RemoteRenderer (remote_renderer.zig) says and hears them in the browser's
//! process, renderer_process.zig in the page's.
//!
//! A session is named by a number that the browser gives (`Line`): the page's process
//! never learns whose connection it answers.

const std = @import("std");
const Allocator = std.mem.Allocator;
const browser = @import("browser");
const host_bridge = @import("host_bridge.zig");
const fetch = @import("fetch");
const NetworkContext = fetch.network.NetworkContext;

pub const TabId = host_bridge.TabId;
const TargetEvent = @import("browser_side.zig").TargetEvent;
const worker_relay = @import("worker_relay.zig");
const WorkerDoor = worker_relay.WorkerDoor;
const WorkerKind = @import("html").worker_inspection.Kind;
const PageElsewhere = @import("html").worker_inspection.PageElsewhere;
const page_domains = @import("domains/page_domains.zig");
const fetch_domain = @import("domains/fetch.zig");
const held_tab = @import("held_tab.zig");
const joint_history = @import("html").navigation.joint_history;
const Download = @import("html").navigation.download_events.Change;

/// A session's number between the two processes, or that of one command whose
/// answer the browser waits for (`Answer`).
pub const Line = u64;

/// What the page's thread says of a marker (`ToPage.marker`) as it comes to it: `host_bridge.shownBy` its tab. Written there, or by the
/// thread that hears it of the page's process; read by the devtools thread.
pub const Passed = struct {
    shown: host_bridge.Shown = .{},
    is_there: std.atomic.Value(bool) = .init(false),

    pub fn say(self: *Passed, shown: host_bridge.Shown) void {
        self.shown = shown;
        self.is_there.store(true, .release);
    }

    /// Null: it has not come to it.
    pub fn heard(self: *const Passed) ?host_bridge.Shown {
        return if (self.is_there.load(.acquire)) self.shown else null;
    }
};

/// How many ids there are for what one process makes by itself - frames, popups. The first of them all
/// are the browser's, which names a tab before it is made, and each page's process has its own
/// (`Start.first_id`): the frames of the page that comes after a crash are not the last one's.
pub const own_ids: u64 = 1 << 32;

/// Where the ids of the page's process number `n` begin, which is counted from 0. They come again after
/// some thirty thousand, for an id has 48 bits (Browser.inspectorGroup): Server.nextIds leaves out those
/// that a page still has.
pub fn firstIdOf(n: u64) u64 {
    return own_ids * (1 + n % ((1 << 15) - 1));
}

/// The start of a page's process (service `.process`): all that it is given, in two messages.
pub const ToProcess = union(enum) {
    /// Make a Browser. One that waits ready has heard this and no more: a new tab then costs what
    /// a tab costs (RemoteRenderer.Started). A copy of that one hears it first, and has done it.
    prepare: struct {
        /// The program that says it: the same one that hears it, or neither knows what
        /// the other means (`build_id`).
        build: []const u8,
        /// The first of its own ids (`firstIdOf`), for what its Browser may make.
        first_id: u64,
        settings: Settings,
        /// It is to be copied for each page from then on, and has none itself.
        is_copied: bool,
    },
    /// It is a renderer of the browser's from now on, and tabs come.
    begin: struct {
        /// As `prepare`'s, which may have been said to the process that this one is a copy of.
        first_id: u64,
        /// Its half of every frame id (ids.zig), and the browser context it is of.
        token: u64,
        context_id: [32]u8,
        /// Its half of what else its pages name (BrowserSide.own_token).
        own_token: u64,
        /// Whether the browser writes what its pages log (`ToBrowser.log`).
        tells_log: bool,
    },
};

/// Which program this is.
pub const build_id = @import("build_options").crane_version ++ "+" ++ @import("build_options").crane_git_sha;

/// A BrowserConfig as it crosses: what a page may see of how its browser was
/// started. What is the browser's own stays there: the profile directory, how the
/// network is reached - the proxy, the certificates that are trusted - and its cache.
pub const Settings = struct {
    user_agent: ?[]const u8 = null,
    local_network: NetworkContext.LocalNetworkPolicy = .permission,
    address_space_overrides: []const u8 = "",
    focus: browser.BrowserConfig.FocusModel = .every_tab,
    back_forward_cache_size: usize,
    back_forward_cache_ttl_seconds: u64,
    preferences: @import("platform").UserPreferences,
    js_memory_limit: ?usize = null,
    picture_memory_limit: ?usize = null,
    print_file_limit: ?u64 = null,
    unix_epoch: ?i64 = null,
    enable_test_utils: bool = false,
    enable_automation: bool = false,
    third_party_storage_partitioning: bool = true,
    jobs_wait_ms: u32,

    /// BORROWS from `given`.
    pub fn of(given: *const browser.BrowserConfig) Settings {
        return .{
            .user_agent = given.user_agent,
            .local_network = given.local_network,
            .address_space_overrides = given.address_space_overrides,
            .focus = given.focus,
            .back_forward_cache_size = given.back_forward_cache_size,
            .back_forward_cache_ttl_seconds = given.back_forward_cache_ttl_seconds,
            .preferences = given.preferences,
            .js_memory_limit = given.js_memory_limit,
            .picture_memory_limit = given.picture_memory_limit,
            .print_file_limit = given.print_file_limit,
            .unix_epoch = given.unix_epoch,
            .enable_test_utils = given.enable_test_utils,
            .enable_automation = given.enable_automation,
            .third_party_storage_partitioning = given.third_party_storage_partitioning,
            .jobs_wait_ms = given.jobs_wait_ms,
        };
    }

    /// The configuration of the one Browser of a page's process. It BORROWS from `self`.
    pub fn config(self: *const Settings) browser.BrowserConfig {
        return .{
            // Its tabs are made one by one, as the browser asks for them.
            .first_page = false,
            // What its context shares stands in the browser's process: a Profile
            // of its own here would share it with nobody.
            .own_profile = false,
            .user_agent = self.user_agent,
            // The browser's process asks the network for it (fetch.network.NetworkChannel).
            .proxy = .direct,
            .local_network = self.local_network,
            .address_space_overrides = self.address_space_overrides,
            .focus = self.focus,
            .back_forward_cache_size = self.back_forward_cache_size,
            .back_forward_cache_ttl_seconds = self.back_forward_cache_ttl_seconds,
            .preferences = self.preferences,
            .js_memory_limit = self.js_memory_limit,
            .picture_memory_limit = self.picture_memory_limit,
            .print_file_limit = self.print_file_limit,
            .unix_epoch = self.unix_epoch,
            .enable_test_utils = self.enable_test_utils,
            .enable_automation = self.enable_automation,
            .third_party_storage_partitioning = self.third_party_storage_partitioning,
            .jobs_wait_ms = self.jobs_wait_ms,
        };
    }
};

/// Who a command's answer goes to, when the page's process gives it.
pub const Answer = struct {
    line: Line,
    /// The command's own id, and its session's (empty: none is named).
    command: i64,
    session_id: []const u8,

    pub fn wireCheck(self: *const Answer) bool {
        return self.session_id.len <= 32;
    }
};

/// What the browser holds of one domain of a session for the tab's next page, bytes that it
/// does not read (page_domains.Kept).
pub const KeptState = struct { domain: page_domains.Keeps, bytes: []const u8 };

/// A session history that a tab takes over in place of its initial entry
/// (Browser.CreateTabOptions.restore).
pub const Restored = struct { history: joint_history.Description, current: joint_history.RestoreCurrent };

/// What the browser says about a page's tabs and sessions.
pub const ToPage = union(enum) {
    /// Make tab `tab` - the browser has named it already - and go to `url`. `restores`: it stands
    /// in for one whose process ended, with the history that the browser held of it. `has_session_storage`: that one has left some, and it is asked for. `window`: its bounds.
    create_tab: struct { tab: TabId, url: []const u8, background: bool, hold: bool, window: ?browser.viewport.WindowChange = null, restores: ?Restored = null, has_session_storage: bool = false },
    close_tab: struct { tab: TabId, prompt_unload: bool, at: enum(u8) { in_order, task_boundary, session_message } },
    /// The tab closes once its script has ended: what that may stand in ends
    /// (browser_side.TabClosesTask).
    tab_closes: TabId,
    /// Page.close: the tab closes behind what its sessions were sent, its documents asked first; and
    /// `marker` is said (`ToBrowser.passed`) once it has, or stays.
    close_page: struct { tab: TabId, marker: u64 },
    activate_tab: TabId,
    /// Page.stopLoading (browser_target.StopLoadingTask).
    stop_loading: TabId,
    /// A held tab's first navigation goes on.
    release_tab: struct { tab: TabId, page_opened_it: bool },
    /// Whether tabs that its pages open start held.
    hold_popups: bool,

    /// `kept`: what the browser holds of the session, which was on the tab's last page.
    attach: struct { line: Line, session_id: []const u8, tab: TabId, target_id: [32]u8, is_local: bool, kept: []const KeptState = &.{} },
    /// A client's message for a session, as it came.
    message: struct { line: Line, order: Order, raw: []const u8 },
    /// The session's tab closes: what it said and did not run is dropped.
    closing: Line,
    detach: Line,
    /// Its client has sent Page.disable, which may wait behind the page's dialog (PageSession.disables_page).
    disables_page: Line,
    /// One that heard of the tab's dialog may have gone (browser_side.DialogLeftTask).
    dialog_left: TabId,
    /// The tab stands in for one whose process went, and Page.reload, the session's `command`,
    /// asked for it: it goes on, reloaded if it took over the other's history
    /// (browser_side.ReviveReloadTask). A line of 0: the session has gone.
    revive: struct { tab: TabId, line: Line, command: i64, reloads: bool },

    /// A worker's session, as `attach` is a page's. The page's process has given the worker its
    /// number.
    attach_worker: struct { line: Line, session_id: []const u8, worker: u64, is_local: bool },
    worker_message: struct { line: Line, order: WorkerOrder, raw: []const u8 },
    detach_worker: Line,

    /// What a session of the browser's own target holds of the requests of every page (Fetch.enable
    /// there); of none, it holds nothing any more, and says so (`ToBrowser.holds_none`).
    hold_for: struct { line: Line, session_id: []const u8, is_local: bool, held: fetch_domain.Kept },
    /// That session's word about a request that it held here (`raw`, as it came), answered on the thread that reads.
    decide_for: struct { line: Line, raw: []const u8 },

    /// No client keeps the worker from its script any more.
    release_worker: u64,
    /// A client ended it (Target.closeTarget).
    close_worker: u64,
    /// A client ends the script that it runs now (Runtime.terminateExecution).
    end_worker_script: u64,
    /// How many sessions will wait for a new worker (WorkerDoor.setWaiters).
    worker_waiters: WorkerDoor.Waiters,

    /// Say when the page's thread comes to this (`ToBrowser.passed`), ahead of what
    /// its page has queued.
    marker: struct { number: u64, tab: TabId },
    /// Stop the script that the tab runs now; and ask again, while that is undecided
    /// (BrowserHost.renewTabAbort). `document`: as host_bridge.abortTabScript has it.
    abort_script: struct { tab: TabId, document: ?u64 },
    renew_abort: TabId,
    /// The tab closes, and its page's time for that is over once it has had `page_has_ms`. It was told to at `since_ns` (BrowserHost.abortTabEnd).
    abort_end: struct { tab: TabId, page_has_ms: i64, since_ns: u64 },
    /// The tab is another process's from now on, and its page goes on where nobody sees it: with the script that runs, and then to its end (Server.leaveUnseen).
    unseen: TabId,
    /// The tab's open dialog is answered.
    answer_dialog: struct { tab: TabId, accept: bool, text: []const u8 },

    window: struct { answer: Answer, tab: TabId, window_id: i64, what: Window },
    memory_pressure: MemoryPressure,
    /// The person asks that their data be not sold or shared, or no more: for the page that is next
    /// (Browser.setGlobalPrivacyControl). A process begins with nobody asking.
    privacy_control: bool,
    /// The browser's screens beside the first (domains/screens.zig).
    screens: []const @import("html").screen_info.Placed,
    /// What its pages do is written down for a client from here on, as this says (tracing.zig), or no more. Heard on the thread
    /// that reads: a page that is at work holds it up no more than its last word.
    trace: ?@import("tracing.zig").Asked,
    /// The process's pages have no session storage of that site any more (domains/site_storage.zig).
    clear_sessions: struct { origin: []const u8, top_level_site: []const u8, has_cross_site_ancestor: bool },
    /// The browser ends, or the process's browser context does, and it has pages or workers still: none of their scripts runs any
    /// more, what they put off until their end is done (Browser.leave), and the process ends itself (RemoteRenderer.leave).
    leave,
    /// A client cancels the download of that id.
    cancel_download: [36]u8,
    /// One that the page's process has let go of went on, or ended, which its tab's sessions hear of there
    /// (domains/page.zig `WentOnTask`).
    download_went_on: struct { tab: TabId, guid: [36]u8, state: Download.State, received: u64, total: u64 },

    pub const WorkerOrder = enum(u8) {
        in_order,
        /// It does not wait for the worker's script (WorkerRelay.postBesideScripts).
        beside_scripts,
        /// A request that the session held is decided, on the thread that reads.
        at_once,
    };

    pub const Order = enum(u8) {
        /// Behind all that was said before it.
        in_order,
        /// An open dialog does not hold it up.
        beside_dialogs,
        /// It starts a navigation: ahead of what the page has queued.
        navigation,
        /// Its client's input: ahead of what the page's own scheduler has raised.
        input,
        /// It is about what the page's thread may stand in: the thread that reads answers it
        /// (Server.handleMessage says which these are).
        at_once,
        /// `in_order`, and the requests that the session holds and a thread stands in go on
        /// at once.
        lets_go,
    };

    pub const Window = union(enum) {
        get_for_target,
        get_bounds,
        set: browser.viewport.WindowChange,
        set_contents: struct { width: ?i64, height: ?i64 },
    };

    pub const MemoryPressure = @import("platform").MemoryPressureLevel;
};

/// What a page's process says of its tabs, and what its sessions say to their clients.
pub const ToBrowser = union(enum) {
    /// A session's answer or event, whole, for its client; or the answer that an
    /// `Answer` was given for.
    said: struct { line: Line, message: []const u8 },
    /// A Fetch.requestPaused, for its client, without the cookies that go with the request: the
    /// browser puts them into it (paused_cookies.zig).
    paused: struct { line: Line, message: []const u8, url: []const u8, cookies: fetch.algorithms.cookies.Facts },
    /// Network.getCookies, `line`'s command `command`, is for these URLs, of a page of that
    /// one: the browser answers it.
    cookies_of: struct { line: Line, command: i64, urls: []const []const u8, top_level_url: ?[]const u8 },
    /// `line` holds nothing here any more, and all that it asked is answered.
    holds_none: Line,
    /// A request that the session `line` held went with its worker (SessionLink.Away.aborted).
    aborted: struct { line: Line, job: u64 },
    /// `line`'s tab shows another page from here on, and what this says of it waits until the devtools thread has
    /// heard of that (`navigated`, which follows): it ends the session's own on the workers of the last page first.
    /// Not `holds`: `navigated` does not follow.
    commits: struct { line: Line, holds: bool },
    /// `line`'s Network domain is enabled, or no more: the browser says the two events of what goes over
    /// the network, whose headers the page's process has not whole.
    hears_network: struct { line: Line, hears: bool },
    /// The page's thread came to that `marker`.
    passed: struct { number: u64, shown: host_bridge.Shown },
    /// `create_tab` was carried out: which tab it made (null: none).
    tab_made: struct { tab: TabId, made: ?TabId },
    /// A download began, went on or ended (html.navigation.download_events.Change). Its file's path is
    /// the browser's to know (html.downloads.DownloadRelay).
    download: struct { guid: [36]u8, navigable: u64, tab: TabId, url: []const u8, suggested_filename: []const u8, state: Download.State, received: u64, total: u64, refused: ?Download.Limit },

    tab_created: struct { tab: TabId, opened_by: ?host_bridge.OpenedBy, has_opener: bool, held: bool },
    /// The tab closes, and its page's `pagehide` comes now (`Server.watchClosing`).
    tab_closes: TabId,
    tab_destroyed: TabId,
    navigated: struct { navigable: u64, url: []const u8, cross_document: bool, document: u64, page: @FieldType(@FieldType(TargetEvent, "navigated"), "page") },
    title_changed: struct { tab: TabId, title: []const u8 },
    run_if_waiting: struct { tab: TabId, session_id: [32]u8 },
    dialog_opening: TabId,
    dialog_closed: TabId,

    /// What the browser holds of a session's domain from here on, ahead of the answer to the command
    /// that changed it (PageSession.beforeAnswer) and together with it: `comes_with_answer`.
    kept: struct { line: Line, state: KeptState, comes_with_answer: bool },
    /// What has changed of a tab's session history, and its window.
    history: struct { tab: TabId, change: held_tab.HistoryChange },
    window: struct { tab: TabId, bounds: browser.viewport.WindowBounds },

    /// Lines for the browser's own log: a console message, a navigation. Of a page of `tab`.
    log: struct { tab: TabId, text: []const u8 },

    /// A piece of what its pages did (dom.trace); the last one may have nothing. `thread`: as `ToPage.trace` had it.
    traced: struct { thread: u64, bytes: []const u8, is_last: bool },

    /// Its workers (worker_relay.WorkerEvent), each by a number that it has from here on.
    /// `service_worker`: the number that the browser's process has given a service worker; 0 of the others.
    worker_created: struct { worker: u64, kind: WorkerKind, tab: TabId, frame: u64, elsewhere: ?PageElsewhere, parent: u64, url: []const u8, target_id: [32]u8, service_worker: u64 },
    worker_started: struct { worker: u64, url: []const u8, held: bool },
    worker_runs_if_waiting: struct { worker: u64, session_id: [32]u8 },
    worker_destroyed: u64,
    /// The sessions of a page of another process, which made a shared worker in this one, hear of its script.
    page_hears: struct { page: PageElsewhere, event: worker_relay.WorkerEvent.ScriptEvent, params: []const u8 },
};

test "a configuration crosses whole" {
    const ipc = @import("ipc");
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const given: browser.BrowserConfig = .{
        .user_agent = "Somebody/1.0",
        .proxy = .{ .manual = .{ .http = "http://somebody:secret@p.test:1" } },
        .address_space_overrides = "127.0.0.1:80=public",
        .focus = .active_tab,
        .js_memory_limit = 123456789,
        .picture_memory_limit = 12345678,
        .print_file_limit = 5 << 32,
        .enable_automation = true,
    };
    const bytes = try ipc.wire.encode(arena, ToProcess, .{ .prepare = .{ .build = build_id, .first_id = own_ids, .settings = .of(&given), .is_copied = true } });
    const heard = try ipc.wire.decode(bytes, arena, ToProcess);
    const config = heard.prepare.settings.config();
    try std.testing.expectEqualStrings("Somebody/1.0", config.user_agent.?);
    try std.testing.expectEqualStrings("127.0.0.1:80=public", config.address_space_overrides);
    try std.testing.expect(config.enable_automation and !config.first_page);
    // What a page has no business to know is not in it.
    try std.testing.expect(std.mem.indexOf(u8, bytes, "secret") == null);
    try std.testing.expectEqual(.active_tab, config.focus);
    try std.testing.expectEqual(123456789, config.js_memory_limit);
    try std.testing.expectEqual(12345678, config.picture_memory_limit);
    try std.testing.expectEqual(5 << 32, config.print_file_limit);
    try std.testing.expectEqual(given.back_forward_cache_size, config.back_forward_cache_size);
    try std.testing.expectEqual(null, config.profile_dir);
}
