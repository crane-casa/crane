//! A commit that was begun is the store's (GitHub #1471): `IDBTransaction.writeCommit` writes what the transaction changed before anybody is
//! told that it is over, and no abort takes it back. And the end of an environment (`IDBServer.endEnvironment`): its transactions are told in
//! the order they were made, and its requests leave the queue of their database, so that the next one runs.
const std = @import("std");
const testing = std.testing;
const idb = @import("storage").indexeddb;
const fakes = @import("idb_fake_agent.zig");
const FakeAgent = fakes.FakeAgent;
const Signal = fakes.Signal;

fn key() idb.server.StorageKey {
    return idb.server.firstPartyKey("https://begun.test");
}

const Fixture = struct {
    server: idb.IDBServer,
    agent: FakeAgent,
    database: *idb.server.UniqueIDBDatabase = undefined,
    page_context: u8 = 0,
    frame_context: u8 = 0,
    page: *idb.IDBDatabase = undefined,
    frame: *idb.IDBDatabase = undefined,

    /// A database with the store "s", and a connection of a page and one of its frame.
    fn start(self: *Fixture) !void {
        const allocator = testing.allocator;
        self.* = .{ .server = .init(allocator), .agent = .init(allocator) };
        self.database = try self.server.uniqueDatabase(key(), "d");
        self.page = (try self.server.openConnection(self.database, 1, false, allocator, self.endpoint(&self.page_context))).connection;
        var upgrade = idb.IDBTransaction.init(allocator, self.page, &.{}, .versionchange);
        defer upgrade.deinit();
        self.page.version_change_transaction = &upgrade;
        const store = try self.page.createObjectStore("s", .{});
        store.deinit();
        allocator.destroy(store);
        try upgrade.commit();
        self.page.version_change_transaction = null;
        self.frame = (try self.server.openConnection(self.database, 1, false, allocator, self.endpoint(&self.frame_context))).connection;
    }

    fn endpoint(self: *Fixture, environment: *const anyopaque) idb.server.Endpoint {
        var made = self.agent.endpoint();
        made.environment = environment;
        return made;
    }

    fn stop(self: *Fixture) void {
        self.frame.releaseHeapOwnership();
        self.page.releaseHeapOwnership();
        self.server.release(self.database);
        self.agent.deinit();
        self.server.deinit();
    }

    fn write(connection: *idb.IDBDatabase, value: []const u8) !*idb.IDBTransaction {
        const transaction = try connection.transaction(&.{"s"}, .readwrite, .{});
        errdefer release(transaction);
        try put(transaction, value);
        return transaction;
    }

    fn put(transaction: *idb.IDBTransaction, value: []const u8) !void {
        const request = try (try transaction.objectStore("s")).put(value, idb.IDBKey.number(1));
        request.deinit();
        testing.allocator.destroy(request);
    }

    fn release(transaction: *idb.IDBTransaction) void {
        transaction.deinit();
        testing.allocator.destroy(transaction);
    }

    /// What the store has, asked by the page.
    fn expectRecords(self: *Fixture, want: u64) !void {
        const reading = try self.page.transaction(&.{"s"}, .readonly, .{});
        defer release(reading);
        const request = try (try reading.objectStore("s")).count(idb.IDBKeyRange.unbounded());
        defer testing.allocator.destroy(request);
        defer request.deinit();
        try testing.expectEqual(want, request.result.?.count);
        try reading.commit();
    }
};

test "a commit that was begun is completed by whatever ends the transaction, and one that was not is taken back" {
    const Ends = enum { commit, abort_for_error, abort_by_force, released };
    for ([_]bool{ true, false }) |begun| for (std.enums.values(Ends)) |ends| {
        var fixture: Fixture = undefined;
        try fixture.start();
        defer fixture.stop();
        errdefer std.debug.print("begun {}, ended by {t}\n", .{ begun, ends });
        const transaction = try Fixture.write(fixture.frame, "value");
        transaction.state = .committing;
        if (begun) transaction.writeCommit(null);
        try testing.expectEqual(begun, transaction.commitBegun());
        switch (ends) {
            .commit => try testing.expectEqual(.done, try transaction.startCommit(null)),
            .abort_for_error => try transaction.abortForError(error.AbortError),
            .abort_by_force => transaction.abortByForce(),
            .released => {},
        }
        // (Closed by force, a commit that was begun is over in its owner's next task.)
        if (begun and ends == .abort_by_force) {
            try testing.expectEqual(.committing, transaction.state);
            _ = try transaction.startCommit(null);
        }
        if (ends != .released) try testing.expectEqual(.finished, transaction.state);
        Fixture.release(transaction);
        try fixture.expectRecords(@intFromBool(begun or ends == .commit));
    };
}

/// What an agent does for a transaction whose page has ended.
const Owner = struct {
    transaction: *idb.IDBTransaction,
    told: *std.ArrayListUnmanaged(u8),
    name: u8,
    commits: bool,

    fn hook(self: *Owner) idb.IDBTransaction.WakeHook {
        return .{ .context = self, .call = woken, .page_ended = ended };
    }

    fn woken(_: *anyopaque) void {}

    fn ended(context: *anyopaque) void {
        const self: *Owner = @ptrCast(@alignCast(context));
        self.told.append(testing.allocator, self.name) catch unreachable;
        if (self.commits and self.transaction.canStart()) {
            Fixture.put(self.transaction, "from the frame") catch unreachable;
            self.transaction.writeCommit(null);
        }
        self.transaction.abortForError(error.AbortError) catch unreachable;
    }
};

test "the end of an environment tells its transactions in the order they were made, and nobody else's" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();
    var told: std.ArrayListUnmanaged(u8) = .empty;
    defer told.deinit(testing.allocator);
    // The second of the frame's waits for its first, which is not to be committed; the page's waits for both.
    var owners: [3]Owner = undefined;
    for (&owners, [_]*idb.IDBDatabase{ fixture.frame, fixture.frame, fixture.page }, "abc", 0..) |*owner, connection, name, i| {
        const transaction = try connection.transaction(&.{"s"}, .readwrite, .{});
        owner.* = .{ .transaction = transaction, .told = &told, .name = name, .commits = i == 1 };
        transaction.wake_hook = owner.hook();
    }
    defer for (owners) |owner| Fixture.release(owner.transaction);
    try Fixture.put(owners[0].transaction, "not to be kept");
    try testing.expect(!owners[1].transaction.canStart() and !owners[2].transaction.canStart());
    fixture.server.endEnvironment(&fixture.frame_context);
    try testing.expectEqualStrings("ab", told.items);
    try testing.expect(owners[2].transaction.canStart());
    try owners[2].transaction.commit();
    try fixture.expectRecords(1);
    // Told once.
    fixture.server.endEnvironment(&fixture.frame_context);
    fixture.server.endEnvironment(null);
    try testing.expectEqualStrings("ab", told.items);
}

test "the end of an environment takes its requests out of their database's queue, and the next one runs" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();
    // Two of the frame's, the first at the head, and the page's behind them.
    var signals: [3]Signal = .{ .{}, .{}, .{} };
    var ids: [3]idb.server.Id = undefined;
    for (&ids, &signals, [_]*const anyopaque{ &fixture.frame_context, &fixture.frame_context, &fixture.page_context }) |*id, *signal, environment| {
        const queued = try fixture.server.enqueue(fixture.database, fixture.endpoint(environment), signal.client());
        id.* = queued.id;
    }
    fixture.server.endEnvironment(&fixture.frame_context);
    try testing.expectEqual(@as(usize, 1), signals[2].notes);
    try testing.expectEqual(@as(usize, 0), signals[0].notes);
    // The owner of a request that has left gives it back all the same.
    fixture.server.withdraw(fixture.database, ids[0]);
    fixture.server.dequeue(fixture.database, ids[1]);
    try testing.expectEqual(@as(usize, 1), signals[2].notes);
    fixture.server.dequeue(fixture.database, ids[2]);
}

test "a request in the middle of its upgrade leaves the queue once the upgrade is over" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();
    var first: Signal = .{};
    var next: Signal = .{};
    const upgrading = try fixture.server.enqueue(fixture.database, fixture.endpoint(&fixture.frame_context), first.client());
    var upgrade = idb.IDBTransaction.init(testing.allocator, fixture.frame, &.{}, .versionchange);
    defer upgrade.deinit();
    try upgrade.register();
    _ = try fixture.server.enqueue(fixture.database, fixture.endpoint(&fixture.page_context), next.client());
    // Nobody ends the transaction yet (it has no owner): the request keeps its place.
    fixture.server.endEnvironment(&fixture.frame_context);
    try testing.expectEqual(@as(usize, 0), next.notes);
    try upgrade.abort();
    try testing.expectEqual(@as(usize, 1), next.notes);
    fixture.server.withdraw(fixture.database, upgrading.id);
    try testing.expectEqual(@as(usize, 0), first.notes);
}
