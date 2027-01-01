//! A Profile: the web state every tab of a browser context shares, kept
//! apart from any one Browser (lane conc1 B1b, GH #208;
//! tmp/plans/conc1-design.md 4.2) - Chrome's BrowserContext, in the browser
//! process beside its renderer processes (content/browser/
//! browser_context.h; a RenderProcessHost serves one BrowserContext). Here
//! a renderer is a Browser - its thread, isolate, heap and event loop - and
//! several Browsers made with one Profile (BrowserConfig.profile) read and
//! write one copy of what the Profile owns: the supplement types that
//! declare `pub const scope_owner = .profile` (runtime.BrowserScope.
//! ScopeOwner), which every attached Browser's scope reaches through the
//! Profile's scope (`BrowserScope.of`). B1b's one such type is the cookie
//! jar; the rest of the shared state moves in later batches, each with its
//! cross-Browser path (the design's B2, B3).
//!
//! Its memory is a heap of its own - its general allocator, the objects and
//! bytes partitions of allocator hardening, as a Browser's - shared by
//! every thread of every attached Browser through the heap's locked path:
//! it outlives each Browser, so nothing it keeps may be a Browser's.
//!
//! In memory, or with a profile directory (`Options.profile_dir`; lane
//! conc1 B5c-1, [ruling conc1-35]): the directory's lock, its stores, their
//! writer (the storage sequence) and the commit timers (the Profile's
//! thread, profile_thread.zig) are the Profile's, made here before any
//! Browser and ended at its last release - as Chrome's browser process
//! keeps a BrowserContext's stores, never one of its renderers. A Browser of
//! the Profile writes nothing of them at its end; the last release writes
//! everything still pending. CDP's Target.createBrowserContext contexts are
//! in memory (off the record), as Chrome's are.
//!
//! Counted: its maker's reference, and one per Browser made with it, let
//! go at that Browser's end (after its scope ended). The last ends it.

const std = @import("std");
const invariant = @import("invariant");
const runtime = @import("runtime");
const platform = @import("platform");
const html = @import("html");
const storage = @import("storage");
const dom = @import("dom");
const fetch = @import("fetch");
const cookiestore = @import("cookiestore");
const service_worker = @import("service_worker");
const clear_site_data = @import("clear_site_data.zig");
const profile_thread = @import("profile_thread.zig");
const log = std.log.scoped(.profile);

pub const Profile = struct {
    /// The host's allocator, thread-safe: this record and its scope's.
    allocator: std.mem.Allocator,
    /// What the Profile owns, as a Browser's scope owns its supplements;
    /// its `allocator` is the Profile's heap's general allocator.
    scope: *runtime.BrowserScope,
    refs: std.atomic.Value(u32) = .init(1),
    /// Its profile directory (`Options.profile_dir`), OWNED by `allocator`;
    /// null: in memory.
    profile_dir: ?[]u8 = null,
    /// `Options.send_wait_ms`.
    send_wait_ms: u32,

    pub const Options = struct {
        /// Where the Profile's stores live (BrowserOptions.profile_dir: the
        /// platform locks it, error.ProfileInUse when another holds it;
        /// error.ProfileTooNew when a newer Crane used it, in a form that this
        /// one does not know: nothing in it was changed).
        /// Null: in memory. Copied.
        profile_dir: ?[]const u8 = null,
        /// Whether the realms the Profile hosts - its shared and service
        /// workers, which serve every Browser of it - expose the testing
        /// APIs (BrowserConfig.enable_test_utils, GitHub #601). Its Browsers
        /// ask for the same, or Browser.init refuses them
        /// (error.ProfileTestUtilsDiffers), as with `profile_dir`.
        enable_test_utils: bool = false,
        /// Its Browsers' too (BrowserConfig.third_party_storage_partitioning).
        third_party_storage_partitioning: bool = true,
        /// BrowserConfig.third_party_cookies.
        third_party_cookies: cookiestore.CookieAccess = .allow,
        /// Whether it hears from the system that memory runs short
        /// (platform.BrowserOptions.watches_memory). A test that says so itself wants no other word.
        watches_memory: bool = true,
        /// How long its end waits at most for what goes on without the page's process that asked for it (BrowserConfig.send_wait_ms).
        send_wait_ms: u32 = 1000,
        /// What the files of sites take in memory at most, for all Profiles and Browsers that are given the same one
        /// (BrowserConfig.file_memory). BORROWED, until its end. Null: this Profile has a quarter of the memory for itself, so a host
        /// with many has to give them one.
        file_memory: ?*storage.files.Bound = null,
    };

    /// The version of the Crane that used the profile directory last, as it says
    /// itself (profile_stores.form_file). Null: it says none, as one of 0.1.0's or
    /// a new one. For whoever was refused it with error.ProfileTooNew. OWNED.
    pub fn lastUsedBy(allocator: std.mem.Allocator, profile_dir: []const u8) !?[]u8 {
        const stores = @import("profile_stores.zig");
        const path = try std.fs.path.join(allocator, &.{ profile_dir, stores.form_file });
        defer allocator.free(path);
        const text = platform.readFile(allocator, .from(path), stores.form_file_limit) catch |err| return if (err == error.NotFound) null else err;
        defer allocator.free(text);
        var lines = std.mem.splitScalar(u8, text, '\n');
        _ = lines.first();
        const version = lines.next() orelse return null;
        return if (version.len == 0) null else try allocator.dupe(u8, version);
    }

    /// A Profile held by its maker: `release` it when done; each Browser
    /// made with it holds it too, until that Browser's end.
    pub fn create(allocator: std.mem.Allocator, options: Options) !*Profile {
        const self = try allocator.create(Profile);
        errdefer allocator.destroy(self);
        const profile_dir: ?[]u8 = if (options.profile_dir) |dir| try allocator.dupe(u8, dir) else null;
        errdefer if (profile_dir) |dir| allocator.free(dir);
        const scope = try allocator.create(runtime.BrowserScope);
        errdefer allocator.destroy(scope);
        scope.* = runtime.BrowserScope.init(allocator);
        errdefer scope.deinit();
        // The testing APIs of the realms it hosts (GitHub #601): set before
        // any, and its Browsers ask for the same (Browser.init).
        scope.test_utils = options.enable_test_utils;
        scope.divides_storage = options.third_party_storage_partitioning;
        // Its own heap, with no Browser's platform state (its seed the
        // OS's, a test's in a test build), and its general allocator when
        // the platform selects Crane's pools and the reservation has them -
        // as Browser.init gives a Browser's; else the host's allocator.
        // A general heap (GH #413, #413-4): a Profile's state goes through
        // the general allocator, its workers' realms come later
        // (heap.Engine.hostRealms), and it makes no node - the buckets it
        // does not use are neither committed nor written.
        scope.general_heap = true;
        try scope.reserveHeap(platform, null);
        if (scope.heap) |reserved| if (platform.general_memory == .crane_pools and reserved.general_pools) {
            scope.useGeneralAllocator(runtime.heap.general.allocatorOf(try scope.heapEngine()));
        };
        // The store platform (lane conc1 B3): the platform state whose
        // stores keep the Profile's IndexedDB databases and Cache Storage
        // entries - in its profile directory when it has one (B5c-1; the
        // platform locks it), else in memory - so every Browser of it reads
        // and writes the same data. Each Browser keeps its own platform
        // state for its clock, its seed and its platform events. What it
        // hears of the system's memory is for the Profile's thread, which
        // is the scope's earlier supplement for that: it ends later.
        const thread = try scope.of(profile_thread.ProfileThread);
        const store_platform = html.platform_state.createWith(scope, &.{ .profile_dir = if (profile_dir) |dir| platform.Str.from(dir) else null, .watches_memory = options.watches_memory }, .{ .context = thread, .post = hearEvent }) catch |err| return switch (err) {
            // Another live Profile (or Browser) holds the profile directory.
            error.Busy => error.ProfileInUse,
            else => err,
        };
        if (profile_dir) |dir| try @import("profile_stores.zig").claim(allocator, dir);
        try @import("profile_stores.zig").attachPlatform(scope, store_platform);
        // Its local storage, shared: every Browser of it reads and writes
        // the same maps, each under the storage's lock, and hears the
        // others' changes (storage.UserAgentStorage `shared`).
        (try scope.of(storage.UserAgentStorage)).shared = true;
        if (options.file_memory) |bound| (try scope.of(storage.FileStore)).bound = bound;
        // Its thread (B5c-1): the profile directory's commit timers and the
        // answer to memory pressure, apart from any Browser. Its HTTP cache
        // gives memory back there (`releaseMemory`), and the Profile heap's
        // pressure hook reports there.
        thread.on_pressure = .{ .context = scope, .call = releaseMemory };
        // And what is freed in the heap goes back from there.
        if (scope.general) thread.heap = scope.existingHeapEngine();
        try thread.start(allocator);
        if (scope.existingHeapEngine()) |heap| heap.pressure_hook = .{ .context = thread, .call = profile_thread.ProfileThread.heapPressure };
        // Its shared workers (lane conc1 B6a-1, [ruling conc1-43]): one
        // manager for every Browser of it, as Chrome's
        // SharedWorkerServiceImpl is its StoragePartition's - a page of each
        // Browser, of one origin, connects to one worker of one URL and
        // name. Each worker lives here: its realm is this scope's (its heap,
        // its WorkerRegistry, which the last release terminates and joins),
        // its end reaches this thread's loop, and its extended lifetime is
        // timed there - so it outlives the Browser whose page made it while
        // another Browser's page owns it.
        const timers = thread.commitTimer();
        (try scope.of(html.worker_host.SharedWorkerManager)).home = .{
            .scope = scope,
            .sink = thread.taskSink().?,
            .timers = .{ .context = timers.context, .arm = timers.arm, .cancel = timers.cancel },
        };
        // Its profile directory's stores, once, before any Browser: the
        // storage sequence starts, localStorage, the cookie jar, IndexedDB
        // and Cache Storage attach (profile_stores.attachWith), their
        // commits armed on the Profile's thread.
        if (profile_dir) |dir| try @import("profile_stores.zig").attachWith(scope, store_platform, thread.commitTimer(), dir);
        // Its service workers (lane conc1 B6a-2, [ruling conc1-51]): one
        // manager for every Browser of it - one registration map, one job
        // queue, one set of running workers - as Chrome's
        // ServiceWorkerContextCore is its StoragePartition's. Its job thread
        // and workers run in this scope (its WorkerRegistry, which the last
        // release terminates and joins; its heap; the DevTools door its
        // context installs here), and it hears the Profile's jar through
        // listeners of the Profile's own, so a cookie any Browser changes
        // reaches the registrations. The jar, then its listeners, then the
        // manager: supplements end in reverse, the manager stops hearing
        // before the listeners go, and they before the jar.
        const jar = try scope.of(cookiestore.CookieJar);
        const listeners = try scope.of(dom.cookie_change_listeners.CookieChangeListeners);
        listeners.hearJar(jar);
        (try scope.of(service_worker.Manager)).adoptScope(scope, listeners);
        // Its blob URL store, shared: a blob URL one Browser's page makes
        // resolves in another's of the same storage key, and its entry keeps
        // the Profile's copy of the blob's data (file.BlobURLStore `shared`;
        // lane conc1 B5a).
        (try scope.of(dom.browser_state.BlobURLStore)).shared = true;
        // Its network (lane conc1 B5b, [rulings conc1-31, conc1-33]): one
        // context for every Browser of it - its connections, its HTTP cache,
        // its configuration (the first Browser's, NetworkContext
        // .configureShared) - its trust store reading the store platform,
        // and a response's Clear-Site-Data clearing for every Browser of it
        // (clear_site_data.ProfileBrowsers, the Browsers' list, made first:
        // supplements end in reverse, the context before the list).
        _ = try scope.of(clear_site_data.ProfileBrowsers);
        // With a profile directory its HTTP cache keeps a disk level there,
        // attached when the first Browser's configuration makes the cache.
        (try scope.of(fetch.network.NetworkContext)).shareIn(store_platform, clear_site_data.clearerForProfile(scope), if (profile_dir != null) .{ .context = self, .attach = attachHttpCache } else null);
        if (options.third_party_cookies != .allow) try (try scope.of(cookiestore.CookieJar)).control(null, null, options.third_party_cookies);
        self.* = .{ .allocator = allocator, .scope = scope, .profile_dir = profile_dir, .send_wait_ms = options.send_wait_ms };
        return self;
    }

    /// The Profile of its own that a Browser of `config` has (BrowserConfig
    /// .own_profile), named there: the caller's, until the Browser holds it too.
    /// Null: `config` names one, or asks for none.
    pub fn ofItsOwn(allocator: std.mem.Allocator, config: *@import("Browser.zig").BrowserConfig) !?*Profile {
        if (!config.own_profile or config.profile != null) return null;
        const profile = try create(allocator, .{ .profile_dir = config.profile_dir, .enable_test_utils = config.enable_test_utils, .third_party_storage_partitioning = config.third_party_storage_partitioning, .third_party_cookies = config.third_party_cookies, .send_wait_ms = config.send_wait_ms });
        config.profile = profile;
        return profile;
    }

    /// What `config` says of what is this process's where the Profile's pages are processes of
    /// their own (GitHub #691): the network's configuration, which the first Browser of a Profile says as it
    /// starts elsewhere, and the folder for downloads.
    pub fn configureForProcesses(self: *Profile, config: @import("Browser.zig").BrowserConfig) !void {
        switch (config.proxy) {
            .system, .direct, .manual, .rules => {},
            .pac, .autodetect => return error.NotSupported,
        }
        const network = try self.scope.of(fetch.network.NetworkContext);
        try network.configureShared(@import("Browser.zig").Browser.networkOptions(config, null));
        network.givesBackBy(.{ .context = self.scope, .release = releaseHeap });
        // And the host's folder for what they download.
        if (config.downloads) |own| try (try self.scope.of(html.downloads.Store)).setOwn(own, null);
    }

    /// What is free in the Profile's heap goes back to the system, as a Browser's loop has it do when it is idle
    /// (event_loop.zig `decommitWhenIdle`): where the pages are elsewhere, what they load passes through here all the same,
    /// and no loop does. On the network's thread (`NetworkContext.givesBackBy`), a millisecond long. False: there is more.
    fn releaseHeap(context: ?*anyopaque) bool {
        const scope: *runtime.BrowserScope = @ptrCast(@alignCast(context.?));
        const heap = scope.existingHeapEngine() orelse return true;
        const began = platform.monotonicNow().ns;
        const now_ms: u32 = @truncate(began / std.time.ns_per_ms);
        heap.setNow(now_ms);
        while (true) {
            const result = heap.decommitSharedAged(now_ms, runtime.heap.decommit_age_ms);
            if (!result.more) return result.next_due_ms == null;
            if (platform.monotonicNow().ns - began >= std.time.ns_per_ms) return false;
        }
    }

    /// Whether `dir` names this Profile's own profile directory: a Browser
    /// made with the Profile may name it, or none (Browser.init).
    pub fn hasDirectory(self: *const Profile, dir: []const u8) bool {
        const own = self.profile_dir orelse return false;
        return std.mem.eql(u8, own, dir);
    }

    /// The Profile's thread under memory pressure: its HTTP cache gives
    /// memory back (HttpCache.releaseMemory, Chrome's
    /// MemBackendImpl::OnReleaseMemory), and at a critical notice its heap
    /// what is free in it, that among it (a Browser's own heap:
    /// platform_events.zig `relieve`).
    fn releaseMemory(context: *anyopaque, level: platform.MemoryPressureLevel) void {
        const scope: *runtime.BrowserScope = @ptrCast(@alignCast(context));
        if (scope.existing(fetch.network.NetworkContext)) |network| if (network.http_cache) |cache| cache.releaseMemory(level);
        if (level == .critical) if (scope.existingHeapEngine()) |heap| heap.relieveSharedPressure();
    }

    /// NetworkContext.configureShared made the HTTP cache: its disk level in
    /// the profile directory, its commits on the Profile's thread.
    fn attachHttpCache(context: *anyopaque, cache: *fetch.network.NetworkContext.HttpCache) void {
        const self: *Profile = @ptrCast(@alignCast(context));
        const scope = self.scope;
        const dir = self.profile_dir orelse return;
        const state = scope.existing(html.platform_state.PlatformState) orelse return;
        const store_platform = state.browser orelse return;
        const thread = scope.existing(profile_thread.ProfileThread) orelse return;
        const sequence = scope.existing(storage.StorageSequence) orelse return;
        @import("profile_stores.zig").attachHttpCache(cache, store_platform, thread.commitTimer(), sequence, dir) catch |err| {
            log.err("the Profile's HTTP cache keeps no disk level ({s})", .{@errorName(err)});
        };
    }

    /// The store platform's sink: a Profile has no event loop, and of the platform's events
    /// only the system's memory is its business. (A Browser that is not a page's process hears
    /// it from its own platform state as well, and tells the thread too.) The platform's thread.
    fn hearEvent(context: ?*anyopaque, event: *const platform.PlatformEvent) callconv(.c) void {
        const thread: *profile_thread.ProfileThread = @ptrCast(@alignCast(context.?));
        if (event.kind == .memory_pressure) thread.systemPressure(event.memory_pressure);
    }

    /// Who hears that the system's memory runs short, on any thread (ProfileThread.hearPressure).
    pub const PressureHearer = profile_thread.ProfileThread.OnPressure;

    pub fn hearPressure(self: *Profile, hearer: PressureHearer) std.mem.Allocator.Error!void {
        return self.ownThread().hearPressure(hearer);
    }

    pub fn unhearPressure(self: *Profile, hearer: PressureHearer) void {
        self.ownThread().unhearPressure(hearer);
    }

    /// Memory.simulatePressureNotification, for a Profile whose pages are other processes.
    pub fn simulatePressure(self: *Profile, level: platform.MemoryPressureLevel) void {
        self.ownThread().simulatePressure(level);
    }

    /// What a channel to a page's process tells this Profile's thread, for as long as the Profile is there (ProfileThread.pageWorked).
    pub fn pageWatch(self: *Profile) @import("ipc").Channel.AfterRead {
        return .{ .context = self.ownThread(), .call = profile_thread.ProfileThread.pageWorked };
    }

    fn ownThread(self: *Profile) *profile_thread.ProfileThread {
        return self.scope.existing(profile_thread.ProfileThread) orelse invariant.fail(@src(), "a Profile is made with its thread");
    }

    /// One more holder: a Browser made with this Profile (Browser.init).
    pub fn retain(self: *Profile) void {
        const before = self.refs.fetchAdd(1, .monotonic);
        invariant.assert(before > 0, @src());
    }

    /// A holder lets go. The last ends the Profile: what it owns ends with
    /// its scope - no Browser reaches it any more.
    pub fn release(self: *Profile) void {
        if (!self.letGo()) return;
        self.writeWhatItKeeps(.all);
        self.scope.deinit();
        self.allocator.destroy(self.scope);
        if (self.profile_dir) |dir| self.allocator.free(dir);
        self.allocator.destroy(self);
    }

    /// `release` of a holder whose process ends right behind it
    /// (Browser.leave): the last one's writes what the Profile keeps, and
    /// nothing of it is freed.
    pub fn leave(self: *Profile) void {
        if (self.letGo()) self.writeWhatItKeeps(.some);
    }

    /// The process ends while the thread of a Browser of this Profile's runs a script that nothing stops
    /// (BrowserHost.leaveBehindIfStuck): that holder never lets go, and what the Profile keeps is written
    /// without it.
    pub fn writeBesideStuckPage(self: *Profile) void {
        self.writeWhatItKeeps(.some);
    }

    /// A holder less: whether it was the last.
    fn letGo(self: *Profile) bool {
        const before = self.refs.fetchSub(1, .acq_rel);
        invariant.assert(before > 0, @src());
        return before == 1;
    }

    /// The Profile's end as far as somebody sees it who opens it again. `workers`: whether all of its
    /// workers have to end first, or those that do (WorkerRegistry.joinThoseThatEnd).
    fn writeWhatItKeeps(self: *Profile, workers: enum { all, some }) void {
        // The workers it hosts end first - terminated, then joined - while
        // its thread still hears their ends (SharedWorkerManager.Home): no
        // Browser is left to own one, and the scope's memory must outlive
        // every worker thread, as a Browser's end joins its own (workers
        // design 2.4).
        if (self.scope.existing(html.WorkerRegistry)) |registry| {
            registry.terminateAll();
            switch (workers) {
                .all => registry.joinAll(),
                .some => registry.joinThoseThatEnd(),
            }
        }
        // What is downloaded without a page is over, and nothing is left of its files.
        if (comptime @import("ipc").built_in) if (self.scope.existing(html.downloads.Store)) |store| store.carrier.end();
        // What pages' processes have left to it goes: a beacon of a page that a client closed with its context (GitHub #691, #1549).
        if (self.scope.existing(fetch.network.NetworkContext)) |network| network.sendKept(self.send_wait_ms);
        // Its thread next: no commit runs from here, and a timer still
        // armed is dropped - the flush below writes what it would have - and
        // so is a worker's end it had not run yet.
        if (self.scope.existing(profile_thread.ProfileThread)) |thread| thread.stop();
        // What its profile directory's stores still have pending is written,
        // and the storage sequence runs it all and stops, before the scope
        // ends the stores and lets the directory go.
        @import("profile_stores.zig").flush(self.scope);
    }
};
