//! IndexedDB of pages that have a process each (GitHub #691; src/storage/indexeddb/{away,relay}.zig):
//! the browser's server, and for each page one of its own that asks it over a channel, every
//! message as bytes. The requests are driven as the IDBFactory impl drives them
//! (indexeddb_two_threads_test.zig).

const std = @import("std");
const testing = std.testing;
const ipc = @import("ipc");
const platform = @import("platform");
const idb = @import("storage").indexeddb;
const server_mod = idb.server;
const away = idb.away;
const FakeAgent = @import("idb_fake_agent.zig").FakeAgent;
const Signal = @import("idb_fake_agent.zig").Signal;

const origin = "https://pages.example";

/// A page's process, and what the browser has of it.
const Page = struct {
    far_end: *ipc.Channel,
    relay: *idb.DatabaseRelay,
    near_end: *ipc.Channel,
    channel: *idb.DatabaseChannel,
    server: idb.IDBServer,
    threads: [2]std.Thread,
    is_there: bool = true,

    fn start(self: *Page, home: *idb.IDBServer) !void {
        const ends = try platform.newPageChannelPair();
        self.is_there = true;
        self.far_end = try .create(testing.allocator, ends[0], .browser);
        self.relay = try .create(testing.allocator, home, self.far_end);
        self.near_end = try .create(testing.allocator, ends[1], .page);
        self.channel = try .create(testing.allocator, self.near_end);
        self.server = .init(testing.allocator);
        self.channel.serve(&self.server);
        for (&self.threads, [_]*ipc.Channel{ self.far_end, self.near_end }) |*thread, channel| thread.* = try .spawn(.{}, ipc.Channel.run, .{channel});
    }

    /// The process is killed: whatever it was at, the browser has the end of the channel.
    fn kill(self: *Page) void {
        if (!self.is_there) return;
        self.is_there = false;
        self.near_end.close();
        for (self.threads) |thread| thread.join();
        self.relay.destroy();
        self.far_end.release();
    }

    /// And its own memory, once the test has let go of what the page had.
    fn end(self: *Page) void {
        self.kill();
        self.server.deinit();
        self.channel.destroy();
        self.near_end.release();
    }
};

/// A request's steps up to its connection, on `agent`'s thread. It waits for its turn, for the others'
/// answers and for their connections to close.
const Request = struct {
    server: *idb.IDBServer,
    agent: *FakeAgent,
    database: *server_mod.UniqueIDBDatabase,
    signal: Signal = .{},
    id: server_mod.Id = 0,
    is_head: bool = false,

    fn begin(self: *Request, server: *idb.IDBServer, agent: *FakeAgent, name: []const u8) !void {
        self.* = .{ .server = server, .agent = agent, .database = try server.uniqueDatabase(server_mod.firstPartyKey(origin), name) };
        const queued = try server.enqueue(self.database, agent.endpoint(), self.signal.client());
        self.id = queued.id;
        self.is_head = queued.head;
    }

    fn advance(self: *Request) void {
        self.agent.runUntil(&self.signal.flag);
        self.signal.reset();
    }

    /// Steps 5 to 10 of opening, or of deleting.
    fn start(self: *Request, version: ?u64, is_deletion: bool) !@FieldType(idb.IDBServer.Start, "proceed") {
        if (!self.is_head) self.advance();
        const proceed = (try self.server.start(self.database, self.id, version, is_deletion, testing.allocator)).proceed;
        testing.allocator.free(proceed.local);
        if (proceed.change) {
            if (!self.server.awaitAcknowledgements(self.database, self.id)) self.advance();
            if (!self.server.awaitCloses(self.database, self.id)) self.advance();
        }
        return proceed;
    }

    fn open(self: *Request, version: ?u64) !idb.IDBServer.Opened {
        const proceed = try self.start(version, false);
        return self.server.openConnection(self.database, proceed.new_version.?, true, testing.allocator, self.agent.endpoint());
    }

    fn done(self: *Request) void {
        self.server.dequeue(self.database, self.id);
        self.server.release(self.database);
    }
};

fn waitForStart(agent: *FakeAgent, transaction: *idb.IDBTransaction) void {
    while (!transaction.canStart()) if (agent.drain() == 0) std.Thread.yield() catch {};
}

fn put(store: *idb.IDBObjectStore, value: []const u8, key: ?idb.IDBKey) !void {
    const request = try store.put(value, key);
    request.deinit();
    testing.allocator.destroy(request);
}

fn expectValue(store: *idb.IDBObjectStore, key: idb.IDBKey, expected: ?[]const u8) !void {
    const found = try store.recordValue(testing.allocator, key);
    defer if (found) |bytes| testing.allocator.free(bytes);
    if (expected) |bytes| {
        try testing.expect(found != null);
        try testing.expect(std.mem.eql(u8, bytes, found.?));
    } else try testing.expect(found == null);
}

/// The database `name` opened, made with the stores "s" and "t" where there is none.
fn openWithStores(server: *idb.IDBServer, agent: *FakeAgent, name: []const u8) !*idb.IDBDatabase {
    var request: Request = undefined;
    try request.begin(server, agent, name);
    defer request.done();
    const opened = try request.open(1);
    const connection = opened.connection;
    errdefer connection.releaseHeapOwnership();
    if (opened.old_version == 1) return connection;
    var transaction = idb.IDBTransaction.init(testing.allocator, connection, &.{}, .versionchange);
    defer transaction.deinit();
    try transaction.register();
    connection.version_change_transaction = &transaction;
    defer connection.version_change_transaction = null;
    for ([_][]const u8{ "s", "t" }) |store_name| {
        const store = try connection.createObjectStore(store_name, .{ .auto_increment = true });
        store.deinit();
        testing.allocator.destroy(store);
    }
    try transaction.commit();
    return connection;
}

fn closed(connection: *idb.IDBDatabase) void {
    connection.close();
    connection.releaseHeapOwnership();
}

const Side = struct {
    id: u8,
    server: *idb.IDBServer,
    start: *std.atomic.Value(bool),
    failed: ?anyerror = null,

    const rounds = 40;

    fn run(self: *Side) void {
        while (!self.start.load(.acquire)) std.atomic.spinLoopHint();
        self.runRounds() catch |err| {
            self.failed = err;
        };
    }

    fn runRounds(self: *Side) !void {
        var agent = FakeAgent.init(testing.allocator);
        defer agent.deinit();
        for (0..rounds) |round| {
            var request: Request = undefined;
            try request.begin(self.server, &agent, "shared");
            defer request.done();
            const proceed = try request.start(null, false);
            const target = proceed.old_version + 1;
            if (!self.server.awaitCloses(request.database, request.id)) request.advance();
            const opened = try self.server.openConnection(request.database, target, true, testing.allocator, agent.endpoint());
            defer closed(opened.connection);
            try self.addStore(opened.connection, round, target);
        }
    }

    fn addStore(self: *Side, connection: *idb.IDBDatabase, round: usize, target: u64) !void {
        var transaction = idb.IDBTransaction.init(testing.allocator, connection, &.{}, .versionchange);
        defer transaction.deinit();
        try transaction.register();
        connection.version_change_transaction = &transaction;
        defer connection.version_change_transaction = null;
        var buffer: [32]u8 = undefined;
        const store = try connection.createObjectStore(try std.fmt.bufPrint(&buffer, "t{d}-r{d}", .{ self.id, round }), .{});
        defer testing.allocator.destroy(store);
        defer store.deinit();
        for (0..3) |i| try put(store, "value", idb.IDBKey.number(@floatFromInt(i)));
        try testing.expectEqual(3, try store.recordCount(null));
        try transaction.commit();
        // Every store that either side has added.
        try testing.expectEqual(target, connection.connection_names.count());
    }
};

test "two pages' processes and the browser's own have one IndexedDB, whose versions they raise in turn" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var home = idb.IDBServer.init(testing.allocator);
    defer home.deinit();
    var one: Page = undefined;
    try one.start(&home);
    defer one.end();
    var other: Page = undefined;
    try other.start(&home);
    defer other.end();
    var start = std.atomic.Value(bool).init(false);
    var sides = [_]Side{
        .{ .id = 0, .server = &one.server, .start = &start },
        .{ .id = 1, .server = &other.server, .start = &start },
        // A second thread of one of them, as a worker is, and an agent of the browser's process.
        .{ .id = 2, .server = &other.server, .start = &start },
        .{ .id = 3, .server = &home, .start = &start },
    };
    var threads: [sides.len]std.Thread = undefined;
    for (&sides, &threads) |*side, *thread| thread.* = try std.Thread.spawn(.{}, Side.run, .{side});
    start.store(true, .release);
    for (threads) |thread| thread.join();
    for (sides) |side| if (side.failed) |err| return err;
    for ([_]*idb.IDBServer{ &home, &one.server, &other.server }) |server| {
        const infos = try server.databaseInfos(server_mod.firstPartyKey(origin), testing.allocator);
        defer server_mod.freeInfos(testing.allocator, infos);
        try testing.expectEqual(1, infos.len);
        try testing.expectEqualStrings("shared", infos[0].name);
        try testing.expectEqual(sides.len * Side.rounds, infos[0].version);
    }
    // Nothing of a page that has closed all it opened is left in it.
    try testing.expectEqual(0, one.server.databases.count());
    try testing.expectEqual(0, one.relay.databases.count());
}

test "a transaction reads another process's records in pieces, both ways, through its own changes" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var home = idb.IDBServer.init(testing.allocator);
    defer home.deinit();
    var one: Page = undefined;
    try one.start(&home);
    defer one.end();
    var other: Page = undefined;
    try other.start(&home);
    defer other.end();
    var agent = FakeAgent.init(testing.allocator);
    defer agent.deinit();
    const mine = try openWithStores(&one.server, &agent, "d");
    defer closed(mine);
    const theirs = try openWithStores(&other.server, &agent, "d");
    defer closed(theirs);

    // More than an answer has at once, by number and by length.
    const many = 5000;
    const long = try testing.allocator.alloc(u8, 3 * away.most_bytes + 717);
    defer testing.allocator.free(long);
    for (long, 0..) |*byte, i| byte.* = @truncate(i *% 7 +% i / 253);
    {
        const transaction = try mine.transaction(&.{"s"}, .readwrite, .{});
        defer transaction.releaseHeapOwnership();
        waitForStart(&agent, transaction);
        const store = try transaction.objectStore("s");
        for (0..many) |_| try put(store, "v", null);
        try put(store, long, idb.IDBKey.number(many + 1));
        try testing.expectEqual(many + 1, try store.recordCount(null));
        try transaction.commit();
    }
    const transaction = try theirs.transaction(&.{"s"}, .readwrite, .{});
    defer transaction.releaseHeapOwnership();
    waitForStart(&agent, transaction);
    const store = try transaction.objectStore("s");
    try testing.expectEqual(many + 1, try store.recordCount(null));
    try expectValue(store, idb.IDBKey.number(many + 1), long);
    // The other process's generator goes on.
    try put(store, "mine", null);
    try expectValue(store, idb.IDBKey.number(many + 2), "mine");
    try put(store, "changed", idb.IDBKey.number(2));
    const txn = try store.backing();
    for ([_]idb.backing_store.Direction{ .forward, .reverse }) |direction| {
        const bounds = try store.recordBoundsIn(txn, null);
        var walk = try txn.iterate(bounds, direction);
        defer walk.close();
        var count: usize = 0;
        var last: ?[]u8 = null;
        defer if (last) |key| testing.allocator.free(key);
        while (try walk.next(testing.allocator)) |entry| {
            defer testing.allocator.free(entry.value);
            if (last) |key| {
                try testing.expectEqual(if (direction == .forward) std.math.Order.lt else .gt, std.mem.order(u8, key, entry.key));
                testing.allocator.free(key);
            }
            last = entry.key;
            count += 1;
        }
        try testing.expectEqual(many + 2, count);
    }
    try transaction.abort();
}

test "a page's process that is killed leaves nothing of its transaction, and the next page's goes on" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var home = idb.IDBServer.init(testing.allocator);
    defer home.deinit();
    var one: Page = undefined;
    try one.start(&home);
    defer one.end();
    var other: Page = undefined;
    try other.start(&home);
    defer other.end();
    var agent = FakeAgent.init(testing.allocator);
    defer agent.deinit();
    const mine = try openWithStores(&one.server, &agent, "d");
    defer closed(mine);
    const theirs = try openWithStores(&other.server, &agent, "d");
    defer closed(theirs);
    {
        const before = try mine.transaction(&.{"s"}, .readwrite, .{});
        defer before.releaseHeapOwnership();
        waitForStart(&agent, before);
        try put(try before.objectStore("s"), "before", idb.IDBKey.number(1));
        try before.commit();
    }
    const half = try mine.transaction(&.{"s"}, .readwrite, .{});
    defer half.releaseHeapOwnership();
    waitForStart(&agent, half);
    try put(try half.objectStore("s"), "half", idb.IDBKey.number(1));
    // Another store's does not wait for it, and one of the same store does.
    const beside = try theirs.transaction(&.{"t"}, .readwrite, .{});
    defer beside.releaseHeapOwnership();
    waitForStart(&agent, beside);
    try put(try beside.objectStore("t"), "beside", idb.IDBKey.number(1));
    try beside.commit();
    const next = try theirs.transaction(&.{"s"}, .readwrite, .{});
    defer next.releaseHeapOwnership();
    // (What is said behind it has been heard, and nothing came of it.)
    try testing.expectEqual(1, other.server.currentVersion(theirs.server_database.?));
    _ = agent.drain();
    try testing.expect(!next.canStart());
    // Behind both an upgrade, of a third request, from the browser's own process.
    var last: Request = undefined;
    try last.begin(&home, &agent, "d");
    one.kill();
    waitForStart(&agent, next);
    try expectValue(try next.objectStore("s"), idb.IDBKey.number(1), "before");
    try put(try next.objectStore("s"), "after", idb.IDBKey.number(1));
    try next.commit();
    // Of what it had nothing is in the way: one connection is, the other page's.
    const proceed = (try home.start(last.database, last.id, null, true, testing.allocator)).proceed;
    testing.allocator.free(proceed.local);
    if (!home.awaitAcknowledgements(last.database, last.id)) last.advance();
    try testing.expect(!home.awaitCloses(last.database, last.id));
    theirs.closePending();
    last.advance();
    try testing.expectEqual(1, home.deleteDatabase(last.database, null).old_version);
    last.done();
}

test "a page's process that is killed as it waits, or in an upgrade, is out of the way" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var home = idb.IDBServer.init(testing.allocator);
    defer home.deinit();
    var other: Page = undefined;
    try other.start(&home);
    defer other.end();
    var agent = FakeAgent.init(testing.allocator);
    defer agent.deinit();
    for (0..3) |i| {
        var one: Page = undefined;
        try one.start(&home);
        defer one.end();
        // (A page's loop ends before its server.)
        var its_agent = FakeAgent.init(testing.allocator);
        defer its_agent.deinit();
        var first: Request = undefined;
        try first.begin(&one.server, &its_agent, "d");
        defer first.done();
        var second: Request = undefined;
        // It is at the head, and the other page's request waits behind it.
        first.advance();
        first.is_head = true;
        try second.begin(&other.server, &agent, "d");
        if (i > 0) {
            const opened = try first.open(7);
            const connection = opened.connection;
            defer connection.releaseHeapOwnership();
            var transaction = idb.IDBTransaction.init(testing.allocator, connection, &.{}, .versionchange);
            defer transaction.deinit();
            if (i == 2) {
                try transaction.register();
                connection.version_change_transaction = &transaction;
                const store = try connection.createObjectStore("half", .{});
                defer testing.allocator.destroy(store);
                defer store.deinit();
                try put(store, "half", idb.IDBKey.number(1));
                connection.version_change_transaction = null;
            }
            one.kill();
        } else one.kill();
        const opened = try second.open(1);
        try testing.expectEqual(0, opened.old_version);
        try testing.expectEqual(0, opened.connection.connection_names.count());
        closed(opened.connection);
        second.done();
    }
}

test "a page's process that says what no such process says is ended, and the others go on" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var home = idb.IDBServer.init(testing.allocator);
    defer home.deinit();
    var other: Page = undefined;
    try other.start(&home);
    defer other.end();
    var agent = FakeAgent.init(testing.allocator);
    defer agent.deinit();
    const theirs = try openWithStores(&other.server, &agent, "d");
    defer closed(theirs);
    {
        const transaction = try theirs.transaction(&.{ "s", "t" }, .readwrite, .{});
        defer transaction.releaseHeapOwnership();
        waitForStart(&agent, transaction);
        try put(try transaction.objectStore("t"), "theirs", idb.IDBKey.number(1));
        try transaction.commit();
    }
    const backing_store = idb.backing_store;
    var key: std.ArrayListUnmanaged(u8) = .empty;
    defer key.deinit(testing.allocator);
    for (0..9) |i| {
        var one: Page = undefined;
        try one.start(&home);
        defer one.end();
        // (A page's loop ends before its server.)
        var its_agent = FakeAgent.init(testing.allocator);
        defer its_agent.deinit();
        const mine = try openWithStores(&one.server, &its_agent, "d");
        defer closed(mine);
        const transaction = try mine.transaction(&.{"s"}, if (i == 0) .readonly else .readwrite, .{});
        defer transaction.releaseHeapOwnership();
        waitForStart(&its_agent, transaction);
        const number = transaction.server_id.?;
        const db = mine.databaseId();
        const s: u64, const t: u64 = .{ 1, 2 };
        key.clearRetainingCapacity();
        const allocator = testing.allocator;
        var changes: [1]backing_store.Change = undefined;
        const question: away.Question = switch (i) {
            // A write of a transaction that only reads.
            0 => question: {
                try backing_store.recordPrefix(&key, allocator, db, s);
                try key.append(allocator, 1);
                changes[0] = .{ .key = key.items, .value = key.items };
                break :question .{ .write = .{ .transaction = number, .ranges = &.{}, .changes = &changes } };
            },
            // Another store's records, read and written; another database's.
            1, 2, 3 => question: {
                try backing_store.recordPrefix(&key, allocator, if (i == 3) db + 1 else db, if (i == 3) s else t);
                try backing_store.appendKey(&key, allocator, idb.IDBKey.number(1));
                if (i != 2) break :question .{ .get = .{ .transaction = number, .key = key.items } };
                changes[0] = .{ .key = key.items, .value = key.items };
                break :question .{ .write = .{ .transaction = number, .ranges = &.{}, .changes = &changes } };
            },
            // A range that goes on into the next store, and the directory.
            4 => question: {
                try backing_store.recordPrefix(&key, allocator, db, s);
                break :question .{ .entries = .{ .transaction = number, .lower = key.items, .upper = "\x04", .is_reverse = false, .most = 9 } };
            },
            5 => .{ .entries = .{ .transaction = number, .lower = "\x01", .upper = "\x02", .is_reverse = false, .most = 9 } },
            // The database's own row, and a definition that is none.
            6 => question: {
                try backing_store.databaseKey(&key, allocator, db);
                changes[0] = .{ .key = key.items, .value = key.items };
                break :question .{ .write = .{ .transaction = number, .ranges = &.{}, .changes = &changes } };
            },
            7 => question: {
                try backing_store.storeSchemaKey(&key, allocator, db, s);
                changes[0] = .{ .key = key.items, .value = key.items };
                break :question .{ .write = .{ .transaction = number, .ranges = &.{}, .changes = &changes } };
            },
            // A deletion of what others have open.
            else => question: {
                const database = mine.server_database.?;
                one.server.lock();
                const entry = one.server.nextId();
                one.channel.say(.{ .enqueue = .{ .database = database.number, .entry = entry, .environment = 0 } });
                one.server.unlock();
                break :question .{ .delete = entry };
            },
        };
        try testing.expect((try one.channel.asker.askAndWait(question)) == null);
        try testing.expectEqual(.malformed, one.far_end.ended.load(.acquire));
    }
    // It is as it was, and nobody is in the way.
    const transaction = try theirs.transaction(&.{ "s", "t" }, .readwrite, .{});
    defer transaction.releaseHeapOwnership();
    waitForStart(&agent, transaction);
    try expectValue(try transaction.objectStore("t"), idb.IDBKey.number(1), "theirs");
    try testing.expectEqual(0, try (try transaction.objectStore("s")).recordCount(null));
    try transaction.commit();
}

test "a database whose name is longer than a message is one database to every page" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var home = idb.IDBServer.init(testing.allocator);
    defer home.deinit();
    var one: Page = undefined;
    try one.start(&home);
    defer one.end();
    var agent = FakeAgent.init(testing.allocator);
    defer agent.deinit();
    const name = try testing.allocator.alloc(u8, 2 * ipc.asking.piece + 717);
    defer testing.allocator.free(name);
    @memset(name, 'n');
    closed(try openWithStores(&one.server, &agent, name));
    const infos = try home.databaseInfos(server_mod.firstPartyKey(origin), testing.allocator);
    defer server_mod.freeInfos(testing.allocator, infos);
    try testing.expectEqual(1, infos.len);
    try testing.expectEqual(name.len, infos[0].name.len);
}

test "databases that are cleared are gone for every page, whose connections close by force" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var home = idb.IDBServer.init(testing.allocator);
    defer home.deinit();
    var one: Page = undefined;
    try one.start(&home);
    defer one.end();
    var other: Page = undefined;
    try other.start(&home);
    defer other.end();
    var agent = FakeAgent.init(testing.allocator);
    defer agent.deinit();
    const mine = try openWithStores(&one.server, &agent, "d");
    defer closed(mine);
    const theirs = try openWithStores(&other.server, &agent, "d");
    defer closed(theirs);
    const transaction = try theirs.transaction(&.{"s"}, .readwrite, .{});
    defer transaction.releaseHeapOwnership();
    waitForStart(&agent, transaction);
    try put(try transaction.objectStore("s"), "half", idb.IDBKey.number(1));
    one.server.clear(server_mod.firstPartyKey(origin));
    // Its own news came before the answer.
    try testing.expect(mine.isRevoked());
    const infos = try other.server.databaseInfos(server_mod.firstPartyKey(origin), testing.allocator);
    defer server_mod.freeInfos(testing.allocator, infos);
    try testing.expectEqual(0, infos.len);
    try testing.expect(theirs.isRevoked());
    try testing.expectError(idb.IDBError.AbortError, transaction.commit());
    try testing.expectError(idb.IDBError.InvalidStateError, theirs.transaction(&.{"s"}, .readwrite, .{}));
    // Another one of that name begins anew.
    var request: Request = undefined;
    try request.begin(&one.server, &agent, "d");
    const opened = try request.open(1);
    try testing.expectEqual(0, opened.old_version);
    closed(opened.connection);
    request.done();
}

/// What an agent hears, in order.
const Order = struct {
    heard: [4][]const u8 = undefined,
    count: usize = 0,

    const Of = struct {
        order: *Order,
        name: []const u8,

        fn note(context: *anyopaque) void {
            const self: *Of = @ptrCast(@alignCast(context));
            self.order.heard[self.order.count] = self.name;
            self.order.count += 1;
        }
    };
};

test "a page hears that its transaction is written before the next one of the same store starts" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var home = idb.IDBServer.init(testing.allocator);
    defer home.deinit();
    var one: Page = undefined;
    try one.start(&home);
    defer one.end();
    var agent = FakeAgent.init(testing.allocator);
    defer agent.deinit();
    const connection = try openWithStores(&one.server, &agent, "d");
    defer closed(connection);
    var order: Order = .{};
    var begins: Order.Of = .{ .order = &order, .name = "the first starts" };
    var written: Order.Of = .{ .order = &order, .name = "the first is written" };
    var starts: Order.Of = .{ .order = &order, .name = "the second starts" };
    const first = try connection.transaction(&.{"s"}, .readwrite, .{});
    defer first.releaseHeapOwnership();
    first.wake_hook = .{ .context = &begins, .call = Order.Of.note };
    while (order.count < 1) if (agent.drain() == 0) std.Thread.yield() catch {};
    const second = try connection.transaction(&.{"s"}, .readwrite, .{});
    defer second.releaseHeapOwnership();
    try put(try first.objectStore("s"), "value", idb.IDBKey.number(1));
    first.wake_hook = .{ .context = &written, .call = Order.Of.note };
    second.wake_hook = .{ .context = &starts, .call = Order.Of.note };
    first.writeCommit(agent.endpoint());
    while (order.count < 3) if (agent.drain() == 0) std.Thread.yield() catch {};
    // (HTML's database tasks run in the order that they were queued: ED 5.4 step 5, then 2.7.2.)
    for ([_][]const u8{ "the first starts", "the first is written", "the second starts" }, order.heard[0..3]) |expected, heard| try testing.expectEqualStrings(expected, heard);
    try testing.expectEqual(idb.IDBTransaction.CommitProgress.done, try first.startCommit(null));
    try second.abort();
}

test "two transactions that may run together start in the order in which they were made, however soon the browser lets the second" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var home = idb.IDBServer.init(testing.allocator);
    defer home.deinit();
    var one: Page = undefined;
    try one.start(&home);
    defer one.end();
    var agent = FakeAgent.init(testing.allocator);
    defer agent.deinit();
    const connection = try openWithStores(&one.server, &agent, "d");
    defer closed(connection);
    const first = try connection.transaction(&.{"s"}, .readonly, .{});
    defer first.releaseHeapOwnership();
    const second = try connection.transaction(&.{"s"}, .readonly, .{});
    defer second.releaseHeapOwnership();
    // The browser has let both start: what it says comes in order, and this is its answer to a later question. The script that made them
    // is not over, so that their agent has heard nothing.
    server_mod.freeInfos(testing.allocator, try one.server.databaseInfos(server_mod.firstPartyKey(origin), testing.allocator));
    // A request that is placed now goes behind the first one's.
    try testing.expect(!second.canStart());
    try testing.expect(!first.canStart());
    var order: Order = .{};
    var one_starts: Order.Of = .{ .order = &order, .name = "the first starts" };
    var other_starts: Order.Of = .{ .order = &order, .name = "the second starts" };
    first.wake_hook = .{ .context = &one_starts, .call = Order.Of.note };
    second.wake_hook = .{ .context = &other_starts, .call = Order.Of.note };
    while (order.count < 2) if (agent.drain() == 0) std.Thread.yield() catch {};
    for ([_][]const u8{ "the first starts", "the second starts" }, order.heard[0..2]) |expected, heard| try testing.expectEqualStrings(expected, heard);
    try testing.expect(first.canStart() and second.canStart());
    try first.commit();
    try second.commit();
}

test "a request is blocked by a connection that closes once it has heard versionchange, however soon" {
    if (comptime !ipc.built_in) return error.SkipZigTest;
    var home = idb.IDBServer.init(testing.allocator);
    defer home.deinit();
    var one: Page = undefined;
    try one.start(&home);
    defer one.end();
    var agent = FakeAgent.init(testing.allocator);
    defer agent.deinit();
    // The browser's own, of another thread than the relay's, and a page's.
    for ([_]*idb.IDBServer{ &one.server, &home }) |server| {
        const connection = try openWithStores(&one.server, &agent, "d");
        defer closed(connection);
        var heard = std.atomic.Value(bool).init(false);
        connection.version_change_hook = .{ .context = &heard, .call = struct {
            fn call(context: *anyopaque, _: u64, _: ?u64, _: bool) void {
                @as(*std.atomic.Value(bool), @ptrCast(@alignCast(context))).store(true, .release);
            }
        }.call };
        var deletion: Request = undefined;
        try deletion.begin(server, &agent, "d");
        defer deletion.done();
        const proceed = (try server.start(deletion.database, deletion.id, null, true, testing.allocator)).proceed;
        testing.allocator.free(proceed.local);
        agent.runUntil(&heard);
        // The page's next task, a timer's: before the request has asked.
        connection.closePending();
        try testing.expectEqual(1, one.server.currentVersion(connection.server_database.?));
        if (!server.awaitAcknowledgements(deletion.database, deletion.id)) deletion.advance();
        try testing.expect(server.isBlocked(deletion.database, deletion.id));
        if (!server.awaitCloses(deletion.database, deletion.id)) deletion.advance();
        try testing.expectEqual(1, server.deleteDatabase(deletion.database, null).old_version);
    }
}
