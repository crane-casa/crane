//! Cache Storage for a page's process (GitHub #691): it has none, and asks the browser's process,
//! which has the caches of the page's browser context (`Storage.away`). What crosses is one
//! operation of a member, whole (calls.zig), and what came of it: the lists, their
//! transactions and their order are where the store is.
//!
//! A Cache object holds its cache, deleted or not ("should remain functional"). The page's process
//! counts its own objects, and the browser's one hold for each open() that it answered: the page's
//! gives them back together with its last object. What a process held when it ends is let
//! go then, whatever ended it (`CacheRelay.destroy`).
//!
//! Chrome's renderers ask the storage service so (third_party/blink/public/mojom/cache_storage/
//! cache_storage.mojom: a remote for each cache, whose end lets it go), Firefox's children the
//! parent (dom/cache/PCache.ipdl, PCacheStorage.ipdl; Manager::AddRefCacheId), WebKit's
//! the networking process (Source/WebKit/NetworkProcess/storage/NetworkStorageManager.messages.in,
//! CacheStorageOpenCache to CacheStorageDereference).

const std = @import("std");
const Allocator = std.mem.Allocator;
const ipc = @import("ipc");
const platform = @import("platform");
const storage_mod = @import("storage");
const calls = @import("calls.zig");
const site_usage = @import("../site_usage.zig");
const store = @import("store.zig");
const Job = storage_mod.sequence.Job;
const Storage = store.Storage;
const BrowserScope = @import("runtime").BrowserScope;

const log = std.log.scoped(.service_worker);

const Question = struct {
    /// The caller's storage key, serialized. Of what a Cache object asks (`Work.cacheOf`) nobody
    /// looks at it.
    key: []const u8,
    work: calls.Work,
};

/// Its last Cache object of `cache` has gone, of which it has had `opens`.
const LetGo = struct { cache: u64, opens: u32 };

const Asker = ipc.asking.Asker(.cache_storage, Question, LetGo, calls.Outcome, void);
const Answerer = ipc.asking.Answerer(.cache_storage, Question, LetGo, calls.Outcome, void);

/// The page's end. Any thread but the channel's own.
pub const CacheChannel = struct {
    asker: *Asker,

    pub const Waiting = Asker.Waiting;
    pub const Answered = Asker.Answered;

    /// Before `channel` runs.
    pub fn create(allocator: Allocator, channel: *ipc.Channel) Allocator.Error!*CacheChannel {
        const self = try allocator.create(CacheChannel);
        errdefer allocator.destroy(self);
        self.* = .{ .asker = try .create(allocator, channel, null) };
        return self;
    }

    /// The channel runs no more, and nobody has the caches.
    pub fn destroy(self: *CacheChannel) void {
        const allocator = self.asker.allocator;
        self.asker.destroy();
        allocator.destroy(self);
    }

    /// `caches` is asked for here from now on. Before any realm has it.
    pub fn serve(self: *CacheChannel, caches: *Storage) void {
        caches.away = self;
    }

    /// Ask for `work` (BORROWED); `waiting` hears the outcome on the channel's thread.
    pub fn ask(self: *CacheChannel, waiting: *Waiting, key: []const u8, work: *const calls.Work) store.Error!void {
        self.asker.ask(waiting, .{ .key = key, .work = work.* }) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.TooLong => error.QuotaExceeded,
        };
    }

    /// The outcome of `work`, waited for.
    pub fn askAndWait(self: *CacheChannel, key: []const u8, work: *const calls.Work) store.Error!Answered {
        const answer = self.asker.askAndWait(.{ .key = key, .work = work.* }) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.TooLong => error.QuotaExceeded,
        };
        return answer orelse error.StoreFailed;
    }

    /// `Storage.release`'s last word of a cache.
    pub fn letGo(self: *CacheChannel, cache: u64, opens: u32) void {
        self.asker.note(.{ .cache = cache, .opens = opens });
    }
};

/// The browser's end, one for each page's process: it runs what is asked where the operations of
/// one process run, on the storage sequence of the browser context or, for one that keeps
/// nothing, on the thread that reads the process's channel. That is nobody's but this page's.
pub const CacheRelay = struct {
    allocator: Allocator,
    /// The page's process has gone, but for what is still under way.
    refs: std.atomic.Value(u32) = .init(1),
    /// BORROWED, all three: the browser context's, which outlives its pages.
    scope: *BrowserScope,
    caches: *Storage,
    browser: *platform.BrowserPlatform,
    answerer: *Answerer,
    mutex: std.Io.Mutex = .init,
    /// Under `mutex`: the caches that the process has, and how often it opened each.
    opened: std.AutoArrayHashMapUnmanaged(u64, u32) = .empty,
    is_over: bool = false,

    /// Before `channel` runs.
    pub fn create(allocator: Allocator, scope: *BrowserScope, caches: *Storage, browser: *platform.BrowserPlatform, channel: *ipc.Channel) Allocator.Error!*CacheRelay {
        const self = try allocator.create(CacheRelay);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .scope = scope, .caches = caches, .browser = browser, .answerer = undefined };
        self.answerer = try .create(allocator, channel, .{ .context = self, .asked = asked, .noted = noted });
        return self;
    }

    /// Once the channel runs no more: what the process had is let go, at once or behind what it asked.
    pub fn destroy(self: *CacheRelay) void {
        // (`release` may be the last.)
        const allocator = self.allocator;
        var left: @FieldType(CacheRelay, "opened") = .empty;
        defer left.deinit(allocator);
        {
            self.lock();
            defer self.unlock();
            self.is_over = true;
            std.mem.swap(@TypeOf(left), &left, &self.opened);
        }
        for (left.keys(), left.values()) |cache, opens| self.caches.releaseMany(cache, opens);
        self.release();
    }

    fn release(self: *CacheRelay) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        self.answerer.release();
        self.opened.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    fn lock(self: *CacheRelay) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
    }

    fn unlock(self: *CacheRelay) void {
        std.Io.Threaded.mutexUnlock(&self.mutex);
    }

    /// An operation on its way.
    const Asked = struct {
        job: Job = .{ .run = run, .drop = drop },
        /// A reference.
        relay: *CacheRelay,
        id: ipc.asking.Id,
        question: Answerer.Asked,
        /// site_usage.localOf's, for `usage`: asked before the sequence has it.
        local: ?u64,

        fn run(job: *Job) void {
            const self: *Asked = @fieldParentPtr("job", job);
            const relay = self.relay;
            const allocator = relay.allocator;
            const its = &self.question.value;
            var outcome = calls.perform(relay.scope, relay.caches, relay.browser, allocator, its.key, &its.work, self.local) catch |err| calls.Outcome{ .failure = err };
            if (outcome == .cache) relay.noteOpened(outcome.cache) catch |err| {
                relay.caches.release(outcome.cache);
                outcome = .{ .failure = err };
            };
            relay.answerer.answer(self.id, outcome);
            outcome.deinit(allocator);
            self.end();
        }

        /// The sequence had stopped.
        fn drop(job: *Job) void {
            const self: *Asked = @fieldParentPtr("job", job);
            self.relay.answerer.answer(self.id, .{ .failure = error.StoreFailed });
            self.end();
        }

        fn end(self: *Asked) void {
            const relay = self.relay;
            self.question.deinit();
            relay.allocator.destroy(self);
            relay.release();
        }
    };

    /// open() has given the process a hold on `cache`. error.StoreFailed: it is gone.
    fn noteOpened(self: *CacheRelay, cache: u64) store.Error!void {
        self.lock();
        defer self.unlock();
        if (self.is_over) return error.StoreFailed;
        const entry = try self.opened.getOrPut(self.allocator, cache);
        if (!entry.found_existing) entry.value_ptr.* = 0;
        entry.value_ptr.* += 1;
    }

    fn has(self: *CacheRelay, cache: u64) bool {
        self.lock();
        defer self.unlock();
        return self.opened.contains(cache);
    }

    fn asked(context: *anyopaque, id: ipc.asking.Id, question: Answerer.Asked) ipc.wire.Error!void {
        const self: *CacheRelay = @ptrCast(@alignCast(context));
        var its = question;
        errdefer its.deinit();
        // What a Cache object asks names its cache, and one that it has not been given it does not
        // know of; the rest names a key.
        if (its.value.work.cacheOf()) |cache| {
            if (!self.has(cache)) return refused("a cache that it has not");
        } else if (!isKey(its.value.key)) return refused("what lies under a key that is none");
        const call = try self.allocator.create(Asked);
        _ = self.refs.fetchAdd(1, .monotonic);
        call.* = .{ .relay = self, .id = id, .question = its, .local = if (its.value.work == .usage) site_usage.localOf(self.scope, its.value.key, false) else 0 };
        if (self.caches.sequence) |sequence| sequence.post(&call.job) else Asked.run(&call.job);
    }

    /// Whether `key` is one that api.zig's `Scope` makes: a storage key, or an origin alone. What is
    /// behind a key in the store begins with a zero, which is in none. (Whose keys a
    /// process may name is known once each has one site: GitHub #691.)
    fn isKey(key: []const u8) bool {
        if (std.mem.indexOfScalar(u8, key, 0) != null) return false;
        if (storage_mod.StorageKey.parse(key)) |parsed| return !parsed.isOpaque();
        return key.len != 0 and std.mem.indexOfScalar(u8, key, ' ') == null;
    }

    fn refused(what: []const u8) error{Malformed} {
        log.warn("a page's process asks for {s}", .{what});
        return error.Malformed;
    }

    fn noted(context: *anyopaque, note: Answerer.Noted) ipc.wire.Error!void {
        const self: *CacheRelay = @ptrCast(@alignCast(context));
        var its = note;
        defer its.deinit();
        const said = its.value;
        {
            self.lock();
            defer self.unlock();
            const opens = self.opened.getPtr(said.cache) orelse return refused("a cache let go that it has not");
            if (said.opens == 0 or said.opens > opens.*) return refused("a cache let go more often than opened");
            opens.* -= said.opens;
            if (opens.* == 0) _ = self.opened.swapRemove(said.cache);
        }
        self.caches.releaseMany(said.cache, said.opens);
    }
};
