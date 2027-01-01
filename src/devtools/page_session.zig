//! A session on a page target, on its Browser's thread.
//!
//! Flat sessions (tmp/plans/cdp-part1-design.md 2.3): every message names its
//! session, a target may have several sessions, and each has its own domain
//! state - Vitest's `cdp()` attaches a second session to a page Playwright
//! already drives. Chrome keeps the same per-session split: a
//! DevToolsSession per client per agent host, each with its own handlers
//! (content/browser/devtools/devtools_session.cc; Blink's per-session agents,
//! third_party/blink/renderer/core/inspector/devtools_session.cc).
//!
//! The devtools thread allocates a PageSession and posts its attach, its
//! messages and its detach to the Browser through the host's command queue,
//! in that order; everything here runs on the Browser thread, between tasks.
//! Handlers (src/devtools/domains/) see the fields and methods below.

const std = @import("std");
const Allocator = std.mem.Allocator;
const invariant = @import("invariant");
const json_rpc = @import("json_rpc.zig");
const dispatch_mod = @import("dispatch.zig");
const ids = @import("ids.zig");
const outbound = @import("outbound.zig");
const host_bridge = @import("host_bridge.zig");
const page_domains = @import("domains/page_domains.zig");
const held_commands = @import("held_commands.zig");
const document_watch = @import("domains/document_watch.zig");
const emulation_domain = @import("domains/emulation.zig");
const BrowserSide = @import("browser_side.zig").BrowserSide;
const dom = @import("dom");
const platform = @import("platform");
const wire = @import("ipc").wire;

const log = std.log.scoped(.devtools);

pub const PageSession = struct {
    /// Thread-safe (the session is made on the devtools thread and freed on
    /// the Browser thread).
    allocator: Allocator,
    /// The session's id and its connection's FIFO.
    link: *outbound.SessionLink,
    /// The message a handler's `fail` set, for the dispatcher.
    failure: dispatch_mod.Failure = .{},
    /// The current command's arena, set by the dispatcher: a handler's
    /// result may be allocated from it (it lives until the answer is sent;
    /// an async handler copies what it keeps).
    arena: ?Allocator = null,
    /// What its half in a page's process is known by (GitHub #691; RemoteRenderer
    /// .attach): this one is the browser's then, and never attached. 0: none.
    line: u64 = 0,
    /// The Browser's devtools record (null until attached).
    side: ?*BrowserSide = null,
    /// The Browser this session's page lives in (null until attached).
    browser: ?*host_bridge.Browser = null,
    /// The page's tab: its top-level BrowsingContext id.
    tab: host_bridge.TabId,
    /// The target's id: the tab's main frame id.
    target_id: ids.Token,
    /// Each domain's per-session state (domains/page_domains.zig States).
    states: page_domains.States = .{},
    attached: bool = false,
    /// Its place among the page's sessions in the order they were attached (fetch_interception.Asked).
    place: u64 = 0,
    /// Fetch.enable is in force (written on the Browser thread, read by the
    /// devtools thread, which answers the Fetch commands that decide a
    /// held request: fetch_interception.zig).
    fetch_enabled: std.atomic.Value(bool) = .init(false),
    /// Its tab is closing (Target.closeTarget, set by the devtools thread):
    /// a message of it still queued for the Browser's thread is dropped
    /// unanswered, as a detached session's in Chrome, whose renderer goes
    /// with the tab - a script it would start cannot hold the close back
    /// (GH #130).
    closing: std.atomic.Value(bool) = .init(false),
    /// Nobody waits any more for what the page is making for this session: its client has gone, or its tab closes. Any thread.
    gives_up: std.atomic.Value(bool) = .init(false),
    /// Its client has sent Page.disable, which may wait behind the page's dialog: it hears of no dialog from then on (`hearsDialogs`).
    disables_page: std.atomic.Value(bool) = .init(false),
    /// Its tab is being closed and unloads its documents (the navigation
    /// observer's `unloading`): it hears what their listeners do, and not what
    /// ends with them, which is what a navigation looks like to a client
    /// (GitHub #1346). Once they are unloaded its link ends: nothing is told of
    /// the contexts that go, and the commands that wait in them have no
    /// answer. Chrome's sessions end with the page's frame host, before its
    /// renderer takes any of that apart.
    leaving: bool = false,
    /// The client's messages held while the tab navigates, in arrival
    /// order, each OWNED (held_commands.zig: Chrome's suspended
    /// DevToolsSession keeps them in pending_messages_).
    held: std.ArrayListUnmanaged([]u8) = .empty,
    /// How many of them, from the first, go to the page whatever becomes of
    /// its navigations (`ReleaseTask`).
    batch: usize = 0,
    /// The posted session message that sends them on, if one is posted; a
    /// detach cancels it.
    release: ?*ReleaseTask = null,
    /// What the browser keeps of its state for the tab's next page (GH #420, #691;
    /// page_domains.Kept). In one process it is made on the thread of a Browser that
    /// crashed, before the crash is posted (`keepAll`), and is the devtools thread's from
    /// then on - it answers a crashed tab's browser-side commands out of it and into it - until
    /// the session attaches to the tab's new Browser, which takes it up (`attach`). With a
    /// process for the page, the half there says it ahead of each answer that a change of
    /// it came with (`keeper`), and the browser's half is told.
    kept: page_domains.Kept = .{},
    /// In a page's process: who tells the browser. Null in one process, where the crash of
    /// a Browser leaves its thread the time to do it at the end.
    keeper: ?Keeper = null,
    /// What runs on its behalf (`enter`): its commands, one in the pause of
    /// another one's script.
    running: u32 = 0,
    /// `detach` has been while something ran: the last that returns frees it.
    detached: bool = false,

    pub const Keeper = struct {
        context: *anyopaque,
        /// What the browser knows the session by.
        line: u64,
        /// `bytes` are BORROWED for the call.
        say: *const fn (context: *anyopaque, line: u64, domain: page_domains.Keeps, bytes: []const u8, comes_with_answer: bool) void,
    };

    /// Devtools thread: a session for `tab`, not yet attached. `link` is
    /// retained.
    pub fn allocate(allocator: Allocator, link: *outbound.SessionLink, tab: host_bridge.TabId, target_id: ids.Token) Allocator.Error!*PageSession {
        const self = try allocator.create(PageSession);
        self.* = .{ .allocator = allocator, .link = link.retain(), .tab = tab, .target_id = target_id };
        return self;
    }

    /// Free a session that never attached (its Browser went first).
    pub fn discard(self: *PageSession) void {
        std.debug.assert(!self.attached);
        self.kept.deinit(self.allocator);
        self.link.end();
        self.link.release();
        self.allocator.destroy(self);
    }

    /// Browser thread, its Browser crashed (GH #420): each domain's state as it is,
    /// before the session's end frees it.
    pub fn keepAll(self: *PageSession) void {
        if (!self.attached) return;
        inline for (comptime std.enums.values(page_domains.Keeps)) |domain| _ = self.keep(domain);
    }

    /// The page's thread: `domain`'s state as it is now takes the place of what was kept
    /// of it. Whether that was another one: the bytes of it.
    fn keep(self: *PageSession, comptime domain: page_domains.Keeps) ?[]const u8 {
        const H = @field(page_domains.Handlers, @tagName(domain));
        var arena_state = std.heap.ArenaAllocator.init(self.allocator);
        defer arena_state.deinit();
        const now = H.keep(self, arena_state.allocator()) catch return null;
        const bytes = wire.encode(arena_state.allocator(), H.Kept, now) catch return null;
        // A new session's state is known without a word.
        if (self.kept.messages.get(domain) == null) {
            const new = wire.encode(arena_state.allocator(), H.Kept, .{}) catch return null;
            if (std.mem.eql(u8, bytes, new)) return null;
        }
        const is_other = self.kept.put(self.allocator, domain, bytes) catch return null;
        return if (is_other) self.kept.messages.get(domain) else null;
    }

    /// The page's thread: `domain`'s state may be another one. Where the page has a process of
    /// its own, the browser is told what it is.
    pub fn changed(self: *PageSession, comptime domain: page_domains.Keeps) void {
        self.sayState(domain, false);
    }

    /// `changed` by the command whose answer is the session's next message.
    pub fn changedByCommand(self: *PageSession, comptime domain: page_domains.Keeps) void {
        self.sayState(domain, true);
    }

    fn sayState(self: *PageSession, comptime domain: page_domains.Keeps, comes_with_answer: bool) void {
        const keeper = self.keeper orelse return;
        if (!self.attached) return;
        if (self.keep(domain)) |bytes| keeper.say(keeper.context, keeper.line, domain, bytes, comes_with_answer);
    }

    /// The page's thread, ahead of the answer to `method` (dispatch.zig): the browser is
    /// told what the command changed before the client hears that it did, so what
    /// is kept is never older than the last answer.
    pub fn beforeAnswer(self: *PageSession, comptime method: []const u8) void {
        if (comptime keptBy(method) == null) return;
        const domain = comptime keptBy(method).?;
        if (self.keeper == null) return;
        self.changedByCommand(domain);
        // An override of the tab is the last session's that set it: another one's no more.
        if (domain == .Emulation or domain == .Network) for (self.browserSessions()) |session| {
            if (session != self and session.tab == self.tab) session.changed(domain);
        };
    }

    /// The domain whose state `method` may change: none where that domain keeps nothing,
    /// nor for a command that only asks or does something once, as its name says. (What the engine's
    /// inspector answers is seen to where it answers: runtime.zig `sendToClient`.)
    fn keptBy(comptime method: []const u8) ?page_domains.Keeps {
        @setEvalBranchQuota(20_000);
        const dot = std.mem.indexOfScalar(u8, method, '.').?;
        if (!@hasField(page_domains.Keeps, method[0..dot])) return null;
        for ([_][]const u8{ "get", "capture", "print", "describe", "query", "resolve", "request", "search", "push", "collect", "take", "navigate", "reload", "handle", "create", "load", "bringToFront", "stop", "scroll", "highlight", "crash", "close" }) |verb| {
            if (std.mem.startsWith(u8, method[dot + 1 ..], verb)) return null;
        }
        return @field(page_domains.Keeps, method[0..dot]);
    }

    /// Devtools thread, the crashed Browser ended (GH #420): the session,
    /// ended with it, made ready to attach to the tab's new Browser with a
    /// new link of its own (retained) - its domains' state cleared, what is
    /// kept of them for `attach`.
    pub fn renew(self: *PageSession, link: *outbound.SessionLink) void {
        invariant.assert(!self.attached, @src());
        self.link.end();
        self.link.release();
        self.link = link.retain();
        self.line = 0;
        self.side = null;
        self.browser = null;
        self.failure = .{};
        self.arena = null;
        // What the session's end left is plain data (its handlers freed the
        // rest) - and the Input domain's node references point into the
        // crashed Browser's heap: all of it starts afresh.
        self.states = .{};
        self.fetch_enabled.store(false, .release);
        self.closing.store(false, .release);
        self.gives_up.store(false, .release);
    }

    /// Browser thread: attach to `side`'s Browser. Each handler module's
    /// `sessionStarted(session)` runs.
    pub fn attach(self: *PageSession, side: *BrowserSide, browser: *host_bridge.Browser) Allocator.Error!void {
        try side.sessions.append(side.allocator, self);
        self.side = side;
        self.browser = browser;
        self.attached = true;
        if (side.worker_door) |door| self.place = door.browser_fetch.nextPlace();
        self.link.speakFor(browser.scope);
        inline for (@typeInfo(page_domains.Handlers).@"struct".decl_names) |name| {
            const H = @field(page_domains.Handlers, name);
            if (comptime @hasDecl(H, "sessionStarted")) H.sessionStarted(self);
        }
        // A session that a page before this one had in the tab: what is kept of it is taken
        // up here, as a Blink agent's Restore() does (GH #420).
        var arena_state = std.heap.ArenaAllocator.init(self.allocator);
        defer arena_state.deinit();
        inline for (@typeInfo(page_domains.Handlers).@"struct".decl_names) |name| {
            if (comptime @hasField(page_domains.Keeps, name)) {
                if (self.kept.get(@field(page_domains.Keeps, name), arena_state.allocator())) |*kept| @field(page_domains.Handlers, name).restore(self, kept);
            }
        }
    }

    /// Browser thread: detach and free. Each handler module's
    /// `sessionEnded(session)` runs first: it clears the session's overrides
    /// (Chrome clears a session's emulation when it detaches) and drops the
    /// replies it kept.
    pub fn detach(self: *PageSession) void {
        self.endWithBrowser();
        self.kept.deinit(self.allocator);
        self.link.end();
        self.detached = true;
        if (self.running == 0) self.free();
    }

    fn free(self: *PageSession) void {
        self.link.release();
        self.allocator.destroy(self);
    }

    /// Browser thread: a command of the session's runs from here to `leave`,
    /// or its scripts in a new document. The page's script may stand in it, at a
    /// breakpoint, and what the pause runs meanwhile may be the session's own
    /// end. Its client hears nothing more from that moment, and the debugger lets
    /// the script go on; the rest of the session stays as it is until the last
    /// that ran has returned. (Chrome's handlers hold themselves the same way in
    /// a call that may end them, `protect = this`; GitHub #1867.)
    pub fn enter(self: *PageSession) void {
        self.running += 1;
    }

    /// The session may be freed here.
    pub fn leave(self: *PageSession) void {
        self.running -= 1;
        if (self.running != 0 or self.attached) return;
        self.endDomains();
        if (self.detached) self.free();
    }

    /// Every handler's `sessionEnded`.
    fn endDomains(self: *PageSession) void {
        inline for (@typeInfo(page_domains.Handlers).@"struct".decl_names) |name| {
            const H = @field(page_domains.Handlers, name);
            if (comptime @hasDecl(H, "sessionEnded")) H.sessionEnded(self);
        }
    }

    /// Browser thread: the session's end with its Browser - every handler's
    /// `sessionEnded`, off its side's list, not attached, what it held let
    /// go - without freeing it: `detach`'s first half. Alone, for a Browser
    /// that crashed (GH #418) and ends on this thread right after: the
    /// devtools thread still holds the session (its Session.page), and
    /// frees it later through DetachTask, whose drop - the Browser gone -
    /// finds it not attached and `discard`s it. Each session is freed
    /// exactly once either way. Idempotent. While a command of it runs, the
    /// handlers end with that (`leave`): Runtime's alone ends now, and with it the
    /// pause that the command may stand in.
    pub fn endWithBrowser(self: *PageSession) void {
        if (self.attached) {
            if (self.running == 0) self.endDomains() else page_domains.Handlers.Runtime.sessionEnded(self);
            if (self.side) |side| _ = side.sessions.remove(self);
            self.attached = false;
            self.link.speakFor(null);
        }
        // What it held is dropped, unanswered, as Chrome drops a closed
        // session's pending messages; its release, if posted, finds no
        // session.
        if (self.release) |task| task.session = null;
        self.release = null;
        for (self.held.items) |raw| self.allocator.free(raw);
        self.held.clearAndFree(self.allocator);
        self.batch = 0;
    }

    /// The Browser's thread: whether its client is there to answer a dialog of the tab. It may have gone, or switched its Page domain off,
    /// while the page stood in that dialog, and what takes its end into account waits behind it (GitHub #1845).
    pub fn hearsDialogs(self: *const PageSession) bool {
        return self.attached and self.states.Page.enabled and !self.disables_page.load(.acquire) and !self.link.ended.load(.acquire);
    }

    /// Browser thread: one message from the client. Parsed into an arena
    /// that lives for the call. While the tab navigates, a command the page
    /// would answer waits until the navigation ends (`holds`).
    pub fn handleMessage(self: *PageSession, raw: []const u8) void {
        self.handle(raw, true);
    }

    fn handle(self: *PageSession, raw: []const u8, may_hold: bool) void {
        var room: [json_rpc.message_room]u8 = undefined;
        var first: std.heap.BufferFirstAllocator = .init(&room, self.allocator);
        var arena_state = std.heap.ArenaAllocator.init(first.allocator());
        defer arena_state.deinit();
        const parsed = json_rpc.parse(arena_state.allocator(), raw) catch {
            dispatch_mod.sendError(self.link, null, @backingInt(json_rpc.Code.internal_error), "Out of memory", null);
            return;
        };
        switch (parsed) {
            .failure => |f| dispatch_mod.sendError(self.link, f.id, @backingInt(f.code), f.message, null),
            .command => |command| {
                if (may_hold and self.holds(&command, arena_state.allocator(), raw)) return;
                // What the command took is one of the page's metrics (domains/performance.zig).
                // The session may end in it (`enter`).
                self.enter();
                defer self.leave();
                const scope = self.browser.?.scope;
                const before = dom.frame_timing.totalsOf(scope);
                const began = platform.monotonicNow().ns;
                dispatch_mod.dispatch(page_domains.Handlers, self, arena_state.allocator(), &command);
                dom.frame_timing.recordCommandTime(scope, &before, @intCast(platform.monotonicNow().ns - began));
            },
        }
    }

    /// Hold `raw`, `command`'s text, if the tab navigates and the command is
    /// one its page answers (held_commands.holds) - or if earlier ones still
    /// wait for their release, so that they go first. One whose params
    /// Chrome decodes in the browser and that do not decode is not held: the
    /// dispatcher answers it at once, as Chrome's does (`arena` holds the
    /// decode). Chrome: DevToolsSession::DispatchProtocolMessageInternal,
    /// then the browser handlers, then FallThrough (devtools_session.cc).
    fn holds(self: *PageSession, command: *const json_rpc.Command, arena: Allocator, raw: []const u8) bool {
        const method = command.method;
        const mode = self.holdMode() orelse return false;
        if (std.mem.eql(u8, method, document_watch.tell_loaded)) return false;
        if (!held_commands.holds(mode, method)) return false;
        if (held_commands.decodedInBrowser(method) and !dispatch_mod.paramsDecode(page_domains.Handlers, arena, command)) return false;
        // A device metrics override that changes nothing Chrome's browser
        // answers itself (EmulationHandler): at once.
        if (emulation_domain.changesNothing(self, method, command.params, arena)) return false;
        const copy = self.allocator.dupe(u8, raw) catch return false;
        self.held.append(self.allocator, copy) catch {
            self.allocator.free(copy);
            return false;
        };
        // A held Runtime.runIfWaitingForDebugger resumes its waiting target
        // now all the same (DispatchProtocolMessageInternal runs
        // `runtime_resume_` for kResumeMethod before it dispatches
        // anything): the navigation the tab waits with is the one its
        // commands wait for. Its answer comes after, as any held command's;
        // the handler's own resume then finds nothing waiting.
        if (std.mem.eql(u8, method, "Runtime.runIfWaitingForDebugger")) self.runIfWaitingForDebugger();
        return true;
    }

    /// The mode the session holds in: its tab's navigations' while one is
    /// in flight; `all` while held commands still wait for their release
    /// (Chrome sends them the moment the navigation finishes, before any
    /// command that comes after - here their release is a session message
    /// of its own); null when nothing holds.
    fn holdMode(self: *const PageSession) ?held_commands.Mode {
        if (self.side) |side| if (side.navigations.modeOf(self.tab)) |mode| return mode;
        if (self.held.items.len > 0) return .all;
        return null;
    }

    /// Browser thread: the tab's navigations ended - send what this session
    /// holds, from a session message of its own (posted now: from inside a
    /// navigation's commit, the commands run after it, in the new document).
    pub fn scheduleRelease(self: *PageSession) void {
        if (!self.attached or self.held.items.len == 0 or self.release != null) return;
        const side = self.side orelse return;
        const task = self.allocator.create(ReleaseTask) catch {
            log.warn("out of memory releasing held commands", .{});
            return;
        };
        task.* = .{ .session = self, .allocator = self.allocator };
        self.release = task;
        // On failure `drop` ran: no release is posted (the Browser ends, and
        // its uninstall detaches this session).
        _ = host_bridge.postSessionMessage(side.host, task, ReleaseTask.run, ReleaseTask.drop);
    }

    /// The release of a session's held commands: they go to their handlers
    /// in the order they came (Chrome's ResumeSendingMessagesToAgent sends
    /// every pending message at once) - unless the tab is navigating again
    /// by then, when they wait for that navigation too. Commands that came
    /// while they went follow them.
    ///
    /// Each is a session message of its own, as each is one of the agent's
    /// in Chrome: the document that committed may stand at a breakpoint by
    /// now, whose nested loop (BrowserPause.pauseUntil) ends after the
    /// message that lets the page go. What follows a `Debugger.disable` or
    /// a step finds the page running then, and what follows one that comes
    /// to a breakpoint itself has its turn in that loop.
    pub const ReleaseTask = struct {
        /// Null once the session detached.
        session: ?*PageSession,
        allocator: Allocator,

        fn run(context: ?*anyopaque, browser: *host_bridge.Browser) void {
            _ = browser;
            const task: *ReleaseTask = @ptrCast(@alignCast(context.?));
            defer task.allocator.destroy(task);
            const session = task.session orelse return;
            session.release = null;
            if (session.batch == 0 and session.holdNavigating()) return;
            // The tab closed while they were held: its navigation ended
            // with the close (aborted), and this release was posted before
            // the session's detach (DetachTask, a session message the
            // devtools thread posts once it hears the target went). Chrome
            // answers none of them - its held messages go to an agent that
            // is going away, and ForceDetachAllSessions drops the rest - so
            // they wait here for the detach, which drops them unanswered.
            if (session.tabGone()) return;
            // The batch is what is held now: it goes whole, even if one of
            // its commands starts a navigation (Chrome sent them all to the
            // page before it could).
            if (session.batch == 0) session.batch = session.held.items.len;
            const raw = session.held.orderedRemove(0);
            session.batch -= 1;
            const allocator = session.allocator;
            defer allocator.free(raw);
            // The next has its turn posted before this one runs, which may
            // detach the session (inside a debugger pause's nested loop): the
            // detach takes the session from that turn, and the session is
            // freed when the handler has returned.
            session.scheduleRelease();
            session.handle(raw, false);
        }

        fn drop(context: ?*anyopaque) void {
            const task: *ReleaseTask = @ptrCast(@alignCast(context.?));
            if (task.session) |session| session.release = null;
            task.allocator.destroy(task);
        }
    };

    /// Whether the session's tab is no longer an open traversable (closed).
    fn tabGone(self: *const PageSession) bool {
        const side = self.side orelse return true;
        const b = side.browser orelse return true;
        const navigables = @import("dom").browser_state.existingNavigablesIn(b.scope) orelse return true;
        return navigables.byId(self.tab) == null;
    }

    /// Whether the tab has a navigation in flight (not counting held
    /// commands still waiting for their release).
    fn holdNavigating(self: *const PageSession) bool {
        const side = self.side orelse return false;
        return side.navigations.modeOf(self.tab) != null;
    }

    // ------------------------------------------------------------------
    // For handlers
    // ------------------------------------------------------------------

    /// Whether the page is gone: its script ran out of memory, and the engine
    /// killed its agent (Browser.crashed). The Browser tells the crash when the
    /// task that script was in has unwound (browser_side.zig onHostEvent), and
    /// until then the task goes on with no script: the parser comes to the
    /// document's end, and the document loads. In a browser that happens to
    /// nobody, for the renderer is gone at once. So the client hears nothing more
    /// of the page before its crash, no answer either: the session's link ends
    /// here, as it does when the crash is told (GitHub #848).
    pub fn isGone(self: *PageSession) bool {
        const browser = self.browser orelse return false;
        if (browser.crashed() == null) return false;
        self.link.end();
        return true;
    }

    /// Send event `E` (a generated event: `protocol.Page.frameNavigated`).
    pub fn emit(self: *PageSession, comptime E: type, params: E.Params) void {
        if (self.isGone() or self.leaving and comptime endsWithDocument(E)) return;
        const message = json_rpc.encodeEvent(self.allocator, E, params, self.link.sessionId()) catch {
            log.warn("out of memory sending {s}", .{E.method});
            return;
        };
        self.link.send(message);
    }

    /// Whether `E` tells of what a document's unload ends.
    fn endsWithDocument(comptime E: type) bool {
        const protocol = @import("protocol/root.zig");
        return E == protocol.Network.loadingFailed or E == protocol.Page.frameStoppedLoading or E == protocol.Page.frameDetached;
    }

    /// Send a message V8's inspector made, with this session's id added.
    ///
    /// An answer is dropped while the tab closes: the script it was for was
    /// ended for the close, and "Execution was terminated" is a navigation to a
    /// client, not a closed page. In Chrome the session ends with the page's
    /// frame host, and the command that ran has no answer, as those behind it
    /// (`closing`; GitHub #1346).
    pub fn sendRaw(self: *PageSession, message: []const u8) void {
        if (self.isGone() or self.closing.load(.acquire) and outbound.SessionLink.responseId(message) != null) return;
        const with_id = json_rpc.appendSessionId(self.allocator, message, self.link.sessionId()) catch return;
        self.link.send(with_id);
    }

    /// Fail the current command with Chrome's message for it (-32000):
    /// `return session.fail("No frame with given id found");`
    pub fn fail(self: *PageSession, message: []const u8) error{Protocol} {
        return self.failure.set(.server_error, message);
    }

    /// As `fail`, with another code (-32602 for a bad argument value).
    pub fn failWithCode(self: *PageSession, code: json_rpc.Code, message: []const u8) error{Protocol} {
        return self.failure.set(code, message);
    }

    /// The frame id of `navigable_id` (a BrowsingContext id) in this Browser.
    pub fn frameId(self: *const PageSession, navigable_id: u64) ids.Token {
        return ids.frameId(self.side.?.token, navigable_id);
    }

    /// The navigable a frame id names, if it is one of this Browser's.
    pub fn navigableOf(self: *const PageSession, frame_id: []const u8) ?u64 {
        const ref = ids.parseFrameId(frame_id) orelse return null;
        if (ref.browser_token != self.side.?.token) return null;
        return ref.navigable_id;
    }

    /// Release the tab's start hold (Target.setAutoAttach
    /// {waitForDebuggerOnStart}): its first navigation starts. Runtime's
    /// runIfWaitingForDebugger reaches this, from the handler or from V8's
    /// inspector client hook.
    /// The devtools thread counts the tab's waiting sessions and releases the
    /// hold (life1's `release`) when the last one has run: Chrome's
    /// TargetHandler throttle resumes a paused target when every client it
    /// reported waiting has answered.
    pub fn runIfWaitingForDebugger(self: *PageSession) void {
        const side = self.side orelse return;
        var id: [32]u8 = @splat(0);
        const own = self.link.sessionId();
        @memcpy(id[0..own.len], own);
        side.sink.post(side.sink.context, side, .{ .run_if_waiting = .{ .tab = self.tab, .session_id = id } });
    }

    /// Every attached page session of this Browser (this one included):
    /// compare each one's `tab`, or use `side.sessionsOn(tab, buffer)`.
    pub fn browserSessions(self: *const PageSession) []const *PageSession {
        return if (self.side) |side| side.sessions.items else &.{};
    }
};
