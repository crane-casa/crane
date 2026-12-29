//! IndexedDB for a page's process (GitHub #691): it has no database, and asks the browser's
//! process, which has those of the page's browser context (relay.zig).
//!
//! The cut is at the ordered store of bytes, not at the requests. A page's requests, its keys,
//! indexes and cursors run on the page's thread as they do in one process; a transaction reads
//! from a snapshot that the browser holds (`Reads`), and what it changed goes over whole as it
//! commits (`write`). What more than one page has a say in is decided in the browser alone: the
//! connection queue, the open connections, the order of transactions. The page's `IDBServer` keeps
//! records of its own requests, connections and transactions, for whom to tell, and hears each
//! decision (`News`). Of a database it has a copy of the definitions while a connection of its is
//! open: they change in an upgrade only, for which every connection has to be closed, and a store's
//! key generator comes with the start of each transaction that may use it.
//!
//! Chrome, Firefox and Safari cut at the requests: content/browser/indexed_db and
//! third_party/blink/public/mojom/indexeddb/indexeddb.mojom, dom/indexedDB/PBackgroundIDBDatabase.ipdl,
//! Source/WebKit/NetworkProcess/storage/NetworkStorageManager.messages.in. There the browser's side
//! has the values in the page's form and walks the indexes; here it has bytes, of which it knows
//! whose they are, and one implementation of the algorithms serves both forms of Crane.
//!
//! The browser trusts nothing of this: relay.zig checks each number, key and length.

const std = @import("std");
const Allocator = std.mem.Allocator;
const invariant = @import("invariant");
const ipc = @import("ipc");
const platform = @import("platform");
const StorageKey = @import("../standard.zig").StorageKey;
const backing_store = @import("backing_store.zig");
const stored_schema = @import("stored_schema.zig");
const server_mod = @import("server.zig");
const IDBServer = server_mod.IDBServer;
const UniqueIDBDatabase = server_mod.UniqueIDBDatabase;
const Endpoint = server_mod.Endpoint;
const IDBDatabase = @import("database.zig").IDBDatabase;
const IDBTransactionMode = @import("transaction.zig").IDBTransactionMode;
const IDBError = @import("errors.zig").IDBError;

pub const Id = server_mod.Id;

/// How many bytes of keys and values one answer has at most, but for one entry that is longer.
pub const most_bytes: usize = 1 << 20;

/// What can become of a question. The numbers in one are the page's: a database that it holds, a
/// request in a connection queue (`entry`), a connection, a transaction.
pub const Failure = platform.StoreError || error{ AbortError, VersionError };

pub const Question = union(enum) {
    /// The databases of a storage key.
    infos: []const u8,
    /// What a database's version is.
    version: Id,
    /// `IDBServer.start`.
    start: struct { entry: Id, requested: ?u64, is_deletion: bool },
    are_acknowledged: Id,
    is_blocked: Id,
    are_closed: Id,
    /// `IDBServer.openConnection`, for the request at the head of the queue.
    open: struct { database: Id, connection: Id, environment: u64, version: u64 },
    /// `IDBServer.deleteDatabase`, for the request at the head of the queue.
    delete: Id,
    /// Answered once what `delete` began has been written.
    is_deleted: Id,
    /// Whether a transaction has started, once all has been heard that was said before. Its
    /// `News.started` comes before the answer.
    has_started: Id,
    clear: []const u8,
    get: struct { transaction: Id, key: []const u8 },
    /// The first entries of `lower` <= key < `upper`, or the last ones, at most `most`.
    entries: struct { transaction: Id, lower: []const u8, upper: []const u8, is_reverse: bool, most: u32 },
    /// What a transaction changed. Answered once it has been written; where that succeeds it is
    /// over.
    write: struct { transaction: Id, ranges: []const backing_store.OwnedRange, changes: []const backing_store.Change },
};

/// What the page says and waits for nothing.
pub const Word = union(enum) {
    /// A database that is named by number from here on.
    hold: struct { database: Id, key: []const u8, name: []const u8 },
    let_go: Id,
    enqueue: struct { database: Id, entry: Id, environment: u64 },
    /// The request is done, or its agent goes.
    leave: Id,
    close: Id,
    begin: struct { transaction: Id, connection: Id, mode: IDBTransactionMode, scope: []const []const u8 },
    ends_by_itself: struct { transaction: Id, ends: bool },
    /// Committed or rolled back.
    finish: Id,
    /// The page has fired versionchange, or passed it over.
    acknowledge: Id,
    contend_waiting,
};

pub const Info = struct { name: []const u8, version: u64 };
/// An object store's definition as the store has it (stored_schema.zig).
pub const Definition = struct { store: u64, record: []const u8 };
pub const Pair = struct { key: []const u8, value: []const u8 };

pub const Answer = union(enum) {
    /// It is done.
    done,
    failure: Failure,
    yes: bool,
    version: u64,
    infos: []const Info,
    started: struct { old_version: u64, new_version: ?u64, is_change: bool },
    opened: struct { old_version: u64, store_id: u64, next_store_id: u64, definitions: []const Definition },
    deleted: struct { old_version: u64, is_writing: bool },
    value: ?[]const u8,
    entries: struct { entries: []const Pair, are_all: bool },
};

/// A store's key generator.
pub const Generator = struct { store: u64, current: u64 };

pub const News = union(enum) {
    advance: struct { database: Id, entry: Id },
    /// `change`: what `Word.acknowledge` names.
    versionchange: struct { database: Id, connection: Id, change: Id, old_version: u64, new_version: ?u64 },
    forced_close: struct { database: Id, connection: Id },
    started: struct { database: Id, transaction: Id, generators: []const Generator },
    /// `SinkOps.contend` for that environment.
    contend: u64,
};

const Asker = ipc.asking.Asker(.indexed_db, Question, Word, Answer, News);

fn lock(mutex: *std.Io.Mutex) void {
    std.Io.Threaded.mutexLockUncancelable(mutex);
}

fn unlock(mutex: *std.Io.Mutex) void {
    std.Io.Threaded.mutexUnlock(mutex);
}

/// The page's end.
pub const DatabaseChannel = struct {
    /// Thread-safe.
    allocator: Allocator,
    asker: *Asker,
    /// Held while news is told, so that the server does not end meanwhile. Before the
    /// server's lock, never within it.
    telling: std.Io.Mutex = .init,
    /// BORROWED, from `serve` to `leave`.
    server: ?*IDBServer = null,
    /// Under the server's lock: what the numbers of databases stand for.
    databases: std.AutoArrayHashMapUnmanaged(Id, *UniqueIDBDatabase) = .empty,
    /// How many `Written` are under way: what `leave` waits for.
    writing: std.atomic.Value(u32) = .init(0),

    /// Before `channel` runs.
    pub fn create(allocator: Allocator, channel: *ipc.Channel) Allocator.Error!*DatabaseChannel {
        const self = try allocator.create(DatabaseChannel);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .asker = undefined };
        self.asker = try .create(allocator, channel, .{ .context = self, .heard = heard });
        return self;
    }

    /// The channel runs no more, and nobody has the server.
    pub fn destroy(self: *DatabaseChannel) void {
        const allocator = self.allocator;
        self.asker.destroy();
        self.databases.deinit(allocator);
        allocator.destroy(self);
    }

    /// `server`'s databases are the browser's from now on. Before any realm has it, and after
    /// `attachPlatform`.
    pub fn serve(self: *DatabaseChannel, server: *IDBServer) void {
        lock(&self.telling);
        defer unlock(&self.telling);
        self.server = server;
        server.away = self;
        const backing = server.backingStore() orelse return;
        backing.away = self;
    }

    /// `server` ends: what is being written is waited for, and nobody hears any more.
    pub fn leave(self: *DatabaseChannel) void {
        while (true) {
            const left = self.writing.load(.acquire);
            if (left == 0) break;
            std.Io.Threaded.global_single_threaded.io().futexWaitTimeout(u32, &self.writing.raw, left, .none) catch {};
        }
        lock(&self.telling);
        defer unlock(&self.telling);
        self.server = null;
    }

    // ------------------------------------------------------------------ asking

    /// What comes of `question` (BORROWED), waited for, and to be let go. Never under the server's
    /// lock: news that comes before the answer takes it. error.Closed: the browser has gone.
    fn ask(self: *DatabaseChannel, question: Question) platform.StoreError!Asker.Answered {
        const answer = self.asker.askAndWait(question) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.TooLong => error.QuotaExceeded,
        };
        return answer orelse error.Closed;
    }

    /// Say `word` (BORROWED). Any thread, and under the server's lock where the order counts.
    pub fn say(self: *DatabaseChannel, word: Word) void {
        self.asker.note(word);
    }

    /// `question`'s yes or no; `otherwise` where there is none.
    fn askWhether(self: *DatabaseChannel, question: Question, otherwise: bool) bool {
        var answer = self.ask(question) catch return otherwise;
        defer answer.deinit();
        return if (answer.value == .yes) answer.value.yes else otherwise;
    }

    /// Why `answer` is not what was asked for: the browser's failure.
    fn failureOf(answer: Answer) Failure {
        return if (answer == .failure) answer.failure else error.Closed;
    }

    fn storeError(failure: Failure) platform.StoreError {
        return switch (failure) {
            error.AbortError, error.VersionError => error.Closed,
            else => |err| err,
        };
    }

    /// A transaction's reads from its snapshot in the browser.
    pub const Reads = struct {
        channel: *DatabaseChannel,
        transaction: Id,

        /// OWNED (`allocator`).
        pub fn get(self: Reads, allocator: Allocator, key: []const u8) platform.StoreError!?[]u8 {
            var answer = try self.channel.ask(.{ .get = .{ .transaction = self.transaction, .key = key } });
            defer answer.deinit();
            if (answer.value != .value) return storeError(failureOf(answer.value));
            return if (answer.value.value) |value| try allocator.dupe(u8, value) else null;
        }
    };

    /// A walk over the snapshot's entries of a range, some at a time.
    pub const Walk = struct {
        reads: Reads,
        /// BORROWED, as the walk's own bounds are.
        lower: []const u8,
        upper: []const u8,
        is_reverse: bool,
        /// How many to ask for next: more each time.
        most: u32,
        answer: ?Asker.Answered = null,
        at: usize = 0,

        const first_most = 16;
        const last_most = 4096;

        /// `bounds` has both, the lower inclusive and the upper exclusive: every range of
        /// IndexedDB's layout has.
        pub fn init(reads: Reads, bounds: backing_store.Bounds, direction: backing_store.Direction) Walk {
            invariant.assert(!bounds.lower_open and bounds.upper_open, @src());
            return .{ .reads = reads, .lower = bounds.lower.?, .upper = bounds.upper.?, .is_reverse = direction == .reverse, .most = first_most };
        }

        pub fn close(self: *Walk) void {
            if (self.answer) |*answer| answer.deinit();
            self.answer = null;
        }

        /// The next entry, OWNED (`allocator`).
        pub fn next(self: *Walk, allocator: Allocator) platform.StoreError!?platform.KeyValue {
            while (true) {
                if (self.answer) |*answer| {
                    const got = answer.value.entries;
                    if (self.at < got.entries.len) {
                        const entry = got.entries[self.at];
                        const key = try allocator.dupe(u8, entry.key);
                        errdefer allocator.free(key);
                        const value = try allocator.dupe(u8, entry.value);
                        self.at += 1;
                        return .{ .key = .from(key), .value = .from(value) };
                    }
                    if (got.are_all or got.entries.len == 0) return null;
                }
                try self.askForMore();
            }
        }

        fn askForMore(self: *Walk) platform.StoreError!void {
            var after: std.ArrayListUnmanaged(u8) = .empty;
            defer after.deinit(self.reads.channel.allocator);
            var lower = self.lower;
            var upper = self.upper;
            if (self.answer) |*answer| {
                const entries = answer.value.entries.entries;
                const last = entries[entries.len - 1].key;
                if (self.is_reverse) upper = last else {
                    // The least key behind it.
                    try after.appendSlice(self.reads.channel.allocator, last);
                    try after.append(self.reads.channel.allocator, 0);
                    lower = after.items;
                }
            }
            var more = try self.reads.channel.ask(.{ .entries = .{ .transaction = self.reads.transaction, .lower = lower, .upper = upper, .is_reverse = self.is_reverse, .most = self.most } });
            if (more.value != .entries) {
                defer more.deinit();
                return storeError(failureOf(more.value));
            }
            self.close();
            self.answer = more;
            self.at = 0;
            self.most = @min(self.most * 4, last_most);
        }
    };

    // ------------------------------------------------------------------ writing

    /// A job whose work is the browser's.
    const Written = struct {
        waiting: Asker.Waiting = .{ .answered = answered },
        channel: *DatabaseChannel,
        /// The sequence's reference of it (`CommitJob.finish`).
        job: *backing_store.CommitJob,

        fn answered(waiting: *Asker.Waiting, answer: ?Asker.Answered) void {
            const self: *Written = @fieldParentPtr("waiting", waiting);
            const channel = self.channel;
            const job = self.job;
            channel.allocator.destroy(self);
            var result: platform.StoreError!void = error.Closed;
            if (answer) |answered_with| {
                var its = answered_with;
                defer its.deinit();
                result = if (its.value == .done) {} else storeError(failureOf(its.value));
            }
            channel.settle(job, result);
        }
    };

    /// `job` has its answer. The server may end once it does not count.
    fn settle(self: *DatabaseChannel, job: *backing_store.CommitJob, result: platform.StoreError!void) void {
        job.settle(result);
        // (`leave` may be over, and this process's channel with it, once the number is read.)
        const word = &self.writing;
        if (word.fetchSub(1, .acq_rel) == 1) std.Io.Threaded.global_single_threaded.io().futexWake(u32, &word.raw, std.math.maxInt(u32));
    }

    fn askFor(self: *DatabaseChannel, job: *backing_store.CommitJob, question: Question) void {
        _ = self.writing.fetchAdd(1, .acq_rel);
        const written = self.allocator.create(Written) catch return self.settle(job, error.OutOfMemory);
        written.* = .{ .channel = self, .job = job };
        self.asker.ask(&written.waiting, question) catch |err| {
            self.allocator.destroy(written);
            self.settle(job, switch (err) {
                error.OutOfMemory => error.OutOfMemory,
                error.TooLong => error.QuotaExceeded,
            });
        };
    }

    /// `CommitJob.post`: `job`'s batch is `transaction`'s.
    pub fn write(self: *DatabaseChannel, job: *backing_store.CommitJob, transaction: Id) void {
        self.askFor(job, .{ .write = .{ .transaction = transaction, .ranges = job.ranges.items, .changes = job.changes.items } });
    }

    // ------------------------------------------------------- the server's questions

    /// With the server's lock: `database` is new here.
    pub fn hold(self: *DatabaseChannel, database: *UniqueIDBDatabase) Allocator.Error!void {
        const key = try database.storage_key.serialize(self.allocator);
        defer self.allocator.free(key);
        const number = database.server.nextId();
        try self.databases.put(self.allocator, number, database);
        database.number = number;
        self.say(.{ .hold = .{ .database = number, .key = key, .name = database.name } });
    }

    /// With the server's lock: nothing here refers to `database`.
    pub fn letGo(self: *DatabaseChannel, database: *UniqueIDBDatabase) void {
        // (Never held: no memory for it.)
        if (database.number == 0) return;
        _ = self.databases.swapRemove(database.number);
        self.say(.{ .let_go = database.number });
    }

    pub fn infos(self: *DatabaseChannel, storage_key: StorageKey, allocator: Allocator) Allocator.Error![]server_mod.DatabaseInfo {
        const key = try storage_key.serialize(self.allocator);
        defer self.allocator.free(key);
        var answer = self.ask(.{ .infos = key }) catch return error.OutOfMemory;
        defer answer.deinit();
        const its: []const Info = if (answer.value == .infos) answer.value.infos else return error.OutOfMemory;
        const copies = try allocator.alloc(server_mod.DatabaseInfo, its.len);
        var made: usize = 0;
        errdefer {
            for (copies[0..made]) |copy| allocator.free(copy.name);
            allocator.free(copies);
        }
        for (its, copies) |info, *copy| {
            copy.* = .{ .name = try allocator.dupe(u8, info.name), .version = info.version };
            made += 1;
        }
        return copies;
    }

    pub fn version(self: *DatabaseChannel, database: *UniqueIDBDatabase) u64 {
        var answer = self.ask(.{ .version = database.number }) catch return 0;
        defer answer.deinit();
        return if (answer.value == .version) answer.value.version else 0;
    }

    pub fn start(self: *DatabaseChannel, entry: Id, requested: ?u64, is_deletion: bool) Allocator.Error!IDBServer.Start {
        var answer = self.ask(.{ .start = .{ .entry = entry, .requested = requested, .is_deletion = is_deletion } }) catch return error.OutOfMemory;
        defer answer.deinit();
        return switch (answer.value) {
            .version => |old| .{ .version_error = old },
            // The browser tells every connection of this process itself, those of the caller's
            // thread too.
            .started => |its| .{ .proceed = .{ .old_version = its.old_version, .new_version = its.new_version, .change = its.is_change, .local = &.{} } },
            else => error.OutOfMemory,
        };
    }

    pub fn areAcknowledged(self: *DatabaseChannel, entry: Id) bool {
        return self.askWhether(.{ .are_acknowledged = entry }, true);
    }

    pub fn isBlocked(self: *DatabaseChannel, entry: Id) bool {
        return self.askWhether(.{ .is_blocked = entry }, false);
    }

    pub fn areClosed(self: *DatabaseChannel, entry: Id) bool {
        return self.askWhether(.{ .are_closed = entry }, true);
    }

    pub fn hasStarted(self: *DatabaseChannel, transaction: Id) bool {
        return self.askWhether(.{ .has_started = transaction }, false);
    }

    pub fn clear(self: *DatabaseChannel, storage_key: StorageKey) void {
        const key = storage_key.serialize(self.allocator) catch return;
        defer self.allocator.free(key);
        var answer = self.ask(.{ .clear = key }) catch return;
        answer.deinit();
    }

    /// `IDBServer.deleteDatabase` for the request `entry`.
    pub fn deleteDatabase(self: *DatabaseChannel, server: *IDBServer, entry: Id, notify: ?Endpoint) IDBServer.Deleted {
        var pending_notify = notify;
        defer if (pending_notify) |*endpoint| endpoint.release();
        var answer = self.ask(.{ .delete = entry }) catch return .{ .old_version = 0 };
        defer answer.deinit();
        if (answer.value != .deleted) return .{ .old_version = 0 };
        const its = answer.value.deleted;
        const backing = server.backingStore() orelse return .{ .old_version = its.old_version };
        if (!its.is_writing) return .{ .old_version = its.old_version };
        const job = backing.allocator.create(backing_store.CommitJob) catch return .{ .old_version = its.old_version };
        const is_told = pending_notify != null;
        job.* = .{ .backing = backing, .notify = pending_notify };
        pending_notify = null;
        self.askFor(job, .{ .is_deleted = entry });
        if (is_told) return .{ .old_version = its.old_version, .written = job };
        job.wait();
        job.take() catch {};
        return .{ .old_version = its.old_version };
    }

    /// `IDBServer.openConnection`.
    pub fn openConnection(self: *DatabaseChannel, server: *IDBServer, database: *UniqueIDBDatabase, wanted: u64, allocator: Allocator, endpoint: Endpoint) (Allocator.Error || IDBError)!IDBServer.Opened {
        const connection = connection: {
            var owned = endpoint;
            errdefer owned.release();
            const record = try server.allocator.create(server_mod.ConnectionRecord);
            errdefer server.allocator.destroy(record);
            const made = try allocator.create(IDBDatabase);
            errdefer allocator.destroy(made);
            made.* = IDBDatabase.init(allocator, database.name, wanted);
            // Its record is here before the browser has one: a versionchange may come right
            // behind the answer.
            server.lock();
            defer server.unlock();
            try database.connections.append(server.allocator, record);
            record.* = .{ .id = server.nextId(), .endpoint = owned, .client = .{ .context = made, .call = IDBDatabase.serverNote } };
            made.server_database = database;
            made.connection_id = record.id;
            database.holders += 1;
            break :connection made;
        };
        errdefer connection.releaseHeapOwnership();
        var answer = self.ask(.{ .open = .{
            .database = database.number,
            .connection = connection.connection_id,
            .environment = @intFromPtr(endpoint.environment),
            .version = wanted,
        } }) catch |err| return backing_store.idbError(err);
        defer answer.deinit();
        if (answer.value != .opened) return switch (failureOf(answer.value)) {
            error.AbortError => IDBError.AbortError,
            error.VersionError => IDBError.VersionError,
            else => |err| backing_store.idbError(err),
        };
        const its = answer.value.opened;
        server.lock();
        defer server.unlock();
        // Cleared since, and closed by force: the request begins anew.
        const mine = database.findConnection(connection.connection_id) orelse return IDBError.AbortError;
        mine.is_the_browsers = true;
        const has_others = for (database.connections.items) |record| {
            if (record != mine and record.is_the_browsers) break true;
        } else false;
        if (database.durable == null or !has_others) {
            const durable = try copyOf(server, database, answer.value);
            if (database.durable) |old| old.releaseHeapOwnership();
            database.durable = durable;
            // Its directory entry is the browser's to write.
            database.persisted = true;
        }
        connection.backing = database.durable;
        database.durable.?.retain();
        try connection.copyConnectionNames();
        return .{ .connection = connection, .old_version = its.old_version };
    }

    /// What `opened` says of `database`, as the server's durable one.
    fn copyOf(server: *IDBServer, database: *UniqueIDBDatabase, answer: Answer) (Allocator.Error || IDBError)!*IDBDatabase {
        const its = answer.opened;
        const durable = try server.allocator.create(IDBDatabase);
        const name = server.allocator.dupe(u8, database.name) catch |err| {
            server.allocator.destroy(durable);
            return err;
        };
        durable.* = IDBDatabase.init(server.allocator, name, its.old_version);
        errdefer durable.releaseHeapOwnership();
        durable.owned_name = name;
        durable.schema_mutex = &server.mutex;
        durable.store_id = its.store_id;
        durable.next_store_id = its.next_store_id;
        for (its.definitions) |definition| stored_schema.decodeStoreInto(durable, definition.store, definition.record) catch |err| return backing_store.idbError(err);
        return durable;
    }

    // -------------------------------------------------------------------- news

    /// On the channel's reading thread, whose no record is: each is told by a task of its loop.
    fn heard(context: *anyopaque, news: News) void {
        const self: *DatabaseChannel = @ptrCast(@alignCast(context));
        lock(&self.telling);
        defer unlock(&self.telling);
        const server = self.server orelse return;
        server.hearNews(self, news);
    }
};
