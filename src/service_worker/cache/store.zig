//! A Browser's Cache Storage (Service Workers 5): for each storage key, its
//! name to cache map; for each cache, its request response list - kept in
//! the Browser's store through the platform protocol's storage engine
//! (docs/platform-protocol.md 6.6), so a page, its workers and its service
//! worker, each on a thread of its own, see one map; and with a profile
//! directory, a later Browser sees it too.
//!
//! The algorithms that read and change the lists - Query Cache, Request
//! Matches Cached Item, Batch Cache Operations - run here, engine-free, in
//! one store transaction each, under the Browser's cache lock (`Storage`,
//! a BrowserScope supplement): Batch Cache Operations is atomic, and a
//! failure aborts its transaction, which is the spec's roll back to
//! backupCache.
//!
//! The store's keys, in byte order:
//!   0x00                                  the next id (u64, big-endian)
//!   0x01 storage key 0x00 order (u64 BE)  a name to cache map entry:
//!                                         cache id (u64 BE) ++ cache name
//!   0x02 cache id (u64 BE) seq (u64 BE)   an entry that an older version put
//!   0x03 cache id (u64 BE)                a cache deleted from its map while
//!                                         a Cache object held it (empty)
//!   0x04 cache id (u64 BE) seq (u64 BE)   the body of an entry's response,
//!                                         when it has one
//!   0x05 and 0x06, each with a cache id   the index of the nightlies of
//!                                         December 26 and 27, 2026
//!   0x07 cache id (u64 BE) seq (u64 BE)   a request response list's entry
//!                                         (records.encode), in list order
//!   0x08 cache id (u64 BE) place (2 u64 BE) seq (u64 BE)
//!                                         an entry, an older version's too, by
//!                                         its request's URL (`Place`; empty)
//!   0x09 cache id (u64 BE)                seq (u64 BE): each 0x02 of the cache
//!                                         before it has its 0x08
//!   0x0A storage key                      the site's storage is to be kept for
//!                                         good (Storage 4.5, a bucket's mode
//!                                         "persistent"; empty)
//!
//! So an operation reads the entries whose request has the URL it asks for, and
//! a body for a response that it hands out, however much the cache holds
//! (GitHub #1279) - as Chromium opens an entry of its disk cache by the URL and
//! its body when that is read (content/browser/cache_storage/
//! cache_storage_cache.cc, QueryCache), Firefox selects by an index of the
//! URLs' hashes and keeps each body in a file (dom/cache/DBSchema.cpp,
//! QueryCache; FileUtils.cpp), and WebKit keeps a map by URL in memory and a
//! body apart from its record when it is large (Source/WebKit/NetworkProcess/
//! storage/CacheStorageCache.cpp, findRecords; CacheStorageDiskStore.cpp). An
//! index in the store is Firefox's way: right for a cache that many threads and
//! later Browsers use, with nothing to keep in memory per cache.
//!
//! A profile directory can go back to an older version, and come again
//! (`--rollback`; GitHub #1696, #1697). The older one finds a cache without what
//! this one put there, which a page has to expect of any cache: 0.1.0 would fail
//! at a form of record that it does not know. So what this version writes is under
//! keys of its own, and a later one that changes the form of a record gives it
//! another key. What an older version put stays under its key and in its form
//! (`records.decode` reads each) until it is replaced. That version knows nothing
//! of the index. So a Browser's first operation on a cache looks whether there are
//! entries after the last that the index has (`listOf`), and a row of the index
//! whose entry has gone is passed over.
//!
//! A cache deleted from its map while Cache objects still represent it stays
//! functional for them ("the existing DOM objects ... should remain
//! functional"): its entries live on until the last such object has gone
//! (`retain` / `release`), then the next operation removes them. With a
//! profile directory such a cache is marked in the store (0x03), so one the
//! Browser ended with is removed when the next Browser on the profile starts
//! (`purgeEarlierBrowsers`, lane prof1, D6 step 5) - no Cache object
//! outlives its Browser - as Chromium's Cache Storage deletes the caches no
//! index references when it starts (content/browser/cache_storage/
//! legacy/legacy_cache_storage.cc, SimpleCacheLoader::LoadIndex: "Delete
//! caches that are not in the index", DeleteUnreferencedFiles).
//!
//! With a profile directory these operations run on the Browser's storage
//! sequence (storage.StorageSequence; lane prof2), one at a time in the
//! order called, as Chromium runs every Cache Storage operation through its
//! CacheStorageScheduler on the cache storage's own sequence (content/
//! browser/cache_storage/): api.zig hands each to the sequence as a job and
//! settles its promise from a task posted back to the realm. The algorithms
//! here are the same on either thread; with no profile directory they run on
//! the caller's thread, as before.
//!
//! Spec: https://w3c.github.io/ServiceWorker/#cache-objects

const std = @import("std");
const Allocator = std.mem.Allocator;
const sorting = @import("sorting");
const platform = @import("platform");
const storage_mod = @import("storage");
const records = @import("records.zig");
const CacheChannel = @import("away.zig").CacheChannel;

pub const Entry = records.Entry;
pub const StoredRequest = records.StoredRequest;
pub const StoredResponse = records.StoredResponse;
pub const Header = records.Header;

const store_name = "cache_storage";

const log = std.log.scoped(.service_worker);

pub const Error = error{
    OutOfMemory,
    /// The store failed (platform.StoreError other than OutOfMemory).
    StoreFailed,
    /// Batch Cache Operations' TypeErrors.
    TypeError,
    /// Batch Cache Operations step 4.2.3: two puts of one request in a
    /// batch.
    InvalidStateError,
    QuotaExceeded,
};

/// CacheQueryOptions.
pub const QueryOptions = struct {
    ignore_search: bool = false,
    ignore_method: bool = false,
    ignore_vary: bool = false,
};

/// Which responses of an answer come with their bodies: the others have
/// `body_unread`.
pub const Bodies = enum {
    all,
    /// The first one's: match() hands out no other.
    first,
    /// None: keys() hands out requests.
    none,
};

/// What Query Cache matches against: a request's URL, method and headers.
/// BORROWED.
pub const Query = struct {
    url: []const u8,
    method: []const u8 = "GET",
    headers: []const Header = &.{},

    pub fn of(request: *const StoredRequest) Query {
        return .{ .url = request.url, .method = request.method, .headers = request.headers };
    }
};

/// A cache batch operation (5.4). BORROWED.
pub const Operation = struct {
    kind: enum { put, delete },
    /// A put's request (all of it is stored); a delete's query.
    request: *const StoredRequest,
    response: ?*const StoredResponse = null,
    options: ?QueryOptions = null,
};

/// A Browser's cache lock and the Cache objects alive per cache.
pub const Storage = struct {
    /// A Browser's caches are its Profile's when the Browser shares one
    /// (runtime.BrowserScope.ScopeOwner; lane conc1 B3): their entries are
    /// in the Profile's store platform (api.zig `storePlatformOf`).
    pub const scope_owner = .profile;

    allocator: Allocator,
    mutex: std.Io.Mutex = .init,
    /// Cache objects alive, per cache id.
    handles: std.AutoHashMapUnmanaged(u64, u32) = .empty,
    /// Caches deleted from their map while objects still represent them.
    doomed: std.ArrayListUnmanaged(u64) = .empty,
    /// The caches whose list was looked at (`listOf`), so that an operation does
    /// not ask the store each time. (This map and the next are ones that
    /// leave nothing where a cache was, however many are made and deleted.)
    lists: std.AutoArrayHashMapUnmanaged(u64, List) = .empty,
    /// The names of the caches that were opened or looked through, which no
    /// cache changes: a DevTools client is told in which one a response was
    /// found. OWNED.
    names: std.AutoArrayHashMapUnmanaged(u64, []u8) = .empty,
    /// The Browser's storage sequence, which runs every operation of a
    /// Browser with a profile directory (`attachProfile`, before any realm).
    /// Null: they run on the caller's thread.
    sequence: ?*storage_mod.StorageSequence = null,
    /// The Browser is a page's process's: the caches are the browser's process's, and
    /// every operation is asked for there (away.zig; `CacheChannel.serve`, before any
    /// realm). What is counted here is this process's own Cache objects.
    away: ?@import("ipc").Only(*CacheChannel) = null,
    /// Then: how often each cache that `handles` counts was opened.
    opens: std.AutoArrayHashMapUnmanaged(u64, u32) = .empty,
    /// The storage key that was asked for last, and the name under which the
    /// store has its map (`keptName`): a page's next operation does not look
    /// again. OWNED.
    asked_key: []u8 = &.{},
    kept_name: []u8 = &.{},

    /// A BrowserScope supplement's init: with the scope's lock held.
    pub fn init(allocator: Allocator) Storage {
        return .{ .allocator = allocator };
    }

    /// With the Browser's scope, after every realm has ended; the store's
    /// data goes with the Browser's platform state (or stays on disk).
    pub fn deinit(self: *Storage) void {
        self.handles.deinit(self.allocator);
        self.opens.deinit(self.allocator);
        self.doomed.deinit(self.allocator);
        self.lists.deinit(self.allocator);
        for (self.names.values()) |name| self.allocator.free(name);
        self.names.deinit(self.allocator);
        self.allocator.free(self.asked_key);
        self.allocator.free(self.kept_name);
    }

    fn lock(self: *Storage) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
    }

    fn unlock(self: *Storage) void {
        std.Io.Threaded.mutexUnlock(&self.mutex);
    }

    /// A Cache object now represents `cache`.
    pub fn retain(self: *Storage, cache: u64) Allocator.Error!void {
        self.lock();
        defer self.unlock();
        try addTo(&self.handles, self.allocator, cache);
    }

    fn addTo(counts: *std.AutoHashMapUnmanaged(u64, u32), allocator: Allocator, cache: u64) Allocator.Error!void {
        const entry = try counts.getOrPut(allocator, cache);
        if (!entry.found_existing) entry.value_ptr.* = 0;
        entry.value_ptr.* += 1;
    }

    /// `retain` of a cache that the browser's process has just opened for this one (`away`),
    /// and holds for it until it hears of the last `release`.
    pub fn retainOpened(self: *Storage, cache: u64) Allocator.Error!void {
        self.lock();
        defer self.unlock();
        try self.opens.ensureUnusedCapacity(self.allocator, 1);
        try addTo(&self.handles, self.allocator, cache);
        const opens = self.opens.getOrPutAssumeCapacity(cache);
        if (!opens.found_existing) opens.value_ptr.* = 0;
        opens.value_ptr.* += 1;
    }

    /// A Cache object that represented `cache` has gone. Any thread; touches
    /// no store (the next operation removes a doomed cache's entries).
    pub fn release(self: *Storage, cache: u64) void {
        return self.releaseMany(cache, 1);
    }

    /// `many` of them.
    pub fn releaseMany(self: *Storage, cache: u64, many: u32) void {
        const opens = opens: {
            self.lock();
            defer self.unlock();
            const count = self.handles.getPtr(cache) orelse return;
            count.* -= many;
            if (count.* != 0) return;
            _ = self.handles.remove(cache);
            break :opens (self.opens.fetchSwapRemove(cache) orelse return).value;
        };
        if (self.away) |away| away.letGo(cache, opens);
    }

    fn isHeld(self: *const Storage, cache: u64) bool {
        return self.handles.contains(cache);
    }

    // ------------------------------------------------------------------
    // The name to cache map (CacheStorage, 5.5)
    // ------------------------------------------------------------------

    /// With the lock: the name under which the store has the map of
    /// `storage_key`: its own, or an older one (StorageKey.keptName; GitHub
    /// #1628). Null: a look has just found nothing of the key's origin. BORROWED,
    /// until another key is asked for.
    fn keptName(self: *Storage, txn: *Txn, storage_key: []const u8) Error!?[]const u8 {
        // With no profile directory there is nothing of an earlier Browser.
        if (self.sequence == null) return storage_key;
        if (std.mem.eql(u8, self.asked_key, storage_key)) return self.kept_name;
        const allocator = self.allocator;
        const key = storage_mod.StorageKey.parse(storage_key) orelse return storage_key;
        const found = key.keptName(allocator, txn.txn, &.{0x01}) catch |err| return storeError(err);
        const kept = found orelse try allocator.dupe(u8, storage_key);
        errdefer allocator.free(kept);
        const asked = try allocator.dupe(u8, storage_key);
        allocator.free(self.asked_key);
        allocator.free(self.kept_name);
        self.asked_key = asked;
        self.kept_name = kept;
        return if (found == null) null else kept;
    }

    /// has(cacheName) step 2.1: whether `storage_key`'s map has `name`.
    pub fn hasCache(self: *Storage, browser: *platform.BrowserPlatform, storage_key: []const u8, name: []const u8) Error!bool {
        self.lock();
        defer self.unlock();
        var txn = try Txn.begin(browser, .read, self.allocator);
        defer txn.end();
        const kept = (try self.keptName(&txn, storage_key)) orelse return false;
        const found = (try findName(&txn, self.allocator, kept, name)) orelse return false;
        self.allocator.free(found.key);
        return true;
    }

    /// open(cacheName) step 2: the cache `name` of `storage_key`'s map, made
    /// (and appended to the map) when there is none. Its id.
    pub fn openCache(self: *Storage, browser: *platform.BrowserPlatform, storage_key: []const u8, name: []const u8) Error!u64 {
        self.lock();
        defer self.unlock();
        var txn = try Txn.begin(browser, .write, self.allocator);
        errdefer txn.abort();
        try self.purgeDoomed(&txn);
        const kept = try self.keptName(&txn, storage_key);
        if (if (kept) |its| try findName(&txn, self.allocator, its, name) else null) |found| {
            self.allocator.free(found.key);
            try txn.commit();
            self.noteName(found.cache, name);
            return found.cache;
        }
        // 2.2-2.3. A new request response list, set at map[cacheName].
        var ids: Ids = .{ .txn = &txn };
        const cache = try ids.take();
        const order = try ids.take();
        try ids.keep();
        const key = try nameKey(self.allocator, kept orelse storage_key, order);
        defer self.allocator.free(key);
        const value = try self.allocator.alloc(u8, 8 + name.len);
        defer self.allocator.free(value);
        std.mem.writeInt(u64, value[0..8], cache, .big);
        @memcpy(value[8..], name);
        try txn.put(key, value);
        try txn.put(&keyOf(.known, .{cache}), &markOf(0));
        try txn.commit();
        self.know(cache, .{ .older = false, .marked = true });
        self.noteName(cache, name);
        return cache;
    }

    fn noteName(self: *Storage, cache: u64, name: []const u8) void {
        const slot = self.names.getOrPut(self.allocator, cache) catch return;
        if (slot.found_existing) return;
        slot.value_ptr.* = self.allocator.dupe(u8, name) catch {
            _ = self.names.swapRemove(cache);
            return;
        };
    }

    /// `entries` were found in `cache`.
    fn nameEntries(self: *Storage, allocator: Allocator, cache: u64, entries: []Entry) Allocator.Error!void {
        const name = self.names.get(cache) orelse return;
        for (entries) |*entry| entry.cache_name = try allocator.dupe(u8, name);
    }

    /// delete(cacheName) step 2.3.1: remove map[cacheName]; false when the
    /// map has no such cache. Its entries go now, or once no Cache object
    /// represents it.
    pub fn deleteCache(self: *Storage, browser: *platform.BrowserPlatform, storage_key: []const u8, name: []const u8) Error!bool {
        self.lock();
        defer self.unlock();
        var txn = try Txn.begin(browser, .write, self.allocator);
        errdefer txn.abort();
        const kept = try self.keptName(&txn, storage_key);
        const found = (if (kept) |its| try findName(&txn, self.allocator, its, name) else null) orelse {
            txn.end();
            return false;
        };
        defer self.allocator.free(found.key);
        try txn.delete(found.key);
        if (self.isHeld(found.cache)) {
            try self.doomed.ensureUnusedCapacity(self.allocator, 1);
            try txn.put(&keyOf(.doomed, .{found.cache}), "");
            self.doomed.appendAssumeCapacity(found.cache);
        } else {
            try self.deleteEntries(&txn, found.cache);
        }
        try txn.commit();
        return true;
    }

    /// keys() step 2.1: the map's names, in the order they were added. OWNED.
    pub fn cacheNames(self: *Storage, browser: *platform.BrowserPlatform, allocator: Allocator, storage_key: []const u8) Error![][]u8 {
        self.lock();
        defer self.unlock();
        var txn = try Txn.begin(browser, .read, self.allocator);
        defer txn.end();
        var names: std.ArrayListUnmanaged([]u8) = .empty;
        errdefer {
            for (names.items) |n| allocator.free(n);
            names.deinit(allocator);
        }
        const kept = (try self.keptName(&txn, storage_key)) orelse return names.toOwnedSlice(allocator);
        const prefix = try namePrefix(self.allocator, kept);
        defer self.allocator.free(prefix);
        var cursor = try txn.prefixCursor(prefix);
        defer cursor.close();
        while (try cursor.next(self.allocator)) |kv| {
            defer kv.free(self.allocator);
            if (kv.value.len < 8) return error.StoreFailed;
            try names.append(allocator, try allocator.dupe(u8, kv.value[8..]));
        }
        return names.toOwnedSlice(allocator);
    }

    /// The caches of `storage_key`'s map in order - the one named `name` alone,
    /// when a name is given. OWNED.
    fn cachesIn(self: *Storage, txn: *Txn, storage_key: []const u8, name: ?[]const u8) Error![]u64 {
        var list: std.ArrayListUnmanaged(u64) = .empty;
        errdefer list.deinit(self.allocator);
        const kept = (try self.keptName(txn, storage_key)) orelse return list.toOwnedSlice(self.allocator);
        const prefix = try namePrefix(self.allocator, kept);
        defer self.allocator.free(prefix);
        var cursor = try txn.prefixCursor(prefix);
        defer cursor.close();
        while (try cursor.next(self.allocator)) |kv| {
            defer kv.free(self.allocator);
            if (kv.value.len < 8) return error.StoreFailed;
            if (name) |only| if (!std.mem.eql(u8, kv.value[8..], only)) continue;
            const cache = std.mem.readInt(u64, kv.value[0..8], .big);
            try list.append(self.allocator, cache);
            self.noteName(cache, kv.value[8..]);
        }
        return list.toOwnedSlice(self.allocator);
    }

    // ------------------------------------------------------------------
    // A request response list (Cache, 5.4)
    // ------------------------------------------------------------------

    /// Query Cache with `query` and `options` over the cache `cache` - or,
    /// with no query, every entry of it (matchAll() and keys() with the
    /// request omitted). Copies, in list order, with every body. OWNED.
    pub fn query(self: *Storage, browser: *platform.BrowserPlatform, allocator: Allocator, cache: u64, request_query: ?Query, options: QueryOptions) Error![]Entry {
        return self.queryWith(browser, allocator, cache, request_query, options, .all);
    }

    /// `query`, with the bodies that are asked for.
    pub fn queryWith(self: *Storage, browser: *platform.BrowserPlatform, allocator: Allocator, cache: u64, request_query: ?Query, options: QueryOptions, bodies: Bodies) Error![]Entry {
        self.lock();
        defer self.unlock();
        var txn = try Txn.begin(browser, .read, self.allocator);
        defer txn.end();
        const list = try self.listOf(browser, &txn, cache);
        const entries = try queryIn(&txn, allocator, cache, request_query, options, bodies, list);
        errdefer records.freeEntries(allocator, entries);
        try self.nameEntries(allocator, cache, entries);
        return entries;
    }

    /// Query Cache over the caches of `storage_key`'s name to cache map, in
    /// order - over the one named `cache_name` alone, when it is given - until
    /// one has a match: its entries, or none. All of it one view of the store.
    /// OWNED.
    pub fn matchIn(self: *Storage, browser: *platform.BrowserPlatform, allocator: Allocator, storage_key: []const u8, cache_name: ?[]const u8, request_query: Query, options: QueryOptions, bodies: Bodies) Error![]Entry {
        self.lock();
        defer self.unlock();
        var txn = try Txn.begin(browser, .read, self.allocator);
        defer txn.end();
        const map = try self.cachesIn(&txn, storage_key, cache_name);
        defer self.allocator.free(map);
        for (map) |cache| {
            const list = try self.listOf(browser, &txn, cache);
            const entries = try queryIn(&txn, allocator, cache, request_query, options, bodies, list);
            errdefer records.freeEntries(allocator, entries);
            if (entries.len != 0) {
                try self.nameEntries(allocator, cache, entries);
                return entries;
            }
            allocator.free(entries);
        }
        return allocator.alloc(Entry, 0);
    }

    fn know(self: *Storage, cache: u64, list: List) void {
        // Not kept: the store is asked again.
        self.lists.put(self.allocator, cache, list) catch {};
    }

    /// How the entries of `cache` are found, in `txn`, a read transaction. What an
    /// older version put since the last time comes into the index now, for which
    /// `txn` begins anew. Nobody else writes to the profile while this Browser has
    /// it, so a cache is looked at once.
    fn listOf(self: *Storage, browser: *platform.BrowserPlatform, txn: *Txn, cache: u64) Error!List {
        if (self.lists.get(cache)) |list| return list;
        // A cache with no such entry gets no mark here - it may be one that is no
        // more - but with its first put (`batch`).
        var list: List = .{ .older = false, .marked = false };
        if (try txn.firstFrom(.older_entry, cache, 0)) |first| {
            const until = try txn.marked(cache);
            list = .{ .older = true, .marked = true };
            if (try txn.firstFrom(.older_entry, cache, until) != null) {
                txn.end();
                const taken = self.takeIn(browser, cache, until, first < until);
                txn.* = try Txn.begin(browser, .read, self.allocator);
                list = taken catch |err| switch (err) {
                    error.OutOfMemory => return err,
                    // A disk that is full: the whole list is walked, as that
                    // version did.
                    else => {
                        log.warn("what an older version put into a cache is not in its index yet ({s}): each of its entries is read", .{@errorName(err)});
                        return .{ .by_url = false, .older = true, .marked = false };
                    },
                };
            }
        }
        self.know(cache, list);
        return list;
    }

    /// Takes into the index of `cache` what an older version put there, from
    /// `until` on. `older`: it has some before that too.
    fn takeIn(self: *Storage, browser: *platform.BrowserPlatform, cache: u64, until: u64, older: bool) Error!List {
        const allocator = self.allocator;
        var txn = try Txn.begin(browser, .write, allocator);
        errdefer txn.abort();
        const Put = struct { seq: u64, apart: bool, entry: Entry };
        var puts: std.ArrayListUnmanaged(Put) = .empty;
        defer {
            for (puts.items) |*put| put.entry.deinit(allocator);
            puts.deinit(allocator);
        }
        {
            var cursor = try txn.entriesFrom(.older_entry, cache, until);
            defer cursor.close();
            while (try cursor.next(allocator)) |kv| {
                defer kv.free(allocator);
                var entry = try decoded(allocator, kv.value, .leave);
                errdefer entry.deinit(allocator);
                try puts.append(allocator, .{ .seq = try seqOf(kv.key), .apart = kv.value[0] == form_apart, .entry = entry });
            }
        }
        var list: List = .{ .older = older, .marked = true };
        const ours = try txn.firstFrom(.entry, cache, 0) != null;
        for (puts.items) |*put| {
            // That version did not see what this one had put, so its put left it
            // there: Batch Cache Operations 4.2.6.6-7 for it now.
            if (ours) {
                var found = try find(&txn, allocator, cache, Query.of(&put.entry.request), .{}, .{ .older = false, .marked = true });
                defer found.deinit(allocator);
                for (found.items) |*item| if (item.seq < put.seq) try item.delete(&txn, cache);
            }
            // The nightlies of December 26 and 27, 2026 put records of this form
            // under the older key, where 0.1.0 fails at them.
            if (put.apart) {
                const bytes = try records.encode(allocator, &put.entry);
                defer allocator.free(bytes);
                try txn.put(&keyOf(.entry, .{ cache, put.seq }), bytes);
                try txn.delete(&keyOf(.older_entry, .{ cache, put.seq }));
            } else list.older = true;
            try txn.put(&placeKey(cache, put.entry.request.url, put.seq), "");
        }
        // Their index: one that comes back makes it anew where there is none.
        try txn.deleteRange(&keyOf(.older_place, .{cache}), &keyOf(.older_place, .{cache + 1}));
        try txn.delete(&keyOf(.older_indexed, .{cache}));
        if (puts.items.len > 0) try txn.put(&keyOf(.known, .{cache}), &markOf(puts.items[puts.items.len - 1].seq + 1));
        try txn.commit();
        return list;
    }

    /// Handle Fetch step 13.3.3.6-7, a router rule's cache source: for each
    /// cacheName -> cache of `storage_key`'s name to cache map, in order -
    /// only the one named `cache_name` when the source names one (7.1) -
    /// Query Cache with `request_query` and a new CacheQueryOptions (7.2);
    /// the first entry the first cache with a match gives (7.4.1) - a cache
    /// with none passes the walk on, as the browsers do (7.3, below). Null:
    /// the network (8). OWNED.
    pub fn routerMatch(self: *Storage, browser: *platform.BrowserPlatform, allocator: Allocator, storage_key: []const u8, cache_name: ?[]const u8, request_query: Query) Error!?Entry {
        // 6-7.2. The storage key's name to cache map, the caches in it that the
        // source names (7.1), and Query Cache in each.
        //
        // 7.3 reads "If requestResponses is an empty list, return
        // timingInfo": the network, from the first cache that lacks the
        // request, whatever the caches after it hold. The browsers that
        // ship static routing look on, to the first cache that has a
        // match, and so does Crane (golden rule 2: no newer spec; the two
        // shipping browsers agree against the text; integrator ruling
        // 2026-11-05):
        // - Chromium: ServiceWorkerCacheStorageMatcher::Run asks Cache
        //   Storage's Match with MultiCacheQueryOptions and no cache name -
        //   CacheStorage::MatchAllCachesImpl/MatchAllCachesDidMatchAll:
        //   every cache in order, a not-found one skipped, the first match;
        // - WebKit (Safari 27): CacheStorageManager::query with an empty
        //   name, queryCaches: a cache with no match goes on to index + 1;
        // - Firefox does not ship addRoutes (bug 1855580).
        // The spec's editors describe the source so too (w3c/ServiceWorker
        // #1797: "cache" matches against all cache storages); spec issue
        // w3c/ServiceWorker#1853 asks for 7.3 to continue. A named
        // source reaches only its own cache (7.1), as Chromium's MatchCache
        // does, so it still ends at that cache's empty list (8).
        // A literal 7.3 made a cache another page had left behind - first
        // in the map - hide the one the rule's worker filled (lane flaky5:
        // generation 203's static-router-no-fetch-handler loss, after
        // resource-timing-cross-origin-server-timing's "test-cache").
        const entries = try self.matchIn(browser, allocator, storage_key, cache_name, request_query, .{}, .first);
        defer allocator.free(entries);
        // 8.
        if (entries.len == 0) return null;
        // 7.4.1. The first one.
        for (entries[1..]) |*entry| entry.deinit(allocator);
        return entries[0];
    }

    /// Batch Cache Operations on the cache `cache`: atomic - an error leaves
    /// it as it was. The number of entries the delete operations removed
    /// (what delete() resolves with: true when some were).
    pub fn batch(self: *Storage, browser: *platform.BrowserPlatform, cache: u64, operations: []const Operation) Error!usize {
        self.lock();
        defer self.unlock();
        const allocator = self.allocator;
        const list = self.lists.get(cache) orelse list: {
            var view = try Txn.begin(browser, .read, allocator);
            defer view.end();
            break :list try self.listOf(browser, &view, cache);
        };
        // 1-2. cache, and its backup: the transaction's.
        var txn = try Txn.begin(browser, .write, allocator);
        errdefer txn.abort();
        try self.purgeDoomed(&txn);
        var ids: Ids = .{ .txn = &txn };
        // 3. addedItems: the entries whose place in the list is this or later.
        var added: ?u64 = null;
        var removed: usize = 0;
        for (operations) |operation| {
            // 4.2.1-2. Types (delete with a response).
            if (operation.kind == .delete and operation.response != null) return error.TypeError;
            // What Query Cache finds, for 4.2.3 and for 4.2.5 or 4.2.6.6: a put
            // has no options (4.2.6.5), so both ask the same.
            var found = try find(&txn, allocator, cache, Query.of(operation.request), operation.options orelse .{}, list);
            defer found.deinit(allocator);
            // 4.2.3. Query Cache with the request and options over
            // addedItems: not empty - InvalidStateError.
            if (added) |first| for (found.items) |item| if (item.seq >= first) return error.InvalidStateError;
            switch (operation.kind) {
                // 4.2.5. Delete what Query Cache finds.
                .delete => {
                    for (found.items) |*item| try item.delete(&txn, cache);
                    removed += found.items.len;
                },
                .put => {
                    // 4.2.6.1. A put with no response.
                    const response = operation.response orelse return error.TypeError;
                    // 4.2.6.3-4. An http(s) URL, GET.
                    if (!isHttpScheme(operation.request.url)) return error.TypeError;
                    if (!std.mem.eql(u8, operation.request.method, "GET")) return error.TypeError;
                    // 4.2.6.5. Options must be null.
                    if (operation.options != null) return error.TypeError;
                    // 4.2.6.6-7. Remove what Query Cache finds for the
                    // request, default options.
                    for (found.items) |*item| try item.delete(&txn, cache);
                    // 4.2.6.8. Append the request/response to the cache.
                    // 4.2.6.9. A write over the quota: QuotaExceededError.
                    const seq = try ids.take();
                    const entry: Entry = .{ .request = operation.request.*, .response = response.* };
                    const bytes = try records.encode(allocator, &entry);
                    defer allocator.free(bytes);
                    try txn.put(&keyOf(.entry, .{ cache, seq }), bytes);
                    if (response.body) |body| try txn.put(&keyOf(.body, .{ cache, seq }), body);
                    try txn.put(&placeKey(cache, operation.request.url, seq), "");
                    // 4.2.6.10. addedItems.
                    if (added == null) added = seq;
                },
            }
        }
        // This Browser's first put into a cache that it did not make.
        const unmarked = added != null and !list.marked;
        if (unmarked) try txn.put(&keyOf(.known, .{cache}), &markOf(0));
        try ids.keep();
        try txn.commit();
        if (unmarked and list.by_url) self.know(cache, .{ .older = list.older, .marked = true });
        return removed;
    }

    /// Remove the entries of deleted caches no Cache object represents
    /// any more. Locked, in a write transaction.
    fn purgeDoomed(self: *Storage, txn: *Txn) Error!void {
        var i: usize = 0;
        while (i < self.doomed.items.len) {
            const cache = self.doomed.items[i];
            if (self.isHeld(cache)) {
                i += 1;
                continue;
            }
            try self.deleteEntries(txn, cache);
            try txn.delete(&keyOf(.doomed, .{cache}));
            _ = self.doomed.swapRemove(i);
        }
    }

    /// How many bytes the store has of the caches in the map of `storage_key` (Storage 6 "storage usage"): their names, and the
    /// requests and responses as they are kept.
    pub fn usage(self: *Storage, browser: *platform.BrowserPlatform, storage_key: []const u8) Error!u64 {
        self.lock();
        defer self.unlock();
        var txn = (try Txn.beginExisting(browser, .read, self.allocator)) orelse return 0;
        defer txn.end();
        const kept = (try self.keptName(&txn, storage_key)) orelse return 0;
        const prefix = try namePrefix(self.allocator, kept);
        defer self.allocator.free(prefix);
        var total: u64 = 0;
        var cursor = try txn.prefixCursor(prefix);
        defer cursor.close();
        while (try cursor.next(self.allocator)) |kv| {
            defer kv.free(self.allocator);
            if (kv.value.len < 8) return error.StoreFailed;
            total += kv.key.len + kv.value.len;
            const cache = std.mem.readInt(u64, kv.value[0..8], .big);
            inline for (.{ Tag.entry, Tag.body, Tag.place, Tag.older_entry, Tag.older_place }) |tag| {
                total += try txn.sizeOf(&keyOf(tag, .{cache}), &keyOf(tag, .{cache + 1}));
            }
        }
        return total;
    }

    /// Whether the storage of `storage_key` is to be kept for good: its default bucket's mode is "persistent" (Storage 4.5).
    pub fn isPersistent(self: *Storage, browser: *platform.BrowserPlatform, storage_key: []const u8) Error!bool {
        self.lock();
        defer self.unlock();
        var txn = (try Txn.beginExisting(browser, .read, self.allocator)) orelse return false;
        defer txn.end();
        const key = try persistentKey(self.allocator, storage_key);
        defer self.allocator.free(key);
        return txn.has(key);
    }

    /// It is, from now on.
    pub fn makePersistent(self: *Storage, browser: *platform.BrowserPlatform, storage_key: []const u8) Error!void {
        self.lock();
        defer self.unlock();
        const key = try persistentKey(self.allocator, storage_key);
        defer self.allocator.free(key);
        var txn = try Txn.begin(browser, .write, self.allocator);
        errdefer txn.abort();
        try txn.put(key, "");
        try txn.commit();
    }

    fn persistentKey(allocator: Allocator, storage_key: []const u8) Allocator.Error![]u8 {
        return std.mem.concat(allocator, u8, &.{ &.{@backingInt(Tag.persistent)}, storage_key });
    }

    /// Clear Site Data 4.2.5 step 6 for `storage_key`, serialized: each of its
    /// caches is deleted, as delete() deletes one - the Cache objects of a
    /// page that has it open go on with what they had. On the Browser's
    /// storage sequence where it has one, ahead of whatever a page asks for
    /// next; else here. Any thread. `with_mode`: all of the site's storage goes, and what
    /// it puts there from now on is kept as anybody's.
    pub fn clear(self: *Storage, browser: *platform.BrowserPlatform, storage_key: []const u8, with_mode: bool) void {
        const sequence = self.sequence orelse return self.clearNow(browser, storage_key, with_mode);
        const allocator = self.allocator;
        const job = allocator.create(ClearJob) catch return self.clearNow(browser, storage_key, with_mode);
        const key = allocator.dupe(u8, storage_key) catch {
            allocator.destroy(job);
            return self.clearNow(browser, storage_key, with_mode);
        };
        job.* = .{ .storage = self, .browser = browser, .storage_key = key, .with_mode = with_mode };
        sequence.post(&job.job);
    }

    /// `clear`, on the storage sequence.
    const ClearJob = struct {
        job: storage_mod.sequence.Job = .{ .run = run, .drop = drop },
        storage: *Storage,
        browser: *platform.BrowserPlatform,
        /// OWNED.
        storage_key: []u8,
        with_mode: bool,

        fn run(job: *storage_mod.sequence.Job) void {
            const self: *ClearJob = @fieldParentPtr("job", job);
            self.storage.clearNow(self.browser, self.storage_key, self.with_mode);
            drop(job);
        }

        fn drop(job: *storage_mod.sequence.Job) void {
            const self: *ClearJob = @fieldParentPtr("job", job);
            const allocator = self.storage.allocator;
            allocator.free(self.storage_key);
            allocator.destroy(self);
        }
    };

    fn clearNow(self: *Storage, browser: *platform.BrowserPlatform, storage_key: []const u8, with_mode: bool) void {
        self.deleteCaches(browser, storage_key, with_mode) catch |err| {
            log.err("a storage key's caches could not be cleared ({s})", .{@errorName(err)});
        };
    }

    fn deleteCaches(self: *Storage, browser: *platform.BrowserPlatform, storage_key: []const u8, with_mode: bool) Error!void {
        self.lock();
        defer self.unlock();
        var txn = (try Txn.beginExisting(browser, .write, self.allocator)) orelse return;
        errdefer txn.abort();
        if (with_mode) {
            const mode = try persistentKey(self.allocator, storage_key);
            defer self.allocator.free(mode);
            try txn.delete(mode);
        }
        const kept = (try self.keptName(&txn, storage_key)) orelse return txn.commit();
        const prefix = try namePrefix(self.allocator, kept);
        defer self.allocator.free(prefix);
        var found: std.ArrayListUnmanaged(FoundName) = .empty;
        defer {
            for (found.items) |name| self.allocator.free(name.key);
            found.deinit(self.allocator);
        }
        {
            var cursor = try txn.prefixCursor(prefix);
            defer cursor.close();
            while (try cursor.next(self.allocator)) |kv| {
                defer self.allocator.free(kv.value_owned);
                errdefer self.allocator.free(kv.key_owned);
                if (kv.value.len < 8) return error.StoreFailed;
                try found.append(self.allocator, .{ .key = kv.key_owned, .cache = std.mem.readInt(u64, kv.value[0..8], .big) });
            }
        }
        try self.doomed.ensureUnusedCapacity(self.allocator, found.items.len);
        for (found.items) |name| {
            try txn.delete(name.key);
            if (self.isHeld(name.cache)) try txn.put(&keyOf(.doomed, .{name.cache}), "") else try self.deleteEntries(&txn, name.cache);
        }
        try txn.commit();
        for (found.items) |name| if (self.isHeld(name.cache)) self.doomed.appendAssumeCapacity(name.cache);
    }

    /// The Browser has a profile directory: its Cache Storage operations run
    /// on `sequence` from now on, and the first of them purges what earlier
    /// Browsers on the profile left (`purgeEarlierBrowsers`). The Browser's
    /// start (src/browser/profile_stores.zig), before any realm.
    pub fn attachProfile(self: *Storage, browser: *platform.BrowserPlatform, sequence: *storage_mod.StorageSequence) Allocator.Error!void {
        const job = try self.allocator.create(PurgeJob);
        job.* = .{ .storage = self, .browser = browser };
        self.sequence = sequence;
        sequence.post(&job.job);
    }

    /// `purgeEarlierBrowsers`, on the storage sequence.
    const PurgeJob = struct {
        job: storage_mod.sequence.Job = .{ .run = run, .drop = drop },
        storage: *Storage,
        browser: *platform.BrowserPlatform,

        fn run(job: *storage_mod.sequence.Job) void {
            const self: *PurgeJob = @fieldParentPtr("job", job);
            const owner = self.storage;
            const browser = self.browser;
            owner.allocator.destroy(self);
            owner.purgeEarlierBrowsers(browser) catch |err| {
                log.err("the profile's deleted caches could not be purged ({s})", .{@errorName(err)});
            };
        }

        fn drop(job: *storage_mod.sequence.Job) void {
            const self: *PurgeJob = @fieldParentPtr("job", job);
            self.storage.allocator.destroy(self);
        }
    };

    /// The caches earlier Browsers on this profile deleted while Cache
    /// objects held them, and ended with: their entries and marks go. The
    /// Browser's start, before any realm - nothing of this Browser holds
    /// them; on the storage sequence (`attachProfile`).
    pub fn purgeEarlierBrowsers(self: *Storage, browser: *platform.BrowserPlatform) Error!void {
        self.lock();
        defer self.unlock();
        // A profile with no Cache Storage has nothing to purge, and its store
        // is not made here - the first operation makes it. Chrome deletes the
        // caches no index names when it loads the index, at the first Cache
        // Storage operation (legacy_cache_storage.cc, SimpleCacheLoader::
        // LoadIndex), not at start; making the store here - a file, its WAL
        // and its table, each synced - ran 11.6-13.2 s on the storage
        // sequence under write load, ahead of every job behind it (queue 195).
        const existing = platform.openStore(browser, platform.Str.from(store_name), .{ .create = false }) catch |err| switch (err) {
            error.NotFound => return,
            else => return storeError(err),
        };
        platform.closeStore(existing);
        var txn = try Txn.begin(browser, .write, self.allocator);
        errdefer txn.abort();
        var marked: std.ArrayListUnmanaged(u64) = .empty;
        defer marked.deinit(self.allocator);
        {
            var cursor = try txn.prefixCursor(&keyOf(.doomed, .{}));
            defer cursor.close();
            while (try cursor.next(self.allocator)) |kv| {
                defer kv.free(self.allocator);
                if (kv.key.len != 9) return error.StoreFailed;
                try marked.append(self.allocator, std.mem.readInt(u64, kv.key[1..9], .big));
            }
        }
        for (marked.items) |cache| {
            try self.deleteEntries(&txn, cache);
            try txn.delete(&keyOf(.doomed, .{cache}));
        }
        // An older version that deleted a cache took its name and the entries that
        // it knew of. What it did not know of is of no cache any more.
        var lost: std.ArrayListUnmanaged(u64) = .empty;
        defer lost.deinit(self.allocator);
        var named: std.AutoHashMapUnmanaged(u64, void) = .empty;
        defer named.deinit(self.allocator);
        {
            var cursor = try txn.prefixCursor(&keyOf(.name, .{}));
            defer cursor.close();
            while (try cursor.next(self.allocator)) |kv| {
                defer kv.free(self.allocator);
                if (kv.value.len < 8) return error.StoreFailed;
                try named.put(self.allocator, std.mem.readInt(u64, kv.value[0..8], .big), {});
            }
        }
        for ([_]Tag{ .known, .older_indexed }) |tag| {
            var cursor = try txn.prefixCursor(&keyOf(tag, .{}));
            defer cursor.close();
            while (try cursor.next(self.allocator)) |kv| {
                defer kv.free(self.allocator);
                if (kv.key.len != 9) return error.StoreFailed;
                const cache = std.mem.readInt(u64, kv.key[1..9], .big);
                if (!named.contains(cache)) try lost.append(self.allocator, cache);
            }
        }
        for (lost.items) |cache| try self.deleteEntries(&txn, cache);
        try txn.commit();
    }

    /// Everything that the store keeps of `cache`.
    fn deleteEntries(self: *Storage, txn: *Txn, cache: u64) Error!void {
        _ = self.lists.swapRemove(cache);
        if (self.names.fetchSwapRemove(cache)) |name| self.allocator.free(name.value);
        inline for (.{ Tag.entry, Tag.body, Tag.place, Tag.older_entry, Tag.older_place }) |tag| {
            try txn.deleteRange(&keyOf(tag, .{cache}), &keyOf(tag, .{cache + 1}));
        }
        inline for (.{ Tag.known, Tag.older_indexed }) |tag| try txn.delete(&keyOf(tag, .{cache}));
    }
};

/// The first byte of a key: what it is of.
const Tag = enum(u8) {
    next_id = 0x00,
    name = 0x01,
    doomed = 0x03,
    body = 0x04,
    entry = 0x07,
    place = 0x08,
    known = 0x09,
    persistent = 0x0A,
    /// Those that an older version writes and this one does not.
    older_entry = 0x02,
    older_place = 0x05,
    older_indexed = 0x06,
};

/// The form of a record, its first byte, that has the body of its response apart
/// (records.zig).
const form_apart = 3;

/// What a Browser knows of the list of a cache.
const List = struct {
    /// Its entries can be found by their URLs.
    by_url: bool = true,
    /// It has entries that an older version put.
    older: bool,
    /// The store has its mark (`Tag.known`), by which the next start finds what an
    /// older version leaves of a cache that it deletes.
    marked: bool,
};

/// The value of a cache's mark: the index has each older entry before `until`.
fn markOf(until: u64) [8]u8 {
    var bytes: [8]u8 = undefined;
    std.mem.writeInt(u64, &bytes, until, .big);
    return bytes;
}

/// A key made of a tag and numbers, or, with fewer numbers, what the keys of a
/// kind start with.
fn keyOf(tag: Tag, numbers: anytype) [1 + 8 * numbers.len]u8 {
    var key: [1 + 8 * numbers.len]u8 = undefined;
    key[0] = @backingInt(tag);
    inline for (numbers, 0..) |number, i| std.mem.writeInt(u64, key[1 + 8 * i ..][0..8], number, .big);
    return key;
}

/// Where the entries of a URL are in a cache's index: at the hash of the URL
/// without its query and fragment, then at the hash of its query, so that
/// ignoreSearch asks with the first alone. The URLs themselves are compared
/// when an entry is read, so two that share a hash are not taken for one.
/// Firefox's index has these two columns (entries_request_match_index).
const Place = struct {
    path: u64,
    query: u64,

    fn of(url: []const u8) Place {
        const path = comparableUrl(url, true);
        return .{ .path = hash(path), .query = hash(comparableUrl(url, false)[path.len..]) };
    }

    /// XXH64: the values are on disk, and its specification does not change.
    fn hash(bytes: []const u8) u64 {
        return std.hash.XxHash64.hash(0, bytes);
    }
};

/// The index's key of the entry `seq`, whose request has `url`.
fn placeKey(cache: u64, url: []const u8, seq: u64) [33]u8 {
    const place = Place.of(url);
    return keyOf(.place, .{ cache, place.path, place.query, seq });
}

/// The entry that a key ends with.
fn seqOf(key: []const u8) Error!u64 {
    if (key.len < 17) return error.StoreFailed;
    return std.mem.readInt(u64, key[key.len - 8 ..][0..8], .big);
}

/// The entry of a record. OWNED.
fn decoded(allocator: Allocator, bytes: []const u8, inline_body: records.InlineBody) Error!Entry {
    return records.decode(allocator, bytes, inline_body) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.Corrupt => error.StoreFailed,
    };
}

/// The records of a cache that Query Cache has to look at, in list order: with
/// a query and an index, those whose request has the URL; else every one.
const Candidates = struct {
    txn: *Txn,
    allocator: Allocator,
    cache: u64,
    list: List,
    /// Every record: this version's and an older one's, each in list order, and
    /// the next of each.
    whole: bool = false,
    walks: [2]?Cursor = .{ null, null },
    heads: [2]?KeyValue = .{ null, null },
    /// The ones that the index gave, and the next of them. OWNED.
    seqs: []u64 = &.{},
    at: usize = 0,

    const kinds = [2]Tag{ .entry, .older_entry };

    const Record = struct {
        seq: u64,
        tag: Tag,
        /// OWNED by the candidates' allocator.
        bytes: []u8,
    };

    fn of(txn: *Txn, allocator: Allocator, cache: u64, request_query: ?Query, options: QueryOptions, list: List) Error!Candidates {
        var self: Candidates = .{ .txn = txn, .allocator = allocator, .cache = cache, .list = list };
        const asked = if (list.by_url) request_query else null;
        const q = asked orelse {
            self.whole = true;
            errdefer self.end();
            self.walks[0] = try txn.prefixCursor(&keyOf(.entry, .{cache}));
            if (list.older) self.walks[1] = try txn.prefixCursor(&keyOf(.older_entry, .{cache}));
            return self;
        };
        const place = Place.of(q.url);
        var seqs: std.ArrayListUnmanaged(u64) = .empty;
        errdefer seqs.deinit(allocator);
        var cursor = if (options.ignore_search)
            try txn.prefixCursor(&keyOf(.place, .{ cache, place.path }))
        else
            try txn.prefixCursor(&keyOf(.place, .{ cache, place.path, place.query }));
        defer cursor.close();
        while (try cursor.next(allocator)) |kv| {
            defer kv.free(allocator);
            try seqs.append(allocator, try seqOf(kv.key));
        }
        // The index has the URLs of one path by their queries.
        if (options.ignore_search) sorting.unstable(u64, seqs.items, {}, std.sort.asc(u64));
        self.seqs = try seqs.toOwnedSlice(allocator);
        return self;
    }

    fn next(self: *Candidates) Error!?Record {
        if (self.whole) return self.nextOfAll();
        while (self.at < self.seqs.len) {
            const seq = self.seqs[self.at];
            self.at += 1;
            for (kinds[0..if (self.list.older) 2 else 1]) |tag| {
                const bytes = (try self.txn.getWith(self.allocator, &keyOf(tag, .{ self.cache, seq }))) orelse continue;
                return .{ .seq = seq, .tag = tag, .bytes = bytes };
            }
            // An older version took it out, and knows nothing of the index.
        }
        return null;
    }

    /// The one that comes first in the list.
    fn nextOfAll(self: *Candidates) Error!?Record {
        var first: ?usize = null;
        for (&self.walks, &self.heads, 0..) |*walk, *head, i| {
            if (head.* == null) if (walk.*) |*cursor| {
                head.* = try cursor.next(self.allocator);
            };
            const kv = head.* orelse continue;
            if (first) |other| if (try seqOf(self.heads[other].?.key) < try seqOf(kv.key)) continue;
            first = i;
        }
        const i = first orelse return null;
        const kv = self.heads[i].?;
        const seq = try seqOf(kv.key);
        self.heads[i] = null;
        self.allocator.free(kv.key_owned);
        return .{ .seq = seq, .tag = kinds[i], .bytes = kv.value_owned };
    }

    fn end(self: *Candidates) void {
        for (&self.walks, &self.heads) |*walk, *head| {
            if (walk.*) |*cursor| cursor.close();
            if (head.*) |kv| kv.free(self.allocator);
        }
        self.allocator.free(self.seqs);
    }
};

fn queryIn(txn: *Txn, allocator: Allocator, cache: u64, request_query: ?Query, options: QueryOptions, bodies: Bodies, list: List) Error![]Entry {
    var candidates = try Candidates.of(txn, allocator, cache, request_query, options, list);
    defer candidates.end();
    var result: std.ArrayListUnmanaged(Entry) = .empty;
    errdefer {
        for (result.items) |*entry| entry.deinit(allocator);
        result.deinit(allocator);
    }
    while (try candidates.next()) |record| {
        defer allocator.free(record.bytes);
        const with_body = switch (bodies) {
            .all => true,
            .first => result.items.len == 0,
            .none => false,
        };
        var entry = try decoded(allocator, record.bytes, if (with_body) .read else .leave);
        errdefer entry.deinit(allocator);
        if (request_query) |q| if (!try requestMatchesCachedItem(allocator, q, &entry.request, &entry.response, options)) {
            entry.deinit(allocator);
            continue;
        };
        if (with_body and entry.response.body_unread) {
            entry.response.body = (try txn.getWith(allocator, &keyOf(.body, .{ cache, record.seq }))) orelse return error.StoreFailed;
            entry.response.body_unread = false;
        }
        try result.append(allocator, entry);
    }
    return result.toOwnedSlice(allocator);
}

/// An entry that a batch's operation matches.
const Found = struct {
    seq: u64,
    tag: Tag,
    place_key: [33]u8,

    fn delete(self: *const Found, txn: *Txn, cache: u64) Error!void {
        try txn.delete(&keyOf(self.tag, .{ cache, self.seq }));
        try txn.delete(&keyOf(.body, .{ cache, self.seq }));
        try txn.delete(&self.place_key);
    }
};

/// Query Cache in the view of `txn`, for what a batch does with the entries.
/// OWNED.
fn find(txn: *Txn, allocator: Allocator, cache: u64, request_query: Query, options: QueryOptions, list: List) Error!std.ArrayListUnmanaged(Found) {
    var candidates = try Candidates.of(txn, allocator, cache, request_query, options, list);
    defer candidates.end();
    var found: std.ArrayListUnmanaged(Found) = .empty;
    errdefer found.deinit(allocator);
    while (try candidates.next()) |record| {
        defer allocator.free(record.bytes);
        var entry = try decoded(allocator, record.bytes, .leave);
        defer entry.deinit(allocator);
        if (!try requestMatchesCachedItem(allocator, request_query, &entry.request, &entry.response, options)) continue;
        try found.append(allocator, .{ .seq = record.seq, .tag = record.tag, .place_key = placeKey(cache, entry.request.url, record.seq) });
    }
    return found;
}

const FoundName = struct { cache: u64, key: []u8 };

/// The map entry of `storage_key` named `name`, if any. OWNED key.
fn findName(txn: *Txn, allocator: Allocator, storage_key: []const u8, name: []const u8) Error!?FoundName {
    const prefix = try namePrefix(allocator, storage_key);
    defer allocator.free(prefix);
    var cursor = try txn.prefixCursor(prefix);
    defer cursor.close();
    while (try cursor.next(allocator)) |kv| {
        if (kv.value.len >= 8 and std.mem.eql(u8, kv.value[8..], name)) {
            const cache = std.mem.readInt(u64, kv.value[0..8], .big);
            allocator.free(kv.value_owned);
            return .{ .cache = cache, .key = kv.key_owned };
        }
        kv.free(allocator);
    }
    return null;
}

fn namePrefix(allocator: Allocator, storage_key: []const u8) Allocator.Error![]u8 {
    const prefix = try allocator.alloc(u8, storage_key.len + 2);
    prefix[0] = 0x01;
    @memcpy(prefix[1 .. 1 + storage_key.len], storage_key);
    prefix[prefix.len - 1] = 0x00;
    return prefix;
}

fn nameKey(allocator: Allocator, storage_key: []const u8, order: u64) Allocator.Error![]u8 {
    const key = try allocator.alloc(u8, storage_key.len + 2 + 8);
    key[0] = 0x01;
    @memcpy(key[1 .. 1 + storage_key.len], storage_key);
    key[1 + storage_key.len] = 0x00;
    std.mem.writeInt(u64, key[key.len - 8 ..][0..8], order, .big);
    return key;
}

/// The store's ids, in a write transaction: each larger than all before it.
const Ids = struct {
    txn: *Txn,
    /// Null until one is taken.
    next: ?u64 = null,

    fn take(self: *Ids) Error!u64 {
        const id = self.next orelse blk: {
            const bytes = (try self.txn.get(&keyOf(.next_id, .{}))) orelse break :blk 1;
            defer self.txn.allocator.free(bytes);
            if (bytes.len != 8) return error.StoreFailed;
            break :blk std.mem.readInt(u64, bytes[0..8], .big);
        };
        self.next = id + 1;
        return id;
    }

    /// Before the commit: the next transaction goes on from here.
    fn keep(self: *const Ids) Error!void {
        const next = self.next orelse return;
        var bytes: [8]u8 = undefined;
        std.mem.writeInt(u64, &bytes, next, .big);
        try self.txn.put(&keyOf(.next_id, .{}), &bytes);
    }
};

fn isHttpScheme(url: []const u8) bool {
    return std.ascii.startsWithIgnoreCase(url, "http:") or std.ascii.startsWithIgnoreCase(url, "https:");
}

// ============================================================================
// Request Matches Cached Item
// ============================================================================

/// Request Matches Cached Item: whether the cached `request` (with its
/// `response`) matches `request_query` under `options`.
pub fn requestMatchesCachedItem(allocator: Allocator, request_query: Query, request: *const StoredRequest, response: ?*const StoredResponse, options: QueryOptions) Allocator.Error!bool {
    // 1. A cached request whose method is not GET matches only with
    // ignoreMethod.
    if (!options.ignore_method and !std.mem.eql(u8, request.method, "GET")) return false;
    // 2-5. The URLs, equal with the exclude fragment flag - and with their
    // queries empty under ignoreSearch.
    if (!std.mem.eql(u8, comparableUrl(request_query.url, options.ignore_search), comparableUrl(request.url, options.ignore_search))) return false;
    // 6. No response, ignoreVary, or no Vary header: a match.
    const cached_response = response orelse return true;
    if (options.ignore_vary) return true;
    // An opaque response's header list is empty: no Vary (its record keeps
    // the internal response's headers, which the spec's stored response,
    // the filtered one, does not show).
    if (cached_response.hidesHeaders()) return true;
    const vary = (try cached_response.header(allocator, "Vary")) orelse return true;
    defer allocator.free(vary);
    // 7-8. Each field-value: "*" never matches; otherwise the combined
    // values of that header in both requests must be the same.
    var fields = std.mem.splitScalar(u8, vary, ',');
    while (fields.next()) |raw| {
        const field = std.mem.trim(u8, raw, " \t");
        if (field.len == 0) continue;
        if (std.mem.eql(u8, field, "*")) return false;
        const cached = try records.combinedValue(allocator, request.headers, field);
        defer if (cached) |v| allocator.free(v);
        const queried = try records.combinedValue(allocator, request_query.headers, field);
        defer if (queried) |v| allocator.free(v);
        if (cached == null and queried == null) continue;
        if (cached == null or queried == null) return false;
        if (!std.mem.eql(u8, cached.?, queried.?)) return false;
    }
    // 9.
    return true;
}

/// `url` with its fragment excluded, and its query too when `ignore_search`
/// (step 4 sets both queries to the empty string: they compare equal either
/// way).
fn comparableUrl(url: []const u8, ignore_search: bool) []const u8 {
    const without_fragment = if (std.mem.indexOfScalar(u8, url, '#')) |i| url[0..i] else url;
    if (!ignore_search) return without_fragment;
    return if (std.mem.indexOfScalar(u8, without_fragment, '?')) |i| without_fragment[0..i] else without_fragment;
}

// ============================================================================
// The store, one transaction at a time
// ============================================================================

const KeyValue = struct {
    key: []const u8,
    value: []const u8,
    key_owned: []u8,
    value_owned: []u8,

    fn free(self: KeyValue, allocator: Allocator) void {
        allocator.free(self.key_owned);
        allocator.free(self.value_owned);
    }
};

const Txn = struct {
    store: *platform.Store,
    txn: *platform.StoreTransaction,
    allocator: Allocator,
    /// The transaction has ended (committed or aborted).
    done: bool = false,
    closed: bool = false,

    fn begin(browser: *platform.BrowserPlatform, mode: platform.TransactionMode, allocator: Allocator) Error!Txn {
        const store = platform.openStore(browser, platform.Str.from(store_name), .{}) catch |err| return storeError(err);
        errdefer platform.closeStore(store);
        const txn = platform.beginTransaction(store, mode) catch |err| return storeError(err);
        return .{ .store = store, .txn = txn, .allocator = allocator };
    }

    /// `begin` where something was kept once; null, and no store is made, where nothing was.
    fn beginExisting(browser: *platform.BrowserPlatform, mode: platform.TransactionMode, allocator: Allocator) Error!?Txn {
        const existing = platform.openStore(browser, platform.Str.from(store_name), .{ .create = false }) catch |err| switch (err) {
            error.NotFound => return null,
            else => return storeError(err),
        };
        platform.closeStore(existing);
        return try begin(browser, mode, allocator);
    }

    /// The bytes of the keys from `lower` until `upper`, and of their values.
    fn sizeOf(self: *Txn, lower: []const u8, upper: []const u8) Error!u64 {
        return platform.storeSize(self.txn, .{
            .lower = platform.Bytes.from(lower),
            .upper = platform.Bytes.from(upper),
            .has_lower = true,
            .has_upper = true,
            .upper_open = true,
        }) catch |err| return storeError(err);
    }

    /// End the transaction - a read one, or one given up - and the store
    /// handle. Idempotent.
    fn end(self: *Txn) void {
        if (!self.done) platform.abortTransaction(self.txn);
        self.done = true;
        if (!self.closed) platform.closeStore(self.store);
        self.closed = true;
    }

    fn abort(self: *Txn) void {
        self.end();
    }

    fn commit(self: *Txn) Error!void {
        self.done = true;
        defer self.end();
        platform.commitTransaction(self.txn) catch |err| return storeError(err);
    }

    fn get(self: *Txn, key: []const u8) Error!?[]u8 {
        return self.getWith(self.allocator, key);
    }

    /// `get`, OWNED by `allocator`.
    fn getWith(self: *Txn, allocator: Allocator, key: []const u8) Error!?[]u8 {
        return platform.storeGet(self.txn, allocator, platform.Bytes.from(key)) catch |err| return storeError(err);
    }

    fn has(self: *Txn, key: []const u8) Error!bool {
        self.allocator.free((try self.get(key)) orelse return false);
        return true;
    }

    fn put(self: *Txn, key: []const u8, value: []const u8) Error!void {
        platform.storePut(self.txn, platform.Bytes.from(key), platform.Bytes.from(value)) catch |err| return storeError(err);
    }

    fn delete(self: *Txn, key: []const u8) Error!void {
        platform.storeDelete(self.txn, platform.Bytes.from(key)) catch |err| return storeError(err);
    }

    fn deleteRange(self: *Txn, lower: []const u8, upper: []const u8) Error!void {
        platform.storeDeleteRange(self.txn, .{
            .lower = platform.Bytes.from(lower),
            .upper = platform.Bytes.from(upper),
            .has_lower = true,
            .has_upper = true,
            .upper_open = true,
        }) catch |err| return storeError(err);
    }

    /// The entries of `cache` that are kept under `tag`, from the one `from` on.
    fn entriesFrom(self: *Txn, tag: Tag, cache: u64, from: u64) Error!Cursor {
        var lower: [17]u8 = undefined;
        lower[0] = @backingInt(tag);
        std.mem.writeInt(u64, lower[1..9], cache, .big);
        std.mem.writeInt(u64, lower[9..17], from, .big);
        var upper = lower[0..9].*;
        std.mem.writeInt(u64, upper[1..9], cache + 1, .big);
        return self.cursorOver(&lower, &upper);
    }

    /// The first of `entriesFrom`.
    fn firstFrom(self: *Txn, tag: Tag, cache: u64, from: u64) Error!?u64 {
        var cursor = try self.entriesFrom(tag, cache, from);
        defer cursor.close();
        const kv = (try cursor.next(self.allocator)) orelse return null;
        defer kv.free(self.allocator);
        return try seqOf(kv.key);
    }

    /// The mark of `cache` (`markOf`); 0 when it has none.
    fn marked(self: *Txn, cache: u64) Error!u64 {
        const bytes = (try self.get(&keyOf(.known, .{cache}))) orelse return 0;
        defer self.allocator.free(bytes);
        if (bytes.len != 8) return error.StoreFailed;
        return std.mem.readInt(u64, bytes[0..8], .big);
    }

    /// A cursor over the keys that start with `prefix`. It ends at the first
    /// key past them, whose value - a body, it may be - it does not read.
    fn prefixCursor(self: *Txn, prefix: []const u8) Error!Cursor {
        const past = try self.allocator.dupe(u8, prefix);
        defer self.allocator.free(past);
        // The next byte string that does not start with it: one more in the
        // last byte that has room, and nothing after that. A tag has room.
        var last = past.len - 1;
        while (past[last] == 0xff) last -= 1;
        past[last] += 1;
        return self.cursorOver(prefix, past[0 .. last + 1]);
    }

    /// The keys from `lower` on, up to `upper`.
    fn cursorOver(self: *Txn, lower: []const u8, upper: []const u8) Error!Cursor {
        const cursor = platform.openCursor(self.txn, .{
            .lower = platform.Bytes.from(lower),
            .upper = platform.Bytes.from(upper),
            .has_lower = true,
            .has_upper = true,
            .upper_open = true,
        }, .forward) catch |err| return storeError(err);
        return .{ .cursor = cursor };
    }
};

const Cursor = struct {
    cursor: *platform.StoreCursor,

    /// The next pair under the prefix. OWNED.
    fn next(self: *Cursor, allocator: Allocator) Error!?KeyValue {
        const kv = (platform.cursorNext(self.cursor, allocator) catch |err| return storeError(err)) orelse return null;
        const key: []u8 = @constCast(kv.key.slice());
        const value: []u8 = @constCast(kv.value.slice());
        return .{ .key = key, .value = value, .key_owned = key, .value_owned = value };
    }

    fn close(self: *Cursor) void {
        platform.closeCursor(self.cursor);
    }
};

fn storeError(err: platform.StoreError) Error {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.QuotaExceeded => error.QuotaExceeded,
        else => error.StoreFailed,
    };
}
