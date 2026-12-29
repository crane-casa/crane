//! What a page shares with others, asked for over a channel (`--process-per-tab`, GitHub #691).
//!
//! Where each of crane's pages has a process of its own, the browser context's network, cookies
//! and stores are in the browser's, and a page asks for them (src/browser/shared_state.zig). Here
//! the page is the runner's, and the browser's end stands beside it: the Profile, and
//! the thread that answers from it. All that crosses between two processes crosses here, with
//! both ends in one: what a file finds is the channel's or an end's, and no process start's.

const std = @import("std");
const Allocator = std.mem.Allocator;
const browser = @import("browser");
const ipc = @import("ipc");
const platform = @import("platform");
const Away = browser.shared_state.Away;
const Relays = browser.shared_state.Relays;
const WorkerProcesses = browser.shared_state.WorkerProcesses;
const SharedWorkerManager = @import("html_full").worker_host.SharedWorkerManager;

/// Whether this runner is built with a second process for its pages, and the type of what only such a one has.
pub const supported = platform.capabilities.page_processes != .unsupported;
pub const Only = ipc.Only;

pub const BrowserSideEnd = struct {
    allocator: Allocator,
    /// What BrowserConfig.away is given.
    away: Away,
    relays: Relays,
    page: *ipc.Channel,
    other: *ipc.Channel,
    /// Null: joined.
    threads: ?[2]std.Thread,

    /// `config` for the Browser at the other end, as the one of a page's process has it
    /// (devtools/renderer_messages.zig Settings.config).
    pub fn configOf(self: *const BrowserSideEnd, config: browser.BrowserConfig) browser.BrowserConfig {
        var its = config;
        its.profile = null;
        its.own_profile = false;
        its.ca_bundle_path = null;
        its.proxy = .direct;
        its.away = self.away;
        return its;
    }

    /// From `profile`, which outlives this, configured as `config` says.
    pub fn start(allocator: Allocator, profile: *browser.Profile, config: browser.BrowserConfig) !*BrowserSideEnd {
        try profile.configureForProcesses(config);
        const self = try allocator.create(BrowserSideEnd);
        errdefer allocator.destroy(self);
        const ends = try platform.newPageChannelPair();
        const other: *ipc.Channel = ipc.Channel.create(allocator, ends[0], .browser) catch |err| {
            for (ends) |end| platform.pageChannelClose(end);
            return err;
        };
        errdefer other.release();
        const page: *ipc.Channel = ipc.Channel.create(allocator, ends[1], .page) catch |err| {
            platform.pageChannelClose(ends[1]);
            return err;
        };
        errdefer page.release();
        const relays: Relays = try .create(allocator, profile, other);
        errdefer relays.destroy();
        const away: Away = try .create(allocator, page);
        errdefer away.destroy();
        const answers: std.Thread = try .spawn(.{}, ipc.Channel.run, .{other});
        errdefer {
            other.close();
            answers.join();
        }
        self.* = .{ .allocator = allocator, .away = away, .relays = relays, .page = page, .other = other, .threads = .{ answers, try .spawn(.{}, ipc.Channel.run, .{page}) } };
        return self;
    }

    /// The Browser that asks can end: nothing is heard for it any more, and what it asks from here on has no answer. A page's process ends
    /// so too: its channel is over before anything of its Browser is (devtools/renderer_process.zig `live`), for what hears there uses what
    /// that Browser has.
    pub fn close(self: *BrowserSideEnd) void {
        self.page.close();
        for (self.threads orelse return) |thread| thread.join();
        self.threads = null;
    }

    /// Once the Browser that asks has ended, which is behind `close`; or where there was none.
    pub fn stop(self: *BrowserSideEnd) void {
        self.close();
        self.away.destroy();
        self.relays.destroy();
        self.page.release();
        self.other.release();
        self.allocator.destroy(self);
    }
};

/// Where the shared workers of the page's sites are, which in crane is a process for each site
/// (src/html/worker_processes.zig): here a Browser with no page for each, on a thread of its own at the
/// end of a channel of its own.
pub const WorkerHomes = struct {
    allocator: Allocator,
    profile: *browser.Profile,
    /// What the page's Browser is made with. Its one text, the certificate authority's path, is
    /// OWNED.
    config: browser.BrowserConfig,
    mutex: std.Io.Mutex = .init,
    homes: std.ArrayListUnmanaged(*Home) = .empty,

    const Home = struct {
        homes: *WorkerHomes,
        processes: *WorkerProcesses,
        number: u64,
        thread: std.Thread = undefined,
        /// 1: nothing runs in it any more.
        ends: std.atomic.Value(u32) = .init(0),
        /// Its Browser's, while that is there. Under the list's lock.
        host: ?*browser.BrowserHost = null,

        fn run(self: *Home) void {
            self.live() catch |err| {
                std.log.scoped(.wpt_runner).warn("no home for a site's shared workers: {t}", .{err});
                self.processes.failed(self.number);
            };
        }

        fn live(self: *Home) !void {
            const its = self.homes;
            const side: *BrowserSideEnd = try .start(its.allocator, its.profile, its.config);
            defer side.stop();
            var config = side.configOf(its.config);
            config.first_page = false;
            const host = try browser.BrowserHost.start(its.allocator, config);
            defer host.stop();
            defer side.close();
            self.isAt(host);
            defer self.isAt(null);
            // False: whoever asked has gone.
            if (!self.processes.began(self.number, side.relays.shared_workers)) return;
            while (self.ends.load(.acquire) == 0) futexIo().futexWaitTimeout(u32, &self.ends.raw, 0, .none) catch {};
        }

        fn isAt(self: *Home, host: ?*browser.BrowserHost) void {
            std.Io.Threaded.mutexLockUncancelable(&self.homes.mutex);
            defer std.Io.Threaded.mutexUnlock(&self.homes.mutex);
            self.host = host;
        }

        fn end(self: *Home) void {
            self.ends.store(1, .release);
            futexIo().futexWake(u32, &self.ends.raw, 1);
        }
    };

    fn futexIo() std.Io {
        return std.Io.Threaded.global_single_threaded.io();
    }

    /// From here on `profile`'s shared workers have homes. `allocator` is thread-safe.
    pub fn start(allocator: Allocator, profile: *browser.Profile, config: browser.BrowserConfig) !*WorkerHomes {
        const processes = try profile.scope.of(WorkerProcesses);
        const self = try allocator.create(WorkerHomes);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .profile = profile, .config = config };
        self.config.ca_bundle_path = if (config.ca_bundle_path) |path| try allocator.dupe(u8, path) else null;
        processes.setMaker(.{ .context = self, .start = startHome, .end = endHome });
        return self;
    }

    /// Once no page asks any more. Every home has ended when this returns.
    pub fn stop(self: *WorkerHomes) void {
        self.profile.scope.existing(WorkerProcesses).?.setMaker(null);
        for (self.homes.items) |home| home.end();
        for (self.homes.items) |home| {
            home.thread.join();
            self.allocator.destroy(home);
        }
        self.homes.deinit(self.allocator);
        if (self.config.ca_bundle_path) |path| self.allocator.free(path);
        self.allocator.destroy(self);
    }

    /// The shared workers in their extended lifetime are closed, each on its Browser's thread, once that comes to it
    /// (WptBrowser.settleForHandleGate). One whose page has gone a moment ago may not have heard so yet: to be asked again.
    pub fn closeOrphansNow(self: *WorkerHomes) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        for (self.homes.items) |home| if (home.host) |host| {
            _ = host.post(null, closeOrphans, nothing);
        };
    }

    fn closeOrphans(_: ?*anyopaque, b: *browser.Browser) void {
        if (b.scope.existing(SharedWorkerManager)) |shared| _ = shared.closeOrphansNow();
    }

    fn nothing(_: ?*anyopaque) void {}

    fn startHome(context: *anyopaque, processes: *WorkerProcesses, number: u64) void {
        const self: *WorkerHomes = @ptrCast(@alignCast(context));
        // (A home that nobody makes has whoever waits for it wait on: a file's time limit says so.)
        self.make(processes, number) catch |err| std.log.scoped(.wpt_runner).warn("no thread for a site's shared workers: {t}", .{err});
    }

    fn make(self: *WorkerHomes, processes: *WorkerProcesses, number: u64) !void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        try self.homes.ensureUnusedCapacity(self.allocator, 1);
        const home = try self.allocator.create(Home);
        errdefer self.allocator.destroy(home);
        home.* = .{ .homes = self, .processes = processes, .number = number };
        home.thread = try .spawn(.{}, Home.run, .{home});
        self.homes.appendAssumeCapacity(home);
    }

    fn endHome(context: *anyopaque, _: *WorkerProcesses, number: u64) void {
        const self: *WorkerHomes = @ptrCast(@alignCast(context));
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        for (self.homes.items) |home| if (home.number == number) return home.end();
    }
};
