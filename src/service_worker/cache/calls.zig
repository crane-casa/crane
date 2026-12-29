//! What the members of Cache and CacheStorage ask of a Browser's Cache Storage (store.zig):
//! one operation as plain data, and what came of it. It runs where the store is: on the
//! storage sequence, on the caller's thread, or in the browser's process for a page that has
//! one of its own (away.zig; GitHub #691).

const std = @import("std");
const Allocator = std.mem.Allocator;
const platform = @import("platform");
const store = @import("store.zig");
const records = @import("records.zig");
const site_usage = @import("../site_usage.zig");
const BrowserScope = @import("runtime").BrowserScope;

/// A batch operation (5.4), owning its request and response.
pub const Operation = struct {
    kind: @FieldType(store.Operation, "kind"),
    request: records.StoredRequest,
    response: ?records.StoredResponse = null,
    options: ?store.QueryOptions = null,

    pub fn deinit(self: *Operation, allocator: Allocator) void {
        self.request.deinit(allocator);
        if (self.response) |*response| response.deinit(allocator);
    }

    /// Copies of `operations`. OWNED.
    pub fn copyAll(allocator: Allocator, operations: []const store.Operation) Allocator.Error![]Operation {
        const owned = try allocator.alloc(Operation, operations.len);
        var made: usize = 0;
        errdefer {
            for (owned[0..made]) |*operation| operation.deinit(allocator);
            allocator.free(owned);
        }
        for (operations) |operation| {
            var request = try operation.request.clone(allocator);
            errdefer request.deinit(allocator);
            const response: ?records.StoredResponse = if (operation.response) |r| try r.clone(allocator) else null;
            owned[made] = .{ .kind = operation.kind, .request = request, .response = response, .options = operation.options };
            made += 1;
        }
        return owned;
    }
};

pub const Work = union(enum) {
    /// No list to read: a Request object whose method is not GET
    /// (matchAll() step 2.1.2), answered from its task with what finds
    /// nothing (api.zig `early_answers`).
    nothing,
    has: []u8,
    open: []u8,
    delete_cache: []u8,
    names,
    match_storage: struct { request: records.StoredRequest, options: store.QueryOptions, cache_name: ?[]u8 = null },
    query: struct { cache: u64, request: ?records.StoredRequest = null, options: store.QueryOptions, bodies: store.Bodies },
    batch: struct { cache: u64, operations: []Operation },
    /// Of `navigator.storage` (Storage 7), whose steps run and answer as those of the caches do: what the site keeps in all its
    /// stores, and whether it is to be kept for good, or from now on.
    usage,
    is_persistent,
    persist,

    pub fn deinit(self: *Work, allocator: Allocator) void {
        switch (self.*) {
            .has, .open, .delete_cache => |name| allocator.free(name),
            .nothing, .names, .usage, .is_persistent, .persist => {},
            .match_storage => |*m| {
                m.request.deinit(allocator);
                if (m.cache_name) |name| allocator.free(name);
            },
            .query => |*q| if (q.request) |*request| request.deinit(allocator),
            .batch => |b| {
                for (b.operations) |*operation| operation.deinit(allocator);
                allocator.free(b.operations);
            },
        }
        self.* = .names;
    }

    /// The cache that a Cache object represents and this is asked of, if it is of one.
    pub fn cacheOf(self: *const Work) ?u64 {
        return switch (self.*) {
            .query => |q| q.cache,
            .batch => |b| b.cache,
            else => null,
        };
    }
};

pub const Outcome = union(enum) {
    none,
    failure: store.Error,
    boolean: bool,
    /// open()'s cache, held for the Cache object the answer makes.
    cache: u64,
    names: [][]u8,
    entries: []records.Entry,
    removed: usize,
    usage: site_usage.Usage,

    /// Not what `cache` holds: `Storage.release`.
    pub fn deinit(self: *Outcome, allocator: Allocator) void {
        switch (self.*) {
            .names => |names| {
                for (names) |name| allocator.free(name);
                allocator.free(names);
            },
            .entries => |entries| records.freeEntries(allocator, entries),
            else => {},
        }
        self.* = .none;
    }
};

/// `work` on `caches`, whose store is `browser`'s, for the storage key `key`. The outcome is OWNED
/// by `allocator`. `scope`: whose stores they are; `local`: site_usage.localOf's, for `usage`.
pub fn perform(scope: *BrowserScope, caches: *store.Storage, browser: *platform.BrowserPlatform, allocator: Allocator, key: []const u8, work: *const Work, local: ?u64) store.Error!Outcome {
    switch (work.*) {
        .usage => return .{ .usage = site_usage.of(scope, key, local) },
        .is_persistent => return .{ .boolean = try caches.isPersistent(browser, key) },
        .persist => {
            try caches.makePersistent(browser, key);
            return .{ .boolean = true };
        },
        .nothing => return .none,
        .has => |name| return .{ .boolean = try caches.hasCache(browser, key, name) },
        .open => |name| {
            const cache = try caches.openCache(browser, key, name);
            // Held now, before any later job can delete it: the Cache
            // object the answer makes takes over (Chromium's backend
            // hands the renderer a cache handle as open() completes).
            try caches.retain(cache);
            return .{ .cache = cache };
        },
        .delete_cache => |name| return .{ .boolean = try caches.deleteCache(browser, key, name) },
        .names => return .{ .names = try caches.cacheNames(browser, allocator, key) },
        // CacheStorage's match() (5.5.1): options["cacheName"]'s cache alone
        // (step 1; none when the map has no such cache), else each cache in
        // order until one matches (step 2).
        .match_storage => |*m| return .{ .entries = try caches.matchIn(browser, allocator, key, m.cache_name, store.Query.of(&m.request), m.options, .first) },
        .query => |*q| return .{ .entries = try caches.queryWith(browser, allocator, q.cache, if (q.request) |*request| store.Query.of(request) else null, q.options, q.bodies) },
        .batch => |b| {
            const operations = try allocator.alloc(store.Operation, b.operations.len);
            defer allocator.free(operations);
            for (b.operations, operations) |*owned, *operation| operation.* = .{
                .kind = owned.kind,
                .request = &owned.request,
                .response = if (owned.response) |*response| response else null,
                .options = owned.options,
            };
            return .{ .removed = try caches.batch(browser, b.cache, operations) };
        },
    }
}
