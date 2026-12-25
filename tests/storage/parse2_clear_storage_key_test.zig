//! A storage key's databases cleared while they are open (IDBServer.clear; Clear Site Data 4.2.5 step 3, GitHub #1169): none is there afterwards, no
//! matter who had a connection, what that one still writes is refused, a request that waits for it begins anew, and nothing of another key goes.
const std = @import("std");
const testing = std.testing;
const idb = @import("storage").indexeddb;
const server_mod = idb.server;
const FakeAgent = @import("idb_fake_agent.zig").FakeAgent;
const Signal = @import("idb_fake_agent.zig").Signal;

const allocator = testing.allocator;
const cleared = server_mod.firstPartyKey("https://shop.test");
/// The same origin in a frame of another site's page.
const elsewhere: server_mod.StorageKey = .initBorrowed("https://shop.test", "https://bank.test", true);

/// Open `name` of `key` at version 1; one that was not there gets the store "s" with the record 1.
fn open(server: *idb.IDBServer, endpoint: server_mod.Endpoint, key: server_mod.StorageKey, name: []const u8) !*idb.IDBDatabase {
    const database = try server.uniqueDatabase(key, name);
    defer server.release(database);
    const opened = try server.openConnection(database, 1, true, allocator, endpoint);
    const connection = opened.connection;
    errdefer connection.releaseHeapOwnership();
    if (opened.old_version == 1) return connection;
    var upgrade = idb.IDBTransaction.init(allocator, connection, &.{}, .versionchange);
    defer upgrade.deinit();
    try upgrade.register();
    connection.version_change_transaction = &upgrade;
    defer connection.version_change_transaction = null;
    const store = try connection.createObjectStore("s", .{});
    defer {
        store.deinit();
        allocator.destroy(store);
    }
    const put = try store.put("value", idb.IDBKey.number(1));
    allocator.destroy(put);
    try upgrade.commit();
    return connection;
}

fn end(connection: *idb.IDBDatabase) void {
    connection.version_change_hook = null;
    connection.closePending();
    connection.releaseHeapOwnership();
}

fn expectNames(server: *idb.IDBServer, key: server_mod.StorageKey, want: usize) !void {
    const infos = try server.databaseInfos(key, allocator);
    defer server_mod.freeInfos(allocator, infos);
    try testing.expectEqual(want, infos.len);
}

fn records(connection: *idb.IDBDatabase) !u64 {
    const transaction = try connection.transaction(&.{"s"}, .readonly, .{});
    defer {
        transaction.deinit();
        allocator.destroy(transaction);
    }
    const count = try (try transaction.objectStore("s")).recordCount(null);
    try transaction.commit();
    return count;
}

/// Hears that its connection was closed by force.
const Closed = struct {
    heard: std.atomic.Value(u32) = .init(0),

    fn hook(self: *Closed) idb.IDBDatabase.VersionChangeHook {
        return .{ .context = self, .call = versionChange, .forced_close = forcedClose };
    }
    fn versionChange(_: *anyopaque, _: u64, _: ?u64, _: bool) void {
        @panic("nobody is asked");
    }
    fn forcedClose(context: *anyopaque) void {
        const self: *Closed = @ptrCast(@alignCast(context));
        _ = self.heard.fetchAdd(1, .release);
    }
};

test "a storage key's databases go whoever has them open, and what a connection still writes is refused (GitHub #1169)" {
    var server = idb.IDBServer.init(allocator);
    defer server.deinit();
    var agent = FakeAgent.init(allocator);
    defer agent.deinit();
    const old = try open(&server, agent.endpoint(), cleared, "one");
    defer end(old);
    var closed: Closed = .{};
    old.version_change_hook = closed.hook();
    end(try open(&server, agent.endpoint(), cleared, "nobody has it open"));
    const kept = try open(&server, agent.endpoint(), elsewhere, "one");
    defer end(kept);
    var not_closed: Closed = .{};
    kept.version_change_hook = not_closed.hook();
    const write = try old.transaction(&.{"s"}, .readwrite, .{});
    defer {
        write.deinit();
        allocator.destroy(write);
    }
    const put = try (try write.objectStore("s")).put("late", idb.IDBKey.number(2));
    allocator.destroy(put);

    server.clear(cleared);
    try expectNames(&server, cleared, 0);
    try expectNames(&server, elsewhere, 1);
    try testing.expectEqual(1, closed.heard.load(.acquire));
    try testing.expectEqual(0, not_closed.heard.load(.acquire));
    try testing.expectError(error.InvalidStateError, old.transaction(&.{"s"}, .readonly, .{}));

    // The name is free for a new database at once, whose transactions wait for none of the old one's, and whose records are its own.
    const new = try open(&server, agent.endpoint(), cleared, "one");
    defer end(new);
    try testing.expectError(error.AbortError, write.commit());
    try testing.expectEqual(1, try records(new));
    try testing.expectEqual(1, try records(kept));
    try expectNames(&server, cleared, 1);
    // Its connection is heard of no more.
    server.clear(cleared);
    try testing.expectEqual(1, closed.heard.load(.acquire));
}

test "a request that waits for a connection of a database that goes begins anew (GitHub #1169)" {
    var server = idb.IDBServer.init(allocator);
    defer server.deinit();
    var agent = FakeAgent.init(allocator);
    defer agent.deinit();
    const old = try open(&server, agent.endpoint(), cleared, "one");
    defer end(old);
    const database = try server.uniqueDatabase(cleared, "one");
    defer server.release(database);
    var signal: Signal = .{};
    const waiting = try server.enqueue(database, agent.endpoint(), signal.client());
    const started = try server.start(database, waiting.id, 2, false, allocator);
    allocator.free(started.proceed.local);
    try testing.expectEqual(1, started.proceed.old_version);
    try testing.expect(!server.awaitCloses(database, waiting.id));

    server.clear(cleared);
    try testing.expectEqual(1, signal.notes);
    try testing.expectError(error.AbortError, server.openConnection(database, 2, true, allocator, agent.endpoint()));
    const again = try server.start(database, waiting.id, null, false, allocator);
    allocator.free(again.proceed.local);
    try testing.expectEqual(0, again.proceed.old_version);
    try testing.expectEqual(1, again.proceed.new_version);
    const opened = try server.openConnection(database, 1, true, allocator, agent.endpoint());
    defer end(opened.connection);
    server.dequeue(database, waiting.id);
}

test "an upgrade whose agent has ended keeps nobody waiting once its database is gone (GitHub #1169)" {
    var server = idb.IDBServer.init(allocator);
    defer server.deinit();
    var agent = FakeAgent.init(allocator);
    defer agent.deinit();
    const database = try server.uniqueDatabase(cleared, "one");
    defer server.release(database);
    var first: Signal = .{};
    var second: Signal = .{};
    const upgrading = try server.enqueue(database, agent.endpoint(), first.client());
    const started = try server.start(database, upgrading.id, 1, false, allocator);
    allocator.free(started.proceed.local);
    const opened = try server.openConnection(database, 1, true, allocator, agent.endpoint());
    var upgrade = idb.IDBTransaction.init(allocator, opened.connection, &.{}, .versionchange);
    try upgrade.register();
    const behind = try server.enqueue(database, agent.endpoint(), second.client());
    server.withdraw(database, upgrading.id);
    try testing.expectEqual(0, second.notes);

    server.clear(cleared);
    try testing.expectEqual(1, second.notes);
    server.dequeue(database, behind.id);
    // The rollback of what is not there any more.
    try upgrade.abort();
    upgrade.deinit();
    end(opened.connection);
}

/// A connection of another thread: told there, by a task of its loop.
const Holder = struct {
    server: *idb.IDBServer,
    opened: std.atomic.Value(bool) = .init(false),
    may_end: std.atomic.Value(bool) = .init(false),
    closed: Closed = .{},
    before: u32 = 0,
    failed: ?anyerror = null,

    fn run(self: *Holder) void {
        self.steps() catch |err| {
            self.failed = err;
            self.opened.store(true, .release);
        };
    }

    fn steps(self: *Holder) !void {
        var agent = FakeAgent.init(allocator);
        defer agent.deinit();
        const connection = try open(self.server, agent.endpoint(), cleared, "one");
        defer end(connection);
        connection.version_change_hook = self.closed.hook();
        self.opened.store(true, .release);
        while (!self.may_end.load(.acquire)) std.Thread.yield() catch {};
        self.before = self.closed.heard.load(.acquire);
        _ = agent.drain();
    }
};

test "a connection of another thread hears that it was closed on its own (GitHub #1169)" {
    var server = idb.IDBServer.init(allocator);
    defer server.deinit();
    var holder: Holder = .{ .server = &server };
    const thread = try std.Thread.spawn(.{}, Holder.run, .{&holder});
    while (!holder.opened.load(.acquire)) std.Thread.yield() catch {};
    if (holder.failed == null) server.clear(cleared);
    const left = expectNames(&server, cleared, 0);
    holder.may_end.store(true, .release);
    thread.join();
    if (holder.failed) |err| return err;
    try left;
    try testing.expectEqual(0, holder.before);
    try testing.expectEqual(1, holder.closed.heard.load(.acquire));
}
