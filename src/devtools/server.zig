//! The remote end's server: the devtools thread, its listener and pipe, its
//! connections, and the routing of every message (tmp/plans/cdp-part1-design.md
//! 2.1-2.3).
//!
//! Chromium's DevToolsHttpHandler (content/browser/devtools/
//! devtools_http_handler.cc, BSD-3) runs the HTTP server and its WebSocket
//! connections on a thread of its own and hands each message to the UI
//! thread, where DevToolsSession routes it; DevToolsPipeHandler
//! (devtools_pipe_handler.cc) reads and writes the pipe on two threads of
//! its own. Crane's shape is the same:
//! - the ACCEPTOR thread waits for TCP connections (devtoolsAccept, with no
//!   timeout: the server's stop wakes it, so an idle server makes no
//!   syscalls - Chrome's socket watcher on its IO thread's message loop
//!   wakes only for a connection or a quit);
//! - each connection has a READER thread (HTTP request head, then WebSocket
//!   frames - or the pipe's NUL-delimited messages) and a WRITER thread (its
//!   outbound FIFO, framed for its transport). Both are pumps: they decide
//!   nothing;
//! - the DEVTOOLS thread owns everything else - the HTTP endpoints and their
//!   checks, the target registry, every session, the browser target's
//!   domains (browser_target.zig) - and posts a page session's messages to
//!   its Browser's thread (browser_side.zig).
//! The devtools thread never touches a DOM or an engine.

const std = @import("std");
// Crane's version and commit (build.zig.zon, -Dcrane-git-sha): Browser.getVersion.
const build_options = @import("build_options");
const Allocator = std.mem.Allocator;
const platform = @import("platform");
const invariant = @import("invariant");
const dropping = @import("dropping");
const sorting = @import("sorting");
const runtime = @import("runtime");
const hr_time = @import("hr_time");
const ids = @import("ids.zig");
const http = @import("http.zig");
const ws = @import("websocket_server.zig");
const json_rpc = @import("json_rpc.zig");
const dispatch = @import("dispatch.zig");
const outbound = @import("outbound.zig");
const targets = @import("targets.zig");
const host_bridge = @import("host_bridge.zig");
const browser_side = @import("browser_side.zig");
const browser_target = @import("browser_target.zig");
const screens_domain = @import("domains/screens.zig");
const memory_domain = @import("domains/memory.zig");
const storage_domain = @import("domains/storage.zig");
const service_workers_domain = @import("domains/service_workers.zig");
const permissions_domain = @import("domains/permissions.zig");
const downloads_domain = @import("domains/downloads.zig");
const tracing = @import("tracing.zig");
const crane_webdriver = @import("domains/crane_webdriver.zig");
const document_watch = @import("domains/document_watch.zig");
const protocol = @import("protocol/root.zig");
const params_reader = @import("params.zig");
const PageSession = @import("page_session.zig").PageSession;
const fetch_interception = @import("fetch_interception.zig");
const held_commands = @import("held_commands.zig");
const page_domains = @import("domains/page_domains.zig");
const fetch_domain = @import("domains/fetch.zig");
const emulation_domain = @import("domains/emulation.zig");
const network_domain = @import("domains/network.zig");
const worker_relay = @import("worker_relay.zig");
const worker_session = @import("worker_session.zig");
const BrowserSide = browser_side.BrowserSide;
const remote_renderer = @import("remote_renderer.zig");
const RemoteRenderer = remote_renderer.RemoteRenderer;
const ipc = @import("ipc");
const WorkerProcesses = @import("html").worker_processes.WorkerProcesses;
const messages = @import("renderer_messages.zig");

/// The Fetch commands the devtools thread answers (dispatch.zig's handler
/// set: domains/fetch.zig DevtoolsThread).
pub const FetchDevtoolsHandlers = struct {
    pub const Fetch = @import("domains/fetch.zig").DevtoolsThread;
};

/// Every Fetch command of a shared or service worker's session, answered on
/// the devtools thread (domains/fetch.zig WorkerHandlers; lane cdpworker1
/// F3c2a).
pub const FetchWorkerHandlers = @import("domains/fetch.zig").WorkerHandlers;

/// Runtime.terminateExecution on a page's session, answered on the devtools
/// thread (domains/runtime.zig).
const RuntimeDevtoolsHandlers = struct {
    pub const Runtime = @import("domains/runtime.zig").DevtoolsThread;
};

/// What is answered here on the session of a page that has a process of its own, because the
/// network and the folder for downloads are this process's (domains/security.zig, network.zig,
/// downloads.zig).
const SharedDevtoolsHandlers = struct {
    pub const Security = @import("domains/security.zig").DevtoolsThread;
    pub const Network = network_domain.DevtoolsThread;
    pub const Page = downloads_domain.DevtoolsThread;

    fn has(method: []const u8) bool {
        return std.mem.eql(u8, method, protocol.Security.setIgnoreCertificateErrors.method) or
            std.mem.eql(u8, method, protocol.Network.clearBrowserCache.method) or
            std.mem.eql(u8, method, protocol.Page.setDownloadBehavior.method);
    }
};

/// How long a context's uninstall waits on a page's script before stopping
/// it (browser_side.uninstallAndWaitAborting): a Browser the context owns
/// ends with it, so at once; one it does not (the console's own, which runs
/// on after the server's stop) only once its script has held the thread a
/// second (GH #130).
fn stopAbortAfterMs(server: *const Server, context: *const targets.Context) u32 {
    return if (context.owned) 0 else server.options.stop_wait_ms;
}
const worker_fetch_observer = @import("worker_fetch_observer.zig");

const log = std.log.scoped(.devtools);

fn futexIo() std.Io {
    return std.Io.Threaded.global_single_threaded.io();
}

/// What the embedder starts a server with. Slices are BORROWED for the
/// server's life.
pub const Options = struct {
    /// --remote-debugging-port: 0 for any free port; null for none.
    port: ?u16 = null,
    /// --remote-debugging-pipe: the inherited descriptors (Chrome's 3 and 4).
    pipe: ?Pipe = null,
    /// --remote-allow-origins: origins whose WebSocket upgrades are served
    /// ("*" for any).
    allowed_origins: []const []const u8 = &.{},
    /// --user-data-dir: where DevToolsActivePort is written (null: nowhere).
    user_data_dir: ?[]const u8 = null,
    /// Browser.getVersion's product and /json/version's Browser: `product`.
    product: []const u8 = product,
    /// Browser.getVersion's and /json/version's user agent: Crane's own.
    user_agent: []const u8 = "",
    /// Browser.getVersion's jsVersion and /json/version's V8-Version; empty:
    /// the engine's own (engine.engineVersion - V8's v8::V8::GetVersion, as
    /// Chrome reports V8_VERSION_STRING), or "" from an engine that names
    /// none.
    js_version: []const u8 = "",
    /// Browser.getVersion's revision: `revision`.
    revision: []const u8 = revision,
    /// The default browser context: the embedder's Browser (BORROWED; the
    /// embedder stops it after the server). Null only with `page_processes`.
    default_host: ?*host_bridge.BrowserHost = null,
    /// Every renderer is a process of its own (GitHub #691), started as this says:
    /// what ends one ends its tabs alone. The browser's process then runs no page. With it
    /// `default_profile` is needed: what the pages of a context share is its Profile's.
    page_processes: ?ipc.Only(remote_renderer.Program) = null,
    /// With `page_processes`: the first tab, which stands before a client can come, unless
    /// `context_config` wants none (Chrome's --no-startup-window). Without them the
    /// embedder's Browser has it. Its size is each tab's that a client makes, in both forms.
    first_window: Window = .{},
    /// With `page_processes`: who writes what the default context's pages log. Without them the
    /// embedder hears its own Browser.
    log: ?Log = null,
    /// What Target.createBrowserContext's Browsers are made with.
    context_config: host_bridge.BrowserConfig = .{},
    /// The default context's Profile, the one `default_host` was made with
    /// (BORROWED): the other renderers of the default context share it. Null
    /// keeps the default context on its one Browser.
    default_profile: ?*host_bridge.Profile = null,
    /// --renderer-process-limit (Chrome's switch, content_switches.cc
    /// kRendererProcessLimit): how many renderers - Browsers on threads of
    /// their own sharing their context's Profile - a context's tabs may run
    /// on. Null: this machine's `RendererPool.defaultCap` (lane conc1 B6b),
    /// so a Target.createBrowserContext context gets a Profile of its own;
    /// 1 keeps every context on one Browser. With `page_processes`: how many processes all
    /// contexts' pages may have (each context one at least), else `RendererPool.processLimitOf`'s.
    renderer_limit: ?u32 = null,
    /// Browser.close, or the pipe's end: the embedder ends (the console
    /// exits, WebDriver ends its session). Called on the devtools thread.
    on_close: ?Callback = null,
    /// How many bytes that a client did not ask for may wait for it (outbound.zig):
    /// as many as Chrome keeps for a connection.
    unread_limit: usize = 256 * 1024 * 1024,
    /// How long a tab that closes has for it: until its script is asked to stop, and then until its
    /// process is ended. Chrome waits as long for a page's unload listeners
    /// (content/browser/web_contents/web_contents_impl.cc kUnloadTimeout), and as long where a whole
    /// context is disposed of (160: answered after 0.51 s, with a page that loops).
    close_wait_ms: i64 = 500,
    /// How long a page that runs a script keeps its tab from another site that a client sends it to, ms, where the page is alone in its process: then the
    /// tab goes on in a process of its own, and the page to its end where nobody sees it (`Server.leaveUnseen`; GitHub #2559). As long as with Chrome 160, whose
    /// next page was there after 0.5 s with the old one's script under way. Firefox 162 and Safari 27.3 wait for the script, however long it takes.
    leave_ms: i64 = 500,
    /// And how long in every other case: to a page of its own site, for a reload, a step in the history, a frame of it, and where other tabs run on the
    /// page's thread. Then it is left in the same way where it is alone, and its script is stopped where it is not. None of the three browsers stops a script for
    /// a navigation or has an end for this: they wait for as long as the script takes, and a tab whose script never ends is nobody's any more.
    /// (A client that does not want to wait says Runtime.terminateExecution first.)
    busy_ms: i64 = 8_000,
    /// How long a page that was left so goes on at most. Then it ends as a page that somebody closes, whose script is stopped.
    unseen_ms: i64 = 30_000,
    /// How long a script of the embedder's own Browser may keep the server from its end (`stop`): then it is stopped. That Browser goes on without the server.
    stop_wait_ms: u32 = 1000,

    pub const Pipe = struct {
        read_fd: i32 = 3,
        write_fd: i32 = 4,
    };

    pub const Log = struct {
        context: *anyopaque,
        /// `text`, whole lines, BORROWED, of the page in the `tab`th tab of those that are open (from
        /// 1); null: there is only the one. On the devtools thread.
        write: *const fn (context: *anyopaque, tab: ?usize, text: []const u8) void,
    };

    pub const Window = struct {
        url: []const u8 = "about:blank",
        size: ?@import("browser").viewport.ViewportSize = null,
    };
};

pub const Callback = struct {
    context: ?*anyopaque,
    run: *const fn (?*anyopaque) void,
};

/// Browser.getVersion's product: "Crane/" and build.zig.zon's version
/// whole, as Chrome's product carries its full version. Decision D4 (the
/// user, 2026-11-21) named Crane's product; the 0.1 release made its
/// version whole ([ruling rel01-2] R1, 2026-12-15).
pub const product = "Crane/" ++ build_options.crane_version;

/// Browser.getVersion's revision: "@" and the commit the build names
/// (-Dcrane-git-sha, the full SHA the release tool passes), as Chrome's
/// names its Chromium commit ("@<sha>"); "" when the build names none.
pub const revision = revisionOf(build_options.crane_git_sha);

/// "@<commit>" for a hex commit, "" for anything else ("unknown", the
/// option's default).
pub fn revisionOf(comptime commit: []const u8) []const u8 {
    if (commit.len < 7) return "";
    for (commit) |c| if (!std.ascii.isHex(c)) return "";
    return "@" ++ commit;
}

/// How long the acceptor waits after a failed accept (out of descriptors)
/// before it tries again.
const accept_retry_ms: u32 = 200;

/// How long the server's stop waits for its clients to take what is still on its
/// way to them, a Browser.close's answer mostly. A client that does not read
/// takes nothing, however long one waits (GitHub #1872: Browser.close and
/// SIGTERM waited for ever). Chrome 160 waits for none: with 20 MB on their way
/// it was gone after 0.1 s.
const stop_linger_ms: i64 = 1000;

/// The Chromium revision of the pinned protocol's Chrome (Chrome for
/// Testing 157.0.8103.78, tag commit; specs/devtools-protocol/PIN.md): the
/// DevTools front end /json/list's devtoolsFrontendUrl names
/// (kRemoteUrlPattern's "@<revision>").
pub const frontend_revision = "4b3d0dabb8250b6f152d2d85d79e7706e309d087";

pub const Server = struct {
    /// Thread-safe.
    allocator: Allocator,
    options: Options,
    /// What the files of sites take in memory at most, in all browser contexts together (GitHub #273).
    file_memory: @import("storage").files.Bound,
    /// The devtools thread's inbox.
    inbox: *runtime.TaskSink,
    /// The browser target's id: /devtools/browser/<id>.
    browser_id: ids.Token,
    port: u16 = 0,
    listener: ?platform.DevtoolsListener = null,
    /// Ends the acceptor's wait: `stopThreads` wakes it.
    accept_wake: ?platform.DevtoolsWake = null,
    acceptor: ?platform.Thread = null,
    devtools_thread: ?platform.Thread = null,
    stopping: std.atomic.Value(bool) = .init(false),
    /// The pages of every Browser the server made end before anything waits
    /// on them (`endPages`): a shutdown. Any thread sets it; the devtools
    /// thread reads it wherever it is about to wait on a renderer of its own.
    ending_pages: std.atomic.Value(bool) = .init(false),
    /// The process ends behind the server (`endsWithProcess`).
    leaves: std.atomic.Value(bool) = .init(false),
    /// How many waits for a connection the acceptor began (its test's
    /// measure: an idle server begins one).
    accept_waits: std.atomic.Value(u32) = .init(0),
    /// 1 once Browser.close or the pipe's end asked the embedder to end:
    /// the futex word `waitUntilClosed` waits on.
    closed: std.atomic.Value(u32) = .init(0),
    /// Connection threads still running; `stop` waits for 0.
    live_threads: std.atomic.Value(u32) = .init(0),
    /// 1 once the devtools thread has finished its last task.
    devtools_done: std.atomic.Value(u32) = .init(0),
    token_high: u64,
    /// The browser sessions' Fetch.enable, the server's one interception job
    /// counter, its token source, which a worker's thread also makes its
    /// target id from (fetch_interception.BrowserFetch; lane cdp2 F3c2c), and
    /// the icons whose lack its clients know of. A reference; each context's
    /// WorkerDoor holds one too.
    browser_fetch: *fetch_interception.BrowserFetch,

    // The devtools thread's own state.
    connections: std.ArrayList(*Connection) = .empty,
    /// Those that the stop took off `connections`, whose writers may be at work
    /// still (`stopThreads`): a reference each.
    lingering: std.ArrayList(*Connection) = .empty,
    contexts: std.ArrayList(*targets.Context) = .empty,
    target_list: std.ArrayList(*targets.Target) = .empty,
    sessions: std.ArrayList(*targets.Session) = .empty,
    next_connection_id: u32 = 1,
    next_window_id: i64 = 1,
    /// How often a tab came to the front (targets.Strip).
    fronts: u64 = 0,
    default_context: ?*targets.Context = null,
    /// Tabs reserved for a Target.createTarget whose target was closed before
    /// the tab was made (GH #130): when made, the tab is closed and never
    /// reported (`addTab`, browser_target CreatedTab).
    cancelled_tabs: std.ArrayList(CancelledTab) = .empty,
    /// The downloads of every context's pages (domains/downloads.zig).
    downloads: downloads_domain.State = .{},
    /// What a client records (tracing.zig). The devtools thread's.
    tracing: tracing.State = .{},
    /// The screens beside the platform's own.
    screens: screens_domain.Screens = .{},
    /// What was asked of pages whose threads may not come to it (`PageWatch`).
    page_watches: std.ArrayList(PageWatch) = .empty,
    /// How many commands the pages were given (outbound.zig `SessionLink.Text.place`).
    commands_given: u64 = 0,
    /// The pages that `stopHungScripts` looked after last. References.
    stopped: std.ArrayList(*NavigateMarker) = .empty,
    /// Aborts asked for a tab, renewed while undecided (`watchAbort`).
    abort_watches: std.ArrayList(AbortWatch) = .empty,
    /// The permissions of features that Crane does not have which a client has
    /// granted, and which a line of the log has named (domains/permissions.zig
    /// `sayUnused`).
    unused_permissions_told: std.EnumSet(protocol.Browser.PermissionType) = .empty,
    /// What ends once its pages have closed (`sayFarewell`).
    farewells: std.ArrayList(Farewell) = .empty,
    /// The answers to Target.disposeBrowserContext that wait for the end.
    disposals: std.ArrayList(Disposal) = .empty,
    /// Security.setIgnoreCertificateErrors' last value on the browser
    /// target, which every renderer started later takes too.
    insecure_certs: ?bool = null,
    /// The renderer whose Browser ends now (disposeContext of a context the
    /// server made): its targets' own connections hear that it went
    /// (endTargetConnection). Devtools thread.
    ending_renderer: ?*targets.Context = null,
    /// The session whose Target or Browser command the devtools thread is
    /// dispatching now (handleMessage). A detach that ends it during its own
    /// command - Target.closeTarget of its own tab not made yet, Target.
    /// detachFromTarget of itself, Target.disposeBrowserContext of its own
    /// context - frees it after the command's answer, and its connection
    /// ends after that answer too (endTargetConnection): the dispatcher
    /// reads the session once its handler returns, and Chrome answers the
    /// command before Inspector.detached (tmp/probes/cdp417/
    /// result-chrome-1.txt B). Devtools thread.
    running: ?*targets.Session = null,
    /// `running` was detached during its command: destroyed after it.
    running_detached: bool = false,
    /// `running`'s connection ends after its command (endTargetConnection);
    /// true when its renderer went too.
    running_ends_connection: ?bool = null,
    /// `running`'s halves on its Browser's and worker's threads, let go after
    /// its command (releaseSession): each ends the session's link - a never
    /// attached page half at once (PageSession.discard), an attached one on
    /// its thread (DetachTask) - and the command's answer goes out on that
    /// link.
    running_halves: RunningHalves = .{},

    /// The in-process links (`openLocal`) not yet closed, by their
    /// connection's id, under `local_links_lock` (any thread opens and
    /// closes one). A link reads the server when it sends or closes, so the
    /// server must outlive every one: `stop` refuses to free it under an
    /// open link, naming it (GitHub #202) - the MCP server stops first.
    local_links: std.ArrayList(u32) = .empty,
    local_links_lock: std.Io.Mutex = .init,

    /// The pages' processes, each with the reference of who joins its channel's
    /// thread (`joinRenderer`). Devtools thread, and `start` and `stop` around it.
    renderers: std.ArrayList(*RemoteRenderer) = .empty,
    /// What the pages and workers in them measure their times from (`settingsOf`). As `renderers`.
    unix_epoch: ?i64 = null,
    /// The process that waits for the next renderer (Program.keeps_one_ready). As
    /// `renderers`.
    ready: ?ipc.Only(remote_renderer.Started) = null,
    /// When it has waited for long enough (platform.monotonicMillis), if ever: `Program.ready_stays_ms`.
    ready_until_ms: ?i64 = null,
    /// How many of them waited for so long that they were let go (`readyRested`).
    ready_rests: u64 = 0,
    /// With a process for each page: who looks whether they rest (`hasLetGo`). Settled by `start`, before there is a thread of a client's: those
    /// read this, and nothing of `options` that anybody writes while the server runs.
    pages_rest: ?ipc.Channel.AfterRead = null,
    /// The thread that starts it.
    starter: ?platform.Thread = null,
    /// How many that were to be copied gave no copy, one after another. After `most_barren` of them none is
    /// to be: a container's rules may let no process be copied.
    barren_copiers: u8 = if (remote_renderer.has_copies) 0 else most_barren,
    /// How many page's processes were made: no two have the same ids (`messages.firstIdOf`).
    processes_made: u64 = 0,

    /// Start the server: its listener and/or pipe, the devtools thread, and
    /// the default browser context's record on its Browser. OWNED by the
    /// caller until `stop`.
    pub fn start(allocator: Allocator, options: Options) !*Server {
        // One that the program has started ends with whatever fails before it has its place.
        var started: ?ipc.Only(platform.PageProcess) = if (options.page_processes) |program| program.started else null;
        errdefer if (started) |process| remote_renderer.Program.endProcess(process);
        var random_bytes: [16]u8 = undefined;
        platform.fillRandom(&random_bytes);
        const self = try allocator.create(Server);
        errdefer allocator.destroy(self);
        const token_high = std.mem.readInt(u64, random_bytes[0..8], .big);
        const browser_fetch = try fetch_interception.BrowserFetch.create(allocator, token_high);
        errdefer browser_fetch.release();
        self.* = .{
            .allocator = allocator,
            .options = options,
            .file_memory = .init(options.context_config.file_memory_limit),
            .inbox = try runtime.TaskSink.create(allocator),
            .browser_id = ids.Token.of(std.mem.readInt(u64, random_bytes[0..8], .little), std.mem.readInt(u64, random_bytes[8..16], .little)),
            .token_high = token_high,
            .browser_fetch = browser_fetch,
        };
        errdefer self.inbox.release();
        // Browser.getVersion's user agent: the Browser's, Crane's default
        // when the embedder gave none.
        if (self.options.user_agent.len == 0) self.options.user_agent = @import("fetch").internal.user_agent.default_user_agent;
        // The JavaScript engine's version, as the engine reports it.
        if (self.options.js_version.len == 0) self.options.js_version = @import("engine").engineVersion() catch "";

        // (An update may put another file in its place at any time.)
        if (options.page_processes) |given| {
            var program = given;
            if (program.path == null) program.own = platform.holdOwnProgram();
            self.options.page_processes = program;
            self.pages_rest = options.default_profile.?.pageWatch();
        }
        // What a failure below leaves of pages' processes and of what stands for them.
        // (An embedder's own Browser keeps the listener that it is given here.)
        errdefer if (options.page_processes != null) {
            for (self.target_list.items) |t| self.freeTarget(t);
            self.target_list.deinit(allocator);
            for (self.contexts.items) |c| self.freeContext(c);
            self.contexts.deinit(allocator);
            self.joinRenderers();
        };
        if (started) |process| {
            started = null;
            try self.prepareOne(process);
        } else if (comptime remote_renderer.has_copies) {
            // The first page is a copy as the later ones are, whoever starts the server. (Where there is no process to copy, the page's own is
            // started, or its record hears why not.)
            if (options.page_processes) |_| if (self.options.page_processes.?.keeps_one_ready) self.prepareOne(self.options.page_processes.?.startFirst()) catch |err| log.warn("devtools: no page's process waits ready: {t}", .{err});
        }
        // The default context: the embedder's Browser, installed before a
        // connection can come, with its tabs announced
        // (browser_side.installAndWait).
        const default_context = if (options.page_processes) |_| remote: {
            var config = options.context_config;
            config.profile = options.default_profile;
            break :remote try self.addRemoteContext(null, config);
        } else try self.addContextWith(options.default_host.?, false, .wait, null);
        self.default_context = default_context;
        // Its renderers share the Profile the embedder made its Browser with;
        // with none, it keeps that one Browser (lane conc1 B2).
        if (options.default_profile) |profile| {
            default_context.profile = profile;
            default_context.limit = self.rendererLimit();
            // The workers its Profile hosts are this context's targets (lane
            // conc1 B6a-1, [ruling conc1-47]): its door on the Profile's
            // scope (WorkerDoor.installOnProfile).
            default_context.door.installOnProfile(profile.scope) catch |err| log.warn("devtools: the default context's Profile's workers are no targets: {t}", .{err});
        } else if (if (options.default_host) |host| host.config.profile else null) |profile| {
            // Its Browser's own: the context keeps the one Browser, and another
            // is made with it where that one crashes.
            profile.retain();
            default_context.profile = profile;
            default_context.profile_owned = true;
            default_context.door.installOnProfile(profile.scope) catch |err| log.warn("devtools: the default context's Profile's workers are no targets: {t}", .{err});
        }

        if (options.page_processes != null and options.context_config.first_page) try self.openFirstTab(default_context, options.first_window);
        if (options.page_processes) |program| if (program.keeps_one_ready) try options.default_profile.?.hearPressure(self.pressureHearer());
        errdefer self.unhearPressure();

        if (options.port) |port| {
            const listener = try platform.devtoolsListen(port);
            self.listener = listener;
            self.port = listener.port;
        }
        errdefer if (self.listener) |l| platform.devtoolsCloseListener(l);
        if (self.listener != null) self.accept_wake = try platform.devtoolsWakeNew();
        errdefer if (self.accept_wake) |w| platform.devtoolsWakeClose(w);

        self.devtools_thread = try platform.spawnThread(.{ .name = .from("devtools") }, devtoolsMain, self);
        if (self.listener != null) {
            self.acceptor = platform.spawnThread(.{ .name = .from("devtools-accept") }, acceptorMain, self) catch |err| {
                self.stopThreads();
                return err;
            };
        }
        if (options.pipe) |pipe| {
            const fds = platform.devtoolsOpenInheritedPipe(pipe.read_fd, pipe.write_fd) catch |err| {
                self.stopThreads();
                return err;
            };
            self.openConnection(.{ .pipe = fds }) catch |err| {
                self.stopThreads();
                return err;
            };
        }
        if (options.user_data_dir) |dir| self.writeActivePort(dir);
        return self;
    }

    fn pressureHearer(self: *Server) host_bridge.Profile.PressureHearer {
        const Heard = struct {
            /// The process that waits ready is what nobody misses: the next tab starts its own. All
            /// three browsers let theirs go (Chrome's SpareRenderProcessHostManager, Firefox's
            /// PreallocatedProcessManager, WebKit's WebProcessPool).
            fn call(context: *anyopaque, level: platform.MemoryPressureLevel) void {
                const server: *Server = @ptrCast(@alignCast(context));
                if (level != .normal) _ = server.postTask(struct {
                    pub fn run(_: *const @This(), s: *Server) void {
                        s.endReadyProcess();
                    }
                }, .{});
            }
        };
        return .{ .context = self, .call = Heard.call };
    }

    /// A thread of a client's - who writes its answers, or serves its calls over MCP - has freed what it had of a page's messages. With
    /// a process for each page it may be the last: the page rests, the Profile's thread has asked for the free memory to go back, and
    /// this was still there. So it counts as work of the page's (GitHub #2273).
    pub fn hasLetGo(self: *Server) void {
        if (self.pages_rest) |watch| watch.call(watch.context);
    }

    fn unhearPressure(self: *Server) void {
        if (self.options.page_processes == null) return;
        if (self.options.default_profile) |profile| profile.unhearPressure(self.pressureHearer());
    }

    /// The first tab, in a page's process, as Target.createTarget makes one: its targets
    /// stand from now on, whenever the process gets to it.
    fn openFirstTab(self: *Server, context: *targets.Context, window: Options.Window) !void {
        const tab = host_bridge.reserveTabId();
        try browser_target.makeTab(self, context, window.url, false, false, tab, browser_target.newWindow(self, context), null);
        self.addTab(context, tab, null, false, true, false, .{});
    }

    /// `ws://127.0.0.1:<port>/devtools/browser/<id>`, into `buffer`.
    pub fn browserUrl(self: *const Server, buffer: []u8) []const u8 {
        return std.fmt.bufPrint(buffer, "ws://127.0.0.1:{d}/devtools/browser/{s}", .{ self.port, self.browser_id.slice() }) catch "";
    }

    /// Block until Browser.close, the pipe's end, or `stop`.
    pub fn waitUntilClosed(self: *Server) void {
        while (self.closed.load(.acquire) == 0) {
            futexIo().futexWaitTimeout(u32, &self.closed.raw, 0, .none) catch {};
        }
    }

    /// Whether the server was asked to close (Browser.close, the pipe's end).
    pub fn isClosed(self: *const Server) bool {
        return self.closed.load(.acquire) != 0;
    }

    /// Stop: every connection closes, every session detaches, the Browsers
    /// Target.createBrowserContext made stop; the default Browser keeps
    /// running (it is the embedder's). Frees the server.
    pub fn stop(self: *Server) void {
        // An in-process link still open would read the server after it is
        // freed: its LocalLink.send and .close reach `connection.server`.
        // The embedder's order - the MCP server's link closed first, then the
        // DevTools server stopped (tools/crane.zig, the MCP test harnesses) -
        // is the contract, and breaking it fails here, naming the link,
        // instead of as a use-after-free later (GitHub #202).
        self.refuseStopWithOpenLink();
        // The Browsers the server made end with it, their pages first, as
        // Chrome's renderers are terminated with their browser contexts
        // (`endPages`): StopTask kills each before it waits on it.
        self.ending_pages.store(true, .release);
        self.stopThreads();
        // No worker posts to the inbox from here on - it is released next,
        // and a worker of a Browser the server does not own runs on
        // (ruling cdpworker1-3). StopTask closed them already, unless it
        // never ran.
        for (self.contexts.items) |c| {
            c.door.close();
            self.leaveProfile(c);
        }
        self.inbox.close();
        // Nor does a page's process.
        self.unhearPressure();
        self.joinRenderers();
        self.inbox.release();
        if (self.listener) |l| platform.devtoolsCloseListener(l);
        if (self.accept_wake) |w| platform.devtoolsWakeClose(w);
        for (self.target_list.items) |t| self.freeTarget(t);
        self.target_list.deinit(self.allocator);
        for (self.sessions.items) |s| self.freeSession(s);
        self.sessions.deinit(self.allocator);
        for (self.contexts.items) |c| self.freeContext(c);
        self.contexts.deinit(self.allocator);
        self.cancelled_tabs.deinit(self.allocator);
        self.downloads.deinit(self.allocator);
        self.tracing.deinit(self.allocator);
        self.screens.deinit(self.allocator);
        for (self.page_watches.items) |w| w.release();
        self.page_watches.deinit(self.allocator);
        _ = self.letGoOfStopped();
        self.stopped.deinit(self.allocator);
        self.abort_watches.deinit(self.allocator);
        for (self.farewells.items) |f| if (f.asked) |asked| asked.reply.drop();
        self.farewells.deinit(self.allocator);
        for (self.disposals.items) |d| d.reply.drop();
        self.disposals.deinit(self.allocator);
        self.connections.deinit(self.allocator);
        // Empty (`refuseStopWithOpenLink`): an openLocal racing the stop was
        // refused by the closed inbox and took itself off.
        self.local_links.deinit(self.allocator);
        // Every browser session ended above (`freeSession`), and every door
        // let go of nothing it still needs: the doors that outlive the server
        // (a worker that runs on) hold their own reference.
        const browser_fetch = self.browser_fetch;
        self.allocator.destroy(self);
        browser_fetch.release();
    }

    /// Any thread: end the pages of every Browser the server made - each
    /// renderer of every context, Target.createBrowserContext's and the
    /// pool's (BrowserHost.endPages: its agent killed, its Browser ended
    /// without a word, every command to it dropped) - as a browser
    /// terminates its renderers at shutdown, never waiting for a page's
    /// script (GH #161). The embedder's own Browser (the default context's
    /// first renderer) is the embedder's to end. Returns at once: the
    /// devtools thread kills them (`EndPagesTask`), and from now on kills a
    /// renderer before it waits on it - a disposal's uninstall, the stop's.
    /// For a shutdown, before the MCP and DevTools servers stop.
    pub fn endPages(self: *Server) void {
        self.ending_pages.store(true, .release);
        _ = self.postTask(EndPagesTask, .{});
    }

    /// Any thread, right before `endPages`: the process ends behind this
    /// server's `stop`, so every Browser it made is left as it stands
    /// (BrowserHost.endsWithProcess), and what their Profiles keep is written.
    /// For a program's own end (tools/crane.zig, GitHub #1106).
    pub fn endsWithProcess(self: *Server) void {
        self.leaves.store(true, .release);
    }

    /// Any thread: each page whose script holds its thread now, and still does a second later,
    /// has it stopped (`watchScript`). A page that stands in the same
    /// script when this is called again, seconds later, is in one that nothing stops (GitHub #1613): the
    /// program is asked to end, as by Browser.close.
    pub fn stopHungScripts(self: *Server) void {
        _ = self.postTask(HungScriptsTask, .{});
    }

    const HungScriptsTask = struct {
        fn run(_: *HungScriptsTask, server: *Server) void {
            if (server.letGoOfStopped()) return server.requestClose();
            for (server.target_list.items) |target| {
                if (target.type != .page or target.pending != null or target.crashed or target.context.disposed) continue;
                // A page's process is ended where its script is not.
                const marker = server.watchScript(target, .nowhere) orelse continue;
                if (target.context.side.remote != null) {
                    marker.release();
                    continue;
                }
                server.stopped.append(server.allocator, marker) catch marker.release();
            }
        }
    };

    /// Whether one of the pages that `stopHungScripts` looked after last has not come out of its script.
    fn letGoOfStopped(self: *Server) bool {
        defer self.stopped.clearRetainingCapacity();
        var stands = false;
        for (self.stopped.items) |marker| {
            if (marker.passed.heard() == null) stands = true;
            marker.release();
        }
        return stands;
    }

    /// The end of the pages of `context`, a Browser that the server made.
    fn endPagesOf(self: *Server, context: *targets.Context) void {
        if (context.side.remote) |remote| return remote.leave();
        if (self.leaves.load(.acquire)) context.host.endsWithProcess();
        context.host.endPages();
    }

    /// The devtools thread: `endPages`'s kills, of every renderer the server
    /// made that is not disposed yet.
    fn endOwnedPages(self: *Server) void {
        for (self.contexts.items) |c| {
            if (c.owned and !c.disposed) self.endPagesOf(c);
        }
    }

    /// The devtools thread, about to wait on `context`'s Browser: during a
    /// shutdown (`ending_pages`), a renderer the server made is killed first,
    /// so that the wait never waits on its page.
    fn endPagesIfEnding(self: *Server, context: *targets.Context) void {
        if (context.owned and self.ending_pages.load(.acquire)) self.endPagesOf(context);
    }

    /// `stop`'s first check: no in-process link may be open.
    fn refuseStopWithOpenLink(self: *Server) void {
        std.Io.Threaded.mutexLockUncancelable(&self.local_links_lock);
        const open = self.local_links.items.len;
        const first = if (open > 0) self.local_links.items[0] else 0;
        std.Io.Threaded.mutexUnlock(&self.local_links_lock);
        if (open == 0) return;
        log.err("devtools: Server.stop with {d} in-process link(s) still open, the first on connection {d}: close the link (stop the MCP server) before the DevTools server", .{ open, first });
        invariant.fail(@src(), "devtools Server.stop with an in-process LocalLink (the MCP server's) still open: the link reads the server when it sends or closes, so the MCP server stops first");
    }

    fn stopThreads(self: *Server) void {
        self.stopping.store(true, .release);
        if (self.devtools_thread) |thread| {
            // The devtools thread's last task closes every connection and
            // uninstalls from every Browser.
            if (!self.postTask(StopTask, .{})) self.devtools_done.store(1, .release);
            platform.joinThread(thread);
            self.devtools_thread = null;
        }
        if (self.acceptor) |thread| {
            // Its wait has no timeout: the wake ends it.
            platform.devtoolsWake(self.accept_wake.?);
            platform.joinThread(thread);
            self.acceptor = null;
        }
        // No task runs any more: what is still queued is dropped now, before
        // the wait below - a connection the acceptor opened after StopTask
        // (its AddConnection, never run) is closed by its drop, so its
        // reader and writer end; every task's reference is let go. Later
        // posts are dropped as they come (TaskSink.post).
        self.inbox.close();
        // Readers and writers end once their connections are shut down: a
        // writer does it itself when it has written all, and what is not
        // written by then never will be.
        const cut_at = platform.monotonicMillis() + stop_linger_ms;
        var cut = false;
        while (true) {
            const live = self.live_threads.load(.acquire);
            if (live == 0) break;
            if (!cut and platform.monotonicMillis() >= cut_at) {
                cut = true;
                for (self.lingering.items) |connection| connection.shutdown();
            }
            futexIo().futexWaitTimeout(u32, &self.live_threads.raw, live, .{ .duration = .{ .raw = .fromMilliseconds(50), .clock = .awake } }) catch {};
        }
        for (self.lingering.items) |connection| connection.release();
        self.lingering.clearAndFree(self.allocator);
        self.closed.store(1, .release);
        futexIo().futexWake(u32, &self.closed.raw, std.math.maxInt(u32));
    }

    /// Ask the embedder to end (Browser.close, the pipe's EOF).
    pub fn requestClose(self: *Server) void {
        if (self.options.on_close) |cb| cb.run(cb.context);
        self.closed.store(1, .release);
        futexIo().futexWake(u32, &self.closed.raw, std.math.maxInt(u32));
    }

    pub fn freshToken(self: *Server) ids.Token {
        return self.browser_fetch.freshToken();
    }

    /// Every context's door, in a slice of `allocator` (the devtools thread):
    /// where a browser session's held worker requests are (F3c2c). One that was
    /// disposed of holds none.
    pub fn contextDoors(self: *Server, allocator: Allocator) Allocator.Error![]const *worker_relay.WorkerDoor {
        var doors: std.ArrayList(*worker_relay.WorkerDoor) = .empty;
        for (self.contexts.items) |c| if (!c.disposed) try doors.append(allocator, c.door);
        return doors.items;
    }

    /// Every context's BrowserSide, in a slice of `allocator` (the devtools
    /// thread, whose contexts hold them): where a browser session's held page
    /// requests are (F3c2d). One that was disposed of lets go of its own, and
    /// its Browser may be gone (`Ending`).
    pub fn contextSides(self: *Server, allocator: Allocator) Allocator.Error![]const *BrowserSide {
        var sides: std.ArrayList(*BrowserSide) = .empty;
        for (self.contexts.items) |c| if (!c.disposed) try sides.append(allocator, c.side);
        return sides.items;
    }

    /// Chrome's DevToolsActivePort file: the port, then the browser
    /// target's path (chrome/browser/devtools/remote_debugging_server.cc
    /// WriteDevToolsActivePortFile); chromedriver and Puppeteer read it.
    fn writeActivePort(self: *Server, dir: []const u8) void {
        var path_buffer: [4096]u8 = undefined;
        const path = std.fmt.bufPrint(&path_buffer, "{s}/DevToolsActivePort", .{dir}) catch return;
        var text_buffer: [128]u8 = undefined;
        const text = std.fmt.bufPrint(&text_buffer, "{d}\n/devtools/browser/{s}", .{ self.port, self.browser_id.slice() }) catch return;
        platform.makeDirectoryPath(.from(dir)) catch {};
        platform.writeFileAtomic(.from(path), .from(text)) catch |err| log.warn("devtools: could not write {s}: {t}", .{ path, err });
    }

    // ------------------------------------------------------------------
    // The devtools thread's inbox
    // ------------------------------------------------------------------

    /// Post `value` (a struct with `fn run(*@This(), *Server) void` and an
    /// optional `fn drop(*@This(), Allocator) void`) to the devtools thread.
    /// Any thread. False when the server has stopped (the value is dropped).
    /// Run `value.run(server)` on the devtools thread. A task the inbox
    /// does not run - posted after it closed, still queued at its close, or
    /// refused for want of memory - is dropped instead: `value.drop`, which
    /// must be `pub` (Zig's @hasDecl does not see a private declaration: a
    /// private `drop` was never called, and every dropped task leaked what
    /// it held - a ClosedTask its Connection, with the Connection's Outbound,
    /// at every Server.stop that raced a reader's end; lane tpf).
    pub fn postTask(self: *Server, comptime T: type, value: T) bool {
        const Task = struct {
            server: *Server,
            value: T,

            fn run(data: ?*anyopaque) void {
                const task: *@This() = @ptrCast(@alignCast(data.?));
                const server = task.server;
                defer server.allocator.destroy(task);
                task.value.run(server);
            }

            fn drop(data: ?*anyopaque) void {
                const task: *@This() = @ptrCast(@alignCast(data.?));
                const server = task.server;
                if (comptime @hasDecl(T, "drop")) task.value.drop(server.allocator);
                server.allocator.destroy(task);
            }
        };
        const task = self.allocator.create(Task) catch {
            if (comptime @hasDecl(T, "drop")) {
                var v = value;
                v.drop(self.allocator);
            }
            return false;
        };
        task.* = .{ .server = self, .value = value };
        return self.inbox.post(.{ .run = Task.run, .drop = Task.drop, .data = task, .source = .internal });
    }

    fn devtoolsMain(context: ?*anyopaque) callconv(.c) void {
        const self: *Server = @ptrCast(@alignCast(context.?));
        var tasks: std.ArrayList(runtime.CrossThreadTask) = .empty;
        defer tasks.deinit(self.allocator);
        while (self.devtools_done.load(.acquire) == 0) {
            // Until the next post - or a navigation's wait running out.
            self.inbox.waitForWork(self.nextWatchWaitNs());
            tasks.clearRetainingCapacity();
            self.inbox.takeAll(&tasks, self.allocator) catch continue;
            for (tasks.items) |task| task.run(task.data);
            self.checkPageWatches();
            self.checkAbortWatches();
            self.checkFarewells();
            self.checkDisposals(null);
            self.checkReady();
            tracing.tick(self);
        }
    }

    /// How long behind a marker the next one goes, while its tab is on its way to another page
    /// (`watchNavigate`): most pages are there by the first, which finds nothing to look after.
    pub const follow_ms: i64 = host_bridge.follow_ms;

    /// How long a page that shares its process has for a navigation once its script was asked to stop, before the system
    /// ends its process and the tab goes there in another (GitHub #691): as long again. Only
    /// a script that V8 cannot stop comes to that, or one that stands in a call of the system's.
    pub const end_after_ms: i64 = 1000;

    /// Where a navigation takes its tab.
    const Goes = enum {
        /// To a page of another site than the one it shows.
        to_another_site,
        /// To one of the same site, or again to this one; a step in its history, whose page may stand in the back/forward cache beside this one.
        to_its_own,
        /// To another place of the page that it shows, or a frame of it goes somewhere: the page stays, and is not to be left.
        nowhere_else,
        /// Nowhere: the script is to be stopped (`stopHungScripts`).
        nowhere,
    };

    /// Devtools thread: `command`, a navigation of `target`'s tab (`startsNavigation`), is on its way. A marker goes ahead of it to the page's thread. If the
    /// marker has not run there by `Options.leave_ms` - the address is of another site - or `Options.busy_ms`, a script holds the thread. The tab of a page that is
    /// alone in its process goes on in another then, and the page to its end where nobody sees it (`leaveUnseen`). Of any other the running script is stopped, if it
    /// is the tab's (host_bridge.abortTabScript); and where the page has a process, which it shares, and has not come to the marker by `end_after_ms` after that, the
    /// process is ended, and the tab goes on with the navigation in another (`endPage`, `goOnElsewhere`).
    ///
    /// A page whose tasks each return is never busy so long: the
    /// marker and the navigation go between tasks (host_bridge.postSessionMessageUrgent; GH #220), so they wait only for the one that runs now.
    ///
    /// A script may as well begin to stand behind the marker, while the navigation is on its way: its
    /// answer comes to a thread that takes it no more. So a marker follows every `follow_ms` until the
    /// tab stays where it is or has its next page, with `Options.busy_ms` for each (`PageWatch.leaves`). One that
    /// begins to stand before the navigation itself has come there is stopped too (`Departure.abortScript`). The
    /// script that stands by then may be the next page's, or that of a page that stays, and goes on: one of the page that is left is
    /// stopped, and no other.
    fn watchNavigate(self: *Server, target: *targets.Target, command: *const json_rpc.Command) void {
        if (self.watchScript(target, self.whereTo(target, command))) |marker| marker.release();
    }

    /// Its address says so, and not where that may lead: nothing has been asked yet.
    fn whereTo(self: *Server, target: *const targets.Target, command: *const json_rpc.Command) Goes {
        const remote = target.context.side.remote orelse return .to_its_own;
        if (command.params != .object) return .to_its_own;
        if (command.params.object.get("entryId")) |entry| if (entry == .integer and entry.integer >= 0) return if (remote.isOfAnotherDocument(target.tab, @intCast(entry.integer))) .to_its_own else .nowhere_else;
        if (!std.mem.eql(u8, command.method, protocol.Page.navigate.method)) return .to_its_own;
        if (isOfAFrame(target, command)) return .nowhere_else;
        const given = command.params.object.get("url") orelse return .to_its_own;
        // (A script as an address runs in the page that is there.)
        if (given != .string or std.ascii.startsWithIgnoreCase(given.string, "javascript:")) return .nowhere_else;
        if (std.mem.indexOfScalar(u8, given.string, '#') != null) {
            var arena: std.heap.ArenaAllocator = .init(self.allocator);
            defer arena.deinit();
            const url = @import("url");
            const parse = url.parser.basic_url_parser.parse;
            const to = parse(arena.allocator(), given.string, null) catch return .to_its_own;
            const shown = parse(arena.allocator(), target.url, null) catch return .to_its_own;
            if (url.equivalence.equals(arena.allocator(), &to, &shown, true) catch false) return .nowhere_else;
        }
        const wanted = if (std.ascii.startsWithIgnoreCase(given.string, "blob:")) given.string["blob:".len..] else given.string;
        return if (@import("cookiestore").sameSite(self.allocator, target.url, wanted) catch true) .to_its_own else .to_another_site;
    }

    /// Whether `command`, which navigates, takes a frame of `target`'s page somewhere, and not its tab.
    fn isOfAFrame(target: *const targets.Target, command: *const json_rpc.Command) bool {
        if (command.params != .object) return false;
        const frame = command.params.object.get("frameId") orelse return false;
        return frame == .string and !std.mem.eql(u8, frame.string, target.id.slice());
    }

    /// `watchNavigate`, and what goes ahead to the page's thread, for one who asks later whether that has
    /// got there: the caller's reference. Null where nothing is watched.
    fn watchScript(self: *Server, target: *targets.Target, goes: Goes) ?*NavigateMarker {
        var watch: PageWatch = .{ .kind = .navigation, .goes = goes, .context = target.context, .tab = target.tab, .deadline_ms = 0 };
        if (!self.sendMarker(&watch)) return null;
        watch.deadline_ms = platform.monotonicMillis() + switch (goes) {
            .to_another_site => if (target.context.side.remote != null) self.options.leave_ms else self.options.busy_ms,
            .to_its_own, .nowhere_else => self.options.busy_ms,
            .nowhere => end_after_ms,
        };
        const kept = watch.marker.?.retain();
        self.addWatch(watch);
        return kept;
    }

    /// A marker of `watch`'s goes ahead to the page's thread, which has its time to come to it. False:
    /// there is nobody to send it to.
    fn sendMarker(self: *Server, watch: *PageWatch) bool {
        const side = watch.context.side;
        const marker = NavigateMarker.create(self.allocator, watch.tab) catch return false;
        watch.number = 0;
        if (side.remote) |remote| {
            // Its place is taken by a number that crosses.
            marker.release();
            watch.number = remote.mark(watch.tab, &marker.passed) catch {
                marker.release();
                return false;
            };
        } else if (!host_bridge.postSessionMessageUrgent(side.host, marker, NavigateMarker.run, NavigateMarker.drop)) {
            // Dropped (its reference gone): the Browser has ended.
            marker.release();
            return false;
        }
        watch.marker = marker;
        watch.asked = false;
        watch.deadline_ms = platform.monotonicMillis() + if (watch.goes == .nowhere) end_after_ms else self.options.busy_ms;
        return true;
    }

    /// Page.close: answered here, as Chrome's browser process answers it, whatever the page's
    /// thread stands in, which closes the tab when it comes to it. A script that keeps it from
    /// that is stopped, and a process that does not come to it all the same is ended.
    fn closePage(self: *Server, session: *targets.Session, target: *targets.Target, command: i64) void {
        const reply: dispatch.Reply(protocol.Page.close) = .{ .link = session.link.retain(), .id = command };
        reply.ok(.{});
        const marker = NavigateMarker.create(self.allocator, target.tab) catch return;
        const side = target.context.side;
        var watch: PageWatch = .{ .kind = .page_close, .context = target.context, .tab = target.tab, .deadline_ms = platform.monotonicMillis() + self.options.close_wait_ms, .since_ns = platform.monotonicNow().ns, .marker = marker, .left = tellings(target.context) };
        if (side.remote) |remote| {
            marker.release();
            watch.number = remote.newMarker(&marker.passed) catch return marker.release();
            remote.tell(.{ .close_page = .{ .tab = target.tab, .marker = watch.number } }) catch {};
        } else browser_target.CloseTabTask.ask(side, target.tab, .{ .context = marker, .run = NavigateMarker.run, .drop = NavigateMarker.drop });
        self.addWatch(watch);
    }

    /// `tab` was told to close and has been asked to stop the script that it runs (browser_target.closePage), or closes, whoever has closed it,
    /// and its page's `pagehide` comes now. The page has `Options.close_wait_ms` for its `visibilitychange`, `pagehide` and `unload`; then the listener
    /// that runs is stopped, and none begins behind it. A process that has the tab still after what that may take (`tellings`) is ended (GitHub #691,
    /// #1264, #1549, #2191).
    pub fn watchClosing(self: *Server, context: *targets.Context, tab: host_bridge.TabId) void {
        const deadline = platform.monotonicMillis() + self.options.close_wait_ms;
        var watched = false;
        var i: usize = 0;
        while (i < self.page_watches.items.len) {
            const w = &self.page_watches.items[i];
            i += 1;
            if (w.context != context or w.tab != tab or w.ended) continue;
            switch (w.kind) {
                .navigation => {},
                // It has been asked, and may go.
                .page_close => {
                    i -= 1;
                    self.dropWatch(i);
                },
                // (The script of a page that was left has ended by itself.)
                .closing, .unseen => {
                    w.kind = .closing;
                    w.deadline_ms = deadline;
                    w.left = tellings(context);
                    watched = true;
                },
            }
        }
        if (!watched) self.addWatch(.{ .kind = .closing, .context = context, .tab = tab, .deadline_ms = deadline, .since_ns = platform.monotonicNow().ns, .left = tellings(context) });
    }

    /// How often a page of `context` that closes is told that its time is over, every `abort_renew_ms`. A process has gone from its tab after what an abort
    /// may take, or never does (V8 can have taken the check for one out of a loop, GitHub #1613). A thread is told for longer, for nothing else ends it.
    fn tellings(context: *targets.Context) u32 {
        return if (context.side.remote == null) 100 else @divExact(host_bridge.abort_takes_ms, abort_renew_ms);
    }

    /// How long the process of `tab`'s page has once its script was asked to stop, for a navigation: `alone_ms`. Where other tabs would go with
    /// it - as many processes run as may, or a page opened them - its script has besides what an abort may take: one that hangs
    /// in a microtask is stopped later than another. A page without a process of its own takes none with it.
    fn patience(self: *Server, context: *targets.Context, tab: host_bridge.TabId, alone_ms: i64) i64 {
        if (context.side.remote == null) return alone_ms;
        return if (self.isAlone(context, tab)) alone_ms else alone_ms + host_bridge.abort_takes_ms;
    }

    /// Whether `tab` is the only one of the renderer `context`.
    fn isAlone(self: *Server, context: *targets.Context, tab: host_bridge.TabId) bool {
        for (self.target_list.items) |t| if (t.type == .page and t.context == context and t.tab != tab) return false;
        return true;
    }

    fn addWatch(self: *Server, watch: PageWatch) void {
        self.page_watches.append(self.allocator, watch) catch endWatch(watch);
    }

    /// The watch is over: its marker is let go.
    fn dropWatch(self: *Server, at: usize) void {
        endWatch(self.page_watches.orderedRemove(at));
    }

    fn endWatch(watch: PageWatch) void {
        if (watch.number != 0) if (watch.context.side.remote) |remote| remote.forgetMarker(watch.number);
        watch.release();
    }

    /// Stop the script that `tab` of `context` runs now, if it runs one.
    pub fn abortScript(self: *Server, context: *targets.Context, tab: host_bridge.TabId) void {
        self.abortScriptOf(context, tab, null);
    }

    /// `abortScript` while `tab` is on its way from `document` (host_bridge.shownBy; null: in any case).
    fn abortScriptOf(_: *Server, context: *targets.Context, tab: host_bridge.TabId, document: ?u64) void {
        if (context.side.remote) |remote| return remote.tell(.{ .abort_script = .{ .tab = tab, .document = document } }) catch {};
        browser_side.Departure.abortScript(context.side, tab, document);
    }

    /// The time that the page of `watch` has for its end is over, or for the question whether it may go.
    fn abortEnd(self: *Server, watch: *const PageWatch) void {
        const has_ms = self.options.close_wait_ms;
        const side = watch.context.side;
        if (side.remote) |remote| return remote.tell(.{ .abort_end = .{ .tab = watch.tab, .page_has_ms = has_ms, .since_ns = watch.since_ns } }) catch {};
        host_bridge.abortTabEnd(side.host, watch.tab, has_ms, watch.since_ns);
    }

    /// Ask again while that is undecided: whether it may still be.
    fn renewAbort(_: *Server, context: *targets.Context, tab: host_bridge.TabId) bool {
        // The page's process knows; it does nothing with one that is decided.
        if (context.side.remote) |remote| return if (remote.tell(.{ .renew_abort = tab })) true else |_| false;
        return host_bridge.renewTabAbort(context.side.host, tab);
    }

    /// How often an abort the Browser's thread kept undecided - it found a
    /// microtask checkpoint running (BrowserHost.ScriptAbort.Decision.wait)
    /// - is asked again, and how often at most: past the checkpoint bound
    /// (ScriptAbort.microtask_bound_ns), after which a checkpoint still
    /// running is aborted where it stands. A number of times and no end in
    /// time: on a host that holds this thread back they come later, and none
    /// is left out.
    pub const abort_renew_ms: i64 = host_bridge.abort_renew_ms;
    const abort_renewals: u32 = @intCast(@divTrunc(host_bridge.abort_renew_for_ms, host_bridge.abort_renew_ms));

    /// Devtools thread: an abort was just asked for `tab` of `context`
    /// (host_bridge.abortTabScript). Renew it every `abort_renew_ms` while
    /// the Browser's thread keeps it undecided: the interrupt that finds a
    /// checkpoint running waits instead of discarding every tab's queued
    /// jobs ([ruling cdpworker1-27]), and cannot ask for itself again: V8
    /// runs the interrupts queued while it runs them
    /// (Isolate::InvokeApiInterruptCallbacks pops until its queue is
    /// empty), so an interrupt that re-requests itself spins there and the
    /// script never moves on - the renewal has to come from another thread.
    pub fn watchAbort(self: *Server, context: *targets.Context, tab: host_bridge.TabId) void {
        const now = platform.monotonicMillis();
        for (self.abort_watches.items) |*w| {
            if (w.context != context or w.tab != tab) continue;
            w.left = abort_renewals;
            return;
        }
        self.abort_watches.append(self.allocator, .{ .context = context, .tab = tab, .next_ms = now + abort_renew_ms }) catch {};
    }

    fn checkAbortWatches(self: *Server) void {
        const now = platform.monotonicMillis();
        var i: usize = 0;
        while (i < self.abort_watches.items.len) {
            const w = &self.abort_watches.items[i];
            // Its context ended (StopTask: a Browser the server made is
            // stopped and its host freed; GH #199): nothing to renew.
            if (w.context.disposed) {
                _ = self.abort_watches.swapRemove(i);
                continue;
            }
            if (now < w.next_ms) {
                i += 1;
                continue;
            }
            if (w.left == 0 or !self.renewAbort(w.context, w.tab)) {
                _ = self.abort_watches.swapRemove(i);
                continue;
            }
            w.left -= 1;
            w.next_ms = now + abort_renew_ms;
            i += 1;
        }
    }

    /// The wait until the nearest navigation's deadline or abort renewal, or
    /// the end of the process that waits (null: none).
    fn nextWatchWaitNs(self: *Server) ?u64 {
        var nearest: i64 = self.ready_until_ms orelse std.math.maxInt(i64);
        if (tracing.nextMs(self)) |at| nearest = @min(nearest, at);
        for (self.farewells.items) |f| nearest = @min(nearest, f.deadline_ms);
        for (self.disposals.items) |d| nearest = @min(nearest, d.deadline_ms);
        for (self.page_watches.items) |w| if (!w.ended) {
            nearest = @min(nearest, w.deadline_ms);
        };
        for (self.abort_watches.items) |w| nearest = @min(nearest, w.next_ms);
        if (nearest == std.math.maxInt(i64)) return null;
        const left = nearest - platform.monotonicMillis();
        return if (left <= 0) 0 else @as(u64, @intCast(left)) * std.time.ns_per_ms;
    }

    fn checkPageWatches(self: *Server) void {
        const now = platform.monotonicMillis();
        var i: usize = 0;
        while (i < self.page_watches.items.len) {
            const w = &self.page_watches.items[i];
            // Its process was ended for it: the rest is for when that is heard (`rendererCrashed`).
            if (w.ended) {
                i += 1;
                continue;
            }
            // The page's thread has come to it, or its context ended: nothing to watch. A guard - no
            // known path reaches a disposed context's watch here (its marker,
            // a session message, runs before any uninstall Wait, and dispose
            // drops the watches), but a StopTask that stopped a Browser the
            // server made has freed that context's host (GH #199).
            // A navigation is looked after until its tab stays where it is, or shows another page; the first marker went ahead of it.
            const shown = if (w.marker) |marker| marker.passed.heard() else null;
            const is_over = if (shown) |now_there| w.kind != .navigation or (if (w.leaves) |left| !now_there.leaves or now_there.document != left else false) else false;
            const target = if (is_over or w.context.disposed) null else self.pageTargetOf(w.context, w.tab);
            // Nor to a tab that has closed, or whose page has crashed. (A page that was left has no target: its end drops the watch.)
            if (if (w.context.unseen != 0) is_over or w.context.disposed else target == null or target.?.crashed) {
                self.dropWatch(i);
                continue;
            }
            if (shown) |now_there| {
                w.leaves = now_there.document;
                if (self.isFollowed(w, now)) {
                    self.dropWatch(i);
                    continue;
                }
                w.letGoOfMarker();
                w.deadline_ms = now + follow_ms;
                i += 1;
                continue;
            }
            if (now < w.deadline_ms) {
                i += 1;
                continue;
            }
            if (w.marker == null and w.kind == .navigation) {
                if (self.sendMarker(w)) i += 1 else self.dropWatch(i);
                continue;
            }
            // A page that was left has had its time, or the tab has left another one behind it: from here on it ends as one that somebody closes.
            if (w.kind == .unseen) {
                w.kind = .closing;
                w.deadline_ms = now + self.options.close_wait_ms;
                w.since_ns = platform.monotonicNow().ns;
                w.left = tellings(w.context);
                self.abortScript(w.context, w.tab);
                self.watchAbort(w.context, w.tab);
                i += 1;
                continue;
            }
            // Its user has been asked - whether the page may go, or whatever the page asks on its way out - and answers when they do.
            if ((w.kind == .page_close or w.leaves != null) and target.?.dialog != null) {
                w.deadline_ms = now + self.options.close_wait_ms;
                i += 1;
                continue;
            }
            // What a page has done of its end by then is kept, in a process of its own as in one (GitHub #691): it goes by itself.
            if (w.kind != .navigation and w.left != 0) {
                self.abortEnd(w);
                self.watchAbort(w.context, w.tab);
                w.deadline_ms = now + abort_renew_ms;
                // One that is asked whether it may go says when it has answered, whatever has its thread until then.
                if (w.kind == .closing or w.context.side.remote != null) w.left -= 1;
                i += 1;
                continue;
            }
            if (w.kind == .navigation and !w.asked) {
                if (comptime ipc.built_in) if (w.leaves == null and w.context.side.remote != null and (w.goes == .to_another_site or w.goes == .to_its_own)) {
                    if (self.isAlone(w.context, w.tab)) {
                        // (Its watches have gone with it, and the page that was left has one.)
                        if (self.leaveUnseen(target.?, w.marker.?)) {
                            i = 0;
                            continue;
                        }
                        // Its thread came to the marker in this very moment.
                        if (w.marker.?.passed.heard() != null) continue;
                    }
                    // Others would wait as long for its thread as it does.
                    if (w.goes == .to_another_site) {
                        w.goes = .to_its_own;
                        w.deadline_ms += @max(self.options.busy_ms - self.options.leave_ms, 0);
                        i += 1;
                        continue;
                    }
                };
                w.asked = true;
                w.deadline_ms = now + self.patience(w.context, w.tab, end_after_ms);
                self.abortScriptOf(w.context, w.tab, w.leaves);
                self.watchAbort(w.context, w.tab);
                i += 1;
                continue;
            }
            // No thread can be ended from outside, and a page that a navigation leaves already has nowhere else to go on with
            // it: it is asked again, for the next script of a page that never rests may stand by now.
            if (w.kind == .navigation and (w.leaves != null or w.context.side.remote == null)) {
                w.asked = false;
                w.deadline_ms = now + end_after_ms;
                i += 1;
                continue;
            }
            if (w.context.side.remote == null) {
                self.dropWatch(i);
                continue;
            }
            w.ended = true;
            if (target) |its| endPage(its, if (w.kind == .navigation) .navigation else .closing) else w.context.side.remote.?.end();
        }
    }

    /// `target`'s page runs a script and does not come to the navigation that its client asked for, whose `marker` went ahead: the tab goes on with that in a
    /// process of its own, and the page to its end where nobody sees it (GitHub #2559). False, and nothing has changed, if the page has come to the marker meanwhile
    /// (`RemoteRenderer.beLeft`), or no other process can be had.
    ///
    /// The page is `target`'s no more: it has a record of its own among the renderers of its browser context (`Context.unseen`), by which it ends with that. Its
    /// process hears so beside the script (`ToPage.unseen`). From then on nothing that it asks is shown to anybody, and each question is answered no; it opens no
    /// window; no command of a client runs in it. When its script has ended it closes, and sends and stores what it does then, as any page that closes; its workers
    /// go with it. It has `Options.unseen_ms`, and until the tab leaves another page like this: there is one at most for a tab.
    ///
    /// What it writes counts: cookies, localStorage, IndexedDB and the caches are the browser context's, and the session storage is the tab's, which both pages have
    /// (storage/session_away.zig).
    ///
    /// The clients hear of no crash. Of the tab's sessions all goes on that is not the page's alone: their domains, and the commands that the page has not answered.
    fn leaveUnseen(self: *Server, target: *targets.Target, marker: *NavigateMarker) bool {
        const context = target.context;
        const remote = context.side.remote.?;
        const record = self.allocator.create(targets.Context) catch return false;
        const door = worker_relay.WorkerDoor.create(self.allocator, .{ .context = self, .post = postWorkerEvent }, context.side.token, self.browser_fetch) catch {
            self.allocator.destroy(record);
            return false;
        };
        var is_left = false;
        defer if (!is_left) {
            door.release();
            self.allocator.destroy(record);
        };
        self.contexts.ensureUnusedCapacity(self.allocator, 1) catch return false;
        const next = self.makeRenderer(context) catch |err| {
            log.warn("devtools: no process for the next page of a tab: {t}", .{err});
            return false;
        };
        const keep = remote.beLeft(&marker.passed) orelse {
            next.side.remote.?.end();
            next.side.release();
            next.host.stop();
            return false;
        };
        defer keep.destroy();
        is_left = true;
        // The one that the tab has left before ends now.
        for (self.page_watches.items) |*w| if (w.kind == .unseen and w.tab == target.tab and w.context.group() == context.group()) {
            w.deadline_ms = 0;
        };
        self.dropWatches(context);
        for (self.sessions.items) |s| if (s.target == target) if (s.page) |page| {
            keep.giveState(page);
            remote.part(page);
        };
        if (keep.tabOf(target.tab)) |kept| {
            target.crash_tab = kept.*;
            kept.entries = &.{};
            kept.history = null;
            kept.session_storage = null;
        }
        if (target.dialog != null) {
            target.dialog = null;
            self.tellHeld(target);
        }
        // Its workers, which it has still, are nobody's target any more.
        while (self.lastWorkerOf(target)) |worker| self.removeTarget(worker, false);
        remote.holdForNobody();
        remote.tellWaiters(.{});
        tracing.leaves(self, context.side);
        remote.tell(.{ .unseen = target.tab }) catch {};
        record.* = .{ .id = context.id, .host = context.host, .side = context.side, .owned = context.owned, .door = door, .primary = context.group(), .unseen = target.tab };
        self.contexts.appendAssumeCapacity(record);
        downloads_domain.moved(self, context, record);
        // (The page goes on without an end where there is no memory for this: until the tab leaves another, or ends.)
        self.addWatch(.{ .kind = .unseen, .context = record, .tab = target.tab, .deadline_ms = platform.monotonicMillis() + self.options.unseen_ms });
        self.putRenderer(context, next);
        self.tellAllHolds(next.side.remote.?);
        self.updateWorkerHolds();
        self.goOnElsewhere(target, .{});
        return true;
    }

    /// What a page that was left says: that it closes, and has closed, what it downloads, and that its process has gone by itself.
    fn hearUnseen(self: *Server, context: *targets.Context, event: browser_side.TargetEvent) void {
        switch (event) {
            .tab_closes => |e| self.watchClosing(context, e.tab),
            .tab_destroyed => {
                self.dropWatches(context);
                self.retireIfUnused(context);
            },
            .download => |change| downloads_domain.changed(self, context, change),
            .crashed => {
                context.crashed = true;
                self.retireIfUnused(context);
            },
            // Nobody's to hear: the tab's target shows another page.
            else => {},
        }
    }

    /// The process of a page that was left has gone, and its record goes too.
    fn forgetUnseen(self: *Server, context: *targets.Context) void {
        downloads_domain.rendererGone(self, context);
        _ = self.contexts.orderedRemove(std.mem.indexOfScalar(*targets.Context, self.contexts.items, context).?);
        self.freeContext(context);
    }

    /// `tab` shows `document` from here on: whatever led there from another one has come, and is looked after no more. Its page's thread may never say so itself: a
    /// script runs there from the beginning. (And the next navigation is its client's word: this one's watch would have that script stopped before its time.)
    fn endNavigations(self: *Server, context: *targets.Context, tab: host_bridge.TabId, document: u64) void {
        var i: usize = 0;
        while (i < self.page_watches.items.len) {
            const w = &self.page_watches.items[i];
            i += 1;
            if (w.kind != .navigation or w.context != context or w.tab != tab or w.ended) continue;
            const left = w.leaves orelse if (w.marker.?.passed.heard()) |shown| shown.document else continue;
            if (left == document) continue;
            i -= 1;
            self.dropWatch(i);
        }
    }

    /// Whether another navigation of `w`'s tab that leaves the same page is looked after, and goes on from `now` for `w`'s
    /// too: a page is followed once, however many navigations a client sends.
    fn isFollowed(self: *Server, w: *const PageWatch, now: i64) bool {
        for (self.page_watches.items) |*other| {
            if (other == w or other.leaves != w.leaves or other.ended or other.context != w.context or other.tab != w.tab) continue;
            // Its marker went before `w`'s, so it has come too.
            if (other.marker) |marker| if (marker.passed.heard() == null) continue;
            other.letGoOfMarker();
            other.deadline_ms = now + follow_ms;
            return true;
        }
        return false;
    }

    /// Whether the tab of `target` was told to close, or closes: by a client, by its page, or with its browser context.
    fn isToClose(self: *Server, target: *const targets.Target) bool {
        if (target.leaves) return true;
        for (self.page_watches.items) |w| if (w.context == target.context and w.tab == target.tab and (w.kind == .page_close or w.kind == .closing)) return true;
        return false;
    }

    /// The process that `target`'s page is in does not do what it was asked to, and is ended by the
    /// system. What else is in it goes with it, and its clients are told of a crash: a page
    /// that can reach this one shares its thread, and has not answered either.
    fn endPage(target: *targets.Target, for_: targets.Target.EndedFor) void {
        // The first of them says how the tab goes on: it is closing, or it goes somewhere.
        if (target.ended_for == null or for_ == .closing) target.ended_for = for_;
        if (target.context.side.remote) |remote| remote.kill();
    }

    /// `context` goes: its navigations' waits and its aborts' renewals go
    /// with it.
    fn dropWatches(self: *Server, context: *targets.Context) void {
        var a: usize = 0;
        while (a < self.abort_watches.items.len) {
            if (self.abort_watches.items[a].context == context) {
                _ = self.abort_watches.swapRemove(a);
            } else a += 1;
        }
        var i: usize = 0;
        while (i < self.page_watches.items.len) {
            if (self.page_watches.items[i].context != context) {
                i += 1;
                continue;
            }
            self.dropWatch(i);
        }
    }

    // ------------------------------------------------------------------
    // Browser contexts
    // ------------------------------------------------------------------

    /// Devtools thread (or `start`, before it runs): a context for `host`.
    /// A context for `host`'s Browser - a new context's, which has no tab
    /// yet: the remote end's listener is posted to it.
    pub fn addContext(self: *Server, host: *host_bridge.BrowserHost, owned: bool) !*targets.Context {
        return self.addContextWith(host, owned, .post, null);
    }

    /// A context for `host`'s Browser. `install`: `.wait` installs the
    /// remote end's listener and returns once it has (Server.start, off the
    /// Browser thread); `.post` posts it. `first`: the context's first
    /// renderer when this is a later one of the same context (its id, and
    /// the context's own state), else null for a new context.
    fn addContextWith(self: *Server, host: *host_bridge.BrowserHost, owned: bool, install: enum { wait, post, none }, first: ?*targets.Context) !*targets.Context {
        const context = try self.allocator.create(targets.Context);
        errdefer self.allocator.destroy(context);
        const id = if (first) |f| f.id else self.freshToken();
        // This Browser's half of every frame id (ids.zig).
        const browser_token = self.freshToken().low() ^ self.token_high;
        // Its Browser's workers' door (worker_relay.zig), which the side
        // installs on the Browser's scope with itself. It knows the token:
        // a dedicated worker's thread names its held requests' frame by it.
        const door = try worker_relay.WorkerDoor.create(self.allocator, .{ .context = self, .post = postWorkerEvent }, browser_token, self.browser_fetch);
        errdefer door.release();
        const side = try BrowserSide.create(self.allocator, host, browser_token, id.text, .{ .context = self, .post = postTargetEvent });
        errdefer side.release();
        side.worker_door = door.retain();
        context.* = .{ .id = id, .host = host, .side = side, .owned = owned, .door = door, .primary = first };
        try self.contexts.append(self.allocator, context);
        self.updateDiscovered();
        // The sessions already waiting for new workers hold this Browser's.
        self.updateWorkerHolds();
        switch (install) {
            .wait => browser_side.installAndWait(side),
            .post => browser_side.InstallTask.post(side) catch |err| log.warn("devtools: the Browser did not take the remote end's listener: {t}", .{err}),
            .none => {},
        }
        if (install != .none) {
            tracing.began(self, side);
            screens_domain.began(self, side);
        }
        return context;
    }

    /// A context, or a later renderer of `first`'s, that is a process of its own. `config`
    /// names the Profile of its browser context.
    pub fn addRemoteContext(self: *Server, first: ?*targets.Context, config: host_bridge.BrowserConfig) !*targets.Context {
        const program = self.options.page_processes orelse return error.NotSupported;
        // Its host is one whose Browser has ended: what is posted to it goes nowhere.
        const gone = try host_bridge.BrowserHost.withNoBrowser(self.allocator);
        const context = self.addContextWith(gone, true, .none, first) catch |err| {
            gone.stop();
            return err;
        };
        errdefer {
            _ = self.contexts.pop();
            self.freeContext(context);
        }
        // (At the start there is none, and this is it.)
        const is_default = first == self.default_context;
        // What its pages name beside their frames has a half that no frame's has, as one that takes a crashed one's place
        // gets its own (`reviveRenderer`): a worker of the first tab had that tab's name.
        context.side.own_token = self.freshToken().low() ^ self.token_high;
        context.side.remote = try self.startRemote(context.side, program, config, is_default);
        // It is told now which of its workers wait for their clients (`addContextWith` had nobody to tell),
        // and whose its requests wait for.
        self.updateWorkerHolds();
        self.tellAllHolds(context.side.remote.?);
        // And what its person asks for, which has changed perhaps since it was made ready.
        if (config.global_privacy_control) @import("domains/privacy_control.zig").say(context.side, true);
        tracing.began(self, context.side);
        screens_domain.began(self, context.side);
        return context;
    }

    /// A process for the renderer whose record `side` is.
    fn startRemote(self: *Server, side: *BrowserSide, program: remote_renderer.Program, config: host_bridge.BrowserConfig, is_default: bool) !*RemoteRenderer {
        try self.renderers.ensureUnusedCapacity(self.allocator, 1);
        const tells_log = is_default and self.options.log != null;
        const profile = config.profile.?;
        try profile.configureForProcesses(config);
        (try profile.scope.of(WorkerProcesses)).setMaker(.{ .context = self, .start = WorkersTask.start, .end = WorkersTask.end });
        try downloads_domain.Carried.watch(self, profile);
        const settings = self.settingsOf(&config);
        // (One that went while it waited is heard of, and another one takes its place: `beginsAgain`.)
        const ready = if (self.ready) |waiting| if (try waiting.fits(self.allocator, settings)) self.takeReady(waiting, program, settings) else null else null;
        const started = ready orelse try remote_renderer.Started.new(self.allocator, program, null, settings, self.nextIds());
        const remote: *RemoteRenderer = try .start(self.allocator, side, profile, started, tells_log);
        self.renderers.appendAssumeCapacity(remote);
        return remote;
    }

    /// A page's process has its tab: the next one can start without being in its way, on a thread of
    /// its own for as long as the system takes for it.
    fn keepOneReady(self: *Server) void {
        const program = self.options.page_processes orelse return;
        if (!program.keeps_one_ready or self.starter != null) return;
        if (self.ready) |waiting| if (!self.endReadyIfOver(waiting)) return;
        self.starter = platform.spawnThread(.{ .name = .from("crane-page-start"), .stack_size = 512 * 1024 }, startOneReady, self) catch |err| return log.warn("devtools: no page's process waits ready: {t}", .{err});
    }

    const most_barren = 3;

    fn startOneReady(context: ?*anyopaque) callconv(.c) void {
        const self: *Server = @ptrCast(@alignCast(context.?));
        const program = self.options.page_processes.?;
        _ = self.postTask(ReadyTask, .{ .process = if (self.barren_copiers < most_barren) program.startCopied() else program.startProcess() });
    }

    /// `keepOneReady`'s, at its end; and the server's, before it.
    const ReadyTask = struct {
        process: platform.Error!platform.PageProcess,

        fn run(self: *ReadyTask, server: *Server) void {
            server.joinStarter();
            server.prepareOne(self.process) catch |err| log.warn("devtools: no page's process waits ready: {t}", .{err});
        }

        pub fn drop(self: *ReadyTask, _: Allocator) void {
            if (self.process) |process| remote_renderer.Program.endProcess(process) else |_| {}
        }
    };

    fn joinStarter(self: *Server) void {
        if (self.starter) |starter| platform.joinThread(starter);
        self.starter = null;
    }

    /// `process` is the one that waits. With what every browser context's pages have in common, as
    /// a rule: a page that has something else gets a process of its own (`startRemote`).
    fn prepareOne(self: *Server, process: platform.Error!platform.PageProcess) !void {
        const settings = self.settingsOf(&self.options.context_config);
        const waiting = try self.madeOf(try process, settings);
        self.ready = waiting;
        self.ready_until_ms = if (waiting.copier == null) if (self.options.page_processes.?.ready_stays_ms) |ms| platform.monotonicMillis() + ms else null else null;
    }

    /// `config` as a page's process has it. All of them measure their times from one moment, the browser's
    /// (BrowserConfig.unix_epoch), for as long as that holds: the process that waits has the old one then.
    fn settingsOf(self: *Server, config: *const host_bridge.BrowserConfig) remote_renderer.Settings {
        var settings: remote_renderer.Settings = .of(config);
        if (settings.unix_epoch != null) return settings;
        const holds: i64 = @intCast(hr_time.time_origin.estimateThatHolds(self.unix_epoch orelse hr_time.time_origin.estimatedMonotonicTimeOfUnixEpoch()));
        if (self.unix_epoch) |before| if (before != holds) self.endReadyProcess();
        self.unix_epoch = holds;
        settings.unix_epoch = holds;
        return settings;
    }

    /// The process that waits, or a copy of it. Null: it gives none.
    fn takeReady(self: *Server, waiting: remote_renderer.Started, program: remote_renderer.Program, settings: remote_renderer.Settings) ?remote_renderer.Started {
        const copier = waiting.copier orelse {
            self.ready = null;
            self.ready_until_ms = null;
            return waiting;
        };
        if (self.endReadyIfOver(waiting)) return null;
        return remote_renderer.Started.new(self.allocator, program, copier, settings, self.nextIds()) catch |err| {
            log.warn("devtools: no copy of the page's process that waits: {t}", .{err});
            self.endReadyProcess();
            return null;
        };
    }

    /// The process that waits goes if it gives no copy any more. False: it stays.
    fn endReadyIfOver(self: *Server, waiting: remote_renderer.Started) bool {
        const copier = waiting.copier orelse return false;
        if (!copier.is_over.load(.acquire)) return false;
        self.barren_copiers = if (copier.given.load(.monotonic) == 0) self.barren_copiers + 1 else 0;
        self.endReadyProcess();
        return true;
    }

    fn madeOf(self: *Server, process: platform.PageProcess, settings: remote_renderer.Settings) !remote_renderer.Started {
        return .of(self.allocator, process, settings, self.nextIds());
    }

    /// Where the ids of the next page's process begin: no other that is there has them. They come again
    /// after some thirty thousand processes, and a page may stay open for longer.
    fn nextIds(self: *Server) u64 {
        while (true) {
            const first = messages.firstIdOf(self.processes_made);
            self.processes_made += 1;
            const is_free = for (self.contexts.items) |context| {
                if (context.side.remote) |remote| if (remote.first_id == first) break false;
            } else self.ready == null or self.ready.?.first_id != first;
            if (is_free) return first;
        }
    }

    /// The process that waits has waited for long enough (`Program.ready_stays_ms`): it goes. (A test says so itself.) The devtools thread's.
    ///
    /// A tab that is asked for has taken it by then, or asks after this and starts its own: both are this thread's work, one after the other.
    pub fn readyRested(self: *Server) void {
        const waiting = self.ready orelse return;
        if (waiting.copier != null) return;
        self.ready_rests += 1;
        self.endReadyProcess();
    }

    fn checkReady(self: *Server) void {
        const until = self.ready_until_ms orelse return;
        if (platform.monotonicMillis() >= until) self.readyRested();
    }

    fn endReadyProcess(self: *Server) void {
        if (self.ready) |ready| ready.end(self.allocator);
        self.ready = null;
        self.ready_until_ms = null;
    }

    /// The server ends: every page's process has gone after this, and the thread that heard it.
    fn joinRenderers(self: *Server) void {
        self.joinStarter();
        self.endReadyProcess();
        if (comptime ipc.built_in) for (self.renderers.items) |remote| {
            remote.end();
            remote.join();
        };
        self.renderers.clearAndFree(self.allocator);
        if (self.options.page_processes) |program| platform.letOwnProgramGo(program.own);
    }

    /// `remote`'s process has gone and its channel's thread ends: join that, and let go of what
    /// it held. (Not listed: its context was disposed of, whose end joins it.)
    fn joinRenderer(self: *Server, remote: *RemoteRenderer) void {
        const at = std.mem.indexOfScalar(*RemoteRenderer, self.renderers.items, remote) orelse return;
        self.renderers.swapRemove(at).join();
    }

    /// The processes of the browser context `first`, which the caller joins from here on.
    fn takeRenderers(self: *Server, first: *targets.Context) std.ArrayList(*RemoteRenderer) {
        var taken: std.ArrayList(*RemoteRenderer) = .empty;
        // Without the memory for it they stay listed: each is joined when it says that it has gone.
        taken.ensureTotalCapacity(self.allocator, self.renderers.items.len) catch return taken;
        for (self.contexts.items) |c| {
            const remote = if (c.group() == first) c.side.remote orelse continue else continue;
            const at = std.mem.indexOfScalar(*RemoteRenderer, self.renderers.items, remote) orelse continue;
            taken.appendAssumeCapacity(self.renderers.swapRemove(at));
        }
        return taken;
    }

    /// The browser context whose shared workers' processes `processes` lists. Compared alone: it
    /// may have gone.
    fn contextOfWorkers(self: *Server, processes: *const WorkerProcesses) ?*targets.Context {
        for (self.contexts.items) |c| {
            if (c.disposed or c.primary != null) continue;
            const profile = c.profile orelse continue;
            if (profile.scope.existing(WorkerProcesses) == processes) return c;
        }
        return null;
    }

    /// How many renderers a browser context may have (Options.renderer_limit).
    pub fn rendererLimit(self: *const Server) u32 {
        if (self.options.page_processes != null) return host_bridge.RendererPool.processLimitOf(self.options.renderer_limit);
        return host_bridge.RendererPool.limitOf(self.options.renderer_limit);
    }

    /// The browser context `id` names (null: the default one): its first
    /// renderer, which keeps the context's own state (targets.Context).
    pub fn findContext(self: *Server, id: ?[]const u8) ?*targets.Context {
        const wanted = id orelse return self.default_context;
        for (self.contexts.items) |c| if (!c.disposed and !c.leaves and c.primary == null and c.id.eql(wanted)) return c;
        return null;
    }

    /// The renderer of `context` (a context's first renderer) that a new
    /// tab goes to (RendererPool.place): an idle one, else a new one while
    /// the context runs fewer than its limit, else the one with the fewest
    /// tabs. A tab's count: its page target, made or pending. A context with
    /// no Profile to share keeps its first renderer.
    pub fn placeTab(self: *Server, context: *targets.Context) !*targets.Context {
        invariant.assert(context.primary == null, @src());
        if (context.profile == null or context.limit <= 1) {
            // Its one renderer crashed (GH #420), or ended with its last tab
            // (GH #196): a new one replaces it, as Chrome starts a renderer
            // for a new tab when none is live.
            if (context.crashed or context.retired) try self.reviveRenderer(context);
            return context;
        }
        var renderers: std.ArrayList(*targets.Context) = .empty;
        defer renderers.deinit(self.allocator);
        var tabs: std.ArrayList(u32) = .empty;
        defer tabs.deinit(self.allocator);
        for (self.contexts.items) |c| c.counted = 0;
        for (self.target_list.items) |t| {
            if (t.type == .page) t.context.counted += 1;
        }
        for (self.contexts.items) |c| {
            // A crashed renderer takes no tab (GH #418), as Chrome places a
            // new tab in a live process; nor one that ended (GH #196).
            if (c.disposed or c.crashed or c.retired or c.workers != 0 or c.unseen != 0 or c.group() != context) continue;
            try renderers.append(self.allocator, c);
            try tabs.append(self.allocator, c.counted);
        }
        // The processes of all contexts are one machine's, and have the one limit together, as in Chrome.
        const others = if (self.options.page_processes != null) self.renderers.items.len -| renderers.items.len else 0;
        return switch (host_bridge.RendererPool.place(tabs.items, context.limit -| @as(u32, @intCast(others)))) {
            .renderer => |i| renderers.items[i],
            .new => self.anotherRenderer(context),
        };
    }

    /// One of `context`'s that has no tab: a renderer that ended with its last tab starts
    /// again first (its record kept), else a new one.
    fn anotherRenderer(self: *Server, context: *targets.Context) !*targets.Context {
        for (self.contexts.items) |c| if (c.retired and !c.disposed and c.unseen == 0 and c.group() == context) {
            try self.reviveRenderer(c);
            return c;
        };
        return self.startRenderer(context);
    }

    /// Devtools thread: `context`'s renderer has no target left - no tab,
    /// made or pending, no frame, no worker - so its Browser ends: its
    /// thread, its engine instance, its heap. All three browsers end an
    /// unused content process, and none keeps the session's web state in
    /// it (cookies and storage are the browser process's, Gecko's parent's,
    /// WebKit's network process's):
    /// - Blink, once no frame, keep-alive, worker or navigation refers to it
    ///   (content/browser/renderer_host/render_process_host_impl.cc,
    ///   RenderProcessHostImpl::Cleanup; chromium 354778f756b8);
    /// - Gecko, once no tab keeps it alive (dom/ipc/ContentParent.cpp
    ///   MaybeBeginShutDown: mKeepAlivesPerBrowserId empty), at once by
    ///   default (dom.ipc.processReuse.unusedGraceMs 0); a pool is kept only
    ///   where dom.ipc.keepProcessesAlive.<type> says, which all.js sets for
    ///   privileged about: pages alone (firefox 4be2d223d1d8);
    /// - WebKit, once it has no page, suspended or provisional page, frame
    ///   or service worker (Source/WebKit/UIProcess/WebProcessProxy.cpp
    ///   maybeShutDown, canTerminateAuxiliaryProcess), unless the client
    ///   opted into the WebProcessCache (usesWebProcessCache, false by
    ///   default; Safari's, up to 30 min on Cocoa; WebKit 3da0d77f2e06).
    /// Crane's renderer is a Browser - a thread with its own engine instance
    /// and heap - whose context's web state is its Profile's, so ending it
    /// loses nothing, as in all three; a cache of ended renderers, Safari's
    /// opt-in, would keep exactly what GH #196 is about. A client that
    /// opens pages in fresh contexts and never disposes them -
    /// chrome-devtools-mcp's isolated contexts - kept a Browser for every
    /// context it ever used (GH #196). The record stays, `retired`; the
    /// context's next tab starts a renderer again (`placeTab`,
    /// `reviveRenderer`). Only a renderer the server made, of a context whose
    /// web state is its Profile's (which outlives it): never the embedder's,
    /// nor during a shutdown, nor while a tab whose making was cancelled is
    /// still to be made and closed on it. At once, with no delay, as Gecko's
    /// default and WebKit's without a cache: Chrome
    /// delays a renderer's end only for a deleted SUBFRAME, for same-site
    /// reuse by a later subframe (render_frame_host_impl.cc: DelayProcessShutdown
    /// only `if (!is_main_frame() && IsActive())`, kSubframeProcessShutdownDelay
    /// 2 s), and only on Mac and Windows (render_process_host_impl.cc,
    /// ShouldDelayProcessShutdown); a closed tab's renderer ends at Cleanup.
    /// Crane has no out-of-process subframe.
    pub fn retireIfUnused(self: *Server, context: *targets.Context) void {
        if (!context.owned or context.disposed or context.retired) return;
        // (A crashed Browser's record waits for its tab's reload.)
        if (context.crashed and context.side.remote == null) return;
        // (Its last worker's end is not its own: another may be asked for already.)
        if (context.workers != 0) return;
        if (context.group().profile == null) return;
        if (self.stopping.load(.acquire) or self.ending_pages.load(.acquire)) return;
        // It ends with the browser, or with its context, in a moment.
        if (self.leavesWith(context) != null) return;
        for (self.target_list.items) |t| if (t.context == context) return;
        for (self.cancelled_tabs.items) |c| if (c.context == context) return;
        // A download goes on when its tab has closed; its end asks again.
        if (downloads_domain.busy(self, context)) return;
        context.retired = true;
        tracing.leaves(self, context.side);
        self.dropWatches(context);
        // Its process has gone already (GitHub #691).
        if (context.crashed) {
            context.crashed = false;
            return;
        }
        // Its listener goes, then the Browser - with no page, at once.
        self.uninstallSide(context, 0);
        context.host.end();
    }

    /// A new renderer of `context`: a Browser on its own thread made with
    /// the context's Profile and configuration and no page of its own (a
    /// renderer has the tabs placed on it, no other), the remote end's
    /// listener posted to it.
    fn startRenderer(self: *Server, context: *targets.Context) !*targets.Context {
        var config = self.options.context_config;
        // A shared Profile is in memory only (Browser.init refuses one with
        // a profile directory): the context's own state is its Profile's.
        config.profile_dir = null;
        config.profile = context.profile;
        var rules: ?ProxyRules = null;
        defer if (rules) |*r| r.deinit();
        if (context.proxy_server) |proxy| {
            rules = try ProxyRules.parse(self.allocator, proxy, context.proxy_bypass orelse "");
            config.proxy = .{ .rules = &rules.? };
        }
        if (self.options.page_processes != null) {
            const renderer = try self.addRemoteContext(context, config);
            if (self.insecure_certs) |ignore| @import("domains/security.zig").InsecureCertsTask.post(renderer.side, ignore);
            self.updatePopupHolds();
            return renderer;
        }
        config.first_page = false;
        const host = try host_bridge.BrowserHost.start(self.allocator, config);
        const renderer = self.addContextWith(host, true, .post, context) catch |err| {
            host.stop();
            return err;
        };
        if (self.insecure_certs) |ignore| @import("domains/security.zig").InsecureCertsTask.post(renderer.side, ignore);
        self.updatePopupHolds();
        return renderer;
    }

    const ProxyRules = @import("fetch").network.NetworkContext.ProxyRules;

    pub fn contextOfSide(self: *Server, side: *BrowserSide) ?*targets.Context {
        for (self.contexts.items) |c| if (c.side == side) return c;
        return null;
    }

    /// The context whose workers' door is `door` (a door a retained relay
    /// names: its address is not reused while the event lives).
    fn contextOfDoor(self: *Server, door: *worker_relay.WorkerDoor) ?*targets.Context {
        for (self.contexts.items) |c| if (c.door == door) return c;
        return null;
    }

    /// The end of the browser, or of a context, that waits for its pages'.
    const Farewell = struct {
        /// The context's first renderer; null: the browser.
        first: ?*targets.Context,
        deadline_ms: i64,
        asked: ?Asked,

        /// Target.disposeBrowserContext, to be answered.
        const Asked = struct {
            reply: dispatch.Reply(protocol.Target.disposeBrowserContext),
            /// The session that asked, where it goes with the context: it has its answer before that.
            of: ?*targets.Session = null,
        };
    };

    /// Devtools thread: every page of the context whose first renderer is `first` closes - of every context, where it is null - and then
    /// the context is disposed of, or the embedder asked to end (Browser.close, the pipe's end). So each page has its `pagehide`, what it
    /// sends in it goes out, and each client hears of its end (GitHub #1549; Chrome closes the windows of both). `asked` is answered
    /// when the context has ended. No page holds that up for longer than `Options.close_wait_ms`.
    pub fn sayFarewell(self: *Server, first: ?*targets.Context, asked: ?Farewell.Asked) void {
        if (if (first) |context| context.leaves or context.disposed else self.leavesWith(null) != null) return if (asked) |a| a.reply.ok(.{});
        if (first) |context| context.leaves = true;
        const farewell: Farewell = .{ .first = first, .deadline_ms = platform.monotonicMillis() + self.options.close_wait_ms, .asked = asked };
        self.farewells.append(self.allocator, farewell) catch return self.endFarewell(farewell);
        // Those that are gone at once - a crashed page, one that is not made yet - and the browser with no page: at this task's end
        // (`devtoolsMain`).
        self.closePagesOf(first);
    }

    /// `session` ends: what it has asked of a context that it goes with is answered.
    fn answerAsker(self: *Server, session: *const targets.Session) void {
        for (self.farewells.items) |*f| if (f.asked) |asked| if (asked.of == session) {
            f.asked = null;
            asked.reply.ok(.{});
        };
    }

    /// The farewell that `context` ends with, or, for null, the browser's.
    fn leavesWith(self: *Server, context: ?*targets.Context) ?*const Farewell {
        for (self.farewells.items) |*f| if (f.first == null or (context != null and context.?.group() == f.first)) return f;
        return null;
    }

    /// Whether `target` is a page that goes with `first` (`Farewell.first`).
    fn isPageOf(target: *const targets.Target, first: ?*targets.Context) bool {
        return target.type == .page and (first == null or target.context.group() == first);
    }

    /// Each page that goes with `first`, and that has not been told to close, is.
    fn closePagesOf(self: *Server, first: ?*targets.Context) void {
        // Found afresh after each: one may go at once, with its partner.
        while (for (self.target_list.items) |target| {
            if (isPageOf(target, first) and !target.leaves) break target;
        } else null) |target| {
            target.leaves = true;
            browser_target.closePage(self, target);
        }
    }

    /// The farewells whose pages have closed, or that have waited long enough, are over; a page that somebody has opened meanwhile closes.
    fn checkFarewells(self: *Server) void {
        var i: usize = 0;
        while (i < self.farewells.items.len) {
            const farewell = self.farewells.items[i];
            self.closePagesOf(farewell.first);
            const waits = for (self.target_list.items) |target| {
                if (isPageOf(target, farewell.first)) break true;
            } else false;
            if (waits and platform.monotonicMillis() < farewell.deadline_ms) {
                i += 1;
                continue;
            }
            _ = self.farewells.orderedRemove(i);
            self.endFarewell(farewell);
        }
    }

    fn endFarewell(self: *Server, farewell: Farewell) void {
        if (farewell.first) |context| {
            const asked = farewell.asked orelse return self.disposeContext(context);
            if (asked.of != null) asked.reply.ok(.{});
            self.disposeContext(context);
            if (asked.of == null) self.answerWhenEnded(context, asked.reply);
            return;
        }
        // A page that has not come back by now goes with the program, and its clients hear of it.
        while (for (self.target_list.items) |target| {
            if (target.type == .page) break target;
        } else null) |target| self.removeTarget(target, true);
        self.requestClose();
    }

    /// Devtools thread: dispose a context (Target.disposeBrowserContext, a
    /// disposeOnDetach connection's end): its targets go - detachedFromTarget
    /// for their sessions, targetDestroyed for the discoverers - and no command
    /// and no event of it is heard any more. Then its Browsers end, and its
    /// Profile, on a thread of their own (`Ending`).
    pub fn disposeContext(self: *Server, context: *targets.Context) void {
        const first = context.group();
        // Its end is under way.
        if (first.disposed) return;
        // A context is disposed with every renderer it runs: its later ones
        // first, its first last (it keeps the context's own state).
        var i = self.contexts.items.len;
        while (i > 0) {
            i -= 1;
            const c = self.contexts.items[i];
            if (c != first and c.group() == first) self.forgetRenderer(c);
        }
        self.forgetRenderer(first);
        // The cookies that a crash kept are the Profile's own (CrashKeep.jar).
        for (self.contexts.items) |c| {
            if (c.group() == first and !c.crash_jar_owned) c.crash_jar = null;
        }
        Ending.start(self, first);
    }

    /// How long the answer to Target.disposeBrowserContext waits for the
    /// context's end. Its pages, its threads and what it had not finished
    /// writing are gone then, which is what a client expects that goes on to
    /// delete its folders. A page inside one call that nothing stops may take as
    /// long as it likes: the answer does not wait for that. (Chrome's says that
    /// the context's tabs are gone.)
    const disposal_answer_ms: i64 = 1000;

    const Disposal = struct {
        context: *targets.Context,
        reply: dispatch.Reply(protocol.Target.disposeBrowserContext),
        deadline_ms: i64,
    };

    /// Devtools thread: `context` was just disposed of.
    pub fn answerWhenEnded(self: *Server, context: *targets.Context, reply: dispatch.Reply(protocol.Target.disposeBrowserContext)) void {
        self.disposals.append(self.allocator, .{ .context = context, .reply = reply, .deadline_ms = platform.monotonicMillis() + disposal_answer_ms }) catch reply.ok(.{});
    }

    /// Answer those whose context is `ended`, and those that have waited long
    /// enough.
    fn checkDisposals(self: *Server, ended: ?*targets.Context) void {
        if (self.disposals.items.len == 0) return;
        const now = platform.monotonicMillis();
        var i: usize = 0;
        while (i < self.disposals.items.len) {
            const d = self.disposals.items[i];
            if (d.context != ended and now < d.deadline_ms) {
                i += 1;
                continue;
            }
            _ = self.disposals.orderedRemove(i);
            d.reply.ok(.{});
        }
    }

    /// The Profile of `first`, for its end: no context names it any more.
    fn takeProfile(first: *targets.Context) ?*host_bridge.Profile {
        if (!first.profile_owned) return null;
        first.profile_owned = false;
        defer first.profile = null;
        return first.profile;
    }

    /// The Profile of `context`, if it is the first of its, is told that this server starts no process for workers any more, and the
    /// downloads that no page's process has are over. It may have outlived the server, whose memory its threads would ask.
    fn leaveProfile(self: *Server, context: *targets.Context) void {
        if (context.primary != null) return;
        const profile = context.profile orelse return;
        if (profile.scope.existing(WorkerProcesses)) |processes| processes.forgetMaker(self);
        downloads_domain.Carried.leave(self, profile);
    }

    /// No Browser of it runs any more, so nothing reads it: it ends here, with
    /// its threads, its connections, its files and its memory.
    fn releaseProfile(self: *Server, profile: *host_bridge.Profile) void {
        if (self.leaves.load(.acquire) and self.ending_pages.load(.acquire)) profile.leave() else profile.release();
    }

    /// The devtools thread's part of a renderer's end: what clients see of it.
    fn forgetRenderer(self: *Server, context: *targets.Context) void {
        if (context.disposed) return;
        context.disposed = true;
        tracing.leaves(self, context.side);
        downloads_domain.rendererGone(self, context);
        // A shutdown's: nothing below waits on its page.
        self.endPagesIfEnding(context);
        // Its workers post nothing more, and none is held from now on
        // (ruling cdpworker1-3); the targets below release the ones held.
        context.door.close();
        self.leaveProfile(context);
        // A context's first renderer: its Profile's workers open nothing
        // from now on (WorkerDoor.installOnProfile).
        if (context.primary == null) if (context.profile) |p| worker_relay.WorkerDoor.uninstallFromProfile(p.scope);
        // A Browser the server made ends with it: its targets' own
        // connections are told the renderer went (endTargetConnection).
        self.ending_renderer = if (context.owned) context else null;
        // One target at a time, found afresh: a removal takes a tab's pair
        // (and their sessions) out of the lists at once, so no index into
        // them survives it (lane cdpr's G12: the backward walk read past the
        // list's end on Target.disposeBrowserContext).
        while (self.lastTargetOf(context)) |target| self.removeTarget(target, true);
        self.ending_renderer = null;
        self.dropWatches(context);
    }

    /// `context`'s Browser is about to go: its side stops listening, and every
    /// session on it ends (browser_side.uninstallAndWaitAborting). Devtools
    /// thread, which waits for the Browser's.
    fn uninstallSide(self: *Server, context: *targets.Context, abort_after_ms: u32) void {
        browser_side.uninstallAndWaitAborting(context.side, abort_after_ms, null, if (context.owned) &self.leaves else null);
    }

    fn freeContext(self: *Server, context: *targets.Context) void {
        self.dropWatches(context);
        // Its cancelled tabs went with its Browser, and its aborts.
        var i: usize = 0;
        while (i < self.cancelled_tabs.items.len) {
            if (self.cancelled_tabs.items[i].context == context) _ = self.cancelled_tabs.swapRemove(i) else i += 1;
        }
        i = 0;
        while (i < self.abort_watches.items.len) {
            if (self.abort_watches.items[i].context == context) _ = self.abort_watches.swapRemove(i) else i += 1;
        }
        context.door.close();
        if (!context.disposed) {
            context.disposed = true;
            self.endPagesIfEnding(context);
            self.uninstallSide(context, stopAbortAfterMs(self, context));
            if (context.owned) context.host.stop();
        }
        // Its Profile's slot lets go of the door first (a context's first
        // renderer: WorkerDoor.installOnProfile), while the Profile stands.
        if (context.primary == null) if (context.profile) |p| worker_relay.WorkerDoor.uninstallFromProfile(p.scope);
        // The server's reference: a task still posted to the Browser's thread
        // that names the side holds it until it has run (GH #199).
        context.side.release();
        context.door.release();
        if (context.crash_jar_owned) if (context.crash_jar) |jar| browser_side.CrashKeep.freeJar(self.allocator, jar);
        if (context.proxy_server) |p| self.allocator.free(p);
        if (context.proxy_bypass) |p| self.allocator.free(p);
        // The server's reference to a Profile it made: its renderers hold
        // their own while their Browsers run.
        if (takeProfile(context)) |profile| self.releaseProfile(profile);
        self.allocator.destroy(context);
    }

    // ------------------------------------------------------------------
    // Targets
    // ------------------------------------------------------------------

    /// The newest target of `context`, or null.
    fn lastTargetOf(self: *Server, context: *targets.Context) ?*targets.Target {
        var i = self.target_list.items.len;
        while (i > 0) {
            i -= 1;
            if (self.target_list.items[i].context == context) return self.target_list.items[i];
        }
        return null;
    }

    /// The newest of the dedicated workers of the pages that `page`'s tab has, or null.
    fn lastWorkerOf(self: *Server, page: *const targets.Target) ?*targets.Target {
        var i = self.target_list.items.len;
        while (i > 0) {
            i -= 1;
            const t = self.target_list.items[i];
            if (t.type == .worker and t.context == page.context and t.tab == page.tab) return t;
        }
        return null;
    }

    /// The newest session that `matches(session, key)`, or null: what a
    /// removal loop asks again after each removal (`detach` takes a
    /// session's children with it, so no index survives one).
    fn lastSessionWhere(self: *Server, key: anytype, comptime matches: fn (*targets.Session, @TypeOf(key)) bool) ?*targets.Session {
        var i = self.sessions.items.len;
        while (i > 0) {
            i -= 1;
            if (matches(self.sessions.items[i], key)) return self.sessions.items[i];
        }
        return null;
    }

    fn sessionOnTarget(s: *targets.Session, target: *targets.Target) bool {
        return s.target == target;
    }

    fn sessionChildOf(s: *targets.Session, parent: *targets.Session) bool {
        return s.parent == parent;
    }

    fn sessionOfConnection(s: *targets.Session, connection_id: u32) bool {
        return s.connection_id == connection_id;
    }

    pub fn findTarget(self: *Server, id: []const u8) ?*targets.Target {
        for (self.target_list.items) |t| if (t.id.eql(id)) return t;
        return null;
    }

    pub fn pageTargetOf(self: *Server, context: *targets.Context, tab: host_bridge.TabId) ?*targets.Target {
        for (self.target_list.items) |t| if (t.context == context and t.tab == tab and t.type == .page) return t;
        return null;
    }

    /// Whether `navigable` is one of `context`'s: the page of its tab `tab`, or a frame in one. A page's process names what it speaks
    /// of itself (GitHub #691), and could name another one's: a client hears of its own alone.
    pub fn isIts(self: *Server, context: *targets.Context, tab: host_bridge.TabId, navigable: u64) bool {
        const remote = context.side.remote orelse return true;
        return remote.gave(navigable) or (navigable == tab and self.pageTargetOf(context, tab) != null);
    }

    /// How a tab that is made stands beside the others of its context.
    pub const Place = struct { has_own_window: bool = false, is_behind: bool = false };

    /// `target`, a tab or its page, is the one that is seen of its strip.
    pub fn bringToFront(self: *Server, target: *targets.Target) void {
        const tab = if (target.type == .tab) target else if (target.type == .page) target.partner orelse return else return;
        self.fronts += 1;
        tab.strip.fronted = self.fronts;
        self.arrange(tab.context.group(), tab.strip.window);
    }

    /// Where each tab of `context`'s strip `window` stands, in the order in which they were made, and which is seen: the one that came to the front last, of those
    /// that are there.
    fn arrange(self: *Server, context: *targets.Context, window: i64) void {
        var front: ?*targets.Target = null;
        for (self.target_list.items) |t| {
            if (t.type != .tab or t.context.group() != context or t.strip.window != window) continue;
            if (front == null or t.strip.fronted > front.?.strip.fronted) front = t;
        }
        var index: usize = 0;
        for (self.target_list.items) |t| {
            if (t.type != .tab or t.context.group() != context or t.strip.window != window) continue;
            // (Its three members have their room since it was made.)
            t.strip.say(self.allocator, index, t == front) catch {};
            index += 1;
        }
    }

    /// A tab became known (host event tab_created): its tab and page
    /// targets, targetCreated for the discoverers, auto-attach.
    ///
    /// `pending`: made for Target.createTarget before its tab exists
    /// (targets.PendingTab); the tab's own tab_created then finds it and
    /// sends what waited (`tabArrived`). `held`: it waits to be released.
    pub fn addTab(self: *Server, context: *targets.Context, tab: host_bridge.TabId, opened_by: ?host_bridge.OpenedBy, has_opener: bool, pending: bool, held: bool, place: Place) void {
        if (self.pageTargetOf(context, tab)) |existing| {
            if (existing.pending != null) self.tabArrived(existing);
            return;
        }
        // A tab made for a createTarget whose target was closed first: never
        // reported (CreatedTab closes it).
        if (self.isCancelledTab(context, tab)) return;
        const page = self.allocator.create(targets.Target) catch return;
        const tab_target = self.allocator.create(targets.Target) catch {
            self.allocator.destroy(page);
            return;
        };
        const window_id = self.next_window_id;
        self.next_window_id += 1;
        const opener_tab = if (opened_by) |o| if (self.isIts(context, o.tab, o.tab) and self.isIts(context, o.tab, o.navigable)) o else null else null;
        const opener: ?ids.Token = if (opener_tab) |o| ids.frameId(context.side.token, o.tab) else null;
        const opener_frame: ?ids.Token = if (opener_tab) |o| ids.frameId(context.side.token, o.navigable) else null;
        // Chrome's: a tab that a page opened has no URL before its first page
        // commits (GitHub #1245).
        const url = if (opened_by != null) "" else "about:blank";
        page.* = .{
            .id = ids.frameId(context.side.token, tab),
            .type = .page,
            .context = context,
            .tab = tab,
            .url = self.allocator.dupe(u8, url) catch return,
            .title = &.{},
            .display_url = self.allocator.dupe(u8, url) catch return,
            .opener = opener,
            .opener_frame = opener_frame,
            .has_opener = has_opener,
            .partner = tab_target,
            .window_id = window_id,
            .held = held,
            .pending = if (pending) self.allocator.create(targets.PendingTab) catch null else null,
        };
        if (page.pending) |p| p.* = .{};
        tab_target.* = .{
            .id = self.freshToken(),
            .type = .tab,
            .context = context,
            .tab = tab,
            // Its page's from the start, as in Chrome 160 (157 had none until the
            // page committed): a client that is told of another one later takes
            // it for a tab that has gone somewhere (GitHub #1552).
            .url = self.allocator.dupe(u8, url) catch return,
            .title = &.{},
            .opener = opener,
            .opener_frame = opener_frame,
            .has_opener = has_opener,
            .partner = page,
            .window_id = window_id,
            .strip = .{ .window = if (place.has_own_window) window_id else if (opener) |its| (if (self.findTarget(its.slice())) |t| (if (t.partner) |tab_of| tab_of.strip.window else 0) else 0) else 0 },
        };
        self.target_list.append(self.allocator, tab_target) catch return;
        self.target_list.append(self.allocator, page) catch return;
        if (place.is_behind) self.arrange(context.group(), tab_target.strip.window) else self.bringToFront(tab_target);

        // Target.targetCreated to the discoverers (Chrome: TargetHandler::
        // DevToolsAgentHostCreated), tab first.
        for (self.sessions.items) |s| {
            const filter = s.discover orelse continue;
            for ([_]*targets.Target{ tab_target, page }) |t| {
                if (filter.matches(t.type)) s.emit(protocol.Target.targetCreated, .{ .targetInfo = targets.targetNews(t) });
            }
        }
        // Auto-attach: browser sessions to whichever of the two their filter
        // takes; tab sessions of... none yet (the tab is new).
        var i: usize = 0;
        while (i < self.sessions.items.len) : (i += 1) {
            const s = self.sessions.items[i];
            if (s.kind != .browser or !s.auto_attach.enabled) continue;
            if (s.target != null) continue;
            for ([_]*targets.Target{ tab_target, page }) |t| {
                if (!s.auto_attach.filter.matches(t.type)) continue;
                if (t.context != context and !self.contextVisibleTo(s, t.context)) continue;
                _ = self.attach(s, t, s.auto_attach.wait_for_debugger) catch continue;
            }
        }
        // No session took it that has it wait - the one that would have has gone
        // since its page opened it: it goes.
        if (page.waiting.items.len == 0) letGo(page);
    }

    /// The tab of pending page target `target` is made: its sessions'
    /// attaches and messages go to the Browser's thread, in the order they
    /// came (targets.PendingTab).
    fn tabArrived(self: *Server, target: *targets.Target) void {
        const pending = target.pending orelse return;
        target.pending = null;
        defer pending.destroy(self.allocator);
        const side = target.context.side;
        for (pending.queue.items) |q| {
            // A crashed tab's reload (GH #420): the tab is let go after the
            // attaches before it, its session (if it stays) answered.
            if (q.revive) |id| {
                const page = if (q.session) |session| session.page else null;
                if (page) |p| _ = p.link.expect(id);
                browser_side.ReviveReloadTask.post(side, target.tab, page, id, q.revive_reloads) catch {
                    const session = q.session orelse continue;
                    if (page != null) pageIsGone(session, id) else dispatch.sendError(session.link, id, @backingInt(json_rpc.Code.server_error), "Target closed", null);
                };
                continue;
            }
            const session = q.session orelse continue;
            const page = session.page orelse continue;
            if (q.raw) |raw| {
                var arena_state = std.heap.ArenaAllocator.init(self.allocator);
                defer arena_state.deinit();
                const parsed = json_rpc.parse(arena_state.allocator(), raw) catch null;
                const command = if (parsed) |*its| (if (its.* == .command) &its.command else null) else null;
                const its = command orelse {
                    dispatch.sendError(session.link, null, @backingInt(json_rpc.Code.internal_error), "Out of memory", null);
                    continue;
                };
                // From here on as one that comes now (`handleMessage`).
                if (startsNavigation(its.method) and !pending.again) self.watchNavigate(target, its);
                self.giveToPage(session, page, its, raw, pending.again);
            } else {
                browser_side.AttachTask.post(side, page) catch {
                    page.discard();
                    session.page = null;
                };
            }
        }
    }

    /// Whether the message `raw` is a command that takes its tab to another page.
    fn isNavigation(self: *Server, raw: []const u8) bool {
        var arena_state = std.heap.ArenaAllocator.init(self.allocator);
        defer arena_state.deinit();
        const parsed = json_rpc.parse(arena_state.allocator(), raw) catch return false;
        return parsed == .command and startsNavigation(parsed.command.method);
    }

    /// The id of the command `raw` is, for an error answer (null: none).
    fn messageId(self: *Server, raw: []const u8) ?i64 {
        var arena_state = std.heap.ArenaAllocator.init(self.allocator);
        defer arena_state.deinit();
        const parsed = json_rpc.parse(arena_state.allocator(), raw) catch return null;
        return switch (parsed) {
            .command => |c| c.id,
            .failure => |f| f.id,
        };
    }

    /// Every hold a blocking fetch of `tab` waits in that its page sessions'
    /// Fetch interception has, let go as a detach lets it go: the tab is
    /// closing while its Browser's thread waits in it (GH #130).
    pub fn releaseBlockingHolds(self: *Server, context: *targets.Context, tab: host_bridge.TabId) void {
        for (self.sessions.items) |s| {
            const page = s.page orelse continue;
            const t = s.target orelse continue;
            if (t.context != context or t.tab != tab or t.pending != null) continue;
            fetch_interception.release(context.side, page, .blocking);
        }
    }

    /// The page sessions of `tab` are closing: what they sent that the
    /// Browser's thread has not run is dropped there (PageSession.closing).
    pub fn markClosing(self: *Server, context: *targets.Context, tab: host_bridge.TabId) void {
        for (self.sessions.items) |s| {
            const page = s.page orelse continue;
            const t = s.target orelse continue;
            if (t.context != context or t.tab != tab or t.pending != null) continue;
            page.closing.store(true, .release);
            page.gives_up.store(true, .release);
            if (context.side.remote) |remote| remote.tell(.{ .closing = page.line }) catch {};
        }
    }

    /// Target.closeTarget on a page or tab target whose tab is not made yet:
    /// the making is cancelled - the tab, once made, is closed and never
    /// reported - and both targets go now, their sessions detached.
    pub fn cancelPendingTab(self: *Server, page: *targets.Target) void {
        self.cancelled_tabs.append(self.allocator, .{ .context = page.context, .tab = page.tab }) catch {};
        self.removeTarget(page, true);
    }

    pub fn isCancelledTab(self: *Server, context: *targets.Context, tab: host_bridge.TabId) bool {
        for (self.cancelled_tabs.items) |c| if (c.context == context and c.tab == tab) return true;
        return false;
    }

    /// The cancelled tab's making ended (made, or not): it is forgotten.
    pub fn forgetCancelledTab(self: *Server, context: *targets.Context, tab: host_bridge.TabId) bool {
        for (self.cancelled_tabs.items, 0..) |c, i| if (c.context == context and c.tab == tab) {
            _ = self.cancelled_tabs.swapRemove(i);
            return true;
        };
        return false;
    }

    fn contextVisibleTo(self: *Server, session: *targets.Session, context: *targets.Context) bool {
        _ = .{ self, session, context };
        // Chrome's browser session sees every context's targets.
        return true;
    }

    /// Whether a new tab of `context` will be reported waiting: some
    /// session auto-attaches to tabs with waitForDebuggerOnStart. One whose
    /// filter takes neither a tab nor its page never sees it, and would never
    /// release it.
    pub fn wouldWait(self: *Server, context: *targets.Context) bool {
        _ = context;
        for (self.sessions.items) |s| {
            if (s.kind != .browser or !s.auto_attach.enabled or !s.auto_attach.wait_for_debugger) continue;
            if (s.auto_attach.filter.matches(.page) or s.auto_attach.filter.matches(.tab)) return true;
        }
        return false;
    }

    /// Tell every Browser whether the tabs its pages open start held: while
    /// any browser session auto-attaches with waitForDebuggerOnStart.
    pub fn updatePopupHolds(self: *Server) void {
        for (self.contexts.items) |c| {
            if (c.disposed or c.unseen != 0) continue;
            const hold = self.wouldWait(c);
            if (c.side.wait_for_debugger.load(.acquire) != hold) browser_side.HoldPopupsTask.post(c.side, hold);
        }
    }

    /// Devtools thread: a tab's targets go - with `with_partner`, both of
    /// them, the PAGE target first: its sessions detach (the page child's
    /// detachedFromTarget goes to the tab session it was auto-attached on)
    /// and its targetDestroyed goes, then the tab target's sessions detach
    /// (detachedFromTarget on the browser session) and its targetDestroyed.
    /// Chrome's order (tmp/plans/cdp1-evidence/vue-e2e.protocol.log.gz, a
    /// tab closing: targetInfoChanged page attached:false, detachedFromTarget
    /// of the page session on the tab session, targetDestroyed page,
    /// targetInfoChanged tab attached:false, detachedFromTarget of the tab
    /// session on the browser session): the page's WebContents goes before
    /// its tab's agent host (content/browser/devtools/protocol/
    /// target_handler.cc DevToolsAgentHostDestroyed per host). Removing the
    /// tab first detached the page child with its parent, unannounced, and
    /// Puppeteer kept its CDPSession (lane cdpr's G7).
    pub fn removeTarget(self: *Server, target: *targets.Target, with_partner: bool) void {
        if (with_partner) if (target.partner) |partner| {
            const page = if (target.type == .page) target else partner;
            const tab = if (target.type == .page) partner else target;
            // With all that it belongs to (`sayFarewell`), its workers go first, the newest before the one that made it: their sessions'
            // ends are told on the page's.
            if (page.leaves) while (self.lastWorkerOf(page)) |worker| self.removeTarget(worker, false);
            self.removeTarget(page, false);
            self.removeTarget(tab, false);
            return;
        };
        for (self.sessions.items) |s| if (s.target == target) self.answerAsker(s);
        // A connection whose own session is on this target (/devtools/page/
        // <id>) ends with it, before the session goes (GH #423).
        for (self.sessions.items) |s| {
            if (s.implicit and s.target == target) self.endTargetConnection(s);
        }
        // With what each of them has made, whose ends the client hears before it (Chrome 160). An inner one first, each found afresh.
        while (self.lastSessionWhere(target, sessionOnTarget)) |s| {
            var last = s;
            while (self.lastSessionWhere(last, sessionChildOf)) |child| last = child;
            self.detach(last, true);
        }
        for (self.sessions.items) |s| {
            const filter = s.discover orelse continue;
            if (filter.matches(target.type)) s.emit(protocol.Target.targetDestroyed, .{ .targetId = target.id.slice() });
        }
        for (self.target_list.items, 0..) |t, at| if (t == target) {
            _ = self.target_list.orderedRemove(at);
            break;
        };
        if (target.partner) |p| p.partner = null;
        for (self.target_list.items) |t| {
            if (t.parent_target == target) t.parent_target = null;
            // A page that is gone opened nobody any more (Chrome 160).
            if (t.opener) |*opener| if (opener.eql(target.id.slice())) {
                t.opener = null;
            };
        }
        const context = target.context;
        const strip: ?i64 = if (target.type == .tab) target.strip.window else null;
        self.freeTarget(target);
        if (strip) |window| self.arrange(context.group(), window);
        // Its renderer's last target gone: the renderer ends (GH #196).
        self.retireIfUnused(context);
    }

    /// Devtools thread: `session` is a connection's own session on a target
    /// that is going (removeTarget, before the session is freed). Chrome's
    /// DevToolsHttpHandler does this in DevToolsAgentHostClientImpl::
    /// AgentHostClosed (content/browser/devtools/devtools_http_handler.cc,
    /// BSD-3; the design, not the code): it sends Inspector.detached
    /// {reason: "target_closed"} on the connection, forgets its agent host -
    /// a message that comes later is dropped, never answered - and closes
    /// the connection (ServerWrapper::Close: the TCP end, no WebSocket close
    /// frame). Chrome 157 does exactly that on a closed target's page socket
    /// (tmp/probes/cdp417/result-chrome-1.txt, -2.txt, -3.txt). When the
    /// target's renderer ENDS, it sends Inspector.detached {reason: "Render
    /// process gone."} first, from RenderFrameDevToolsAgentHost::
    /// RenderProcessExited: a tab alone in its process closed (result-chrome-
    /// 2.txt F), a context disposed (result-chrome-3.txt G). A popup that
    /// shares its opener's process gets target_closed alone (result-chrome-
    /// 2.txt E). A Crane renderer is a Browser on a thread of its own, and it
    /// outlives its last tab - the pool gives an idle one the next tab
    /// (placeTab, RendererPool.place), and Browser.releaseIfNoTabLeft keeps
    /// it - so a tab's close ends none and sends target_closed alone; the
    /// Browsers a context's disposal stops (disposeContext, a context the
    /// server made) are renderers that end, and their targets' connections
    /// hear "Render process gone." first. A crashed target's do not (GH
    /// #418): its renderer ended at the crash, which RenderProcessExited
    /// told as Inspector.targetCrashed (its crash branch, InspectorHandler::
    /// TargetCrashed, sends no "Render process gone."), and nothing exits
    /// again when the target closes or its context goes - Chrome 157 sends a
    /// crashed tab's page socket target_closed alone on Target.closeTarget
    /// and on Target.disposeBrowserContext (tmp/oom418-probe/probe3.mjs ->
    /// result-chrome-closed.txt I, J).
    ///
    /// Before this the connection stayed open, pointing at the session freed
    /// next: its next message was dispatched on freed memory (the devtools
    /// thread faulted in dispatch.sendError), and a client that kept such
    /// sockets open leaked a descriptor and two threads per closed target.
    fn endTargetConnection(self: *Server, session: *targets.Session) void {
        const connection = self.connectionById(session.connection_id) orelse return;
        if (connection.implicit_session != session) return;
        const renderer_gone = if (session.target) |t| !t.crashed and (t.context == self.ending_renderer or t.context.group().leaves) else false;
        // Its own command ended its target: after that command's answer.
        if (session == self.running) {
            self.running_ends_connection = renderer_gone;
            return;
        }
        endConnectionOf(session, connection, renderer_gone);
    }

    fn endConnectionOf(session: *targets.Session, connection: *Connection, renderer_gone: bool) void {
        if (renderer_gone) session.emit(protocol.Inspector.detached, .{ .reason = "Render process gone." });
        session.emit(protocol.Inspector.detached, .{ .reason = "target_closed" });
        // Its messages from now on find no session and are dropped
        // (handleMessage), as Chrome's with agent_host_ null.
        connection.implicit_session = null;
        // The writer writes what is queued - the event last; whatever the
        // session's Browser thread still sends is dropped - then shuts the
        // connection, which ends the reader, whose ClosedTask unlists it.
        connection.outbound.finish();
    }

    fn freeTarget(self: *Server, target: *targets.Target) void {
        if (target.crash_tab) |kept| browser_side.CrashKeep.freeTab(self.allocator, kept);
        if (target.relay) |relay| relay.release();
        if (target.pending) |pending| pending.destroy(self.allocator);
        self.allocator.free(target.url);
        self.allocator.free(target.display_url);
        self.allocator.free(target.title);
        target.strip.said.deinit(self.allocator);
        target.waiting.deinit(self.allocator);
        self.allocator.destroy(target);
    }

    /// Whether some session hears of the targets may be another than each context's side has it.
    pub fn updateDiscovered(self: *Server) void {
        const discovered = for (self.sessions.items) |s| {
            if (s.discover != null) break true;
        } else false;
        for (self.contexts.items) |c| c.side.is_discovered.store(discovered and c.unseen == 0, .release);
    }

    /// A target's URL or title changed: targetInfoChanged to the
    /// discoverers (TargetHandler::DevToolsAgentHostChanged).
    fn targetChanged(self: *Server, target: *targets.Target) void {
        for (self.sessions.items) |s| {
            const filter = s.discover orelse continue;
            if (filter.matches(target.type)) s.emit(protocol.Target.targetInfoChanged, .{ .targetInfo = targets.targetNews(target) });
        }
    }

    // ------------------------------------------------------------------
    // Sessions
    // ------------------------------------------------------------------

    /// Attach a new session of `parent`'s connection to `target`, announced
    /// on `parent` (Target.attachedToTarget). `waiting`: reported
    /// waitingForDebugger (a new target under waitForDebuggerOnStart).
    pub fn attach(self: *Server, parent: *targets.Session, target: *targets.Target, waiting: bool) !*targets.Session {
        const session = try self.announce(parent, target, waiting);
        session.by_auto_attach = true;
        self.begin(session, target);
        return session;
    }

    /// Target.setAutoAttach is switched off on `parent`: every session that it
    /// had made there ends, with a detachedFromTarget each, the last first;
    /// one of Target.attachToTarget stays (GitHub #1522).
    pub fn endAutoAttached(self: *Server, parent: *targets.Session) void {
        while (self.lastSessionWhere(parent, sessionAutoAttachedBy)) |session| self.detach(session, true);
    }

    fn sessionAutoAttachedBy(s: *targets.Session, parent: *targets.Session) bool {
        return s.parent == parent and s.by_auto_attach;
    }

    /// `attach` as far as the client's side: the session is there and has been
    /// told of, and nothing is said on it before `begin`.
    pub fn announce(self: *Server, parent: *targets.Session, target: *targets.Target, waiting: bool) !*targets.Session {
        const id = self.freshToken();
        const connection = self.connectionById(parent.connection_id) orelse return error.ConnectionGone;
        const link = try outbound.SessionLink.create(self.allocator, connection.outbound, id.slice());
        errdefer link.release();
        link.is_local = connection.transport == .local;
        const session = try self.allocator.create(targets.Session);
        errdefer self.allocator.destroy(session);
        // What holds is the tab's first navigation, kept on its page target:
        // a session on the tab target waits for its page's hold (vue-e2e
        // protocol log: Puppeteer's tab session, then its
        // runIfWaitingForDebugger - lane cdpr's G1), and so does the page's
        // own (TargetDomain.setAutoAttach).
        const hold = holdOf(target);
        const wait_now = waiting and hold.held;
        session.* = .{
            .id = id,
            .implicit = false,
            .kind = switch (target.type) {
                .page => .page,
                .tab => .tab,
                .browser => .browser,
                .worker, .shared_worker, .service_worker => .worker,
            },
            .connection_id = parent.connection_id,
            .link = link,
            .target = target,
            .parent = parent,
            .waiting = wait_now,
            .server = self,
        };
        try self.sessions.append(self.allocator, session);
        self.noteAttached(target);
        if (session.kind == .worker) if (parent.page) |half| half.link.has_workers.store(true, .release);
        if (wait_now) hold.waiting.append(self.allocator, id) catch {};
        // The event that creates the session goes before anything on it.
        parent.emit(protocol.Target.attachedToTarget, .{
            .sessionId = id.slice(),
            .targetInfo = targets.targetNews(target),
            .waitingForDebugger = wait_now,
        });
        return session;
    }

    /// The other side of a session that was announced: its half on the thread
    /// of its page or worker, which says what it has to say from then on.
    pub fn begin(self: *Server, session: *targets.Session, target: *targets.Target) void {
        if (session.kind == .page) self.attachPage(session, target);
        if (session.kind == .worker) self.attachWorker(session, target);
        self.tellWhoHolds(session);
    }

    /// What `session` hears of the dialogs that are open now (`tellHeld`).
    fn tellWhoHolds(self: *Server, session: *targets.Session) void {
        for (self.target_list.items) |t| if (t.dialog != null and isHeldBy(session, t)) sayHeld(session, t.id.slice());
    }

    /// Whether `session` hears of it, and is on a page that stands while a dialog of `target`, another page of the same thread, is open.
    fn isHeldBy(session: *const targets.Session, target: *const targets.Target) bool {
        const its = session.target orelse return false;
        return session.kind == .page and (session.link.is_local or session.hears_of_crane) and its.context == target.context and its.tab != target.tab;
    }

    /// By the target whose dialog it is; null: it is closed. The MCP server has a word of its own for it.
    fn sayHeld(session: *targets.Session, by: ?[]const u8) void {
        if (session.hears_of_crane) session.emit(crane_webdriver.HeldByDialog, .{ .targetId = by }) else session.emit(document_watch.Held, .{ .by = by });
    }

    /// The dialog of `target` has opened, or has closed: the MCP server and who has enabled Crane's own domain hear it for each other page of that thread, which
    /// answers nothing meanwhile. Chrome's protocol has no word for that, and its clients hear of the dialog on its own page. Said here and not on the thread
    /// itself: that stands before it has taken in a page that came just before the dialog, and hears of none that comes behind it.
    fn tellHeld(self: *Server, target: *const targets.Target) void {
        const by: ?[]const u8 = if (target.dialog != null) target.id.slice() else null;
        for (self.sessions.items) |s| if (isHeldBy(s, target)) sayHeld(s, by);
    }

    /// The browser as a target (GitHub #1548): one, whoever asks. Chrome 160 has one for each client's connection, and one more for each
    /// Target.attachToBrowserTarget, which are the same browser all.
    pub fn browserInfo(self: *const Server) protocol.Target.TargetInfo {
        return .{ .targetId = self.browser_id.slice(), .type = "browser", .title = "", .url = "", .attached = true, .canAccessOpener = false };
    }

    /// Target.attachToBrowserTarget, and
    /// Target.attachToTarget with the browser's id: another browser session on `parent`'s
    /// connection, announced on `parent`.
    pub fn attachBrowserSession(self: *Server, parent: *targets.Session) !*targets.Session {
        const connection = self.connectionById(parent.connection_id) orelse return error.ConnectionGone;
        const id = self.freshToken();
        const link = try outbound.SessionLink.create(self.allocator, connection.outbound, id.slice());
        errdefer link.release();
        link.is_local = connection.transport == .local;
        const session = try self.allocator.create(targets.Session);
        errdefer self.allocator.destroy(session);
        session.* = .{ .id = id, .implicit = false, .kind = .browser, .connection_id = parent.connection_id, .link = link, .parent = parent, .server = self };
        try self.sessions.append(self.allocator, session);
        parent.emit(protocol.Target.attachedToTarget, .{
            .sessionId = id.slice(),
            .targetInfo = self.browserInfo(),
            .waitingForDebugger = false,
        });
        return session;
    }

    /// The connection's own session for /devtools/page/<id>.
    fn attachImplicitPage(self: *Server, connection: *Connection, target: *targets.Target) !void {
        const link = try outbound.SessionLink.create(self.allocator, connection.outbound, "");
        errdefer link.release();
        const session = try self.allocator.create(targets.Session);
        errdefer self.allocator.destroy(session);
        session.* = .{
            .id = self.freshToken(),
            .implicit = true,
            .kind = if (target.type == .page) .page else .worker,
            .connection_id = connection.id,
            .link = link,
            .target = target,
            .server = self,
        };
        try self.sessions.append(self.allocator, session);
        self.noteAttached(target);
        connection.implicit_session = session;
        self.begin(session, target);
    }

    /// A worker session's worker-thread half, attached through the worker's
    /// inspector channel (worker_session.zig). A worker that is ending takes
    /// no attach: its end detaches the session.
    fn attachWorker(self: *Server, session: *targets.Session, target: *targets.Target) void {
        const relay = target.relay orelse return;
        const half = worker_session.WorkerSession.allocate(self.allocator, session.link, relay, session.id) catch return;
        _ = worker_session.AttachTask.post(half);
        session.worker = half;
    }

    fn attachPage(self: *Server, session: *targets.Session, target: *targets.Target) void {
        // A crashed tab has no Browser to attach on: the session has no page
        // half until the tab is reloaded (`reviveTab`), and its commands are
        // answered or wait as Chrome's (`handleCrashed`) - Chrome attaches a
        // session to a crashed tab all the same (probe result-chrome-
        // attach.txt).
        if (target.crashed) {
            // Its own state from now on is kept for the reload (GH #420): a
            // half, not attached, of which nothing is kept yet.
            session.page = self.pageHalf(session, target) catch return;
            return;
        }
        const page = self.pageHalf(session, target) catch return;
        // Its tab not made yet: the attach waits with the target's queue.
        if (target.pending) |pending| {
            pending.queueAttach(self.allocator, session) catch {
                page.discard();
                return;
            };
            session.page = page;
            return;
        }
        browser_side.AttachTask.post(target.context.side, page) catch {
            page.discard();
            return;
        };
        session.page = page;
    }

    /// A page half for `session` on `target`'s tab, not attached, with a
    /// link of its own on the session's connection (GH #420): it notes the
    /// commands sent to the page until their answers pass, and the page's
    /// crash ends it - nothing more of a dead renderer reaches the client -
    /// while the session's own link goes on (`rendererCrashed`).
    fn pageHalf(self: *Server, session: *targets.Session, target: *targets.Target) Allocator.Error!*PageSession {
        const link = try self.halfLink(session);
        // PageSession.allocate takes its own reference.
        defer link.release();
        return PageSession.allocate(self.allocator, link, target.tab, target.id);
    }

    /// A page half's link on `session`'s connection (`pageHalf`). OWNED.
    fn halfLink(self: *Server, session: *targets.Session) Allocator.Error!*outbound.SessionLink {
        const link = try outbound.SessionLink.create(self.allocator, session.link.outbound, session.link.sessionId());
        link.is_local = session.link.is_local;
        link.tracks = true;
        return link;
    }

    /// Detach `session`: its Browser-thread half goes, detachedFromTarget
    /// goes to its parent (`notify`), and the sessions it auto-attached
    /// detach with it.
    pub fn detach(self: *Server, session: *targets.Session, notify: bool) void {
        self.answerAsker(session);
        // Its children first (each found afresh: a child's own children go
        // with it).
        while (self.lastSessionWhere(session, sessionChildOf)) |child| self.detach(child, false);
        // The target's last session going: targetInfoChanged (attached
        // false) to the discoverers, before the detachedFromTarget (Chrome's
        // order in the vue-e2e log, removeTarget).
        if (session.target) |t| {
            t.attached_sessions -|= 1;
            if (t.attached_sessions == 0) self.targetChanged(t);
        }
        // Nothing of its page half reaches the client after its
        // detachedFromTarget: the half's link ends here, before that event is
        // queued, and an answer the half sends later - for a command posted
        // before the detach, which still runs on the Browser's thread ahead
        // of the half's DetachTask - goes nowhere (GH #613). Chrome's
        // DevToolsSession ends on the UI thread with the detach, and a
        // renderer's reply that comes after it finds no session to carry it.
        if (session.page) |page| {
            page.link.end();
            page.gives_up.store(true, .release);
        }
        if (session.target) |t| if (t.dialog != null) browser_side.DialogLeftTask.post(t.context.side, t.tab);
        if (notify) if (session.parent) |parent| {
            // A session on the browser (`attachBrowserSession`) has no target of the list.
            const target = if (session.target) |t| &t.id else &self.browser_id;
            parent.emit(protocol.Target.detachedFromTarget, .{ .sessionId = session.id.slice(), .targetId = target.slice() });
        };
        for (self.sessions.items, 0..) |s, at| if (s == session) {
            _ = self.sessions.orderedRemove(at);
            break;
        };
        if (session.target) |t| {
            if (session.waiting) self.doneWaiting(t, session.id);
        }
        if (session.discover != null) self.updateDiscovered();
        const waited_for_workers = session.auto_attach.enabled or session.discover != null;
        self.releaseSession(session);
        // Ended by its own command: freed once that command is answered
        // (`running`; GH #423).
        if (session == self.running) self.running_detached = true else self.destroySession(session);
        if (waited_for_workers) self.updateWorkerHolds();
    }

    /// Devtools thread, after `session`'s Target or Browser command
    /// (handleMessage): what its command ended (`running`) - its
    /// connection, then the session itself.
    fn finishRunning(self: *Server, session: *targets.Session) void {
        self.running = null;
        if (self.running_ends_connection) |renderer_gone| {
            self.running_ends_connection = null;
            if (self.connectionById(session.connection_id)) |connection| {
                if (connection.implicit_session == session) endConnectionOf(session, connection, renderer_gone);
            }
        }
        if (self.running_detached) {
            self.running_detached = false;
            self.running_halves.letGo();
            self.destroySession(session);
        }
    }

    /// Whether each session on `page` has sessions on workers, for its page half (`SessionLink.has_workers`).
    fn noteWorkers(self: *Server, page: *const targets.Target) void {
        for (self.sessions.items) |s| if (s.target == page) if (s.page) |half| {
            half.link.has_workers.store(self.lastSessionWhere(s, sessionChildOf) != null, .release);
        };
    }

    /// A session attached to `target`: its first makes it `attached`, which
    /// the discoverers hear (targetInfoChanged) before the attachedToTarget
    /// (Chrome: TargetHandler::DevToolsAgentHostAttached; the vue-e2e log's
    /// targetInfoChanged attached:true, then attachedToTarget).
    fn noteAttached(self: *Server, target: *targets.Target) void {
        target.attached_sessions += 1;
        if (target.attached_sessions == 1) self.targetChanged(target);
    }

    /// The target whose `held` and `waiting` decide a session's wait on
    /// `target`: the tab's page target for a tab target (the hold is the
    /// tab's first navigation, kept on its page), else `target`. A tab whose
    /// page is gone holds nothing.
    fn holdOf(target: *targets.Target) *targets.Target {
        if (target.type == .tab) return target.partner orelse target;
        return target;
    }

    /// Devtools thread: count, for each Browser's door, the sessions that
    /// will wait for a new worker (Target.setAutoAttach with
    /// waitForDebuggerOnStart and a filter that takes it) - a dedicated
    /// worker's per tab, through its page's sessions and its owner worker's;
    /// shared and service workers' through browser sessions. A worker reads
    /// them as its script is about to run (WorkerRelay `starting`; ruling
    /// cdpworker1-5, option a).
    ///
    /// Each session is looked at once, and a page's process hears what is new to
    /// it: a tab that opens is nothing to the thousand that are there.
    pub fn updateWorkerHolds(self: *Server) void {
        var arena_state: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const Tabs = std.ArrayListUnmanaged(worker_relay.WorkerDoor.TabWaiters);
        const Origins = std.ArrayListUnmanaged([]const u8);
        // Of the renderers that have somebody who waits.
        var tabs: std.AutoArrayHashMapUnmanaged(*targets.Context, Tabs) = .empty;
        var origins: std.AutoArrayHashMapUnmanaged(*targets.Context, Origins) = .empty;
        var shared: u32 = 0;
        var service: u32 = 0;
        var hears_service = false;
        // (No memory: a worker starts unheld, and its client is told so.)
        for (self.sessions.items) |s| {
            if (s.discover) |filter| hears_service = hears_service or filter.matches(.service_worker);
            if (!s.auto_attach.enabled) continue;
            if (s.kind == .browser and s.target == null) hears_service = hears_service or s.auto_attach.filter.matches(.service_worker);
            if (!s.auto_attach.wait_for_debugger) continue;
            switch (s.kind) {
                .browser => if (s.target == null) {
                    if (s.auto_attach.filter.matches(.shared_worker)) shared += 1;
                    if (s.auto_attach.filter.matches(.service_worker)) service += 1;
                },
                .page, .worker => if (s.target) |t| {
                    if (s.auto_attach.filter.matches(.worker)) if (tabs.getOrPutValue(arena, t.context, .empty)) |at| {
                        at.value_ptr.append(arena, .{ .tab = t.tab, .count = 1 }) catch {};
                    } else |_| {};
                    // A page session waits for its origin's service
                    // workers too (pageHasOriginOf).
                    if (s.kind == .page and s.auto_attach.filter.matches(.service_worker)) if (worker_relay.originOf(t.url)) |origin| {
                        if (origins.getOrPutValue(arena, t.context, .empty)) |at| at.value_ptr.append(arena, origin) catch {} else |_| {}
                    };
                },
                .tab => {},
            }
        }
        for (self.contexts.items) |c| {
            if (c.disposed or c.unseen != 0) continue;
            var its: Origins = origins.get(c) orelse .empty;
            // Those of the pages of all processes, for one of the workers.
            if (c.workers != 0) for (origins.keys(), origins.values()) |other, of| {
                if (other != c and other.group() == c.group()) its.appendSlice(arena, of.items) catch {};
            };
            const waiters: worker_relay.WorkerDoor.Waiters = .{ .tabs = if (tabs.get(c)) |of| of.items else &.{}, .shared = shared, .service = service, .hears_service = hears_service, .origins = its.items };
            c.door.setWaiters(waiters);
            if (c.side.remote) |remote| remote.tellWaiters(waiters);
        }
    }

    /// The pages that have processes of their own hear what `session`, of the browser target, holds of their
    /// requests (`browser_fetch`) from here on.
    pub fn tellHolds(self: *Server, session: *targets.Session) void {
        for (self.contexts.items) |c| if (!c.disposed and c.unseen == 0) if (c.side.remote) |remote| self.tellHoldsTo(remote, session);
    }

    fn tellHoldsTo(self: *Server, remote: *RemoteRenderer, session: *targets.Session) void {
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        remote.holdFor(session, session.link, fetch_interception.browserFetchCopy(self.browser_fetch, session, arena.allocator()) catch return);
    }

    /// And one that has just started, of each such session, in the order in which they began to.
    fn tellAllHolds(self: *Server, remote: *RemoteRenderer) void {
        var n: usize = 0;
        while (fetch_interception.browserSessionAt(self.browser_fetch, n)) |session| : (n += 1) self.tellHoldsTo(remote, @ptrCast(@alignCast(@constCast(session))));
    }

    /// The process that holds the request which `command`, one of Fetch's, is about, for a session of the
    /// browser target.
    fn remoteHolding(self: *Server, session: *const targets.Session, command: *const json_rpc.Command) ?ipc.Only(*RemoteRenderer) {
        if (command.params != .object) return null;
        const given = command.params.object.get("requestId") orelse return null;
        const id = if (given == .string) fetch_interception.parseId(given.string) orelse return null else return null;
        // (One that went with its worker is answered here, whether its process is there or not.)
        if (self.browser_fetch.wasAborted(session, id.job)) return null;
        for (self.contexts.items) |c| if (!c.disposed) if (c.side.remote) |remote| if (remote.gave(id.job)) return remote;
        return null;
    }

    fn freeSession(self: *Server, session: *targets.Session) void {
        self.releaseSession(session);
        self.destroySession(session);
    }

    /// What a detached session holds on its target and Browser goes - while
    /// its target still stands (detach runs before removeTarget frees it).
    fn releaseSession(self: *Server, session: *targets.Session) void {
        permissions_domain.sessionEnded(self, session);
        downloads_domain.sessionEnded(self, session);
        service_workers_domain.sessionEnded(session);
        tracing.sessionEnded(self, session);
        if (session.kind == .page) if (session.target) |t| if (networkOf(t.context)) |network| network_domain.letTheBrowserGo(network, @intFromPtr(session));
        // A browser session's Fetch goes with it (F3c2c): its entry first,
        // then what it holds in every context's workers goes on as it was
        // (Chrome's interceptor Detach).
        if (session.kind == .browser and fetch_interception.browserEnabled(self.browser_fetch, session)) {
            // Door by door, so nothing is allocated here: the first call
            // removes the entry, each one lets go in its door's workers.
            fetch_interception.disableBrowser(self.browser_fetch, &.{}, &.{}, session);
            for (self.contexts.items) |c| fetch_interception.disableBrowser(self.browser_fetch, &[_]*worker_relay.WorkerDoor{c.door}, &[_]*BrowserSide{c.side}, session);
            self.tellHolds(session);
        }
        // A worker session's half detaches on its worker's thread, after the
        // session's own tasks (one channel); the task takes the devtools
        // thread's reference. What it holds goes on first, here: the
        // worker's thread may be waiting in a held importScripts (F3c2a).
        // Ended by its own command (`running`): what ends its link waits for
        // the command's answer (finishRunning).
        const halves_wait = session == self.running;
        if (session.worker) |half| {
            worker_fetch_observer.disable(half);
            if (halves_wait) self.running_halves.worker = half else worker_session.DetachTask.post(half);
        }
        session.worker = null;
        if (session.page) |page| {
            if (session.target) |t| {
                if (t.pending) |pending| {
                    // Its tab not made yet: its attach never went, and
                    // neither did anything it sent.
                    pending.forget(self.allocator, session);
                    if (halves_wait) self.running_halves.page = .{ .page = page, .side = null } else page.discard();
                } else {
                    // A detach lets go of what the session holds (Chrome's
                    // interceptor Detach): its patterns go first, so nothing
                    // more is held for it, then its dedicated workers' holds
                    // (F3c2b) and a blocking fetch's hold of its page here,
                    // as the thread that made it waits in it. Its end on the
                    // Browser's thread lets go of the rest.
                    fetch_interception.disablePage(t.context.side, page);
                    fetch_interception.release(t.context.side, page, .blocking);
                    // The side stands until the server stops (freeContext), and
                    // finishRunning may post to it, where its Browser stands
                    // (uninstallSide).
                    if (halves_wait) self.running_halves.page = .{ .page = page, .side = t.context.side } else browser_side.DetachTask.post(t.context.side, page);
                }
            } else if (halves_wait) {
                self.running_halves.page = .{ .page = page, .side = null };
            } else page.discard();
            session.page = null;
        }
    }

    /// `running`'s halves, let go after its command's answer.
    const RunningHalves = struct {
        /// A page half: discarded (`side` null: never attached), detached on its
        /// Browser's thread, or - its Browser ends (`Ending`, which frees it) -
        /// no more than silent.
        page: ?struct { page: *PageSession, side: ?*BrowserSide, ends: bool = false } = null,
        worker: ?*worker_session.WorkerSession = null,

        fn letGo(self: *RunningHalves) void {
            if (self.worker) |half| worker_session.DetachTask.post(half);
            if (self.page) |p| {
                if (p.ends) p.page.link.end() else if (p.side) |side| browser_side.DetachTask.post(side, p.page) else p.page.discard();
            }
            self.* = .{};
        }
    };

    /// The session's own memory and its link: it reads nothing of its
    /// target, which may be freed by now (`finishRunning`).
    fn destroySession(self: *Server, session: *targets.Session) void {
        // No connection keeps pointing at it (GH #423): a target's
        // connection was ended before (endTargetConnection), and a
        // connection's own end clears it too.
        if (session.implicit) if (self.connectionById(session.connection_id)) |c| {
            if (c.implicit_session == session) c.implicit_session = null;
        };
        session.link.end();
        session.link.release();
        // What it waited on for its crashed tab's reload: never answered
        // (Chrome 157: result-chrome-flat-detach.txt, -close.txt).
        session.crash_held.deinit(self.allocator);
        if (session.discover) |*f| f.deinit(self.allocator);
        session.auto_attach.filter.deinit(self.allocator);
        self.allocator.destroy(session);
    }

    pub fn findSession(self: *Server, connection_id: u32, id: []const u8) ?*targets.Session {
        for (self.sessions.items) |s| {
            if (s.connection_id == connection_id and !s.implicit and s.id.eql(id)) return s;
        }
        return null;
    }

    /// One of `target`'s waiting sessions has run: at zero, the tab's hold
    /// is released (life1's `release`, through the host's releaseTab).
    /// `target` may be the tab target: its waiting is its page's (`holdOf`),
    /// on runIfWaitingForDebugger and on detach alike.
    pub fn doneWaiting(self: *Server, target: *targets.Target, session_id: ids.Token) void {
        _ = self;
        const hold = holdOf(target);
        for (hold.waiting.items, 0..) |w, at| if (std.mem.eql(u8, &w.text, &session_id.text)) {
            _ = hold.waiting.swapRemove(at);
            break;
        };
        if (hold.waiting.items.len == 0) letGo(hold);
    }

    /// `hold`, for which no session waits, is released, if it is held.
    fn letGo(hold: *targets.Target) void {
        if (!hold.held) return;
        hold.held = false;
        // A worker's hold is its script's start (worker_relay.zig); a
        // tab's, its first navigation.
        if (hold.relay) |relay| return relay.releaseHold();
        ReleaseTask.post(hold);
    }

    // ------------------------------------------------------------------
    // Connections
    // ------------------------------------------------------------------

    fn connectionById(self: *Server, id: u32) ?*Connection {
        for (self.connections.items) |c| if (c.id == id) return c;
        return null;
    }

    /// Any thread before the devtools thread starts, else the acceptor: a
    /// connection and its threads.
    fn openConnection(self: *Server, transport: Connection.Transport) !void {
        const connection = try Connection.create(self, transport);
        // The devtools thread lists it; until then it is the reader's.
        // A refused post drops the task, which shuts the connection and
        // releases the task's reference.
        if (!self.postTask(AddConnection, .{ .connection = connection.retain() })) {
            connection.release();
            return error.Stopping;
        }
        connection.startThreads() catch |err| {
            connection.shutdown();
            connection.release();
            return err;
        };
        connection.release();
    }

    /// Any thread: an in-process client's connection (Crane's MCP server,
    /// lane mcp1, design tmp/plans/mcp1-design.md 2.1): a browser session as
    /// a pipe's is, with no transport - the client sends through
    /// `LocalLink.send` and reads the connection's outbound itself. One
    /// implementation of each behaviour: the MCP tools speak CDP to the same
    /// handlers every client reaches.
    pub fn openLocal(self: *Server) !*LocalLink {
        const connection = try Connection.create(self, .local);
        const link = self.allocator.create(LocalLink) catch |err| {
            connection.release();
            return err;
        };
        // Listed open before the devtools thread can see it (`stop` refuses
        // to free the server under it), until `LocalLink.close`.
        self.noteLocalLink(connection.id) catch |err| {
            connection.release();
            self.allocator.destroy(link);
            return err;
        };
        // The link holds the creation's reference; the devtools thread's
        // list, the task's.
        link.* = .{ .connection = connection, .allocator = self.allocator };
        if (!self.postTask(AddConnection, .{ .connection = connection.retain() })) {
            // The refused task dropped its reference.
            self.forgetLocalLink(connection.id);
            connection.release();
            self.allocator.destroy(link);
            return error.Stopping;
        }
        return link;
    }

    fn noteLocalLink(self: *Server, id: u32) Allocator.Error!void {
        std.Io.Threaded.mutexLockUncancelable(&self.local_links_lock);
        defer std.Io.Threaded.mutexUnlock(&self.local_links_lock);
        try self.local_links.append(self.allocator, id);
    }

    fn forgetLocalLink(self: *Server, id: u32) void {
        std.Io.Threaded.mutexLockUncancelable(&self.local_links_lock);
        defer std.Io.Threaded.mutexUnlock(&self.local_links_lock);
        for (self.local_links.items, 0..) |open, i| if (open == id) {
            _ = self.local_links.swapRemove(i);
            return;
        };
    }

    fn acceptorMain(context: ?*anyopaque) callconv(.c) void {
        const self: *Server = @ptrCast(@alignCast(context.?));
        const listener = self.listener.?;
        const wake = self.accept_wake.?;
        while (!self.stopping.load(.acquire)) {
            _ = self.accept_waits.fetchAdd(1, .monotonic);
            // Null: the server's stop woke the wait.
            const stream = platform.devtoolsAccept(listener, wake) catch |err| {
                log.warn("devtools: accept failed: {t}", .{err});
                platform.sleepThread(accept_retry_ms * std.time.ns_per_ms);
                continue;
            } orelse continue;
            self.openConnection(.{ .socket = stream }) catch |err| {
                log.warn("devtools: a connection could not start: {t}", .{err});
            };
        }
    }

    /// Devtools thread: a connection ended. Its sessions detach, and the
    /// contexts it made with disposeOnDetach are disposed.
    fn connectionClosed(self: *Server, connection: *Connection) void {
        self.letGoOf(connection);
        connection.outbound.close();
        connection.shutdown();
        for (self.connections.items, 0..) |c, at| if (c == connection) {
            _ = self.connections.orderedRemove(at);
            connection.release();
            break;
        };
        // Chrome: the pipe's end ends the browser (DevToolsPipeHandler's
        // read thread reaching EOF shuts it down).
        if (connection.transport == .pipe) self.sayFarewell(null, null);
    }

    /// What `connection` has of the browser ends: its sessions, and with them
    /// their breakpoints and the requests they hold, and the contexts that are
    /// disposed with it. Nothing that comes from it is heard any more
    /// (`handleMessage`).
    fn letGoOf(self: *Server, connection: *Connection) void {
        while (self.lastSessionWhere(connection.id, sessionOfConnection)) |s| self.detach(s, false);
        for (self.contexts.items) |c| {
            if (c.dispose_with == connection.id) self.sayFarewell(c, null);
        }
        connection.implicit_session = null;
        self.updatePopupHolds();
    }

    /// Devtools thread: `connection`'s client has stopped reading, and what
    /// waited for it is gone (outbound.zig). The browser, its pages and its
    /// other clients go on without it. The connection itself stays until the
    /// client ends it or reads again: a WebSocket's is told why then, a pipe's
    /// finds its end. The browser ends when a pipe's client closes it, as ever.
    ///
    /// Chrome 160 keeps every message for a pipe's client, without any end
    /// (3.4 GB after ten seconds of a page that logs), and drops a WebSocket's.
    fn connectionOverrun(self: *Server, connection: *Connection) void {
        log.warn("devtools: a client does not read what it is sent, and over {d} MB wait for it: its connection is over", .{self.options.unread_limit >> 20});
        self.letGoOf(connection);
    }

    // ------------------------------------------------------------------
    // HTTP, on the devtools thread
    // ------------------------------------------------------------------

    fn handleHttp(self: *Server, connection: *Connection, request: *const OwnedRequest) void {
        // devtools_http_handler.cc: refuse a Host that is not an IP or
        // localhost (500), before anything else.
        if (!http.hostIsSafe(request.host)) return self.respond(connection, 500, http.text_type, http.host_refused_message);
        const path = request.path;
        if (request.upgrade) return self.handleUpgrade(connection, request);
        if (eqlPath(path, "/json/version")) {
            const body = self.versionJson() catch return self.respond(connection, 500, http.text_type, "");
            defer self.allocator.free(body);
            return self.respond(connection, 200, http.json_type, body);
        }
        if (eqlPath(path, "/json") or eqlPath(path, "/json/list")) {
            const body = self.listJson(request.host) catch return self.respond(connection, 500, http.text_type, "");
            defer self.allocator.free(body);
            return self.respond(connection, 200, http.json_type, body);
        }
        if (eqlPath(path, "/json/protocol")) {
            const body = protocolJson(self.allocator) catch return self.respond(connection, 500, http.text_type, "");
            defer self.allocator.free(body);
            return self.respond(connection, 200, http.json_type, body);
        }
        // /json/new, /json/activate, /json/close: CDP part 2.
        self.respond(connection, 404, http.text_type, "Unknown command");
    }

    fn handleUpgrade(self: *Server, connection: *Connection, request: *const OwnedRequest) void {
        if (request.origin) |origin| if (!http.originAllowed(origin, self.options.allowed_origins)) {
            const message = http.originRefusedMessage(self.allocator, origin) catch return self.respond(connection, 403, http.text_type, "");
            defer self.allocator.free(message);
            return self.respond(connection, 403, http.text_type, message);
        };
        // RFC 6455 4.2.1: version 13 and a valid key, or 400 (4.2.2: a
        // Sec-WebSocket-Version header with the supported versions).
        const key = request.ws_key orelse return self.respond(connection, 400, http.text_type, "");
        if (!ws.validKey(key) or !std.mem.eql(u8, request.ws_version orelse "", "13")) return self.respond(connection, 400, http.text_type, "");

        const browser_prefix = "/devtools/browser/";
        const page_prefix = "/devtools/page/";
        var page_target: ?*targets.Target = null;
        if (std.mem.startsWith(u8, request.path, browser_prefix)) {
            if (!self.browser_id.eql(request.path[browser_prefix.len..])) return self.respond(connection, 404, http.text_type, "");
        } else if (std.mem.startsWith(u8, request.path, page_prefix)) {
            page_target = self.findTarget(request.path[page_prefix.len..]) orelse return self.respond(connection, 404, http.text_type, "");
            // A page, or a worker (/json/list names each one's socket, as
            // Chrome's: ruling cdpworker1-11).
            switch (page_target.?.type) {
                .page, .worker, .shared_worker, .service_worker => {},
                .browser, .tab => return self.respond(connection, 404, http.text_type, ""),
            }
        } else return self.respond(connection, 404, http.text_type, "");

        const accept = ws.handshakeResponse(self.allocator, key) catch return;
        connection.outbound.pushRaw(accept);
        connection.mode.store(.websocket, .release);
        if (page_target) |target| {
            self.attachImplicitPage(connection, target) catch {};
        } else {
            self.makeBrowserSession(connection) catch {};
        }
    }

    fn makeBrowserSession(self: *Server, connection: *Connection) !void {
        const link = try outbound.SessionLink.create(self.allocator, connection.outbound, "");
        errdefer link.release();
        link.is_local = connection.transport == .local;
        const session = try self.allocator.create(targets.Session);
        errdefer self.allocator.destroy(session);
        session.* = .{ .id = self.freshToken(), .implicit = true, .kind = .browser, .connection_id = connection.id, .link = link, .server = self };
        try self.sessions.append(self.allocator, session);
        connection.implicit_session = session;
    }

    fn respond(self: *Server, connection: *Connection, status: u16, content_type: []const u8, body: []const u8) void {
        const bytes = http.response(self.allocator, status, content_type, body) catch return;
        connection.outbound.pushRaw(bytes);
        connection.outbound.finish();
    }

    /// /json/version (devtools_http_handler.cc kVersion fields).
    fn versionJson(self: *Server) ![]u8 {
        var url_buffer: [160]u8 = undefined;
        const Version = struct {
            Browser: []const u8,
            @"Protocol-Version": []const u8,
            @"User-Agent": []const u8,
            @"V8-Version": []const u8,
            webSocketDebuggerUrl: []const u8,
        };
        return std.json.Stringify.valueAlloc(self.allocator, Version{
            .Browser = self.options.product,
            .@"Protocol-Version" = protocol.protocol_version,
            .@"User-Agent" = self.options.user_agent,
            .@"V8-Version" = self.options.js_version,
            .webSocketDebuggerUrl = self.browserUrl(&url_buffer),
        }, .{ .whitespace = .indent_3 });
    }

    /// /json/list: the page targets (devtools_http_handler.cc
    /// SerializeDescriptor; its keys come in base::Value::Dict's sorted
    /// order). Both URLs name the host the request was sent to, as Chrome's
    /// do (its Host header; 127.0.0.1 and the port without one), and
    /// devtoolsFrontendUrl is Chrome's GetFrontendURLInternal with no
    /// bundled front end: kRemoteUrlPattern at the Chromium revision of the
    /// pinned protocol's Chrome (`frontend_revision`), so chrome://inspect
    /// and a browser open DevTools of that revision on this target. Crane
    /// writes the URL and never fetches it.
    fn listJson(self: *Server, request_host: ?[]const u8) ![]u8 {
        const Entry = struct {
            description: []const u8 = "",
            devtoolsFrontendUrl: []const u8,
            id: []const u8,
            parentId: ?[]const u8 = null,
            title: []const u8,
            type: []const u8,
            url: []const u8,
            webSocketDebuggerUrl: []const u8,
        };
        var host_buffer: [64]u8 = undefined;
        const host = if (request_host != null and request_host.?.len != 0) request_host.? else try std.fmt.bufPrint(&host_buffer, "127.0.0.1:{d}", .{self.port});
        var entries: std.ArrayList(Entry) = .empty;
        defer entries.deinit(self.allocator);
        var urls: std.ArrayList([]u8) = .empty;
        defer {
            for (urls.items) |u| self.allocator.free(u);
            urls.deinit(self.allocator);
        }
        for (self.target_list.items) |t| {
            // Pages and workers (Chrome 157 lists every worker kind, a
            // dedicated worker with its parentId: tmp/probes/cdpworker1/
            // result-chrome-3.txt; ruling cdpworker1-11). Chrome's front end
            // for a shared or service worker is worker_app.html.
            const app = switch (t.type) {
                .page, .worker => "inspector.html",
                .shared_worker, .service_worker => "worker_app.html",
                .browser, .tab => continue,
            };
            const ws_url = try std.fmt.allocPrint(self.allocator, "ws://{s}/devtools/page/{s}", .{ host, t.id.slice() });
            try urls.append(self.allocator, ws_url);
            // GetFrontendURLInternal: "<frontend>?ws=<host>/devtools/page/<id>".
            const frontend_url = try std.fmt.allocPrint(self.allocator, "https://chrome-devtools-frontend.appspot.com/serve_rev/@{s}/{s}?ws={s}/devtools/page/{s}", .{ frontend_revision, app, host, t.id.slice() });
            try urls.append(self.allocator, frontend_url);
            try entries.append(self.allocator, .{
                .devtoolsFrontendUrl = frontend_url,
                .id = t.id.slice(),
                .parentId = if (t.parent_id) |*p| p.slice() else null,
                .title = if (t.type == .page) (if (t.title.len != 0) t.title else t.display_url) else targets.shownTitle(t),
                .type = t.type.name(),
                .url = t.url,
                .webSocketDebuggerUrl = ws_url,
            });
        }
        return std.json.Stringify.valueAlloc(self.allocator, entries.items, .{ .whitespace = .indent_3, .emit_null_optional_fields = false });
    }

    // ------------------------------------------------------------------
    // Messages, on the devtools thread
    // ------------------------------------------------------------------

    fn handleMessage(self: *Server, connection: *Connection, raw: []const u8) void {
        var room: [json_rpc.message_room]u8 = undefined;
        var first: std.heap.BufferFirstAllocator = .init(&room, self.allocator);
        var arena_state = std.heap.ArenaAllocator.init(first.allocator());
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const fallback_link = if (connection.implicit_session) |s| s.link else return;
        const parsed = json_rpc.parse(arena, raw) catch return;
        const command = switch (parsed) {
            .failure => |f| {
                const link = if (f.session_id.len != 0) (if (self.findSession(connection.id, f.session_id)) |s| s.link else fallback_link) else fallback_link;
                return dispatch.sendError(link, f.id, @backingInt(f.code), f.message, null);
            },
            .command => |c| c,
        };
        const session = if (command.session_id.len == 0)
            connection.implicit_session.?
        else
            self.findSession(connection.id, command.session_id) orelse {
                // DevToolsSession: "Session with given id not found."
                return dispatch.sendError(fallback_link, command.id, @backingInt(json_rpc.Code.session_not_found), "Session with given id not found.", null);
            };
        const dot = std.mem.indexOfScalar(u8, command.method, '.') orelse command.method.len;
        const domain = command.method[0..dot];
        // A page session's Memory.simulatePressureNotification too: Chrome's
        // MemoryHandler answers it in the browser process for a frame's
        // session as for the browser's (domains/memory.zig).
        // A page session's Storage cookie commands too: Chrome's
        // StorageHandler answers them in the browser process, for the
        // default browser context (domains/storage.zig).
        // What is about a thing that the page's thread may stand in, or that only its process has -
        // a request that the session held, a stream - is answered there at once, where
        // the page is a process of its own (renderer_process.zig AtOnce; GitHub #691).
        if (session.kind == .page and ((std.mem.eql(u8, domain, "IO") and !isOfATrace(session, &command)) or fetch_interception.isDevtoolsThreadCommand(command.method))) {
            if (session.target) |t| if (t.context.side.remote) |remote| if (t.pending == null and !t.crashed) {
                remote.grantCookies(fetch_domain.cookiesSetBy(arena, command.params));
                return self.sayToPage(session, &command, .at_once, raw);
            };
        }
        if (session.kind == .browser and fetch_interception.isDevtoolsThreadCommand(command.method)) if (self.remoteHolding(session, &command)) |remote| {
            remote.grantCookies(fetch_domain.cookiesSetBy(arena, command.params));
            if (remote.decideFor(session, command.id, raw)) return;
        };
        const devtools_side = std.mem.eql(u8, domain, "Target") or std.mem.eql(u8, domain, "Browser") or
            session.kind == .browser or session.kind == .tab or
            (session.kind == .page and (std.mem.eql(u8, domain, "IO") or std.mem.eql(u8, domain, "Tracing") or screens_domain.has(command.method) or memory_domain.answeredOnDevtoolsThread(command.method) or storage_domain.answeredOnDevtoolsThread(command.method) or service_workers_domain.takes(command.method)));
        if (devtools_side) {
            // A command may end its own session (`running`).
            self.running = session;
            dispatch.dispatch(browser_target.Handlers, session, arena, &command);
            self.finishRunning(session);
            return;
        }
        // A worker session's message: to its worker's thread, through its
        // inspector channel. A worker that is ending takes none: its detach
        // follows, the message unanswered (Chrome drops what a closing
        // agent was sent).
        if (session.kind == .worker) {
            const half = session.worker orelse return;
            // What a worker's session has not is refused without the worker, whose script may run on and on.
            if (!std.mem.eql(u8, domain, "Fetch") and !dispatch.handles(worker_session.Handlers, command.method)) return dispatch.sendNotFound(session.link, &command);
            // The script that it runs now ends, as a page's does (GitHub #2210).
            if (std.mem.eql(u8, command.method, protocol.Runtime.terminateExecution.method)) {
                half.relay.endScript();
                const reply: dispatch.Reply(protocol.Runtime.terminateExecution) = .{ .link = session.link.retain(), .id = command.id };
                return reply.ok(.{});
            }
            // Its answer is awaited, where another process has the worker (RemoteRenderer.attachWorker).
            _ = half.link.expect(command.id);
            // Fetch on a shared or service worker's session: answered here,
            // as Chrome's browser-side FetchHandler answers it for every
            // target - a detach or a disable takes effect while the worker's
            // thread waits in a held request (F3c2a). A dedicated worker's
            // session has no Fetch domain: its worker answers "'Fetch.x'
            // wasn't found" (ruling cdpworker1-9, amended).
            if (std.mem.eql(u8, domain, "Fetch") and half.relay.kind != .dedicated) {
                if (half.relay.remote) |remote| {
                    remote.grantCookies(fetch_domain.cookiesSetBy(arena, command.params));
                    _ = remote.workerMessage(half, .at_once, raw);
                    return;
                }
                return dispatch.dispatch(FetchWorkerHandlers, session, arena, &command);
            }
            _ = worker_session.MessageTask.post(half, if (held_commands.goesBesideScripts(command.method)) .beside_scripts else .in_order, raw);
            return;
        }
        // The cookies of a page that has a process of its own are its browser context's,
        // and those are here (GitHub #691): Chrome's NetworkHandler answers
        // these in the browser's process too. What script may not see of them never
        // goes to the page's.
        if (session.kind == .page) if (session.target) |t| if (cookiesOf(t.context)) |jar| {
            if (network_domain.isOfCookies(&command) and network_domain.answerWithJar(session.link, jar, arena, &command, t.url)) return;
        };
        // And the addresses that the page is kept away from, for what is fetched for no page.
        if (session.kind == .page and std.mem.eql(u8, domain, "Network")) if (session.target) |t| if (t.context.side.remote != null) if (networkOf(t.context)) |network| {
            network_domain.holdTheBrowserTo(network, @intFromPtr(session), arena, &command);
        };
        // A crashed tab (GH #418, #420): its renderer is gone, and its
        // commands are answered as Chrome's browser answers them with no
        // renderer, or wait for the tab's reload (`handleCrashed`).
        if (session.kind == .page) if (session.target) |t| if (t.crashed) {
            if (self.handleCrashed(session, t, &command, raw)) return;
        };
        // Page.handleJavaScriptDialog: answered here, by completing the
        // dialog the Browser thread waits in - Chrome's browser process
        // answers it (content/browser/devtools/protocol/page_handler.cc
        // PageHandler::HandleJavaScriptDialog) while the renderer is blocked
        // on the dialog; the session's other messages wait for the dialog
        // to close (host_bridge.postSessionMessage queues them).
        if (std.mem.eql(u8, command.method, protocol.Page.handleJavaScriptDialog.method)) {
            return self.answerDialog(session, arena, &command);
        }
        // The Fetch commands that answer a held request: answered here, as
        // Chrome's browser-side FetchHandler answers them while the
        // renderer may be blocked in a synchronous fetch the request
        // belongs to (fetch_interception.zig).
        if (fetch_interception.isDevtoolsThreadCommand(command.method)) {
            return dispatch.dispatch(FetchDevtoolsHandlers, session, arena, &command);
        }
        // Fetch.disable: the session's blocking holds are let go here first
        // (the Browser thread may be waiting in one), and its dedicated
        // workers' holds (F3c2b: a worker's thread may wait in one while the
        // Browser's is busy); the message then disables the patterns on the
        // Browser thread, and lets go of what was held meanwhile.
        if (std.mem.eql(u8, command.method, protocol.Fetch.disable.method)) {
            if (session.page) |page| if (session.target) |t| {
                if (t.context.side.remote != null and t.pending == null) return self.sayToPage(session, &command, .lets_go, raw);
                fetch_interception.release(t.context.side, page, .blocking);
                fetch_interception.letGoWorkerHolds(t.context.side, page);
            };
        }
        // Which certificates the network takes, what its cache keeps and where a download goes
        // is for the process to say that has it (GitHub #691). Chrome's SecurityHandler,
        // NetworkHandler and PageHandler are in the browser's for every page.
        if (session.kind == .page and SharedDevtoolsHandlers.has(command.method)) {
            if (session.target) |t| if (t.context.side.remote != null) return dispatch.dispatch(SharedDevtoolsHandlers, session, arena, &command);
        }
        // Runtime.terminateExecution: answered here, as Chrome sends it on
        // the IO thread to a renderer whose script may never return; it
        // stops the tab's running script (domains/runtime.zig; GH #130).
        if (session.kind == .page and std.mem.eql(u8, command.method, protocol.Runtime.terminateExecution.method)) {
            if (session.target) |t| self.watchAbort(t.context, t.tab);
            return dispatch.dispatch(RuntimeDevtoolsHandlers, session, arena, &command);
        }
        // Page.crash: the page's process ends, wherever its threads stand (GitHub #1308). It is never
        // answered, as in Chrome, which has the renderer's thread that reads do it: the command
        // waits for the tab's reload with whatever else was asked of the page. A page in this process
        // takes along the tabs whose Browser is its own, as it does at its memory limit.
        if (session.kind == .page and std.mem.eql(u8, command.method, protocol.Page.crash.method)) {
            if (session.target) |t| if (t.pending == null and session.page != null) {
                _ = session.page.?.link.expect(command.id);
                if (t.context.side.remote) |remote| return remote.crash();
                return t.context.host.crashPages(.by_command);
            };
        }
        // Crane's own domain: this thread says of a page that stands, and the page the rest, which answers.
        if (session.kind == .page) if (crane_webdriver.enables(command.method)) |is_on| {
            const is_new = is_on and !session.hears_of_crane;
            session.hears_of_crane = is_on;
            if (is_new) self.tellWhoHolds(session);
        };
        // The cookies and the permissions of a page that has a process are the browser's.
        if (session.kind == .page and (std.mem.eql(u8, command.method, crane_webdriver.method) or std.mem.eql(u8, command.method, crane_webdriver.bidi_method))) if (session.target) |t| if (t.pending == null and !t.crashed) if (t.context.side.remote) |remote| if (session.page) |page| {
            if (remote.webDriverCommand(arena, page, &command) catch |err| switch (err) {
                error.BrowserGone => return pageIsGone(session, command.id),
                error.OutOfMemory => return dispatch.sendError(session.link, command.id, @backingInt(json_rpc.Code.internal_error), "Out of memory", null),
            }) return;
        };
        // What nothing here takes is refused without the page, which may stand in a dialog.
        if (session.kind == .page and !dispatch.handles(page_domains.Handlers, command.method)) return dispatch.sendNotFound(session.link, &command);
        // Input for a tab whose own dialog is open.
        if (session.kind == .page and held_commands.isInputOfADialog(command.method)) {
            if (session.target) |t| if (t.dialog != null) {
                if (!dispatch.paramsDecode(page_domains.Handlers, arena, &command)) return dispatch.sendError(session.link, command.id, @backingInt(json_rpc.Code.invalid_params), "Invalid parameters", null);
                const reply: dispatch.Reply(protocol.Inspector.disable) = .{ .link = session.link.retain(), .id = command.id };
                return reply.okRaw("{}");
            };
        }
        // Page.getNavigationHistory of a page that has a process: the browser has its tab's history, and
        // Chrome's answers this one from it too (PageHandler::GetNavigationHistory), whatever the
        // page does.
        if (session.kind == .page and std.mem.eql(u8, command.method, protocol.Page.getNavigationHistory.method)) {
            if (session.target) |t| if (t.pending == null and !t.crashed) if (t.context.side.remote) |remote| {
                if (remote.navigationHistory(t.tab, arena)) |listed| if (historyResult(arena, listed.entries, listed.current)) |result| {
                    const reply: dispatch.Reply(protocol.Page.getNavigationHistory) = .{ .link = session.link.retain(), .id = command.id };
                    return reply.ok(result);
                } else |_| {};
            };
        }
        // Page.navigate, a reload, a history step: a page whose script holds the
        // thread is left or stopped, or the navigation would wait behind it for good
        // (`watchNavigate`; GH #130; GitHub #2559; GitHub #1897 for the last
        // two: a page that asks its user without end is never past it).
        if (session.kind == .page and startsNavigation(command.method)) {
            if (session.target) |t| if (t.pending == null) self.watchNavigate(t, &command);
        }
        // Page.stopLoading: answered here, whatever the page's thread stands in - a loop, a dialog, a
        // breakpoint - as Chrome's browser process answers it (PageHandler::StopLoading; Chrome 160
        // in all three). The page carries it out behind what the session has asked of it before:
        // what the client asks next finds it stopped.
        if (session.kind == .page and std.mem.eql(u8, command.method, protocol.Page.stopLoading.method)) {
            if (session.target) |t| if (t.pending == null and session.page != null) {
                browser_target.StopLoadingTask.post(t.context.side, t.tab);
                const reply: dispatch.Reply(protocol.Page.stopLoading) = .{ .link = session.link.retain(), .id = command.id };
                return reply.ok(.{});
            };
        }
        // It hears of the page's dialogs until it says this, and not until the page comes to it.
        if (session.page) |page| if (std.mem.eql(u8, command.method, protocol.Page.disable.method)) {
            page.disables_page.store(true, .release);
            if (session.target) |t| {
                if (t.context.side.remote) |remote| if (page.line != 0) remote.tell(.{ .disables_page = page.line }) catch {};
                if (t.dialog != null) browser_side.DialogLeftTask.post(t.context.side, t.tab);
            }
        };
        // (The page's own thread answers it.)
        if (session.kind == .page and std.mem.eql(u8, command.method, protocol.Page.bringToFront.method)) if (session.target) |target| self.bringToFront(target);
        // Page.close: answered here, whatever the page's thread stands in, and before the question that
        // the page may have for its user (`closePage`; GitHub #1864).
        if (session.kind == .page and std.mem.eql(u8, command.method, protocol.Page.close.method)) {
            if (session.target) |t| if (t.pending == null and !t.crashed and session.page != null) return self.closePage(session, t, command.id);
        }
        // A page session's message: to its Browser's thread - or, its tab
        // not made yet, kept until it is (`Target.pending`).
        const page = session.page orelse return dispatch.sendError(session.link, command.id, @backingInt(json_rpc.Code.server_error), "Target is closing", null);
        const target = session.target.?;
        if (target.pending) |pending| {
            pending.queueMessage(self.allocator, session, raw) catch {
                dispatch.sendError(session.link, command.id, @backingInt(json_rpc.Code.internal_error), "Out of memory", null);
            };
            return;
        }
        self.giveToPage(session, page, &command, raw, false);
    }

    /// `raw`, whose `command` `session`'s page answers, goes to its Browser's
    /// thread, which has its tab. `is_last`: it comes to a tab that is brought back, and a
    /// navigation is not carried out once more where that page crashes too.
    fn giveToPage(self: *Server, session: *targets.Session, page: *PageSession, command: *const json_rpc.Command, raw: []const u8, is_last: bool) void {
        const side = session.target.?.context.side;
        const navigates = startsNavigation(command.method);
        // Its answer is awaited on the half's link: a crash of the page
        // leaves it waiting for the tab's reload, as Chrome's pending
        // messages wait (`rendererCrashed`; GH #420).
        self.awaitAnswer(page, command.id, raw, navigates and !is_last and !isOfAFrame(session.target.?, command));
        // A navigation the browser starts goes between tasks (GH #220):
        // Chrome's browser process answers these without the renderer.
        const posted = if (navigates)
            browser_side.MessageTask.postUrgent(side, page, raw)
        else if (goesBesideDialogs(command))
            browser_side.MessageTask.postBesideDialogs(side, page, raw)
        else if (held_commands.isInputOfADialog(command.method))
            browser_side.MessageTask.postInput(side, page, raw)
        else
            browser_side.MessageTask.post(side, page, raw);
        posted catch pageIsGone(session, command.id);
    }

    /// `raw`, the command `id`, goes to the page of the session, as `handleMessage` has it go in the
    /// end. False where there is more to say of it: no such page, one that is not made yet, one that
    /// has crashed.
    fn passToPage(self: *Server, connection: *Connection, session_id: []const u8, id: i64, raw: []const u8) bool {
        const session = self.findSession(connection.id, session_id) orelse return false;
        const target = session.target orelse return false;
        const page = session.page orelse return false;
        if (session.kind != .page or target.pending != null or target.crashed) return false;
        self.awaitAnswer(page, id, raw, false);
        browser_side.MessageTask.post(target.context.side, page, raw) catch pageIsGone(session, id);
        return true;
    }

    /// The command `id`, whose text is `raw`, goes to the page `page`, which is to answer it. `navigates`: it takes the tab elsewhere, and is carried out
    /// whatever becomes of the page. Of a page in a process of its own every other text is kept too, until it is answered: the tab may go on in another (`leaveUnseen`).
    fn awaitAnswer(self: *Server, page: *PageSession, id: i64, raw: []const u8, navigates: bool) void {
        if (!navigates and self.options.page_processes == null) {
            _ = page.link.expect(id);
            return;
        }
        self.commands_given += 1;
        page.link.expectText(.{ .id = id, .raw = @constCast(raw), .place = self.commands_given, .navigates = navigates });
    }

    /// `raw`, whose `command` `session`'s page is to answer, goes to the page's process.
    fn sayToPage(self: *Server, session: *targets.Session, command: *const json_rpc.Command, order: messages.ToPage.Order, raw: []const u8) void {
        const page = session.page orelse return dispatch.sendError(session.link, command.id, @backingInt(json_rpc.Code.server_error), "Target is closing", null);
        self.awaitAnswer(page, command.id, raw, false);
        const remote = session.target.?.context.side.remote orelse return pageIsGone(session, command.id);
        remote.message(page, order, raw) catch pageIsGone(session, command.id);
    }

    /// The Browser of `session`'s page took no command `id`.
    fn pageIsGone(session: *targets.Session, id: i64) void {
        const context = session.target.?.context;
        // It crashed and this thread has not heard of it: the command waits with those in
        // flight (its `crashed` event takes it from the link).
        if (if (context.side.remote) |remote| remote.crashed() else host_bridge.hostCrashed(context.host)) return;
        _ = session.page.?.link.answered(id);
        dispatch.sendError(session.link, id, @backingInt(json_rpc.Code.server_error), "Target closed", null);
    }

    /// The cookies of `context`'s browser context, where its pages are processes of their own.
    fn cookiesOf(context: *targets.Context) ?*@import("cookiestore").CookieJar {
        if (context.side.remote == null) return null;
        const profile = context.group().profile orelse return null;
        return profile.scope.existing(@import("cookiestore").CookieJar);
    }

    /// The network of `context`'s browser context, by which its pages' processes and the service workers' scripts go.
    fn networkOf(context: *targets.Context) ?*@import("fetch").network.NetworkContext {
        const profile = context.group().profile orelse return null;
        return profile.scope.existing(@import("fetch").network.NetworkContext);
    }

    /// Whether `method` starts a navigation that Chrome's browser process
    /// answers itself (content/browser/devtools/protocol/page_handler.cc:
    /// PageHandler::Navigate, Reload, NavigateToHistoryEntry).
    fn startsNavigation(method: []const u8) bool {
        return held_commands.navigates(method);
    }

    /// Whether a page that stands in a dialog does not hold `command` up
    /// (held_commands.goesBesideDialogs): the history among them, which a client asks for
    /// before it goes back, and the scripts for the next documents, which it brings before it
    /// takes the page elsewhere and takes back when it is there. Chrome's page answers the
    /// first of these two after the dialog.
    fn goesBesideDialogs(command: *const json_rpc.Command) bool {
        if (std.mem.eql(u8, command.method, protocol.Page.addScriptToEvaluateOnNewDocument.method)) {
            // It may have to run in the document that is there: that one waits.
            return command.params != .object or command.params.object.get("runImmediately") == null;
        }
        return held_commands.goesBesideDialogs(command.method);
    }

    fn answerDialog(self: *Server, session: *targets.Session, arena: Allocator, command: *const json_rpc.Command) void {
        _ = self;
        const P = protocol.Page.handleJavaScriptDialog;
        const params = params_reader.read(P.Params, arena, command.params) catch |err| {
            return dispatch.sendError(session.link, command.id, @backingInt(json_rpc.Code.invalid_params), "Invalid parameters", @errorName(err));
        };
        // Chrome's PageHandler::HandleJavaScriptDialog answers InvalidParams
        // "No dialog is showing" (content/browser/devtools/protocol/
        // page_handler.cc; a crashed tab's too: result-chrome-flat-reload-
        // browser.txt).
        const target = session.target orelse return dispatch.sendError(session.link, command.id, @backingInt(json_rpc.Code.invalid_params), "No dialog is showing", null);
        const text = params.promptText orelse "";
        // The host's answer for the tab's open dialog (the DialogAnswer the
        // paused Browser thread waits on); before the host API has it, the
        // answer the dialog_opening event carried.
        const answered = if (target.context.side.remote) |remote| target.dialog != null and if (remote.tell(.{ .answer_dialog = .{ .tab = target.tab, .accept = params.accept, .text = text } })) true else |_| false else host_bridge.answerUserPrompt(target.context.host, target.tab, params.accept, text) orelse blk: {
            const dialog = target.dialog orelse break :blk false;
            break :blk dialog.answer(dialog.context, params.accept, text);
        };
        target.dialog = null;
        if (!answered) return dispatch.sendError(session.link, command.id, @backingInt(json_rpc.Code.invalid_params), "No dialog is showing", null);
        const reply: dispatch.Reply(P) = .{ .link = session.link.retain(), .id = command.id };
        reply.ok(.{});
    }

    /// Whether `command`, one of IO's, is about a trace of `session`'s, which this process has.
    fn isOfATrace(session: *const targets.Session, command: *const json_rpc.Command) bool {
        const handle = if (command.params == .object) command.params.object.get("handle") orelse return false else return false;
        return handle == .string and tracing.hasStream(session, handle.string);
    }

    // ------------------------------------------------------------------
    // Events from the Browsers (BrowserSide's sink): any thread
    // ------------------------------------------------------------------

    fn postTargetEvent(context: *anyopaque, side: *BrowserSide, event: browser_side.TargetEvent) void {
        const self: *Server = @ptrCast(@alignCast(context));
        _ = self.postTask(TargetEventTask, .{ .side = side, .event = event });
    }

    fn handleTargetEvent(self: *Server, side: *BrowserSide, event: browser_side.TargetEvent) void {
        // Its context may have gone before it.
        if (event == .process_gone) {
            tracing.isGone(self, side);
            self.joinRenderer(event.process_gone);
            if (self.contextOfSide(side)) |context| if (context.unseen != 0 and !context.disposed) self.forgetUnseen(context);
            return;
        }
        const context = self.contextOfSide(side) orelse return;
        if (context.disposed) return;
        if (context.unseen != 0) return self.hearUnseen(context, event);
        switch (event) {
            .process_gone, .traced => invariant.fail(@src(), "it was handled above"),
            .log => |l| self.writeLog(context, l.tab, l.text),
            // (Its tab may be another page's by now, or nobody's.)
            .page_hears => |e| if (context.workers != 0) for (self.target_list.items) |t| {
                if (t.type != .page or t.tab != e.page.tab or t.context.side.token != e.page.frame_token or t.context.group() != context.group()) continue;
                if (t.context.side.remote) |remote| remote.tellTab(t.tab, e.method, e.params);
                break;
            },
            .tab_created => |e| self.addTab(context, e.tab, e.opened_by, e.has_opener, false, e.held, .{}),
            .tab_destroyed => |e| if (self.pageTargetOf(context, e.tab)) |t| self.removeTarget(t, true),
            .tab_made => |e| {
                var made: browser_target.CreatedTab = .{ .side = side, .tab = e.tab, .made = e.made };
                context.began_again = false;
                made.run(self);
                self.keepOneReady();
            },
            // A commit: the new document's URL, its title not known yet (the
            // URL stands for it, Chrome's fallback); a same-document
            // navigation keeps the title.
            .navigated => |e| if (self.pageTargetOf(context, e.navigable)) |page| {
                if (e.page) |shown| {
                    // Its workers are on their way out: the next page's number may be the same.
                    if (shown.left_is_gone) for (self.target_list.items) |t| {
                        if (t.type == .worker and t.context == context and t.tab == page.tab and t.page_number == page.page_number) t.page_number = null;
                    };
                    page.page_number = shown.number;
                }
                // Chrome's order: the workers of the page that was left, then
                // the page's own news.
                self.letGoOfWorkers(page);
                for ([_]?*targets.Target{ page, page.partner }) |maybe| {
                    const t = maybe orelse continue;
                    targets.setUrl(self.allocator, t, e.url) catch continue;
                    const begins = !t.committed;
                    t.committed = true;
                    if (e.cross_document and t.title.len > 0) {
                        self.allocator.free(t.title);
                        t.title = &.{};
                    }
                    // That a new tab's page has come to its first address is the page's news. Told of
                    // the tab, Puppeteer took it for one that had gone somewhere ("targetchanged";
                    // GitHub #1552). Chrome 160 tells no change of a tab's target for any page.
                    if (!begins or t.type != .tab) self.targetChanged(t);
                }
                if (e.document != 0) self.endNavigations(context, page.tab, e.document);
                if (e.cross_document) {
                    self.rematchWorkers(page);
                    self.noteWorkers(page);
                    // Its sessions wait for its new origin's service workers.
                    self.updateWorkerHolds();
                }
            },
            // Only the page target carries the title (Chrome's tab target
            // reports ""). Target.getTargets and the next TargetInfo show
            // it; no targetInfoChanged tells it - Chrome 157 sends that
            // for a commit only, never for a parsed or script-set title
            // (tests/devtools/mcp1_target_title_test.zig).
            .title_changed => |e| if (self.pageTargetOf(context, e.tab)) |page| {
                if (!std.mem.eql(u8, page.title, e.title)) {
                    if (self.allocator.dupe(u8, e.title)) |title| {
                        self.allocator.free(page.title);
                        page.title = title;
                    } else |_| {}
                }
            },
            .dialog_opening => |e| if (self.pageTargetOf(context, e.tab)) |t| {
                t.dialog = e.answer;
                self.tellHeld(t);
                // One of its sessions may have gone by now.
                browser_side.DialogLeftTask.post(context.side, e.tab);
            },
            .dialog_closed => |e| if (self.pageTargetOf(context, e.tab)) |t| {
                t.dialog = null;
                self.tellHeld(t);
            },
            .tab_closes => |e| if (self.pageTargetOf(context, e.tab) != null) self.watchClosing(context, e.tab),
            .download => |change| downloads_domain.changed(self, context, change),
            .crashed => |keep| self.rendererCrashed(context, keep),
            .run_if_waiting => |e| if (self.pageTargetOf(context, e.tab)) |t| {
                for (self.sessions.items) |s| {
                    if (s.target == t and std.mem.eql(u8, s.id.slice(), std.mem.sliceTo(&e.session_id, 0)) and s.waiting) {
                        s.waiting = false;
                        self.doneWaiting(t, s.id);
                        break;
                    }
                }
            },
        }
    }

    /// A line of a page's (Options.log), which names its tab where there are several.
    fn writeLog(self: *Server, context: *targets.Context, tab: host_bridge.TabId, text: []const u8) void {
        const log_ = self.options.log orelse return;
        var place: usize = 0;
        var count: usize = 0;
        for (self.target_list.items) |t| {
            if (t.type != .page or t.context.group() != self.default_context) continue;
            count += 1;
            if (t.context == context and t.tab == tab) place = count;
        }
        log_.write(log_.context, if (count > 1 and place != 0) place else null, text);
    }

    /// The renderer `context` crashed (GH #418: its Browser's window agent
    /// was killed at its memory limit, and its thread ended it): each of its
    /// page targets is marked crashed, and - Chrome's order
    /// (content/browser/devtools/render_frame_devtools_agent_host.cc
    /// RenderFrameDevToolsAgentHost::RenderProcessExited, Chromium
    /// 461c62b66d, BSD-3: the design, not the code) - every session on it
    /// hears Inspector.targetCrashed (InspectorHandler::TargetCrashed: sent
    /// with or without Inspector.enable), then the discoverers hear
    /// Target.targetCrashed (TargetHandler::DevToolsAgentHostCrashed) with
    /// the status a POSIX renderer's OOM crash has, "crashed", and its
    /// errorCode, 5 - both as Chrome 157.0.8103.51 on macOS sends them for a
    /// page that exhausts its heap (tmp/oom418-probe result-chrome-promise.txt,
    /// [ruling oom418-1] R4). The targets stay listed, attached, until
    /// closed or reloaded (`reviveTab`); no detach and no targetDestroyed
    /// follow (the same probe).
    ///
    /// What each session sent the page and has no answer for - Chrome's
    /// DevToolsSession pending_messages_, which a dead renderer never
    /// answers - waits for the reload from now on, first in its
    /// `crash_held` (GH #420): its page half's link ended before the
    /// Browser's thread posted the crash (browser_side.zig), so the ids it
    /// still awaits are final.
    ///
    /// `keep` is the event's: what is taken out of it here is the context's
    /// and its targets' from then on.
    fn rendererCrashed(self: *Server, context: *targets.Context, keep: ?*browser_side.CrashKeep) void {
        if (context.crashed) return;
        context.crashed = true;
        if (self.beginsAgain(context)) return;
        // A process of a site's workers has no tab that comes back: its record is the next one's. Who waits for one of them that no process has heard
        // of hears that there will be none.
        if (context.workers != 0) {
            if (comptime ipc.built_in) if (context.group().profile) |profile| if (profile.scope.existing(WorkerProcesses)) |processes| processes.failed(context.workers);
            context.workers = 0;
            context.began_again = false;
            context.crashed = false;
            context.retired = true;
            return;
        }
        const end: browser_side.CrashKeep.End = if (keep) |k| k.end else .{};
        // A tab that was to close has nothing left to do for that (below; GitHub #2608).
        for (self.target_list.items) |t| if (t.context == context and t.type == .page and self.isToClose(t)) {
            t.ended_for = .closing;
        };
        // Whatever its pages had time for is over: the next page has its own.
        self.dropWatches(context);
        // A navigation that had not reached the page, or had no answer yet: Chrome's
        // browser carries it out, whatever becomes of the page (page_handler.cc
        // PageHandler::Navigate). Once: the second time it waits with the rest.
        var again: std.ArrayListUnmanaged(struct { connection: u32, raw: []u8 }) = .empty;
        defer {
            for (again.items) |command| {
                defer self.allocator.free(command.raw);
                for (self.connections.items) |c| if (c.id == command.connection) {
                    self.handleMessage(c, command.raw);
                    break;
                };
            }
            again.deinit(self.allocator);
        }
        downloads_domain.rendererGone(self, context);
        // What the browser keeps of the renderer (GH #420): the cookies on
        // the renderer's record, each tab's history and window on its target.
        if (keep) |k| {
            context.crash_jar = k.jar;
            context.crash_jar_owned = k.jar_owned;
            k.jar = null;
            k.jar_owned = false;
            // And of its sessions' state, what its process said: in place of what each had when it
            // attached there (`PageSession.kept`).
            for (self.sessions.items) |s| {
                const target = s.target orelse continue;
                const page = s.page orelse continue;
                if (target.context == context and page.line != 0) k.giveState(page);
            }
        }
        for (self.target_list.items) |t| {
            if (t.context != context or t.type != .page or t.crashed) continue;
            t.crashed = true;
            if (keep) |k| if (k.tabOf(t.tab)) |kept| {
                t.crash_tab = kept.*;
                kept.entries = &.{};
                kept.history = null;
                kept.session_storage = null;
            };
            // Ended because a client asked for something else than its page: nobody is told of a
            // crash, and the client gets what it asked for (below).
            if (t.ended_for != null) continue;
            // A tab not made yet (Target.createTarget): it never will be on
            // this renderer. What its sessions queued for it waits like the
            // rest; their halves were never posted.
            if (t.pending) |pending| {
                t.pending = null;
                for (pending.queue.items) |*q| {
                    const session = q.session orelse continue;
                    if (q.revive) |id| {
                        session.crash_held.append(self.allocator, id) catch {};
                    } else if (q.raw) |raw| {
                        if (!pending.again and self.isNavigation(raw)) if (again.append(self.allocator, .{ .connection = session.connection_id, .raw = raw })) {
                            q.raw = null;
                            continue;
                        } else |_| {};
                        if (self.messageId(raw)) |id| session.crash_held.append(self.allocator, id) catch {};
                    }
                }
                pending.destroy(self.allocator);
                for (self.sessions.items) |s| {
                    if (s.target != t) continue;
                    if (s.page) |page| page.discard();
                    s.page = null;
                }
            }
            for (self.sessions.items) |s| {
                if (s.target != t) continue;
                if (s.page) |page| {
                    while (page.link.takeNavigation()) |raw| again.append(self.allocator, .{ .connection = s.connection_id, .raw = raw }) catch self.allocator.free(raw);
                    page.link.takeExpected(self.allocator, &s.crash_held) catch {};
                }
            }
            self.tellCrash(t, end);
        }
        while (self.endedTargetOf(context)) |t| {
            const why = t.ended_for.?;
            t.ended_for = null;
            switch (why) {
                .closing => self.removeTarget(t, true),
                .navigation => self.goOnElsewhere(t, end),
            }
        }
    }

    /// The page of `target` has ended: every session on it hears so, and then who discovers targets.
    fn tellCrash(self: *Server, target: *targets.Target, end: browser_side.CrashKeep.End) void {
        for (self.sessions.items) |s| if (s.target == target) {
            s.emit(protocol.Inspector.targetCrashed, .{});
            s.crash_told = true;
        };
        for (self.sessions.items) |s| {
            const filter = s.discover orelse continue;
            if (filter.matches(target.type)) s.emit(protocol.Target.targetCrashed, .{ .targetId = target.id.slice(), .status = end.status, .errorCode = end.code });
        }
    }

    /// Whether another process stands in for `context`'s, which went before it had begun: none of its
    /// clients hears of that, nor a page that waits for a worker of its site's. Once: what ends the second as well is no accident.
    ///
    /// So the process that waits ready is not asked whether it is still there before it is taken (`startRemote`): it can go behind any answer, and
    /// what is asked of one that has gone comes here all the same.
    fn beginsAgain(self: *Server, context: *targets.Context) bool {
        const gone = context.side.remote orelse return false;
        if (context.began_again or gone.hasBegun()) return false;
        context.began_again = true;
        self.renewRenderer(context) catch |err| {
            log.warn("devtools: a page's process went before it began, and no other started: {t}", .{err});
            return false;
        };
        if (context.side.remote.?.takeOver(gone)) return true;
        context.side.remote.?.end();
        context.crashed = true;
        return false;
    }

    /// A page target of `context` whose process the browser ended (`endPage`).
    fn endedTargetOf(self: *Server, context: *targets.Context) ?*targets.Target {
        for (self.target_list.items) |t| if (t.context == context and t.crashed and t.ended_for != null) return t;
        return null;
    }

    /// The page of `target` did not answer the navigations that its clients asked for, and its process
    /// was ended for that (`endPage`): the tab goes there from its next page, in a process of its own,
    /// with its history and what its sessions had set. What else they had asked the old page has
    /// Chrome's answer for a page that was left before it gave one (content/browser/devtools/
    /// devtools_session.cc kTargetClosedMessage). No other browser ends a page for a navigation:
    /// Chrome 160 answers the command and stays, Firefox 162 and Safari 27.3 never answer (GitHub #691).
    ///
    /// The last of the navigations is where the tab goes: one that came before it has the answer of any that another has taken the place of. What is no script of the
    /// page and no input to it is asked of the next one (held_commands.isForNextPage), in its order, and so is all that came behind a navigation: it was for that.
    fn goOnElsewhere(self: *Server, target: *targets.Target, end: browser_side.CrashKeep.End) void {
        var commands: std.ArrayListUnmanaged(Again) = .empty;
        defer commands.deinit(self.allocator);
        defer for (commands.items) |c| self.allocator.free(c.raw);
        for (self.sessions.items) |s| {
            if (s.target != target) continue;
            const page = s.page orelse continue;
            while (page.link.takeText()) |text| {
                commands.append(self.allocator, .{ .session = s, .command = text.id, .raw = text.raw, .place = text.place, .navigates = text.navigates, .reload = text.navigates and isReload(text.raw) }) catch {
                    self.allocator.free(text.raw);
                    dispatch.sendError(s.link, text.id, @backingInt(json_rpc.Code.internal_error), "Out of memory", null);
                };
            }
            var left: std.ArrayListUnmanaged(i64) = .empty;
            defer left.deinit(self.allocator);
            page.link.takeExpected(self.allocator, &left) catch {};
            for (left.items) |id| dispatch.sendError(s.link, id, @backingInt(json_rpc.Code.server_error), page_has_gone, null);
        }
        sorting.stable(Again, commands.items, {}, Again.isBefore);
        var last: ?usize = null;
        for (commands.items, 0..) |c, i| if (c.navigates) {
            last = i;
        };
        var goes = false;
        var count: usize = 0;
        for (commands.items, 0..) |c, i| {
            goes = goes or c.navigates;
            const method = self.methodOf(c.raw);
            if (if (c.navigates) i == last.? else if (goes) !held_commands.isInput(method) else held_commands.isForNextPage(method)) {
                commands.items[count] = c;
                count += 1;
                continue;
            }
            if (c.navigates) answerAborted(target, &c) else dispatch.sendError(c.session.link, c.command, @backingInt(json_rpc.Code.server_error), page_has_gone, null);
            self.allocator.free(c.raw);
        }
        dropping.from(&commands, count);
        if (last != null) if (self.tabAgain(target, commands.items)) return;
        // Nobody asked for another (`stopHungScripts`), who asked has gone, or there is no process for
        // it: the page has ended, and that is what is said of it now.
        for (commands.items) |c| dispatch.sendError(c.session.link, c.command, @backingInt(json_rpc.Code.server_error), "Target crashed", null);
        self.tellCrash(target, end);
    }

    const page_has_gone = "Inspected target navigated or closed";

    /// The method of the command `raw`, which was read before: BORROWED from `raw`'s own text where that is plain, else of none that is looked for.
    fn methodOf(self: *Server, raw: []const u8) []const u8 {
        var arena_state = std.heap.ArenaAllocator.init(self.allocator);
        defer arena_state.deinit();
        const parsed = json_rpc.parse(arena_state.allocator(), raw) catch return "";
        if (parsed != .command) return "";
        const at = std.mem.indexOf(u8, raw, parsed.command.method) orelse return "";
        return raw[at..][0..parsed.command.method.len];
    }

    /// The navigation `of`, whose place another one has taken before the page came to it.
    fn answerAborted(target: *const targets.Target, of: *const Again) void {
        const navigate = protocol.Page.navigate;
        const reply: dispatch.Reply(navigate) = .{ .link = of.session.link.retain(), .id = of.command };
        if (std.mem.indexOf(u8, of.raw, "\"" ++ navigate.method ++ "\"") != null) reply.ok(.{ .frameId = target.id.slice(), .errorText = "net::ERR_ABORTED" }) else reply.okRaw("{}");
    }

    /// Whether the message `raw`, of a navigation, is Page.reload.
    fn isReload(raw: []const u8) bool {
        return std.mem.indexOf(u8, raw, "\"" ++ protocol.Page.reload.method ++ "\"") != null;
    }

    /// A command of a page session whose tab crashed (GH #420), answered as
    /// Chrome's browser answers it with no renderer behind the tab - raw-CDP
    /// probe, Chrome 157.0.8103.51, flat sessions and the page socket alike
    /// (wpt-results/lanes/crash420/evidence/probe/result-chrome-{flat,page}-
    /// reload.txt, result-chrome-flat-reload-browser.txt). True when it was
    /// answered or kept here; false for a command this thread answers for a
    /// live tab too, which `handleMessage` goes on to.
    fn handleCrashed(self: *Server, session: *targets.Session, target: *targets.Target, command: *const json_rpc.Command, raw: []const u8) bool {
        const method = command.method;
        // Page.reload and Page.navigate bring the tab back.
        if (std.mem.eql(u8, method, protocol.Page.reload.method) or std.mem.eql(u8, method, protocol.Page.navigate.method)) {
            self.reviveTab(session, target, command, raw);
            return true;
        }
        // Page.navigateToHistoryEntry too, to an entry other than the
        // current one: a traversal (result2-chrome-navhistory.txt). To the
        // current entry it is answered {} and the tab stays crashed
        // (result2-chrome-navcurrent.txt: no targetReloadedAfterCrash, its
        // later commands wait); an id the tab never had, InvalidParams
        // (`answerFromKept`).
        if (std.mem.eql(u8, method, protocol.Page.navigateToHistoryEntry.method)) {
            if (self.answerFromKept(session, target, command)) return true;
            self.reviveTab(session, target, command, raw);
            return true;
        }
        // Inspector.enable tells the crash again, then is answered
        // (content/browser/devtools/protocol/inspector_handler.cc,
        // InspectorHandler::Enable: TargetCrashed() before Success()).
        if (std.mem.eql(u8, method, protocol.Inspector.enable.method)) {
            session.emit(protocol.Inspector.targetCrashed, .{});
            session.crash_told = true;
            const reply: dispatch.Reply(protocol.Inspector.enable) = .{ .link = session.link.retain(), .id = command.id };
            reply.ok(.{});
            return true;
        }
        // The dialog's answer and the Fetch commands that decide a held
        // request: this thread's, as for a live tab.
        if (std.mem.eql(u8, method, protocol.Page.handleJavaScriptDialog.method) or fetch_interception.isDevtoolsThreadCommand(method)) return false;
        if (held_commands.crashedAnswer(method)) |answer| {
            const reply: dispatch.Reply(protocol.Inspector.disable) = .{ .link = session.link.retain(), .id = command.id };
            switch (answer) {
                .empty => reply.okRaw("{}"),
                .result => |json| reply.okRaw(json),
                .failure => |f| {
                    reply.drop();
                    dispatch.sendError(session.link, command.id, f.code, f.message, null);
                },
                // Input.insertText: Chrome keeps it unanswered for good
                // (result-chrome-flat-reload-browser.txt).
                .never => reply.drop(),
            }
            return true;
        }
        // A command the browser hands the renderer, but whose handler
        // answers a crashed renderer's itself: EmulationHandler's device
        // metrics, "Unless the renderer has crashed" (content/browser/
        // devtools/protocol/emulation_handler.cc SetDeviceMetricsOverride,
        // ClearDeviceMetricsOverride: Response::Success() when
        // GetWebContents()->IsCrashed()).
        if (std.mem.eql(u8, method, protocol.Emulation.setDeviceMetricsOverride.method) or std.mem.eql(u8, method, protocol.Emulation.clearDeviceMetricsOverride.method)) {
            if (self.answerFromKept(session, target, command)) return true;
        }
        if (held_commands.answeredInBrowser(method)) {
            // A command no page domain here takes: answered as for a live
            // tab.
            if (!dispatch.handles(page_domains.Handlers, method)) {
                dispatch.sendNotFound(session.link, command);
                return true;
            }
            // What the browser keeps (result2-chrome-state.txt, -history.txt,
            // -window.txt; result-chrome-flat-reload-browser.txt).
            if (self.answerFromKept(session, target, command)) return true;
            // One the browser has nothing kept for: "Target crashed".
            dispatch.sendError(session.link, command.id, @backingInt(json_rpc.Code.server_error), "Target crashed", null);
            return true;
        }
        // Chrome's browser hands it to the renderer, and there is none: it
        // waits in the session's pending messages for the reload
        // (devtools_session.cc DevToolsSession::FallThrough), the commands
        // sent on the IO thread too (Runtime.terminateExecution,
        // Debugger.pause: result-chrome-flat-reload-browser.txt).
        session.crash_held.append(self.allocator, command.id) catch {
            dispatch.sendError(session.link, command.id, @backingInt(json_rpc.Code.internal_error), "Out of memory", null);
        };
        return true;
    }

    /// A crashed tab's command that Chrome's browser answers from what it
    /// keeps of the tab (GH #420): the session's state
    /// (PageSession.kept - taken up by the reload), the tab's history and
    /// the renderer's cookies (browser_side.CrashKeep). True when answered.
    fn answerFromKept(self: *Server, session: *targets.Session, target: *targets.Target, command: *const json_rpc.Command) bool {
        const method = command.method;
        const link = session.link;
        var arena_state = std.heap.ArenaAllocator.init(self.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        // The renderer's cookies, the browser context's.
        if (target.context.crash_jar) |jar| {
            if (network_domain.answerWithJar(link, jar, arena, command, null)) return true;
        } else if (std.mem.startsWith(u8, method, "Network.") and std.mem.endsWith(u8, method, "ookies")) {
            dispatch.sendError(link, command.id, @backingInt(json_rpc.Code.internal_error), "Internal error", null);
            return true;
        }
        const E = protocol.Emulation;
        const Pg = protocol.Page;
        const empty = struct {
            fn ok(l: *outbound.SessionLink, id: i64) void {
                const reply: dispatch.Reply(protocol.Inspector.disable) = .{ .link = l.retain(), .id = id };
                reply.okRaw("{}");
            }
        };
        // Page.close: the crashed tab closes (result2-chrome-window.txt:
        // {}, then its detach and targetDestroyed).
        if (std.mem.eql(u8, method, Pg.close.method)) {
            empty.ok(link, command.id);
            self.removeTarget(target, true);
            return true;
        }
        // The tab's history as the crashed Browser had it.
        if (std.mem.eql(u8, method, Pg.getNavigationHistory.method) or std.mem.eql(u8, method, Pg.resetNavigationHistory.method) or std.mem.eql(u8, method, Pg.navigateToHistoryEntry.method)) {
            const kept = if (target.crash_tab) |*k| k else return false;
            if (std.mem.eql(u8, method, Pg.getNavigationHistory.method)) {
                const result = historyResult(arena, kept.entries, kept.current) catch return false;
                const reply: dispatch.Reply(Pg.getNavigationHistory) = .{ .link = link.retain(), .id = command.id };
                reply.ok(result);
                return true;
            }
            if (std.mem.eql(u8, method, Pg.resetNavigationHistory.method)) {
                // NavigationController::PruneAllButLastCommitted: the listed
                // entries and the saved history the revived tab takes.
                for (kept.entries, 0..) |e, i| if (i != kept.current) browser_side.CrashKeep.freeEntryOf(self.allocator, e);
                if (kept.entries.len > 0) {
                    kept.entries[0] = kept.entries[kept.current];
                    kept.entries = self.allocator.realloc(kept.entries, 1) catch kept.entries[0..1];
                    kept.current = 0;
                }
                if (kept.history) |*history| history.pruneToCurrent(self.allocator);
                empty.ok(link, command.id);
                return true;
            }
            const params = params_reader.read(Pg.navigateToHistoryEntry.Params, arena, command.params) catch return false;
            for (kept.entries, 0..) |e, i| if (e.id == params.entryId) {
                // The current entry: Chrome's NavigateToExistingPendingEntry
                // drops it and answers success, the tab still crashed
                // (result2-chrome-navcurrent.txt). Another: the revive.
                if (i != kept.current) return false;
                empty.ok(link, command.id);
                return true;
            };
            dispatch.sendError(link, command.id, @backingInt(json_rpc.Code.invalid_params), "No entry with passed id", null);
            return true;
        }
        // The rest is the session's own state, kept on its page half.
        const page = session.page orelse return false;
        const kept = &page.kept;
        if (std.mem.eql(u8, method, E.setDeviceMetricsOverride.method)) {
            const params = params_reader.read(E.setDeviceMetricsOverride.Params, arena, command.params) catch |err| {
                dispatch.sendError(link, command.id, @backingInt(json_rpc.Code.invalid_params), "Invalid parameters", @errorName(err));
                return true;
            };
            var state = kept.get(.Emulation, arena) orelse emulation_domain.Kept{};
            if (emulation_domain.keepDeviceMetrics(&state, params)) |refusal| {
                dispatch.sendError(link, command.id, @backingInt(refusal.code), refusal.message, null);
                return true;
            }
            kept.set(self.allocator, .Emulation, state) catch return false;
            empty.ok(link, command.id);
            return true;
        }
        if (std.mem.eql(u8, method, E.clearDeviceMetricsOverride.method)) {
            var state = kept.get(.Emulation, arena) orelse emulation_domain.Kept{};
            emulation_domain.keepNoDeviceMetrics(&state);
            kept.set(self.allocator, .Emulation, state) catch return false;
            empty.ok(link, command.id);
            return true;
        }
        if (std.mem.eql(u8, method, E.setGeolocationOverride.method) or std.mem.eql(u8, method, E.clearGeolocationOverride.method)) {
            const params = if (std.mem.eql(u8, method, E.setGeolocationOverride.method)) params_reader.read(E.setGeolocationOverride.Params, arena, command.params) catch |err| {
                dispatch.sendError(link, command.id, @backingInt(json_rpc.Code.invalid_params), "Invalid parameters", @errorName(err));
                return true;
            } else null;
            var state = kept.get(.Emulation, arena) orelse emulation_domain.Kept{};
            emulation_domain.keepGeolocation(&state, params);
            kept.set(self.allocator, .Emulation, state) catch return false;
            empty.ok(link, command.id);
            return true;
        }
        if (std.mem.eql(u8, method, protocol.Security.setIgnoreCertificateErrors.method)) {
            const params = params_reader.read(protocol.Security.setIgnoreCertificateErrors.Params, arena, command.params) catch |err| {
                dispatch.sendError(link, command.id, @backingInt(json_rpc.Code.invalid_params), "Invalid parameters", @errorName(err));
                return true;
            };
            kept.set(self.allocator, .Security, .{ .ignore = params.ignore }) catch return false;
            empty.ok(link, command.id);
            return true;
        }
        if (std.mem.eql(u8, method, protocol.Fetch.enable.method) or std.mem.eql(u8, method, protocol.Fetch.disable.method)) {
            const enabling = std.mem.eql(u8, method, protocol.Fetch.enable.method);
            const patterns: ?[]fetch_domain.Pattern = if (enabling) blk: {
                const params = params_reader.read(protocol.Fetch.enable.Params, arena, command.params) catch |err| {
                    dispatch.sendError(link, command.id, @backingInt(json_rpc.Code.invalid_params), "Invalid parameters", @errorName(err));
                    return true;
                };
                if (fetch_domain.refusesEnable(params)) |message| {
                    dispatch.sendError(link, command.id, @backingInt(json_rpc.Code.invalid_params), message, null);
                    return true;
                }
                break :blk fetch_domain.parsePatterns(arena, params.patterns) catch return false;
            } else null;
            kept.set(self.allocator, .Fetch, .{ .patterns = patterns, .handle_auth = enabling and handleAuthOf(arena, command) }) catch return false;
            empty.ok(link, command.id);
            return true;
        }
        return false;
    }

    /// Page.getNavigationHistory's result, for a history that the browser has. BORROWS from `given`.
    fn historyResult(arena: Allocator, given: []const host_bridge.Browser.NavigationHistoryEntry, current: usize) Allocator.Error!protocol.Page.getNavigationHistory.Result {
        const entries = try arena.alloc(protocol.Page.NavigationEntry, given.len);
        for (given, entries) |e, *out| out.* = .{ .id = @intCast(e.id), .url = e.url, .userTypedURL = e.user_typed_url, .title = e.title, .transitionType = @import("domains/page.zig").transitionTypeOf(e.transition) };
        return .{ .currentIndex = @intCast(current), .entries = entries };
    }

    fn handleAuthOf(arena: Allocator, command: *const json_rpc.Command) bool {
        const params = params_reader.read(protocol.Fetch.enable.Params, arena, command.params) catch return false;
        return params.handleAuthRequests orelse false;
    }

    /// Page.reload or Page.navigate on a crashed tab (GH #420): its tab is
    /// made again on a live renderer, as Chrome brings a crashed frame back
    /// on a new renderer process - Chromium 461c62b66d, BSD-3, the algorithm
    /// reproduced, not the code: page_handler.cc PageHandler::Reload handles
    /// a crashed frame's reload in the browser (the frame must be replaced),
    /// and once the new frame is live render_frame_devtools_agent_host.cc
    /// RenderFrameDevToolsAgentHost::UpdateFrameAlive answers every
    /// session's pending messages -32000 "Target crashed" (devtools_session.cc
    /// DevToolsSession::ClearPendingMessages(did_crash)) and has each
    /// InspectorHandler that told the crash tell the reload
    /// (inspector_handler.cc TargetReloadedAfterCrash) - before the reload's
    /// own events and answer (result-chrome-{flat,page}-reload.txt,
    /// -navigate.txt). The tab keeps its target, frame and session ids: it
    /// is made again with its old id on its renderer - revived first if it
    /// is still the crashed one (`reviveRenderer`) - whose token makes the
    /// same frame ids, and every session's page half attaches to it.
    fn reviveTab(self: *Server, session: *targets.Session, target: *targets.Target, command: *const json_rpc.Command, raw: []const u8) void {
        const context = target.context;
        if (context.crashed) self.reviveRenderer(context) catch |err| {
            log.warn("devtools: a crashed tab's renderer did not start again: {t}", .{err});
            return dispatch.sendError(session.link, command.id, @backingInt(json_rpc.Code.server_error), "Target crashed", null);
        };
        // ClearPendingMessages(did_crash): each session in the order it
        // attached, its commands in the order they came.
        for (self.sessions.items) |s| {
            if (s.target != target) continue;
            for (s.crash_held.items) |id| dispatch.sendError(s.link, id, @backingInt(json_rpc.Code.server_error), "Target crashed", null);
            s.crash_held.clearAndFree(self.allocator);
        }
        for (self.sessions.items) |s| {
            if (s.target != target or !s.crash_told) continue;
            s.crash_told = false;
            s.emit(protocol.Inspector.targetReloadedAfterCrash, .{});
        }
        const reload = std.mem.eql(u8, command.method, protocol.Page.reload.method);
        if (!self.tabAgain(target, &.{.{ .session = session, .command = command.id, .raw = raw, .reload = reload }})) dispatch.sendError(session.link, command.id, @backingInt(json_rpc.Code.internal_error), "Out of memory", null);
    }

    /// A navigation that brings a tab back (`tabAgain`), or what is asked of its page beside that: `session`'s command `command`, with the
    /// text `raw`. BORROWED. `place`: outbound.zig `SessionLink.Text`.
    const Again = struct {
        session: *targets.Session,
        command: i64,
        raw: []const u8,
        place: u64 = 0,
        navigates: bool = true,
        reload: bool,

        fn isBefore(_: void, one: Again, other: Again) bool {
            return one.place < other.place;
        }
    };

    /// The tab of `target`, whose page has ended or was left, is made again on a live renderer, with its
    /// sessions, and `commands` run in it, among them one navigation, which says from which history it
    /// starts. False, and nothing has changed, where that cannot be.
    fn tabAgain(self: *Server, target: *targets.Target, commands: []const Again) bool {
        const context = target.context;
        if (context.crashed) self.reviveRenderer(context) catch |err| {
            log.warn("devtools: a tab's next renderer did not start: {t}", .{err});
            return false;
        };
        const pending = self.allocator.create(targets.PendingTab) catch return false;
        pending.* = .{ .again = true };
        target.crashed = false;
        target.pending = pending;
        // The history the browser kept goes to the new tab (B3).
        var history: ?host_bridge.Browser.SavedHistory = null;
        // And what it had in its session storage (GitHub #2558).
        var areas: ?*@import("storage").SessionAreas = null;
        var window = browser_target.newWindow(self, context);
        if (target.crash_tab) |*kept| {
            if (kept.window) |its| window = .{ .x = its.rect.x, .y = its.rect.y, .width = its.rect.width, .height = its.rect.height, .state = its.state };
            history = kept.history;
            kept.history = null;
            areas = kept.session_storage;
            kept.session_storage = null;
            browser_side.CrashKeep.freeTab(self.allocator, kept.*);
        }
        target.crash_tab = null;
        // Every session's page half attaches to the new tab, in the order the
        // sessions attached. A session attached when the tab crashed goes on
        // in its old half, ended with the crashed Browser - whose thread is
        // done with it (reviveRenderer waited for its end, now or when
        // another tab of it was reloaded) - with what is kept of its
        // state (PageSession.kept: taken up as it attaches); one attached
        // since gets a new half.
        for (self.sessions.items) |s| {
            if (s.target != target) continue;
            const half = if (s.page) |old| blk: {
                const link = self.halfLink(s) catch {
                    old.discard();
                    s.page = null;
                    continue;
                };
                defer link.release();
                old.renew(link);
                break :blk old;
            } else self.pageHalf(s, target) catch continue;
            s.page = null;
            pending.queueAttach(self.allocator, s) catch {
                half.discard();
                continue;
            };
            s.page = half;
        }
        const reload = for (commands) |c| {
            if (c.reload) break true;
        } else false;
        for (commands) |c| {
            const queued = if (c.reload) pending.queueRevive(self.allocator, c.session, c.command, history != null) else pending.queueMessage(self.allocator, c.session, c.raw);
            queued catch dispatch.sendError(c.session.link, c.command, @backingInt(json_rpc.Code.internal_error), "Out of memory", null);
        }
        // The tab, with the crashed tab's session history - which Chrome's
        // NavigationController keeps past its renderer
        // (result2-chrome-history.txt, -keys.txt, -navnav.txt,
        // -navhistory.txt) - in place of its initial entry, navigating
        // nowhere until its sessions have attached: then the revive
        // reloads its current entry (ReviveReloadTask), or the queued
        // Page.navigate or Page.navigateToHistoryEntry runs as on a live
        // tab. With no history kept, a reload loads the crashed tab's URL
        // anew, held before its fetch until the revive lets it go.
        const made = if (history) |h|
            browser_target.reviveTab(self, context, h, if (reload) .afresh else .kept, target.tab, window, areas)
        else
            browser_target.makeTab(self, context, if (reload) target.url else null, false, reload, target.tab, window, areas);
        made catch {
            // Its renderer went again: the tab is crashed once more, and
            // what was queued waits for the next reload.
            log.warn("devtools: a crashed tab's new renderer took no tab", .{});
        };
        return true;
    }

    /// The crashed renderer `context` is replaced in place (GH #420): its
    /// record keeps its id, its group, its door - installed on the Profile's
    /// scope - and its token, so every target, frame and session id of it
    /// stays, and gets a new Browser on a thread of its own, made as the
    /// context's renderers are (`startRenderer`: its Profile and proxy; a
    /// context with no Profile as its first was: the default one with the
    /// embedder's configuration, a Target.createBrowserContext one off the
    /// record). Chrome starts a new renderer process for a crashed frame the
    /// same way: the tab's agent host and its sessions stay
    /// (render_frame_devtools_agent_host.cc). The crashed Browser's end is
    /// waited for first, whole - its thread is then done with every page
    /// half of it, and what it held is let go (a profile directory's lock);
    /// a host the server made is stopped, and the embedder's own stays the
    /// embedder's to stop. Used by a crashed tab's reload (`reviveTab`) and
    /// by a new tab of a context limited to one renderer (`placeTab`) - and
    /// for a renderer that ended with its last tab (`retireIfUnused`, GH
    /// #196), by its context's next tab (`placeTab`), the same way: its
    /// Browser ended on its thread already, its host kept until now.
    fn reviveRenderer(self: *Server, context: *targets.Context) !void {
        try self.renewRenderer(context);
        if (context.side.remote) |remote| self.tellAllHolds(remote);
    }

    /// `reviveRenderer`, but for what the last one was told and this one is to be told again
    /// (`beginsAgain`).
    fn renewRenderer(self: *Server, context: *targets.Context) !void {
        invariant.assert(context.crashed or context.retired, @src());
        if (context.side.remote == null) host_bridge.waitBrowserEnded(context.host);
        const next = try self.makeRenderer(context);
        const host = context.host;
        const side = context.side;
        const owned = context.owned;
        self.putRenderer(context, next);
        if (owned) host.stop();
        side.release();
    }

    const Renderer = struct { host: *host_bridge.BrowserHost, side: *BrowserSide };

    /// One that is to take the place of `context`'s.
    fn makeRenderer(self: *Server, context: *targets.Context) !Renderer {
        const group = context.group();
        var config = self.options.context_config;
        if (group.profile) |profile| {
            config.profile_dir = null;
            config.profile = profile;
        } else if (group != self.default_context) {
            // Target.createBrowserContext's: off the record.
            config.profile_dir = null;
            config.profile = null;
        }
        var rules: ?ProxyRules = null;
        defer if (rules) |*r| r.deinit();
        if (group.proxy_server) |proxy| {
            rules = try ProxyRules.parse(self.allocator, proxy, group.proxy_bypass orelse "");
            config.proxy = .{ .rules = &rules.? };
        }
        config.first_page = false;
        const program = self.options.page_processes;
        const host = if (program != null) try host_bridge.BrowserHost.withNoBrowser(self.allocator) else try host_bridge.BrowserHost.start(self.allocator, config);
        const side = BrowserSide.create(self.allocator, host, context.side.token, context.id.text, .{ .context = self, .post = postTargetEvent }) catch |err| {
            host.stop();
            return err;
        };
        side.worker_door = context.door.retain();
        side.own_token = self.freshToken().low() ^ self.token_high;
        if (program) |p| side.remote = self.startRemote(side, p, config, group == self.default_context) catch |err| {
            side.release();
            host.stop();
            return err;
        };
        return .{ .host = host, .side = side };
    }

    /// `next` (`makeRenderer`) is `context`'s from here on. The one before it is the caller's.
    fn putRenderer(self: *Server, context: *targets.Context, next: Renderer) void {
        const side = next.side;
        context.side = side;
        self.updateDiscovered();
        context.host = next.host;
        context.owned = true;
        context.crashed = false;
        context.retired = false;
        browser_side.InstallTask.post(side) catch |err| log.warn("devtools: the revived Browser did not take the remote end's listener: {t}", .{err});
        // The crashed Browser's own cookies go on in the new one, as Chrome's
        // stay in its browser context across a renderer's crash (a Profile's
        // jar is the new Browser's already).
        const jar = context.crash_jar;
        const jar_owned = context.crash_jar_owned;
        context.crash_jar = null;
        context.crash_jar_owned = false;
        if (jar_owned) if (jar) |kept| browser_side.JarTask.post(side, kept);
        if (self.insecure_certs) |ignore| @import("domains/security.zig").InsecureCertsTask.post(side, ignore);
        self.updatePopupHolds();
        self.updateWorkerHolds();
        tracing.began(self, side);
        screens_domain.began(self, side);
    }

    // ------------------------------------------------------------------
    // Workers (worker_relay.zig): any thread posts, the devtools thread runs
    // ------------------------------------------------------------------

    fn postWorkerEvent(context: *anyopaque, event: worker_relay.WorkerEvent) void {
        const self: *Server = @ptrCast(@alignCast(context));
        _ = self.postTask(WorkerEventTask, .{ .event = event });
    }

    /// The worker target whose relay is `relay`, or null (its context went).
    pub fn workerTargetOf(self: *Server, relay: *worker_relay.WorkerRelay) ?*targets.Target {
        for (self.target_list.items) |t| if (t.relay == relay) return t;
        return null;
    }

    /// The event, handled: each arm lets go of what the event carries.
    fn handleWorkerEvent(self: *Server, event: worker_relay.WorkerEvent) void {
        switch (event) {
            .created => |relay| {
                const context = self.contextOfDoor(relay.door) orelse return relay.release();
                if (context.disposed) return relay.release();
                // One of a page that was left: that page's alone, and no client's (`leaveUnseen`).
                if (comptime ipc.built_in) if (relay.remote) |its| if (its != context.side.remote) return relay.release();
                self.addWorker(context, relay);
            },
            .started => |e| {
                defer e.relay.release();
                defer e.relay.allocator.free(e.url);
                const target = self.workerTargetOf(e.relay) orelse {
                    // Its context went: no session will take the hold.
                    if (e.held) e.relay.releaseHold();
                    return;
                };
                self.workerStarted(target, e.url, e.held);
            },
            .run_if_waiting => |e| {
                defer e.relay.release();
                const target = self.workerTargetOf(e.relay) orelse return;
                for (self.sessions.items) |s| {
                    if (s.target == target and s.id.eql(&e.session_id) and s.waiting) {
                        s.waiting = false;
                        self.doneWaiting(target, s.id);
                        break;
                    }
                }
            },
            .destroyed => |relay| {
                defer relay.release();
                const target = self.workerTargetOf(relay) orelse return;
                // Its page goes with all that it belongs to (`sayFarewell`), and takes it along (`removeTarget`): who has asked for that
                // on a session of this worker has the answer when no page is left, as anybody else has.
                if (target.type == .worker) if (self.pageTargetOf(target.context, target.tab)) |page| if (page.leaves) return;
                // Target.closeTarget ended it: every session this thread
                // reported attached hears Inspector.targetCrashed - one
                // whose attach the worker never ran too (F3a 16b). Chrome's
                // browser side tells each session of the agent host as the
                // worker goes (content/browser/devtools/
                // shared_worker_devtools_agent_host.cc,
                // SharedWorkerDevToolsAgentHost::WorkerDestroyed ->
                // InspectorHandler::TargetCrashed; Chromium 157.0.8103.78,
                // BSD-3: the design, not the code; result-chrome-1.txt).
                // The worker wrote its answers before it posted this event,
                // so they come first.
                if (relay.closed_by_devtools.load(.acquire)) {
                    for (self.sessions.items) |s| {
                        if (s.target == target) s.emit(protocol.Inspector.targetCrashed, .{});
                    }
                }
                // Chrome's order: its sessions' detachedFromTarget, then its
                // targetDestroyed (TargetHandler::DevToolsAgentHostDestroyed).
                self.removeTarget(target, false);
            },
            // (Said in a page's process, to this one: RemoteRenderer, `TargetEvent.page_hears`.)
            .page_hears => event.drop(self.allocator),
        }
    }

    /// A worker's thread started: its target, which takes the event's relay
    /// reference, and Target.targetCreated for the discoverers - Chrome 157
    /// (raw-CDP probe, tmp/probes/mcp4-workers/result-3.txt): a dedicated
    /// worker with no URL and no title yet (its script is fetched next), a
    /// shared worker with its URL and the title "", a service worker with
    /// its URL and the title "Service Worker <url>"
    /// (ServiceWorkerDevToolsAgentHost::GetTitle).
    fn addWorker(self: *Server, context: *targets.Context, relay: *worker_relay.WorkerRelay) void {
        const target = self.allocator.create(targets.Target) catch return relay.release();
        const url = switch (relay.kind) {
            .dedicated => self.allocator.alloc(u8, 0),
            .shared, .service => self.allocator.dupe(u8, relay.script_url),
        } catch {
            self.allocator.destroy(target);
            return relay.release();
        };
        const title = switch (relay.kind) {
            .service => std.fmt.allocPrint(self.allocator, "Service Worker {s}", .{url}),
            .dedicated, .shared => self.allocator.alloc(u8, 0),
        } catch {
            self.allocator.free(url);
            self.allocator.destroy(target);
            return relay.release();
        };
        target.* = .{
            // The id its relay made as it opened (its first request may pause
            // before this: worker_relay.zig doorOpen).
            .id = relay.target_id orelse self.freshToken(),
            .type = switch (relay.kind) {
                .dedicated => .worker,
                .shared => .shared_worker,
                .service => .service_worker,
            },
            .context = context,
            .tab = relay.tab,
            .url = url,
            .title = title,
            .window_id = 0,
            .relay = relay,
            .parent_target = if (relay.parent != 0) self.workerTargetById(context, relay.parent) else null,
        };
        // A dedicated worker's parent: its owner worker, else its page; its
        // parent frame the one that made the first worker of its chain
        // (Chrome 157: result-chrome-1.txt; ruling cdpworker1-10).
        if (relay.kind == .dedicated) {
            if (target.parent_target) |owner| {
                target.parent_id = owner.id;
            } else if (self.pageTargetOf(context, relay.tab)) |page| {
                target.parent_id = page.id;
                target.page_number = page.page_number;
            }
            if (relay.frame != 0 and self.isIts(context, relay.tab, relay.frame)) target.parent_frame_id = ids.frameId(context.side.token, relay.frame);
        }
        self.target_list.append(self.allocator, target) catch {
            self.freeTarget(target);
            return;
        };
        for (self.sessions.items) |s| {
            const filter = s.discover orelse continue;
            if (filter.matches(target.type)) s.emit(protocol.Target.targetCreated, .{ .targetInfo = targets.targetInfo(target) });
        }
    }

    /// The worker target of `context` whose relay's id is `id`.
    fn workerTargetById(self: *Server, context: *targets.Context, id: u64) ?*targets.Target {
        for (self.target_list.items) |t| {
            const relay = t.relay orelse continue;
            if (t.context == context and relay.id == id) return t;
        }
        return null;
    }

    /// A worker's script is about to run at `url`: the target has its URL
    /// (a dedicated worker's is its title too), and the sessions that
    /// auto-attach take it - waiting when they asked to and the worker is
    /// held. A hold no session took is released at once.
    fn workerStarted(self: *Server, target: *targets.Target, url: []const u8, held: bool) void {
        target.started = true;
        targets.setUrl(self.allocator, target, url) catch {};
        if (target.type == .worker) {
            if (self.allocator.dupe(u8, target.url)) |title| {
                self.allocator.free(target.title);
                target.title = title;
            } else |_| {}
        }
        target.held = held;
        var i: usize = 0;
        while (i < self.sessions.items.len) : (i += 1) {
            const s = self.sessions.items[i];
            if (!autoAttachesWorker(s, target)) continue;
            if (alreadyAttachedBy(self, s, target)) continue;
            _ = self.attach(s, target, s.auto_attach.wait_for_debugger) catch continue;
        }
        if (target.held and target.waiting.items.len == 0) {
            target.held = false;
            if (target.relay) |relay| relay.releaseHold();
        }
    }

    /// Whether session `s` auto-attaches the worker `target` (Chrome's
    /// auto-attachers): a dedicated worker on its page's sessions, while the
    /// tab shows that page - a nested one on its owner worker's - and shared
    /// and service workers on browser sessions; each with Target.setAutoAttach
    /// on and a filter that takes the worker's type.
    pub fn autoAttachesWorker(s: *targets.Session, target: *targets.Target) bool {
        if (!s.auto_attach.enabled or !s.auto_attach.filter.matches(target.type)) return false;
        return switch (target.type) {
            .worker => if (target.parent_target) |owner|
                s.kind == .worker and s.target == owner
            else
                s.kind == .page and s.target != null and s.target.?.context == target.context and s.target.?.tab == target.tab and s.target.?.page_number == target.page_number,
            .shared_worker => s.kind == .browser and s.target == null,
            .service_worker => (s.kind == .browser and s.target == null) or pageHasOriginOf(s, target),
            else => false,
        };
    }

    /// Whether `s` is a page session whose page has the service worker
    /// `target`'s scope's origin: Chromium's FrameAutoAttacher attaches a
    /// page's sessions to the service workers whose scope's origin is that
    /// of one of the page's frame URLs (content/browser/devtools/
    /// frame_auto_attacher.cc GetMatchingServiceWorkers, Chromium
    /// 157.0.8103.78, BSD-3: the rule reproduced; probe tmp/probes/
    /// cdpworker1/result-chrome-3.txt). Stated deviation (ruling
    /// cdpworker1-14, queue 153): the devtools thread knows a page's
    /// top-level URL only, so a same-origin iframe of another-origin page
    /// does not count.
    fn pageHasOriginOf(s: *targets.Session, target: *targets.Target) bool {
        if (s.kind != .page) return false;
        const page = s.target orelse return false;
        if (!mayRunServiceWorkersOf(target.context, page)) return false;
        const relay = target.relay orelse return false;
        const worker_origin = relay.origin() orelse return false;
        const page_origin = worker_relay.originOf(page.url) orelse return false;
        return std.mem.eql(u8, worker_origin, page_origin);
    }

    /// Whether the service workers of `page`'s origin may run in the renderer `context`: in any of its browser context, which has one
    /// of them for all of its tabs. It is in the one that registered it, or, where pages have processes, in one of the site's
    /// workers (GitHub #691, #2317).
    fn mayRunServiceWorkersOf(context: *targets.Context, page: *const targets.Target) bool {
        return page.context.group() == context.group();
    }

    /// After `page` committed a document (Chromium's FrameAutoAttacher::
    /// ReattachServiceWorkers from DidFinishNavigation; ruling
    /// cdpworker1-16): each of its auto-attaching sessions takes the running
    /// service workers of its new origin - not waiting, as Chrome reports
    /// them - and lets go of those of another.
    ///
    /// The dedicated workers of the page too (GitHub #1959). One that the
    /// back/forward cache keeps has its workers still, and they are the tab's
    /// no more: Chrome 160 detaches a client's sessions from them. It does not
    /// attach again when the page is shown again, and its client does not know
    /// then that a worker runs in the page; here it has a session on that one
    /// too, as after a load (wpt-results/lanes/cmds1/evidence/hunt/
    /// workerkept.txt; Firefox and Safari have no such protocol).
    fn rematchWorkers(self: *Server, page: *targets.Target) void {
        self.letGoOfWorkers(page);
        // An attach takes no session away.
        var at: usize = 0;
        while (at < self.sessions.items.len) : (at += 1) {
            const s = self.sessions.items[at];
            if (s.kind != .page or s.target != page) continue;
            for (self.target_list.items) |t| {
                if ((t.type != .service_worker and t.type != .worker) or !t.started or !autoAttachesWorker(s, t) or self.alreadyAttachedBy(s, t)) continue;
                _ = self.attach(s, t, false) catch continue;
            }
        }
    }

    /// The sessions of `page` let go of the workers that are its own no more.
    ///
    /// Each is found afresh: with a session its children go, and one of them
    /// may be the page's too, with a session on the worker of its own
    /// (GitHub #1853). So does Chromium
    /// (content/browser/devtools/protocol/target_handler.cc
    /// SetAttachedTargetsOfType: "Detaching a target ... can synchronously
    /// dispose child sessions").
    fn letGoOfWorkers(self: *Server, page: *targets.Target) void {
        while (for (self.sessions.items) |s| {
            if (sessionOnLeftWorker(s, page)) break s;
        } else null) |s| {
            // The workers of a dedicated one before it, each told, as Chrome 160
            // does (workerkept.txt) and as they are where the page ends them.
            var last = s;
            if (s.target.?.type == .worker) while (self.lastSessionWhere(last, sessionChildOf)) |child| {
                last = child;
            };
            self.detach(last, true);
        }
    }

    /// Whether `s` is on a worker that a session of `page`, its parent, attaches by itself no more.
    fn sessionOnLeftWorker(s: *targets.Session, page: *targets.Target) bool {
        const parent = s.parent orelse return false;
        const target = s.target orelse return false;
        if (parent.kind != .page or parent.target != page or !parent.auto_attach.enabled) return false;
        return switch (target.type) {
            .service_worker => target.started and !autoAttachesWorker(parent, target),
            .worker => target.parent_target == null and target.page_number != page.page_number,
            else => false,
        };
    }

    /// Whether `parent`'s auto-attaching has a session on `target`: one that its client asked for
    /// (Target.attachToTarget) is another, as in Chrome 160.
    pub fn alreadyAttachedBy(self: *Server, parent: *targets.Session, target: *targets.Target) bool {
        for (self.sessions.items) |s| if (s.parent == parent and s.target == target and s.by_auto_attach) return true;
        return false;
    }
};

fn eqlPath(path: []const u8, wanted: []const u8) bool {
    return std.mem.eql(u8, std.mem.trimEnd(u8, path, "/"), wanted);
}

/// /json/protocol: both pinned files' domains in one object, as Chrome
/// serves its compiled-in copy. OWNED by the caller.
pub fn protocolJson(allocator: Allocator) ![]u8 {
    const browser_text = @embedFile("browser_protocol.json");
    const js_text = @embedFile("js_protocol.json");
    // browser_protocol.json is {"version": ..., "domains": [ ... ]}: splice
    // js_protocol.json's domains in before its last "]".
    const browser_end = std.mem.lastIndexOfScalar(u8, browser_text, ']') orelse return error.InvalidProtocol;
    const js_start = (std.mem.indexOf(u8, js_text, "\"domains\"") orelse return error.InvalidProtocol);
    const js_open = std.mem.indexOfScalarPos(u8, js_text, js_start, '[') orelse return error.InvalidProtocol;
    const js_close = std.mem.lastIndexOfScalar(u8, js_text, ']') orelse return error.InvalidProtocol;
    return std.mem.concat(allocator, u8, &.{
        browser_text[0..browser_end],
        ",",
        js_text[js_open + 1 .. js_close],
        browser_text[browser_end..],
    });
}

// ============================================================================
// Tasks on the devtools thread
// ============================================================================

const StopTask = struct {
    fn run(_: *StopTask, server: *Server) void {
        // The pages of every Browser the server made end first (`endPages`):
        // nothing below then waits on one of them.
        server.endOwnedPages();
        // Every connection closes; every session detaches; every Browser the
        // server made stops; the default Browser loses its listener.
        while (server.connections.items.len > 0) {
            closeConnectionForStop(server, server.connections.items[server.connections.items.len - 1]);
        }
        for (server.contexts.items) |c| {
            c.door.close();
            if (!c.disposed) {
                c.disposed = true;
                server.uninstallSide(c, stopAbortAfterMs(server, c));
                if (c.owned) c.host.stop();
            }
        }
        server.devtools_done.store(1, .release);
    }
};

/// `Server.endPages` on the devtools thread.
const EndPagesTask = struct {
    fn run(_: *EndPagesTask, server: *Server) void {
        server.endOwnedPages();
    }
};

const AddConnection = struct {
    connection: *Connection,

    fn run(self: *AddConnection, server: *Server) void {
        // After StopTask (a connection accepted while the server stopped,
        // its task behind StopTask in the same batch): no StopTask will
        // close it, so it is closed now, as a dropped task's.
        if (server.devtools_done.load(.acquire) != 0) return self.drop(server.allocator);
        server.connections.append(server.allocator, self.connection) catch {
            self.drop(server.allocator);
            return;
        };
        // A pipe's and an in-process client's connection is a browser
        // session at once (no HTTP, no upgrade).
        if (self.connection.transport == .pipe or self.connection.transport == .local) {
            self.connection.mode.store(.pipe, .release);
            server.makeBrowserSession(self.connection) catch {};
        }
    }

    pub fn drop(self: *AddConnection, allocator: Allocator) void {
        _ = allocator;
        // Its writer waits on the outbound, its reader on the transport:
        // both end.
        self.connection.outbound.close();
        self.connection.shutdown();
        self.connection.release();
    }
};

const HttpTask = struct {
    connection: *Connection,
    request: OwnedRequest,

    fn run(self: *HttpTask, server: *Server) void {
        defer self.drop(server.allocator);
        server.handleHttp(self.connection, &self.request);
    }

    pub fn drop(self: *HttpTask, allocator: Allocator) void {
        self.request.deinit(allocator);
        self.connection.release();
    }
};

const MessageTask = struct {
    connection: *Connection,
    text: []u8,
    /// What its sender knows of it (`LocalLink.sendToPage`).
    for_page: ?ForPage = null,

    const ForPage = struct { session: [32]u8 = undefined, id: i64 };

    fn run(self: *MessageTask, server: *Server) void {
        defer self.drop(server.allocator);
        if (self.for_page) |*its| if (server.passToPage(self.connection, &its.session, its.id, self.text)) return;
        server.handleMessage(self.connection, self.text);
    }

    pub fn drop(self: *MessageTask, allocator: Allocator) void {
        allocator.free(self.text);
        self.connection.release();
    }
};

/// The end of a context that was disposed of: its Browsers' and then its
/// Profile's, on a thread of its own, since both wait for theirs. A page may be
/// inside one call that no stop reaches - a key that is derived, a sort of
/// millions of numbers - and the devtools thread has every client to answer
/// (GitHub #1880). A Profile used to end with the server alone: after some two
/// thousand contexts the process had no thread left for another (GitHub #1885).
///
/// Chrome answers Target.disposeBrowserContext when the context's tabs are gone,
/// and ends their processes, whatever they do.
///
/// The server's stop waits for it (`live_threads`).
const Ending = struct {
    server: *Server,
    /// The context's renderers, the later ones first, its first last. Each is
    /// `disposed` and has no target; the devtools thread reads nothing of them
    /// but that until `EndedTask` has them.
    renderers: []*targets.Context,
    /// The processes of those that have one each (GitHub #691): gone, and no more waited for,
    /// before the Profile ends.
    processes: std.ArrayList(*RemoteRenderer) = .empty,
    profile: ?*host_bridge.Profile,
    /// The page half of the session whose command disposes of the context.
    kept: ?struct { page: *PageSession, side: *BrowserSide } = null,

    fn start(server: *Server, first: *targets.Context) void {
        var count: usize = 0;
        for (server.contexts.items) |c| {
            if (c.group() == first) count += 1;
        }
        var self: Ending = .{ .server = server, .renderers = &.{}, .processes = server.takeRenderers(first), .profile = Server.takeProfile(first) };
        if (server.running_halves.page) |*half| if (half.side) |side| for (server.contexts.items) |c| {
            if (c.side != side or c.group() != first) continue;
            self.kept = .{ .page = half.page, .side = side };
            half.* = .{ .page = half.page, .side = null, .ends = true };
            break;
        };
        // Without the memory for it, or a thread: here and now.
        self.renderers = server.allocator.alloc(*targets.Context, count) catch return self.endOneByOne(first);
        var at: usize = 0;
        var i = server.contexts.items.len;
        while (i > 0) {
            i -= 1;
            const c = server.contexts.items[i];
            if (c == first or c.group() != first) continue;
            self.renderers[at] = c;
            at += 1;
        }
        self.renderers[at] = first;
        const own = server.allocator.create(Ending) catch return self.run();
        own.* = self;
        _ = server.live_threads.fetchAdd(1, .acq_rel);
        const thread = platform.spawnThread(.{ .name = .from("devtools-ending") }, main, own) catch {
            server.allocator.destroy(own);
            defer Connection.threadEndedOn(server);
            return self.run();
        };
        platform.detachThread(thread);
    }

    fn main(context: ?*anyopaque) callconv(.c) void {
        const own: *Ending = @ptrCast(@alignCast(context.?));
        const self = own.*;
        self.server.allocator.destroy(own);
        // The server's memory stands until this has been said.
        defer Connection.threadEndedOn(self.server);
        self.run();
    }

    fn run(self: Ending) void {
        for (self.renderers) |c| self.end(c);
        self.endProfile();
        // Dropped when the server stops: it frees what it lists.
        _ = self.server.postTask(EndedTask, .{ .first = self.renderers[self.renderers.len - 1], .renderers = self.renderers, .kept = if (self.kept) |k| k.page else null });
    }

    fn end(self: *const Ending, c: *targets.Context) void {
        const kept: ?*PageSession = if (self.kept) |k| (if (k.side == c.side) k.page else null) else null;
        browser_side.uninstallAndWaitAborting(c.side, stopAbortAfterMs(self.server, c), kept, if (c.owned) &self.server.leaves else null);
        if (c.owned) c.host.stop();
    }

    /// Once all its renderers were ended.
    fn endProfile(self: *const Ending) void {
        var processes = self.processes;
        if (comptime ipc.built_in) for (processes.items) |remote| remote.join();
        processes.deinit(self.server.allocator);
        if (self.profile) |profile| self.server.releaseProfile(profile);
    }

    /// `run`, with no memory for the list: the contexts stay listed until the
    /// server's stop.
    fn endOneByOne(self: *const Ending, first: *targets.Context) void {
        var i = self.server.contexts.items.len;
        while (i > 0) {
            i -= 1;
            const c = self.server.contexts.items[i];
            if (c != first and c.group() == first) self.end(c);
        }
        self.end(first);
        self.endProfile();
        _ = self.server.postTask(EndedTask, .{ .first = first, .renderers = &.{}, .kept = if (self.kept) |k| k.page else null });
    }
};

/// The devtools thread: an `Ending` is over. What its Browsers posted came before
/// this, so nothing names the contexts any more.
const EndedTask = struct {
    first: *targets.Context,
    renderers: []*targets.Context,
    kept: ?*PageSession,

    fn run(self: *EndedTask, server: *Server) void {
        server.checkDisposals(self.first);
        for (self.renderers) |c| {
            for (server.contexts.items, 0..) |listed, at| if (listed == c) {
                _ = server.contexts.orderedRemove(at);
                break;
            };
            server.freeContext(c);
        }
        self.drop(server.allocator);
    }

    pub fn drop(self: *EndedTask, allocator: Allocator) void {
        // Its command was answered on the devtools thread before this ran.
        if (self.kept) |page| page.discard();
        allocator.free(self.renderers);
    }
};

const OverrunTask = struct {
    connection: *Connection,

    fn run(self: *OverrunTask, server: *Server) void {
        defer self.connection.release();
        for (server.connections.items) |c| if (c == self.connection) return server.connectionOverrun(self.connection);
    }

    pub fn drop(self: *OverrunTask, allocator: Allocator) void {
        _ = allocator;
        self.connection.release();
    }
};

const ClosedTask = struct {
    connection: *Connection,

    fn run(self: *ClosedTask, server: *Server) void {
        defer self.connection.release();
        for (server.connections.items) |c| if (c == self.connection) {
            server.connectionClosed(self.connection);
            return;
        };
    }

    pub fn drop(self: *ClosedTask, allocator: Allocator) void {
        _ = allocator;
        self.connection.release();
    }
};

const TargetEventTask = struct {
    side: *BrowserSide,
    event: browser_side.TargetEvent,

    fn run(self: *TargetEventTask, server: *Server) void {
        defer self.drop(server.allocator);
        if (self.event == .traced) {
            const piece = self.event.traced;
            self.event.traced.bytes = &.{};
            return tracing.take(server, self.side, piece.thread, piece.bytes, piece.is_last);
        }
        server.handleTargetEvent(self.side, self.event);
    }

    pub fn drop(self: *TargetEventTask, allocator: Allocator) void {
        self.event.deinit(allocator);
    }
};

/// A Browser's worker's news (worker_relay.zig), on the devtools thread.
const WorkerEventTask = struct {
    event: worker_relay.WorkerEvent,

    fn run(self: *WorkerEventTask, server: *Server) void {
        server.handleWorkerEvent(self.event);
    }

    /// Not handled (the inbox closed): a hold no session took is released.
    pub fn drop(self: *WorkerEventTask, allocator: Allocator) void {
        self.event.drop(allocator);
    }
};

/// A site's shared and service workers want a process of their own, or need theirs no more
/// (html.worker_processes, GitHub #691).
const WorkersTask = struct {
    /// Compared alone (Server.contextOfWorkers).
    processes: *WorkerProcesses,
    home: u64,
    what: enum { start, end },

    fn start(context: *anyopaque, processes: *WorkerProcesses, home: u64) void {
        const server: *Server = @ptrCast(@alignCast(context));
        _ = server.postTask(WorkersTask, .{ .processes = processes, .home = home, .what = .start });
    }

    fn end(context: *anyopaque, processes: *WorkerProcesses, home: u64) void {
        const server: *Server = @ptrCast(@alignCast(context));
        _ = server.postTask(WorkersTask, .{ .processes = processes, .home = home, .what = .end });
    }

    fn run(self: *WorkersTask, server: *Server) void {
        const context = server.contextOfWorkers(self.processes) orelse return;
        switch (self.what) {
            .start => {
                const renderer = server.anotherRenderer(context) catch |err| {
                    log.warn("devtools: no process for a site's workers: {t}", .{err});
                    return self.processes.failed(self.home);
                };
                renderer.workers = self.home;
                // Before it has a worker: which of them wait for the sessions of pages in other processes.
                server.updateWorkerHolds();
                if (!renderer.side.remote.?.beWorkersHome(self.home)) {
                    self.processes.failed(self.home);
                    letGo(server, renderer);
                }
                server.keepOneReady();
            },
            .end => for (server.contexts.items) |c| if (c.workers == self.home and c.group() == context) return letGo(server, c),
        }
    }

    fn letGo(server: *Server, renderer: *targets.Context) void {
        renderer.workers = 0;
        renderer.began_again = false;
        server.retireIfUnused(renderer);
    }
};

/// Release a held tab on its Browser's thread.
pub const ReleaseTask = struct {
    side: *BrowserSide,
    tab: host_bridge.TabId,

    /// A tab that the client had made goes behind its making, in order. One that
    /// a page opened is let go in a pause of the thread's too, for a script may
    /// stand in window.open() for it (Browser.waitForRelease).
    fn post(page: *const targets.Target) void {
        const side = page.context.side;
        if (side.remote) |remote| return remote.tell(.{ .release_tab = .{ .tab = page.tab, .page_opened_it = page.opener != null } }) catch {};
        return postTo(side, page.tab, page.opener != null);
    }

    pub fn postTo(side: *BrowserSide, tab: host_bridge.TabId, page_opened_it: bool) void {
        const task = side.allocator.create(ReleaseTask) catch return;
        task.* = .{ .side = side.retain(), .tab = tab };
        _ = if (page_opened_it) host_bridge.postSessionMessage(side.host, task, run, drop) else side.host.post(task, run, drop);
    }

    fn run(context: ?*anyopaque, b: *host_bridge.Browser) void {
        const task: *ReleaseTask = @ptrCast(@alignCast(context.?));
        // Its side is held until here (BrowserSide.retain; GH #199).
        const side = task.side;
        const tab = task.tab;
        side.allocator.destroy(task);
        defer side.release();
        host_bridge.releaseTab(b, tab);
    }

    fn drop(context: ?*anyopaque) void {
        const task: *ReleaseTask = @ptrCast(@alignCast(context.?));
        const side = task.side;
        side.allocator.destroy(task);
        side.release();
    }
};

/// A connection's end for the server's own stop: as `connectionClosed`,
/// without the pipe's close request, and with what is queued still written.
fn closeConnectionForStop(server: *Server, connection: *Connection) void {
    while (server.lastSessionWhere(connection.id, Server.sessionOfConnection)) |s| server.detach(s, false);
    connection.implicit_session = null;
    // The writer writes what is queued (a Browser.close reply) and then
    // shuts the connection, which ends the reader; `stopThreads` shuts it
    // where the client does not take it. One that does not read has nothing
    // to wait for.
    if (connection.outbound.isOver()) connection.shutdown() else connection.outbound.finish();
    for (server.connections.items, 0..) |c, at| if (c == connection) {
        _ = server.connections.orderedRemove(at);
        server.lingering.append(server.allocator, connection) catch {
            connection.shutdown();
            connection.release();
        };
        break;
    };
}

/// What the devtools thread needs of a request (OWNED copies).
const OwnedRequest = struct {
    path: []u8,
    host: ?[]u8,
    origin: ?[]u8,
    upgrade: bool,
    ws_key: ?[]u8,
    ws_version: ?[]u8,

    fn from(allocator: Allocator, request: *const http.Request) Allocator.Error!OwnedRequest {
        var owned: OwnedRequest = .{ .path = &.{}, .host = null, .origin = null, .upgrade = request.isWebSocketUpgrade(), .ws_key = null, .ws_version = null };
        errdefer owned.deinit(allocator);
        owned.path = try allocator.dupe(u8, request.path());
        if (request.header("host")) |v| owned.host = try allocator.dupe(u8, v);
        if (request.header("origin")) |v| owned.origin = try allocator.dupe(u8, v);
        if (request.header("sec-websocket-key")) |v| owned.ws_key = try allocator.dupe(u8, v);
        if (request.header("sec-websocket-version")) |v| owned.ws_version = try allocator.dupe(u8, v);
        return owned;
    }

    fn deinit(self: *OwnedRequest, allocator: Allocator) void {
        allocator.free(self.path);
        if (self.host) |v| allocator.free(v);
        if (self.origin) |v| allocator.free(v);
        if (self.ws_key) |v| allocator.free(v);
        if (self.ws_version) |v| allocator.free(v);
    }
};

// ============================================================================
// Connections: a reader and a writer thread each
// ============================================================================

/// An in-process CDP client's end of its connection (`Server.openLocal`):
/// used by one thread. `send` posts a message as a connection's reader posts
/// one; `receive` takes what the server sent, in order, from the outbound a
/// writer thread would drain.
pub const LocalLink = struct {
    connection: *Connection,
    allocator: Allocator,
    /// Taken from the outbound and not yet returned by `receive`.
    pending: std.ArrayList(outbound.Item) = .empty,
    closed: bool = false,

    /// The MCP server's threads: what was read here for one call has gone (`Server.hasLetGo`).
    pub fn hasLetGo(self: *LocalLink) void {
        self.connection.server.hasLetGo();
    }

    /// Post `text` (copied) to the devtools thread. error.Closed once the
    /// connection has ended.
    pub fn send(self: *LocalLink, text: []const u8) !void {
        return self.post(text, null);
    }

    /// `send` for `text`, the command `id` of the session `session_id`, which nobody but that
    /// session's page answers: it goes to the page unread, and is read there (GitHub #691).
    pub fn sendToPage(self: *LocalLink, session_id: []const u8, id: i64, text: []const u8) !void {
        var pages: MessageTask.ForPage = .{ .id = id };
        if (session_id.len != pages.session.len) return self.post(text, null);
        @memcpy(&pages.session, session_id);
        return self.post(text, pages);
    }

    fn post(self: *LocalLink, text: []const u8, for_page: ?MessageTask.ForPage) !void {
        if (self.closed or self.connection.outbound.isClosed()) return error.Closed;
        const copy = try self.allocator.dupe(u8, text);
        if (!self.connection.server.postTask(MessageTask, .{ .connection = self.connection.retain(), .text = copy, .for_page = for_page })) return error.Closed;
    }

    /// The next message the server sent, OWNED (`allocator`); waits up to
    /// `timeout_ns` (null: until one comes). Null on timeout or when the
    /// connection has ended with nothing left.
    pub fn receive(self: *LocalLink, timeout_ns: ?u64) ?[]u8 {
        var waited = false;
        while (true) {
            while (self.pending.items.len > 0) {
                const item = self.pending.orderedRemove(0);
                if (item.kind == .message) return item.bytes;
                self.allocator.free(item.bytes);
            }
            if (self.closed) return null;
            const state = self.connection.outbound.takeAll(&self.pending) catch return null;
            if (self.pending.items.len > 0) continue;
            if (state.closed) {
                self.closed = true;
                return null;
            }
            // A timed wait that returned with nothing: the time is up (a
            // spurious return only shortens it; callers keep a deadline).
            if (timeout_ns) |ns| if (waited or ns == 0) return null;
            self.connection.outbound.wait(timeout_ns);
            waited = true;
        }
    }

    /// The moment, for `awaitMessage`. From any thread.
    pub fn now(self: *LocalLink) u32 {
        return self.connection.outbound.wake.load(.acquire);
    }

    /// Until the server has sent something that nobody has taken, or `wake` was called since `moment`, or for `timeout_ns`. From any thread;
    /// it may return for nothing.
    pub fn awaitMessage(self: *LocalLink, moment: u32, timeout_ns: u64) void {
        self.connection.outbound.waitSince(moment, timeout_ns);
    }

    /// Whoever is in `awaitMessage` returns from it.
    pub fn wake(self: *LocalLink) void {
        self.connection.outbound.wakeAll();
    }

    /// `outbound.Outbound.listen` of what the server sends.
    pub fn listen(self: *LocalLink, listener: ?outbound.Outbound.Listener) void {
        self.connection.outbound.listen(listener);
    }

    /// How many messages were taken from the server and not yet returned by `receive`.
    pub fn taken(self: *const LocalLink) usize {
        return self.pending.items.len;
    }

    /// How many messages the server has sent that nobody took. From any thread.
    pub fn queued(self: *LocalLink) usize {
        return self.connection.outbound.queued();
    }

    /// End the connection (its sessions detach, as a closed socket's) and
    /// free the link.
    pub fn close(self: *LocalLink) void {
        const server = self.connection.server;
        const id = self.connection.id;
        _ = server.postTask(ClosedTask, .{ .connection = self.connection.retain() });
        for (self.pending.items) |item| self.allocator.free(item.bytes);
        self.pending.deinit(self.allocator);
        // A last release frees the connection through the server, which the
        // open link keeps from stopping until the next line.
        self.connection.release();
        // No longer open: the server may stop from here on, and nothing
        // below reads it (`allocator` is the embedder's, copied).
        server.forgetLocalLink(id);
        self.allocator.destroy(self);
    }
};

pub const Connection = struct {
    server: *Server,
    /// Set by the devtools thread when it lists the connection.
    id: u32,
    transport: Transport,
    outbound: *outbound.Outbound,
    /// How the writer frames a message: set by the devtools thread when a
    /// WebSocket upgrade is accepted, or at once for the pipe.
    mode: std.atomic.Value(Mode) = .init(.http),
    refs: std.atomic.Value(u32) = .init(1),
    /// `shutdown` ran: the connection has ended. The pipe's reader ends when
    /// it sees this - shutdown(2) does nothing to a pipe, so a client that
    /// keeps its end open would otherwise hold the reader, and Server.stop
    /// with it, for ever; `pipe_wake` ends its wait.
    shut: std.atomic.Value(bool) = .init(false),
    /// A pipe's: what `shutdown` wakes the reader's and the writer's wait with
    /// (they have no timeout). Null for a socket, whose shutdown ends both.
    pipe_wake: ?platform.DevtoolsWake = null,
    /// The writer's: it has closed a pipe's writing end, for the client to find.
    write_end_closed: bool = false,
    /// The devtools thread's: the connection's own session (no sessionId).
    implicit_session: ?*targets.Session = null,

    pub const Transport = union(enum) {
        socket: platform.DevtoolsStream,
        pipe: platform.DevtoolsPipe,
        /// An in-process client (`LocalLink`: Crane's MCP server, lane
        /// mcp1): no descriptor, no reader or writer thread - the client
        /// posts its messages and takes its answers from the outbound itself.
        local,
    };

    pub const Mode = enum(u8) { http, websocket, pipe };

    fn create(server: *Server, transport: Transport) !*Connection {
        const self = try server.allocator.create(Connection);
        errdefer server.allocator.destroy(self);
        const pipe_wake: ?platform.DevtoolsWake = switch (transport) {
            .socket, .local => null,
            .pipe => try platform.devtoolsWakeNew(),
        };
        errdefer if (pipe_wake) |w| platform.devtoolsWakeClose(w);
        self.* = .{
            .server = server,
            .id = @atomicRmw(u32, &server.next_connection_id, .Add, 1, .monotonic),
            .transport = transport,
            .outbound = try outbound.Outbound.create(server.allocator),
            .pipe_wake = pipe_wake,
        };
        // The in-process client's queue is emptied by its watcher.
        if (transport != .local) {
            self.outbound.limit = server.options.unread_limit;
            self.outbound.on_overrun = .{ .context = self, .ring = overrun };
        }
        return self;
    }

    fn retain(self: *Connection) *Connection {
        _ = self.refs.fetchAdd(1, .monotonic);
        return self;
    }

    fn release(self: *Connection) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        switch (self.transport) {
            .socket => |s| platform.devtoolsClose(s),
            .pipe => |p| {
                platform.devtoolsClose(p.read);
                if (!self.write_end_closed) platform.devtoolsClose(p.write);
            },
            .local => {},
        }
        if (self.pipe_wake) |w| platform.devtoolsWakeClose(w);
        self.outbound.release();
        self.server.allocator.destroy(self);
    }

    /// Outbound.on_overrun, on the thread whose message found no room. The writer
    /// holds the connection: it ends only after `close`,
    /// which waits for this.
    fn overrun(context: *anyopaque) void {
        const self: *Connection = @ptrCast(@alignCast(context));
        _ = self.server.postTask(OverrunTask, .{ .connection = self.retain() });
    }

    /// End both directions: a socket's reader's read returns 0 and its writer's
    /// write fails; a pipe's waits are woken, and its descriptors close with
    /// the connection.
    fn shutdown(self: *Connection) void {
        self.shut.store(true, .release);
        switch (self.transport) {
            .socket => |s| platform.devtoolsShutdown(s),
            .pipe => platform.devtoolsWake(self.pipe_wake.?),
            // The client sees the outbound closed (`LocalLink.receive`).
            .local => {},
        }
    }

    fn startThreads(self: *Connection) !void {
        _ = self.server.live_threads.fetchAdd(2, .acq_rel);
        const reader = platform.spawnThread(.{ .name = .from("devtools-read") }, readerMain, self.retain()) catch |err| {
            self.release();
            self.threadEnded();
            self.threadEnded();
            return err;
        };
        platform.detachThread(reader);
        const writer = platform.spawnThread(.{ .name = .from("devtools-write") }, writerMain, self.retain()) catch |err| {
            self.release();
            self.threadEnded();
            // The reader runs on; shutting down ends it.
            self.shutdown();
            return err;
        };
        platform.detachThread(writer);
    }

    fn threadEnded(self: *Connection) void {
        threadEndedOn(self.server);
    }

    /// A reader or writer of `server` is done with every connection it held
    /// (its last touch of either): Server.stop may go on.
    fn threadEndedOn(server: *Server) void {
        _ = server.live_threads.fetchSub(1, .acq_rel);
        futexIo().futexWake(u32, &server.live_threads.raw, 1);
    }

    fn readStream(self: *Connection) platform.DevtoolsStream {
        return switch (self.transport) {
            .socket => |s| s,
            .pipe => |p| p.read,
            .local => unreachable, // no reader thread
        };
    }

    fn writeStream(self: *Connection) platform.DevtoolsStream {
        return switch (self.transport) {
            .socket => |s| s,
            .pipe => |p| p.write,
            .local => unreachable, // no writer thread
        };
    }

    fn readerMain(context: ?*anyopaque) callconv(.c) void {
        const self: *Connection = @ptrCast(@alignCast(context.?));
        const server = self.server;
        defer {
            _ = server.postTask(ClosedTask, .{ .connection = self.retain() });
            // The thread's reference goes BEFORE the thread says it ended:
            // Server.stop returns - and frees the server, whose allocator
            // frees a connection - once no reader or writer is live, so a
            // release after that could be the last one, made on a freed
            // server or after the embedder's allocator checked for leaks
            // (lane tpf: the replay tests' DebugAllocator reported the
            // Connection, its Outbound and its queue leaked).
            self.release();
            threadEndedOn(server);
        }
        switch (self.transport) {
            .socket => self.readSocket(),
            .pipe => self.readPipe(),
            .local => unreachable, // no reader thread
        }
    }

    /// The HTTP request head; then WebSocket frames if it was an upgrade.
    fn readSocket(self: *Connection) void {
        const allocator = self.server.allocator;
        var head: std.ArrayList(u8) = .empty;
        defer head.deinit(allocator);
        var chunk: [16 * 1024]u8 = undefined;
        var arena_state = std.heap.ArenaAllocator.init(allocator);
        defer arena_state.deinit();
        const request: http.Request = while (true) {
            const n = platform.devtoolsRead(self.readStream(), &chunk) catch return;
            if (n == 0) return;
            head.appendSlice(allocator, chunk[0..n]) catch return;
            switch (http.parseRequest(arena_state.allocator(), head.items) catch return) {
                .incomplete => continue,
                .bad => {
                    const bytes = http.response(allocator, 400, http.text_type, "") catch return;
                    self.outbound.pushRaw(bytes);
                    self.outbound.finish();
                    return self.drain();
                },
                .request => |r| break r,
            }
        };
        const owned = OwnedRequest.from(allocator, &request) catch return;
        const upgrade = owned.upgrade;
        if (!self.server.postTask(HttpTask, .{ .connection = self.retain(), .request = owned })) return;
        if (!upgrade) return self.drain();

        // WebSocket frames, from the bytes after the head on.
        var decoder = ws.Decoder.init(allocator);
        defer decoder.deinit();
        decoder.feed(head.items[request.head_len..]) catch return;
        while (true) {
            while (decoder.next() catch return) |event| {
                switch (event) {
                    .text => |text| {
                        if (!self.outbound.waitForRoom()) return self.drain();
                        const owned_text = allocator.dupe(u8, text) catch return;
                        if (!self.server.postTask(MessageTask, .{ .connection = self.retain(), .text = owned_text })) return;
                    },
                    // A CDP message is text; Chrome's server takes nothing
                    // else (RFC 6455 7.4.1: 1003 for data it cannot accept).
                    .binary => return self.closeWith(.unsupported_data),
                    .ping => |payload| {
                        const pong = ws.encodeFrame(allocator, .pong, payload) catch return;
                        self.outbound.pushRaw(pong);
                    },
                    .pong => {},
                    // 5.5.1: answer a close with a close, then end.
                    .close => return self.closeWith(.normal),
                    .fail => |code| return self.closeWith(code),
                }
            }
            const n = platform.devtoolsRead(self.readStream(), &chunk) catch return;
            if (n == 0) return;
            decoder.feed(chunk[0..n]) catch return;
        }
    }

    fn closeWith(self: *Connection, code: ws.CloseCode) void {
        const frame = ws.encodeClose(self.server.allocator, code) catch return;
        self.outbound.pushRaw(frame);
        self.outbound.finish();
        self.drain();
    }

    /// Read until the peer or the writer ends the connection.
    fn drain(self: *Connection) void {
        var chunk: [4096]u8 = undefined;
        while (true) {
            const n = platform.devtoolsRead(self.readStream(), &chunk) catch return;
            if (n == 0) return;
        }
    }

    /// --remote-debugging-pipe: messages separated by NUL
    /// (devtools_pipe_handler.cc PipeReader::ReadLoop, kNullCharacter).
    ///
    /// The reader ends at the client's EOF, or once its connection is shut,
    /// without the client's EOF. Chrome's PipeIOBase::Shutdown
    /// (devtools_pipe_handler.cc, BSD-3; reproduced, not copied) sets
    /// shutting_down_, "discards" the read end (shutdown(2) on POSIX, which
    /// ends a read of the socketpairs libuv gives a child's stdio, but not of
    /// a real pipe; CancelIoEx on Windows) and never waits for the reader:
    /// its join is a CONTINUE_ON_SHUTDOWN pool task. Crane's reader points
    /// at its server, which Server.stop frees once its readers end, so it
    /// may not be left behind: its wait (no timeout) is woken by `shutdown`
    /// (`pipe_wake`) and it checks `shut` - the reader ends at the
    /// connection's end, whatever the client does with its descriptors.
    fn readPipe(self: *Connection) void {
        const allocator = self.server.allocator;
        var pending: std.ArrayList(u8) = .empty;
        defer pending.deinit(allocator);
        var chunk: [64 * 1024]u8 = undefined;
        while (true) {
            if (self.shut.load(.acquire)) return;
            // Null: `shutdown` woke the wait.
            const n = (platform.devtoolsReadOrWake(self.readStream(), &chunk, self.pipe_wake.?) catch return) orelse return;
            if (n == 0) return;
            var rest = chunk[0..n];
            while (std.mem.indexOfScalar(u8, rest, 0)) |end| {
                pending.appendSlice(allocator, rest[0..end]) catch return;
                const message = pending.toOwnedSlice(allocator) catch return;
                if (!self.outbound.waitForRoom()) {
                    // Nothing more is heard of the client but its pipe's end.
                    allocator.free(message);
                    while ((platform.devtoolsReadOrWake(self.readStream(), &chunk, self.pipe_wake.?) catch return) orelse return != 0) {}
                    return;
                }
                if (!self.server.postTask(MessageTask, .{ .connection = self.retain(), .text = message })) return;
                rest = rest[end + 1 ..];
            }
            pending.appendSlice(allocator, rest) catch return;
            // Chrome's pipe reader caps a message at 256 MiB.
            if (pending.items.len > ws.max_message_bytes) return;
        }
    }

    fn writerMain(context: ?*anyopaque) callconv(.c) void {
        const self: *Connection = @ptrCast(@alignCast(context.?));
        const server = self.server;
        defer {
            // As the reader's: release, then say the thread ended.
            self.release();
            threadEndedOn(server);
        }
        const allocator = self.server.allocator;
        // What a page says in one go goes out in one write: each is a call of the
        // system, a wake of the client, and there are thirty for a small page.
        var together: std.ArrayList(u8) = .empty;
        defer together.deinit(allocator);
        var few: [64]outbound.Item = undefined;
        while (true) switch (self.outbound.next(&few, piece_bytes)) {
            .items => |items| {
                const written = self.write(items, &together);
                for (items) |item| allocator.free(item.bytes);
                server.hasLetGo();
                written catch break;
            },
            .ended => break,
            .overrun => {
                // The client has read as far as here, so it reads again.
                self.sayUnread() catch break;
                if (self.transport != .pipe) break;
                // Its own end is what it finds. The reader waits for the
                // client's, with which the browser ends.
                platform.devtoolsClose(self.transport.pipe.write);
                self.write_end_closed = true;
                self.outbound.close();
                return;
            },
        };
        // The writer is done: so is the connection.
        self.outbound.close();
        self.shutdown();
    }

    /// RFC 6455 7.4.1's 1008: the client did what this server does not take.
    fn sayUnread(self: *Connection) !void {
        if (self.mode.load(.acquire) != .websocket) return;
        var buffer: [ws.max_close_reason]u8 = undefined;
        const reason = std.fmt.bufPrint(&buffer, "This client does not read what it is sent: over {d} MB waited for it", .{self.server.options.unread_limit >> 20}) catch |err| invariant.unexpected(err, @src());
        const frame = try ws.encodeCloseFor(self.server.allocator, .policy_violation, reason);
        defer self.server.allocator.free(frame);
        try self.put(frame);
    }

    /// `items` in one write, with what frames each, put together in `together`; one
    /// larger than a piece as it is, without a second copy of it.
    fn write(self: *Connection, items: []const outbound.Item, together: *std.ArrayList(u8)) !void {
        const allocator = self.server.allocator;
        together.clearRetainingCapacity();
        for (items) |item| {
            var head: [ws.max_head_bytes]u8 = undefined;
            const before: []const u8, const after: []const u8 = switch (item.kind) {
                .raw => .{ "", "" },
                .message => switch (self.mode.load(.acquire)) {
                    .websocket => .{ ws.encodeHead(&head, .text, item.bytes.len), "" },
                    .pipe => .{ "", "\x00" },
                    // A message before an upgrade completed: nothing to send it on.
                    .http => continue,
                },
            };
            if (item.bytes.len <= piece_bytes) {
                try together.ensureUnusedCapacity(allocator, before.len + item.bytes.len + after.len);
                for ([_][]const u8{ before, item.bytes, after }) |part| together.appendSliceAssumeCapacity(part);
                continue;
            }
            for ([_][]const u8{ together.items, before, item.bytes, after }) |part| try self.put(part);
            together.clearRetainingCapacity();
        }
        try self.put(together.items);
    }

    /// What is written at a time: a stop, and a pipe's end, are seen between two.
    const piece_bytes = 64 * 1024;

    /// Write all of `bytes`, however long the client takes to read them.
    /// error.Shut: the connection has ended meanwhile.
    fn put(self: *Connection, bytes: []const u8) !void {
        const stream = self.writeStream();
        var rest = bytes;
        while (rest.len > 0) {
            if (self.shut.load(.acquire)) return error.Shut;
            const piece = rest[0..@min(rest.len, piece_bytes)];
            if (self.pipe_wake) |wake| {
                if (!try platform.devtoolsWriteOrWake(stream, .from(piece), wake)) return error.Shut;
            } else try platform.devtoolsWrite(stream, .from(piece));
            rest = rest[piece.len..];
        }
    }
};

/// A tab reserved for Target.createTarget whose target was closed before the
/// tab was made (Server.cancelled_tabs).
const CancelledTab = struct {
    context: *targets.Context,
    tab: host_bridge.TabId,
};

/// A navigation's wait on its tab's running script (Server.watchNavigate).
/// An abort asked for `tab`, renewed every `Server.abort_renew_ms` from
/// `next_ms` while it is pending, `left` times more.
const AbortWatch = struct {
    context: *targets.Context,
    tab: host_bridge.TabId,
    next_ms: i64,
    left: u32 = Server.abort_renewals,
};

/// What a tab was asked for whose thread may stand in a script for good: that is stopped at
/// `deadline_ms`, and where the page has a process, that is ended if it does not come to it all the same.
const PageWatch = struct {
    kind: Kind,
    context: *targets.Context,
    tab: host_bridge.TabId,
    deadline_ms: i64,
    /// Set once the thread has come to it. A reference; null: the tab's end shows that.
    marker: ?*NavigateMarker = null,
    /// The marker's number in a page's process (RemoteRenderer.mark); 0: it went to a
    /// Browser's thread.
    number: u64 = 0,
    /// A navigation's.
    goes: Server.Goes = .nowhere,
    /// The script that a navigation waits for was asked to stop.
    asked: bool = false,
    /// The process was ended.
    ended: bool = false,
    /// A navigation's, once its first marker has come: the document that it leaves (host_bridge.shownBy). (`marker` is null
    /// between two.)
    leaves: ?u64 = null,
    /// How often a page that closes is told yet that its time is over (`Server.tellings`).
    left: u32 = 0,
    /// When it was told to close, before it heard of that (BrowserHost.abortTabEnd).
    since_ns: u64 = 0,

    const Kind = enum {
        /// Page.navigate, Page.reload, Page.navigateToHistoryEntry.
        navigation,
        /// Page.close, whose tab may stay for its user.
        page_close,
        /// Target.closeTarget, and each page that closes (`watchClosing`).
        closing,
        /// A page that was left (`Server.leaveUnseen`): it may go on until then.
        unseen,
    };

    fn release(self: PageWatch) void {
        if (self.marker) |marker| marker.release();
    }

    /// The page's thread has come to it.
    fn letGoOfMarker(self: *PageWatch) void {
        self.release();
        self.marker = null;
        self.number = 0;
    }
};

/// What goes ahead of a navigation to the Browser's thread, or behind a close: run there,
/// neither is held behind a script. Two references - the
/// watch's and the posted marker's - and that of who asks later (`watchScript`); the last
/// release frees it, on either thread.
const NavigateMarker = struct {
    allocator: Allocator,
    tab: host_bridge.TabId,
    refs: std.atomic.Value(u32) = .init(2),
    /// It ran there, or went with its Browser: no script stands before it.
    passed: @import("renderer_messages.zig").Passed = .{},

    fn create(allocator: Allocator, tab: host_bridge.TabId) Allocator.Error!*NavigateMarker {
        const self = try allocator.create(NavigateMarker);
        self.* = .{ .allocator = allocator, .tab = tab };
        return self;
    }

    fn retain(self: *NavigateMarker) *NavigateMarker {
        _ = self.refs.fetchAdd(1, .monotonic);
        return self;
    }

    fn release(self: *NavigateMarker) void {
        if (self.refs.fetchSub(1, .acq_rel) == 1) self.allocator.destroy(self);
    }

    fn run(context: ?*anyopaque, b: *host_bridge.Browser) void {
        const self: *NavigateMarker = @ptrCast(@alignCast(context.?));
        self.passed.say(host_bridge.shownBy(b, self.tab));
        self.release();
    }

    fn drop(context: ?*anyopaque) void {
        const self: *NavigateMarker = @ptrCast(@alignCast(context.?));
        self.passed.say(.{});
        self.release();
    }
};

test "Browser.getVersion's product is Crane/<build.zig.zon's version>, whole, as Chrome's names its full version" {
    const defaults: Options = .{ .default_host = undefined };
    try std.testing.expectEqualStrings("Crane/" ++ build_options.crane_version, defaults.product);
}

test "Browser.getVersion's revision is @<commit> for a hex commit, empty when the build names none" {
    try std.testing.expectEqualStrings("@0123456789abcdef0123456789abcdef01234567", comptime revisionOf("0123456789abcdef0123456789abcdef01234567"));
    try std.testing.expectEqualStrings("", comptime revisionOf("unknown"));
    try std.testing.expectEqualStrings("", comptime revisionOf(""));
    const defaults: Options = .{ .default_host = undefined };
    try std.testing.expectEqualStrings(comptime revisionOf(build_options.crane_git_sha), defaults.revision);
}

test "a crash that nobody hears of any more, for the server has ended, takes along what was kept of the page" {
    const keep = try std.testing.allocator.create(browser_side.CrashKeep);
    keep.* = .{ .allocator = std.testing.allocator };
    var task: TargetEventTask = .{ .side = undefined, .event = .{ .crashed = keep } };
    task.drop(std.testing.allocator);
}
