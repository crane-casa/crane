//! Whoever is made to wait by another page or worker asks for it to be given up, should the back/forward cache keep it (GitHub #1475;
//! `SinkOps.contend`): a transaction behind those before it, a request behind the one at the head of its database's queue, and an upgrade or
//! a deletion that waits for a connection to close. Each asks once, and again when a page has been kept (`IDBServer.contendWaiting`): it may
//! have asked before there was a page to give up. Nobody asks for what is its own.
const std = @import("std");
const testing = std.testing;
const idb = @import("storage").indexeddb;
const fakes = @import("idb_fake_agent.zig");
const Signal = fakes.Signal;

const key = idb.server.firstPartyKey("https://contend.test");

/// An agent that writes down which of its environments it is asked for.
const Agent = struct {
    asked: std.ArrayListUnmanaged(u8) = .empty,
    /// One for each environment, whose letter it has.
    environments: [3]u8 = "abc".*,

    const ops: idb.server.SinkOps = .{ .post = post, .retain = nothing, .release = nothing, .contend = contend };

    fn endpoint(self: *Agent, i: usize) idb.server.Endpoint {
        return .{ .thread = std.Thread.getCurrentId(), .sink = self, .ops = &ops, .environment = &self.environments[i] };
    }

    fn contend(sink: *anyopaque, environment: *const anyopaque) void {
        const self: *Agent = @ptrCast(@alignCast(sink));
        self.asked.append(testing.allocator, @as(*const u8, @ptrCast(environment)).*) catch unreachable;
    }

    fn post(_: *anyopaque, task: idb.server.Task) bool {
        task.drop(task.data);
        return false;
    }

    fn nothing(_: *anyopaque) void {}

    fn expect(self: *Agent, want: []const u8) !void {
        try testing.expectEqualStrings(want, self.asked.items);
        self.asked.clearRetainingCapacity();
    }
};

/// A database with the stores "s" and "t", and a connection of each environment.
const Fixture = struct {
    server: idb.IDBServer,
    agent: Agent = .{},
    database: *idb.server.UniqueIDBDatabase = undefined,
    connections: [3]*idb.IDBDatabase = undefined,

    fn start(self: *Fixture) !void {
        const allocator = testing.allocator;
        self.* = .{ .server = .init(allocator) };
        self.database = try self.server.uniqueDatabase(key, "d");
        for (&self.connections, 0..) |*connection, i| {
            connection.* = (try self.server.openConnection(self.database, 1, false, allocator, self.agent.endpoint(i))).connection;
            if (i != 0) continue;
            var upgrade = idb.IDBTransaction.init(allocator, connection.*, &.{}, .versionchange);
            defer upgrade.deinit();
            connection.*.version_change_transaction = &upgrade;
            for ([_][]const u8{ "s", "t" }) |name| {
                const store = try connection.*.createObjectStore(name, .{});
                store.deinit();
                allocator.destroy(store);
            }
            try upgrade.commit();
            connection.*.version_change_transaction = null;
        }
    }

    fn stop(self: *Fixture) void {
        for (self.connections) |connection| connection.releaseHeapOwnership();
        self.server.release(self.database);
        self.server.deinit();
        self.agent.asked.deinit(testing.allocator);
    }

    fn begin(self: *Fixture, i: usize, store: []const u8, mode: @TypeOf(@as(idb.IDBTransaction, undefined).mode)) !*idb.IDBTransaction {
        return self.connections[i].transaction(&.{store}, mode, .{});
    }

    fn release(transaction: *idb.IDBTransaction) void {
        transaction.deinit();
        testing.allocator.destroy(transaction);
    }
};

test "a transaction that waits asks for the others before it that are in its way, once, and again when a page was kept" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();
    const own = try fixture.begin(0, "s", .readwrite);
    defer Fixture.release(own);
    const other = try fixture.begin(1, "s", .readwrite);
    defer Fixture.release(other);
    const elsewhere = try fixture.begin(1, "t", .readwrite);
    defer Fixture.release(elsewhere);
    const waiting = try fixture.begin(0, "s", .readonly);
    defer Fixture.release(waiting);
    // Those that run ask for nobody.
    try testing.expect(own.canStart() and elsewhere.canStart());
    try fixture.agent.expect("");
    // The first is its own, and the one of the other store is in nobody's way.
    for (0..2) |_| try testing.expect(!waiting.canStart());
    try fixture.agent.expect("b");
    try testing.expect(!other.canStart());
    try fixture.agent.expect("a");
    fixture.server.contendWaiting();
    try fixture.agent.expect("ab");
    // Two that only read are in nobody's way.
    try own.abortForError(error.AbortError);
    try other.abortForError(error.AbortError);
    try testing.expect(waiting.canStart());
    const reading = try fixture.begin(2, "s", .readonly);
    defer Fixture.release(reading);
    try testing.expect(reading.canStart());
    fixture.server.contendWaiting();
    try fixture.agent.expect("");
}

test "a transaction that is committing in a page that is kept is asked for once a request of it has failed, and not before" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();
    const first = try fixture.begin(2, "s", .readwrite);
    defer Fixture.release(first);
    const committing = try fixture.begin(1, "s", .readwrite);
    defer Fixture.release(committing);
    const waiting = try fixture.begin(0, "s", .readwrite);
    defer Fixture.release(waiting);
    // It waits for the first, and is over soon after that one.
    committing.state = .committing;
    committing.pageIsKept();
    try fixture.agent.expect("c");
    try testing.expect(!waiting.canStart());
    try fixture.agent.expect("c");
    fixture.server.contendWaiting();
    try fixture.agent.expect("cc");
    // It may begin, and has not begun to commit: what failed waits for its page's task.
    try first.abortForError(error.AbortError);
    committing.pageIsKept();
    try fixture.agent.expect("b");
    // One that nobody has committed is asked for from the start.
    committing.state = .inactive;
    committing.pageIsKept();
    fixture.server.contendWaiting();
    try fixture.agent.expect("b");
}

test "a request that waits asks for the one at the head of the queue, and one that waits for a close for whoever is closing" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();
    var signal: Signal = .{};
    const deletion = (try fixture.server.enqueue(fixture.database, fixture.agent.endpoint(0), signal.client())).id;
    _ = try fixture.server.enqueue(fixture.database, fixture.agent.endpoint(0), signal.client());
    try fixture.agent.expect("");
    _ = try fixture.server.enqueue(fixture.database, fixture.agent.endpoint(1), signal.client());
    try fixture.agent.expect("a");
    // A connection that is open is told by versionchange, and its page given up by that; one that was closed in the middle of a transaction
    // hears nothing any more.
    const unfinished = try fixture.begin(1, "s", .readwrite);
    fixture.connections[1].closePending();
    try testing.expect(!fixture.server.awaitCloses(fixture.database, deletion));
    try fixture.agent.expect("b");
    fixture.server.contendWaiting();
    try fixture.agent.expect("ba");
    Fixture.release(unfinished);
    fixture.server.contendWaiting();
    try fixture.agent.expect("a");
    fixture.server.endEnvironment(&fixture.agent.environments[0]);
    fixture.server.endEnvironment(&fixture.agent.environments[1]);
}
