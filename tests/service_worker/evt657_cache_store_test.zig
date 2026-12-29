//! What a Cache Storage operation reads (GitHub #1279): the entries whose
//! request has the URL that is asked for, and a body for a response that is
//! handed out. Every operation read each record of the cache, its body with
//! it: 800 responses of 20 KB made a match() 11.6 ms and a put() 9.1 ms, where
//! Chrome 160 takes 0.2 and 1.0 ms whatever is held.
//!
//! The answers are the specification's walk of the whole request response
//! list, which a model here does; and a profile that an earlier version wrote
//! gives its entries.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const sw = @import("service_worker");
const store = sw.cache.store;
const records = sw.cache.records;
const Storage = store.Storage;

fn noEvent(_: ?*anyopaque, _: *const platform.PlatformEvent) callconv(.c) void {}

const Kind = enum { memory, profile };

/// A Browser's platform with its Cache Storage: in memory, or under a profile
/// directory that lives as long as this does.
const Fixture = struct {
    allocator: std.mem.Allocator,
    tmp: ?testing.TmpDir = null,
    directory: ?[]u8 = null,
    browser: *platform.BrowserPlatform = undefined,
    storage: Storage = undefined,

    /// `allocator` is the storage's.
    fn init(kind: Kind, allocator: std.mem.Allocator) !Fixture {
        var self = try make(kind, allocator);
        errdefer self.forget();
        try self.start();
        return self;
    }

    /// With no Browser yet.
    fn make(kind: Kind, allocator: std.mem.Allocator) !Fixture {
        var self: Fixture = .{ .allocator = allocator };
        if (kind == .profile) {
            self.tmp = testing.tmpDir(.{});
            errdefer self.tmp.?.cleanup();
            const base = try self.tmp.?.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
            defer testing.allocator.free(base);
            self.directory = try std.fs.path.join(testing.allocator, &.{ base, "profile" });
        }
        return self;
    }

    fn start(self: *Fixture) !void {
        self.browser = try platform.createBrowserPlatform(testing.allocator, &.{
            .profile_dir = if (self.directory) |directory| platform.Str.from(directory) else null,
        }, .{ .context = null, .post = noEvent });
        self.storage = Storage.init(self.allocator);
    }

    fn end(self: *Fixture) void {
        self.storage.deinit();
        platform.destroyBrowserPlatform(self.browser);
    }

    /// The Browser ends, and another starts on its profile.
    fn restart(self: *Fixture) !void {
        self.end();
        try self.start();
    }

    fn forget(self: *Fixture) void {
        if (self.directory) |directory| testing.allocator.free(directory);
        if (self.tmp) |*tmp| tmp.cleanup();
    }

    fn deinit(self: *Fixture) void {
        self.end();
        self.forget();
    }

    fn all(self: *Fixture, cache: u64) ![]records.Entry {
        return self.storage.query(self.browser, testing.allocator, cache, null, .{});
    }

    /// The bytes that the store keeps.
    fn size(self: *Fixture) !u64 {
        const kept = try platform.openStore(self.browser, platform.Str.from("cache_storage"), .{});
        defer platform.closeStore(kept);
        const transaction = try platform.beginTransaction(kept, .read);
        defer platform.abortTransaction(transaction);
        return platform.storeSize(transaction, .all);
    }

    /// The keys that the store keeps, but for the one it counts its ids with.
    /// Of the cache `of` alone, when one is given.
    fn keysLeft(self: *Fixture, of: ?u64) !usize {
        const kept = try platform.openStore(self.browser, platform.Str.from("cache_storage"), .{});
        defer platform.closeStore(kept);
        const transaction = try platform.beginTransaction(kept, .read);
        defer platform.abortTransaction(transaction);
        const cursor = try platform.openCursor(transaction, .all, .forward);
        defer platform.closeCursor(cursor);
        var count: usize = 0;
        while (try platform.cursorNext(cursor, testing.allocator)) |pair| {
            defer testing.allocator.free(@constCast(pair.key.slice()));
            defer testing.allocator.free(@constCast(pair.value.slice()));
            const key = pair.key.slice();
            if (key[0] == 0x00) continue;
            // 0x01 is the map's, by its storage key; any other names its cache.
            if (of) |cache| if (key[0] == 0x01 or key.len < 9 or std.mem.readInt(u64, key[1..9], .big) != cache) continue;
            count += 1;
        }
        return count;
    }
};

/// A request record (borrowed strings: never freed).
fn requestOf(url: []const u8, method: []const u8, headers: []const records.Header) records.StoredRequest {
    return .{ .url = @constCast(url), .method = @constCast(method), .headers = @constCast(headers) };
}

fn responseOf(status: u16, headers: []const records.Header, body: ?[]const u8) records.StoredResponse {
    return .{ .status = status, .headers = @constCast(headers), .body = if (body) |b| @constCast(b) else null };
}

fn header(comptime name: []const u8, comptime value: []const u8) records.Header {
    return .{ .name = @constCast(name), .value = @constCast(value) };
}

// ============================================================================
// What a call reads
// ============================================================================

/// What a call took of the storage's allocator and of its answer's: what it
/// read of the store, and what it made of that.
const Cost = struct { bytes: usize, allocations: usize };

const body_size = 2048;

const calls = [_][]const u8{ "match", "match of nothing", "match with ignoreSearch", "put", "put over an entry", "delete" };

/// What each of `calls` costs in a cache that holds `held` responses.
fn costs(kind: Kind, held: usize) ![calls.len]Cost {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var counting: testing.FailingAllocator = .init(testing.allocator, .{});
    var fx = try Fixture.init(kind, counting.allocator());
    defer fx.deinit();
    const cache = try fx.storage.openCache(fx.browser, "k", "c");

    const body: [body_size]u8 = @splat('x');
    const response = responseOf(200, &.{header("Content-Type", "text/plain")}, &body);
    const requests = try arena.alloc(records.StoredRequest, held);
    const operations = try arena.alloc(store.Operation, held);
    for (requests, operations, 0..) |*request, *operation, i| {
        request.* = requestOf(try std.fmt.allocPrint(arena, "https://a.test/file-{d:0>5}.js?v=1", .{i}), "GET", &.{});
        operation.* = .{ .kind = .put, .request = request, .response = &response };
    }
    _ = try fx.storage.batch(fx.browser, cache, operations);

    var out: [calls.len]Cost = undefined;
    for (&out, 0..) |*cost, call| {
        const bytes = counting.allocated_bytes;
        const allocations = counting.allocations;
        switch (call) {
            0, 1, 2 => {
                const query: store.Query = switch (call) {
                    0 => .{ .url = "https://a.test/file-00050.js?v=1" },
                    1 => .{ .url = "https://a.test/file-00050.js?v=2" },
                    else => .{ .url = "https://a.test/file-00050.js" },
                };
                const found = try fx.storage.query(fx.browser, counting.allocator(), cache, query, .{ .ignore_search = call == 2 });
                defer records.freeEntries(counting.allocator(), found);
                try testing.expectEqual(@as(usize, if (call == 1) 0 else 1), found.len);
            },
            3, 4 => {
                const request = requestOf(if (call == 3) "https://a.test/file-99999.js?v=1" else "https://a.test/file-00050.js?v=1", "GET", &.{});
                try testing.expectEqual(@as(usize, 0), try fx.storage.batch(fx.browser, cache, &.{.{ .kind = .put, .request = &request, .response = &response }}));
            },
            else => {
                const request = requestOf("https://a.test/file-00051.js?v=1", "GET", &.{});
                try testing.expectEqual(@as(usize, 1), try fx.storage.batch(fx.browser, cache, &.{.{ .kind = .delete, .request = &request }}));
            },
        }
        cost.* = .{ .bytes = counting.allocated_bytes - bytes, .allocations = counting.allocations - allocations };
    }
    const left = try fx.all(cache);
    defer records.freeEntries(testing.allocator, left);
    try testing.expectEqual(held, left.len);
    return out;
}

test "a match, a put and a delete read as much of a cache of 400 responses as of one of 100" {
    for ([_]Kind{ .memory, .profile }) |kind| {
        const few = try costs(kind, 100);
        const many = try costs(kind, 400);
        for (calls, few, many) |call, a, b| {
            errdefer std.debug.print("{s}, a {s}: {d} bytes in {d} allocations with 100 held, {d} in {d} with 400\n", .{ @tagName(kind), call, a.bytes, a.allocations, b.bytes, b.allocations });
            try testing.expectEqual(a, b);
        }
    }
}

test "keys() reads no body and match() one: the others say that they have a body that was not read" {
    const held = 40;
    for ([_]Kind{ .memory, .profile }) |kind| {
        errdefer std.debug.print("{s}\n", .{@tagName(kind)});
        var counting: testing.FailingAllocator = .init(testing.allocator, .{});
        var fx = try Fixture.init(kind, testing.allocator);
        defer fx.deinit();
        const cache = try fx.storage.openCache(fx.browser, "k", "c");
        const body: [body_size]u8 = @splat('x');
        const with_body = responseOf(200, &.{}, &body);
        const without = responseOf(204, &.{}, null);
        for (0..held) |i| {
            const url = try std.fmt.allocPrint(testing.allocator, "https://a.test/a?{d}", .{i});
            defer testing.allocator.free(url);
            const request = requestOf(url, "GET", &.{});
            // The last one's body is null.
            _ = try fx.storage.batch(fx.browser, cache, &.{.{ .kind = .put, .request = &request, .response = if (i == held - 1) &without else &with_body }});
        }
        var read: [3]usize = undefined;
        for ([_]store.Bodies{ .none, .first, .all }, &read) |bodies, *bytes| {
            for ([_]?store.Query{ .{ .url = "https://a.test/a" }, null }) |query| {
                const before = counting.allocated_bytes;
                const entries = try fx.storage.queryWith(fx.browser, counting.allocator(), cache, query, .{ .ignore_search = true }, bodies);
                defer records.freeEntries(counting.allocator(), entries);
                bytes.* = counting.allocated_bytes - before;
                try testing.expectEqual(held, entries.len);
                for (entries, 0..) |*entry, i| {
                    const has_body = i != held - 1;
                    const asked = bodies == .all or (bodies == .first and i == 0);
                    try testing.expectEqual(has_body and asked, entry.response.body != null);
                    try testing.expectEqual(has_body and !asked, entry.response.body_unread);
                    if (entry.response.body) |got| try testing.expectEqualStrings(&body, got);
                }
            }
        }
        try testing.expectEqual(read[0] + body_size, read[1]);
        try testing.expectEqual(read[0] + (held - 1) * body_size, read[2]);
    }
}

// ============================================================================
// The answers: the specification's walk of the whole list
// ============================================================================

/// A request response list, and the specification's two algorithms on it as
/// they are written: each looks at every entry. Strings are an arena's.
const Model = struct {
    arena: std.mem.Allocator,
    list: std.ArrayListUnmanaged(records.Entry) = .empty,

    fn matches(self: *const Model, query: store.Query, entry: *const records.Entry, options: store.QueryOptions) !bool {
        return store.requestMatchesCachedItem(self.arena, query, &entry.request, &entry.response, options);
    }

    /// Query Cache; with no query, every entry.
    fn find(self: *const Model, query: ?store.Query, options: store.QueryOptions) ![]const records.Entry {
        var found: std.ArrayListUnmanaged(records.Entry) = .empty;
        for (self.list.items) |*entry| {
            if (query) |q| if (!try self.matches(q, entry, options)) continue;
            try found.append(self.arena, entry.*);
        }
        return found.items;
    }

    /// Take what matches out of the list. How many went.
    fn remove(self: *Model, request: *const records.StoredRequest, options: store.QueryOptions) !usize {
        var kept: std.ArrayListUnmanaged(records.Entry) = .empty;
        for (self.list.items) |*entry| {
            if (!try self.matches(store.Query.of(request), entry, options)) try kept.append(self.arena, entry.*);
        }
        const gone = self.list.items.len - kept.items.len;
        self.list = kept;
        return gone;
    }

    /// Batch Cache Operations: all of them, or none.
    fn batch(self: *Model, operations: []const store.Operation) store.Error!usize {
        const backup = try self.list.clone(self.arena);
        errdefer self.list = backup;
        var added: Model = .{ .arena = self.arena };
        var removed: usize = 0;
        for (operations) |operation| {
            if (operation.kind == .delete and operation.response != null) return error.TypeError;
            if ((try added.find(store.Query.of(operation.request), operation.options orelse .{})).len != 0) return error.InvalidStateError;
            switch (operation.kind) {
                .delete => removed += try self.remove(operation.request, operation.options orelse .{}),
                .put => {
                    const response = operation.response orelse return error.TypeError;
                    if (!std.mem.startsWith(u8, operation.request.url, "http")) return error.TypeError;
                    if (!std.mem.eql(u8, operation.request.method, "GET")) return error.TypeError;
                    if (operation.options != null) return error.TypeError;
                    _ = try self.remove(operation.request, .{});
                    const entry: records.Entry = .{ .request = operation.request.*, .response = response.* };
                    try self.list.append(self.arena, entry);
                    try added.list.append(self.arena, entry);
                },
            }
        }
        return removed;
    }
};

fn expectHeaders(expected: []const records.Header, actual: []const records.Header) !void {
    try testing.expectEqual(expected.len, actual.len);
    for (expected, actual) |a, b| {
        try testing.expectEqualStrings(a.name, b.name);
        try testing.expectEqualStrings(a.value, b.value);
    }
}

fn expectSame(expected: []const records.Entry, actual: []const records.Entry) !void {
    try testing.expectEqual(expected.len, actual.len);
    for (expected, actual) |*a, *b| {
        try testing.expectEqualStrings(a.request.url, b.request.url);
        try expectHeaders(a.request.headers, b.request.headers);
        try testing.expectEqual(a.response.status, b.response.status);
        try testing.expectEqual(a.response.response_type, b.response.response_type);
        try expectHeaders(a.response.headers, b.response.headers);
        try testing.expectEqual(a.response.body == null, b.response.body == null);
        try testing.expectEqualStrings(a.response.body orelse "", b.response.body orelse "");
    }
}

/// Requests, responses and options, of few enough values that they meet.
const Maker = struct {
    random: std.Random,
    arena: std.mem.Allocator,
    made: usize = 0,

    fn one(self: *Maker, comptime T: type, of: []const T) T {
        return of[self.random.uintLessThan(usize, of.len)];
    }

    fn url(self: *Maker) ![]const u8 {
        return std.mem.concat(self.arena, u8, &.{
            self.one([]const u8, &.{ "https://a.test", "https://a.test", "http://a.test", "https://b.test:8443" }),
            self.one([]const u8, &.{ "/", "/a", "/a", "/a/", "/A" }),
            self.one([]const u8, &.{ "", "", "?", "?1", "?1&2", "?a?b" }),
            // What a fragment holds is no part of the URL's query.
            self.one([]const u8, &.{ "", "", "", "#", "#f", "#f?1" }),
        });
    }

    const request_headers = [_][]const records.Header{
        &.{},
        &.{header("X-Kind", "one")},
        &.{header("x-kind", "one")},
        &.{ header("X-Kind", "one"), header("Accept", "a"), header("X-Kind", "two") },
        &.{ header("Accept", "a"), header("X-Kind", "") },
    };

    const response_headers = [_][]const records.Header{
        &.{},
        &.{header("Content-Type", "text/css")},
        &.{header("Vary", "X-Kind")},
        &.{ header("vary", "accept"), header("Vary", " x-kind ,") },
        &.{header("Vary", "Accept, *")},
    };

    fn request(self: *Maker) !records.StoredRequest {
        return requestOf(try self.url(), self.one([]const u8, &.{ "GET", "GET", "GET", "GET", "GET", "GET", "GET", "HEAD" }), self.one([]const records.Header, &request_headers));
    }

    fn response(self: *Maker) !records.StoredResponse {
        self.made += 1;
        const body: ?[]const u8 = switch (self.random.uintLessThan(u8, 8)) {
            0 => null,
            1 => "",
            // Of more than a page of the store.
            2 => try std.fmt.allocPrint(self.arena, "{d:0>9000}", .{self.made}),
            else => try std.fmt.allocPrint(self.arena, "body {d}", .{self.made}),
        };
        var out = responseOf(@intCast(200 + self.made % 9), self.one([]const records.Header, &response_headers), body);
        // An opaque one shows no Vary.
        if (self.random.uintLessThan(u8, 6) == 0) out.response_type = records.StoredResponse.opaque_types[0];
        return out;
    }

    fn options(self: *Maker) store.QueryOptions {
        return .{ .ignore_search = self.random.boolean(), .ignore_method = self.random.boolean(), .ignore_vary = self.random.boolean() };
    }

    /// Puts and deletes, now and then one that the specification refuses.
    fn batch(self: *Maker) ![]const store.Operation {
        const out = try self.arena.alloc(store.Operation, 1 + self.random.uintLessThan(usize, 3));
        for (out) |*operation| {
            const asked = try self.arena.create(records.StoredRequest);
            asked.* = try self.request();
            const answer = try self.arena.create(records.StoredResponse);
            answer.* = try self.response();
            operation.* = if (self.random.uintLessThan(u8, 4) == 0)
                .{ .kind = .delete, .request = asked, .options = if (self.random.boolean()) self.options() else null }
            else
                .{ .kind = .put, .request = asked, .response = answer };
            switch (self.random.uintLessThan(u8, 60)) {
                0 => operation.response = if (operation.kind == .put) null else answer,
                1 => operation.options = .{},
                2 => asked.url = @constCast("data:,x"),
                else => {},
            }
        }
        return out;
    }
};

fn heldAgainstTheWalk(kind: Kind, seed: u64) !void {
    errdefer std.debug.print("{s}, seed {d}\n", .{ @tagName(kind), seed });
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var prng = std.Random.DefaultPrng.init(seed);
    var maker: Maker = .{ .random = prng.random(), .arena = arena };
    var fx = try Fixture.init(kind, testing.allocator);
    defer fx.deinit();
    // Two caches with the same URLs: neither sees the other's.
    const names = [2][]const u8{ "one", "two" };
    var caches: [2]u64 = undefined;
    for (names, &caches) |name, *cache| cache.* = try fx.storage.openCache(fx.browser, "k", name);
    var models = [2]Model{ .{ .arena = arena }, .{ .arena = arena } };
    const empty = try fx.size();

    for (0..60) |step| {
        errdefer std.debug.print("step {d}\n", .{step});
        const at = maker.random.uintLessThan(usize, 2);
        if (maker.random.uintLessThan(u8, 5) < 3) {
            const operations = try maker.batch();
            const expected = models[at].batch(operations);
            try testing.expectEqual(expected, fx.storage.batch(fx.browser, caches[at], operations));
        }
        const asked = try maker.request();
        const options: store.QueryOptions = if (maker.random.boolean()) maker.options() else .{};
        const found = try fx.storage.query(fx.browser, testing.allocator, caches[at], store.Query.of(&asked), options);
        defer records.freeEntries(testing.allocator, found);
        errdefer std.debug.print("asked for {s} with {any}\n", .{ asked.url, options });
        try expectSame(try models[at].find(store.Query.of(&asked), options), found);
        if (step % 20 == 19 and kind == .profile) try fx.restart();
        const whole = try fx.all(caches[at]);
        defer records.freeEntries(testing.allocator, whole);
        try expectSame(models[at].list.items, whole);
    }

    // Emptied, a cache keeps nothing of what it held.
    for (caches, &models) |cache, *model| {
        const operations = try arena.alloc(store.Operation, model.list.items.len);
        for (operations, model.list.items) |*operation, *entry| operation.* = .{ .kind = .delete, .request = &entry.request, .options = .{ .ignore_vary = true } };
        _ = try fx.storage.batch(fx.browser, cache, operations);
    }
    try testing.expectEqual(empty, try fx.size());
    // Deleted, nothing at all.
    const last = try maker.batch();
    _ = fx.storage.batch(fx.browser, caches[0], last) catch {};
    for (names) |name| try testing.expect(try fx.storage.deleteCache(fx.browser, "k", name));
    try testing.expectEqual(@as(usize, 0), try fx.keysLeft(null));
}

test "what a cache answers is what a walk of its whole list finds: Vary, ignoreSearch, ignoreMethod, fragments, batches that fail" {
    for (0..60) |seed| try heldAgainstTheWalk(.memory, seed);
}

// (On a profile each batch is on the disk for good before the next one, some fifty in a test: GitHub #2229.)
test "what a cache answers is what a walk of its whole list finds, on a profile that Browsers leave and take up" {
    try heldAgainstTheWalk(.profile, 100);
}

test "what a cache answers is what a walk of its whole list finds, on another such profile" {
    try heldAgainstTheWalk(.profile, 101);
}

// ============================================================================
// A profile of an earlier version
// ============================================================================

/// The store that Crane of December 24, 2026 wrote (af814d53c, before #1279): a
/// page of http://127.0.0.1:47657 filled "v1" and "v2", and "gone", which it
/// deleted while it held it.
const earlier = struct {
    const file = @embedFile("fixtures/cache_storage_0_2.sqlite");
    const storage_key = "http://127.0.0.1:47657 http://127.0.0.1 0";
    const site = "http://127.0.0.1:47657";
    const v1: u64 = 1;
    const v2: u64 = 3;
    const gone: u64 = 5;

    fn open() !Fixture {
        var fx = try Fixture.make(.profile, testing.allocator);
        errdefer fx.forget();
        try fx.tmp.?.dir.createDirPath(testing.io, "profile/stores");
        // The platform's name for the store "cache_storage".
        const path = try std.fmt.allocPrint(testing.allocator, "profile/stores/{x}.sqlite", .{"cache_storage"});
        defer testing.allocator.free(path);
        try fx.tmp.?.dir.writeFile(testing.io, .{ .sub_path = path, .data = file });
        try fx.start();
        return fx;
    }

    fn expectUrls(fx: *Fixture, cache: u64, expected: []const []const u8) !void {
        const entries = try fx.all(cache);
        defer records.freeEntries(testing.allocator, entries);
        try testing.expectEqual(expected.len, entries.len);
        for (expected, entries) |path, *entry| try testing.expectEqualStrings(path, entry.request.url[site.len..]);
    }

    /// The bodies of what matches, in order.
    fn expectBodies(fx: *Fixture, cache: u64, query: store.Query, options: store.QueryOptions, expected: []const []const u8) !void {
        const entries = try fx.storage.query(fx.browser, testing.allocator, cache, query, options);
        defer records.freeEntries(testing.allocator, entries);
        try testing.expectEqual(expected.len, entries.len);
        for (expected, entries) |body, *entry| try testing.expectEqualStrings(body, entry.response.body orelse return error.NoBody);
    }

    fn expectIts(fx: *Fixture) !void {
        try expectUrls(fx, v1, &.{ "/a.js?1", "/a.js?2", "/b.css", "/vary", "/vary", "/none", "/empty", "/bytes" });
        try expectUrls(fx, v2, &.{ "/a.js?1", "/opaque" });
        try expectBodies(fx, v1, .{ .url = site ++ "/a.js?2#there" }, .{}, &.{"body of /a.js?2"});
        try expectBodies(fx, v1, .{ .url = site ++ "/a.js" }, .{}, &.{});
        try expectBodies(fx, v1, .{ .url = site ++ "/a.js" }, .{ .ignore_search = true }, &.{ "body of /a.js?1", "body of /a.js?2" });
        try expectBodies(fx, v1, .{ .url = site ++ "/vary", .headers = &.{header("X-Kind", "two")} }, .{}, &.{"body of /vary?of=two"});
        try expectBodies(fx, v1, .{ .url = site ++ "/vary" }, .{}, &.{});
        try expectBodies(fx, v1, .{ .url = site ++ "/empty" }, .{}, &.{""});
        try expectBodies(fx, v2, .{ .url = site ++ "/a.js?1" }, .{}, &.{"newer"});
        const none = try fx.storage.query(fx.browser, testing.allocator, v1, .{ .url = site ++ "/none" }, .{});
        defer records.freeEntries(testing.allocator, none);
        try testing.expectEqual(@as(u16, 204), none[0].response.status);
        try testing.expectEqualStrings("Nothing", none[0].response.status_message);
        try testing.expect(none[0].response.body == null);
        const bytes = try fx.storage.query(fx.browser, testing.allocator, v1, .{ .url = site ++ "/bytes" }, .{});
        defer records.freeEntries(testing.allocator, bytes);
        for (bytes[0].response.body.?, 0..) |byte, i| try testing.expectEqual(@as(u8, @truncate(i * 7)), byte);
        const hidden = try fx.storage.query(fx.browser, testing.allocator, v2, .{ .url = site ++ "/opaque" }, .{});
        defer records.freeEntries(testing.allocator, hidden);
        try testing.expect(hidden[0].response.hidesHeaders());
        try testing.expectEqualStrings("body of /other", hidden[0].response.body.?);
    }
};

test "a profile of an earlier version gives its entries, and what is put beside them and deleted stays so" {
    var fx = try earlier.open();
    defer fx.deinit();
    const names = try fx.storage.cacheNames(fx.browser, testing.allocator, earlier.storage_key);
    defer {
        for (names) |name| testing.allocator.free(name);
        testing.allocator.free(names);
    }
    try testing.expectEqual(@as(usize, 2), names.len);
    try testing.expectEqual(earlier.v1, try fx.storage.openCache(fx.browser, earlier.storage_key, "v1"));
    try testing.expectEqual(earlier.v2, try fx.storage.openCache(fx.browser, earlier.storage_key, "v2"));
    try earlier.expectIts(&fx);
    try fx.restart();
    try earlier.expectIts(&fx);

    // A put replaces the entry of the earlier version, a delete takes one out.
    const again = requestOf(earlier.site ++ "/a.js?1", "GET", &.{});
    const css = requestOf(earlier.site ++ "/b.css", "GET", &.{});
    const made = responseOf(200, &.{}, "made now");
    try testing.expectEqual(@as(usize, 1), try fx.storage.batch(fx.browser, earlier.v1, &.{
        .{ .kind = .put, .request = &again, .response = &made },
        .{ .kind = .delete, .request = &css },
    }));
    for (0..2) |_| {
        try earlier.expectUrls(&fx, earlier.v1, &.{ "/a.js?2", "/vary", "/vary", "/none", "/empty", "/bytes", "/a.js?1" });
        try earlier.expectBodies(&fx, earlier.v1, .{ .url = earlier.site ++ "/a.js" }, .{ .ignore_search = true }, &.{ "body of /a.js?2", "made now" });
        try earlier.expectBodies(&fx, earlier.v2, .{ .url = earlier.site ++ "/a.js?1" }, .{}, &.{"newer"});
        try fx.restart();
    }

    // What it had deleted while a page held it goes with the next start.
    try testing.expect(try fx.keysLeft(earlier.gone) > 0);
    try fx.storage.purgeEarlierBrowsers(fx.browser);
    try testing.expectEqual(@as(usize, 0), try fx.keysLeft(earlier.gone));
    for ([_][]const u8{ "v1", "v2" }) |name| try testing.expect(try fx.storage.deleteCache(fx.browser, earlier.storage_key, name));
    try testing.expectEqual(@as(usize, 0), try fx.keysLeft(null));
}

test "a cache of an earlier version answers while its store takes no writes" {
    var fx = try earlier.open();
    defer fx.deinit();
    const kept = try platform.openStore(fx.browser, platform.Str.from("cache_storage"), .{});
    defer platform.closeStore(kept);
    // The store has one writer at a time; here it is the test.
    const writer = try platform.beginTransaction(kept, .write);
    defer platform.abortTransaction(writer);
    try earlier.expectIts(&fx);
}
