//! A renderer that is a process of its own, as the browser's process has it
//! (GitHub #691): the devtools thread's way to the page's process, and what comes
//! back (renderer_process.zig is the other end, renderer_messages.zig what is said).
//!
//! In one process a renderer is a Browser on a thread (BrowserHost), and the devtools
//! thread posts tasks to it that carry a pointer to its record (BrowserSide). With a
//! process the record stays here, installed on no Browser, and has a `remote`: each
//! task's `post` says to it what the task would have done. The record's host is one
//! whose Browser has ended (`BrowserHost.ended`): whatever is not said yet but posted
//! finds the Browser gone, never memory that is another process's.
//!
//! Two threads use it: the devtools thread, which says, and the channel's own (one
//! for each page's process), which hears: a session's answers go to their client from there, as
//! they went from the Browser's thread, and what the tabs do goes to the devtools
//! thread, by the record's sink.
//!
//! The end. The channel's thread hears the process go, however it went, waits for the
//! system to say how, and tells the devtools thread that the renderer crashed - unless
//! the browser ended it itself (`end`), which is no crash. Nothing here waits for the
//! page's process to do anything.

const std = @import("std");
const Allocator = std.mem.Allocator;
const invariant = @import("invariant");
const platform = @import("platform");
const ipc = @import("ipc");
const runtime = @import("runtime");
const browser = @import("browser");
const cookiestore = @import("cookiestore");
const fetch = @import("fetch");
const messages = @import("renderer_messages.zig");
const outbound = @import("outbound.zig");
const dispatch = @import("dispatch.zig");
const browser_side = @import("browser_side.zig");
const host_bridge = @import("host_bridge.zig");
const cookies = @import("cookies.zig");
const events = @import("network_events.zig");
const json_rpc = @import("json_rpc.zig");
const requestIdTextFor = @import("fetch_observer.zig").requestIdTextFor;
const Watched = fetch.network.NetworkRequest.Watched;
const N = @import("protocol/root.zig").Network;
const BrowserSide = browser_side.BrowserSide;
const PageSession = @import("page_session.zig").PageSession;
const WorkerSession = @import("worker_session.zig").WorkerSession;
const worker_relay = @import("worker_relay.zig");
const worker_fetch_observer = @import("worker_fetch_observer.zig");
const WorkerRelay = worker_relay.WorkerRelay;
const Line = messages.Line;
const TabId = messages.TabId;

const log = std.log.scoped(.devtools);

fn lock(mutex: *std.Io.Mutex) void {
    std.Io.Threaded.mutexLockUncancelable(mutex);
}

fn unlock(mutex: *std.Io.Mutex) void {
    std.Io.Threaded.mutexUnlock(mutex);
}

/// How a page's process is started: `program` (null: this very program) with
/// `arguments` behind its name. BORROWED for the server's life.
pub const Program = struct {
    path: ?[]const u8 = null,
    arguments: []const []const u8 = &.{"--type=page"},
    /// One more process than there are renderers waits for the next, its engine started and its
    /// Browser made: a new tab then costs no start of a process. (Chrome's spare renderer,
    /// Firefox's preallocated processes and Safari's prewarmed one are the same.) For a browser
    /// that somebody opens tabs in, not for one that prints a page and ends.
    keeps_one_ready: bool = false,
    /// The one that waits is copied for each new page and never is one itself, where the platform copies
    /// processes: what the engine and a Browser make at their start is then in memory once, and not
    /// in each page's process.
    copied_arguments: []const []const u8 = &.{"--type=page-copier"},
    /// The first page's process, which the program has started before all else, so that the two
    /// processes start beside each other. The server's from its start on, whatever becomes of that.
    started: ?platform.PageProcess = null,

    /// Start one: the caller's to give to a renderer (`Started`) or to end (`endProcess`).
    pub fn startProcess(self: Program) platform.Error!platform.PageProcess {
        return self.startWith(self.arguments, false);
    }

    /// Start one that is copied. error.NotSupported: this platform has none.
    pub fn startCopied(self: Program) platform.Error!platform.PageProcess {
        return self.startWith(self.copied_arguments, true);
    }

    fn startWith(self: Program, given: []const []const u8, is_copied: bool) platform.Error!platform.PageProcess {
        var arguments: [8]platform.Str = undefined;
        invariant.assert(given.len <= arguments.len, @src());
        for (given, arguments[0..given.len]) |argument, *out| out.* = .from(argument);
        return platform.startPageProcess(&.{
            .program = if (self.path) |path| .from(path) else .empty,
            .arguments = .from(arguments[0..given.len]),
            .is_copied = is_copied,
        });
    }

    /// End one that no renderer has.
    pub fn endProcess(process: platform.PageProcess) void {
        platform.killPageProcess(process.id);
        _ = platform.waitPageProcess(process.id);
        platform.pageChannelClose(process.channel);
    }
};

pub const Settings = messages.Settings;

/// A page's process that has no tab yet: its Browser is being made.
pub const Started = struct {
    process: i64,
    /// A reference. It does not run yet.
    channel: *ipc.Channel,
    /// What its Browser is made with, as it crossed. OWNED.
    settings: []u8,
    /// Where it is asked for a copy, if it is one that is copied: it has no page itself.
    copier: ?platform.PageChannel = null,

    /// `process` (Program.startProcess), or a new one of `program`'s, is to make its Browser with
    /// `settings`. Where this fails it has been ended. error.BrowserGone: it had gone.
    pub fn of(allocator: Allocator, process: platform.PageProcess, settings: messages.Settings) !Started {
        const channel: *ipc.Channel = ipc.Channel.create(allocator, process.channel, .browser) catch |err| {
            Program.endProcess(process);
            return err;
        };
        var self: Started = .{ .process = process.id, .channel = channel, .settings = &.{}, .copier = if (process.copier.handle < 0) null else process.copier };
        errdefer self.end(allocator);
        self.settings = try ipc.wire.encode(allocator, messages.Settings, settings);
        if (!channel.tell(.process, messages.ToProcess, .{ .prepare = .{ .build = messages.build_id, .settings = settings, .is_copied = self.copier != null } })) return error.BrowserGone;
        return self;
    }

    /// A copy of it, for a page.
    pub fn copy(self: *const Started, allocator: Allocator) !Started {
        const settings = try allocator.dupe(u8, self.settings);
        errdefer allocator.free(settings);
        const process = try platform.copyPageProcess(self.copier.?);
        errdefer Program.endProcess(process);
        return .{ .process = process.id, .channel = try .create(allocator, process.channel, .browser), .settings = settings };
    }

    /// Whether a page with `settings` can be its.
    pub fn fits(self: *const Started, allocator: Allocator, settings: messages.Settings) Allocator.Error!bool {
        const wanted = try ipc.wire.encode(allocator, messages.Settings, settings);
        defer allocator.free(wanted);
        return std.mem.eql(u8, wanted, self.settings);
    }

    /// End one that no renderer has.
    pub fn end(self: Started, allocator: Allocator) void {
        platform.killPageProcess(self.process);
        _ = platform.waitPageProcess(self.process);
        self.channel.release();
        if (self.copier) |copier| platform.pageChannelClose(copier);
        allocator.free(self.settings);
    }
};

pub const RemoteRenderer = struct {
    /// Thread-safe.
    allocator: Allocator,
    /// The record's reference (`BrowserSide.remote`), and the server's, which joins the
    /// channel's thread (Server.joinRenderer).
    refs: std.atomic.Value(u32) = .init(2),
    /// The browser's record of this renderer. The channel's thread holds it until it
    /// has told the record's sink of the end.
    side: *BrowserSide,
    /// `side`'s, for what outlives it here (`NetworkTold`).
    token: u64,
    /// The system's number of the process, until it was waited for.
    process: i64,
    channel: *ipc.Channel,
    /// The browser context's: what its pages share is asked of it here. A reference,
    /// which outlives the channel's thread.
    profile: *browser.Profile,
    /// The answering ends of what the page's process asks, there while the channel runs: on the
    /// channel's thread, and for another under `lines_lock` as long as `answers`.
    relays: browser.shared_state.Relays,
    answers: bool = true,
    reader: ?platform.Thread = null,
    /// The browser ends it: whatever its process does from here on is no crash.
    ends: std.atomic.Value(bool) = .init(false),
    /// Set once the process has gone and was waited for.
    gone: runtime.task_sink.Signal = .{},
    /// How it went, for whoever saw `gone`.
    how: platform.PageProcessEnd = .{ .how = .unknown, .code = 0 },

    /// Which session a line is, and which markers are out. Any thread.
    lines_lock: std.Io.Mutex = .init,
    lines: std.AutoArrayHashMapUnmanaged(Line, Waiting) = .empty,
    last_line: Line = 0,
    /// Its workers that have not ended, by its own numbers for them, each a reference. The
    /// channel's thread's.
    workers: std.AutoArrayHashMapUnmanaged(u64, *WorkerRelay) = .empty,
    markers: std.AutoArrayHashMapUnmanaged(u64, *std.atomic.Value(bool)) = .empty,

    const Waiting = struct {
        /// A reference.
        link: *outbound.SessionLink,
        /// It waits for one answer, and is let go with it.
        once: bool,
        /// Whose session it is: a page's tab, or a worker by its number.
        tab: TabId = 0,
        worker: u64 = 0,
        /// Its Network domain is enabled.
        hears_network: bool = false,
    };

    /// `started` is `side`'s from here on, of `profile`'s browser context; where this fails it has
    /// been ended. The two references are the caller's: the record's, and one for who joins its
    /// thread (`join`). error.BrowserGone: the process had gone.
    pub fn start(allocator: Allocator, side: *BrowserSide, profile: *browser.Profile, started: Started, tells_log: bool) !*RemoteRenderer {
        errdefer started.end(allocator);
        const self = try allocator.create(RemoteRenderer);
        errdefer allocator.destroy(self);
        const channel = started.channel;
        const relays: browser.shared_state.Relays = try .create(allocator, profile, channel);
        errdefer relays.destroy();
        // It never ran: whoever listens on it hears that it is over.
        errdefer {
            channel.close();
            channel.run();
        }
        profile.retain();
        errdefer profile.release();
        self.* = .{ .allocator = allocator, .side = side.retain(), .token = side.token, .process = started.process, .channel = channel, .profile = profile, .relays = relays };
        errdefer side.release();
        // (Its reference is made with the thread, below.)
        relays.network.watcher = .{ .context = self, .sent = NetworkTold.sent, .answered = NetworkTold.answered, .release = NetworkTold.release };
        errdefer relays.network.watcher = null;
        channel.listen(.devtools, .{ .context = self, .heard = heard });
        if (!channel.tell(.process, messages.ToProcess, .{ .begin = .{ .token = side.token, .context_id = side.context_id, .tells_log = tells_log } })) return error.BrowserGone;
        _ = self.retain();
        errdefer _ = self.refs.fetchSub(1, .acq_rel);
        self.reader = try platform.spawnThread(.{ .name = .from("crane-page-in"), .stack_size = 1024 * 1024 }, readerMain, self);
        allocator.free(started.settings);
        profile.hearPressure(self.pressureHearer()) catch |err| log.warn("a page's process hears nothing of the system's memory: {t}", .{err});
        return self;
    }

    fn pressureHearer(self: *RemoteRenderer) browser.Profile.PressureHearer {
        return .{ .context = self, .call = tellPressure };
    }

    fn tellPressure(context: *anyopaque, level: platform.MemoryPressureLevel) void {
        const self: *RemoteRenderer = @ptrCast(@alignCast(context));
        self.tell(.{ .memory_pressure = level }) catch {};
    }

    fn readerMain(context: ?*anyopaque) callconv(.c) void {
        const self: *RemoteRenderer = @ptrCast(@alignCast(context.?));
        self.channel.run();
        {
            lock(&self.lines_lock);
            defer unlock(&self.lines_lock);
            self.answers = false;
        }
        self.relays.destroy();
        // Its end of the channel is closed. As a rule it is dead; one that is not - it
        // said what is no message, it does not read - is ended now.
        platform.killPageProcess(self.process);
        self.how = platform.waitPageProcess(self.process);
        const unasked = !self.ends.load(.acquire);
        self.gone.set();
        const side = self.side;
        // Its workers ended with it, and their clients hear so first, as in Chrome.
        self.endWorkers(unasked);
        if (unasked) {
            log.warn("a page's process ended: {t} {d}", .{ self.how.how, self.how.code });
            side.sink.post(side.sink.context, side, .{ .crashed = null });
        }
        // Whoever waited for an answer gets none from it.
        self.dropLines();
        // The last it does: the devtools thread joins it.
        self.post(.{ .process_gone = self.retain() });
        side.release();
    }

    /// End the process, wherever it stands. Any thread; returns at once.
    pub fn end(self: *RemoteRenderer) void {
        if (self.ends.swap(true, .acq_rel)) return;
        // Its thread kills it and waits for it (`readerMain`).
        self.channel.close();
    }

    /// Wait until the process has gone. Never from the channel's thread.
    pub fn waitGone(self: *RemoteRenderer) void {
        self.gone.wait();
    }

    /// A client's answer to a request of the page's sets `count` cookies: it may store those
    /// (cookiestore.CookieRelay.grant). Before the answer goes to it.
    pub fn grantCookies(self: *RemoteRenderer, count: u32) void {
        if (count == 0) return;
        lock(&self.lines_lock);
        defer unlock(&self.lines_lock);
        if (self.answers) self.relays.cookies.grant(count);
    }

    /// The process has the shared workers that `home` stands for (html.worker_processes). False:
    /// nobody waits for them any more, or it has gone already.
    pub fn beWorkersHome(self: *RemoteRenderer, home: u64) bool {
        lock(&self.lines_lock);
        defer unlock(&self.lines_lock);
        const relay = self.relays.shared_workers;
        if (self.answers) return relay.processes.began(home, relay);
        relay.processes.failed(home);
        return false;
    }

    /// Whether the process went without being told to.
    pub fn crashed(self: *const RemoteRenderer) bool {
        return self.gone.isSet() and !self.ends.load(.acquire);
    }

    /// Wait for the channel's thread to end, once `end` was asked for or the process has
    /// gone by itself, and let go of the reference that is for this.
    pub fn join(self: *RemoteRenderer) void {
        self.profile.unhearPressure(self.pressureHearer());
        if (self.reader) |reader| platform.joinThread(reader);
        self.reader = null;
        // Not with the last reference: that may go on the network's thread, which the
        // Profile's end waits for.
        self.profile.release();
        self.release();
    }

    pub fn retain(self: *RemoteRenderer) *RemoteRenderer {
        _ = self.refs.fetchAdd(1, .monotonic);
        return self;
    }

    pub fn release(self: *RemoteRenderer) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        invariant.assert(self.reader == null, @src());
        self.dropLines();
        self.lines.deinit(self.allocator);
        self.markers.deinit(self.allocator);
        self.workers.deinit(self.allocator);
        self.channel.release();
        self.allocator.destroy(self);
    }

    fn dropLines(self: *RemoteRenderer) void {
        while (true) {
            lock(&self.lines_lock);
            const found = if (self.lines.pop()) |last| last.value.link else null;
            unlock(&self.lines_lock);
            (found orelse return).release();
        }
    }

    // ------------------------------------------------------------------
    // Saying: the devtools thread
    // ------------------------------------------------------------------

    pub fn tell(self: *RemoteRenderer, what: messages.ToPage) error{BrowserGone}!void {
        if (!self.channel.tell(.devtools, messages.ToPage, what)) return error.BrowserGone;
    }

    fn addLine(self: *RemoteRenderer, link: *outbound.SessionLink, whose: struct { once: bool = false, tab: TabId = 0, worker: u64 = 0 }) Allocator.Error!Line {
        lock(&self.lines_lock);
        defer unlock(&self.lines_lock);
        self.last_line += 1;
        try self.lines.put(self.allocator, self.last_line, .{ .link = link.retain(), .once = whose.once, .tab = whose.tab, .worker = whose.worker });
        return self.last_line;
    }

    fn dropLine(self: *RemoteRenderer, line: Line) void {
        lock(&self.lines_lock);
        const found = self.lines.fetchSwapRemove(line);
        unlock(&self.lines_lock);
        if (found) |waiting| waiting.value.link.release();
    }

    /// `AttachTask`: `session`, the browser's half, has its own in the page's process
    /// from here on, by the line it is given.
    pub fn attach(self: *RemoteRenderer, session: *PageSession) error{ OutOfMemory, BrowserGone }!void {
        const line = try self.addLine(session.link, .{ .tab = session.tab });
        session.line = line;
        self.tell(.{ .attach = .{
            .line = line,
            .session_id = session.link.sessionId(),
            .tab = session.tab,
            .target_id = session.target_id.text,
            .is_local = session.link.is_local,
        } }) catch |err| {
            self.dropLine(line);
            session.line = 0;
            return err;
        };
    }

    /// `DetachTask`: the session's half there ends; the browser's half goes here and now.
    pub fn detach(self: *RemoteRenderer, session: *PageSession) void {
        if (session.line != 0) {
            self.dropLine(session.line);
            self.tell(.{ .detach = session.line }) catch {};
        }
        session.discard();
    }

    pub fn message(self: *RemoteRenderer, session: *PageSession, order: messages.ToPage.Order, raw: []const u8) error{BrowserGone}!void {
        // Never attached: its process went first.
        if (session.line == 0) return error.BrowserGone;
        try self.tell(.{ .message = .{ .line = session.line, .order = order, .raw = raw } });
    }

    /// `worker_session.AttachTask`: whether it was said.
    pub fn attachWorker(self: *RemoteRenderer, session: *WorkerSession) bool {
        const line = self.addLine(session.link, .{ .worker = session.relay.id }) catch return false;
        session.line = line;
        self.tell(.{ .attach_worker = .{
            .line = line,
            .session_id = session.link.sessionId(),
            .worker = session.relay.id,
            .is_local = session.link.is_local,
        } }) catch {
            self.dropLine(line);
            session.line = 0;
            return false;
        };
        return true;
    }

    /// `worker_session.MessageTask`.
    pub fn workerMessage(self: *RemoteRenderer, session: *WorkerSession, at_once: bool, raw: []const u8) bool {
        if (session.line == 0) return false;
        self.tell(.{ .worker_message = .{ .line = session.line, .at_once = at_once, .raw = raw } }) catch return false;
        return true;
    }

    /// `worker_session.DetachTask`: it takes the caller's reference.
    pub fn detachWorker(self: *RemoteRenderer, session: *WorkerSession) void {
        if (session.line != 0) {
            self.dropLine(session.line);
            self.tell(.{ .detach_worker = session.line }) catch {};
        }
        session.release();
    }

    /// The page's process is to answer `reply`, by what this says of it. The reply stays the
    /// caller's: it lets go of it once the question is said, or answers it itself and
    /// forgets this (`forgetAnswer`).
    pub fn answerFor(self: *RemoteRenderer, reply: anytype) Allocator.Error!messages.Answer {
        return .{ .line = try self.addLine(reply.link, .{ .once = true }), .command = reply.id, .session_id = reply.link.sessionId() };
    }

    pub fn forgetAnswer(self: *RemoteRenderer, answer: messages.Answer) void {
        self.dropLine(answer.line);
    }

    /// A marker goes to the page's thread, ahead of what its page has queued: `passed` is set
    /// once the thread came to it, or never. BORROWED until `forgetMarker`, whose
    /// number this answers.
    pub fn mark(self: *RemoteRenderer, passed: *std.atomic.Value(bool)) error{ OutOfMemory, BrowserGone }!u64 {
        const number = number: {
            lock(&self.lines_lock);
            defer unlock(&self.lines_lock);
            self.last_line += 1;
            try self.markers.put(self.allocator, self.last_line, passed);
            break :number self.last_line;
        };
        self.tell(.{ .marker = number }) catch |err| {
            self.forgetMarker(number);
            return err;
        };
        return number;
    }

    pub fn forgetMarker(self: *RemoteRenderer, number: u64) void {
        lock(&self.lines_lock);
        defer unlock(&self.lines_lock);
        _ = self.markers.swapRemove(number);
    }

    // ------------------------------------------------------------------
    // Hearing: the channel's thread
    // ------------------------------------------------------------------

    fn heard(context: *anyopaque, _: *ipc.Channel, message_: ipc.Message) ipc.wire.Error!void {
        const self: *RemoteRenderer = @ptrCast(@alignCast(context));
        if (message_.call != null) return error.Malformed;
        var arena_state: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena_state.deinit();
        switch (try ipc.wire.decode(message_.bytes, arena_state.allocator(), messages.ToBrowser)) {
            .said => |said| try self.pass(said.line, said.message),
            .passed => |number| {
                lock(&self.lines_lock);
                defer unlock(&self.lines_lock);
                // Its watch may be over.
                if (self.markers.fetchSwapRemove(number)) |marker| marker.value.store(true, .release);
            },
            .tab_made => |e| self.post(.{ .tab_made = .{ .tab = e.tab, .made = e.made } }),
            .download => |d| {
                const path = if (d.state == .completed) self.relays.downloads.takePath(&d.guid) else null;
                defer if (path) |one| self.allocator.free(one);
                self.post(.{ .download = try .copy(self.allocator, &.{ .guid = &d.guid, .navigable = d.navigable, .tab = d.tab, .url = d.url, .suggested_filename = d.suggested_filename, .state = d.state, .received = d.received, .total = d.total, .path = path, .refused = d.refused }) });
            },
            .tab_created => |e| self.post(.{ .tab_created = .{ .tab = e.tab, .opened_by = e.opened_by, .has_opener = e.has_opener, .held = e.held } }),
            .tab_destroyed => |tab| self.post(.{ .tab_destroyed = .{ .tab = tab } }),
            .navigated => |e| self.post(.{ .navigated = .{ .navigable = e.navigable, .url = try self.allocator.dupe(u8, e.url), .cross_document = e.cross_document, .group = e.group } }),
            .title_changed => |e| self.post(.{ .title_changed = .{ .tab = e.tab, .title = try self.allocator.dupe(u8, e.title) } }),
            .run_if_waiting => |e| self.post(.{ .run_if_waiting = .{ .tab = e.tab, .session_id = e.session_id } }),
            .dialog_opening => |tab| self.post(.{ .dialog_opening = .{ .tab = tab, .answer = .{ .context = self, .answer = answeredByTab } } }),
            .dialog_closed => |tab| self.post(.{ .dialog_closed = .{ .tab = tab } }),
            .hears_network => |h| {
                lock(&self.lines_lock);
                defer unlock(&self.lines_lock);
                if (self.lines.getPtr(h.line)) |waiting| waiting.hears_network = h.hears;
            },
            .log => |l| self.post(.{ .log = .{ .tab = l.tab, .text = try self.allocator.dupe(u8, l.text) } }),
            .cookies_of => |asked| try self.answerCookies(arena_state.allocator(), asked),
            .worker_created => |w| try self.workerCreated(w),
            .worker_started => |w| {
                const relay = self.workers.get(w.worker) orelse return error.Malformed;
                const url = try relay.allocator.dupe(u8, w.url);
                self.postOfWorker(relay, .{ .started = .{ .relay = relay.retain(), .url = url, .held = w.held } });
            },
            .worker_runs_if_waiting => |w| {
                const relay = self.workers.get(w.worker) orelse return error.Malformed;
                self.postOfWorker(relay, .{ .run_if_waiting = .{ .relay = relay.retain(), .session_id = w.session_id } });
            },
            .worker_destroyed => |worker| {
                const relay = relay: {
                    lock(&self.lines_lock);
                    defer unlock(&self.lines_lock);
                    break :relay (self.workers.fetchSwapRemove(worker) orelse return error.Malformed).value;
                };
                // (The event has the reference.)
                self.postOfWorker(relay, .{ .destroyed = relay });
            },
        }
    }

    // Workers. The devtools thread has a record of each (WorkerRelay.createRemote), and
    // hears of it by the door of the browser context, as it does of a worker of this process.

    fn workerCreated(self: *RemoteRenderer, w: anytype) ipc.wire.Error!void {
        // Its context is going.
        const door = self.side.worker_door orelse return;
        {
            lock(&self.lines_lock);
            defer unlock(&self.lines_lock);
            try self.workers.ensureUnusedCapacity(self.allocator, 1);
            if (self.workers.contains(w.worker)) return error.Malformed;
        }
        const relay: *WorkerRelay = try .createRemote(door, self, w.worker, w.kind, w.tab, w.frame, w.parent, w.url, .{ .text = w.target_id });
        {
            lock(&self.lines_lock);
            defer unlock(&self.lines_lock);
            self.workers.putAssumeCapacity(w.worker, relay);
        }
        self.postOfWorker(relay, .{ .created = relay.retain() });
    }

    fn postOfWorker(_: *RemoteRenderer, relay: *WorkerRelay, event: worker_relay.WorkerEvent) void {
        // `destroyed` gives the devtools thread the last reference, and that may be done with it
        // before this call is.
        _ = relay.retain();
        defer relay.release();
        _ = relay.postEvent(event);
    }

    /// The process has gone, and each worker of it: `crashed` tells their sessions so.
    fn endWorkers(self: *RemoteRenderer, was_crash: bool) void {
        lock(&self.lines_lock);
        var workers = self.workers;
        self.workers = .empty;
        unlock(&self.lines_lock);
        defer workers.deinit(self.allocator);
        for (workers.values()) |relay| {
            if (was_crash) relay.closed_by_devtools.store(true, .release);
            self.postOfWorker(relay, .{ .destroyed = relay });
        }
    }

    // ------------------------------------------------------------------
    // The network: what goes over it for the page, told to the sessions that hear it. The
    // relay's calls, on the network's thread or the channel's (NetworkRelay.Watcher).
    // ------------------------------------------------------------------

    /// Network.requestWillBeSentExtraInfo and responseReceivedExtraInfo, as fetch_observer.zig says
    /// them in one process, and Chrome's NetworkHandler in the browser's
    /// (DevToolsObserver::OnRawRequest, OnRawResponse): the page's process has neither the
    /// cookies that went nor those that came.
    const NetworkTold = struct {
        fn of(context: *anyopaque) *RemoteRenderer {
            return @ptrCast(@alignCast(context));
        }

        fn release(context: *anyopaque) void {
            of(context).release();
        }

        fn sent(context: *anyopaque, watched: Watched, url: []const u8, headers: []const fetch.network.NetworkRequest.Header) void {
            const self = of(context);
            var arena_state: std.heap.ArenaAllocator = .init(self.allocator);
            defer arena_state.deinit();
            const arena = arena_state.allocator();
            var object: std.json.ObjectMap = .empty;
            for (headers) |h| {
                // Its place in the request, where there is no cookie: it does not go out.
                if (h.value.len == 0 and std.ascii.eqlIgnoreCase(h.name, "cookie")) continue;
                events.putHeader(arena, &object, h.name, h.value) catch return;
            }
            if (events.headerOf(&object, "host") == null) if (events.hostOf(url)) |host| events.putHeader(arena, &object, "Host", host) catch return;
            events.sortHeaders(&object);
            self.tellSessions(arena, watched, N.requestWillBeSentExtraInfo, .{
                .requestId = "",
                .associatedCookies = &.{},
                .headers = .{ .object = object },
                .connectTiming = .{ .requestTime = events.monotonicSeconds() },
            });
        }

        fn answered(context: *anyopaque, watched: Watched, response: *const fetch.network.NetworkResponse) void {
            const self = of(context);
            var arena_state: std.heap.ArenaAllocator = .init(self.allocator);
            defer arena_state.deinit();
            const arena = arena_state.allocator();
            var object: std.json.ObjectMap = .empty;
            for (response.headers) |h| events.putHeader(arena, &object, h.name, h.value) catch return;
            events.sortHeaders(&object);
            self.tellSessions(arena, watched, N.responseReceivedExtraInfo, .{
                .requestId = "",
                .blockedCookies = &.{},
                .headers = .{ .object = object },
                .resourceIPAddressSpace = events.addressSpaceOf(response.address_space),
                .statusCode = response.status,
            });
        }
    };

    /// `E` with `given` to each session that hears of `watched`: those of its tab, or, of none, those
    /// of its worker.
    fn tellSessions(self: *RemoteRenderer, arena: Allocator, watched: Watched, comptime E: type, given: E.Params) void {
        var params = given;
        var buffer: [48]u8 = undefined;
        params.requestId = if (watched.request == 0)
            ""
        else if (watched.worker != 0)
            worker_fetch_observer.requestIdTextFor(watched.worker, watched.request, &buffer)
        else
            requestIdTextFor(self.token, watched.request, &buffer);
        var links: std.ArrayListUnmanaged(*outbound.SessionLink) = .empty;
        defer for (links.items) |link| link.release();
        {
            lock(&self.lines_lock);
            defer unlock(&self.lines_lock);
            // A worker's own script is named by its target.
            if (watched.request == 0) {
                const relay = self.workers.get(watched.worker) orelse return;
                buffer[0..32].* = relay.target_id.?.text;
                params.requestId = buffer[0..32];
            }
            for (self.lines.values()) |waiting| {
                if (!waiting.hears_network) continue;
                if (if (watched.tab != 0) waiting.tab != watched.tab else waiting.worker != watched.worker) continue;
                links.append(arena, waiting.link) catch return;
                _ = waiting.link.retain();
            }
        }
        for (links.items) |link| link.send(json_rpc.encodeEvent(link.allocator, E, params, link.sessionId()) catch continue);
    }

    /// Network.getCookies for the page and its frames, whose URLs only its process knows:
    /// answered here, where the cookies are.
    fn answerCookies(self: *RemoteRenderer, arena: Allocator, asked: anytype) ipc.wire.Error!void {
        const link = self.linkOf(asked.line) orelse return;
        const reply: dispatch.Reply(N.getCookies) = .{ .link = link, .id = asked.command };
        const jar = self.profile.scope.existing(cookiestore.CookieJar) orelse return reply.fail(.internal_error, "Internal error");
        const found = cookies.forUrls(arena, jar, asked.urls, asked.top_level_url) catch return reply.fail(.internal_error, "Out of memory");
        reply.ok(.{ .cookies = found });
    }

    /// A dialog of a page's process is answered with its tab's name (Server.answerDialog,
    /// `ToPage.answer_dialog`).
    fn answeredByTab(_: *anyopaque, _: bool, _: []const u8) bool {
        return false;
    }

    fn post(self: *RemoteRenderer, event: browser_side.TargetEvent) void {
        self.side.sink.post(self.side.sink.context, self.side, event);
    }

    /// Whose line `line` is: a reference. Null: its session has gone here, and what it still
    /// said there comes to nobody.
    fn linkOf(self: *RemoteRenderer, line: Line) ?*outbound.SessionLink {
        lock(&self.lines_lock);
        defer unlock(&self.lines_lock);
        const waiting = self.lines.get(line) orelse return null;
        if (waiting.once) _ = self.lines.swapRemove(line) else _ = waiting.link.retain();
        return waiting.link;
    }

    /// One message of a session goes to its client.
    fn pass(self: *RemoteRenderer, line: Line, text: []const u8) ipc.wire.Error!void {
        const link = self.linkOf(line) orelse return;
        defer link.release();
        link.send(try link.allocator.dupe(u8, text));
    }
};
