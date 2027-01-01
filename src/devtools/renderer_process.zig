//! A page's process (GitHub #691, docs/research/a-process-for-each-page.md): one
//! Browser with the tabs that the browser's process asks for, and the page half of
//! their DevTools sessions.
//!
//! The program is the browser's own, started again (`crane --type=page`). Its first
//! thread reads the channel, and does with what it hears what the devtools thread does
//! in one process: it posts to the Browser's thread, stops a script, answers a dialog.
//! So the Browser, its record (BrowserSide) and its sessions are the same code in both,
//! and only the two ends of the seam differ: remote_renderer.zig says what is heard here.
//!
//! It ends when the channel does: nobody is left whose page it runs. The system takes
//! everything back at once, so nothing of a page is taken apart for it. And it ends itself where its
//! Browser crashed: to end is all that a crash is, once a page has a process.

const std = @import("std");
const Allocator = std.mem.Allocator;
const invariant = @import("invariant");
const platform = @import("platform");
const ipc = @import("ipc");
const browser = @import("browser");
const fetch = @import("fetch");
const messages = @import("renderer_messages.zig");
const said_by_a_page = @import("said_by_a_page.zig");
const outbound = @import("outbound.zig");
const dispatch = @import("dispatch.zig");
const protocol = @import("protocol/root.zig");
const ids = @import("ids.zig");
const host_bridge = @import("host_bridge.zig");
const browser_side = @import("browser_side.zig");
const browser_target = @import("browser_target.zig");
const server = @import("server.zig");
const targets = @import("targets.zig");
const json_rpc = @import("json_rpc.zig");
const fetch_interception = @import("fetch_interception.zig");
const worker_relay = @import("worker_relay.zig");
const worker_session = @import("worker_session.zig");
const worker_fetch_observer = @import("worker_fetch_observer.zig");
const held_tab = @import("held_tab.zig");
const page_domains = @import("domains/page_domains.zig");
const joint_history = @import("html").navigation.joint_history;
const downloads_domain = @import("domains/downloads.zig");
const WorkerRelay = worker_relay.WorkerRelay;
const WorkerSession = worker_session.WorkerSession;
const BrowserSide = browser_side.BrowserSide;
const PageSession = @import("page_session.zig").PageSession;
const Line = messages.Line;

const log = std.log.scoped(.devtools);

/// What the process exits with where its Browser crashed at its pages' memory limit
/// (Browser.crashed). Where somebody asked for the crash it is a few more (`exitOf`). The
/// browser reads no more than that it ended.
pub const crashed_exit: u8 = 70;

const CrashReason = browser_side.CrashKeep.CrashReason;

fn exitOf(reason: CrashReason) u8 {
    return crashed_exit + @as(u8, @backingInt(reason));
}

/// Why its Browser crashed, by the status that a page's process exits with; null: it did not.
pub fn crashOf(status: i32) ?CrashReason {
    return for (std.enums.values(CrashReason)) |reason| {
        if (status == exitOf(reason)) break reason;
    } else null;
}

/// What the reading thread answers itself, as the devtools thread does in one process: the
/// page's thread may stand in what it is about.
const AtOnce = struct {
    pub const Fetch = server.FetchDevtoolsHandlers.Fetch;
    pub const IO = @import("domains/io.zig");
};

/// The argument that a page's process is started with (remote_renderer.Program), its first one.
pub const argument = "--type=page";
/// Behind it, where no font of this machine is to be asked for a letter (browser process.zig Options.system_fonts): it is said to a process as it starts.
pub const without_system_fonts = "--no-system-fonts";

/// All of its arguments.
pub fn argumentsOf(system_fonts: bool) []const []const u8 {
    return if (system_fonts) &.{argument} else &.{ argument, without_system_fonts };
}

/// The program's part in a page's process.
pub const Hooks = struct {
    /// `host` runs, and no page is there yet. `tells`: the browser writes what its pages log
    /// (ServerOptions.log), and is told it, as the program would write it.
    started: ?*const fn (host: *host_bridge.BrowserHost, tells: ?LogSink) void = null,
    system_fonts: bool = true,
};

/// Where a page's process says what its pages log.
pub const LogSink = struct {
    context: *anyopaque,
    /// `text`, whole lines, BORROWED, of a page of `tab`. Any thread.
    say: *const fn (context: *anyopaque, tab: host_bridge.TabId, text: []const u8) void,
};

/// Be a page's process, until the browser goes or ends it: the program's `main`, on its
/// first thread, once the platform and the engine have had their part of the start before any other
/// thread (`initializeBeforeThreadCreation`). `allocator` is thread-safe.
pub fn main(allocator: Allocator, hooks: Hooks) !noreturn {
    const inherited = try platform.inheritedPageChannel();
    const copier: ?platform.PageChannel = if (inherited.copier.handle >= 0) inherited.copier else null;
    if (copier != null) {
        @import("engine").holdThreads();
        browser.memory_release.holdThreads(true);
    }
    // The engine and the hooks, before anybody has said which page it will be.
    _ = try browser.Process.init(.{ .has_network = false, .system_fonts = hooks.system_fonts, .agents_end_together = true, .most_engine_threads = host_bridge.RendererPool.engine_threads });
    // What a page makes when it first asks for a style is made once for all of them, while this thread waits for the browser's first word: the first
    // page waits for none of it. (It is most of what the C library's heap has in a process that is copied, 0.8 MB: nothing that the start alone
    // needed, and no copy has it twice.)
    if (copier != null) @import("dom").style.ua_sheet.build();
    try live(allocator, inherited.channel, true, hooks, copier);
    platform.endProcess(0);
}

/// `main` over any channel, until it is over, in a process that goes on: a test's, on a
/// thread of its own.
pub fn serve(allocator: Allocator, stream: platform.PageChannel) !void {
    return live(allocator, stream, false, .{}, null);
}

fn live(allocator: Allocator, stream: platform.PageChannel, own_process: bool, hooks: Hooks, copier: ?platform.PageChannel) !void {
    const channel: *ipc.Channel = ipc.Channel.create(allocator, stream, .page) catch |err| {
        platform.pageChannelClose(stream);
        return err;
    };
    defer channel.release();
    const nobody: *outbound.Outbound = try .create(allocator);
    errdefer nobody.release();
    var self: RendererProcess = .{ .allocator = allocator, .channel = channel, .settings = .init(allocator), .nobody = nobody, .own_process = own_process, .hooks = hooks, .copier = copier, .away = try .create(allocator, channel) };
    // The system takes a process's memory back, all of it at once.
    defer if (!own_process) self.deinit();
    channel.listen(.process, .{ .context = &self, .heard = RendererProcess.started });
    channel.listen(.devtools, .{ .context = &self, .heard = RendererProcess.heard });
    channel.run();
}

const RendererProcess = struct {
    allocator: Allocator,
    channel: *ipc.Channel,
    /// The process is this page's alone: it ends with it.
    own_process: bool,
    hooks: Hooks,
    /// Where it is asked for copies, until it is one.
    copier: ?platform.PageChannel,
    /// It is a copy, and has heard nothing yet.
    is_new_copy: bool = false,
    /// What its Browser asks for what the pages of a browser context share.
    away: browser.shared_state.Away,
    /// What the first message said, for the process's life.
    settings: std.heap.ArenaAllocator,
    /// The connection that a session's link here has: nothing is ever written to it
    /// (SessionLink.away).
    nobody: *outbound.Outbound,
    host: ?*host_bridge.BrowserHost = null,
    side: ?*BrowserSide = null,
    /// Where the page's requests that a session holds are counted, and its workers' relays
    /// kept. References.
    fetches: ?*fetch_interception.BrowserFetch = null,
    door: ?*worker_relay.WorkerDoor = null,
    /// The sessions attached here, by the browser's numbers for them. The reading thread's.
    sessions: std.AutoArrayHashMapUnmanaged(Line, *PageSession) = .empty,
    /// The same of its workers' sessions, each a reference.
    worker_sessions: std.AutoArrayHashMapUnmanaged(Line, *WorkerSession) = .empty,
    /// The links of the sessions of the browser's own target that hold the page's requests: `fetches` knows each
    /// by its link.
    holders: std.AutoArrayHashMapUnmanaged(Line, *outbound.SessionLink) = .empty,
    /// The workers that the browser knows of, by the number that it has for each
    /// (WorkerRelay.id), each a reference. Any thread, under `workers_lock`.
    workers: std.AutoArrayHashMapUnmanaged(u64, *WorkerRelay) = .empty,
    workers_lock: std.Io.Mutex = .init,
    /// What was said of each of its tabs, for the tab's next page (held_tab.zig). The Browser's
    /// thread's.
    tellers: std.AutoArrayHashMapUnmanaged(host_bridge.TabId, held_tab.Teller) = .empty,

    /// For a process that goes on (`serve` in a test): the Browser ends, and its record.
    fn deinit(self: *RendererProcess) void {
        if (self.side) |side| browser_side.uninstallAndWaitAborting(side, 0, null, null);
        if (self.host) |host| host.stop();
        for (self.tellers.values()) |*teller| teller.deinit(self.allocator);
        self.tellers.deinit(self.allocator);
        for (self.sessions.values()) |session| if (!session.attached) session.discard();
        self.sessions.deinit(self.allocator);
        for (self.worker_sessions.values()) |half| half.release();
        self.worker_sessions.deinit(self.allocator);
        for (self.holders.values()) |link| link.release();
        self.holders.deinit(self.allocator);
        if (self.door) |door| {
            door.close();
            door.release();
        }
        for (self.workers.values()) |relay| relay.release();
        self.workers.deinit(self.allocator);
        if (self.side) |side| side.release();
        if (self.fetches) |fetches| fetches.release();
        self.nobody.release();
        // The Browser has ended, and the channel runs no more.
        self.away.destroy();
        self.settings.deinit();
    }

    // ------------------------------------------------------------------
    // The start
    // ------------------------------------------------------------------

    fn started(context: *anyopaque, _: *ipc.Channel, message: ipc.Message) ipc.wire.Error!void {
        const self: *RendererProcess = @ptrCast(@alignCast(context));
        const arena = self.settings.allocator();
        // It lives as long as the process: the settings' texts stand in it.
        const bytes = try arena.dupe(u8, message.bytes);
        const done = switch (try ipc.wire.decode(bytes, arena, messages.ToProcess)) {
            .prepare => |p| prepared: {
                // It has done it: that is said for the process that would be started where there is no copy (remote_renderer.Started.new).
                if (self.is_new_copy) {
                    self.is_new_copy = false;
                    break :prepared {};
                }
                if (self.host != null) return error.Malformed;
                if (!std.mem.eql(u8, p.build, messages.build_id)) {
                    log.err("this program is {s} and its browser {s}: it was replaced while the browser ran", .{ messages.build_id, p.build });
                    return error.Malformed;
                }
                if (p.is_copied != (self.copier != null)) return error.Malformed;
                self.prepare(p.first_id, &p.settings) catch |err| break :prepared err;
                if (comptime @import("remote_renderer.zig").has_copies) if (p.is_copied) self.serveCopies();
            },
            .begin => |b| begun: {
                if (self.host == null or self.side != null) return error.Malformed;
                break :begun self.begin(b);
            },
        };
        done catch |err| {
            log.err("a page's process could not start its Browser: {t}", .{err});
            return error.Malformed;
        };
    }

    fn prepare(self: *RendererProcess, first_id: u64, settings: *const messages.Settings) !void {
        @import("html").window.browsing_context.startContextIdsAt(first_id);
        var config = settings.config();
        config.away = self.away;
        if (self.own_process) config.exit_when_crashed = crashed_exit;
        // Made once, for every copy.
        config.engine_at_start = self.copier != null;
        self.host = try host_bridge.BrowserHost.start(self.allocator, config);
    }

    // Being copied (platform.copyThisProcess). This process has its Browser and no page, says nothing over
    // its channel and stands still but for this: its reading thread waits to be asked, and its Browser's
    // thread makes the copy, for a copy has the one thread that makes it, and the engine and all that is
    // the Browser's belong to that one. Nothing of theirs is under way then, and no lock is held: the
    // engine has no thread (`engine.holdThreads`), nor what gives the allocator's free memory back
    // (`memory_release.holdThreads`), and the reading thread waits for this one (`copying_threads`).

    /// The Browser's and the reading one. With any other there is no copy.
    const copying_threads = 2;

    fn serveCopies(self: *RendererProcess) noreturn {
        while (platform.waitForPageCopy(self.copier.?)) |stream| {
            var asked: Copy = .{ .process = self, .stream = stream };
            self.host.?.call(&asked, Copy.run) catch break;
            platform.pageChannelClose(stream);
        } else |_| {}
        platform.endProcess(0);
    }

    const Copy = struct {
        process: *RendererProcess,
        stream: platform.PageChannel,

        fn run(context: ?*anyopaque, b: *host_bridge.Browser) void {
            const self: *Copy = @ptrCast(@alignCast(context.?));
            const process = self.process;
            // (Who asked for the copy is told why there is none, and says so.)
            const is_copy = platform.copyThisProcess(process.copier.?, self.stream, copying_threads) catch return;
            if (!is_copy) return;
            // From here on this is a page's process as any other, prepared, with one thread. Its channel is where the
            // other's was.
            process.copier = null;
            process.is_new_copy = true;
            browser.memory_release.holdThreads(false);
            if (!@import("engine").agentCopied(b.agent.?)) invariant.fail(@src(), "the process that is copied has drawn at random, and every copy would draw the same");
            // Nor does whoever finds a fault in one page's memory know the order of the next page's heap by its own.
            var seed: u64 = undefined;
            platform.fillRandom(std.mem.asBytes(&seed));
            if (b.scope.existingHeapEngine()) |heap| heap.drawAnew(seed);
            _ = platform.spawnThread(.{ .name = .from("crane-page") }, readOn, process) catch platform.endProcess(1);
        }

        fn readOn(context: ?*anyopaque) callconv(.c) void {
            const process: *RendererProcess = @ptrCast(@alignCast(context.?));
            process.channel.run();
            platform.endProcess(0);
        }
    };

    fn begin(self: *RendererProcess, start: anytype) !void {
        const host = self.host.?;
        // (Its Browser has made nothing with an id: no page is there.)
        @import("html").window.browsing_context.startContextIdsAt(start.first_id);
        const side = try BrowserSide.create(self.allocator, host, start.token, start.context_id, .{ .context = self, .post = postEvent });
        side.own_token = start.own_token;
        self.side = side;
        // Its workers' targets are named by a half that no page's has: a tab's number is one of the first, and theirs are counted from 1.
        self.fetches = try .create(self.allocator, start.own_token);
        // The browser's session holds the requests of pages in several processes.
        self.fetches.?.next_job.store(start.first_id, .monotonic);
        self.door = try .create(self.allocator, .{ .context = self, .post = postWorkerEvent }, start.token, self.fetches.?);
        // Its workers' numbers too, which their requests are named by.
        self.door.?.next_id = start.first_id;
        side.worker_door = self.door.?.retain();
        try host.openWorkerDoor(self.door.?.htmlDoor());
        try browser_side.InstallTask.post(side);
        _ = host.post(self, tellAfterTurns, nothingToDrop);
        if (self.hooks.started) |tell_program| tell_program(host, if (start.tells_log) .{ .context = self, .say = sayLog } else null);
    }

    // ------------------------------------------------------------------
    // Hearing: the reading thread, which is the devtools thread here
    // ------------------------------------------------------------------

    fn heard(context: *anyopaque, _: *ipc.Channel, message: ipc.Message) ipc.wire.Error!void {
        const self: *RendererProcess = @ptrCast(@alignCast(context));
        const side = self.side orelse return error.Malformed;
        const host = self.host.?;
        var arena_state: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena_state.deinit();
        switch (try ipc.wire.decode(message.bytes, arena_state.allocator(), messages.ToPage)) {
            .create_tab => |t| try MakeTab.post(self, t.tab, t.url, t.background, t.hold, t.window, t.restores, t.has_session_storage),
            .close_tab => |t| switch (t.at) {
                .in_order => browser_target.CloseTabTask.post(side, t.tab),
                .task_boundary => browser_target.CloseTabTask.postAt(side, t.tab, .task_boundary, t.prompt_unload),
                .session_message => browser_target.CloseTabTask.postAt(side, t.tab, .session_message, t.prompt_unload),
            },
            .tab_closes => |tab| browser_side.TabClosesTask.post(side, tab),
            .close_page => |c| browser_target.CloseTabTask.ask(side, c.tab, .{ .context = try Marker.create(self, c.tab, c.marker), .run = Marker.run, .drop = Marker.drop }),
            .activate_tab => |tab| browser_target.ActivateTabTask.post(side, tab),
            .stop_loading => |tab| browser_target.StopLoadingTask.post(side, tab),
            .release_tab => |t| server.ReleaseTask.postTo(side, t.tab, t.page_opened_it),
            .hold_popups => |hold| browser_side.HoldPopupsTask.post(side, hold),
            .privacy_control => |asked| _ = host_bridge.setGlobalPrivacyControl(host, asked),
            .screens => |list| @import("domains/screens.zig").Task.post(side, list),
            .trace => |asked| side.record(asked),

            .attach => |a| try self.attach(side, a.line, a.session_id, a.tab, .{ .text = a.target_id }, a.is_local, a.kept),
            .message => |m| {
                // Detached meanwhile: nobody waits for an answer.
                const session = self.sessions.get(m.line) orelse return;
                if (m.order == .lets_go) {
                    fetch_interception.release(side, session, .blocking);
                    fetch_interception.letGoWorkerHolds(side, session);
                }
                const posted = switch (m.order) {
                    .in_order, .lets_go => browser_side.MessageTask.post(side, session, m.raw),
                    .beside_dialogs => browser_side.MessageTask.postBesideDialogs(side, session, m.raw),
                    .navigation => browser_side.MessageTask.postUrgent(side, session, m.raw),
                    .input => browser_side.MessageTask.postInput(side, session, m.raw),
                    .at_once => return self.answerAtOnce(side, session, m.raw, arena_state.allocator()),
                };
                // Its Browser has ended, and the process ends with it.
                posted catch |err| if (err == error.OutOfMemory) return error.OutOfMemory;
            },
            .closing => |line| if (self.sessions.get(line)) |session| {
                session.closing.store(true, .release);
                session.gives_up.store(true, .release);
                // The page's thread may stand in a request that it holds.
                fetch_interception.release(side, session, .blocking);
            },
            .disables_page => |line| if (self.sessions.get(line)) |session| session.disables_page.store(true, .release),
            .dialog_left => |tab| browser_side.DialogLeftTask.post(side, tab),
            .detach => |line| if (self.sessions.fetchSwapRemove(line)) |session| {
                // It hears nothing more, though the page's thread comes to its end later: that may stand in a dialog which only
                // this session heard of.
                session.value.link.end();
                browser_side.DialogLeftTask.post(side, session.value.tab);
                fetch_interception.disablePage(side, session.value);
                fetch_interception.release(side, session.value, .blocking);
                // (What its page makes for it now is for nobody: a print ends by that, domains/printing.zig.)
                session.value.gives_up.store(true, .release);
                browser_side.DetachTask.post(side, session.value);
            },
            .revive => |r| browser_side.ReviveReloadTask.post(side, r.tab, self.sessions.get(r.line), r.command, r.reloads) catch |err| if (err == error.OutOfMemory) return error.OutOfMemory,

            .attach_worker => |a| try self.attachWorker(a.line, a.session_id, a.worker, a.is_local),
            .worker_message => |m| {
                const half = self.worker_sessions.get(m.line) orelse return;
                if (m.order != .at_once) {
                    // (Not taken: the worker is ending, and its detach follows.)
                    _ = worker_session.MessageTask.post(half, m.order, m.raw);
                    return;
                }
                const arena = arena_state.allocator();
                const command = try commandOf(m.raw, arena) orelse return;
                var one: targets.Session = .{ .id = half.id, .implicit = false, .kind = .worker, .connection_id = 0, .link = half.link, .worker = half, .server = null };
                dispatch.dispatch(server.FetchWorkerHandlers, &one, arena, &command);
            },
            .detach_worker => |line| if (self.worker_sessions.fetchSwapRemove(line)) |half| {
                worker_fetch_observer.disable(half.value);
                worker_session.DetachTask.post(half.value);
            },
            .hold_for => |h| try self.holdFor(side, h.line, h.session_id, h.is_local, &h.held),
            .decide_for => |d| if (self.holders.get(d.line)) |link| {
                const arena = arena_state.allocator();
                const command = try commandOf(d.raw, arena) orelse return;
                const holds: fetch_interception.BrowserHolds = .{ .list = self.fetches.?, .doors = &.{self.door.?}, .sides = &.{side}, .session = link };
                var one: targets.Session = .{ .id = .{ .text = link.id_buffer }, .implicit = link.sessionId().len == 0, .kind = .browser, .connection_id = 0, .link = link, .holds = &holds, .server = null };
                dispatch.dispatch(AtOnce, &one, arena, &command);
            },
            .release_worker => |worker| if (self.workerOf(worker)) |relay| {
                defer relay.release();
                relay.releaseHold();
            },
            .close_worker => |worker| if (self.workerOf(worker)) |relay| {
                defer relay.release();
                relay.closeWorker();
            },
            .end_worker_script => |worker| if (self.workerOf(worker)) |relay| {
                defer relay.release();
                relay.endScript();
            },
            .worker_waiters => |waiters| self.door.?.setWaiters(waiters),

            .marker => |m| try Marker.post(self, host, m.tab, m.number),
            .abort_script => |its| browser_side.Departure.abortScript(side, its.tab, its.document),
            .renew_abort => |tab| _ = host_bridge.renewTabAbort(host, tab),
            .abort_end => |its| host_bridge.abortTabEnd(host, its.tab, its.page_has_ms, its.since_ns),
            // (Here, and not in the page's turn: a script runs, and may ask for something before it ends.)
            .unseen => |tab| {
                host_bridge.goUnseen(host);
                browser_target.CloseTabTask.postAt(side, tab, .task_boundary, true);
            },
            .answer_dialog => |d| _ = host_bridge.answerUserPrompt(host, d.tab, d.accept, d.text),

            .window => |w| try self.window(side, w.answer, w.tab, w.window_id, w.what),
            .memory_pressure => |level| MemoryPressure.post(self, host, level),
            .clear_sessions => |k| try @import("domains/site_storage.zig").clearSessions(side, .initBorrowed(k.origin, k.top_level_site, k.has_cross_site_ancestor)),
            // Not waited for here: all that a Browser does as it leaves asks over this channel. Behind it the
            // channel is over, and the process ends as where its browser has gone.
            .leave => {
                side.record(null);
                if (self.own_process) host.leavesAnd(.{ .context = self.channel, .run = hangUp }) else self.channel.close();
            },
            .cancel_download => |guid| try downloads_domain.CancelTask.post(self.side.?, guid),
            .download_went_on => |its| try @as(@import("domains/page.zig").WentOnTask, .{ .side = self.side.?, .tab = its.tab, .guid = its.guid, .state = its.state, .received = its.received, .total = its.total }).post(),
        }
    }

    fn hangUp(context: *anyopaque) void {
        const channel: *ipc.Channel = @ptrCast(@alignCast(context));
        channel.close();
    }

    /// The link of a session here: what is sent on it goes to the browser's process, by
    /// its number there. OWNED.
    fn linkOf(self: *RendererProcess, line: Line, session_id: []const u8, is_local: bool) Allocator.Error!*outbound.SessionLink {
        const link: *outbound.SessionLink = try .create(self.allocator, self.nobody, session_id);
        link.away = .{ .context = self, .line = line, .say = say, .say_paused = sayPaused, .cookies_of = askCookies, .hears_network = hearNetwork, .hold = sayCommits, .aborted = sayAborted };
        link.is_local = is_local;
        return link;
    }

    fn attach(self: *RendererProcess, side: *BrowserSide, line: Line, session_id: []const u8, tab: host_bridge.TabId, target_id: ids.Token, is_local: bool, kept: []const messages.KeptState) ipc.wire.Error!void {
        if (session_id.len > 32) return error.Malformed;
        try self.sessions.ensureUnusedCapacity(self.allocator, 1);
        const link = try self.linkOf(line, session_id, is_local);
        defer link.release();
        const session: *PageSession = try .allocate(self.allocator, link, tab, target_id);
        session.keeper = .{ .context = self, .line = line, .say = sayKept };
        for (kept) |state| _ = session.kept.put(self.allocator, state.domain, state.bytes) catch |err| {
            session.discard();
            return err;
        };
        browser_side.AttachTask.post(side, session) catch |err| {
            session.discard();
            return if (err == error.OutOfMemory) error.OutOfMemory;
        };
        self.sessions.putAssumeCapacity(line, session);
    }

    /// One of `AtOnce`'s commands, by the handlers that the devtools thread has for it. They
    /// know a session by its target, so this has one for the call.
    fn answerAtOnce(self: *RendererProcess, side: *BrowserSide, session: *PageSession, raw: []const u8, arena: Allocator) Allocator.Error!void {
        const command = try commandOf(raw, arena) orelse return;
        var context: targets.Context = .{ .id = .{ .text = side.context_id }, .host = side.host, .side = side, .owned = false, .door = self.door.? };
        var target: targets.Target = .{ .id = session.target_id, .type = .page, .context = &context, .tab = session.tab, .url = &.{}, .title = &.{}, .window_id = 0 };
        var half: targets.Session = .{ .id = .{ .text = session.link.id_buffer }, .implicit = false, .kind = .page, .connection_id = 0, .link = session.link, .target = &target, .page = session, .server = null };
        dispatch.dispatch(AtOnce, &half, arena, &command);
    }

    /// The session of the browser's own target that is `line` holds what `held` says of the page's requests.
    fn holdFor(self: *RendererProcess, side: *BrowserSide, line: Line, session_id: []const u8, is_local: bool, held: *const @import("domains/fetch.zig").Kept) ipc.wire.Error!void {
        if (session_id.len > 32) return error.Malformed;
        const given = held.patterns orelse {
            const link = (self.holders.fetchSwapRemove(line) orelse return error.Malformed).value;
            defer link.release();
            fetch_interception.disableBrowser(self.fetches.?, &.{self.door.?}, &.{side}, link);
            return self.tell(.{ .holds_none = line });
        };
        const link = self.holders.get(line) orelse new: {
            try self.holders.ensureUnusedCapacity(self.allocator, 1);
            const link = try self.linkOf(line, session_id, is_local);
            self.holders.putAssumeCapacity(line, link);
            break :new link;
        };
        fetch_interception.enableBrowser(self.fetches.?, link, link, self.allocator, try @import("domains/fetch.zig").copyPatterns(self.allocator, given), held.handle_auth);
    }

    /// Null: it is none, which the browser's process has seen already.
    fn commandOf(raw: []const u8, arena: Allocator) Allocator.Error!?json_rpc.Command {
        return switch (json_rpc.parse(arena, raw) catch return error.OutOfMemory) {
            .failure => null,
            .command => |command| command,
        };
    }

    fn attachWorker(self: *RendererProcess, line: Line, session_id: []const u8, worker: u64, is_local: bool) ipc.wire.Error!void {
        const id = ids.Token.parse(session_id) orelse return error.Malformed;
        // It has ended meanwhile, and the browser hears of that.
        const relay = self.workerOf(worker) orelse return;
        defer relay.release();
        try self.worker_sessions.ensureUnusedCapacity(self.allocator, 1);
        const link = try self.linkOf(line, session_id, is_local);
        defer link.release();
        const half: *WorkerSession = try .allocate(self.allocator, link, relay, id);
        self.worker_sessions.putAssumeCapacity(line, half);
        _ = worker_session.AttachTask.post(half);
    }

    /// The worker that the browser calls `worker`: a reference.
    fn workerOf(self: *RendererProcess, worker: u64) ?*WorkerRelay {
        std.Io.Threaded.mutexLockUncancelable(&self.workers_lock);
        defer std.Io.Threaded.mutexUnlock(&self.workers_lock);
        return if (self.workers.get(worker)) |relay| relay.retain() else null;
    }

    /// The door's sink (worker_relay.EventSink), on the worker's thread as a rule: what the
    /// devtools thread hears of a worker in one process.
    fn postWorkerEvent(context: *anyopaque, event: worker_relay.WorkerEvent) void {
        const self: *RendererProcess = @ptrCast(@alignCast(context));
        switch (event) {
            .created => |relay| {
                const kept = kept: {
                    std.Io.Threaded.mutexLockUncancelable(&self.workers_lock);
                    defer std.Io.Threaded.mutexUnlock(&self.workers_lock);
                    self.workers.put(self.allocator, relay.id, relay) catch break :kept false;
                    break :kept true;
                };
                // No memory: it runs, and is no target.
                if (!kept) return relay.release();
                self.tell(.{ .worker_created = .{
                    .worker = relay.id,
                    .kind = relay.kind,
                    .tab = relay.tab,
                    .frame = relay.frame,
                    .elsewhere = relay.elsewhere,
                    .parent = relay.parent,
                    .url = relay.script_url,
                    .target_id = relay.target_id.?.text,
                    .service_worker = relay.service_worker,
                } });
            },
            .started => |e| {
                defer e.relay.release();
                defer e.relay.allocator.free(e.url);
                if (self.isKnown(e.relay)) return self.tell(.{ .worker_started = .{ .worker = e.relay.id, .url = e.url, .held = e.held } });
                if (e.held) e.relay.releaseHold();
            },
            .run_if_waiting => |e| {
                defer e.relay.release();
                if (self.isKnown(e.relay)) self.tell(.{ .worker_runs_if_waiting = .{ .worker = e.relay.id, .session_id = e.session_id } });
            },
            .destroyed => |relay| {
                defer relay.release();
                const known = known: {
                    std.Io.Threaded.mutexLockUncancelable(&self.workers_lock);
                    defer std.Io.Threaded.mutexUnlock(&self.workers_lock);
                    break :known self.workers.fetchSwapRemove(relay.id);
                };
                if (known) |one| {
                    self.tell(.{ .worker_destroyed = relay.id });
                    one.value.release();
                }
            },
            .page_hears => |e| {
                defer self.allocator.free(e.params);
                self.tell(.{ .page_hears = .{ .page = e.page, .event = e.event, .params = e.params } });
            },
        }
    }

    fn isKnown(self: *RendererProcess, relay: *WorkerRelay) bool {
        std.Io.Threaded.mutexLockUncancelable(&self.workers_lock);
        defer std.Io.Threaded.mutexUnlock(&self.workers_lock);
        return self.workers.contains(relay.id);
    }

    fn window(self: *RendererProcess, side: *BrowserSide, answer: messages.Answer, tab: host_bridge.TabId, window_id: i64, what: messages.ToPage.Window) Allocator.Error!void {
        const B = protocol.Browser;
        // Each reply holds the link until it has answered.
        const link = try self.linkOf(answer.line, answer.session_id, false);
        const id = answer.command;
        const reply: browser_target.WindowTask.Answer = switch (what) {
            .get_for_target => .{ .get_for_target = .{ .link = link, .id = id } },
            .get_bounds => .{ .get_bounds = .{ .link = link, .id = id } },
            .set => .{ .set = .{ .link = link, .id = id } },
            .set_contents => |c| .{ .set_contents = .{ .reply = dispatch.Reply(B.setContentsSize){ .link = link, .id = id }, .width = c.width, .height = c.height } },
        };
        browser_target.WindowTask.postTo(side, tab, window_id, reply, if (what == .set) what.set else .{}) catch |err| {
            link.release();
            return err;
        };
    }

    // ------------------------------------------------------------------
    // Saying: the Browser's thread, as a rule
    // ------------------------------------------------------------------

    fn tell(self: *RendererProcess, message: messages.ToBrowser) void {
        _ = self.channel.tell(.devtools, messages.ToBrowser, message);
    }

    /// `tell`, which the browser hears with the next word or as the turn ends.
    fn tellInTurn(self: *RendererProcess, message: messages.ToBrowser) void {
        _ = self.channel.tellInTurn(.devtools, messages.ToBrowser, message);
    }

    /// SessionLink.away's. What the browser holds of the tabs is as new as each answer.
    fn say(context: *anyopaque, line: Line, message: []const u8) void {
        const self: *RendererProcess = @ptrCast(@alignCast(context));
        if (self.host.?.isOnThread()) if (self.side.?.browser) |b| tellTabs(self, b);
        if (message.len <= said_by_a_page.longest) return self.tell(.{ .said = .{ .line = line, .message = message } });
        log.warn("{d} MB are too much for a client's message", .{message.len >> 20});
        const refusal = (said_by_a_page.refusalOf(self.allocator, message) catch null) orelse return;
        defer self.allocator.free(refusal);
        self.tell(.{ .said = .{ .line = line, .message = refusal } });
    }

    /// PageSession.keeper's.
    fn sayKept(context: *anyopaque, line: Line, domain: page_domains.Keeps, bytes: []const u8, comes_with_answer: bool) void {
        const self: *RendererProcess = @ptrCast(@alignCast(context));
        self.tell(.{ .kept = .{ .line = line, .state = .{ .domain = domain, .bytes = bytes }, .comes_with_answer = comes_with_answer } });
    }

    fn tellAfterTurns(context: ?*anyopaque, _: *host_bridge.Browser) void {
        const self: *RendererProcess = @ptrCast(@alignCast(context.?));
        self.channel.hasTurns(true);
        self.host.?.turn_hook = .{ .context = self, .run = endTurn };
    }

    /// The Browser's thread, between two turns of its loop: what has changed of its tabs, and with it whatever was said in the turn that nobody
    /// waits for. (Behind the last turn there is no such end.)
    fn endTurn(context: *anyopaque, b: *browser.Browser) void {
        const self: *RendererProcess = @ptrCast(@alignCast(context));
        tellTabs(self, b);
        if (self.host.?.stop_requested) self.channel.hasTurns(false) else self.channel.flush();
    }

    fn nothingToDrop(_: ?*anyopaque) void {}

    /// The Browser's thread, between two turns of its loop, and where a navigation commits: the
    /// browser is told what has changed of its tabs since it was told last. Nothing, as a rule: two
    /// numbers are read then.
    fn tellTabs(self: *RendererProcess, b: *browser.Browser) void {
        for (self.tellers.keys(), self.tellers.values()) |tab, *teller| {
            const history = b.sessionHistory(tab) orelse continue;
            const bounds = browser.viewport.windowBounds(b.scope, tab);
            if (!std.meta.eql(teller.window, bounds)) if (bounds) |now| {
                teller.window = now;
                self.tellInTurn(.{ .window = .{ .tab = tab, .bounds = now } });
            };
            if (teller.version == history.entries.version) continue;
            var arena_state: std.heap.ArenaAllocator = .init(self.allocator);
            defer arena_state.deinit();
            // (No memory: it is told with the next change.)
            const change = teller.changeOf(self.allocator, arena_state.allocator(), history) catch continue;
            if (change) |it| self.tellInTurn(.{ .history = .{ .tab = tab, .change = it } });
        }
    }

    /// SessionLink.away's.
    fn sayPaused(context: *anyopaque, line: Line, message: []const u8, waiting: *const fetch.network.NetworkRequest) void {
        const self: *RendererProcess = @ptrCast(@alignCast(context));
        self.tell(.{ .paused = .{ .line = line, .message = message, .url = waiting.url, .cookies = waiting.cookies.? } });
    }

    /// SessionLink.Away.hold.
    fn sayCommits(context: *anyopaque, line: Line, holds: bool) void {
        const self: *RendererProcess = @ptrCast(@alignCast(context));
        self.tell(.{ .commits = .{ .line = line, .holds = holds } });
    }

    /// SessionLink.away's.
    fn sayAborted(context: *anyopaque, line: Line, job: u64) void {
        const self: *RendererProcess = @ptrCast(@alignCast(context));
        self.tell(.{ .aborted = .{ .line = line, .job = job } });
    }

    /// SessionLink.away's.
    fn hearNetwork(context: *anyopaque, line: Line, hears: bool) void {
        const self: *RendererProcess = @ptrCast(@alignCast(context));
        self.tell(.{ .hears_network = .{ .line = line, .hears = hears } });
    }

    /// LogSink's.
    fn sayLog(context: *anyopaque, tab: host_bridge.TabId, text: []const u8) void {
        const self: *RendererProcess = @ptrCast(@alignCast(context));
        self.tell(.{ .log = .{ .tab = tab, .text = text } });
    }

    /// SessionLink.away's.
    fn askCookies(context: *anyopaque, line: Line, command: i64, urls: []const []const u8, top_level_url: ?[]const u8) void {
        const self: *RendererProcess = @ptrCast(@alignCast(context));
        self.tell(.{ .cookies_of = .{ .line = line, .command = command, .urls = urls, .top_level_url = top_level_url } });
    }

    /// The record's sink (browser_side.TargetSink): what the devtools thread is posted
    /// in one process.
    fn postEvent(context: *anyopaque, side: *BrowserSide, event: browser_side.TargetEvent) void {
        const self: *RendererProcess = @ptrCast(@alignCast(context));
        switch (event) {
            .tab_created => |e| {
                self.tell(.{ .tab_created = .{ .tab = e.tab, .opened_by = e.opened_by, .has_opener = e.has_opener, .held = e.held } });
                // (No memory: a tab whose history is not held is loaded by its address.)
                const at = self.tellers.getOrPut(self.allocator, e.tab) catch return;
                if (!at.found_existing) at.value_ptr.* = .{};
            },
            .tab_destroyed => |e| {
                if (self.tellers.fetchOrderedRemove(e.tab)) |teller| {
                    var gone = teller.value;
                    gone.deinit(self.allocator);
                }
                self.tell(.{ .tab_destroyed = e.tab });
            },
            .navigated => |e| {
                defer side.allocator.free(e.url);
                // What they wait for (`sayCommits`) is over as the browser's devtools thread has heard this.
                defer {
                    for (e.held) |link| link.release();
                    side.allocator.free(e.held);
                }
                // Its script may run on for good in this very turn.
                if (side.browser) |b| tellTabs(self, b);
                self.tell(.{ .navigated = .{ .navigable = e.navigable, .url = e.url, .cross_document = e.cross_document, .document = e.document, .page = e.page } });
            },
            .title_changed => |e| {
                defer side.allocator.free(e.title);
                self.tell(.{ .title_changed = .{ .tab = e.tab, .title = e.title } });
            },
            .run_if_waiting => |e| self.tell(.{ .run_if_waiting = .{ .tab = e.tab, .session_id = e.session_id } }),
            .dialog_opening => |e| self.tell(.{ .dialog_opening = e.tab }),
            .dialog_closed => |e| self.tell(.{ .dialog_closed = e.tab }),
            .tab_closes => |e| self.tell(.{ .tab_closes = e.tab }),
            .traced => |e| {
                defer side.allocator.free(e.bytes);
                self.tell(.{ .traced = .{ .thread = e.thread, .bytes = e.bytes, .is_last = e.is_last } });
            },
            // The browser's words to itself (`MakeTab` says the first of them here).
            .tab_made, .log, .page_hears, .process_gone => invariant.fail(@src(), "these are the browser's own"),
            .download => |change| {
                defer change.destroy();
                const told = &change.told;
                self.tell(.{ .download = .{ .guid = told.guid[0..36].*, .navigable = told.navigable, .tab = told.tab, .url = told.url, .suggested_filename = told.suggested_filename, .state = told.state, .received = told.received, .total = told.total, .refused = told.refused } });
            },
            .crashed => |keep| {
                if (self.own_process) platform.endProcess(exitOf(if (keep) |its| its.reason else .out_of_memory));
                if (keep) |k| k.destroy();
                self.channel.close();
            },
        }
    }
};

/// `create_tab`: browser_target.CreateTabTask's run, whose word to the server crosses.
const MakeTab = struct {
    process: *RendererProcess,
    tab: host_bridge.TabId,
    url: []u8,
    background: bool,
    hold: bool,
    window: ?browser.viewport.WindowChange,
    /// The history that it takes over (CreateTabTask.history), OWNED.
    history: ?joint_history.Saved,
    current: joint_history.RestoreCurrent,
    has_session_storage: bool,

    fn post(process: *RendererProcess, tab: host_bridge.TabId, url: []const u8, background: bool, hold: bool, window: ?browser.viewport.WindowChange, restores: ?messages.Restored, has_session_storage: bool) ipc.wire.Error!void {
        const allocator = process.allocator;
        const task = try allocator.create(MakeTab);
        errdefer allocator.destroy(task);
        const copy = try allocator.dupe(u8, url);
        errdefer allocator.free(copy);
        // What the browser holds was read there before it was sent.
        const history: ?joint_history.Saved = if (restores) |r| joint_history.Saved.of(allocator, &r.history) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else error.Malformed else null;
        task.* = .{ .process = process, .tab = tab, .url = copy, .background = background, .hold = hold, .window = window, .history = history, .current = if (restores) |r| r.current else .kept, .has_session_storage = has_session_storage };
        _ = process.host.?.post(task, run, drop);
    }

    fn run(context: ?*anyopaque, b: *host_bridge.Browser) void {
        const task: *MakeTab = @ptrCast(@alignCast(context.?));
        defer drop(context);
        const made = host_bridge.createTab(b, .{ .url = task.url, .background = task.background, .hold_first_navigation = task.hold, .reserved_id = task.tab, .window = task.window, .restore = if (task.history) |*h| h else null, .restore_current = task.current, .session_storage = if (task.has_session_storage) .away else .none, .transition = .auto_toplevel });
        task.process.tell(.{ .tab_made = .{ .tab = task.tab, .made = made catch null } });
    }

    fn drop(context: ?*anyopaque) void {
        const task: *MakeTab = @ptrCast(@alignCast(context.?));
        const allocator = task.process.allocator;
        if (task.history) |*h| h.deinit(allocator);
        allocator.free(task.url);
        allocator.destroy(task);
    }
};

/// `marker`: says when the Browser's thread comes to it (server.NavigateMarker).
const Marker = struct {
    process: *RendererProcess,
    tab: host_bridge.TabId,
    number: u64,

    fn create(process: *RendererProcess, tab: host_bridge.TabId, number: u64) Allocator.Error!*Marker {
        const task = try process.allocator.create(Marker);
        task.* = .{ .process = process, .tab = tab, .number = number };
        return task;
    }

    fn post(process: *RendererProcess, host: *host_bridge.BrowserHost, tab: host_bridge.TabId, number: u64) Allocator.Error!void {
        _ = host_bridge.postSessionMessageUrgent(host, try create(process, tab, number), run, drop);
    }

    fn run(context: ?*anyopaque, b: *host_bridge.Browser) void {
        const task: *Marker = @ptrCast(@alignCast(context.?));
        task.process.tell(.{ .passed = .{ .number = task.number, .shown = host_bridge.shownBy(b, task.tab) } });
        drop(context);
    }

    fn drop(context: ?*anyopaque) void {
        const task: *Marker = @ptrCast(@alignCast(context.?));
        task.process.allocator.destroy(task);
    }
};

const MemoryPressure = struct {
    allocator: Allocator,
    level: platform.MemoryPressureLevel,

    fn post(process: *RendererProcess, host: *host_bridge.BrowserHost, level: platform.MemoryPressureLevel) void {
        const task = process.allocator.create(MemoryPressure) catch return;
        task.* = .{ .allocator = process.allocator, .level = level };
        _ = host.post(task, run, drop);
    }

    fn run(context: ?*anyopaque, b: *host_bridge.Browser) void {
        const task: *MemoryPressure = @ptrCast(@alignCast(context.?));
        b.notifyMemoryPressure(task.level);
        drop(context);
    }

    fn drop(context: ?*anyopaque) void {
        const task: *MemoryPressure = @ptrCast(@alignCast(context.?));
        task.allocator.destroy(task);
    }
};
