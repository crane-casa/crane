//! The browser's end of a page's process's IndexedDB (GitHub #691): one relay for each
//! process, which is to `IDBServer` one agent more. It has a request, a connection or a transaction
//! in the server for each that the page has (away.zig), tells the page what the server says of
//! them, and reads and writes the store for it.
//!
//! THE THREAD. A relay has a thread of its own, made as its process first says something of
//! IndexedDB, and all that the process says runs there in the order said: a read may wait for the disk,
//! which neither the thread that reads the channel may nor the storage sequence, where it
//! would stand behind every commit. The server knows the relay's records by that thread
//! (`Endpoint`), and tells them by a job on it.
//!
//! WHAT A PAGE'S PROCESS MAY SAY. Anything: it may be another program than Crane's by now. Each
//! number is looked up among what this relay has. One that stands for nothing is answered as gone,
//! for the browser itself may have closed what it stood for. What no such process says ends it
//! (`error.Malformed`): a key outside the stores of its started transaction, an upgrade or a
//! deletion of a database that others have open, a definition that cannot be read. Of a readwrite
//! transaction's definitions the key generators alone are taken, and the directory is written here.
//! (Which storage keys a process may name is known once each has one site: GitHub #691.)
//!
//! THE END. However the process ends, `destroy` ends what it had, in the order in which an agent
//! ends (server.zig, AGENT END): a write that was under way is waited for, every other
//! transaction leaves the scheduler with nothing written, its requests leave their queues, its
//! connections close; and whoever waited for one of them goes on.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ipc = @import("ipc");
const platform = @import("platform");
const StorageKey = @import("../standard.zig").StorageKey;
const sequence_mod = @import("../sequence.zig");
const Job = sequence_mod.Job;
const StorageSequence = sequence_mod.StorageSequence;
const away = @import("away.zig");
const backing_store = @import("backing_store.zig");
const stored_schema = @import("stored_schema.zig");
const server_mod = @import("server.zig");
const IDBServer = server_mod.IDBServer;
const UniqueIDBDatabase = server_mod.UniqueIDBDatabase;
const Endpoint = server_mod.Endpoint;
const database_mod = @import("database.zig");
const IDBDatabase = database_mod.IDBDatabase;
const IDBTransactionMode = @import("transaction.zig").IDBTransactionMode;
const log = std.log.scoped(.indexeddb);

const Id = server_mod.Id;

const Answerer = ipc.asking.Answerer(.indexed_db, away.Question, away.Word, away.Answer, away.News);

/// What a question comes to where it is not answered.
const Failure = away.Failure || error{Malformed};

fn MapOf(comptime T: type) type {
    return std.AutoArrayHashMapUnmanaged(u64, T);
}

pub const DatabaseRelay = struct {
    /// Thread-safe.
    allocator: Allocator,
    /// The owner's, until `destroy`, and one for each record of the server that names the relay.
    refs: std.atomic.Value(u32) = .init(1),
    /// BORROWED: the browser context's, which outlives its pages.
    server: *IDBServer,
    answerer: *Answerer,
    sequence: StorageSequence,
    /// The channel's reading thread's: `sequence` has its thread.
    runs: bool = false,

    // The relay's thread's from here on. The numbers are the page's.
    databases: MapOf(*Database) = .empty,
    environments: MapOf(*Environment) = .empty,
    entries: MapOf(*Entry) = .empty,
    connections: MapOf(*Connection) = .empty,
    transactions: MapOf(*Transaction) = .empty,
    /// The versionchange events that the page has not acknowledged, by the relay's number for each.
    owed: MapOf(Owed) = .empty,
    last_change: Id = 0,
    /// It said what no such process says: nothing of it is heard any more.
    is_refused: bool = false,

    /// Before `channel` runs.
    pub fn create(allocator: Allocator, server: *IDBServer, channel: *ipc.Channel) Allocator.Error!*DatabaseRelay {
        const self = try allocator.create(DatabaseRelay);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .server = server, .answerer = undefined, .sequence = .init(allocator) };
        self.answerer = try .create(allocator, channel, .{ .context = self, .asked = asked, .noted = noted });
        return self;
    }

    /// Once the channel runs no more.
    pub fn destroy(self: *DatabaseRelay) void {
        if (self.runs) {
            var last: Last = .{ .relay = self };
            self.sequence.post(&last.job);
            self.sequence.stop();
        }
        self.release();
    }

    fn release(self: *DatabaseRelay) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        const allocator = self.allocator;
        self.answerer.release();
        allocator.destroy(self);
    }

    // ---------------------------------------------------------------- the thread

    /// `destroy`'s, on its stack.
    const Last = struct {
        job: Job = .{ .run = run, .drop = drop },
        relay: *DatabaseRelay,

        fn run(job: *Job) void {
            const self: *Last = @fieldParentPtr("job", job);
            self.relay.end();
        }
        fn drop(_: *Job) void {}
    };

    /// One thing that the process said, or a task of the server's.
    const Heard = struct {
        job: Job = .{ .run = run, .drop = drop },
        relay: *DatabaseRelay,
        what: union(enum) {
            question: struct { id: ipc.asking.Id, asked: Answerer.Asked },
            word: Answerer.Noted,
            /// BORROWED relay: the sink's reference is its poster's.
            task: server_mod.Task,
        },

        fn run(job: *Job) void {
            const self: *Heard = @fieldParentPtr("job", job);
            const relay = self.relay;
            switch (self.what) {
                .question => |*its| {
                    if (!relay.is_refused) relay.answerTo(its.id, &its.asked.value);
                    its.asked.deinit();
                },
                .word => |*its| {
                    if (!relay.is_refused) relay.hear(&its.value) catch |err| relay.refuse(err);
                    its.deinit();
                },
                .task => |task| task.run(task.data),
            }
            relay.allocator.destroy(self);
        }

        /// The process has gone.
        fn drop(job: *Job) void {
            const self: *Heard = @fieldParentPtr("job", job);
            const allocator = self.relay.allocator;
            switch (self.what) {
                .question => |*its| its.asked.deinit(),
                .word => |*its| its.deinit(),
                .task => |task| task.drop(task.data),
            }
            allocator.destroy(self);
        }
    };

    /// On the channel's reading thread: `what` for the relay's.
    fn handOn(self: *DatabaseRelay, what: @FieldType(Heard, "what")) ipc.wire.Error!void {
        if (!self.runs) {
            self.sequence.start() catch return error.OutOfMemory;
            self.runs = true;
        }
        const its = try self.allocator.create(Heard);
        its.* = .{ .relay = self, .what = what };
        self.sequence.post(&its.job);
    }

    fn asked(context: *anyopaque, id: ipc.asking.Id, question: Answerer.Asked) ipc.wire.Error!void {
        const self: *DatabaseRelay = @ptrCast(@alignCast(context));
        self.handOn(.{ .question = .{ .id = id, .asked = question } }) catch |err| {
            var its = question;
            its.deinit();
            return err;
        };
    }

    fn noted(context: *anyopaque, word: Answerer.Noted) ipc.wire.Error!void {
        const self: *DatabaseRelay = @ptrCast(@alignCast(context));
        self.handOn(.{ .word = word }) catch |err| {
            var its = word;
            its.deinit();
            return err;
        };
    }

    /// The process is ended: it said what no such process says, or there is no memory for what it
    /// said and waits for nothing.
    fn refuse(self: *DatabaseRelay, err: Failure) void {
        self.is_refused = true;
        if (err != error.Malformed) log.err("a page's process is cut off: {s}", .{@errorName(err)});
        self.answerer.refuse();
    }

    // -------------------------------------------------- as an agent of the server

    /// Its records' endpoint: OWNED.
    fn endpoint(self: *DatabaseRelay, environment: ?*const Environment) Endpoint {
        _ = self.refs.fetchAdd(1, .monotonic);
        return .{ .thread = std.Thread.getCurrentId(), .sink = self, .ops = &sink_ops, .environment = environment };
    }

    const sink_ops: server_mod.SinkOps = .{ .post = postToSink, .retain = retainSink, .release = releaseSink, .contend = contend };

    fn postToSink(sink: *anyopaque, task: server_mod.Task) bool {
        const self: *DatabaseRelay = @ptrCast(@alignCast(sink));
        const its = self.allocator.create(Heard) catch {
            task.drop(task.data);
            return false;
        };
        its.* = .{ .relay = self, .what = .{ .task = task } };
        self.sequence.post(&its.job);
        return true;
    }

    fn retainSink(sink: *anyopaque) void {
        const self: *DatabaseRelay = @ptrCast(@alignCast(sink));
        _ = self.refs.fetchAdd(1, .monotonic);
    }

    fn releaseSink(sink: *anyopaque) void {
        const self: *DatabaseRelay = @ptrCast(@alignCast(sink));
        self.release();
    }

    /// Any thread, the server's lock held, and with it a record that names `environment`.
    fn contend(sink: *anyopaque, environment: *const anyopaque) void {
        const self: *DatabaseRelay = @ptrCast(@alignCast(sink));
        const its: *const Environment = @ptrCast(@alignCast(environment));
        self.answerer.tell(.{ .contend = its.number });
    }

    // ------------------------------------------------------------------ records

    /// A page or a worker of the process, for `SinkOps.contend` and for which of the server's
    /// records are one's.
    const Environment = struct {
        number: u64,
        /// How many requests and connections name it.
        uses: u32 = 0,
    };

    fn environmentOf(self: *DatabaseRelay, number: u64) Allocator.Error!*Environment {
        const found = try self.environments.getOrPut(self.allocator, number);
        if (!found.found_existing) found.value_ptr.* = self.allocator.create(Environment) catch |err| {
            _ = self.environments.swapRemove(number);
            return err;
        } else return found.value_ptr.*;
        found.value_ptr.*.* = .{ .number = number };
        return found.value_ptr.*;
    }

    fn leaveEnvironment(self: *DatabaseRelay, environment: *Environment) void {
        environment.uses -= 1;
        if (environment.uses != 0) return;
        _ = self.environments.swapRemove(environment.number);
        self.allocator.destroy(environment);
    }

    const Database = struct {
        number: Id,
        /// Held.
        record: *UniqueIDBDatabase,
        /// The process's, and its requests' and connections'.
        uses: u32 = 1,
    };

    fn leaveDatabase(self: *DatabaseRelay, database: *Database) void {
        database.uses -= 1;
        if (database.uses != 0) return;
        self.server.release(database.record);
        self.allocator.destroy(database);
    }

    /// A request in a connection queue.
    const Entry = struct {
        relay: *DatabaseRelay,
        number: Id,
        /// The server's.
        id: Id,
        database: *Database,
        environment: *Environment,
        /// A deletion's write, until it is over, and what came of it.
        deletion: ?*backing_store.CommitJob = null,
        result: platform.StoreError!void = {},
        /// Who waits for that.
        waiting: ?ipc.asking.Id = null,

        fn told(context: *anyopaque, note: server_mod.Note) void {
            const self: *Entry = @ptrCast(@alignCast(context));
            if (note == .advance) self.relay.answerer.tell(.{ .advance = .{ .database = self.database.number, .entry = self.number } });
        }

        fn deletionWritten(context: *anyopaque) void {
            const self: *Entry = @ptrCast(@alignCast(context));
            const job = self.deletion orelse return;
            self.deletion = null;
            self.result = job.take();
            const id = self.waiting orelse return;
            self.waiting = null;
            self.tellResult(id);
        }

        fn tellResult(self: *const Entry, id: ipc.asking.Id) void {
            self.relay.answerer.answer(id, if (self.result) |_| .done else |err| .{ .failure = err });
        }
    };

    fn dropEntry(self: *DatabaseRelay, entry: *Entry) void {
        _ = self.entries.swapRemove(entry.number);
        self.server.withdraw(entry.database.record, entry.id);
        if (entry.deletion) |job| job.abandon();
        if (entry.waiting) |id| self.answerer.answer(id, .done);
        self.leaveEnvironment(entry.environment);
        self.leaveDatabase(entry.database);
        self.allocator.destroy(entry);
    }

    const Connection = struct {
        relay: *DatabaseRelay,
        number: Id,
        /// The server's.
        id: Id,
        database: *Database,
        environment: *Environment,
        /// What it opened: a lease of its own (`deinit`), beside the server's that owns it.
        durable: *IDBDatabase,
        /// The version that it was opened to raise the database to, until that is done.
        upgrade: ?u64,
        /// The process's hold, and its transactions'.
        uses: u32 = 1,

        fn told(context: *anyopaque, note: server_mod.Note) void {
            const self: *Connection = @ptrCast(@alignCast(context));
            const relay = self.relay;
            switch (note) {
                .versionchange => |change| {
                    const number = relay.owe(self.database.record, change.entry) catch return relay.server.acknowledge(self.database.record, change.entry);
                    relay.answerer.tell(.{ .versionchange = .{
                        .database = self.database.number,
                        .connection = self.number,
                        .change = number,
                        .old_version = change.old_version,
                        .new_version = change.new_version,
                    } });
                },
                .forced_close => relay.answerer.tell(.{ .forced_close = .{ .database = self.database.number, .connection = self.number } }),
                else => {},
            }
        }
    };

    fn leaveConnection(self: *DatabaseRelay, connection: *Connection) void {
        connection.uses -= 1;
        if (connection.uses != 0) return;
        connection.durable.deinit();
        self.leaveEnvironment(connection.environment);
        self.leaveDatabase(connection.database);
        self.allocator.destroy(connection);
    }

    /// The process closes `connection`: it stays in the server until its last transaction is over.
    fn dropConnection(self: *DatabaseRelay, connection: *Connection) void {
        _ = self.connections.swapRemove(connection.number);
        self.server.closePending(connection.database.record, connection.id);
        self.leaveConnection(connection);
    }

    const Owed = struct {
        /// Held.
        database: *UniqueIDBDatabase,
        /// The request that waits, the server's number.
        entry: Id,
    };

    fn owe(self: *DatabaseRelay, database: *UniqueIDBDatabase, entry: Id) Allocator.Error!Id {
        self.last_change += 1;
        try self.owed.put(self.allocator, self.last_change, .{ .database = database, .entry = entry });
        self.server.retain(database);
        return self.last_change;
    }

    fn acknowledge(self: *DatabaseRelay, change: Id) void {
        const its = (self.owed.fetchSwapRemove(change) orelse return).value;
        self.server.acknowledge(its.database, its.entry);
        self.server.release(its.database);
    }

    const Transaction = struct {
        relay: *DatabaseRelay,
        number: Id,
        /// The server's. Null: its connection was closed by force, or it is over there.
        id: ?Id,
        connection: *Connection,
        mode: IDBTransactionMode,
        /// OWNED: the names of its stores, until it starts, and then their numbers.
        scope: [][]u8,
        stores: []u64 = &.{},
        has_started: bool = false,
        /// Its snapshot, and its changes as they are written.
        reads: ?*backing_store.Transaction = null,
        /// Its write, until that is over, and what it is to be answered to.
        job: ?*backing_store.CommitJob = null,
        writes: ?ipc.asking.Id = null,
        /// What the definitions are once that is written.
        next: ?Definitions = null,
        /// The page has done with it before it heard what came of the write: its connection was closed
        /// by force.
        is_left: bool = false,

        fn told(context: *anyopaque, note: server_mod.Note) void {
            const self: *Transaction = @ptrCast(@alignCast(context));
            if (note == .wake) self.relay.tryStart(self) catch |err| self.relay.refuse(err);
        }

        fn written(context: *anyopaque) void {
            const self: *Transaction = @ptrCast(@alignCast(context));
            const job = self.job orelse return;
            self.job = null;
            self.relay.settle(self, job.take());
            if (self.is_left) self.relay.dropTransaction(self);
        }

        /// Whether it may read and write in the store `store`.
        fn has(self: *const Transaction, store: u64) bool {
            return self.mode == .versionchange or std.mem.indexOfScalar(u64, self.stores, store) != null;
        }
    };

    /// `transaction` is over: written, or nothing of it is.
    fn dropTransaction(self: *DatabaseRelay, transaction: *Transaction) void {
        _ = self.transactions.swapRemove(transaction.number);
        if (transaction.next) |*next| next.deinit(self.server.allocator);
        if (transaction.reads) |reads| reads.destroy();
        if (transaction.id) |id| self.server.finishTransaction(transaction.connection.database.record, id, null);
        if (transaction.mode == .versionchange) transaction.connection.upgrade = null;
        for (transaction.scope) |name| self.allocator.free(name);
        self.allocator.free(transaction.scope);
        self.allocator.free(transaction.stores);
        self.leaveConnection(transaction.connection);
        self.allocator.destroy(transaction);
    }

    /// The process has gone.
    fn end(self: *DatabaseRelay) void {
        // In the order made: one that waited for another finds it over.
        while (self.transactions.count() != 0) {
            var first = self.transactions.values()[0];
            for (self.transactions.values()) |its| if (its.number < first.number) {
                first = its;
            };
            if (first.job) |job| {
                job.wait();
                first.is_left = false;
                Transaction.written(first);
            }
            self.dropTransaction(first);
        }
        while (self.entries.count() != 0) self.dropEntry(self.entries.values()[self.entries.count() - 1]);
        while (self.owed.count() != 0) self.acknowledge(self.owed.keys()[0]);
        while (self.connections.count() != 0) self.dropConnection(self.connections.values()[0]);
        while (self.databases.pop()) |its| self.leaveDatabase(its.value);
        inline for (.{ "databases", "environments", "entries", "connections", "transactions", "owed" }) |name| @field(self, name).deinit(self.allocator);
    }

    // -------------------------------------------------------------------- words

    fn hear(self: *DatabaseRelay, word: *const away.Word) Failure!void {
        switch (word.*) {
            .hold => |its| {
                const key = StorageKey.parse(its.key) orelse return error.Malformed;
                const found = try self.databases.getOrPut(self.allocator, its.database);
                if (found.found_existing) return error.Malformed;
                errdefer _ = self.databases.swapRemove(its.database);
                const database = try self.allocator.create(Database);
                errdefer self.allocator.destroy(database);
                const record = self.server.uniqueDatabase(key, its.name) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    error.SecurityError => return error.Malformed,
                };
                database.* = .{ .number = its.database, .record = record };
                found.value_ptr.* = database;
            },
            .let_go => |number| self.leaveDatabase((self.databases.fetchSwapRemove(number) orelse return).value),
            .enqueue => |its| try self.enqueue(its.database, its.entry, its.environment),
            .leave => |number| self.dropEntry(self.entries.get(number) orelse return),
            .close => |number| self.dropConnection(self.connections.get(number) orelse return),
            .begin => |*its| try self.begin(its),
            .ends_by_itself => |its| {
                const transaction = self.transactions.get(its.transaction) orelse return;
                if (transaction.id) |id| self.server.setEndsByItself(transaction.connection.database.record, id, its.ends);
            },
            .finish => |number| {
                const transaction = self.transactions.get(number) orelse return;
                if (transaction.job != null) transaction.is_left = true else self.dropTransaction(transaction);
            },
            .acknowledge => |change| self.acknowledge(change),
            .contend_waiting => self.server.contendWaiting(),
        }
    }

    fn enqueue(self: *DatabaseRelay, database_number: Id, number: Id, environment_number: u64) Failure!void {
        const database = self.databases.get(database_number) orelse return error.Malformed;
        const found = try self.entries.getOrPut(self.allocator, number);
        if (found.found_existing) return error.Malformed;
        errdefer _ = self.entries.swapRemove(number);
        const entry = try self.allocator.create(Entry);
        errdefer self.allocator.destroy(entry);
        const environment = try self.environmentOf(environment_number);
        environment.uses += 1;
        errdefer self.leaveEnvironment(environment);
        entry.* = .{ .relay = self, .number = number, .id = undefined, .database = database, .environment = environment };
        const queued = try self.server.enqueue(database.record, self.endpoint(environment), .{ .context = entry, .call = Entry.told });
        entry.id = queued.id;
        database.uses += 1;
        found.value_ptr.* = entry;
        if (queued.head) Entry.told(entry, .advance);
    }

    fn begin(self: *DatabaseRelay, its: *const @FieldType(away.Word, "begin")) Failure!void {
        const connection = self.connections.get(its.connection) orelse return error.Malformed;
        // An upgrade is the first of the connection that was opened for it, which alone is open.
        if ((its.mode == .versionchange) != (connection.upgrade != null)) return error.Malformed;
        if (connection.upgrade != null and connection.uses != 1) return error.Malformed;
        const found = try self.transactions.getOrPut(self.allocator, its.transaction);
        if (found.found_existing) return error.Malformed;
        errdefer _ = self.transactions.swapRemove(its.transaction);
        const transaction = try self.allocator.create(Transaction);
        errdefer self.allocator.destroy(transaction);
        const scope = try self.allocator.alloc([]u8, its.scope.len);
        var made: usize = 0;
        errdefer {
            for (scope[0..made]) |name| self.allocator.free(name);
            self.allocator.free(scope);
        }
        for (its.scope, scope) |name, *copy| {
            copy.* = try self.allocator.dupe(u8, name);
            made += 1;
        }
        transaction.* = .{ .relay = self, .number = its.transaction, .id = null, .connection = connection, .mode = its.mode, .scope = scope };
        transaction.id = self.server.createTransaction(connection.database.record, connection.id, its.mode, scope, .{ .context = transaction, .call = Transaction.told }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // Closed by force: the page is about to hear so.
            error.InvalidStateError => null,
        };
        connection.uses += 1;
        found.value_ptr.* = transaction;
        // (From here on it is the server's too, and goes as any other.)
        self.tryStart(transaction) catch |err| self.refuse(err);
    }

    /// Whether `transaction` can start now, which its page then hears.
    fn tryStart(self: *DatabaseRelay, transaction: *Transaction) Failure!void {
        const id = transaction.id orelse return;
        if (transaction.has_started or !self.server.tryStart(transaction.connection.database.record, id)) return;
        var generators: std.ArrayListUnmanaged(away.Generator) = .empty;
        defer generators.deinit(self.allocator);
        if (transaction.mode != .versionchange) {
            const stores = try self.allocator.alloc(u64, transaction.scope.len);
            errdefer self.allocator.free(stores);
            const durable = transaction.connection.durable;
            durable.lockSchema();
            defer durable.unlockSchema();
            for (transaction.scope, stores) |name, *store| {
                const metadata = durable.object_stores.getPtr(name) orelse return error.Malformed;
                store.* = metadata.record_data.definition_id;
                if (transaction.mode == .readwrite) try generators.append(self.allocator, .{ .store = store.*, .current = metadata.record_data.key_generator });
            }
            transaction.stores = stores;
        }
        transaction.has_started = true;
        self.answerer.tell(.{ .started = .{ .database = transaction.connection.database.number, .transaction = transaction.number, .generators = generators.items } });
    }

    // ---------------------------------------------------------------- questions

    fn answerTo(self: *DatabaseRelay, id: ipc.asking.Id, question: *const away.Question) void {
        self.look(id, question) catch |err| switch (err) {
            error.Malformed => self.refuse(err),
            else => |failure| self.answerer.answer(id, .{ .failure = failure }),
        };
    }

    fn look(self: *DatabaseRelay, id: ipc.asking.Id, question: *const away.Question) Failure!void {
        const server = self.server;
        switch (question.*) {
            .infos => |key| {
                const found = try server.databaseInfos(try keyOf(key), self.allocator);
                defer server_mod.freeInfos(self.allocator, found);
                const infos = try self.allocator.alloc(away.Info, found.len);
                defer self.allocator.free(infos);
                for (found, infos) |its, *info| info.* = .{ .name = its.name, .version = its.version };
                self.answerer.answer(id, .{ .infos = infos });
            },
            .version => |number| self.answerer.answer(id, .{ .version = server.currentVersion((try self.databaseOf(number)).record) }),
            .start => |its| {
                const entry = try self.entryOf(its.entry);
                const database = entry.database.record;
                if (!server.isHead(database, entry.id)) return error.Malformed;
                // (Every connection of this process is told as those of others are.)
                switch (try server.start(database, entry.id, its.requested, its.is_deletion, self.allocator)) {
                    .version_error => |old| self.answerer.answer(id, .{ .version = old }),
                    .proceed => |go| {
                        defer self.allocator.free(go.local);
                        self.answerer.answer(id, .{ .started = .{ .old_version = go.old_version, .new_version = go.new_version, .is_change = go.change } });
                    },
                }
            },
            .are_acknowledged => |number| {
                const entry = try self.entryOf(number);
                self.answerer.answer(id, .{ .yes = server.awaitAcknowledgements(entry.database.record, entry.id) });
            },
            .is_blocked => |number| {
                const entry = try self.entryOf(number);
                self.answerer.answer(id, .{ .yes = server.isBlocked(entry.database.record, entry.id) });
            },
            .are_closed => |number| {
                const entry = try self.entryOf(number);
                self.answerer.answer(id, .{ .yes = server.awaitCloses(entry.database.record, entry.id) });
            },
            .open => |*its| try self.open(id, its),
            .delete => |number| {
                const entry = try self.entryOf(number);
                const database = entry.database.record;
                if (!server.isHead(database, entry.id) or !server.isAlone(database) or entry.deletion != null) return error.Malformed;
                const deleted = server.deleteDatabase(database, if (server.writesOnSequence()) self.endpoint(entry.environment) else null);
                if (deleted.written) |job| {
                    entry.deletion = job;
                    job.waiter = .{ .context = entry, .call = Entry.deletionWritten };
                }
                self.answerer.answer(id, .{ .deleted = .{ .old_version = deleted.old_version, .is_writing = deleted.written != null } });
            },
            .is_deleted => |number| {
                const entry = try self.entryOf(number);
                if (entry.deletion == null) return entry.tellResult(id);
                if (entry.waiting != null) return error.Malformed;
                entry.waiting = id;
            },
            .clear => |key| {
                server.clear(try keyOf(key));
                self.answerer.answer(id, .done);
            },
            .get => |its| {
                const transaction = try self.startedOf(its.transaction);
                if (!transaction.has(storeOf(its.key) orelse return error.Malformed) or its.key.len == head_length) return error.Malformed;
                if (!isOf(transaction, its.key)) return error.Malformed;
                const reads = try readsOf(transaction);
                const value = try reads.get(self.allocator, its.key);
                defer if (value) |bytes| self.allocator.free(bytes);
                self.answerer.answer(id, .{ .value = value });
            },
            .entries => |*its| try self.entriesOf(id, its),
            .write => |*its| try self.write(id, its),
        }
    }

    fn keyOf(bytes: []const u8) error{Malformed}!StorageKey {
        const key = StorageKey.parse(bytes) orelse return error.Malformed;
        return if (key.isOpaque()) error.Malformed else key;
    }

    fn databaseOf(self: *DatabaseRelay, number: Id) error{Closed}!*Database {
        return self.databases.get(number) orelse error.Closed;
    }

    fn entryOf(self: *DatabaseRelay, number: Id) error{Closed}!*Entry {
        return self.entries.get(number) orelse error.Closed;
    }

    /// The transaction `number`, which has started and is not over.
    fn startedOf(self: *DatabaseRelay, number: Id) error{ Closed, Malformed }!*Transaction {
        const transaction = self.transactions.get(number) orelse return error.Closed;
        if (transaction.id == null) return error.Closed;
        if (!transaction.has_started or transaction.writes != null) return error.Malformed;
        return transaction;
    }

    fn open(self: *DatabaseRelay, id: ipc.asking.Id, its: *const @FieldType(away.Question, "open")) Failure!void {
        const server = self.server;
        const database = try self.databaseOf(its.database);
        const record = database.record;
        // For its request at the head of the queue, and to raise the version only where nobody
        // has the database open.
        for (self.entries.values()) |entry| {
            if (entry.database == database and server.isHead(record, entry.id)) break;
        } else return error.Malformed;
        const found = try self.connections.getOrPut(self.allocator, its.connection);
        if (found.found_existing) return error.Malformed;
        errdefer _ = self.connections.swapRemove(its.connection);
        const connection = try self.allocator.create(Connection);
        errdefer self.allocator.destroy(connection);
        const environment = try self.environmentOf(its.environment);
        environment.uses += 1;
        errdefer self.leaveEnvironment(environment);
        const was_alone = server.isAlone(record);
        const opened = server.openRecord(record, its.version, self.endpoint(environment), .{ .context = connection, .call = Connection.told, .acknowledges = true }) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.AbortError => error.AbortError,
            error.VersionError => error.VersionError,
            else => error.Io,
        };
        connection.* = .{ .relay = self, .number = its.connection, .id = opened.id, .database = database, .environment = environment, .durable = opened.durable, .upgrade = if (its.version > opened.old_version) its.version else null };
        errdefer {
            server.closePending(record, opened.id);
            opened.durable.deinit();
        }
        if (connection.upgrade != null and !was_alone) return error.Malformed;
        try self.tellOpened(id, opened.durable, opened.old_version);
        database.uses += 1;
        found.value_ptr.* = connection;
    }

    fn tellOpened(self: *DatabaseRelay, id: ipc.asking.Id, durable: *IDBDatabase, old_version: u64) Failure!void {
        var definitions: std.ArrayListUnmanaged(away.Definition) = .empty;
        defer {
            for (definitions.items) |definition| self.allocator.free(definition.record);
            definitions.deinit(self.allocator);
        }
        var next_store_id: u64 = undefined;
        {
            durable.lockSchema();
            defer durable.unlockSchema();
            next_store_id = durable.next_store_id;
            try definitions.ensureTotalCapacity(self.allocator, durable.object_stores.count());
            var stores = durable.object_stores.valueIterator();
            while (stores.next()) |metadata| definitions.appendAssumeCapacity(.{
                .store = metadata.record_data.definition_id,
                .record = try stored_schema.encodeStore(self.allocator, metadata),
            });
        }
        self.answerer.answer(id, .{ .opened = .{ .old_version = old_version, .store_id = durable.store_id, .next_store_id = next_store_id, .definitions = definitions.items } });
    }

    fn readsOf(transaction: *Transaction) Failure!*backing_store.Transaction {
        if (transaction.reads) |reads| return reads;
        const backing = transaction.relay.server.backingStore() orelse return error.Io;
        const reads = try backing.begin();
        reads.revoked = &transaction.connection.durable.revoked;
        transaction.reads = reads;
        return reads;
    }

    /// A tag, a database and a store: how the key of a record, of an index's entry and of a reverse
    /// row begins (backing_store.zig, LAYOUT).
    const head_length = 1 + 8 + 8;

    /// The store in whose rows `key` lies, if it is a key of such.
    fn storeOf(key: []const u8) ?u64 {
        if (key.len < head_length) return null;
        switch (key[0]) {
            backing_store.tag_record, backing_store.tag_index, backing_store.tag_reverse => {},
            else => return null,
        }
        return std.mem.readInt(u64, key[9..17], .big);
    }

    /// Whether `key`, of such a row, is of `transaction`'s database and of one of its stores.
    fn isOf(transaction: *const Transaction, key: []const u8) bool {
        const store = storeOf(key) orelse return false;
        return std.mem.readInt(u64, key[1..9], .big) == transaction.connection.durable.store_id and transaction.has(store);
    }

    /// Whether every key of `lower` <= key < `upper` is in one kind of rows of one of its stores.
    fn isRangeOf(transaction: *const Transaction, lower: []const u8, upper: []const u8) bool {
        if (!isOf(transaction, lower) or std.mem.order(u8, lower, upper) == .gt) return false;
        // The first key behind them all.
        var last: [head_length]u8 = lower[0..head_length].*;
        var place: usize = head_length;
        while (last[place - 1] == 0xFF) place -= 1;
        last[place - 1] += 1;
        return std.mem.order(u8, upper, last[0..place]) != .gt;
    }

    fn entriesOf(self: *DatabaseRelay, id: ipc.asking.Id, its: *const @FieldType(away.Question, "entries")) Failure!void {
        const transaction = try self.startedOf(its.transaction);
        // (An empty range may lie anywhere.)
        if (std.mem.order(u8, its.lower, its.upper) != .lt) return self.answerer.answer(id, .{ .entries = .{ .entries = &.{}, .are_all = true } });
        if (!isRangeOf(transaction, its.lower, its.upper)) return error.Malformed;
        const reads = try readsOf(transaction);
        var arena_state: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        var found: std.ArrayListUnmanaged(away.Pair) = .empty;
        var bytes: usize = 0;
        var walk = try reads.iterate(.{ .lower = its.lower, .upper = its.upper, .upper_open = true }, if (its.is_reverse) .reverse else .forward);
        defer walk.close();
        const are_all = while (found.items.len < @max(1, its.most) and bytes < away.most_bytes) {
            const entry = (try walk.next(arena)) orelse break true;
            bytes += entry.key.len + entry.value.len;
            try found.append(arena, .{ .key = entry.key, .value = entry.value });
        } else false;
        self.answerer.answer(id, .{ .entries = .{ .entries = found.items, .are_all = are_all } });
    }

    // ------------------------------------------------------------------ a write

    /// A database's definitions as an upgrade leaves them, or what a readwrite transaction leaves of
    /// its stores' key generators.
    const Definitions = union(enum) {
        /// In the server's allocator.
        upgrade: struct { version: u64, next_store_id: u64, stores: IDBDatabase.Schema },
        generators: []away.Generator,

        fn deinit(self: *Definitions, allocator: Allocator) void {
            switch (self.*) {
                .upgrade => |*its| IDBDatabase.deinitSchema(&its.stores, allocator),
                .generators => |generators| allocator.free(generators),
            }
        }
    };

    fn write(self: *DatabaseRelay, id: ipc.asking.Id, its: *const @FieldType(away.Question, "write")) Failure!void {
        const transaction = try self.startedOf(its.transaction);
        if (transaction.mode == .readonly) return error.Malformed;
        for (its.ranges) |range| if (!isRangeOf(transaction, range.lower, range.upper)) return error.Malformed;
        const reads = try readsOf(transaction);
        // (Nothing is kept of a try before this one: it is over.)
        errdefer reads.rollback();
        const allocator = reads.gpa();
        try reads.ranges.ensureUnusedCapacity(allocator, its.ranges.len);
        for (its.ranges) |range| {
            const lower = try allocator.dupe(u8, range.lower);
            errdefer allocator.free(lower);
            reads.ranges.appendAssumeCapacity(.{ .lower = lower, .upper = try allocator.dupe(u8, range.upper) });
        }
        var next = try self.definitionsAfter(transaction, its.changes, reads);
        errdefer next.deinit(self.server.allocator);
        // One more for the directory.
        try reads.changes.ensureUnusedCapacity(allocator, its.changes.len + 1);
        for (its.changes) |change| {
            if (change.key.len != 0 and change.key[0] == backing_store.tag_schema) continue;
            if (change.key.len == head_length or !isOf(transaction, change.key)) return error.Malformed;
            try appendChange(reads, change.key, change.value);
        }
        if (transaction.next) |*old| old.deinit(self.server.allocator);
        transaction.next = next;
        transaction.writes = id;
        // Nothing fails from here on but the write.
        const backing = reads.backing;
        if (!backing.writesLater()) return self.settle(transaction, reads.commit());
        const job = reads.prepareCommit(self.endpoint(null), null) catch |err| return self.settle(transaction, err);
        transaction.job = job;
        job.waiter = .{ .context = transaction, .call = Transaction.written };
        job.post();
    }

    fn appendChange(reads: *backing_store.Transaction, key: []const u8, value: ?[]const u8) Allocator.Error!void {
        const allocator = reads.gpa();
        const owned_key = try allocator.dupe(u8, key);
        errdefer allocator.free(owned_key);
        try reads.changes.append(allocator, .{ .key = owned_key, .value = if (value) |bytes| try allocator.dupe(u8, bytes) else null });
    }

    /// What the definitions among `changes` make of the database's, and those rows into `reads`'
    /// batch: an upgrade's as they are, once each has been read, and a readwrite transaction's
    /// with nothing of theirs but the key generator.
    fn definitionsAfter(self: *DatabaseRelay, transaction: *Transaction, changes: []const backing_store.Change, reads: *backing_store.Transaction) Failure!Definitions {
        const server = self.server;
        const durable = transaction.connection.durable;
        const allocator = server.allocator;
        // Read into a database of nobody's.
        var made: IDBDatabase = .init(allocator, "", 0);
        defer IDBDatabase.deinitSchema(&made.object_stores, allocator);
        var said: MapOf(void) = .empty;
        defer said.deinit(allocator);
        var database_record: ?stored_schema.DatabaseRecord = null;
        for (changes) |change| {
            if (change.key.len == 0 or change.key[0] != backing_store.tag_schema) continue;
            // 02 db 00, or 02 db 01 store.
            if (change.key.len < 10 or std.mem.readInt(u64, change.key[1..9], .big) != durable.store_id) return error.Malformed;
            if (change.key.len == 10 and change.key[9] == 0x00) {
                if (transaction.mode != .versionchange or database_record != null) return error.Malformed;
                database_record = stored_schema.decodeDatabase(change.value orelse return error.Malformed) catch return error.Malformed;
                try appendChange(reads, change.key, change.value);
                continue;
            }
            if (change.key.len != 18 or change.key[9] != 0x01) return error.Malformed;
            const store = std.mem.readInt(u64, change.key[10..18], .big);
            if (!transaction.has(store) or (try said.getOrPut(allocator, store)).found_existing) return error.Malformed;
            if (change.value) |record| {
                stored_schema.decodeStoreInto(&made, store, record) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else error.Malformed;
            } else if (transaction.mode != .versionchange) return error.Malformed;
            if (transaction.mode == .versionchange) try appendChange(reads, change.key, change.value);
        }
        durable.lockSchema();
        defer durable.unlockSchema();
        if (transaction.mode == .readwrite) {
            const generators = try allocator.alloc(away.Generator, made.object_stores.count());
            errdefer allocator.free(generators);
            var i: usize = 0;
            var stores = durable.object_stores.valueIterator();
            while (stores.next()) |metadata| {
                const store = metadata.record_data.definition_id;
                if (!said.contains(store)) continue;
                const current = currentOf(&made, store);
                generators[i] = .{ .store = store, .current = current };
                i += 1;
                // Its row as the database has it, with that generator.
                const old = metadata.record_data.key_generator;
                metadata.record_data.key_generator = current;
                defer metadata.record_data.key_generator = old;
                const record = try stored_schema.encodeStore(allocator, metadata);
                defer allocator.free(record);
                const key = reads.buffer(.key);
                try backing_store.storeSchemaKey(key, reads.gpa(), durable.store_id, store);
                try appendChange(reads, key.items, record);
            }
            if (i != generators.len) return error.Malformed;
            return .{ .generators = generators };
        }
        const its = database_record orelse return error.Malformed;
        if (its.version != transaction.connection.upgrade) return error.Malformed;
        // The stores of which nothing was said are as they were.
        var kept = durable.object_stores.valueIterator();
        while (kept.next()) |metadata| {
            if (said.contains(metadata.record_data.definition_id)) continue;
            if (made.object_stores.contains(metadata.name)) return error.Malformed;
            var copy = try metadata.clone(allocator);
            errdefer copy.deinit(allocator);
            try made.object_stores.put(copy.name, copy);
        }
        // A database that the upgrade made is in the directory from now on.
        const record = transaction.connection.database.record;
        if (!record.persisted) {
            const kept_name = try record.directoryName(allocator);
            defer allocator.free(kept_name);
            const key = reads.buffer(.key);
            try backing_store.directoryKey(key, reads.gpa(), kept_name, record.name);
            var number: [8]u8 = undefined;
            std.mem.writeInt(u64, &number, durable.store_id, .big);
            try appendChange(reads, key.items, &number);
        }
        const stores = made.object_stores;
        made.object_stores = .init(allocator);
        return .{ .upgrade = .{ .version = its.version, .next_store_id = @max(its.next_store_id, durable.next_store_id), .stores = stores } };
    }

    fn currentOf(made: *IDBDatabase, store: u64) u64 {
        var stores = made.object_stores.valueIterator();
        while (stores.next()) |metadata| if (metadata.record_data.definition_id == store) return metadata.record_data.key_generator;
        return 1;
    }

    /// `transaction`'s write is over: where it succeeded it leaves the scheduler here, whatever
    /// becomes of its process, and its page is told.
    fn settle(self: *DatabaseRelay, transaction: *Transaction, result: platform.StoreError!void) void {
        const id = transaction.writes.?;
        result catch |err| {
            // The page rolls back, and says so (`Word.finish`).
            transaction.writes = null;
            if (transaction.reads) |reads| reads.rollback();
            return self.answerer.answer(id, .{ .failure = err });
        };
        const server = self.server;
        const record = transaction.connection.database.record;
        const durable = transaction.connection.durable;
        var next = transaction.next.?;
        transaction.next = null;
        defer next.deinit(server.allocator);
        var version: ?u64 = null;
        {
            server.lock();
            defer server.unlock();
            switch (next) {
                .upgrade => |*its| {
                    std.mem.swap(IDBDatabase.Schema, &durable.object_stores, &its.stores);
                    durable.next_store_id = its.next_store_id;
                    version = its.version;
                    // (Cleared since, it is not that database any more.)
                    if (!durable.revoked.load(.acquire)) record.persisted = true;
                },
                .generators => |generators| {
                    var stores = durable.object_stores.valueIterator();
                    while (stores.next()) |metadata| for (generators) |generator| {
                        if (generator.store == metadata.record_data.definition_id) metadata.record_data.key_generator = generator.current;
                    };
                },
            }
        }
        if (transaction.reads) |reads| reads.destroy();
        transaction.reads = null;
        const server_id = transaction.id.?;
        transaction.id = null;
        // The page hears of the end first, and then what starts for it: its events come in that order.
        var others = server.unschedule(record, server_id, version);
        self.answerer.answer(id, .done);
        server.deliver(&others);
    }
};
