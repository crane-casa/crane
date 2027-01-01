//! A WebDriver session (W3C WebDriver 8): a DevTools server of its own, and a client of that.
//!
//! chromedriver, geckodriver and safaridriver are clients of a browser, and so is this one: windows
//! are targets, a navigation is `Page.navigate` and the events that say what became of it, a prompt is
//! `Page.javascriptDialogOpening`. What a command does in a document is the remote end's, on the
//! page's thread (remote.zig), and `Crane.webDriverCommand` carries it there
//! (src/devtools/domains/crane_webdriver.zig). So the session does not know whether its pages are
//! threads of this process or processes of their own (GitHub #691), where one that ends takes
//! nothing of another window's with it.
//!
//! Each session has a server for itself, with a Profile of its own: sessions share nothing, and the
//! server's address is the session's `se:cdp`, by which a DevTools client drives the same pages. A
//! window handle is its tab's id (WebDriver BiDi: the top-level browsing context's navigable id).

const std = @import("std");
const Allocator = std.mem.Allocator;
const browser_mod = @import("browser");
const devtools = @import("devtools");
const platform = @import("platform");
const capabilities = @import("capabilities.zig");
const Wanted = capabilities.Wanted;
const protocol = @import("webdriver_remote").protocol;
const remote_end = @import("webdriver_remote").remote_end;
const state_commands = @import("webdriver_remote").state_commands;
const cookiestore = @import("cookiestore");
const permissions = @import("permissions");
const Client = devtools.mcp.client.Client;
const Deadline = devtools.mcp.client.Deadline;
const Response = devtools.mcp.client.Response;
const commands_in_pages = devtools.crane_webdriver;
const Value = std.json.Value;

const log = std.log.scoped(.webdriver);

/// How long a command may take that waits for no page.
const command_ms: u32 = 30_000;

/// Why a command is not done.
pub const Error = error{
    /// The current window is closed, or there is none.
    NoSuchWindow,
    /// The page of the current window has crashed.
    TabCrashed,
    /// It took longer than its timeout.
    Timeout,
    InvalidUrl,
    /// No page came of a navigation: nobody listens there, say (`failure`).
    NoPage,
    /// The same, for its certificate is none that the browser trusts.
    InsecureCertificate,
    NoSuchAlert,
    ElementNotInteractable,
    UnexpectedAlertOpen,
    /// The body of the request is no JSON.
    InvalidJson,
    /// The session's browser ends, or did not do what it was asked.
    BrowserGone,
    OutOfMemory,
};

/// How a server starts its pages' processes. Always null in a build that has every page in its one process.
pub const PageProcesses = @FieldType(devtools.ServerOptions, "page_processes");

pub const Session = struct {
    allocator: Allocator,
    id: []const u8,
    timeouts: protocol.Timeouts,
    pages: Pages,
    server: *devtools.Server,
    link: *devtools.LocalLink,

    /// One command at a time has it from its beginning to its answer (`beginTurn`).
    turn: std.Io.Mutex = .init,
    /// Who has the turn has ended the session: whoever comes after that finds none.
    is_over: bool = false,
    /// Those that have it: the manager until its end, and each command.
    holds: std.atomic.Value(usize) = .init(1),

    /// Whoever uses what is below holds it: a command, and between two commands the listener.
    lock: std.Io.Mutex = .init,
    client: Client,
    /// Its windows, in the order in which they opened. OWNED.
    windows: std.ArrayListUnmanaged(*Window) = .empty,
    /// Those that closed while somebody had the lock: a call in one still has its names.
    closed: std.ArrayListUnmanaged(*Window) = .empty,
    /// The current top-level browsing context (11), by its handle. Null: it was closed, and no
    /// other was switched to.
    current: ?u64 = null,
    /// A prompt opened in the current window since the command began that set this back.
    was_prompted: bool = false,
    /// There was no memory for something that a page said.
    is_deaf: bool = false,
    /// The message of the prompt that a command was refused for last (`refusedFor`). OWNED.
    refused_text: ?[]u8 = null,
    /// Why no page came of the last navigation of `error.NoPage` or `error.InsecureCertificate`: the network's name of it. OWNED.
    failure: ?[]u8 = null,
    /// The session as its client wanted it (7), but for the timeouts, which it may change.
    wanted: Wanted,
    /// Where the strings of `wanted` are.
    memory: std.heap.ArenaAllocator.State,

    listener: Listener,

    pub const Options = struct {
        /// The testing APIs (BrowserConfig.enable_test_utils, GitHub #601).
        enable_test_utils: bool = false,
        /// Certificates that are trusted beside the system's (BrowserConfig.ca_bundle_path). BORROWED.
        ca_bundle: ?[]const u8 = null,
        /// What the client asks for (7), BORROWED.
        wanted: Wanted = .{},
        /// Every window has a process of its own, started as this says. Null: all of them are
        /// threads of this process.
        page_processes: PageProcesses = null,
    };

    /// Where the session's pages are.
    const Pages = union(enum) {
        /// On the thread of one Browser of this process.
        host: *browser_mod.BrowserHost,
        /// In processes of their own, which share this of it.
        profile: *browser_mod.Profile,

        fn end(self: Pages) void {
            switch (self) {
                .host => |host| host.stop(),
                .profile => |profile| profile.release(),
            }
        }
    };

    /// OWNED, all of it.
    const Prompt = struct {
        kind: []u8,
        message: []u8,
        default_text: []u8,
        /// Send Alert Text's text, which Accept Alert answers it with.
        typed: ?[]u8 = null,

        fn deinit(self: Prompt, allocator: Allocator) void {
            for ([_][]u8{ self.kind, self.message, self.default_text, self.typed orelse &.{} }) |text| allocator.free(text);
        }
    };

    /// A tab, as far as the events say.
    const Window = struct {
        id: u64,
        target: []u8,
        session: []u8,
        has_crashed: bool = false,
        /// The prompt that is open in it (16).
        prompt: ?Prompt = null,
        /// The window on the same thread in whose prompt that thread stands, by its id: this one's page answers nothing either.
        held_by: ?u64 = null,
        /// The remote end's current browsing context is the top-level one again from the next
        /// command on: after a navigation (10) and Switch To Window (11.3).
        starts_at_top: bool = false,
        /// The loader of its document, and of one that is on its way.
        loader: [32]u8 = @splat(0),
        coming: ?[32]u8 = null,
        /// Its document has loaded.
        is_loaded: bool = false,
        /// Something came of the navigation that a command waits for (`await`).
        has_moved: bool = false,
        /// Its page did not answer `settle`, and has said nothing since.
        is_busy: bool = false,
        /// Why no page came of the navigation that a command waits for, by the network's name of it. OWNED.
        failure: ?[]u8 = null,
        /// How large the client has made it (Set Window Rect), or the one that was the current one when it was opened. Null: nobody has.
        size: ?Size = null,

        const Size = struct { width: i64, height: i64 };

        fn destroy(self: *Window, allocator: Allocator) void {
            self.dropPrompt(allocator);
            self.dropFailure(allocator);
            allocator.free(self.target);
            allocator.free(self.session);
            allocator.destroy(self);
        }

        fn dropPrompt(self: *Window, allocator: Allocator) void {
            if (self.prompt) |prompt| prompt.deinit(allocator);
            self.prompt = null;
        }

        fn dropFailure(self: *Window, allocator: Allocator) void {
            if (self.failure) |text| allocator.free(text);
            self.failure = null;
        }

        /// "Wait for navigation to complete" (10.1), the page load strategy "normal": what was
        /// asked for came to something, nothing else is on its way, and the document has loaded.
        fn isThere(self: *const Window, before: *const [32]u8) bool {
            if (!self.has_moved or self.coming != null) return false;
            return self.is_loaded or std.mem.eql(u8, &self.loader, before);
        }
    };

    /// A new session, with a browser of its own. `allocator` must be thread-safe.
    pub fn init(allocator: Allocator, options: Options) !*Session {
        const self = try allocator.create(Session);
        errdefer allocator.destroy(self);
        const id = try protocol.generateSessionId(allocator);
        errdefer allocator.free(id);
        var memory: std.heap.ArenaAllocator = .init(allocator);
        errdefer memory.deinit();
        var wanted = options.wanted;
        if (wanted.proxy == .manual) inline for (.{ "http", "https", "no_proxy" }) |name| {
            if (@field(wanted.proxy.manual, name)) |text| @field(wanted.proxy.manual, name) = try memory.allocator().dupe(u8, text);
        };
        const config: browser_mod.BrowserConfig = .{
            .snapshot_path = "", // Disable snapshot for faster startup in tests
            .enable_test_utils = options.enable_test_utils,
            .accept_insecure_certs = options.wanted.accept_insecure_certs,
            .ca_bundle_path = options.ca_bundle,
            .proxy = wanted.proxy,
            // The webdriver-active flag (8.1 step 14), from the first page on.
            .enable_automation = true,
        };
        const pages = pagesOf(allocator, options, config) catch |err| {
            log.err("no browser for a session: {t}", .{err});
            return error.SessionNotCreated;
        };
        errdefer pages.end();
        const server = devtools.Server.start(allocator, switch (pages) {
            .host => |host| .{ .port = 0, .default_host = host },
            .profile => |profile| .{ .port = 0, .page_processes = options.page_processes, .default_profile = profile, .context_config = config },
        }) catch |err| {
            log.err("no DevTools server for a session: {t}", .{err});
            return error.SessionNotCreated;
        };
        errdefer server.stop();
        const link = try server.openLocal();
        errdefer link.close();
        self.* = .{
            .allocator = allocator,
            .id = id,
            .timeouts = wanted.timeouts,
            .wanted = wanted,
            .memory = memory.state,
            .pages = pages,
            .server = server,
            .link = link,
            .client = .{ .allocator = allocator, .link = link },
            .listener = .{ .session = self },
        };
        self.client.sink = .{ .context = self, .on_event = onEvent, .fate = fateOf };
        errdefer self.forget();
        // Every tab is this session's from its first moment: a page waits in window.open() until it
        // is one, so that no prompt of its opens unheard.
        try self.command("", "Target.setAutoAttach", "{\"autoAttach\":true,\"waitForDebuggerOnStart\":true,\"flatten\":true,\"filter\":[{\"type\":\"page\"}]}");
        if (self.windows.items.len == 0) return error.SessionNotCreated;
        // The first window is the session's first top-level browsing context.
        self.current = self.windows.items[0].id;
        try self.listener.start();
        return self;
    }

    fn pagesOf(allocator: Allocator, options: Options, config: browser_mod.BrowserConfig) !Pages {
        if (options.page_processes == null) return .{ .host = try .start(allocator, config) };
        return .{ .profile = try .create(allocator, .{ .enable_test_utils = options.enable_test_utils }) };
    }

    /// The session ends, and its browser with every window, none of which is asked.
    pub fn deinit(self: *Session) void {
        self.listener.stop();
        // Nothing of its page goes on while a prompt is open.
        while (for (self.windows.items) |window| {
            if (window.prompt != null) break window;
        } else null) |window| self.answerPrompt(window, false, "");
        self.link.close();
        self.server.stop();
        self.pages.end();
        self.forget();
        self.allocator.free(self.id);
        self.memory.promote(self.allocator).deinit();
        self.allocator.destroy(self);
    }

    fn forget(self: *Session) void {
        self.forgetClosed();
        self.closed.deinit(self.allocator);
        for (self.windows.items) |window| window.destroy(self.allocator);
        self.windows.deinit(self.allocator);
        if (self.refused_text) |text| self.allocator.free(text);
        if (self.failure) |text| self.allocator.free(text);
    }

    /// The commands of a session come one after the other, whatever threads its clients' requests are on.
    pub fn beginTurn(self: *Session) void {
        std.Io.Threaded.mutexLockUncancelable(&self.turn);
    }

    pub fn endTurn(self: *Session) void {
        std.Io.Threaded.mutexUnlock(&self.turn);
    }

    fn acquire(self: *Session) void {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        self.forgetClosed();
    }

    fn forgetClosed(self: *Session) void {
        while (self.closed.pop()) |window| window.destroy(self.allocator);
    }

    fn release(self: *Session) void {
        std.Io.Threaded.mutexUnlock(&self.lock);
    }

    /// Between two commands somebody hears what the pages say: a new tab waits for its session, and a
    /// page's departure for its answer. (The MCP server has the same: src/devtools/mcp/watcher.zig.)
    const Listener = struct {
        session: *Session,
        bell: std.atomic.Value(u32) = .init(0),
        is_stopping: std.atomic.Value(bool) = .init(false),
        thread: ?platform.Thread = null,

        fn start(self: *Listener) !void {
            self.thread = try platform.spawnThread(.{ .name = .from("webdriver-events") }, main, self);
            self.session.link.listen(.{ .context = self, .pushed = pushed });
            self.ring();
        }

        fn stop(self: *Listener) void {
            self.session.link.listen(null);
            self.is_stopping.store(true, .release);
            self.ring();
            if (self.thread) |thread| platform.joinThread(thread);
            self.thread = null;
        }

        fn ring(self: *Listener) void {
            _ = self.bell.fetchAdd(1, .release);
            std.Io.Threaded.global_single_threaded.io().futexWake(u32, &self.bell.raw, 1);
        }

        fn pushed(context: *anyopaque, _: usize) void {
            const self: *Listener = @ptrCast(@alignCast(context));
            self.ring();
        }

        fn main(context: ?*anyopaque) callconv(.c) void {
            const self: *Listener = @ptrCast(@alignCast(context.?));
            while (!self.is_stopping.load(.acquire)) {
                const seen = self.bell.load(.acquire);
                self.session.acquire();
                _ = self.session.client.pump(0) catch {};
                self.session.release();
                std.Io.Threaded.global_single_threaded.io().futexWaitTimeout(u32, &self.bell.raw, seen, .none) catch {};
            }
        }
    };

    // ------------------------------------------------------------------ events

    fn onEvent(context: *anyopaque, method: []const u8, params: Value, session: []const u8) void {
        const self: *Session = @ptrCast(@alignCast(context));
        self.heard(method, params, session) catch {
            self.is_deaf = true;
        };
    }

    fn fateOf(context: *anyopaque, session: []const u8) devtools.mcp.client.Fate {
        const self: *const Session = @ptrCast(@alignCast(context));
        const window = self.windowOf(session) orelse return .closed;
        return if (window.has_crashed) .crashed else .open;
    }

    const Event = enum {
        @"Target.attachedToTarget",
        @"Target.detachedFromTarget",
        @"Page.frameStartedNavigating",
        @"Page.frameNavigated",
        @"Page.navigatedWithinDocument",
        @"Page.lifecycleEvent",
        @"Page.frameStoppedLoading",
        @"Page.javascriptDialogOpening",
        @"Page.javascriptDialogClosed",
        @"Crane.heldByDialog",
        @"Crane.navigationFailed",
        @"Inspector.targetCrashed",
        @"Inspector.targetReloadedAfterCrash",
    };

    fn heard(self: *Session, method: []const u8, params: Value, session: []const u8) Allocator.Error!void {
        const event = std.meta.stringToEnum(Event, method) orelse return;
        switch (event) {
            .@"Target.attachedToTarget" => return self.attached(params),
            .@"Target.detachedFromTarget" => return self.detached(textOf(params, "sessionId")),
            else => {},
        }
        const window = self.windowOf(session) orelse return;
        window.is_busy = false;
        // (What is said of a frame within the page is said of its id.)
        const frame = member(params, "frame") orelse params;
        const id = if (member(params, "frame") == null) textOf(params, "frameId") else textOf(frame, "id");
        const is_top = std.mem.eql(u8, id, window.target);
        switch (event) {
            .@"Target.attachedToTarget", .@"Target.detachedFromTarget" => {},
            .@"Page.frameStartedNavigating" => if (is_top) {
                const kind = textOf(params, "navigationType");
                if (std.mem.eql(u8, kind, "sameDocument") or std.mem.eql(u8, kind, "historySameDocument")) return;
                window.coming = loaderOf(params);
            },
            // A document of the back/forward cache is there again, and has loaded.
            .@"Page.frameNavigated" => if (is_top and std.mem.eql(u8, textOf(params, "type"), "BackForwardCacheRestore")) {
                window.loader = loaderOf(frame);
                window.coming = null;
                window.is_loaded = true;
                window.has_moved = true;
            },
            .@"Page.navigatedWithinDocument" => if (is_top) {
                window.has_moved = true;
            },
            .@"Page.lifecycleEvent" => if (is_top) {
                const loader = loaderOf(params);
                const name = textOf(params, "name");
                if (std.mem.eql(u8, name, "init")) {
                    window.loader = loader;
                    window.is_loaded = false;
                    window.has_moved = true;
                    if (window.coming) |coming| if (std.mem.eql(u8, &coming, &loader)) {
                        window.coming = null;
                    };
                } else if (std.mem.eql(u8, name, self.loadedAt()) and std.mem.eql(u8, &loader, &window.loader)) window.is_loaded = true;
            },
            .@"Page.frameStoppedLoading" => if (is_top) {
                // What was on its way never comes: a download, a 204, a page that was stopped.
                if (window.coming != null) window.has_moved = true else window.is_loaded = true;
                window.coming = null;
            },
            .@"Page.javascriptDialogOpening" => {
                // 16: "beforeunload prompts are never shown when there's an active HTTP-only session", whatever its capabilities say: those are for a session with WebDriver BiDi, which Crane has none
                // of yet (GitHub #297).
                if (std.mem.eql(u8, textOf(params, "type"), "beforeunload")) return self.client.post("Page.handleJavaScriptDialog", "{\"accept\":true}", window.session) catch |err| switch (err) {
                    error.OutOfMemory => error.OutOfMemory,
                    else => {},
                };
                if (self.current == window.id) self.was_prompted = true;
                window.dropPrompt(self.allocator);
                window.prompt = try promptOf(self.allocator, params);
            },
            .@"Page.javascriptDialogClosed" => window.dropPrompt(self.allocator),
            .@"Crane.heldByDialog" => {
                window.held_by = if (devtools.ids.parseFrameId(textOf(params, "targetId"))) |token| token.navigable_id else null;
                if (window.held_by != null and self.current == window.id) self.was_prompted = true;
            },
            .@"Crane.navigationFailed" => {
                const text = try self.allocator.dupe(u8, textOf(params, "errorText"));
                window.dropFailure(self.allocator);
                window.failure = text;
            },
            .@"Inspector.targetCrashed" => window.has_crashed = true,
            .@"Inspector.targetReloadedAfterCrash" => window.has_crashed = false,
        }
    }

    fn promptOf(allocator: Allocator, params: Value) Allocator.Error!Prompt {
        var texts: [3][]u8 = undefined;
        var made: usize = 0;
        errdefer for (texts[0..made]) |text| allocator.free(text);
        for ([_][]const u8{ textOf(params, "type"), textOf(params, "message"), textOf(params, "defaultPrompt") }, &texts) |text, *copy| {
            copy.* = try allocator.dupe(u8, text);
            made += 1;
        }
        return .{ .kind = texts[0], .message = texts[1], .default_text = texts[2] };
    }

    /// The window whose prompt holds the current one's page up: itself, or another one on the same thread.
    fn held(self: *const Session) ?*Window {
        const current = self.windowById(self.current orelse return null) orelse return null;
        if (current.prompt != null) return current;
        const other = self.windowById(current.held_by orelse return null) orelse return null;
        return if (other.prompt != null) other else null;
    }

    /// A tab has opened, and waits until it is a window of the session.
    fn attached(self: *Session, params: Value) Allocator.Error!void {
        const info = member(params, "targetInfo") orelse return;
        const target = textOf(info, "targetId");
        const token = devtools.ids.parseFrameId(target) orelse return;
        const window = try self.allocator.create(Window);
        errdefer self.allocator.destroy(window);
        window.* = .{ .id = token.navigable_id, .target = try self.allocator.dupe(u8, target), .session = &.{} };
        errdefer self.allocator.free(window.target);
        window.session = try self.allocator.dupe(u8, textOf(params, "sessionId"));
        errdefer self.allocator.free(window.session);
        try self.closed.ensureTotalCapacity(self.allocator, self.closed.items.len + self.windows.items.len + 1);
        try self.windows.append(self.allocator, window);
        for ([_][2][]const u8{
            .{ "Page.enable", "{}" },
            .{ "Inspector.enable", "{}" },
            .{ "Crane.enable", "{}" },
            .{ "Page.setLifecycleEventsEnabled", "{\"enabled\":true}" },
            .{ "Runtime.runIfWaitingForDebugger", "{}" },
        }) |its| self.client.post(its[0], its[1], window.session) catch |err| if (err == error.OutOfMemory) return error.OutOfMemory;
    }

    fn detached(self: *Session, session: []const u8) void {
        for (self.windows.items, 0..) |window, i| if (std.mem.eql(u8, window.session, session)) {
            // (Its place is there since it opened.)
            return self.closed.appendAssumeCapacity(self.windows.orderedRemove(i));
        };
    }

    fn windowOf(self: *const Session, session: []const u8) ?*Window {
        for (self.windows.items) |window| if (std.mem.eql(u8, window.session, session)) return window;
        return null;
    }

    fn windowById(self: *const Session, id: u64) ?*Window {
        for (self.windows.items) |window| if (window.id == id) return window;
        return null;
    }

    /// The current top-level browsing context's. It may be gone after any call.
    fn currentWindow(self: *const Session) Error!*Window {
        return self.windowById(self.current orelse return error.NoSuchWindow) orelse error.NoSuchWindow;
    }

    // ------------------------------------------------------------------ asking

    fn errorOf(err: anyerror) Error {
        return switch (err) {
            error.PageCrashed => error.TabCrashed,
            error.PageClosed => error.NoSuchWindow,
            error.Timeout => error.Timeout,
            error.OutOfMemory => error.OutOfMemory,
            else => error.BrowserGone,
        };
    }

    /// `method`, which is refused only where the browser is at its end.
    fn command(self: *Session, session: []const u8, method: []const u8, params: []const u8) Error!void {
        var answer = self.client.call(method, params, session, command_ms) catch |err| return errorOf(err);
        defer answer.deinit();
        if (answer.errorMessage()) |message| {
            log.warn("{s}: {s}", .{ method, message });
            return error.BrowserGone;
        }
    }

    /// `method`'s answer, or null where a prompt opened first: the page stands in it.
    fn unlessPrompted(self: *Session, session: []const u8, method: []const u8, params: []const u8, timeout_ms: u32) Error!?Response {
        return self.client.callOrAbort(method, params, session, timeout_ms, &self.was_prompted) catch |err| if (err == error.Aborted) null else errorOf(err);
    }

    /// How long a page may take for what the command before had it queue, before the browser's own answer
    /// is what it is: a page that is busy with something else says nothing about its window. It is
    /// asked no more until it has said something. (Chrome 160 answers the commands about windows from
    /// the browser alone, in 8 ms beside such a page.)
    const settle_ms = 1000;

    /// The current page has done what the command before had it queue: it may have closed its window.
    fn settle(self: *Session) Error!void {
        const window = self.currentWindow() catch return;
        if (window.has_crashed or window.is_busy or self.held() != null) return;
        self.was_prompted = false;
        var answer = self.client.callTextOrAbort(commands_in_pages.method, "{\"command\":\"" ++ @tagName(remote_end.Command.settle) ++ "\"}", window.session, settle_ms, &self.was_prompted) catch |err| return switch (err) {
            error.OutOfMemory, error.Closed => errorOf(err),
            error.Timeout => {
                window.is_busy = true;
            },
            // It went, or it stands in a prompt.
            else => {},
        };
        answer.deinit();
    }

    /// Global Privacy Control's two commands: what the session's person asks, after `asked` is it where that is
    /// given. It is the session's browser's, and each window's next page has it.
    pub fn globalPrivacyControl(self: *Session, asked: ?bool) Error!bool {
        self.acquire();
        defer self.release();
        var answer = (if (asked) |gpc|
            self.client.call("Browser.setGlobalPrivacyControl", if (gpc) "{\"gpc\":true}" else "{\"gpc\":false}", "", command_ms)
        else
            self.client.call("Browser.getGlobalPrivacyControl", "{}", "", command_ms)) catch |err| return errorOf(err);
        defer answer.deinit();
        const gpc = member(answer.result() orelse return error.BrowserGone, "gpc") orelse return error.BrowserGone;
        return gpc == .bool and gpc.bool;
    }

    /// Everything that the browser has said by now is heard after this: an answer of its own comes
    /// behind it.
    fn catchUp(self: *Session) Error!void {
        try self.settle();
        var answer = self.client.call("Browser.getVersion", "{}", "", command_ms) catch |err| return errorOf(err);
        answer.deinit();
    }

    // -------------------------------------------------------------- navigation

    /// Navigate To (10.1): as the browser's address bar does, and until the page has loaded.
    pub fn navigate(self: *Session, url: []const u8) Error!void {
        self.acquire();
        defer self.release();
        const window = try self.currentWindow();
        const params = try std.fmt.allocPrint(self.allocator, "{{\"url\":{f}}}", .{std.json.fmt(url, .{})});
        defer self.allocator.free(params);
        var wait: Wait = .begin(self, window);
        var answer = try self.unlessPrompted(window.session, "Page.navigate", params, wait.leftMs()) orelse return;
        defer answer.deinit();
        const result = answer.result() orelse return error.InvalidUrl;
        // An address that is there to make the page crash: the navigation is over before the crash is told.
        if (browser_mod.Browser.isCrashAddress(self.allocator, url)) return wait.untilCrashed();
        // It stayed in its document, or no document comes: a download, a 204, a javascript: address.
        if (textOf(result, "loaderId").len == 0 or std.mem.eql(u8, textOf(result, "errorText"), "net::ERR_ABORTED")) return;
        return wait.finish();
    }

    /// Refresh (10.5).
    pub fn refresh(self: *Session) Error!void {
        self.acquire();
        defer self.release();
        const window = try self.currentWindow();
        var wait: Wait = .begin(self, window);
        var answer = try self.unlessPrompted(window.session, "Page.reload", "{}", wait.leftMs()) orelse return;
        defer answer.deinit();
        return wait.finish();
    }

    /// Back (10.3) and Forward (10.4), a step of the history; nothing where there is none.
    pub fn traverse(self: *Session, delta: i32) Error!void {
        self.acquire();
        defer self.release();
        const window = try self.currentWindow();
        var wait: Wait = .begin(self, window);
        var history = try self.unlessPrompted(window.session, "Page.getNavigationHistory", "{}", wait.leftMs()) orelse return;
        defer history.deinit();
        const result = history.result() orelse return error.BrowserGone;
        const entries = member(result, "entries") orelse return error.BrowserGone;
        const index = member(result, "currentIndex") orelse return error.BrowserGone;
        if (entries != .array or index != .integer) return error.BrowserGone;
        const next = index.integer + delta;
        if (next < 0 or next >= entries.array.items.len) return;
        const entry = member(entries.array.items[@intCast(next)], "id") orelse return error.BrowserGone;
        if (entry != .integer) return error.BrowserGone;
        var buffer: [48]u8 = undefined;
        const params = std.fmt.bufPrint(&buffer, "{{\"entryId\":{d}}}", .{entry.integer}) catch return error.BrowserGone;
        var answer = try self.unlessPrompted((try self.currentWindow()).session, "Page.navigateToHistoryEntry", params, wait.leftMs()) orelse return;
        defer answer.deinit();
        return wait.finish();
    }

    /// One wait for a navigation to complete, in the time of the session's page load timeout.
    const Wait = struct {
        session: *Session,
        window: u64,
        before: [32]u8,
        /// Null: the page load timeout is none.
        deadline: ?Deadline,

        /// Before the navigation is asked for.
        fn begin(session: *Session, window: *Window) Wait {
            session.was_prompted = false;
            window.has_moved = false;
            window.starts_at_top = true;
            window.dropFailure(session.allocator);
            return .{
                .session = session,
                .window = window.id,
                .before = window.loader,
                .deadline = if (session.timeouts.pageLoad) |ms| .after(std.math.lossyCast(u32, ms)) else null,
            };
        }

        fn leftMs(self: *const Wait) u32 {
            return if (self.deadline) |deadline| deadline.leftMs() else std.math.maxInt(u32);
        }

        /// The navigation is done, or a prompt has opened, which the next command finds.
        ///
        /// 10, "post-navigation checks": where no page came, the command says why. (The browser shows an empty one. An answer of a server is a page, whatever its status.)
        fn finish(self: *const Wait) Error!void {
            try self.until(.is_there);
            const window = self.session.windowById(self.window) orelse return;
            const failure = window.failure orelse return;
            if (self.session.was_prompted) return;
            // (10.1, step 8.2: an address of a file is not looked at. A folder is one too, of which Crane shows nothing.)
            if (std.mem.startsWith(u8, failure, "net::ERR_FILE_")) return;
            window.failure = null;
            if (self.session.failure) |old| self.session.allocator.free(old);
            self.session.failure = failure;
            return noPageFor(failure);
        }

        /// The page goes to an address that makes it crash: error.TabCrashed once the browser has said so.
        fn untilCrashed(self: *const Wait) Error!void {
            return self.until(.has_crashed);
        }

        fn until(self: *const Wait, goal: enum { is_there, has_crashed }) Error!void {
            // The page load strategy "none" (10.1, "wait for navigation to complete", step 1).
            if (self.session.wanted.page_load_strategy == .none) return;
            while (true) {
                const window = self.session.windowById(self.window) orelse return error.NoSuchWindow;
                if (window.has_crashed) return error.TabCrashed;
                if (goal == .is_there and (self.session.was_prompted or window.isThere(&self.before))) return;
                const left = if (self.deadline) |deadline| deadline.leftNs() orelse return error.Timeout else std.time.ns_per_s;
                _ = self.session.client.pumpNext(@min(left, std.time.ns_per_s)) catch |err| return errorOf(err);
                if (self.session.link.closed) return error.BrowserGone;
            }
        }
    };

    /// "Insecure certificate" (9) is a navigation that "caused the user agent to hit a certificate warning"; every other one that came to nothing is "unknown error".
    fn noPageFor(failure: []const u8) Error {
        return if (std.mem.startsWith(u8, failure, "net::ERR_CERT_")) error.InsecureCertificate else error.NoPage;
    }

    /// Get Current URL (10.2), which the browser knows of each page. OWNED by `allocator`.
    pub fn currentUrl(self: *Session, allocator: Allocator) Error![]u8 {
        self.acquire();
        defer self.release();
        try self.settle();
        const window = try self.currentWindow();
        const params = try std.fmt.allocPrint(self.allocator, "{{\"targetId\":\"{s}\"}}", .{window.target});
        defer self.allocator.free(params);
        var answer = self.client.call("Target.getTargetInfo", params, "", command_ms) catch |err| return errorOf(err);
        defer answer.deinit();
        const info = member(answer.result() orelse return error.NoSuchWindow, "targetInfo") orelse return error.NoSuchWindow;
        return allocator.dupe(u8, textOf(info, "url"));
    }

    // ----------------------------------------------------------------- windows

    fn handleOf(allocator: Allocator, id: u64) Allocator.Error![]u8 {
        return std.fmt.allocPrint(allocator, "{d}", .{id});
    }

    /// Get Window Handle (11.1). OWNED by `allocator`.
    pub fn windowHandle(self: *Session, allocator: Allocator) Error![]u8 {
        self.acquire();
        defer self.release();
        try self.catchUp();
        return handleOf(allocator, (try self.currentWindow()).id);
    }

    /// Get Window Handles (11.4): every open one's, in order. OWNED by `allocator`, each and the
    /// list.
    pub fn windowHandles(self: *Session, allocator: Allocator) Error![][]u8 {
        self.acquire();
        defer self.release();
        try self.catchUp();
        return self.handles(allocator);
    }

    fn handles(self: *const Session, allocator: Allocator) Allocator.Error![][]u8 {
        const all = try allocator.alloc([]u8, self.windows.items.len);
        var made: usize = 0;
        errdefer {
            for (all[0..made]) |handle| allocator.free(handle);
            allocator.free(all);
        }
        for (self.windows.items, all) |window, *handle| {
            handle.* = try handleOf(allocator, window.id);
            made += 1;
        }
        return all;
    }

    /// Switch To Window (11.3).
    pub fn switchToWindow(self: *Session, handle: []const u8) Error!void {
        self.acquire();
        defer self.release();
        try self.catchUp();
        const window = self.windowById(std.fmt.parseInt(u64, handle, 10) catch return error.NoSuchWindow) orelse return error.NoSuchWindow;
        window.starts_at_top = true;
        self.current = window.id;
        const params = try std.fmt.allocPrint(self.allocator, "{{\"targetId\":\"{s}\"}}", .{window.target});
        defer self.allocator.free(params);
        self.client.post("Target.activateTarget", params, "") catch |err| return errorOf(err);
    }

    /// Close Window (11.2): the page is asked whether it may go, as the user's close asks it, and
    /// goes. The handles that are left, OWNED by `allocator`: with none the session ends.
    pub fn closeWindow(self: *Session, allocator: Allocator) Error![][]u8 {
        self.acquire();
        defer self.release();
        const window = try self.currentWindow();
        const id = window.id;
        // (A page that has crashed already is asked nothing.)
        if (!window.has_crashed) self.command(window.session, "Page.close", "{}") catch |err| switch (err) {
            // It went first, or ends as it is asked.
            error.NoSuchWindow, error.TabCrashed => {},
            else => return err,
        };
        const deadline: Deadline = .after(command_ms);
        var has_page = true;
        while (self.windowById(id)) |its| {
            if (has_page and its.has_crashed) {
                has_page = false;
                const params = try std.fmt.allocPrint(self.allocator, "{{\"targetId\":\"{s}\"}}", .{its.target});
                defer self.allocator.free(params);
                try self.command("", "Target.closeTarget", params);
                continue;
            }
            const left = deadline.leftNs() orelse return error.Timeout;
            _ = self.client.pumpNext(@min(left, std.time.ns_per_s)) catch |err| return errorOf(err);
        }
        self.current = null;
        return self.handles(allocator);
    }

    /// New Window (11.5): a tab, which does not become the current one. Its handle, OWNED by
    /// `allocator`.
    pub fn newWindow(self: *Session, allocator: Allocator) Error![]u8 {
        self.acquire();
        defer self.release();
        // As large as the current one, as with Chrome 160's driver and geckodriver (GitHub #1539).
        const size = (try self.currentWindow()).size;
        var buffer: [128]u8 = undefined;
        const params = if (size) |its| std.fmt.bufPrint(&buffer, "{{\"url\":\"about:blank\",\"background\":true,\"width\":{d},\"height\":{d}}}", .{ its.width, its.height }) catch return error.BrowserGone else "{\"url\":\"about:blank\",\"background\":true}";
        var answer = self.client.call("Target.createTarget", params, "", command_ms) catch |err| return errorOf(err);
        defer answer.deinit();
        const made = devtools.ids.parseFrameId(textOf(answer.result() orelse return error.BrowserGone, "targetId")) orelse return error.BrowserGone;
        const deadline: Deadline = .after(command_ms);
        while (self.windowById(made.navigable_id) == null) {
            const left = deadline.leftNs() orelse return error.Timeout;
            _ = self.client.pumpNext(@min(left, std.time.ns_per_s)) catch |err| return errorOf(err);
        }
        self.windowById(made.navigable_id).?.size = size;
        return handleOf(allocator, made.navigable_id);
    }

    // ------------------------------------------------- what the remote end does

    /// The success data's JSON text, or an error.
    pub const RemoteAnswer = union(enum) {
        success: []u8,
        failure: struct { code: protocol.ErrorCode, message: []u8 },

        pub fn deinit(self: RemoteAnswer, allocator: Allocator) void {
            switch (self) {
                .success => |json| allocator.free(json),
                .failure => |f| allocator.free(f.message),
            }
        }
    };

    /// `name` on the current window's page, with the URL variables `id` and `id2` and the request's
    /// `body` (JSON; empty for none). The answer is OWNED by `allocator`.
    pub fn run(self: *Session, allocator: Allocator, name: remote_end.Command, id: []const u8, id2: []const u8, body: []const u8) Error!RemoteAnswer {
        self.acquire();
        defer self.release();
        const trimmed = std.mem.trim(u8, body, " \t\r\n");
        if (trimmed.len != 0 and !try std.json.validate(self.allocator, trimmed)) return error.InvalidJson;
        // What the browser's process has for a page that has a process of its own.
        if (self.pages == .profile) switch (name) {
            .get_all_cookies => return self.cookies(allocator, .get_all),
            .get_named_cookie => return self.cookies(allocator, .{ .get_named = id }),
            .delete_cookie => return self.cookies(allocator, .{ .delete_named = id }),
            .delete_all_cookies => return self.cookies(allocator, .delete_all),
            .add_cookie => {
                const parameters = std.json.parseFromSlice(Value, self.allocator, trimmed, .{}) catch return error.InvalidJson;
                defer parameters.deinit();
                return self.cookies(allocator, .{ .add = parameters.value });
            },
            .set_storage_access => {
                const parameters = std.json.parseFromSlice(Value, self.allocator, trimmed, .{}) catch return error.InvalidJson;
                defer parameters.deinit();
                return self.cookies(allocator, .{ .set_access = parameters.value });
            },
            .set_permission => return self.setPermission(allocator, trimmed),
            else => {},
        };
        const answer = try self.ask(allocator, name, id, id2, trimmed);
        // (The page answers with the rect that the window has now.)
        if (name == .set_window_rect and answer == .success) if (std.json.parseFromSlice(Window.Size, self.allocator, answer.success, .{ .ignore_unknown_fields = true })) |rect| {
            defer rect.deinit();
            if (self.currentWindow()) |window| window.size = rect.value else |_| {}
        } else |_| {};
        return answer;
    }

    /// The cookie commands (14): the page says which document it is, and the browser has its cookies.
    fn cookies(self: *Session, allocator: Allocator, which: state_commands.CookieCommand) Error!RemoteAnswer {
        const answer = try self.ask(allocator, .cookie_scope, "", "", "");
        if (answer == .failure) return answer;
        defer answer.deinit(allocator);
        var arena_state: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const scope = std.json.parseFromSliceLeaky(state_commands.CookieScope, arena, answer.success, .{}) catch |err| return errorOf(err);
        const jar = try self.pages.profile.scope.of(cookiestore.CookieJar);
        const its = try state_commands.cookiesIn(arena, jar, which, &scope);
        // The page has heard of it before the client goes on.
        if (which.changes()) if (self.ask(allocator, .cookie_scope, "", "", "")) |scoped| scoped.deinit(allocator) else |_| {};
        return switch (its) {
            .success => |json| .{ .success = try allocator.dupe(u8, json) },
            .failure => |failure| .{ .failure = .{ .code = failure.code, .message = try allocator.dupe(u8, failure.message) } },
        };
    }

    /// Set Permission (Permissions B.1.1): the page says for whom, the browser sets it, and the
    /// command is done once the page has heard so.
    fn setPermission(self: *Session, allocator: Allocator, body: []const u8) Error!RemoteAnswer {
        const answer = try self.ask(allocator, .permission_key, "", "", body);
        if (answer == .failure) return answer;
        defer answer.deinit(allocator);
        var arena_state: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const key = std.json.parseFromSliceLeaky([]const u8, arena, answer.success, .{}) catch |err| return errorOf(err);
        const parameters = std.json.parseFromSliceLeaky(Value, arena, body, .{}) catch |err| return errorOf(err);
        const wanted = switch (state_commands.WantedPermission.of(parameters)) {
            .wanted => |its| its,
            // (The page has read the same.)
            .failure => return error.BrowserGone,
        };
        const store = try self.pages.profile.scope.of(permissions.BrowserStore);
        (try store.set(key, wanted.descriptor, wanted.state)).release();
        return self.ask(allocator, .permission_heard, key, "", "");
    }

    /// `name` on the current window's page, with `body` as `run` has checked it.
    fn ask(self: *Session, allocator: Allocator, name: remote_end.Command, id: []const u8, id2: []const u8, body: []const u8) Error!RemoteAnswer {
        const window = try self.currentWindow();
        if (window.has_crashed) return error.TabCrashed;
        var arena_state: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        // (None is no end to the wait: twenty-four days are one that no client waits for.)
        const implicit = self.timeouts.implicit orelse std.math.maxInt(i32);
        const params = try paramsOf(arena, name, id, id2, self.timeouts.script, implicit, window.starts_at_top, self.wanted.strict_file_interactability, body);
        window.starts_at_top = false;
        // The remote end keeps the command's own timeouts (the script timeout, the implicit wait);
        // this bounds only a page that never answers. No script timeout is no bound at all.
        const bound: u32 = if (self.timeouts.script) |script| std.math.lossyCast(u32, script +| implicit +| 60_000) else std.math.maxInt(u32);
        self.was_prompted = false;
        var answer = while (true) break self.client.callTextOrAbort(commands_in_pages.method, params, window.session, bound, &self.was_prompted) catch |err| {
            if (err != error.Aborted) return errorOf(err);
            // A prompt opened, and the page stands in it. What acts on a page is done (13.2: "if
            // the prompt was opened by the script, return null"), and the next command finds the
            // prompt; what asks something of it cannot be answered.
            switch (name) {
                .execute_script, .execute_async_script, .element_click, .element_send_keys, .perform_actions, .release_actions => return .{ .success = try allocator.dupe(u8, "null") },
                else => {
                    // Where the handler has it gone and says nothing of it, the page is asked again.
                    try self.handlePrompt();
                    self.was_prompted = false;
                    continue;
                },
            }
        };
        defer answer.deinit();
        window.is_busy = false;
        return switch (try commands_in_pages.Read.of(arena, answer.text)) {
            .value => |json| .{ .success = try allocator.dupe(u8, json) },
            .failure => |failure| .{ .failure = .{ .code = failure.code, .message = try allocator.dupe(u8, failure.message) } },
            .neither => error.BrowserGone,
        };
    }

    /// The command as its domain takes it (devtools crane_webdriver.zig), without what is as it is
    /// there where nothing says otherwise.
    fn paramsOf(arena: Allocator, name: remote_end.Command, id: []const u8, id2: []const u8, script: ?u64, implicit: u64, top: bool, strict: bool, body: []const u8) Allocator.Error![]u8 {
        var text: std.ArrayList(u8) = try .initCapacity(arena, 256 + body.len);
        try text.appendSlice(arena, "{\"command\":\"");
        try text.appendSlice(arena, @tagName(name));
        try text.append(arena, '"');
        for ([_][2][]const u8{ .{ "id", id }, .{ "id2", id2 } }) |its| if (its[1].len != 0) try text.print(arena, ",\"{s}\":{f}", .{ its[0], std.json.fmt(its[1], .{}) });
        if (script) |ms| try text.print(arena, ",\"script\":{d}", .{ms});
        if (implicit != 0) try text.print(arena, ",\"implicit\":{d}", .{implicit});
        if (top) try text.appendSlice(arena, ",\"top\":true");
        if (strict and name == .element_send_keys) try text.appendSlice(arena, ",\"strict\":true");
        if (body.len != 0) {
            try text.appendSlice(arena, ",\"parameters\":");
            try text.appendSlice(arena, body);
        }
        try text.append(arena, '}');
        return text.items;
    }

    // ----------------------------------------------------------------- prompts

    /// "Handle any user prompts" (16.2) with the unhandled prompt behaviour "dismiss and notify",
    /// the default: an open prompt is dismissed, and the command fails.
    ///
    /// What the page said before its last answer is here by now, for it says all in one order: one
    /// message more to the browser would only wait for what no command was the cause of.
    pub fn handleUserPrompts(self: *Session) Error!void {
        self.acquire();
        defer self.release();
        _ = self.client.pump(0) catch |err| return errorOf(err);
        return self.handlePrompt();
    }

    fn handlePrompt(self: *Session) Error!void {
        // Steps 1 to 4.
        const window = self.held() orelse return;
        const prompt = &window.prompt.?;
        const kind = std.meta.stringToEnum(capabilities.PromptHandlers.Type, if (std.mem.eql(u8, prompt.kind, "beforeunload")) "beforeUnload" else prompt.kind) orelse .default;
        const how = self.wanted.prompts.of(kind);
        // Step 6 has the prompt's message, which step 5 may take away.
        const text = if (how.notify) try self.allocator.dupe(u8, prompt.message) else null;
        // Step 5. The standard has the current window's prompt alone. In another one's this page's thread stands as well, and in Chrome and
        // Safari the client has no answer until its own patience ends. It hears so, and the prompt stays for whoever goes to its window;
        // a client that has asked for prompts to be answered and not told of has this one answered too (docs/deviations.md).
        const is_the_windows = window.id == self.current;
        if (is_the_windows or !how.notify) switch (how.handler) {
            .accept => self.answerPrompt(window, true, if (kind == .prompt) prompt.default_text else ""),
            .dismiss => self.answerPrompt(window, false, ""),
            .ignore => {},
        };
        // Steps 6 and 7.
        const message = text orelse return;
        if (self.refused_text) |old| self.allocator.free(old);
        self.refused_text = message;
        return error.UnexpectedAlertOpen;
    }

    /// The message of the prompt that the last command of `error.UnexpectedAlertOpen` met. BORROWED
    /// until the next one.
    pub fn refusedFor(self: *const Session) []const u8 {
        return self.refused_text orelse "";
    }

    /// The lifecycle event at which a page has loaded for this session (10, "page load strategy").
    fn loadedAt(self: *const Session) []const u8 {
        return if (self.wanted.page_load_strategy == .normal) "load" else "DOMContentLoaded";
    }

    /// The window's prompt goes, if there is one. `text`: of a prompt()'s answer.
    fn answerPrompt(self: *Session, window: *Window, accept: bool, text: []const u8) void {
        // It has gone before the page is told: the page may open its next one before the answer to this command is here. (`text` is its.)
        const prompt = window.prompt orelse return;
        window.prompt = null;
        defer prompt.deinit(self.allocator);
        const params = std.fmt.allocPrint(self.allocator, "{{\"accept\":{},\"promptText\":{f}}}", .{ accept, std.json.fmt(text, .{}) }) catch return;
        defer self.allocator.free(params);
        self.command(window.session, "Page.handleJavaScriptDialog", params) catch {};
    }

    /// The current window, which has a prompt open.
    fn prompted(self: *Session) Error!*Window {
        try self.catchUp();
        const window = try self.currentWindow();
        return if (window.prompt == null) error.NoSuchAlert else window;
    }

    /// Dismiss Alert (16.3): an alert is acknowledged, a confirm or prompt answered "cancel".
    pub fn dismissAlert(self: *Session) Error!void {
        self.acquire();
        defer self.release();
        const window = try self.prompted();
        self.answerPrompt(window, std.mem.eql(u8, window.prompt.?.kind, "alert"), "");
    }

    /// Accept Alert (16.4): OK - a prompt with the text that Send Alert Text gave, else its default.
    pub fn acceptAlert(self: *Session) Error!void {
        self.acquire();
        defer self.release();
        const window = try self.prompted();
        const prompt = &window.prompt.?;
        self.answerPrompt(window, true, if (std.mem.eql(u8, prompt.kind, "prompt")) prompt.typed orelse prompt.default_text else "");
    }

    /// Get Alert Text (16.5): the prompt's message, OWNED by `allocator`.
    pub fn alertText(self: *Session, allocator: Allocator) Error![]u8 {
        self.acquire();
        defer self.release();
        return allocator.dupe(u8, (try self.prompted()).prompt.?.message);
    }

    /// Send Alert Text (16.6): only a prompt takes text; kept for Accept Alert.
    pub fn sendAlertText(self: *Session, text: []const u8) Error!void {
        self.acquire();
        defer self.release();
        const prompt = &(try self.prompted()).prompt.?;
        if (!std.mem.eql(u8, prompt.kind, "prompt")) return error.ElementNotInteractable;
        const copy = try self.allocator.dupe(u8, text);
        if (prompt.typed) |old| self.allocator.free(old);
        prompt.typed = copy;
    }
};

fn member(value: Value, name: []const u8) ?Value {
    return if (value == .object) value.object.get(name) else null;
}

fn textOf(value: Value, name: []const u8) []const u8 {
    const found = member(value, name) orelse return "";
    return if (found == .string) found.string else "";
}

/// `loaderId`, a token of 32 digits.
fn loaderOf(value: Value) [32]u8 {
    const text = textOf(value, "loaderId");
    return if (text.len == 32) text[0..32].* else @splat(0);
}

/// The sessions of a server, whose clients' commands may come on any thread.
pub const SessionManager = struct {
    allocator: Allocator,
    /// Who looks for a session holds it, or has one more or less.
    lock: std.Io.Mutex = .init,
    sessions: std.StringHashMapUnmanaged(*Session) = .empty,
    /// Whether each session's Browser exposes the testing APIs
    /// (BrowserConfig.enable_test_utils, GitHub #601): the server's
    /// --enable-test-utils.
    enable_test_utils: bool = false,
    /// The server's --ca-bundle (Session.Options.ca_bundle).
    ca_bundle: ?[]const u8 = null,
    /// How each window's process is started (Session.Options.page_processes).
    page_processes: PageProcesses = null,

    pub fn init(allocator: Allocator) SessionManager {
        return .{ .allocator = allocator };
    }

    /// No command runs any more.
    pub fn deinit(self: *SessionManager) void {
        var it = self.sessions.valueIterator();
        while (it.next()) |session| session.*.deinit();
        self.sessions.deinit(self.allocator);
    }

    pub fn createSession(self: *SessionManager) !*Session {
        return self.createSessionWith(.{});
    }

    /// `wanted`: what a client asks for.
    pub fn createSessionWith(self: *SessionManager, wanted: Wanted) !*Session {
        const session = try Session.init(self.allocator, .{
            .enable_test_utils = self.enable_test_utils,
            .ca_bundle = self.ca_bundle,
            .wanted = wanted,
            .page_processes = self.page_processes,
        });
        errdefer session.deinit();
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        try self.sessions.putNoClobber(self.allocator, session.id, session);
        return session;
    }

    /// The session `id`, which stays until `letGo`.
    pub fn hold(self: *SessionManager, id: []const u8) ?*Session {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        const session = self.sessions.get(id) orelse return null;
        _ = session.holds.fetchAdd(1, .monotonic);
        return session;
    }

    /// The last one ends it (`endSession`).
    pub fn letGo(_: *SessionManager, session: *Session) void {
        if (session.holds.fetchSub(1, .acq_rel) == 1) session.deinit();
    }

    /// The session `id`, for who knows that nothing ends it meanwhile.
    pub fn getSession(self: *SessionManager, id: []const u8) ?*Session {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        return self.sessions.get(id);
    }

    /// `session` is over, by a command that holds it and has the turn: no other finds it, and its
    /// browser goes as the last one lets it go.
    pub fn endSession(self: *SessionManager, session: *Session) void {
        session.is_over = true;
        {
            std.Io.Threaded.mutexLockUncancelable(&self.lock);
            defer std.Io.Threaded.mutexUnlock(&self.lock);
            _ = self.sessions.remove(session.id);
        }
        self.letGo(session);
    }
};

test "what is wrong with a certificate is an error of its own" {
    const testing = std.testing;
    try testing.expectEqual(error.InsecureCertificate, Session.noPageFor("net::ERR_CERT_AUTHORITY_INVALID"));
    try testing.expectEqual(error.InsecureCertificate, Session.noPageFor("net::ERR_CERT_DATE_INVALID"));
    try testing.expectEqual(error.NoPage, Session.noPageFor("net::ERR_SSL_PROTOCOL_ERROR"));
    try testing.expectEqual(error.NoPage, Session.noPageFor("net::ERR_CONNECTION_REFUSED"));
}
