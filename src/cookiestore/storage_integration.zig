//! The cookie jar's persistence in a Browser's profile directory (the
//! user's ruling D6, 2026-11-21: Puppeteer's and Playwright's
//! --user-data-dir fully supported; lane prof1, D6 step 3). Only a Browser
//! given a profile directory has one (`CookieJar.attachProfile`, from
//! src/browser/profile_stores.zig at Browser.init); without one the jar is
//! in memory alone, exactly as before.
//!
//! The jar's cookies are the truth; the store "cookies" (docs/platform-
//! protocol.md 6.6: kit/sqlite under the profile) keeps one record per
//! persistent cookie, keyed by the cookie's identity - partition key,
//! domain, host-only flag, path and name (Cookie.hasSameIdentity) - as
//! Chromium's SQLitePersistentCookieStore keeps a row per cookie and
//! Firefox's cookies.sqlite one per (name, host, path, originAttributes).
//! What is written when follows Chromium (reproduced, not copied -
//! net/extras/sqlite/sqlite_persistent_cookie_store.cc, BSD-3-Clause,
//! Copyright 2012 The Chromium Authors; net/cookies/cookie_monster.cc, which has a
//! second head under the MPL-1.1):
//!
//! - Only persistent cookies are written. CookieMonster tells its store
//!   about a cookie only when ShouldUpdatePersistentStore - "cc.IsPersistent()
//!   || persist_session_cookies_", the latter off in a browser - and Firefox
//!   writes no session cookie to cookies.sqlite either. A session cookie
//!   that replaces a persistent one deletes its record (Chrome: the old
//!   cookie's DeleteCookie, then no AddCookie).
//! - Changes are queued and coalesced per cookie (Backend::BatchOperation:
//!   "A delete op makes all the previous ones irrelevant", an access-time
//!   update after another drops the earlier one; here each cookie's last
//!   state - its record, or its deletion - stands for all of them), and
//!   committed in one transaction (DoCommit) one second after the batch's
//!   first operation, and at the Browser's end (the cookie store's Flush;
//!   Browser.deinit's `flush`, while the platform state lives). Chromium
//!   waits 30 seconds (kCommitInterval), or for 512 operations, and can: its
//!   cookies are the network process's, which writes them when the browser
//!   process dies. Crane is one process, and a crash took a login of the
//!   last half minute with it (GitHub #1852). Firefox, whose cookies are the
//!   parent process's, hands each change to its storage thread at once.
//! - Last access times are written only once a cookie's has moved
//!   kDefaultAccessUpdateThresholdSeconds, 60 s, past the one last written
//!   (CookieMonster::InternalUpdateCookieAccessTime: "When a cookie has been
//!   accessed recently, don't bother updating its access time again"). The
//!   jar's in-memory access times are unchanged.
//! - At load, a record whose cookie has expired is deleted and not loaded.
//!   Chromium loads expired cookies and deletes them, store included, at
//!   their first lookup or garbage collection (StoreLoadedCookies: "Even if
//!   a key is expired, insert it so it can be garbage collected, removed,
//!   and sync'd"); the jar would drop them at its first garbage collection,
//!   and no page could see them in between, so the sweep is that deletion
//!   made at once.
//! - A cookie for a whole domain that is a public suffix now is loaded and kept,
//!   and sent to nobody (`Cookie.of_a_suffix`; GitHub #1627).
//! - A failed commit is logged; its operations are dropped (DoCommit
//!   records the error and carries on) and the jar keeps its cookies.
//!
//! THREADS: the jar serves every thread of its Browser under its lock, and
//! records into this under that lock (`mutex` nests inside it). A commit
//! takes the queue on the Browser's window thread - its timer's, its posted
//! task's, its end's - and hands it to the Browser's storage sequence
//! (storage.StorageSequence; lane prof2), which writes it: Chromium's
//! SQLitePersistentCookieStore queues its operations from the network
//! thread and commits them on its background runner (Backend::Commit runs
//! there, never on the thread that changed a cookie). The job owns the
//! records it writes, and touches neither the jar nor this. The cookies are
//! read once, at the Browser's start, before anything was written: no read
//! waits for the sequence.

const std = @import("std");
const sorting = @import("sorting");
const platform = @import("platform");
const storage = @import("storage");
const Job = storage.sequence.Job;
const cookie_mod = @import("cookie.zig");
const Cookie = cookie_mod.Cookie;
const SameSite = cookie_mod.SameSite;
const PartitionKey = cookie_mod.PartitionKey;
const Priority = cookie_mod.Priority;
const SourceScheme = cookie_mod.SourceScheme;
const CookieJar = @import("jar.zig").CookieJar;
const domain_matching = @import("domain_matching.zig");

const log = std.log.scoped(.cookie_persistence);

/// The store the jar keeps its persistent cookies in.
pub const store_name = "cookies";
/// How long a change waits for others to go with it: at most what a crash
/// takes, and one transaction in as much time (docs/deviations.md, "Cookies
/// on disk").
pub const commit_interval_ms: u64 = std.time.ms_per_s;
/// A batch of more entries than this - every cookie of a full jar gone, and
/// another in its place - is written as the jar itself, so that a page which
/// sets and deletes a cookie of a new name in each task makes it no larger.
const batch_limit = 2 * @import("jar.zig").MAX_TOTAL_COOKIES;
/// cookie_monster.cc kDefaultAccessUpdateThresholdSeconds.
pub const access_update_threshold_ms: i64 = 60 * std.time.ms_per_s;

/// The record format's version, its first byte. Version 2 (lane cookie1,
/// [ruling cookie1-1]) adds, after version 1's fields, the cookie's
/// priority, its source scheme and port, and its partition key's ancestor
/// chain bit; a version 1 record still reads, with what Chromium gives a
/// cookie stored before it kept them: priority medium, source scheme unset,
/// port -1 (url::PORT_UNSPECIFIED), and a same-site ancestor chain.
const record_version: u8 = 2;
const record_version_1: u8 = 1;

pub const CookiePersistence = struct {
    allocator: std.mem.Allocator,
    /// BORROWED: the Browser's platform state, which outlives every commit.
    browser: *platform.BrowserPlatform,
    timer: ?storage.profile.CommitTimer,
    /// The jar this persists: a `rewrite_all` commit reads it whole.
    jar: *CookieJar,
    /// Guards `pending`, `num_pending` and `rewrite_all`. Taken inside the
    /// jar's lock, never around it.
    mutex: std.Io.Mutex = .init,
    /// Each changed cookie's last state, by record key: its record (OWNED),
    /// or null for its deletion. OWNED keys.
    pending: std.StringHashMapUnmanaged(?[]u8) = .empty,
    /// Backend::num_pending_: operations queued since the last commit.
    num_pending: usize = 0,
    /// A change that could not be queued for lack of memory, or a jar
    /// cleared whole: the next commit deletes every record and writes every
    /// persistent cookie of the jar.
    rewrite_all: bool = false,
    /// BORROWED: the Browser's storage sequence, which writes every commit
    /// and stops before the jar ends (profile_stores.flush).
    sequence: *storage.StorageSequence,

    /// `allocator` must be thread-safe: a commit's records are freed on the
    /// storage sequence.
    pub fn create(allocator: std.mem.Allocator, browser: *platform.BrowserPlatform, timer: ?storage.profile.CommitTimer, sequence: *storage.StorageSequence, jar: *CookieJar) std.mem.Allocator.Error!*CookiePersistence {
        const self = try allocator.create(CookiePersistence);
        self.* = .{ .allocator = allocator, .browser = browser, .timer = timer, .sequence = sequence, .jar = jar };
        return self;
    }

    /// With the jar, after the Browser's flush and its platform state's
    /// end: what is still queued (nothing, after a flush) is dropped.
    pub fn destroy(self: *CookiePersistence) void {
        self.forgetPending();
        self.pending.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    fn forgetPending(self: *CookiePersistence) void {
        var entries = self.pending.iterator();
        while (entries.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            if (entry.value_ptr.*) |record| self.allocator.free(record);
        }
        self.pending.clearRetainingCapacity();
    }

    fn lock(mutex: *std.Io.Mutex) void {
        std.Io.Threaded.mutexLockUncancelable(mutex);
    }

    fn unlock(mutex: *std.Io.Mutex) void {
        std.Io.Threaded.mutexUnlock(mutex);
    }

    // ------------------------------------------------------------- loading

    /// Read the profile's cookies into the jar, which is empty: the
    /// persistent cookies that have not expired, in creation order. The
    /// records of expired cookies - and any that cannot be read - are
    /// deleted. Before any realm of the Browser exists.
    pub fn load(self: *CookiePersistence) platform.StoreError!void {
        const store = try platform.openStore(self.browser, platform.Str.from(store_name), .{});
        defer platform.closeStore(store);
        var stale: std.ArrayListUnmanaged([]u8) = .empty;
        defer {
            for (stale.items) |key| self.allocator.free(key);
            stale.deinit(self.allocator);
        }
        {
            const transaction = try platform.beginTransaction(store, .read);
            defer platform.abortTransaction(transaction);
            const cursor = try platform.openCursor(transaction, .all, .forward);
            defer platform.closeCursor(cursor);
            while (try platform.cursorNext(cursor, self.allocator)) |record| {
                const key = @constCast(record.key.slice());
                var keep_key = false;
                defer if (!keep_key) self.allocator.free(key);
                defer self.allocator.free(record.value.slice());
                var cookie = decode(self.jar.allocator, record.value.slice()) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    error.Corrupt => {
                        log.warn("a cookie record of the profile could not be read; it is deleted", .{});
                        try stale.append(self.allocator, key);
                        keep_key = true;
                        continue;
                    },
                };
                if (cookie.isExpired() or cookie.isSession()) {
                    cookie.deinit();
                    try stale.append(self.allocator, key);
                    keep_key = true;
                    continue;
                }
                cookie.persisted_access_time = cookie.last_access_time;
                if (!cookie.host_only) if (cookie.domain) |domain| {
                    cookie.of_a_suffix = domain_matching.isPublicSuffix(self.allocator, domain) catch |err| {
                        cookie.deinit();
                        return err;
                    };
                };
                self.jar.cookies.append(self.jar.allocator, cookie) catch |err| {
                    cookie.deinit();
                    return err;
                };
            }
        }
        // The jar's order is its insertion order; a restored jar's is its
        // cookies' creation order (a stable sort keeps a tie's record order).
        sorting.stable(Cookie, self.jar.cookies.items, {}, struct {
            fn lessThan(_: void, a: Cookie, b: Cookie) bool {
                return a.creation_time < b.creation_time;
            }
        }.lessThan);
        if (stale.items.len == 0) return;
        // Their deletion is a write: the storage sequence's.
        const job = try self.allocator.create(CommitJob);
        job.* = .{ .allocator = self.allocator, .browser = self.browser };
        job.stale = stale.toOwnedSlice(self.allocator) catch |err| {
            job.destroy();
            return err;
        };
        self.sequence.post(&job.job);
    }

    // ----------------------------------------------------------- recording

    /// The jar stored `cookie` (inserted, or replacing one of its identity):
    /// its record, if it is persistent; its deletion otherwise. Under the
    /// jar's lock.
    pub fn recordStored(self: *CookiePersistence, cookie: *Cookie) void {
        if (cookie.isSession()) return self.recordRemoved(cookie);
        cookie.persisted_access_time = cookie.last_access_time;
        self.queue(cookie, true);
    }

    /// The jar removed `cookie`. Under the jar's lock.
    pub fn recordRemoved(self: *CookiePersistence, cookie: *const Cookie) void {
        self.queue(cookie, false);
    }

    /// The jar was cleared. Under the jar's lock.
    pub fn recordCleared(self: *CookiePersistence) void {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        self.forgetPending();
        self.rewrite_all = true;
        self.noteOperation();
    }

    /// `cookie` was retrieved and its access time moved: written once it
    /// is a threshold past the last one written. Under the jar's lock.
    pub fn recordAccess(self: *CookiePersistence, cookie: *Cookie) void {
        if (cookie.isSession()) return;
        if (cookie.last_access_time - cookie.persisted_access_time < access_update_threshold_ms) return;
        cookie.persisted_access_time = cookie.last_access_time;
        self.queue(cookie, true);
    }

    /// Backend::BatchOperation.
    fn queue(self: *CookiePersistence, cookie: *const Cookie, put: bool) void {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        defer self.noteOperation();
        if (self.rewrite_all) return;
        const fits = if (self.queueLocked(cookie, put)) self.pending.count() <= batch_limit else |_| false;
        if (fits) return;
        // Out of memory, or of the batch's room: the next commit writes the
        // jar whole, so no change is lost to the store.
        self.forgetPending();
        self.rewrite_all = true;
    }

    fn queueLocked(self: *CookiePersistence, cookie: *const Cookie, put: bool) std.mem.Allocator.Error!void {
        const key = try recordKey(self.allocator, cookie);
        errdefer self.allocator.free(key);
        const record: ?[]u8 = if (put) try encode(self.allocator, cookie) else null;
        errdefer if (record) |bytes| self.allocator.free(bytes);
        const entry = try self.pending.getOrPut(self.allocator, key);
        if (entry.found_existing) {
            self.allocator.free(key);
            if (entry.value_ptr.*) |old| self.allocator.free(old);
        }
        entry.value_ptr.* = record;
    }

    /// The batch's first operation arms its commit (on the window thread, as
    /// a task: the jar may be held here, on any thread).
    fn noteOperation(self: *CookiePersistence) void {
        self.num_pending += 1;
        const timer = self.timer orelse return;
        if (self.num_pending == 1) timer.post(timer.context, commit_interval_ms, commitFired, self, commitDropped);
    }

    fn commitFired(data: ?*anyopaque) void {
        const self: *CookiePersistence = @ptrCast(@alignCast(data orelse return));
        self.commit();
    }

    /// The loop ended first: the Browser's flush wrote the batch.
    fn commitDropped(data: ?*anyopaque) void {
        _ = data;
    }

    // ------------------------------------------------------------- commits

    /// Backend::Commit: everything queued, taken now and handed to the
    /// storage sequence, which writes it in one write transaction. On the
    /// window thread, never under the jar's lock.
    pub fn commit(self: *CookiePersistence) void {
        // Made first: with no room for it, nothing is taken, and the queue
        // waits for the next commit (the Browser's end flushes at the latest).
        const job = self.allocator.create(CommitJob) catch return;
        job.* = .{ .allocator = self.allocator, .browser = self.browser };
        {
            self.jar.lock();
            defer self.jar.unlock();
            lock(&self.mutex);
            defer unlock(&self.mutex);
            // "Maybe an old timer fired or we are already Close()'ed": the
            // queue is taken whole, and a commit with nothing queued writes
            // nothing.
            job.taken = self.pending;
            self.pending = .empty;
            self.num_pending = 0;
            if (self.rewrite_all) {
                self.rewrite_all = false;
                job.rewrite = snapshot(self.allocator, self.jar) catch blk: {
                    // Not even the snapshot fits: the next commit tries again.
                    self.rewrite_all = true;
                    break :blk null;
                };
            }
        }
        if (job.taken.count() == 0 and job.rewrite == null) return job.destroy();
        self.sequence.post(&job.job);
    }

    /// What is queued, handed to the storage sequence now: the Browser's end
    /// (the cookie store's Flush), before the sequence stops and the loop
    /// and the platform state end.
    pub fn flush(self: *CookiePersistence) void {
        self.commit();
    }

    /// One commit (or the load's deletion of stale records), written on the
    /// storage sequence. OWNED: the records are the queue's, taken whole;
    /// the job touches neither the jar nor its persistence.
    const CommitJob = struct {
        job: Job = .{ .run = run, .drop = drop },
        allocator: std.mem.Allocator,
        /// BORROWED: the Browser's platform state, which outlives the
        /// sequence.
        browser: *platform.BrowserPlatform,
        /// Each changed cookie's last state, by record key (OWNED).
        taken: std.StringHashMapUnmanaged(?[]u8) = .empty,
        /// A rewrite: every record deleted, these written (OWNED copies).
        rewrite: ?[]Cookie = null,
        /// The load's stale records, deleted (OWNED keys).
        stale: []const []u8 = &.{},

        fn destroy(self: *CommitJob) void {
            var entries = self.taken.iterator();
            while (entries.next()) |entry| {
                self.allocator.free(entry.key_ptr.*);
                if (entry.value_ptr.*) |record| self.allocator.free(record);
            }
            self.taken.deinit(self.allocator);
            if (self.rewrite) |cookies| freeCookies(self.allocator, cookies);
            for (self.stale) |key| self.allocator.free(key);
            self.allocator.free(self.stale);
            self.allocator.destroy(self);
        }

        /// On the storage sequence. A failure is logged and the operations
        /// are gone (DoCommit records the error and carries on); the jar
        /// keeps its cookies.
        fn run(job: *Job) void {
            const self: *CommitJob = @fieldParentPtr("job", job);
            defer self.destroy();
            self.write() catch |err| {
                log.warn("a cookie commit to the profile failed: {s}", .{@errorName(err)});
            };
        }

        /// The sequence had stopped: the Browser is ending, its flush ran
        /// before, and this came too late to be written.
        fn drop(job: *Job) void {
            const self: *CommitJob = @fieldParentPtr("job", job);
            log.warn("a cookie commit came after the Browser's storage sequence stopped; it is not written", .{});
            self.destroy();
        }

        fn write(self: *CommitJob) platform.StoreError!void {
            const store = try platform.openStore(self.browser, platform.Str.from(store_name), .{});
            defer platform.closeStore(store);
            const transaction = try platform.beginTransaction(store, .write);
            self.writeAll(transaction) catch |err| {
                platform.abortTransaction(transaction);
                return err;
            };
            return platform.commitTransaction(transaction);
        }

        fn writeAll(self: *CommitJob, transaction: *platform.StoreTransaction) platform.StoreError!void {
            for (self.stale) |key| try platform.storeDelete(transaction, platform.Bytes.from(key));
            if (self.rewrite) |cookies| {
                try platform.storeDeleteRange(transaction, .all);
                for (cookies) |*cookie| {
                    const key = try recordKey(self.allocator, cookie);
                    defer self.allocator.free(key);
                    const record = try encode(self.allocator, cookie);
                    defer self.allocator.free(record);
                    try platform.storePut(transaction, platform.Bytes.from(key), platform.Bytes.from(record));
                }
            }
            var entries = self.taken.iterator();
            while (entries.next()) |entry| {
                const key = platform.Bytes.from(entry.key_ptr.*);
                if (entry.value_ptr.*) |record| {
                    try platform.storePut(transaction, key, platform.Bytes.from(record));
                } else {
                    try platform.storeDelete(transaction, key);
                }
            }
        }
    };

    /// Copies of the jar's persistent cookies. Under the jar's lock.
    fn snapshot(allocator: std.mem.Allocator, jar: *const CookieJar) std.mem.Allocator.Error![]Cookie {
        var list: std.ArrayListUnmanaged(Cookie) = .empty;
        errdefer {
            for (list.items) |*cookie| cookie.deinit();
            list.deinit(allocator);
        }
        for (jar.cookies.items) |cookie| {
            if (cookie.isSession()) continue;
            var copy = try cookie.clone(allocator);
            errdefer copy.deinit();
            try list.append(allocator, copy);
        }
        return list.toOwnedSlice(allocator);
    }

    fn freeCookies(allocator: std.mem.Allocator, cookies: []Cookie) void {
        for (cookies) |*cookie| cookie.deinit();
        allocator.free(cookies);
    }
};

// ------------------------------------------------------------------ records

fn appendBytes(list: *std.ArrayListUnmanaged(u8), allocator: std.mem.Allocator, bytes: []const u8) std.mem.Allocator.Error!void {
    var len: [4]u8 = undefined;
    std.mem.writeInt(u32, &len, @intCast(bytes.len), .little);
    try list.appendSlice(allocator, &len);
    try list.appendSlice(allocator, bytes);
}

fn appendInt(list: *std.ArrayListUnmanaged(u8), allocator: std.mem.Allocator, value: i64) std.mem.Allocator.Error!void {
    var bytes: [8]u8 = undefined;
    std.mem.writeInt(i64, &bytes, value, .little);
    try list.appendSlice(allocator, &bytes);
}

/// A cookie's record key: its identity (Cookie.hasSameIdentity), each part
/// length-prefixed - the partition key's site (or none), the domain in
/// lowercase (identity compares it ASCII case-insensitively), the host-only
/// flag, the path, the name. OWNED.
pub fn recordKey(allocator: std.mem.Allocator, cookie: *const Cookie) std.mem.Allocator.Error![]u8 {
    var list: std.ArrayListUnmanaged(u8) = .empty;
    errdefer list.deinit(allocator);
    // A key with a cross-site ancestor is tagged 2: a key without one keeps
    // version 1's tag, so a record written before the bit was kept is found
    // under the same key.
    if (cookie.partition_key) |partition| {
        try list.append(allocator, if (partition.has_cross_site_ancestor) 2 else 1);
        try appendBytes(&list, allocator, partition.top_level_site);
    } else try list.append(allocator, 0);
    const domain = cookie.domain orelse "";
    const lower = try std.ascii.allocLowerString(allocator, domain);
    defer allocator.free(lower);
    try appendBytes(&list, allocator, lower);
    try list.append(allocator, @intFromBool(cookie.host_only));
    try appendBytes(&list, allocator, cookie.path);
    try appendBytes(&list, allocator, cookie.name);
    return list.toOwnedSlice(allocator);
}

/// A persistent cookie's record. OWNED.
pub fn encode(allocator: std.mem.Allocator, cookie: *const Cookie) std.mem.Allocator.Error![]u8 {
    var list: std.ArrayListUnmanaged(u8) = .empty;
    errdefer list.deinit(allocator);
    try list.append(allocator, record_version);
    try appendBytes(&list, allocator, cookie.name);
    try appendBytes(&list, allocator, cookie.value);
    try list.append(allocator, @intFromBool(cookie.domain != null));
    try appendBytes(&list, allocator, cookie.domain orelse "");
    try appendBytes(&list, allocator, cookie.path);
    try appendInt(&list, allocator, cookie.expiry_time orelse 0);
    try appendInt(&list, allocator, cookie.creation_time);
    try appendInt(&list, allocator, cookie.last_access_time);
    const flags: u8 = @as(u8, @intFromBool(cookie.secure)) |
        (@as(u8, @intFromBool(cookie.http_only)) << 1) |
        (@as(u8, @intFromBool(cookie.host_only)) << 2) |
        (@as(u8, @intFromBool(cookie.has_path)) << 3);
    try list.append(allocator, flags);
    try list.append(allocator, switch (cookie.same_site) {
        .strict => 0,
        .lax => 1,
        .none => 2,
        .unset => 3,
    });
    try list.append(allocator, @intFromBool(cookie.partition_key != null));
    try appendBytes(&list, allocator, if (cookie.partition_key) |partition| partition.top_level_site else "");
    // Version 2.
    try list.append(allocator, @backingInt(cookie.priority));
    try list.append(allocator, @backingInt(cookie.source_scheme));
    try appendInt(&list, allocator, cookie.source_port);
    try list.append(allocator, @intFromBool(if (cookie.partition_key) |partition| partition.has_cross_site_ancestor else false));
    return list.toOwnedSlice(allocator);
}

const Reader = struct {
    bytes: []const u8,
    at: usize = 0,

    fn byte(self: *Reader) error{Corrupt}!u8 {
        if (self.at >= self.bytes.len) return error.Corrupt;
        defer self.at += 1;
        return self.bytes[self.at];
    }

    fn int(self: *Reader) error{Corrupt}!i64 {
        if (self.bytes.len - self.at < 8) return error.Corrupt;
        defer self.at += 8;
        return std.mem.readInt(i64, self.bytes[self.at..][0..8], .little);
    }

    fn slice(self: *Reader) error{Corrupt}![]const u8 {
        if (self.bytes.len - self.at < 4) return error.Corrupt;
        const len = std.mem.readInt(u32, self.bytes[self.at..][0..4], .little);
        self.at += 4;
        if (self.bytes.len - self.at < len) return error.Corrupt;
        defer self.at += len;
        return self.bytes[self.at..][0..len];
    }
};

/// The persistent cookie a record holds, owning its parts (`allocator`).
pub fn decode(allocator: std.mem.Allocator, bytes: []const u8) error{ OutOfMemory, Corrupt }!Cookie {
    var reader: Reader = .{ .bytes = bytes };
    const version = try reader.byte();
    if (version != record_version and version != record_version_1) return error.Corrupt;
    const name = try reader.slice();
    const value = try reader.slice();
    const has_domain = try reader.byte() != 0;
    const domain = try reader.slice();
    const path = try reader.slice();
    const expiry = try reader.int();
    const creation = try reader.int();
    const last_access = try reader.int();
    const flags = try reader.byte();
    const same_site: SameSite = switch (try reader.byte()) {
        0 => .strict,
        1 => .lax,
        2 => .none,
        3 => .unset,
        else => return error.Corrupt,
    };
    const has_partition = try reader.byte() != 0;
    const partition = try reader.slice();
    // Version 1 ends here: Chromium's defaults for what it did not keep.
    var priority: Priority = .medium;
    var source_scheme: SourceScheme = .unset;
    var source_port: i32 = -1;
    var cross_site_ancestor = false;
    if (version == record_version) {
        priority = std.enums.fromInt(Priority, try reader.byte()) orelse return error.Corrupt;
        source_scheme = std.enums.fromInt(SourceScheme, try reader.byte()) orelse return error.Corrupt;
        source_port = std.math.cast(i32, try reader.int()) orelse return error.Corrupt;
        cross_site_ancestor = switch (try reader.byte()) {
            0 => false,
            1 => true,
            else => return error.Corrupt,
        };
    }
    if (reader.at != bytes.len or path.len == 0 or path[0] != '/') return error.Corrupt;

    var cookie: Cookie = .{
        .name = "",
        .value = "",
        .creation_time = creation,
        .last_access_time = last_access,
        .expiry_time = expiry,
        .secure = flags & 1 != 0,
        .http_only = flags & 2 != 0,
        .host_only = flags & 4 != 0,
        .has_path = flags & 8 != 0,
        .same_site = same_site,
        .priority = priority,
        .source_scheme = source_scheme,
        .source_port = source_port,
        .allocator = allocator,
    };
    // Cookie.deinit frees what is set so far.
    errdefer cookie.deinit();
    cookie.name = try allocator.dupe(u8, name);
    cookie.value = try allocator.dupe(u8, value);
    if (has_domain) cookie.domain = try allocator.dupe(u8, domain);
    if (!std.mem.eql(u8, path, "/")) cookie.path = try allocator.dupe(u8, path);
    if (has_partition) {
        cookie.partition_key = try PartitionKey.init(allocator, partition);
        cookie.partition_key.?.has_cross_site_ancestor = cross_site_ancestor;
    }
    return cookie;
}

// ==================================================================== tests

fn ignoreEvent(context: ?*anyopaque, event: *const platform.PlatformEvent) callconv(.c) void {
    _ = .{ context, event };
}

const no_events: platform.EventSink = .{ .context = null, .post = ignoreEvent };

fn testCookie(name: []const u8, value: []const u8, max_age_ms: ?i64) !Cookie {
    var cookie = try Cookie.init(std.testing.allocator, name, value);
    errdefer cookie.deinit();
    try cookie.setDomain("example.test");
    if (max_age_ms) |age| cookie.expiry_time = platform.wallMillis() + age;
    return cookie;
}

test "a record holds every part of a cookie, and its key its identity" {
    const allocator = std.testing.allocator;
    var cookie = try testCookie("name", "value", 3_600_000);
    defer cookie.deinit();
    try cookie.setPath("/app");
    cookie.secure = true;
    cookie.http_only = true;
    cookie.host_only = false;
    cookie.has_path = true;
    cookie.same_site = .strict;
    try cookie.setPartitionKey(PartitionKey.initBorrowed("https://top.test"));

    const record = try encode(allocator, &cookie);
    defer allocator.free(record);
    var restored = try decode(allocator, record);
    defer restored.deinit();
    try std.testing.expectEqualStrings("name", restored.name);
    try std.testing.expectEqualStrings("value", restored.value);
    try std.testing.expectEqualStrings("example.test", restored.domain.?);
    try std.testing.expectEqualStrings("/app", restored.path);
    try std.testing.expectEqual(cookie.expiry_time, restored.expiry_time);
    try std.testing.expectEqual(cookie.creation_time, restored.creation_time);
    try std.testing.expect(restored.secure and restored.http_only and !restored.host_only and restored.has_path);
    try std.testing.expectEqual(SameSite.strict, restored.same_site);
    try std.testing.expectEqualStrings("https://top.test", restored.partition_key.?.top_level_site);
    try std.testing.expect(restored.hasSameIdentity(cookie));

    const key = try recordKey(allocator, &cookie);
    defer allocator.free(key);
    const restored_key = try recordKey(allocator, &restored);
    defer allocator.free(restored_key);
    try std.testing.expectEqualSlices(u8, key, restored_key);
    // A truncated record is corrupt, never a cookie.
    try std.testing.expectError(error.Corrupt, decode(allocator, record[0 .. record.len - 1]));
}

test "a jar on a profile: persistent cookies are written, session cookies never, expired ones swept at load" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const base = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(base);
    const directory = try std.fs.path.join(testing.allocator, &.{ base, "profile" });
    defer testing.allocator.free(directory);
    {
        const browser = try platform.createBrowserPlatform(testing.allocator, &.{ .profile_dir = platform.Str.from(directory) }, no_events);
        defer platform.destroyBrowserPlatform(browser);
        var jar = CookieJar.init(testing.allocator);
        defer jar.deinit();
        // Stopped first (the defers run in reverse), as at a Browser's end:
        // what was handed to it is written before the jar and the platform
        // state end.
        var sequence = storage.StorageSequence.init(testing.allocator);
        defer sequence.deinit();
        try sequence.start();
        // No timer: every batch waits for the flush.
        try jar.attachProfile(browser, null, &sequence);
        var kept = try testCookie("kept", "1", 3_600_000);
        defer kept.deinit();
        var session = try testCookie("session", "2", null);
        defer session.deinit();
        var short = try testCookie("short", "3", 50);
        defer short.deinit();
        var gone = try testCookie("gone", "4", 3_600_000);
        defer gone.deinit();
        try jar.store(kept);
        try jar.store(session);
        try jar.store(short);
        try jar.store(gone);
        try testing.expectEqual(@as(usize, 1), jar.delete("gone", "example.test", "/"));
        jar.flush();
    }
    std.Io.sleep(testing.io, .fromMilliseconds(100), .awake) catch {};
    const browser = try platform.createBrowserPlatform(testing.allocator, &.{ .profile_dir = platform.Str.from(directory) }, no_events);
    defer platform.destroyBrowserPlatform(browser);
    var jar = CookieJar.init(testing.allocator);
    defer jar.deinit();
    var sequence = storage.StorageSequence.init(testing.allocator);
    defer sequence.deinit();
    try sequence.start();
    try jar.attachProfile(browser, null, &sequence);
    // Only "kept": the session cookie was never written, "gone" deleted,
    // and "short" expired while no jar was open - its record swept, by a
    // write on the storage sequence.
    try testing.expectEqual(@as(usize, 1), jar.count());
    try testing.expectEqualStrings("kept", jar.cookies.items[0].name);
    sequence.barrier();
    const store = try platform.openStore(browser, platform.Str.from(store_name), .{});
    defer platform.closeStore(store);
    const transaction = try platform.beginTransaction(store, .read);
    defer platform.abortTransaction(transaction);
    const cursor = try platform.openCursor(transaction, .all, .forward);
    defer platform.closeCursor(cursor);
    var records: usize = 0;
    while (try platform.cursorNext(cursor, testing.allocator)) |record| {
        testing.allocator.free(record.key.slice());
        testing.allocator.free(record.value.slice());
        records += 1;
    }
    try testing.expectEqual(@as(usize, 1), records);
}

/// A job that holds the storage sequence until its gate is set.
const Held = struct {
    job: Job = .{ .run = run, .drop = drop },
    gate: storage.sequence.Done = .{},

    fn run(job: *Job) void {
        const self: *Held = @fieldParentPtr("job", job);
        self.gate.wait();
    }

    fn drop(job: *Job) void {
        _ = job;
    }
};

fn countCookieRecords(browser: *platform.BrowserPlatform) !usize {
    const store = try platform.openStore(browser, platform.Str.from(store_name), .{});
    defer platform.closeStore(store);
    const transaction = try platform.beginTransaction(store, .read);
    defer platform.abortTransaction(transaction);
    const cursor = try platform.openCursor(transaction, .all, .forward);
    defer platform.closeCursor(cursor);
    var records: usize = 0;
    while (try platform.cursorNext(cursor, std.testing.allocator)) |record| {
        std.testing.allocator.free(record.key.slice());
        std.testing.allocator.free(record.value.slice());
        records += 1;
    }
    return records;
}

test "a cookie commit is written on the storage sequence, never on the thread that commits" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const base = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(base);
    const directory = try std.fs.path.join(testing.allocator, &.{ base, "profile" });
    defer testing.allocator.free(directory);
    const browser = try platform.createBrowserPlatform(testing.allocator, &.{ .profile_dir = platform.Str.from(directory) }, no_events);
    defer platform.destroyBrowserPlatform(browser);
    var jar = CookieJar.init(testing.allocator);
    defer jar.deinit();
    var sequence = storage.StorageSequence.init(testing.allocator);
    defer sequence.deinit();
    try sequence.start();
    try jar.attachProfile(browser, null, &sequence);
    var held: Held = .{};
    sequence.post(&held.job);
    var kept = try testCookie("kept", "1", 3_600_000);
    defer kept.deinit();
    try jar.store(kept);
    jar.flush();
    // Taken from the queue and handed over: not in the store while the
    // sequence is held.
    try testing.expectEqual(@as(usize, 0), jar.persistence.?.num_pending);
    try testing.expectEqual(@as(usize, 0), try countCookieRecords(browser));
    held.gate.set();
    sequence.barrier();
    try testing.expectEqual(@as(usize, 1), try countCookieRecords(browser));
}

/// A cookie as a profile has it: `domain` with every host below it, or for that host alone.
fn storedCookie(name: []const u8, domain: []const u8, host_only: bool, secure: bool) !Cookie {
    var cookie = try testCookie(name, "1", 3_600_000);
    errdefer cookie.deinit();
    try cookie.setDomain(domain);
    cookie.host_only = host_only;
    cookie.secure = secure;
    return cookie;
}

/// The names of the cookies that a request to `host` is given, joined.
fn sentTo(jar: *CookieJar, host: []const u8) ![]u8 {
    var cookies = try jar.retrieve(.{ .host = host, .is_http = true, .is_secure = true });
    defer {
        for (cookies.items) |*cookie| cookie.deinit();
        cookies.deinit(jar.allocator);
    }
    var names: std.ArrayListUnmanaged(u8) = .empty;
    errdefer names.deinit(std.testing.allocator);
    for (cookies.items) |cookie| {
        if (names.items.len != 0) try names.append(std.testing.allocator, ' ');
        try names.appendSlice(std.testing.allocator, cookie.name);
    }
    return names.toOwnedSlice(std.testing.allocator);
}

fn expectSent(jar: *CookieJar, host: []const u8, names: []const u8) !void {
    const sent = try sentTo(jar, host);
    defer std.testing.allocator.free(sent);
    errdefer std.debug.print("to {s}: {s}\n", .{ host, sent });
    try std.testing.expectEqualStrings(names, sent);
}

test "a cookie of a profile whose whole domain is a public suffix now is sent to nobody, and kept (GitHub #1627)" {
    const testing = std.testing;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const base = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(base);
    const directory = try std.fs.path.join(testing.allocator, &.{ base, "profile" });
    defer testing.allocator.free(directory);
    // As a Crane wrote them whose list had no rule for abyme.dev: one of its
    // customers set the first for all the others.
    {
        const browser = try platform.createBrowserPlatform(testing.allocator, &.{ .profile_dir = platform.Str.from(directory) }, no_events);
        defer platform.destroyBrowserPlatform(browser);
        var jar = CookieJar.init(testing.allocator);
        defer jar.deinit();
        var sequence = storage.StorageSequence.init(testing.allocator);
        defer sequence.deinit();
        try sequence.start();
        try jar.attachProfile(browser, null, &sequence);
        for ([_]struct { []const u8, []const u8, bool }{
            .{ "everybodys", "abyme.dev", false },
            .{ "own", "shop.abyme.dev", true },
            .{ "below", "shop.abyme.dev", false },
            .{ "suffixs-own", "abyme.dev", true },
            .{ "elsewhere", "example.com", false },
        }, 0..) |made, i| {
            var cookie = try storedCookie(made[0], made[1], made[2], true);
            defer cookie.deinit();
            // One after the other, which is the order that they are sent in.
            cookie.creation_time += @intCast(i);
            try jar.store(cookie);
        }
        jar.flush();
    }
    // Twice: what a Browser leaves is what the next one finds.
    for (0..2) |_| {
        const browser = try platform.createBrowserPlatform(testing.allocator, &.{ .profile_dir = platform.Str.from(directory) }, no_events);
        defer platform.destroyBrowserPlatform(browser);
        var jar = CookieJar.init(testing.allocator);
        defer jar.deinit();
        var sequence = storage.StorageSequence.init(testing.allocator);
        defer sequence.deinit();
        try sequence.start();
        try jar.attachProfile(browser, null, &sequence);
        try expectSent(&jar, "shop.abyme.dev", "own below");
        try expectSent(&jar, "www.shop.abyme.dev", "below");
        try expectSent(&jar, "other.abyme.dev", "");
        // Not to the suffix's own host either: any customer may have set it.
        try expectSent(&jar, "abyme.dev", "suffixs-own");
        try expectSent(&jar, "www.example.com", "elsewhere");
        try testing.expectEqual(@as(usize, 5), jar.count());
        // Nor does it hold up a cookie of its name that a page of http sets.
        const http = @import("http_integration.zig");
        try testing.expectEqual(http.StoreResult.stored, try http.parseAndStoreCookie(testing.allocator, &jar, "everybodys=mine", "/", .{ .is_secure = false, .host = "plain.abyme.dev", .http_only_allowed = true }));
        try testing.expect(!http.hasCookiesForHost(&jar, "third.abyme.dev"));
        jar.flush();
    }
    const browser = try platform.createBrowserPlatform(testing.allocator, &.{ .profile_dir = platform.Str.from(directory) }, no_events);
    defer platform.destroyBrowserPlatform(browser);
    // The session cookie of the http page was never written.
    try testing.expectEqual(@as(usize, 5), try countCookieRecords(browser));
}

/// A profile's commit timer whose time the test moves.
const HandTimer = struct {
    const Post = struct { at_ms: u64, run: *const fn (?*anyopaque) void, data: ?*anyopaque };

    now_ms: u64 = 0,
    posts: std.ArrayList(Post) = .empty,

    fn timer(self: *HandTimer) storage.profile.CommitTimer {
        return .{ .context = self, .arm = arm, .cancel = cancel, .post = post };
    }

    fn arm(_: *anyopaque, _: u64, _: *const fn (?*anyopaque) void, _: ?*anyopaque, _: *const fn (?*anyopaque) void) u64 {
        return 0;
    }

    fn cancel(_: *anyopaque, _: u64) bool {
        return false;
    }

    fn post(context: *anyopaque, ms: u64, run: *const fn (?*anyopaque) void, data: ?*anyopaque, _: *const fn (?*anyopaque) void) void {
        const self: *HandTimer = @ptrCast(@alignCast(context));
        self.posts.append(std.testing.allocator, .{ .at_ms = self.now_ms + ms, .run = run, .data = data }) catch @panic("no memory for a post");
    }

    fn advance(self: *HandTimer, ms: u64) void {
        self.now_ms += ms;
        var i: usize = 0;
        while (i < self.posts.items.len) {
            if (self.posts.items[i].at_ms > self.now_ms) {
                i += 1;
                continue;
            }
            const due = self.posts.orderedRemove(i);
            due.run(due.data);
        }
    }
};

/// A jar on a profile directory of its own, with a timer that the test moves.
const TimedJar = struct {
    tmp: std.testing.TmpDir,
    directory: []u8,
    browser: *platform.BrowserPlatform,
    jar: CookieJar,
    sequence: storage.StorageSequence,
    timer: HandTimer = .{},

    fn start(self: *TimedJar) !void {
        const testing = std.testing;
        self.* = .{ .tmp = testing.tmpDir(.{}), .directory = undefined, .browser = undefined, .jar = .init(testing.allocator), .sequence = .init(testing.allocator) };
        const base = try self.tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
        defer testing.allocator.free(base);
        self.directory = try std.fs.path.join(testing.allocator, &.{ base, "profile" });
        self.browser = try platform.createBrowserPlatform(testing.allocator, &.{ .profile_dir = platform.Str.from(self.directory) }, no_events);
        try self.sequence.start();
        try self.jar.attachProfile(self.browser, self.timer.timer(), &self.sequence);
    }

    fn stop(self: *TimedJar) void {
        self.sequence.deinit();
        self.jar.deinit();
        platform.destroyBrowserPlatform(self.browser);
        self.timer.posts.deinit(std.testing.allocator);
        std.testing.allocator.free(self.directory);
        self.tmp.cleanup();
    }

    fn set(self: *TimedJar, name: []const u8, value: []const u8) !void {
        var cookie = try testCookie(name, value, 3_600_000);
        defer cookie.deinit();
        try self.jar.store(cookie);
    }

    /// How many write transactions there were: each is a job of the storage sequence, which has run all of them now.
    fn transactions(self: *TimedJar) u64 {
        self.sequence.barrier();
        return self.sequence.postedCount();
    }
};

test "a cookie is on disk a second after it was set, whether or not the browser ends" {
    var profile: TimedJar = undefined;
    try profile.start();
    defer profile.stop();
    const before = profile.transactions();
    try profile.set("login", "1");
    profile.timer.advance(999);
    try std.testing.expectEqual(before, profile.transactions());
    profile.timer.advance(1);
    try std.testing.expectEqual(before + 1, profile.transactions());
    try std.testing.expectEqual(@as(usize, 1), try countCookieRecords(profile.browser));
}

test "the 40 cookies of a page load are one transaction" {
    var profile: TimedJar = undefined;
    try profile.start();
    defer profile.stop();
    const before = profile.transactions();
    var name: [8]u8 = undefined;
    for (0..40) |i| try profile.set(try std.fmt.bufPrint(&name, "c{d}", .{i}), "1");
    profile.timer.advance(1000);
    try std.testing.expectEqual(before + 1, profile.transactions());
    try std.testing.expectEqual(@as(usize, 40), try countCookieRecords(profile.browser));
}

test "a page that sets a cookie in every task makes one transaction a second" {
    var profile: TimedJar = undefined;
    try profile.start();
    defer profile.stop();
    const before = profile.transactions();
    var name: [8]u8 = undefined;
    var value: [8]u8 = undefined;
    // Ten seconds of a task each millisecond.
    for (0..10_000) |i| {
        try profile.set(try std.fmt.bufPrint(&name, "c{d}", .{i % 7}), try std.fmt.bufPrint(&value, "{d}", .{i}));
        profile.timer.advance(1);
    }
    try std.testing.expectEqual(before + 10, profile.transactions());
    try std.testing.expectEqual(@as(usize, 7), try countCookieRecords(profile.browser));
}

test "a page that sets and deletes a cookie of a new name in every task has a batch that ends, and loses none that stays" {
    var profile: TimedJar = undefined;
    try profile.start();
    defer profile.stop();
    try profile.set("stays", "1");
    profile.timer.advance(1000);
    const before = profile.transactions();
    var name: [8]u8 = undefined;
    for (0..batch_limit + 9) |i| {
        const text = try std.fmt.bufPrint(&name, "c{d}", .{i});
        try profile.set(text, "1");
        try std.testing.expectEqual(@as(usize, 1), profile.jar.delete(text, "example.test", "/"));
        try std.testing.expect(profile.jar.persistence.?.pending.count() <= batch_limit);
    }
    try profile.set("last", "1");
    profile.timer.advance(1000);
    try std.testing.expectEqual(before + 1, profile.transactions());
    try std.testing.expectEqual(@as(usize, 2), try countCookieRecords(profile.browser));
}
