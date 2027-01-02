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
//! page's process to do anything. All that it said before it went counts: the channel is read to
//! its end first, and what the browser holds of its tabs and sessions goes along with the word
//! of the end (`makeKeep`), for the tabs' next pages.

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
const ids = @import("ids.zig");
const outbound = @import("outbound.zig");
const dispatch = @import("dispatch.zig");
const browser_side = @import("browser_side.zig");
const host_bridge = @import("host_bridge.zig");
const cookies = @import("cookies.zig");
const events = @import("network_events.zig");
const json_rpc = @import("json_rpc.zig");
const said_by_a_page = @import("said_by_a_page.zig");
const fetch_observer = @import("fetch_observer.zig");
const requestIdTextFor = fetch_observer.requestIdTextFor;
const Watched = fetch.network.NetworkRequest.Watched;
const N = @import("protocol/root.zig").Network;
const BrowserSide = browser_side.BrowserSide;
const PageSession = @import("page_session.zig").PageSession;
const WorkerSession = @import("worker_session.zig").WorkerSession;
const worker_relay = @import("worker_relay.zig");
const PageElsewhere = @import("html").worker_inspection.PageElsewhere;
const worker_fetch_observer = @import("worker_fetch_observer.zig");
const fetch_interception = @import("fetch_interception.zig");
const fetch_domain = @import("domains/fetch.zig");
const webdriver_stores = @import("webdriver_stores.zig");
const WorkerRelay = worker_relay.WorkerRelay;
const page_domains = @import("domains/page_domains.zig");
const held_tab = @import("held_tab.zig");
const CrashKeep = browser_side.CrashKeep;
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
    /// How long that one stays, ms, where it is a program that was started and gives no copies, and nobody opens a tab. It has more than 5 MB of its own
    /// there, on macOS, and saves the next tab 15 ms: a browser that works on in the tabs that it has gains nothing from it (GitHub #2331). The
    /// next tab starts a process of its own then, and another one waits behind it. One that is copied stays: its copies have their memory from it.
    /// Null: for good.
    ///
    /// The three browsers keep theirs for as long as there is memory. Chrome 160's spare renderer has an end by time where the program around it
    /// gives one, which Chrome does on Android alone (SpareRenderProcessHostManagerImpl::StartDestroyTimer). Firefox 162 has its preallocated
    /// processes two minutes after its last new page still (asked on December 30, 2026). WebKit as of that day has no end by time for its
    /// prewarmed one (WebProcessPool::prewarmProcess); Safari 27.3 itself: not asked.
    ready_stays_ms: ?u32 = 30_000,
    /// `startFirst`'s, which the program has started before all else, so that the two processes start
    /// beside each other. The server's from its start on, whatever becomes of that.
    started: ?platform.PageProcess = null,
    /// The file of this very program, where that is started: the server holds it for as long as it runs.
    own: platform.OwnProgram = .{},
    /// Who stands between the browser and each process that it starts, for a test of what such a one may say.
    between: ?Between = null,

    pub const Between = struct {
        context: *anyopaque,
        /// The process as the browser has it from here on. Any thread.
        stand: *const fn (context: *anyopaque, process: platform.PageProcess) platform.PageProcess,
    };

    /// Start one: the caller's to give to a renderer (`Started.of`) or to end (`endProcess`).
    pub fn startProcess(self: Program) platform.Error!platform.PageProcess {
        return self.startWith(.{ .handle = -1 }, false);
    }

    /// Start one that is copied for each page and never has one itself: what the engine and a Browser
    /// make at their start is then in memory once, and not in each page's process.
    pub fn startCopied(self: Program) platform.Error!platform.PageProcess {
        return self.startWith(.{ .handle = -1 }, true);
    }

    fn startWith(self: Program, channel: platform.PageChannel, is_copied: bool) platform.Error!platform.PageProcess {
        var arguments: [8]platform.Str = undefined;
        invariant.assert(self.arguments.len <= arguments.len, @src());
        for (self.arguments, arguments[0..self.arguments.len]) |argument, *out| out.* = .from(argument);
        const process = try platform.startPageProcess(&.{
            .program = if (self.path) |path| .from(path) else .empty,
            .own = self.own,
            .arguments = .from(arguments[0..self.arguments.len]),
            .channel = channel,
            .is_copied = is_copied,
        });
        return if (self.between) |between| between.stand(between.context, process) else process;
    }

    /// Start the first process that a server with this program needs.
    ///
    /// Where one is kept ready and the system copies processes, that is the one which is copied, and the first page has a copy of
    /// it as every later one has (GitHub #2330): a browser then begins one program for its pages and not two, and what the
    /// engine and a Browser make at their start is in its memory once. The page waits for the copy, which takes less than what the
    /// second program took of the machine beside it. Else it is the first page's own.
    ///
    /// So no page's process is the one that the system started. What all copies of a browser's life have in common, and what
    /// not, stands at `Copier`.
    pub fn startFirst(self: Program) platform.Error!platform.PageProcess {
        return if (comptime has_copies) (if (self.keeps_one_ready) self.startCopied() else self.startProcess()) else self.startProcess();
    }

    /// End one that no renderer has.
    pub fn endProcess(process: platform.PageProcess) void {
        platform.killPageProcess(process.id);
        _ = platform.waitPageProcess(process.id);
        platform.pageChannelClose(process.channel);
        if (process.copier.handle >= 0) platform.pageChannelClose(process.copier);
    }
};

pub const Settings = messages.Settings;

/// Whether this platform copies processes: the one that waits ready is then copied for each page.
pub const has_copies = platform.capabilities.page_process_copies != .unsupported;

/// The process that is copied for each page, for the threads that ask it. It never has a page itself.
///
/// What all its copies start with, and so all pages of a browser's life:
/// - the places of the program, the engine's heap and Crane's in memory, and what is laid out in them;
/// - the seed of V8's hash tables;
/// - the browser context's settings, which each page's process is given anyhow.
///
/// What none has of it or of another copy: numbers that a page draws (`Math.random()` has a seed from the system in each copy,
/// `engine.agentCopied`, and all else asks the system at each draw), keys, ids, names of its sessions, the random order of Crane's heap (runtime/heap
/// `Engine.drawAnew`), and the way to the browser: a copy has the channel that was made for it in the place of the other's, and not the one on
/// which copies are asked for. It has the standard streams in common, as every process of the browser. (tests/devtools/page_process_test.zig, "pages whose processes are copies of one draw different random
/// numbers ...", "... has no way to the browser but its own".)
///
/// Chrome's zygote copies itself before there is an isolate: its renderers have the program's places in common, and a seed and a
/// heap of their own each. Firefox 162's fork server copies a process that has loaded the
/// program and no more, with the same in common. Safari 27.3 has no such thing: its system starts each process, and gives all of them the
/// places of its libraries. Whoever has taken over one page's process knows more of the next one's here than there, and has still to get in.
///
/// An engine made after the copy would give each page a seed and a heap of its own, and costs 1.7 MB for each page - a hundred small ones about 400 MB of
/// their own and not 232 - and each new tab 0.6 to 0.9 ms, counted on x86-64 Linux on December 30, 2026. So the engine is copied (GitHub
/// #2337). The sandbox for a page's process is the time to ask again: what one page knows of another is worth most once it is held.
pub const Copier = struct {
    allocator: Allocator,
    refs: std.atomic.Value(u32) = .init(1),
    /// One asks at a time.
    mutex: std.Io.Mutex = .init,
    /// OWNED.
    end: platform.PageChannel,
    /// How many copies there were; and it gives none any more.
    given: std.atomic.Value(u32) = .init(0),
    is_over: std.atomic.Value(bool) = .init(false),

    pub fn retain(self: *Copier) *Copier {
        _ = self.refs.fetchAdd(1, .monotonic);
        return self;
    }

    pub fn release(self: *Copier) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        platform.pageChannelClose(self.end);
        self.allocator.destroy(self);
    }

    fn copy(self: *Copier, channel: platform.PageChannel) platform.Error!i64 {
        if (comptime !has_copies) return error.NotSupported;
        lock(&self.mutex);
        defer unlock(&self.mutex);
        if (self.is_over.load(.monotonic)) return error.NotFound;
        errdefer self.is_over.store(true, .release);
        const id = try platform.copyPageProcess(self.end, channel);
        _ = self.given.fetchAdd(1, .monotonic);
        return id;
    }
};

/// A page's process that has no tab yet: its Browser is being made, or it is itself.
pub const Started = struct {
    process: union(enum) {
        /// The system's number of one that runs.
        runs: i64,
        to_be: ToBe,
    },
    /// A reference. It does not run yet.
    channel: *ipc.Channel,
    /// What its Browser is made with, as it crossed, of one that waits. OWNED.
    settings: []u8,
    /// The first of its ids (`messages.firstIdOf`).
    first_id: u64,
    /// Where it is asked for a copy, if it is one that is copied: it has no page itself. A reference.
    copier: ?*Copier = null,

    /// One that is still to be made, by the thread that hears its channel: neither the system nor the process
    /// that is copied holds up the devtools thread. What is said to it meanwhile waits in the channel.
    const ToBe = struct {
        /// BORROWED for the server's life.
        program: Program,
        /// The process that it is to be a copy of, a reference. Null: `program` is started.
        copier: ?*Copier,
        /// Its end of its channel. OWNED.
        end: platform.PageChannel,

        /// Where there is no copy the program is started in its place, on the same channel: what was said there it needs as well.
        fn make(self: ToBe) platform.Error!i64 {
            if (self.copier) |copier| {
                if (copier.copy(self.end)) |id| return id else |err| switch (err) {
                    // There may be one, which has that end of the channel (`RemoteRenderer.beMade`).
                    error.Io => return err,
                    else => log.warn("devtools: the process that waits ready gives no copy, and one is started in its place: {t}", .{err}),
                }
            }
            return (try self.program.startWith(self.end, false)).id;
        }

        fn drop(self: ToBe) void {
            platform.pageChannelClose(self.end);
            if (self.copier) |copier| copier.release();
        }
    };

    /// `process` (Program.startProcess) is to make its Browser with `settings`; its ids begin at
    /// `first_id` (`messages.firstIdOf`). Where this fails it has been ended.
    pub fn of(allocator: Allocator, process: platform.PageProcess, settings: messages.Settings, first_id: u64) !Started {
        const channel: *ipc.Channel = ipc.Channel.create(allocator, process.channel, .browser) catch |err| {
            Program.endProcess(process);
            return err;
        };
        var self: Started = .{ .process = .{ .runs = process.id }, .channel = channel, .settings = &.{}, .first_id = first_id };
        errdefer self.end(allocator);
        if (process.copier.handle >= 0) {
            const copier = allocator.create(Copier) catch |err| {
                platform.pageChannelClose(process.copier);
                return err;
            };
            copier.* = .{ .allocator = allocator, .end = process.copier };
            self.copier = copier;
        }
        self.settings = try ipc.wire.encode(allocator, messages.Settings, settings);
        // (One that has gone already is no error: who gives it to a renderer hears of it.)
        _ = channel.tell(.process, messages.ToProcess, self.toPrepare(settings));
        return self;
    }

    /// One that is still to be made: a copy of the process that `copier` asks, whose Browser was made with `settings`, or `program` is started.
    /// It is a renderer's at once: none waits like this.
    pub fn new(allocator: Allocator, program: Program, copier: ?*Copier, settings: messages.Settings, first_id: u64) !Started {
        const pair = try platform.newPageChannelPair();
        errdefer platform.pageChannelClose(pair[1]);
        const channel: *ipc.Channel = ipc.Channel.create(allocator, pair[0], .browser) catch |err| {
            platform.pageChannelClose(pair[0]);
            return err;
        };
        const self: Started = .{ .process = .{ .to_be = .{ .program = program, .copier = if (copier) |its| its.retain() else null, .end = pair[1] } }, .channel = channel, .settings = &.{}, .first_id = first_id };
        // A copy hears it as well, for there may be none (`ToBe.make`). It goes out with the next word, that it begins (`RemoteRenderer.start`).
        _ = channel.tellSoon(.process, messages.ToProcess, self.toPrepare(settings));
        return self;
    }

    fn toPrepare(self: *const Started, settings: messages.Settings) messages.ToProcess {
        return .{ .prepare = .{ .build = messages.build_id, .first_id = self.first_id, .settings = settings, .is_copied = self.copier != null } };
    }

    /// Whether a page with `settings` can be its.
    pub fn fits(self: *const Started, allocator: Allocator, settings: messages.Settings) Allocator.Error!bool {
        const wanted = try ipc.wire.encode(allocator, messages.Settings, settings);
        defer allocator.free(wanted);
        return std.mem.eql(u8, wanted, self.settings);
    }

    /// End one that no renderer has.
    pub fn end(self: Started, allocator: Allocator) void {
        switch (self.process) {
            .runs => |id| {
                platform.killPageProcess(id);
                _ = platform.waitPageProcess(id);
            },
            .to_be => |to_be| to_be.drop(),
        }
        self.channel.release();
        if (self.copier) |copier| copier.release();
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
    /// The system's number of the process, until it was waited for: `kill` is how it is ended
    /// by any thread but the channel's. 0: it is still to be made (`to_be`), or never was.
    process: i64,
    /// The channel's thread's, until it has.
    to_be: ?Started.ToBe,
    /// Set once it is there, or there will be none.
    made: runtime.task_sink.Signal = .{},
    /// Under `lines_lock`: it is to go as soon as it is there.
    is_to_go: bool = false,
    /// Under `lines_lock`. The channel's thread is about to wait for the process: from then on its
    /// number may be another one's.
    waited_for: bool = false,
    /// A client had it crash (`crash`).
    crashed_by_client: std.atomic.Value(bool) = .init(false),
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
    /// When it was asked to end itself (`leave`; the monotonic clock, ns). 0: it was not.
    asked_to_leave_ns: std.atomic.Value(u64) = .init(0),
    /// And how long it has for that, ms: as long as a page has in one process for coming out of its script (browser.BrowserHost.stuck_after_ms). All are asked at
    /// once. Before `leave`.
    leave_ms: u32 = 2000,
    /// It has a site's shared or service workers, or is to have them (`beWorkersHome`). Under `lines_lock`.
    is_home: bool = false,
    /// The home (html.worker_processes) that it is as soon as its process says something. Under `lines_lock`.
    home_to_be: ?u64 = null,
    /// The recording (tracing.Asked's `thread`) that it was told of last and has not said its last for; 0: none.
    is_traced_for: std.atomic.Value(u64) = .init(0),
    /// Set once the process has gone and was waited for.
    gone: runtime.task_sink.Signal = .{},
    /// How it went, for whoever saw `gone`.
    how: platform.PageProcessEnd = .{ .how = .unknown, .code = 0 },

    /// Which session a line is, and which markers are out. Any thread.
    lines_lock: std.Io.Mutex = .init,
    lines: std.AutoArrayHashMapUnmanaged(Line, Waiting) = .empty,
    last_line: Line = 0,
    /// The first of the ids that its process gives.
    first_id: u64,
    /// The sessions of the browser's own target that hold its requests, and the line of each (`holdFor`).
    /// The devtools thread's.
    holders: std.AutoArrayHashMapUnmanaged(*const anyopaque, Line) = .empty,
    /// Its workers that have not ended, by its own numbers for them, each a reference. The
    /// channel's thread's.
    workers: std.AutoArrayHashMapUnmanaged(u64, *WorkerRelay) = .empty,
    markers: std.AutoArrayHashMapUnmanaged(u64, *messages.Passed) = .empty,
    /// All that its process was told, until it says something: no page has run in one that goes without
    /// a word - it was ended as it waited ready, or it could not start - so another one is told the
    /// same (`takeOver`). Under `lines_lock`; null: it is not kept, or no more. Each OWNED.
    told: ?std.ArrayListUnmanaged([]u8) = .empty,
    /// Of the waiters that it was told of last (`tellWaiters`); null: of none, and it knows of none. The
    /// devtools thread's.
    waiters: ?u64 = null,
    /// The tabs that the browser named there (`makeTab`) and has not heard the making of. Under `lines_lock`.
    to_come: std.ArrayListUnmanaged(TabId) = .empty,
    /// Each of its tabs, from its `tab_created` on, and what its process said of it since: for the next page of it, and
    /// for a client that asks for the tab's history (`navigationHistory`). Under `lines_lock`.
    held: std.AutoArrayHashMapUnmanaged(TabId, held_tab.Held) = .empty,
    /// What its tabs had in their session storage, once it has gone, but for what went with `makeKeep`. OWNED, each. Under `lines_lock`.
    left: std.AutoArrayHashMapUnmanaged(u64, *@import("storage").SessionAreas) = .empty,
    /// The cookies of the requests that clients hold.
    told_cookies: @import("paused_cookies.zig").Told = .{},
    /// The links that wait for the news of a page that has just come (`holdForWorkers`), each with a
    /// reference. The channel's thread's.
    committing: std.ArrayListUnmanaged(*outbound.SessionLink) = .empty,

    const Waiting = struct {
        /// A reference. The answers that the process owes are awaited on it (`SessionLink.expect`).
        link: *outbound.SessionLink,
        whose: Whose,
        /// Its Network domain is enabled.
        hears_network: bool = false,
        /// What the page's process has said of the session's domains since it attached there.
        /// OWNED.
        kept: page_domains.Kept = .{},
        /// The commands of WebDriver's that the browser does with the page's word (webdriver_stores.zig).
        begun: std.ArrayListUnmanaged(webdriver_stores.Begun) = .empty,
        /// What it has said of them for a command whose answer is still to come: none of it holds before. The tab may go on without the page between the two, and
        /// then the next one is asked instead (`beLeft`, Server.goOnElsewhere). OWNED.
        with_answer: page_domains.Kept = .{},

        /// Whether it is a session on the page of `tab`.
        fn isOfPage(self: *const Waiting, tab: TabId) bool {
            return self.whose == .tab and self.whose.tab == tab;
        }

        fn letGo(self: Waiting, allocator: Allocator) void {
            for ([_]page_domains.Kept{ self.kept, self.with_answer }) |one| {
                var kept = one;
                kept.deinit(allocator);
            }
            var begun = self.begun;
            for (begun.items) |one| one.deinit(allocator);
            begun.deinit(allocator);
            switch (self.whose) {
                .tab, .worker => {},
                // The requests that it decided on went with their page.
                .holder => {
                    var left: std.ArrayListUnmanaged(i64) = .empty;
                    defer left.deinit(allocator);
                    self.link.takeExpected(allocator, &left) catch {};
                    for (left.items) |id| dispatch.sendError(self.link, id, @backingInt(dispatch.Code.invalid_params), fetch_interception.invalid_id, null);
                },
                // As where the window's Browser has gone (browser_target.WindowTask.drop).
                .command => |id| dispatch.sendError(self.link, id, @backingInt(dispatch.Code.server_error), "Browser window not found", null),
            }
            self.link.release();
        }
    };

    /// Whose word is heard on a line, and so what may be said there (`pass`).
    const Whose = union(enum) {
        /// A session on the page of this tab.
        tab: TabId,
        /// A session on the worker of this number.
        worker: u64,
        /// One on the browser's own target that holds the process's requests, by a link of its own: the session, compared and
        /// never dereferenced (`holders`). Null: it holds none any more, and is owed answers still.
        holder: ?*const anyopaque,
        /// The browser's own session waits for one answer, to this command, and the line is let go of with it.
        command: i64,
    };

    /// `started` is `side`'s from here on, of `profile`'s browser context; where this fails it has
    /// been ended. The two references are the caller's: the record's, and one for who joins its
    /// thread (`join`).
    pub fn start(allocator: Allocator, side: *BrowserSide, profile: *browser.Profile, started: Started, tells_log: bool) !*RemoteRenderer {
        errdefer started.end(allocator);
        const self = try allocator.create(RemoteRenderer);
        errdefer allocator.destroy(self);
        const channel = started.channel;
        const relays: browser.shared_state.Relays = try .create(allocator, profile, channel);
        errdefer relays.destroy();
        // It never ran: whoever listens on it hears that it is over.
        errdefer channel.runUnheard();
        profile.retain();
        errdefer profile.release();
        self.* = .{ .allocator = allocator, .side = side.retain(), .token = side.own_token, .process = if (started.process == .runs) started.process.runs else 0, .to_be = if (started.process == .to_be) started.process.to_be else null, .first_id = started.first_id, .channel = channel, .profile = profile, .relays = relays };
        errdefer side.release();
        // (Its reference is made with the thread, below.)
        relays.shared_workers.frame_token = side.token;
        relays.network.watcher = .{ .context = self, .sent = NetworkTold.sent, .answered = NetworkTold.answered, .icon_told = NetworkTold.iconTold, .tabs = NetworkTold.tabs, .release = NetworkTold.release };
        errdefer relays.network.watcher = null;
        channel.listen(.devtools, .{ .context = self, .heard = heard });
        channel.after_read = profile.pageWatch();
        // (One that has gone already is heard of as at any other time: Server.beginsAgain.)
        _ = channel.tell(.process, messages.ToProcess, .{ .begin = .{ .first_id = started.first_id, .token = side.token, .own_token = side.own_token, .context_id = side.context_id, .tells_log = tells_log } });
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
        const is_there = if (self.to_be) |to_be| self.beMade(to_be) else true;
        self.made.set();
        if (is_there) self.channel.run() else self.channel.runUnheard();
        {
            lock(&self.lines_lock);
            defer unlock(&self.lines_lock);
            self.answers = false;
            // What its tabs had in their session storage is theirs yet: `makeKeep`, `takeOver`.
            self.left = self.relays.session_storage.takeAll();
        }
        self.relays.destroy();
        _ = self.goOn();
        self.committing.clearAndFree(self.allocator);
        // Its end of the channel is closed, and all that it said was heard. As a rule it is dead; one
        // that is not - it said what is no message, it does not read - is ended now.
        self.kill();
        {
            lock(&self.lines_lock);
            defer unlock(&self.lines_lock);
            self.waited_for = true;
        }
        if (self.process != 0) self.how = platform.waitPageProcess(self.process);
        const unasked = !self.ends.load(.acquire);
        self.gone.set();
        const side = self.side;
        // Its workers ended with it, and their clients hear so first, as in Chrome.
        self.endWorkers(unasked);
        if (unasked) {
            log.warn("a page's process ended: {t} {d}", .{ self.how.how, self.how.code });
            side.sink.post(side.sink.context, side, .{ .crashed = self.makeKeep() });
        }
        // Whoever waited for an answer gets none from it. (From the next one, perhaps: `takeOver`.)
        if (self.hasBegun()) self.dropLines();
        // The last it does: the devtools thread joins it.
        self.post(.{ .process_gone = self.retain() });
        side.release();
    }

    /// The process itself, on the channel's thread. False: there is none, and the channel is over at once, as of a process
    /// that went before it had begun.
    ///
    /// A copy may be there all the same, whose number nobody has said: the process that is copied ended in the moment
    /// in which it had made it, or took too long. It has the other end of the channel, and works. The browser could not
    /// end it, and waited for it at its own end, for good. So it hears that the channel is over, and ends. And what it has said by
    /// then nobody hears: the tab is another process's to make.
    fn beMade(self: *RemoteRenderer, to_be: Started.ToBe) bool {
        self.to_be = null;
        const id = to_be.make() catch |err| none: {
            log.warn("devtools: no process for a page: {t}", .{err});
            platform.pageChannelShutdown(to_be.end);
            break :none 0;
        };
        to_be.drop();
        lock(&self.lines_lock);
        defer unlock(&self.lines_lock);
        self.process = id;
        if (self.is_to_go and id != 0) platform.killPageProcess(id);
        return id != 0;
    }

    /// The channel's thread, its last word heard: what the browser holds of the page, OWNED, for
    /// the tabs' next one. Null: there is no memory for it.
    fn makeKeep(self: *RemoteRenderer) ?*CrashKeep {
        lock(&self.lines_lock);
        defer unlock(&self.lines_lock);
        return self.keepOf(if (self.crashed_by_client.load(.acquire)) .{} else endOf(self.how));
    }

    /// Its one tab goes on in another process, and this one's page goes to its end where nobody sees it (Server.leaveUnseen): what the browser holds of the
    /// page, OWNED, for the tab's next one. Null: it stays, or there is no memory for that.
    ///
    /// It stays if the page's thread has come to `marker`, which goes ahead of the navigation that the tab is left for. That is the one word which says who asks
    /// the server for the next page, this process or the other: whichever comes first, this or the marker (main, January 1, 2027; GitHub #2559). The thread that
    /// hears the channel says the marker under the same lock, and hears a request that the page's thread makes behind it behind it: of one that it has not heard it
    /// has heard no request either, and from here on it lets none through. So a server is asked once. The devtools thread.
    ///
    /// What the page has answered by then is answered, and what its commands left is in what is returned; of what it says from here on no session hears a word, so that
    /// the next page is asked for all that had no answer.
    pub fn beLeft(self: *RemoteRenderer, marker: *const messages.Passed) ?*CrashKeep {
        lock(&self.lines_lock);
        defer unlock(&self.lines_lock);
        // (Or it has gone by itself, which is heard of. And it may just have opened a window, which the devtools thread has not heard of: that one needs its thread.)
        if (!self.answers or self.ends.load(.acquire) or marker.heard() != null or self.held.count() > 1) return null;
        const keep = self.keepOf(.{}) orelse return null;
        self.relays.network.is_left.store(true, .release);
        self.relays.service_workers.is_left.store(true, .release);
        var i = self.lines.count();
        while (i > 0) {
            i -= 1;
            const waiting = self.lines.values()[i];
            if (waiting.whose != .tab) continue;
            self.lines.swapRemoveAt(i);
            waiting.letGo(self.allocator);
        }
        return keep;
    }

    /// (Under `lines_lock`.)
    fn keepOf(self: *RemoteRenderer, how: CrashKeep.End) ?*CrashKeep {
        const keep = self.allocator.create(CrashKeep) catch return null;
        keep.* = .{ .allocator = self.allocator, .end = how };
        for (self.held.keys(), self.held.values()) |tab, *held| {
            // (One that cannot be read is no history: the tab is loaded by its address.)
            var saved = held.history(self.allocator) orelse continue;
            const listed = held_tab.listed(self.allocator, &saved) catch {
                saved.deinit(self.allocator);
                continue;
            };
            const one: CrashKeep.Tab = .{ .tab = tab, .entries = listed.entries, .current = listed.current, .window = held.window, .history = saved, .session_storage = if (self.answers) self.relays.session_storage.share(tab) else if (self.left.fetchSwapRemove(tab)) |its| its.value else null };
            keep.tabs.append(self.allocator, one) catch CrashKeep.freeTab(self.allocator, one);
        }
        var each = self.lines.iterator();
        while (each.next()) |line| {
            keep.sessions.append(self.allocator, .{ .line = line.key_ptr.*, .kept = line.value_ptr.kept }) catch break;
            line.value_ptr.kept = .{};
        }
        return keep;
    }

    /// The words of Chrome's browser for how a page's process went (base/process/kill_posix.cc
    /// GetTerminationStatusImpl, content/browser/devtools/protocol/target_handler.cc
    /// TerminationStatusToString; BSD-3: the words, not the code).
    fn endOf(how: platform.PageProcessEnd) CrashKeep.End {
        return switch (how.how) {
            // SIGINT, SIGKILL and SIGTERM, whose numbers are the same on every such system, come from
            // somebody who ends it: the memory killer, a user. Any other is a fault of its own.
            .signaled => .{ .status = switch (how.code) {
                2, 9, 15 => "killed",
                else => "crashed",
            }, .code = how.code },
            // Its script had no memory left, or somebody asked for the crash: that is all its process ends itself for.
            .exited => if (@import("renderer_process.zig").crashOf(how.code)) |reason| .of(reason) else .{ .status = if (how.code == 0) "normal" else "abnormal", .code = how.code },
            .unknown => .{},
        };
    }

    /// End the process, wherever it stands: it is no crash. Any thread; returns at once. What its
    /// pages have said by then is taken in: a cookie, what they stored.
    pub fn end(self: *RemoteRenderer) void {
        if (self.ends.swap(true, .acq_rel)) return;
        self.kill();
    }

    /// `end` for a process that has pages or workers still, at the end of the browser or of its browser context: it ends itself, once
    /// what they put off until then is done (Browser.leave). A fetchLater() is sent, and what a page committed to IndexedDB, and waits for
    /// another transaction, is written: the browser has not heard of either. None of their scripts runs any more. `join` ends one
    /// that takes longer than `leave_ms`. Any thread; returns at once.
    ///
    /// (Chrome 160 sends a fetchLater() too as it closes, and as a client disposes of a browser context.)
    pub fn leave(self: *RemoteRenderer) void {
        if (!self.hasSomebody()) return self.end();
        if (self.ends.swap(true, .acq_rel)) return;
        self.asked_to_leave_ns.store(@max(platform.monotonicNow().ns, 1), .release);
        if (!self.channel.tell(.devtools, messages.ToPage, .leave)) self.kill();
    }

    /// Whether it has a page or a worker, or is to have one: a process whose last tab was closed has done all that a tab's end does. But
    /// for what a client's trace is still to have of it.
    fn hasSomebody(self: *RemoteRenderer) bool {
        if (self.is_traced_for.load(.acquire) != 0) return true;
        lock(&self.lines_lock);
        defer unlock(&self.lines_lock);
        return self.is_home or self.held.count() != 0;
    }

    /// The system ends the process, wherever it stands, and the channel's thread hears of it: a crash,
    /// but for who asked for it (Server.endPage). Any thread; returns at once.
    pub fn kill(self: *RemoteRenderer) void {
        lock(&self.lines_lock);
        defer unlock(&self.lines_lock);
        if (self.process == 0) self.is_to_go = true else if (!self.waited_for) platform.killPageProcess(self.process);
    }

    /// Page.crash: as `kill`, and it is told as a crash whatever the system says of it.
    pub fn crash(self: *RemoteRenderer) void {
        self.crashed_by_client.store(true, .release);
        self.forgetTold();
        self.kill();
    }

    /// The system's number of the process, once it has been made; 0: there never was one. It says nothing of
    /// whether that runs. Any thread but the channel's.
    pub fn processId(self: *RemoteRenderer) i64 {
        self.made.wait();
        return self.process;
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

    /// The process is to have the workers that `home` stands for (html.worker_processes). It is asked for a word here, and hears of them behind
    /// that: the list keeps them until then, so a process that goes without a word has lost none, and the next one hears of them
    /// (Server.beginsAgain, `takeOver`). False: it has gone, and no other one can stand in for it.
    pub fn beWorkersHome(self: *RemoteRenderer, home: u64) bool {
        {
            lock(&self.lines_lock);
            defer unlock(&self.lines_lock);
            self.is_home = true;
            self.home_to_be = home;
        }
        self.tell(.{ .marker = .{ .number = nobodys_marker, .tab = 0 } }) catch return false;
        return true;
    }

    /// No line's and no marker's number (`last_line`).
    const nobodys_marker = 0;

    /// Whether it is no end that the browser gave it that a process comes to which has taken no message
    /// (`tell`): it goes, or it has gone, and the devtools thread hears of the crash.
    pub fn crashed(self: *const RemoteRenderer) bool {
        return !self.ends.load(.acquire);
    }

    /// Wait for the channel's thread to end, once `end` or `leave` was asked for or the process has
    /// gone by itself, and let go of the reference that is for this.
    pub fn join(self: *RemoteRenderer) void {
        const asked_ns = self.asked_to_leave_ns.load(.acquire);
        if (asked_ns != 0) {
            const until_ns = asked_ns + @as(u64, self.leave_ms) * std.time.ns_per_ms;
            while (!self.gone.isSet()) {
                const left_ns = until_ns -| platform.monotonicNow().ns;
                if (left_ns == 0) {
                    log.warn("a page's process took too long to leave, and is ended", .{});
                    self.kill();
                    break;
                }
                _ = self.gone.waitTimeout(left_ns);
            }
        }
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
        self.forgetTold();
        for (self.held.values()) |*held| held.deinit(self.allocator);
        for (self.left.values()) |areas| areas.release();
        self.left.deinit(self.allocator);
        self.held.deinit(self.allocator);
        self.markers.deinit(self.allocator);
        self.to_come.deinit(self.allocator);
        self.holders.deinit(self.allocator);
        self.told_cookies.deinit(self.allocator);
        self.workers.deinit(self.allocator);
        self.channel.release();
        self.allocator.destroy(self);
    }

    fn dropLines(self: *RemoteRenderer) void {
        while (true) {
            lock(&self.lines_lock);
            const found = if (self.lines.pop()) |last| last.value else null;
            unlock(&self.lines_lock);
            (found orelse return).letGo(self.allocator);
        }
    }

    // ------------------------------------------------------------------
    // Saying: the devtools thread
    // ------------------------------------------------------------------

    pub fn tell(self: *RemoteRenderer, what: messages.ToPage) error{BrowserGone}!void {
        if (what == .trace) if (what.trace) |asked| self.is_traced_for.store(asked.thread, .release);
        const kept = self.keepTold(what);
        if (self.channel.tell(.devtools, messages.ToPage, what)) return;
        // It went before it had begun, and the next one hears it.
        if (!kept or self.ends.load(.acquire)) return error.BrowserGone;
    }

    /// Who waits for a new worker of its process, where that is news there. The devtools thread.
    pub fn tellWaiters(self: *RemoteRenderer, waiters: worker_relay.WorkerDoor.Waiters) void {
        const hash = waiters.hash();
        if (hash == self.waiters orelse (worker_relay.WorkerDoor.Waiters{}).hash()) return;
        self.tell(.{ .worker_waiters = waiters }) catch return;
        self.waiters = hash;
    }

    fn keepTold(self: *RemoteRenderer, what: messages.ToPage) bool {
        lock(&self.lines_lock);
        defer unlock(&self.lines_lock);
        const told = &(self.told orelse return false);
        if (ipc.wire.encode(self.allocator, messages.ToPage, what)) |bytes| {
            if (told.append(self.allocator, bytes)) return true else |_| self.allocator.free(bytes);
        } else |_| {}
        // Some of it is worse than none: its end is a crash then, as any other's.
        self.dropTold();
        return false;
    }

    /// Nothing is to be said for it again.
    fn forgetTold(self: *RemoteRenderer) void {
        lock(&self.lines_lock);
        defer unlock(&self.lines_lock);
        self.dropTold();
    }

    /// Its process has said something. The channel's thread.
    fn begins(self: *RemoteRenderer) void {
        const home = home: {
            lock(&self.lines_lock);
            defer unlock(&self.lines_lock);
            self.dropTold();
            defer self.home_to_be = null;
            break :home self.home_to_be orelse return;
        };
        const relay = self.relays.shared_workers;
        // (Where nobody asks for them any more, the server has been told to end it: WorkerProcesses.endIfIdle.)
        _ = relay.processes.began(home, relay);
    }

    /// (Under `lines_lock`.)
    fn dropTold(self: *RemoteRenderer) void {
        var told = self.told orelse return;
        self.told = null;
        for (told.items) |bytes| self.allocator.free(bytes);
        told.deinit(self.allocator);
    }

    /// Whether its process has said something.
    pub fn hasBegun(self: *RemoteRenderer) bool {
        lock(&self.lines_lock);
        defer unlock(&self.lines_lock);
        return self.told == null;
    }

    /// Its process, which was told nothing that waits for an answer, stands in for `gone`'s, which went
    /// before it had begun: it is told the same, and answers what that was asked. The
    /// devtools thread. False: it is not to be.
    pub fn takeOver(self: *RemoteRenderer, gone: *RemoteRenderer) bool {
        lock(&gone.lines_lock);
        defer unlock(&gone.lines_lock);
        lock(&self.lines_lock);
        defer unlock(&self.lines_lock);
        const told = &(self.told orelse return false);
        const said = if (gone.told) |*list| list else return false;
        told.ensureUnusedCapacity(self.allocator, said.items.len) catch return false;
        invariant.assert(self.lines.count() == 0 and self.markers.count() == 0 and self.to_come.items.len == 0, @src());
        std.mem.swap(@TypeOf(self.lines), &self.lines, &gone.lines);
        std.mem.swap(@TypeOf(self.markers), &self.markers, &gone.markers);
        std.mem.swap(@TypeOf(self.to_come), &self.to_come, &gone.to_come);
        std.mem.swap(@TypeOf(self.holders), &self.holders, &gone.holders);
        self.last_line = gone.last_line;
        self.is_home = gone.is_home;
        std.mem.swap(?u64, &self.home_to_be, &gone.home_to_be);
        if (gone.waiters) |waiters| self.waiters = waiters;
        // (The relays of one that has gone went with its channel.)
        if (self.answers) self.relays.session_storage.takeOver(&gone.left) else std.mem.swap(@TypeOf(self.left), &self.left, &gone.left);
        // (One that takes none of it goes too, and is heard of.)
        for (said.items) |bytes| {
            told.appendAssumeCapacity(bytes);
            _ = self.channel.send(.devtools, bytes);
        }
        said.clearRetainingCapacity();
        gone.dropTold();
        return true;
    }

    /// `tab`, which its process is to make, has `areas` already, those that its last one has left: before `makeTab`, for its page may ask for them as soon as it is told of
    /// the tab. They are taken, but where there is no memory.
    pub fn giveSessionStorage(self: *RemoteRenderer, tab: TabId, areas: *@import("storage").SessionAreas) Allocator.Error!void {
        lock(&self.lines_lock);
        defer unlock(&self.lines_lock);
        if (self.answers) return self.relays.session_storage.give(tab, areas);
        // It has gone already: they are for the one that stands in for it.
        try self.left.put(self.allocator, tab, areas);
    }

    /// Its process makes a tab, by the name that the browser gave it.
    pub fn makeTab(self: *RemoteRenderer, tab: @FieldType(messages.ToPage, "create_tab")) error{ OutOfMemory, BrowserGone }!void {
        {
            lock(&self.lines_lock);
            defer unlock(&self.lines_lock);
            try self.to_come.append(self.allocator, tab.tab);
        }
        return self.tell(.{ .create_tab = tab });
    }

    /// Where `tab` stands among those that its process is still to make. (Under `lines_lock`.)
    fn placeToCome(self: *const RemoteRenderer, tab: TabId) ?usize {
        return std.mem.indexOfScalar(TabId, self.to_come.items, tab);
    }

    fn addLine(self: *RemoteRenderer, link: *outbound.SessionLink, whose: Whose) Allocator.Error!Line {
        lock(&self.lines_lock);
        defer unlock(&self.lines_lock);
        self.last_line += 1;
        try self.lines.put(self.allocator, self.last_line, .{ .link = link.retain(), .whose = whose });
        return self.last_line;
    }

    fn takeLine(self: *RemoteRenderer, line: Line) ?Waiting {
        lock(&self.lines_lock);
        defer unlock(&self.lines_lock);
        return if (self.lines.fetchSwapRemove(line)) |found| found.value else null;
    }

    fn dropLine(self: *RemoteRenderer, line: Line) void {
        if (self.takeLine(line)) |waiting| waiting.letGo(self.allocator);
    }

    /// `AttachTask`: `session`, the browser's half, has its own in the page's process
    /// from here on, by the line it is given, with what the browser holds of the session's
    /// state on the tab's last page.
    pub fn attach(self: *RemoteRenderer, session: *PageSession) error{ OutOfMemory, BrowserGone }!void {
        const line = try self.addLine(session.link, .{ .tab = session.tab });
        session.line = line;
        var kept: [std.enums.values(page_domains.Keeps).len]messages.KeptState = undefined;
        var count: usize = 0;
        for (std.enums.values(page_domains.Keeps)) |domain| if (session.kept.messages.get(domain)) |bytes| {
            kept[count] = .{ .domain = domain, .bytes = bytes };
            count += 1;
        };
        self.tell(.{ .attach = .{
            .line = line,
            .session_id = session.link.sessionId(),
            .tab = session.tab,
            .target_id = session.target_id.text,
            .is_local = session.link.is_local,
            .kept = kept[0..count],
        } }) catch |err| {
            self.dropLine(line);
            session.line = 0;
            return err;
        };
    }

    /// `DetachTask`: the session's half there ends; the browser's half goes here and now.
    pub fn detach(self: *RemoteRenderer, session: *PageSession) void {
        self.part(session);
        session.discard();
    }

    /// The session's half there ends, and the browser's goes on with the tab's next page (Server.leaveUnseen). What the client has asked of this one and no
    /// script has come to does not run any more, and nothing that is said there is heard from now on.
    pub fn part(self: *RemoteRenderer, session: *PageSession) void {
        if (session.line == 0) return;
        self.tell(.{ .closing = session.line }) catch {};
        self.dropLine(session.line);
        self.tell(.{ .detach = session.line }) catch {};
    }

    /// The sessions of the browser's own target hold none of its requests any more.
    pub fn holdForNobody(self: *RemoteRenderer) void {
        while (self.holders.count() != 0) {
            const line = self.holders.values()[0];
            const waiting = self.sessionOf(line);
            defer if (waiting) |its| its.link.release();
            self.holdFor(self.holders.keys()[0], if (waiting) |its| its.link else return, .{});
        }
    }

    pub fn message(self: *RemoteRenderer, session: *PageSession, order: messages.ToPage.Order, raw: []const u8) error{BrowserGone}!void {
        // Never attached: its process went first.
        if (session.line == 0) return error.BrowserGone;
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        self.noteHeaders(arena.allocator(), raw);
        try self.tell(.{ .message = .{ .line = session.line, .order = order, .raw = self.told_cookies.untell(self.allocator, arena.allocator(), raw) } });
    }

    /// `command` of `session`, where it is one of WebDriver's that the browser does with the page's word. False: it is the page's alone.
    pub fn webDriverCommand(self: *RemoteRenderer, arena: Allocator, session: *PageSession, command: *const json_rpc.Command) error{ OutOfMemory, BrowserGone }!bool {
        var question: []const u8 = "";
        const begun = try webdriver_stores.begin(self.allocator, arena, command, &question) orelse return false;
        {
            lock(&self.lines_lock);
            defer unlock(&self.lines_lock);
            errdefer begun.deinit(self.allocator);
            const waiting = self.lines.getPtr(session.line) orelse return error.BrowserGone;
            try waiting.begun.append(self.allocator, begun);
        }
        _ = session.link.expect(command.id);
        try self.tell(.{ .message = .{ .line = session.line, .order = .in_order, .raw = question } });
        return true;
    }

    /// The page of `line` answers the command `id` with `text`. True: that was the browser's to hear, and the client hears of it here, now or later. The channel's thread.
    fn finishWebDriver(self: *RemoteRenderer, line: Line, link: *outbound.SessionLink, id: i64, text: []const u8) Allocator.Error!bool {
        var begun = begun: {
            lock(&self.lines_lock);
            defer unlock(&self.lines_lock);
            const waiting = self.lines.getPtr(line) orelse return false;
            break :begun for (waiting.begun.items, 0..) |one, i| {
                if (one.id == id) break waiting.begun.swapRemove(i);
            } else return false;
        };
        var is_over = true;
        defer if (is_over) begun.deinit(self.allocator);
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        switch (try webdriver_stores.next(&begun, self.allocator, arena.allocator(), self.profile, link.sessionId(), text)) {
            .as_said => return false,
            .result => |result| {
                if (self.isAnswered(line, id)) link.send(try json_rpc.encodeRawResult(link.allocator, id, result, link.sessionId()));
                return true;
            },
            .ask => |question| {
                {
                    lock(&self.lines_lock);
                    defer unlock(&self.lines_lock);
                    const waiting = self.lines.getPtr(line) orelse return true;
                    try waiting.begun.append(self.allocator, begun);
                    is_over = false;
                }
                self.tell(.{ .message = .{ .line = line, .order = .in_order, .raw = question } }) catch {};
                return true;
            },
        }
    }

    /// The headers that a client's command `raw` gives the page's requests go out with them, whatever
    /// they are: before the page's process hears of them, for that one may not choose each
    /// (fetch.network.GivenHeaders). (What Fetch.continueRequest gives is asked for its names there,
    /// domains/fetch.zig.)
    fn noteHeaders(self: *RemoteRenderer, arena: Allocator, raw: []const u8) void {
        const method = N.setExtraHTTPHeaders.method;
        if (std.mem.indexOf(u8, raw, method) == null) return;
        const command = json_rpc.messageValue(arena, raw) catch return;
        if (command != .object) return;
        const name = command.object.get("method") orelse return;
        const params = command.object.get("params") orelse return;
        if (name != .string or !std.mem.eql(u8, name.string, method) or params != .object) return;
        const headers = params.object.get("headers") orelse return;
        const network = self.profile.scope.existing(fetch.network.NetworkContext) orelse return;
        // (No memory for one: the requests with it fail.)
        if (headers == .object) for (headers.object.keys(), headers.object.values()) |key, value| if (value == .string) network.given_headers.note(key, value.string) catch {};
    }

    /// `worker_session.AttachTask`: whether it was said.
    pub fn attachWorker(self: *RemoteRenderer, session: *WorkerSession) bool {
        session.link.tracks = true;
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
    pub fn workerMessage(self: *RemoteRenderer, session: *WorkerSession, order: messages.ToPage.WorkerOrder, raw: []const u8) bool {
        if (session.line == 0) return false;
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        self.noteHeaders(arena.allocator(), raw);
        self.tell(.{ .worker_message = .{ .line = session.line, .order = order, .raw = self.told_cookies.untell(self.allocator, arena.allocator(), raw) } }) catch return false;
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

    /// `session`, one of the browser's own target, holds of its requests what `held` says from here on: of
    /// none, none. `its` is that session's link.
    pub fn holdFor(self: *RemoteRenderer, session: *const anyopaque, its: *outbound.SessionLink, held: fetch_domain.Kept) void {
        const line = self.holders.get(session) orelse new: {
            if (held.patterns == null) return;
            break :new self.addHolder(session, its) catch return;
        };
        if (held.patterns == null) {
            _ = self.holders.swapRemove(session);
            lock(&self.lines_lock);
            defer unlock(&self.lines_lock);
            // What is owed to it comes still (`ToBrowser.holds_none`), and no event.
            if (self.lines.getPtr(line)) |waiting| waiting.whose = .{ .holder = null };
        }
        self.tell(.{ .hold_for = .{ .line = line, .session_id = its.sessionId(), .is_local = its.is_local, .held = held } }) catch {};
    }

    fn addHolder(self: *RemoteRenderer, session: *const anyopaque, its: *outbound.SessionLink) Allocator.Error!Line {
        try self.holders.ensureUnusedCapacity(self.allocator, 1);
        const own: *outbound.SessionLink = try .create(self.allocator, its.outbound, its.sessionId());
        defer own.release();
        own.is_local = its.is_local;
        own.tracks = true;
        const line = try self.addLine(own, .{ .holder = session });
        self.holders.putAssumeCapacity(session, line);
        return line;
    }

    /// Whether `id` is one that its process gave.
    pub fn gave(self: *const RemoteRenderer, id: u64) bool {
        return id >= self.first_id and id - self.first_id < messages.own_ids;
    }

    /// `session`'s command `id` is about a request that it held here, and is answered there. False: it holds none
    /// here, or the process has gone.
    pub fn decideFor(self: *RemoteRenderer, session: *const anyopaque, id: i64, raw: []const u8) bool {
        const line = self.holders.get(session) orelse return false;
        const link = (self.sessionOf(line) orelse return false).link;
        defer link.release();
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        _ = link.expect(id);
        self.tell(.{ .decide_for = .{ .line = line, .raw = self.told_cookies.untell(self.allocator, arena.allocator(), raw) } }) catch {
            _ = link.answered(id);
            return false;
        };
        return true;
    }

    /// The page's process is to answer `reply`, by what this says of it. The reply stays the
    /// caller's: it lets go of it once the question is said, or answers it itself and
    /// forgets this (`forgetAnswer`).
    pub fn answerFor(self: *RemoteRenderer, reply: anytype) Allocator.Error!messages.Answer {
        return .{ .line = try self.addLine(reply.link, .{ .command = reply.id }), .command = reply.id, .session_id = reply.link.sessionId() };
    }

    pub fn forgetAnswer(self: *RemoteRenderer, answer: messages.Answer) void {
        if (self.takeLine(answer.line)) |waiting| waiting.link.release();
    }

    /// A number for the page's process to say (`ToBrowser.passed`): `passed` is set
    /// then, or never. BORROWED until `forgetMarker`.
    pub fn newMarker(self: *RemoteRenderer, passed: *messages.Passed) Allocator.Error!u64 {
        lock(&self.lines_lock);
        defer unlock(&self.lines_lock);
        self.last_line += 1;
        try self.markers.put(self.allocator, self.last_line, passed);
        return self.last_line;
    }

    /// A marker about `tab` goes to the page's thread, ahead of what its page has queued: it says its
    /// number when it comes to it.
    pub fn mark(self: *RemoteRenderer, tab: TabId, passed: *messages.Passed) error{ OutOfMemory, BrowserGone }!u64 {
        const number = try self.newMarker(passed);
        self.tell(.{ .marker = .{ .number = number, .tab = tab } }) catch |err| {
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
        self.begins();
        var arena_state: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena_state.deinit();
        switch (try ipc.wire.decode(message_.bytes, arena_state.allocator(), messages.ToBrowser)) {
            .said => |said| try self.pass(said.line, said.message),
            .passed => |at| {
                lock(&self.lines_lock);
                defer unlock(&self.lines_lock);
                // Its watch may be over.
                if (self.markers.fetchSwapRemove(at.number)) |marker| marker.value.say(at.shown);
            },
            .tab_made => |e| {
                {
                    lock(&self.lines_lock);
                    defer unlock(&self.lines_lock);
                    _ = self.to_come.swapRemove(self.placeToCome(e.tab) orelse return error.Malformed);
                }
                if (e.made) |made| if (made != e.tab and !self.gave(made)) return error.Malformed;
                self.post(.{ .tab_made = .{ .tab = e.tab, .made = e.made } });
            },
            .download => |d| {
                const path = if (d.state == .completed) self.relays.downloads.takePath(&d.guid) else null;
                defer if (path) |one| self.allocator.free(one);
                self.post(.{ .download = try .copy(self.allocator, &.{ .guid = &d.guid, .navigable = d.navigable, .tab = d.tab, .url = d.url, .suggested_filename = d.suggested_filename, .state = d.state, .received = d.received, .total = d.total, .path = path, .refused = d.refused }) });
            },
            .tab_created => |e| {
                // One that the browser named, or a page's popup, of the process's own numbers.
                {
                    lock(&self.lines_lock);
                    defer unlock(&self.lines_lock);
                    if (!self.gave(e.tab) and self.placeToCome(e.tab) == null) return error.Malformed;
                    _ = try self.held.getOrPutValue(self.allocator, e.tab, .{});
                }
                self.post(.{ .tab_created = .{ .tab = e.tab, .opened_by = e.opened_by, .has_opener = e.has_opener, .held = e.held, .behind = if (e.opened_by != null) self.holdForOpened() else &.{} } });
            },
            .tab_destroyed => |tab| {
                {
                    lock(&self.lines_lock);
                    defer unlock(&self.lines_lock);
                    if (self.held.fetchOrderedRemove(tab)) |held| {
                        var gone = held.value;
                        gone.deinit(self.allocator);
                    }
                }
                self.relays.session_storage.forget(tab);
                self.post(.{ .tab_destroyed = .{ .tab = tab } });
            },
            .kept => |k| {
                lock(&self.lines_lock);
                defer unlock(&self.lines_lock);
                // Its session may have gone here.
                const waiting = self.lines.getPtr(k.line) orelse return;
                if (waiting.whose != .tab) return error.Malformed;
                // (One that is said by itself has in it what one before it had that waits for its answer, and waits with it.)
                const waits = k.comes_with_answer or waiting.with_answer.messages.get(k.state.domain) != null;
                _ = try (if (waits) &waiting.with_answer else &waiting.kept).put(self.allocator, k.state.domain, k.state.bytes);
            },
            .history => |h| {
                lock(&self.lines_lock);
                defer unlock(&self.lines_lock);
                try (self.held.getPtr(h.tab) orelse return error.Malformed).take(self.allocator, &h.change);
            },
            .window => |w| {
                lock(&self.lines_lock);
                defer unlock(&self.lines_lock);
                (self.held.getPtr(w.tab) orelse return error.Malformed).window = w.bounds;
            },
            .navigated => |e| {
                const url = try self.allocator.dupe(u8, e.url);
                const held: []*outbound.SessionLink = if (e.page != null) self.committing.toOwnedSlice(self.allocator) catch self.goOn() else &.{};
                self.post(.{ .navigated = .{ .navigable = e.navigable, .url = url, .cross_document = e.cross_document, .document = e.document, .page = e.page, .held = self.holdForTarget(e.navigable, held) } });
            },
            .commits => |c| if (c.holds) try self.holdForWorkers(c.line) else {
                _ = self.goOn();
            },
            .title_changed => |e| self.post(.{ .title_changed = .{ .tab = e.tab, .title = try self.allocator.dupe(u8, e.title) } }),
            .run_if_waiting => |e| self.post(.{ .run_if_waiting = .{ .tab = e.tab, .session_id = e.session_id } }),
            .dialog_opening => |tab| self.post(.{ .dialog_opening = .{ .tab = tab, .answer = .{ .context = self, .answer = answeredByTab } } }),
            .dialog_closed => |tab| self.post(.{ .dialog_closed = .{ .tab = tab } }),
            .tab_closes => |tab| self.post(.{ .tab_closes = .{ .tab = tab } }),
            .hears_network => |h| {
                lock(&self.lines_lock);
                defer unlock(&self.lines_lock);
                if (self.lines.getPtr(h.line)) |waiting| waiting.hears_network = h.hears;
            },
            .traced => |t| {
                if (t.is_last) _ = self.is_traced_for.cmpxchgStrong(t.thread, 0, .acq_rel, .monotonic);
                self.post(.{ .traced = .{ .thread = t.thread, .bytes = try self.allocator.dupe(u8, t.bytes), .is_last = t.is_last } });
            },
            .log => |l| self.post(.{ .log = .{ .tab = l.tab, .text = try self.allocator.dupe(u8, l.text) } }),
            .paused => |*its| try self.passPaused(arena_state.allocator(), its),
            .holds_none => |line| {
                {
                    lock(&self.lines_lock);
                    defer unlock(&self.lines_lock);
                    const waiting = self.lines.getPtr(line) orelse return;
                    if (waiting.whose != .holder or waiting.whose.holder != null) return error.Malformed;
                }
                self.dropLine(line);
            },
            .aborted => |a| {
                if (!self.gave(a.job)) return error.Malformed;
                const session = session: {
                    lock(&self.lines_lock);
                    defer unlock(&self.lines_lock);
                    const waiting = self.lines.getPtr(a.line) orelse return;
                    if (waiting.whose != .holder) return error.Malformed;
                    break :session waiting.whose.holder orelse return;
                };
                self.side.worker_door.?.browser_fetch.noteAborted(session, a.job);
            },
            .cookies_of => |asked| try self.answerCookies(arena_state.allocator(), asked),
            .worker_created => |w| try self.workerCreated(w),
            .page_hears => |e| {
                // Of a worker of its own, and a frame of that page's.
                const params = json_rpc.parseValue(arena_state.allocator(), e.params) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else error.Malformed;
                if (halfOf(&params, "requestId") != self.token) return error.Malformed;
                if (e.event == .request_will_be_sent and halfOf(&params, "frameId") != e.page.frame_token) return error.Malformed;
                self.post(.{ .page_hears = .{ .page = e.page, .method = switch (e.event) {
                    .request_will_be_sent => N.requestWillBeSent.method,
                    .loading_failed => N.loadingFailed.method,
                }, .params = try self.allocator.dupe(u8, e.params) } });
            },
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

    /// `line`'s tab shows another page: its link is held, if its session has sessions on workers, until the
    /// devtools thread has heard which one it is (BrowserSide.holdForWorkers).
    fn holdForWorkers(self: *RemoteRenderer, line: Line) ipc.wire.Error!void {
        try self.committing.ensureUnusedCapacity(self.allocator, 1);
        const session = self.sessionOf(line) orelse return;
        const link = session.link;
        if (session.whose != .tab) {
            link.release();
            return error.Malformed;
        }
        // (A page that says it twice is none of ours.)
        if (!link.has_workers.load(.acquire) or std.mem.indexOfScalar(*outbound.SessionLink, self.committing.items, link) != null) return link.release();
        link.hold();
        self.committing.appendAssumeCapacity(link);
    }

    /// BrowserSide.holdForTarget, on this side of the channel: what the page says behind this waits here.
    fn holdForTarget(self: *RemoteRenderer, navigable: u64, held: []*outbound.SessionLink) []*outbound.SessionLink {
        const side = self.side;
        if (!side.is_discovered.load(.acquire)) return held;
        lock(&self.lines_lock);
        defer unlock(&self.lines_lock);
        var on_it: usize = 0;
        for (self.lines.values()) |*its| on_it += @intFromBool(its.isOfPage(navigable));
        if (on_it == 0) return held;
        const all = self.allocator.alloc(*outbound.SessionLink, held.len + on_it) catch return held;
        @memcpy(all[0..held.len], held);
        self.allocator.free(held);
        var at = held.len;
        for (self.lines.values()) |*its| if (its.isOfPage(navigable)) {
            all[at] = its.link.retain();
            its.link.hold();
            at += 1;
        };
        return all;
    }

    /// BrowserSide.holdForOpened, on this side of the channel: what the pages of that process say behind this waits here.
    fn holdForOpened(self: *RemoteRenderer) []*outbound.SessionLink {
        lock(&self.lines_lock);
        defer unlock(&self.lines_lock);
        var links: std.ArrayListUnmanaged(*outbound.SessionLink) = .empty;
        links.ensureTotalCapacityPrecise(self.allocator, self.lines.count()) catch return &.{};
        for (self.lines.values()) |*its| if (its.whose == .tab) {
            its.link.retain().hold();
            links.appendAssumeCapacity(its.link);
        };
        return links.toOwnedSlice(self.allocator) catch {
            for (links.items) |link| {
                link.letGo();
                link.release();
            }
            links.deinit(self.allocator);
            return &.{};
        };
    }

    /// Those links wait for nothing any more. None: what an event has of them then.
    fn goOn(self: *RemoteRenderer) []*outbound.SessionLink {
        for (self.committing.items) |link| {
            link.letGo();
            link.release();
        }
        self.committing.clearRetainingCapacity();
        return &.{};
    }

    /// The history of `tab` as a client lists it, in `arena`: what its page has said, which is never
    /// older than the last answer that a client had from it. Null: nothing yet. The devtools
    /// thread.
    pub fn navigationHistory(self: *RemoteRenderer, tab: TabId, arena: Allocator) ?held_tab.Listed {
        lock(&self.lines_lock);
        defer unlock(&self.lines_lock);
        const held = self.held.getPtr(tab) orelse return null;
        var saved = held.history(arena) orelse return null;
        saved.current_step = held.listed_step;
        return held_tab.listed(arena, &saved) catch null;
    }

    /// Whether the entry `id` of the history of `tab` is of another document than the one that it shows, by what its page has said. The devtools thread.
    pub fn isOfAnotherDocument(self: *RemoteRenderer, tab: TabId, id: u64) bool {
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        lock(&self.lines_lock);
        defer unlock(&self.lines_lock);
        const held = self.held.getPtr(tab) orelse return true;
        const saved = held.history(arena.allocator()) orelse return true;
        return held_tab.isOfAnotherDocument(arena.allocator(), &saved, id) catch true;
    }

    // Workers. The devtools thread has a record of each (WorkerRelay.createRemote), and
    // hears of it by the door of the browser context, as it does of a worker of this process.

    fn workerCreated(self: *RemoteRenderer, w: anytype) ipc.wire.Error!void {
        // Its target has a name of this process's (BrowserFetch.freshToken), and none that is another's.
        const target_id = ids.Token.parse(&w.target_id) orelse return error.Malformed;
        if (target_id.high() != self.token or !self.gave(w.worker)) return error.Malformed;
        // Its context is going.
        const door = self.side.worker_door orelse return;
        {
            lock(&self.lines_lock);
            defer unlock(&self.lines_lock);
            try self.workers.ensureUnusedCapacity(self.allocator, 1);
            if (self.workers.contains(w.worker)) return error.Malformed;
        }
        const relay: *WorkerRelay = try .createRemote(door, self, w.worker, w.kind, w.tab, w.frame, w.elsewhere, w.parent, w.url, target_id, w.service_worker);
        {
            lock(&self.lines_lock);
            defer unlock(&self.lines_lock);
            self.workers.putAssumeCapacity(w.worker, relay);
        }
        self.postOfWorker(relay, .{ .created = relay.retain() });
    }

    /// The devtools thread: a client ends `worker`, a service worker by its process's word.
    pub fn serviceWorkerCloses(self: *RemoteRenderer, worker: u64) void {
        self.relays.service_workers.closes(worker);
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

        /// (The channel's thread, which holds the record.)
        fn iconTold(context: *anyopaque, url: []const u8, again: bool) bool {
            return fetch_observer.iconTold(of(context).side, url, again);
        }

        /// (The same.)
        fn tabs(context: *anyopaque) usize {
            const self = of(context);
            lock(&self.lines_lock);
            defer unlock(&self.lines_lock);
            return @max(self.held.count(), 1);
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
                .headersText = events.headersText(arena, response) catch return,
            });
        }
    };

    /// The first half of the id that `params` has by `name`; null: there is none.
    fn halfOf(params: *const std.json.Value, name: []const u8) ?u64 {
        if (params.* != .object) return null;
        const id = params.object.get(name) orelse return null;
        return if (id == .string) (ids.Token.parse(id.string) orelse return null).high() else null;
    }

    /// The sessions on `tab` that hear of the network hear `method`.
    pub fn tellTab(self: *RemoteRenderer, tab: TabId, method: []const u8, params: []const u8) void {
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        const links = links: {
            lock(&self.lines_lock);
            defer unlock(&self.lines_lock);
            break :links self.hearersOf(arena.allocator(), tab, 0);
        };
        for (links) |link| {
            defer link.release();
            link.send(json_rpc.encodeRawEvent(link.allocator, method, params, link.sessionId()) catch continue);
        }
    }

    /// (Under `lines_lock`.) The links of the sessions that hear of the network, on `tab`, or, with none, on
    /// `worker`: each with a reference, in `arena`.
    fn hearersOf(self: *RemoteRenderer, arena: Allocator, tab: TabId, worker: u64) []const *outbound.SessionLink {
        var links: std.ArrayListUnmanaged(*outbound.SessionLink) = .empty;
        for (self.lines.values()) |waiting| {
            if (!waiting.hears_network) continue;
            if (switch (waiting.whose) {
                .tab => |its| tab == 0 or its != tab,
                .worker => |its| tab != 0 or its != worker,
                .holder, .command => true,
            }) continue;
            links.append(arena, waiting.link) catch break;
            _ = waiting.link.retain();
        }
        return links.items;
    }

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
        var elsewhere: ?PageElsewhere = null;
        const links = links: {
            lock(&self.lines_lock);
            defer unlock(&self.lines_lock);
            // A worker's own script is named by its target.
            if (watched.request == 0) {
                const relay = self.workers.get(watched.worker) orelse return;
                buffer[0..32].* = relay.target_id.?.text;
                params.requestId = buffer[0..32];
                elsewhere = relay.elsewhere;
            }
            break :links if (elsewhere == null) self.hearersOf(arena, watched.tab, watched.worker) else &.{};
        };
        // A shared worker's: its page's, whose process is another.
        if (elsewhere) |page| return self.post(.{ .page_hears = .{ .page = page, .method = E.method, .params = json_rpc.encodeParams(self.allocator, E, params) catch return } });
        for (links) |link| {
            defer link.release();
            link.send(json_rpc.encodeEvent(link.allocator, E, params, link.sessionId()) catch continue);
        }
    }

    /// Network.getCookies for the page and its frames, whose URLs only its process knows:
    /// answered here, where the cookies are.
    fn answerCookies(self: *RemoteRenderer, arena: Allocator, asked: anytype) ipc.wire.Error!void {
        const session = self.sessionOf(asked.line) orelse return;
        const link = session.link;
        const is_page = session.whose == .tab or session.whose == .worker;
        // (As any answer: `pass`.)
        if (!is_page or !link.answered(asked.command)) {
            link.release();
            return if (!is_page) error.Malformed;
        }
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

    /// The session that `line` is, by a reference to its link, and whose word is heard there. Null: it has gone
    /// here, and what its process still says there comes to nobody.
    fn sessionOf(self: *RemoteRenderer, line: Line) ?struct { link: *outbound.SessionLink, whose: Whose } {
        lock(&self.lines_lock);
        defer unlock(&self.lines_lock);
        const waiting = self.lines.get(line) orelse return null;
        return .{ .link = waiting.link.retain(), .whose = waiting.whose };
    }

    /// A request of the page's is held for a client, who hears of the cookies that go with it.
    fn passPaused(self: *RemoteRenderer, arena: Allocator, its: *const @FieldType(messages.ToBrowser, "paused")) ipc.wire.Error!void {
        const value = value: {
            const jar = self.profile.scope.existing(cookiestore.CookieJar) orelse break :value null;
            break :value fetch.algorithms.cookies.headerOf(arena, jar, &its.cookies, its.url) catch null;
        };
        const text = if (value) |own| self.told_cookies.tell(self.allocator, arena, its.message, own) catch its.message else its.message;
        return self.pass(its.line, text);
    }

    /// The answer to the session's command `id` has come, and holds: whether it is awaited still. What the command left is kept from here on, in one step with that.
    fn isAnswered(self: *RemoteRenderer, line: Line, id: i64) bool {
        lock(&self.lines_lock);
        defer unlock(&self.lines_lock);
        const waiting = self.lines.getPtr(line) orelse return false;
        if (!waiting.link.answered(id)) return false;
        waiting.kept.take(self.allocator, &waiting.with_answer);
        return true;
    }

    /// One message of a session goes to its client: an answer that is awaited from this process, or an event of what the
    /// session has there. A page speaks for itself alone.
    fn pass(self: *RemoteRenderer, line: Line, text: []const u8) ipc.wire.Error!void {
        const session = self.sessionOf(line) orelse return;
        const link = session.link;
        defer link.release();
        const said = try said_by_a_page.read(self.allocator, text, link.sessionId()) orelse return error.Malformed;
        switch (session.whose) {
            .tab, .worker => switch (said) {
                // Nobody waits for it, or no more: Chrome's browser drops such a one too
                // (content/browser/devtools/devtools_session.cc, DispatchProtocolResponse).
                .answer => |id| {
                    if (try self.finishWebDriver(line, link, id, text)) return;
                    if (!self.isAnswered(line, id)) return;
                },
                // Other targets, contexts and downloads are the browser's to tell of.
                .event => |name| if (std.mem.startsWith(u8, name, "Target.") or std.mem.startsWith(u8, name, "Browser.")) return error.Malformed,
                .failure => {},
            },
            .holder => switch (said) {
                .answer => |id| if (!link.answered(id)) return,
                .event => |name| {
                    if (!std.mem.startsWith(u8, name, "Fetch.")) return error.Malformed;
                    const own = try link.allocator.dupe(u8, text);
                    // One step with `holdFor`'s: the client hears of a request that is held before the answer to its Fetch.disable, or
                    // not at all (GitHub #398).
                    lock(&self.lines_lock);
                    defer unlock(&self.lines_lock);
                    const holds = if (self.lines.getPtr(line)) |now| now.whose == .holder and now.whose.holder != null else false;
                    return if (holds) link.send(own) else link.allocator.free(own);
                },
                .failure => return error.Malformed,
            },
            .command => |id| {
                if (said != .answer or said.answer != id) return error.Malformed;
                (self.takeLine(line) orelse return).link.release();
            },
        }
        link.send(try link.allocator.dupe(u8, text));
    }
};
