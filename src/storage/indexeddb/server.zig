//! IndexedDB storage shared per Browser: one `IDBServer` per Browser (a
//! BrowserScope supplement), shared by every agent and thread of that
//! Browser - its pages and frames on the window thread, each worker and
//! service worker on a thread of its own. Two Browsers have two scopes, so
//! two servers: isolated between Browsers.
//!
//! Names from WebKit (Source/WebCore/Modules/indexeddb/server/): `IDBServer`
//! per session, `UniqueIDBDatabase` per (storage key, name) with its pending
//! open/delete requests, open connections and transactions. Blink does the
//! same jobs (IndexedDBContextImpl, BucketContext, ConnectionCoordinator,
//! PartitionedLockManager).
//!
//! What lives here, per (storage key, name): the canonical database
//! (version, schema, records - the durable `IDBDatabase`), the CONNECTION
//! QUEUE of open/delete requests (ED 2.8.2), the set of open connections,
//! and the TRANSACTION SCHEDULER's records (ED 2.7.2, creation order across
//! every connection). The server never points into an agent's memory beyond
//! the one callback context each record names, which its agent removes - on
//! its own thread - before freeing: agent natives (the connection's
//! IDBDatabase, IDBTransaction, IDBRequest and their wrappers) stay in the
//! agent and refer to server records by id.
//!
//! THE LOCK. One mutex per server guards the map, each database's version,
//! store-id counter and schema map, its queue, connection set and
//! transaction records. It is never held across script, an engine call, or
//! a post to a task sink: what must be told is collected under the lock and
//! told after it drops (`Deliveries`). Records and index data inside a
//! store are guarded by the scheduler instead: a request runs only inside a
//! started transaction whose scope holds its store, so one store's records
//! are touched concurrently only by readonly transactions (Blink's
//! PartitionedLockManager: shared/exclusive locks per object store, held
//! from a transaction's start to its finish).
//!
//! CROSS-AGENT DELIVERY (the cookie-listener model; lesson
//! architecture-a-threadlocal-listener-list-splits-a-browser-when-its-work-moves-threads).
//! Each record keeps its agent's thread and retained task sink. A note for a
//! record on the telling thread is told directly, after the lock drops; one
//! for another thread is a task posted to its sink, which finds its record by
//! id under the lock when it runs (gone: nothing), and whose drop end -
//! that loop ended - does what the record's absence requires (a
//! versionchange's acknowledgement).
//!
//! AGENT END. Records are removed by their own objects' ends, ordered so no
//! other agent observes what a rollback has not yet restored: a transaction
//! record finishes at the END of its backend commit or abort; a connection
//! whose close is pending stays in the set until its last transaction
//! finishes; an open request withdrawn mid-upgrade keeps the queue's head
//! until its upgrade transaction finishes, and only then does the queue
//! advance.
//!
//! A PROCESS FOR EACH PAGE (GitHub #691). In a page's process nothing of the
//! above is decided: `away` asks the browser's server, whose records of this
//! process relay.zig makes. The records here say whom to tell.
//!
//! Spec: https://w3c.github.io/IndexedDB/ (2.7.2 transaction scheduling,
//! 2.8.2 connection queues, 5.1 opening, 5.2 closing, 5.3 deleting).

const std = @import("std");
const invariant = @import("invariant");
const Allocator = std.mem.Allocator;
pub const StorageKey = @import("../standard.zig").StorageKey;

/// A key owning a copy of `key`'s parts (server allocator): the one place
/// the server copies a StorageKey - it keeps every part `equals` compares.
fn copyKey(allocator: Allocator, key: StorageKey) Allocator.Error!StorageKey {
    return key.clone(allocator);
}

/// The key of a top-level document of `origin` (BORROWED): what a native
/// caller with no environment - a test, the backend IDBFactory view - names
/// a database by.
pub fn firstPartyKey(origin: []const u8) StorageKey {
    return StorageKey.initBorrowed(origin, origin, false);
}
const database_mod = @import("database.zig");
const IDBDatabase = database_mod.IDBDatabase;
const IDBTransactionMode = @import("transaction.zig").IDBTransactionMode;
const IDBError = @import("errors.zig").IDBError;
const backing_store = @import("backing_store.zig");
const away_mod = @import("away.zig");
const stored_schema = @import("stored_schema.zig");
const platform = @import("platform");
const log = std.log.scoped(.indexeddb);

pub const Id = u64;

/// A task for another thread's loop: `run` on that thread, or `drop` (any
/// thread) when it will never run. The shape of runtime.CrossThreadTask,
/// which this module cannot name.
pub const Task = struct {
    run: *const fn (data: ?*anyopaque) void,
    drop: *const fn (data: ?*anyopaque) void,
    data: ?*anyopaque,
};

/// How to reach an agent's loop from another thread: its task sink's
/// operations (runtime.TaskSink's, through src/dom/indexeddb.zig).
pub const SinkOps = struct {
    /// Take `task` whatever happens: run it on the sink's thread, or drop it
    /// (here, on failure). Returns whether it was accepted.
    post: *const fn (sink: *anyopaque, task: Task) bool,
    /// Take one more reference.
    retain: *const fn (sink: *anyopaque) void,
    /// Give one reference back.
    release: *const fn (sink: *anyopaque) void,
    /// What `environment` has begun is in the way of another: where nothing
    /// of it runs, since the back/forward cache keeps its page, the page is
    /// given up. Any thread, the server's lock held: it asks and posts, and
    /// never calls back into the server. Null: nobody keeps anything.
    contend: ?*const fn (sink: *anyopaque, environment: *const anyopaque) void = null,
};

/// The agent a record belongs to: its thread, and its loop's sink.
pub const Endpoint = struct {
    thread: std.Thread.Id,
    /// A reference to the agent's task sink, OWNED by the record that holds
    /// this endpoint (released when the record goes). Null: the agent hears
    /// only what is told on its own thread (a realm with no sink).
    sink: ?*anyopaque = null,
    ops: ?*const SinkOps = null,
    /// The execution context (its realm, opaque here) a connection was made
    /// in: its end closes the connection (`closeEnvironment`). Null for a
    /// native caller's.
    environment: ?*const anyopaque = null,

    /// An endpoint for the calling thread, with no sink.
    pub fn here() Endpoint {
        return .{ .thread = std.Thread.getCurrentId() };
    }

    fn isHere(self: Endpoint) bool {
        return self.thread == std.Thread.getCurrentId();
    }

    /// Post `task` to the agent's loop: run there, or dropped (here, when
    /// it has no sink or its loop ended).
    pub fn post(self: Endpoint, task: Task) void {
        const sink = self.sink orelse return task.drop(task.data);
        _ = self.ops.?.post(sink, task);
    }

    /// Another waits for what this endpoint's environment has begun
    /// (`SinkOps.contend`).
    fn contend(self: Endpoint) void {
        const call = (self.ops orelse return).contend orelse return;
        call(self.sink orelse return, self.environment orelse return);
    }

    /// The same agent, for a holder of its own.
    fn shared(self: Endpoint) Endpoint {
        if (self.sink) |sink| self.ops.?.retain(sink);
        return self;
    }

    /// Give the sink reference back.
    pub fn release(self: *Endpoint) void {
        if (self.sink) |sink| self.ops.?.release(sink);
        self.sink = null;
    }
};

/// What the server tells a record. Runs on the record's thread, never under
/// the lock.
pub const Note = union(enum) {
    /// A connection-queue entry: run its next step - it reached the head,
    /// its versionchange events were acknowledged, or a connection it waits
    /// on closed.
    advance,
    /// A connection: fire versionchange (ED 5.1 step 10.2). `posted` is
    /// true when this runs as a task of its own (from another thread), so
    /// the callee enters its realm; false when the opener's own database
    /// task tells it on this thread.
    /// `entry`: the request whose it is (`Client.acknowledges`).
    versionchange: struct { old_version: u64, new_version: ?u64, posted: bool, entry: Id = 0 },
    /// A connection: it was closed by force (`IDBServer.clear`; ED 5.2 "close
    /// a database connection" with the forced flag). Its transactions abort,
    /// and it fires close. Told once, on its thread and wherever that was.
    forced_close,
    /// A transaction: it may be able to start now.
    wake,
    /// A transaction: its page, worker or Browser goes away
    /// (`IDBServer.endEnvironment`). On its thread.
    page_ended,
    /// A transaction: the back/forward cache keeps its page, whose tasks
    /// wait from here on (`IDBServer.keepEnvironment`). On its thread.
    page_kept,
};

/// The agent-side object a record tells. `context` stays valid while the
/// record exists: its agent removes the record, on the agent's thread,
/// before freeing it.
pub const Client = struct {
    context: *anyopaque,
    call: *const fn (context: *anyopaque, note: Note) void,
    /// It says itself when a versionchange was fired (`IDBServer.acknowledge`):
    /// a page's process, which `call` only tells of it. Never told by the
    /// requester (`Start.proceed.local`).
    acknowledges: bool = false,
};

/// IDBDatabaseInfo, OWNED: free with `freeInfos`.
pub const DatabaseInfo = struct { name: []u8, version: u64 };

pub fn freeInfos(allocator: Allocator, infos: []DatabaseInfo) void {
    for (infos) |info| allocator.free(info.name);
    allocator.free(infos);
}

const QueueEntry = struct {
    id: Id,
    endpoint: Endpoint,
    client: Client,
    /// Versionchange events posted to other threads and not yet
    /// acknowledged (ED 5.1 step 10.3 "wait for all of the events to be
    /// fired").
    pending_acks: u32 = 0,
    /// The entry waits for those acknowledgements: the last one advances it.
    awaiting_acks: bool = false,
    /// Some connections it tells itself, on its own thread (`Start.local`).
    has_local: bool = false,
    /// Connections were open once the last of the events had been fired, on
    /// another thread or in another process (5.1 step 10.4): it is blocked,
    /// though they may have closed by the time that it asks.
    was_blocked: bool = false,
    /// The entry waits for every connection to close (5.1 step 10.5, 5.3
    /// step 6): the last close advances it.
    awaiting_closes: bool = false,
    /// Its upgrade transaction, while it is unfinished.
    upgrade: ?Id = null,
    /// Its agent withdrew it mid-upgrade: it keeps the head, told nothing,
    /// until the upgrade transaction finishes (rolled back).
    abandoned: bool = false,
    /// The database went after the request had read its version
    /// (`IDBServer.clear`): it begins anew rather than open with that.
    cleared: bool = false,
};

pub const ConnectionRecord = struct {
    id: Id,
    endpoint: Endpoint,
    client: Client,
    /// close() was called, or its agent ended: no versionchange is fired at
    /// it, and it is closed once its last transaction finishes.
    close_pending: bool = false,
    open_transactions: u32 = 0,
    /// In a page's process: the browser has it too, and hears when it closes.
    is_the_browsers: bool = false,
};

const TransactionRecord = struct {
    id: Id,
    /// Outlives this record: a connection stays in the set until its last
    /// transaction finishes.
    connection: *ConnectionRecord,
    mode: IDBTransactionMode,
    /// OWNED (server allocator).
    scope: [][]u8,
    started: bool = false,
    /// In a page's process: the browser let it start. It has started once its
    /// agent hears so (`clientLocked`), in the order in which the browser said it: a
    /// request that a script places meanwhile would go ahead of those of a
    /// transaction made before, whose agent has a task to come that starts it.
    may_start: bool = false,
    /// It was made to wait, and those before it have been told
    /// (`IDBServer.contendLocked`).
    contended: bool = false,
    /// Its page is kept, and it is over all the same
    /// (`IDBTransaction.pageIsKept`).
    ends_by_itself: bool = false,
    client: Client,

    fn overlaps(self: *const TransactionRecord, other: *const TransactionRecord) bool {
        for (self.scope) |name| for (other.scope) |other_name| {
            if (std.mem.eql(u8, name, other_name)) return true;
        };
        return false;
    }

    /// ED 2.7.2: whether it cannot start before `earlier`, which was created
    /// before it and is unfinished, is over: an upgrade excludes every other,
    /// and two with an overlapping scope each other, two readonly ones aside.
    fn waitsFor(self: *const TransactionRecord, earlier: *const TransactionRecord) bool {
        if (self.mode == .readonly and earlier.mode == .readonly) return false;
        return self.mode == .versionchange or earlier.mode == .versionchange or self.overlaps(earlier);
    }

    /// Whether another page's or worker's is in its way, and will not be over
    /// by itself.
    fn isHeldUpBy(self: *const TransactionRecord, earlier: *const TransactionRecord) bool {
        return !earlier.ends_by_itself and self.connection.endpoint.environment != earlier.connection.endpoint.environment and self.waitsFor(earlier);
    }
};

/// One database name under one storage key: WebKit's UniqueIDBDatabase.
pub const UniqueIDBDatabase = struct {
    server: *IDBServer,
    /// OWNED (server allocator).
    storage_key: StorageKey,
    /// OWNED (server allocator).
    name: []u8,
    /// The older name of its storage key that the backing store's directory has
    /// it under, if it is there under one. BORROWED (`IDBServer.older_names`).
    older_name: ?[]const u8 = null,
    /// The canonical database - version, schema, records. Null while the
    /// database does not exist (never created, or deleted). One reference is
    /// the server's; every connection's `backing` holds another.
    durable: ?*IDBDatabase = null,
    queue: std.ArrayListUnmanaged(*QueueEntry) = .empty,
    connections: std.ArrayListUnmanaged(*ConnectionRecord) = .empty,
    /// Connections that were closed by force and whose agents have not heard
    /// yet (`Note.forced_close`): to every request and transaction they are
    /// closed.
    severed: std.ArrayListUnmanaged(*ConnectionRecord) = .empty,
    /// ED 2.7.2: creation order across every connection.
    transactions: std.ArrayListUnmanaged(*TransactionRecord) = .empty,
    /// Agent natives and tasks in flight that point at this record.
    holders: u32 = 0,
    /// Its directory entry and records are in the backing store (an
    /// upgrade committed it); false for one made and never committed.
    persisted: bool = false,
    /// In a page's process: what the browser calls it by (`DatabaseChannel.hold`).
    number: Id = 0,

    /// The name of its storage key in the backing store's directory. OWNED.
    pub fn directoryName(self: *const UniqueIDBDatabase, allocator: Allocator) Allocator.Error![]u8 {
        return if (self.older_name) |name| allocator.dupe(u8, name) else self.storage_key.serialize(allocator);
    }

    fn idle(self: *const UniqueIDBDatabase) bool {
        return self.holders == 0 and self.durable == null and self.queue.items.len == 0 and
            self.connections.items.len == 0 and self.severed.items.len == 0 and self.transactions.items.len == 0;
    }

    fn findEntry(self: *UniqueIDBDatabase, id: Id) ?*QueueEntry {
        for (self.queue.items) |entry| if (entry.id == id) return entry;
        return null;
    }
    pub fn findConnection(self: *UniqueIDBDatabase, id: Id) ?*ConnectionRecord {
        for (self.connections.items) |connection| if (connection.id == id) return connection;
        return null;
    }
    fn takeSevered(self: *UniqueIDBDatabase, id: Id) ?*ConnectionRecord {
        for (self.severed.items, 0..) |connection, index| if (connection.id == id) return self.severed.swapRemove(index);
        return null;
    }
    fn findTransaction(self: *UniqueIDBDatabase, id: Id) ?*TransactionRecord {
        for (self.transactions.items) |transaction| if (transaction.id == id) return transaction;
        return null;
    }
    fn head(self: *UniqueIDBDatabase) ?*QueueEntry {
        return if (self.queue.items.len == 0) null else self.queue.items[0];
    }

    /// ED 2.7.2: a transaction can start when no transaction created before
    /// it with an overlapping scope is unfinished (`waitsFor`). Finished
    /// records are gone, so every earlier record is unfinished.
    fn canStart(self: *UniqueIDBDatabase, record: *const TransactionRecord) bool {
        for (self.transactions.items) |earlier| {
            if (earlier == record) return true;
            if (record.waitsFor(earlier)) return false;
        }
        return true;
    }

    /// The durable database's version, or 0 when there is none.
    fn version(self: *const UniqueIDBDatabase) u64 {
        return if (self.durable) |durable| durable.version else 0;
    }
};

/// What to tell after the lock drops: a note for a record, by id. A local
/// note is looked up again when told (it may have gone meanwhile); a remote
/// one is posted as a task.
const Delivery = struct {
    database: *UniqueIDBDatabase,
    kind: enum { entry, connection, transaction },
    id: Id,
    note: Note,
    /// For a versionchange: the queue entry its acknowledgement goes to.
    ack_entry: Id = 0,
};

pub const Deliveries = struct {
    local: std.ArrayListUnmanaged(Delivery) = .empty,
    /// Posted tasks, made under the lock and posted after it, each with a
    /// reference to its sink: the record they go to may be gone by then, and
    /// its agent's loop with it.
    remote: std.ArrayListUnmanaged(struct { endpoint: Endpoint, task: Task }) = .empty,
    /// Endpoints of removed records, released after the lock: a sink's last
    /// reference closes it, and closing drops what it still holds - a drop
    /// that may come back here.
    releases: std.ArrayListUnmanaged(Endpoint) = .empty,
};

pub const IDBServer = struct {
    /// A Browser's databases are its Profile's when the Browser shares one
    /// (runtime.BrowserScope.ScopeOwner; lane conc1 B3): every renderer of
    /// a browser context opens the same databases, kept in the Profile's
    /// store platform (Profile.create attaches it).
    pub const scope_owner = .profile;

    /// Thread-safe (a BrowserScope supplement's).
    allocator: Allocator,
    mutex: std.Io.Mutex = .init,
    /// Every database a page opens enters this map and leaves it once
    /// nothing refers to it (`maybeForget`), and test pages name their
    /// databases uniquely: std's map never grew and kept its tombstones (a
    /// 1,069-file runner sample: starved in 45 of 258 samples), so each
    /// open of a new name walked the table (src/infra/tombstones.zig).
    databases: std.HashMapUnmanaged(Key, *UniqueIDBDatabase, KeyContext, std.hash_map.default_max_load_percentage) = .empty,
    /// Rehashes `databases` before an insert once its removals could take
    /// half the unused slots; under `mutex`, like the map. Values are
    /// `*UniqueIDBDatabase`, their own allocations, and every walk of the
    /// map holds the lock an insert needs.
    guard: @import("infra").tombstones.TombstoneGuard = .{},
    /// The storage keys whose databases the profile has under an older name,
    /// each with that name, both serialized (`keptNameLocked`). What went on
    /// under it stays there for this Browser: were its last database deleted
    /// while one is being made, a third would go under another name. OWNED.
    older_names: std.StringHashMapUnmanaged([]u8) = .empty,
    /// The storage key that was asked for last and has no older name there,
    /// serialized: nobody else writes to the profile as long as this Browser has
    /// it, so a page's next database does not look again. One key, so that all
    /// the sites that a crawler comes to leave nothing here. OWNED.
    asked_key: []u8 = &.{},
    next_id: Id = 1,
    /// Where every database's records are (backing_store.zig; lane prof1,
    /// D6 step 4): the Browser's store "indexeddb", given at Browser.init
    /// in both modes (`attachPlatform`).
    backing: ?backing_store.BackingStore = null,
    /// A server no Browser gave a platform (an engine-free test's): a
    /// platform state of its own, made on first use, so its databases run
    /// on the same engine (kit/memory_store).
    private_platform: ?*platform.BrowserPlatform = null,
    /// Guards `backing` and `private_platform` while they are made.
    backing_mutex: std.Io.Mutex = .init,
    /// In a page's process: the browser's server. BORROWED
    /// (`DatabaseChannel.serve`, before any realm).
    away: ?@import("ipc").Only(*away_mod.DatabaseChannel) = null,

    const Key = struct { storage_key: StorageKey, name: []const u8 };
    const KeyContext = struct {
        pub fn hash(_: KeyContext, key: Key) u64 {
            return std.hash.Wyhash.hash(key.storage_key.hash(), key.name);
        }
        pub fn eql(_: KeyContext, a: Key, b: Key) bool {
            return a.storage_key.equals(b.storage_key) and std.mem.eql(u8, a.name, b.name);
        }
    };

    /// A BrowserScope supplement's init.
    pub fn init(allocator: Allocator) IDBServer {
        return .{ .allocator = allocator };
    }

    /// With the Browser's scope, after every realm and loop of the Browser
    /// has ended: whatever is left has no agent remaining.
    pub fn deinit(self: *IDBServer) void {
        if (self.away) |away| away.leave();
        var it = self.databases.valueIterator();
        while (it.next()) |entry| self.destroyDatabase(entry.*);
        self.databases.deinit(self.allocator);
        var names = self.older_names.iterator();
        while (names.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            self.allocator.free(entry.value_ptr.*);
        }
        self.older_names.deinit(self.allocator);
        self.allocator.free(self.asked_key);
        if (self.private_platform) |browser| platform.destroyBrowserPlatform(browser);
    }

    /// The Browser's platform state, whose store "indexeddb" holds its
    /// databases: kit/memory_store with no profile directory, kit/sqlite
    /// with one. Browser.init's, before any realm.
    pub fn attachPlatform(self: *IDBServer, browser: *platform.BrowserPlatform) backing_store.Error!void {
        std.Io.Threaded.mutexLockUncancelable(&self.backing_mutex);
        defer std.Io.Threaded.mutexUnlock(&self.backing_mutex);
        invariant.assert(self.backing == null, @src());
        self.backing = try backing_store.BackingStore.init(self.allocator, browser);
    }

    /// The Browser's storage sequence (lane prof2): every commit of its
    /// databases, and every deletion, is written there from now on.
    /// profile_stores.attach's, for a Browser with a profile directory,
    /// after `attachPlatform` and before any realm.
    pub fn attachSequence(self: *IDBServer, sequence: *@import("../sequence.zig").StorageSequence) void {
        std.Io.Threaded.mutexLockUncancelable(&self.backing_mutex);
        defer std.Io.Threaded.mutexUnlock(&self.backing_mutex);
        if (self.backing) |*backing| backing.sequence = sequence;
    }

    /// Whether commits and deletions are written on the storage sequence:
    /// the caller then gives its agent's endpoint, to be told when.
    pub fn writesOnSequence(self: *IDBServer) bool {
        const backing = self.backingStore() orelse return false;
        return backing.writesLater();
    }

    fn ignoreEvent(context: ?*anyopaque, event: *const platform.PlatformEvent) callconv(.c) void {
        _ = .{ context, event };
    }

    /// The backing store: the Browser's, or - for a server no Browser gave
    /// a platform - one of its own, made now. Null only when it cannot be
    /// made.
    pub fn backingStore(self: *IDBServer) ?*backing_store.BackingStore {
        std.Io.Threaded.mutexLockUncancelable(&self.backing_mutex);
        defer std.Io.Threaded.mutexUnlock(&self.backing_mutex);
        if (self.backing) |*backing| return backing;
        const browser = platform.createBrowserPlatform(self.allocator, &.{}, .{ .context = null, .post = ignoreEvent }) catch return null;
        self.backing = backing_store.BackingStore.init(self.allocator, browser) catch {
            platform.destroyBrowserPlatform(browser);
            return null;
        };
        self.private_platform = browser;
        return &self.backing.?;
    }

    pub fn lock(self: *IDBServer) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
    }
    pub fn unlock(self: *IDBServer) void {
        std.Io.Threaded.mutexUnlock(&self.mutex);
    }

    /// With the lock.
    pub fn nextId(self: *IDBServer) Id {
        const id = self.next_id;
        self.next_id += 1;
        return id;
    }

    fn destroyDatabase(self: *IDBServer, database: *UniqueIDBDatabase) void {
        for (database.queue.items) |entry| {
            entry.endpoint.release();
            self.allocator.destroy(entry);
        }
        database.queue.deinit(self.allocator);
        for (database.transactions.items) |transaction| self.destroyTransaction(transaction);
        database.transactions.deinit(self.allocator);
        for ([_]*std.ArrayListUnmanaged(*ConnectionRecord){ &database.connections, &database.severed }) |list| {
            for (list.items) |connection| {
                connection.endpoint.release();
                self.allocator.destroy(connection);
            }
            list.deinit(self.allocator);
        }
        if (database.durable) |durable| durable.releaseHeapOwnership();
        var key = database.storage_key;
        key.deinit();
        self.allocator.free(database.name);
        self.allocator.destroy(database);
    }

    fn destroyTransaction(self: *IDBServer, transaction: *TransactionRecord) void {
        for (transaction.scope) |name| self.allocator.free(name);
        self.allocator.free(transaction.scope);
        self.allocator.destroy(transaction);
    }

    /// With the lock: forget `database` if nothing refers to it any more.
    fn maybeForget(self: *IDBServer, database: *UniqueIDBDatabase) void {
        if (!database.idle()) return;
        if (self.away) |away| away.letGo(database);
        if (self.databases.remove(.{ .storage_key = database.storage_key, .name = database.name })) self.guard.noteRemoval(&self.databases);
        self.destroyDatabase(database);
    }

    // ---------------------------------------------------------------- databases

    /// The record of (`storage_key`, `name`), made on first use, held for
    /// the caller until `release`.
    pub fn uniqueDatabase(self: *IDBServer, storage_key: StorageKey, name: []const u8) (Allocator.Error || error{SecurityError})!*UniqueIDBDatabase {
        // IndexedDB open/deleteDatabase: a failed storage key is a
        // SecurityError. Refuse it before the map can own an invalid key.
        if (storage_key.isOpaque()) return error.SecurityError;
        self.lock();
        defer self.unlock();
        self.guard.beforeInsert(&self.databases);
        const found = try self.databases.getOrPut(self.allocator, .{ .storage_key = storage_key, .name = name });
        if (found.found_existing) {
            found.value_ptr.*.holders += 1;
            return found.value_ptr.*;
        }
        errdefer if (self.databases.remove(.{ .storage_key = storage_key, .name = name })) self.guard.noteRemoval(&self.databases);
        // The record and its copies, unwound here until the record owns
        // them; from then on only destroyDatabase frees them (the schema
        // load's failure below), never these errdefers as well - which
        // freed the key and the record twice (lane tpg: the
        // allocation-failure walks of IDBFactory.open, double free in
        // StorageKey.deinit).
        const made = made: {
            const record = try self.allocator.create(UniqueIDBDatabase);
            errdefer self.allocator.destroy(record);
            var key_copy = try copyKey(self.allocator, storage_key);
            errdefer key_copy.deinit();
            const name_copy = try self.allocator.dupe(u8, name);
            record.* = .{ .server = self, .storage_key = key_copy, .name = name_copy, .holders = 1 };
            break :made record;
        };
        found.key_ptr.* = .{ .storage_key = made.storage_key, .name = made.name };
        found.value_ptr.* = made;
        // A database an earlier Browser on the profile made: its schema,
        // read from the backing store (its records stay there).
        self.loadLocked(made) catch |err| switch (err) {
            error.OutOfMemory => {
                _ = self.databases.remove(.{ .storage_key = made.storage_key, .name = made.name });
                self.guard.noteRemoval(&self.databases);
                self.destroyDatabase(made);
                return error.OutOfMemory;
            },
            else => log.err("an IndexedDB database's schema could not be read ({s}); it opens empty", .{@errorName(err)}),
        };
        return made;
    }

    /// With the lock: `database`'s directory entry and schema, if the
    /// backing store has them, read into a durable database.
    fn loadLocked(self: *IDBServer, database: *UniqueIDBDatabase) backing_store.Error!void {
        if (self.away) |away| return away.hold(database);
        const backing = self.backingStore() orelse return;
        const allocator = self.allocator;
        const txn = try backing.begin();
        defer txn.destroy();
        const serialized = try database.storage_key.serialize(allocator);
        defer allocator.free(serialized);
        const kept = (try self.keptNameLocked(txn, database.storage_key, serialized)) orelse return;
        if (kept.ptr != serialized.ptr) database.older_name = kept;
        const directory = txn.buffer(.key);
        try backing_store.directoryKey(directory, allocator, kept, database.name);
        const id_bytes = (try txn.get(allocator, directory.items)) orelse return;
        defer allocator.free(id_bytes);
        if (id_bytes.len != 8) return error.Corrupt;
        const id = std.mem.readInt(u64, id_bytes[0..8], .big);
        const record_key = txn.buffer(.key);
        try backing_store.databaseKey(record_key, allocator, id);
        const record_bytes = (try txn.get(allocator, record_key.items)) orelse return error.Corrupt;
        defer allocator.free(record_bytes);
        const record = try stored_schema.decodeDatabase(record_bytes);

        const durable = try allocator.create(IDBDatabase);
        const name = allocator.dupe(u8, database.name) catch |err| {
            allocator.destroy(durable);
            return err;
        };
        durable.* = IDBDatabase.init(allocator, name, record.version);
        durable.owned_name = name;
        durable.schema_mutex = &self.mutex;
        durable.store_id = id;
        durable.next_store_id = record.next_store_id;
        errdefer durable.releaseHeapOwnership();
        // Its stores' schema records: 02 id 01 store.
        const lower = txn.buffer(.lower);
        try lower.append(allocator, backing_store.tag_schema);
        try backing_store.appendU64(lower, allocator, id);
        try lower.append(allocator, 0x01);
        const upper = txn.buffer(.upper);
        try backing_store.prefixEnd(upper, allocator, lower.items);
        var walk = try txn.iterate(.{ .lower = lower.items, .upper = upper.items, .upper_open = true }, .forward);
        defer walk.close();
        while (try walk.next(allocator)) |entry| {
            defer entry.deinit(allocator);
            if (entry.key.len != lower.items.len + 8) return error.Corrupt;
            const definition_id = std.mem.readInt(u64, entry.key[lower.items.len..][0..8], .big);
            try stored_schema.decodeStoreInto(durable, definition_id, entry.value);
        }
        database.durable = durable;
        database.persisted = true;
    }

    /// With the lock: the name under which the backing store's directory has
    /// the databases of `key`, whose own is `serialized`: that one, or an older
    /// one (StorageKey.keptName; GitHub #1628). Null: a look has just found
    /// nothing of the key's origin. BORROWED: `serialized`, or the server's.
    fn keptNameLocked(self: *IDBServer, txn: *backing_store.Transaction, key: StorageKey, serialized: []const u8) backing_store.Error!?[]const u8 {
        // With no profile directory there is nothing of an earlier Browser.
        if (txn.backing.sequence == null) return serialized;
        if (std.mem.eql(u8, self.asked_key, serialized)) return serialized;
        if (self.older_names.get(serialized)) |name| return name;
        const allocator = self.allocator;
        const found = try key.keptName(allocator, try txn.view(), &.{backing_store.tag_directory});
        const kept = found orelse try allocator.dupe(u8, serialized);
        errdefer allocator.free(kept);
        if (std.mem.eql(u8, kept, serialized)) {
            allocator.free(self.asked_key);
            self.asked_key = kept;
            return if (found == null) null else serialized;
        }
        const asked = try allocator.dupe(u8, serialized);
        errdefer allocator.free(asked);
        try self.older_names.put(allocator, asked, kept);
        return kept;
    }

    /// Hold `database` once more (an agent native that keeps it).
    pub fn retain(self: *IDBServer, database: *UniqueIDBDatabase) void {
        self.lock();
        defer self.unlock();
        database.holders += 1;
    }

    /// Give back one hold. Any thread.
    pub fn release(self: *IDBServer, database: *UniqueIDBDatabase) void {
        self.lock();
        defer self.unlock();
        invariant.assert(database.holders > 0, @src());
        database.holders -= 1;
        self.maybeForget(database);
    }

    /// ED 4.3 databases() step 4.3: the name and version of every database
    /// of `storage_key`, omitting a version-zero one whose first upgrade has
    /// not committed (4.3.1). Copied out with `allocator`.
    pub fn databaseInfos(self: *IDBServer, storage_key: StorageKey, allocator: Allocator) Allocator.Error![]DatabaseInfo {
        if (self.away) |away| return away.infos(storage_key, allocator);
        var list: std.ArrayListUnmanaged(DatabaseInfo) = .empty;
        errdefer {
            for (list.items) |info| allocator.free(info.name);
            list.deinit(allocator);
        }
        self.lock();
        defer self.unlock();
        var it = self.databases.valueIterator();
        while (it.next()) |entry| {
            const database_record = entry.*;
            if (!database_record.storage_key.equals(storage_key)) continue;
            const version = database_record.version();
            if (version == 0) continue;
            const name = try allocator.dupe(u8, database_record.name);
            list.append(allocator, .{ .name = name, .version = version }) catch |err| {
                allocator.free(name);
                return err;
            };
        }
        // And those the backing store has that no record here names yet
        // (an earlier Browser's on the profile).
        self.persistedInfosLocked(storage_key, allocator, &list) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => log.warn("IndexedDB's directory could not be read ({s})", .{@errorName(err)}),
        };
        return list.toOwnedSlice(allocator);
    }

    /// With the lock: the directory's databases of `storage_key` that the
    /// map has no record of, with their versions, appended to `list`.
    fn persistedInfosLocked(self: *IDBServer, storage_key: StorageKey, allocator: Allocator, list: *std.ArrayListUnmanaged(DatabaseInfo)) backing_store.Error!void {
        const backing = self.backingStore() orelse return;
        const scratch = self.allocator;
        const txn = try backing.begin();
        defer txn.destroy();
        const serialized = try storage_key.serialize(scratch);
        defer scratch.free(serialized);
        const kept = (try self.keptNameLocked(txn, storage_key, serialized)) orelse return;
        const prefix = txn.buffer(.prefix);
        try prefix.append(scratch, backing_store.tag_directory);
        try backing_store.appendEscaped(prefix, scratch, kept);
        const upper = txn.buffer(.upper);
        try backing_store.prefixEnd(upper, scratch, prefix.items);
        var found: std.ArrayListUnmanaged(struct { name: []u8, id: u64 }) = .empty;
        defer {
            for (found.items) |item| scratch.free(item.name);
            found.deinit(scratch);
        }
        {
            var walk = try txn.iterate(.{ .lower = prefix.items, .upper = upper.items, .upper_open = true }, .forward);
            defer walk.close();
            while (try walk.next(scratch)) |entry| {
                defer entry.deinit(scratch);
                if (entry.value.len != 8) return error.Corrupt;
                var reader: backing_store.Reader = .{ .bytes = entry.key, .at = prefix.items.len };
                var name: std.ArrayListUnmanaged(u8) = .empty;
                errdefer name.deinit(scratch);
                try reader.escaped(&name, scratch);
                const owned = try name.toOwnedSlice(scratch);
                found.append(scratch, .{ .name = owned, .id = std.mem.readInt(u64, entry.value[0..8], .big) }) catch |err| {
                    scratch.free(owned);
                    return err;
                };
            }
        }
        for (found.items) |item| {
            if (self.databases.contains(.{ .storage_key = storage_key, .name = item.name })) continue;
            const key = txn.buffer(.key);
            try backing_store.databaseKey(key, scratch, item.id);
            const bytes = (try txn.get(scratch, key.items)) orelse continue;
            defer scratch.free(bytes);
            const record = try stored_schema.decodeDatabase(bytes);
            if (record.version == 0) continue;
            const name = try allocator.dupe(u8, item.name);
            list.append(allocator, .{ .name = name, .version = record.version }) catch |err| {
                allocator.free(name);
                return err;
            };
        }
    }

    /// How many bytes the backing store has of the databases of `storage_key` (Storage 6 "storage usage"): their keys and values as
    /// they are kept, with the indexes and the names. What a transaction has not committed is not among them. Not a
    /// page's process's, whose databases are the browser's. Any thread.
    pub fn usage(self: *IDBServer, storage_key: StorageKey) backing_store.Error!u64 {
        const backing = self.backingStore() orelse return 0;
        const scratch = self.allocator;
        const txn = try backing.begin();
        defer txn.destroy();
        const view = try txn.view();
        const names: platform.KeyRange = names: {
            const serialized = try storage_key.serialize(scratch);
            defer scratch.free(serialized);
            self.lock();
            defer self.unlock();
            const kept = (try self.keptNameLocked(txn, storage_key, serialized)) orelse return 0;
            const lower = txn.buffer(.prefix);
            try lower.append(scratch, backing_store.tag_directory);
            try backing_store.appendEscaped(lower, scratch, kept);
            const upper = txn.buffer(.upper);
            try backing_store.prefixEnd(upper, scratch, lower.items);
            break :names between(lower.items, upper.items);
        };
        var total = try platform.storeSize(view, names);
        const cursor = try platform.openCursor(view, names, .forward);
        defer platform.closeCursor(cursor);
        while (try platform.cursorNext(cursor, scratch)) |entry| {
            defer scratch.free(entry.key.slice());
            defer scratch.free(entry.value.slice());
            if (entry.value.slice().len != 8) return error.Corrupt;
            const id = std.mem.readInt(u64, entry.value.slice()[0..8], .big);
            for ([_]u8{ backing_store.tag_schema, backing_store.tag_record, backing_store.tag_index, backing_store.tag_reverse }) |tag| {
                var bounds: [2][9]u8 = undefined;
                for (&bounds, [_]u64{ id, id + 1 }) |*bound, number| {
                    bound[0] = tag;
                    std.mem.writeInt(u64, bound[1..9], number, .big);
                }
                total += try platform.storeSize(view, between(&bounds[0], &bounds[1]));
            }
        }
        return total;
    }

    fn between(lower: []const u8, upper: []const u8) platform.KeyRange {
        return .{ .lower = platform.Bytes.from(lower), .has_lower = true, .upper = platform.Bytes.from(upper), .has_upper = true, .upper_open = true };
    }

    /// The durable database's version (0: none).
    pub fn currentVersion(self: *IDBServer, database: *UniqueIDBDatabase) u64 {
        if (self.away) |away| return away.version(database);
        self.lock();
        defer self.unlock();
        return database.version();
    }

    // ---------------------------------------------------------- the connection queue

    /// ED 2.8.2: append an open or delete request to the connection queue.
    /// `endpoint` (its sink reference) passes to the entry. Returns the
    /// entry's id and whether it is the head (its owner runs it now; any
    /// other is told `advance` when it becomes the head).
    pub fn enqueue(self: *IDBServer, database: *UniqueIDBDatabase, endpoint: Endpoint, client: Client) Allocator.Error!struct { id: Id, head: bool } {
        var owned = endpoint;
        errdefer owned.release();
        self.lock();
        defer self.unlock();
        const entry = try self.allocator.create(QueueEntry);
        errdefer self.allocator.destroy(entry);
        try database.queue.append(self.allocator, entry);
        entry.* = .{ .id = self.nextId(), .endpoint = owned, .client = client };
        if (self.away) |away| {
            // The browser says when it is the head.
            away.say(.{ .enqueue = .{ .database = database.number, .entry = entry.id, .environment = @intFromPtr(owned.environment) } });
            return .{ .id = entry.id, .head = false };
        }
        const head = database.queue.items[0];
        if (head.endpoint.environment != owned.environment) head.endpoint.contend();
        return .{ .id = entry.id, .head = head == entry };
    }

    /// The request `id` is done (ED 5.1 / 5.3 last step): it leaves the
    /// queue, and the next one runs.
    pub fn dequeue(self: *IDBServer, database: *UniqueIDBDatabase, id: Id) void {
        var deliveries: Deliveries = .{};
        {
            self.lock();
            defer self.unlock();
            self.removeEntryLocked(database, id, &deliveries);
        }
        self.deliver(&deliveries);
    }

    /// Its agent ended (or it could not continue) before request `id` was
    /// done. A request whose upgrade transaction is unfinished keeps the
    /// head, abandoned, until that transaction finishes - rolled back - so
    /// the next request never sees a half-upgraded database; any other
    /// leaves at once. Its client is never told again.
    pub fn withdraw(self: *IDBServer, database: *UniqueIDBDatabase, id: Id) void {
        var deliveries: Deliveries = .{};
        {
            self.lock();
            defer self.unlock();
            const entry = database.findEntry(id) orelse return;
            self.withdrawLocked(database, entry, &deliveries);
        }
        self.deliver(&deliveries);
    }

    fn withdrawLocked(self: *IDBServer, database: *UniqueIDBDatabase, entry: *QueueEntry, deliveries: *Deliveries) void {
        if (entry.upgrade != null) {
            entry.abandoned = true;
            self.releaseLocked(deliveries, &entry.endpoint);
        } else self.removeEntryLocked(database, entry.id, deliveries);
    }

    fn removeEntryLocked(self: *IDBServer, database: *UniqueIDBDatabase, id: Id, deliveries: *Deliveries) void {
        for (database.queue.items, 0..) |entry, index| {
            if (entry.id != id) continue;
            _ = database.queue.orderedRemove(index);
            self.releaseLocked(deliveries, &entry.endpoint);
            self.allocator.destroy(entry);
            if (self.away) |away| away.say(.{ .leave = id }) else if (index == 0) self.advanceHeadLocked(database, deliveries);
            return;
        }
    }

    /// With the lock: the head changed; tell the new one to run.
    fn advanceHeadLocked(self: *IDBServer, database: *UniqueIDBDatabase, deliveries: *Deliveries) void {
        const entry = database.head() orelse return;
        if (entry.abandoned) return;
        self.noteLocked(deliveries, database, .entry, entry.id, entry.endpoint, .advance, 0);
    }

    pub const Start = union(enum) {
        /// ED 5.1 step 7: the requested version is lower.
        version_error: u64,
        proceed: struct {
            old_version: u64,
            /// Null for a deletion.
            new_version: ?u64,
            /// Whether connections must be told (5.1 step 10 / 5.3 step 5):
            /// the version rises, or this is a deletion.
            change: bool,
            /// The open connections on THIS thread to tell, in order, by the
            /// requester's own database tasks (`versionChangeWanted` before
            /// each). OWNED by the caller (its allocator).
            local: []Id,
        },
    };

    /// ED 5.1 steps 5-10.2 (open) / 5.3 steps 3-5 (delete), at the head of
    /// the queue: the version decision, then the snapshot of the open
    /// connections not close-pending (10.1-10.2). Those of other threads are
    /// told now, by a posted task each that the request waits on
    /// (`awaitAcknowledgements`); those of this thread are returned.
    pub fn start(self: *IDBServer, database: *UniqueIDBDatabase, id: Id, requested: ?u64, deletion: bool, allocator: Allocator) Allocator.Error!Start {
        if (self.away) |away| return away.start(id, requested, deletion);
        var deliveries: Deliveries = .{};
        defer self.deliver(&deliveries);
        var local: std.ArrayListUnmanaged(Id) = .empty;
        errdefer local.deinit(allocator);
        self.lock();
        defer self.unlock();
        if (database.findEntry(id)) |entry| {
            entry.cleared = false;
            entry.has_local = false;
            entry.was_blocked = false;
        }
        const old_version = database.version();
        const new_version: ?u64 = if (deletion) null else requested orelse if (old_version == 0) 1 else old_version;
        if (new_version) |target| if (target < old_version) return .{ .version_error = old_version };
        const change = deletion or new_version.? > old_version;
        if (change) {
            const entry = database.findEntry(id);
            for (database.connections.items) |connection| {
                if (connection.close_pending) continue;
                if (connection.endpoint.isHere() and !connection.client.acknowledges) {
                    try local.append(allocator, connection.id);
                    if (entry) |owner| owner.has_local = true;
                    continue;
                }
                const note: Note = .{ .versionchange = .{ .old_version = old_version, .new_version = new_version, .posted = true, .entry = id } };
                if (entry) |owner| owner.pending_acks += 1;
                self.noteLocked(&deliveries, database, .connection, connection.id, connection.endpoint, note, id);
            }
        }
        return .{ .proceed = .{ .old_version = old_version, .new_version = new_version, .change = change, .local = try local.toOwnedSlice(allocator) } };
    }

    /// Whether connection `id` - on this thread - is still to be told
    /// versionchange: open, and its close not pending (ED 5.1 step 10.2's
    /// note: a connection closed meanwhile is skipped). Returns its client.
    pub fn versionChangeWanted(self: *IDBServer, database: *UniqueIDBDatabase, id: Id) ?Client {
        self.lock();
        defer self.unlock();
        const connection = database.findConnection(id) orelse return null;
        if (connection.close_pending) return null;
        return connection.client;
    }

    /// ED 5.1 step 10.3: true when every posted versionchange has been
    /// acknowledged; otherwise the last acknowledgement tells request `id`
    /// `advance`.
    pub fn awaitAcknowledgements(self: *IDBServer, database: *UniqueIDBDatabase, id: Id) bool {
        if (self.away) |away| return away.areAcknowledged(id);
        self.lock();
        defer self.unlock();
        const entry = database.findEntry(id) orelse return true;
        if (entry.pending_acks == 0) return true;
        entry.awaiting_acks = true;
        return false;
    }

    /// One posted versionchange was fired, skipped, or dropped.
    pub fn acknowledge(self: *IDBServer, database: *UniqueIDBDatabase, id: Id) void {
        if (self.away) |away| return away.say(.{ .acknowledge = id });
        var deliveries: Deliveries = .{};
        {
            self.lock();
            defer self.unlock();
            const entry = database.findEntry(id) orelse return;
            invariant.assert(entry.pending_acks > 0, @src());
            entry.pending_acks -= 1;
            // (Where it has some of its own to tell, the last event is one of
            // those until it waits for this.)
            if (entry.pending_acks == 0 and (entry.awaiting_acks or !entry.has_local)) entry.was_blocked = database.connections.items.len != 0;
            if (entry.pending_acks == 0 and entry.awaiting_acks and !entry.abandoned) {
                entry.awaiting_acks = false;
                self.noteLocked(&deliveries, database, .entry, entry.id, entry.endpoint, .advance, 0);
            }
        }
        self.deliver(&deliveries);
    }

    /// ED 5.1 step 10.4 / 5.3 step 6: whether any connection was not yet
    /// closed once every event had been fired (a close-pending one counts
    /// until its transactions finish), so that request `id` is blocked.
    pub fn isBlocked(self: *IDBServer, database: *UniqueIDBDatabase, id: Id) bool {
        if (self.away) |away| return away.isBlocked(id);
        self.lock();
        defer self.unlock();
        if (database.findEntry(id)) |entry| if (entry.was_blocked) return true;
        return database.connections.items.len != 0;
    }

    /// ED 5.1 step 10.5 / 5.3 step 7: true when every connection is closed;
    /// otherwise the last close tells request `id` `advance`.
    pub fn awaitCloses(self: *IDBServer, database: *UniqueIDBDatabase, id: Id) bool {
        if (self.away) |away| return away.areClosed(id);
        self.lock();
        defer self.unlock();
        if (database.connections.items.len == 0) return true;
        const entry = database.findEntry(id) orelse return true;
        entry.awaiting_closes = true;
        contendCloses(database, entry);
        return false;
    }

    /// With the lock: `entry` waits for connections to close. One whose close
    /// is pending was told no versionchange, which has a page that is kept
    /// given up (IDBDatabase): what it still runs is in the way.
    fn contendCloses(database: *UniqueIDBDatabase, entry: *const QueueEntry) void {
        for (database.connections.items) |connection| {
            if (connection.close_pending and connection.endpoint.environment != entry.endpoint.environment) connection.endpoint.contend();
        }
    }

    /// What "delete a database" did: the version the database had (0 when
    /// there was none) and, when its records are being deleted on the
    /// storage sequence, the job to learn the result from (its waiter
    /// reference the caller's: `take` or `abandon`).
    pub const Deleted = struct {
        old_version: u64,
        written: ?*backing_store.CommitJob = null,
    };

    /// ED 5.3 "delete a database" steps 8-11, every connection closed: the
    /// database goes, and its records, index entries, reverse rows, schema
    /// and directory entry with it (step 10: "delete database"). Connections
    /// still open (a native caller's) keep the old one.
    ///
    /// With a storage sequence (a profile directory) that deletion is
    /// written there: with `notify` - an endpoint with a sink, OWNED -
    /// `written` is its job, and `notify`'s agent is told when it is done,
    /// so the request's success waits for it as Chromium's
    /// DeleteDatabaseOperation answers only after the backing store's
    /// delete; with none it is waited for here. The job holds the record
    /// until then, so nobody reads the store's copy of the database
    /// meanwhile. Without a sequence it is written here.
    pub fn deleteDatabase(self: *IDBServer, database: *UniqueIDBDatabase, notify: ?Endpoint) Deleted {
        var pending_notify = notify;
        defer if (pending_notify) |*endpoint| endpoint.release();
        // An endpoint with no sink can be told nothing: the wait is here.
        if (pending_notify) |*endpoint| if (endpoint.sink == null) {
            endpoint.release();
            pending_notify = null;
        };
        if (self.away) |away| {
            const entry = entry: {
                self.lock();
                defer self.unlock();
                if (database.durable) |copy| copy.releaseHeapOwnership();
                database.durable = null;
                const head = database.head() orelse return .{ .old_version = 0 };
                break :entry head.id;
            };
            const taken = pending_notify;
            pending_notify = null;
            return away.deleteDatabase(self, entry, taken);
        }
        var job: ?*backing_store.CommitJob = null;
        const old_version = blk: {
            self.lock();
            defer self.unlock();
            const durable = database.durable orelse break :blk 0;
            const old_version = durable.version;
            const store_id = durable.store_id;
            database.durable = null;
            durable.releaseHeapOwnership();
            if (database.persisted) {
                job = self.deleteStoredLocked(database, store_id, &pending_notify) catch |err| fail: {
                    log.err("an IndexedDB database could not be deleted from its backing store ({s})", .{@errorName(err)});
                    break :fail null;
                };
            }
            database.persisted = false;
            break :blk old_version;
        };
        const written = job orelse return .{ .old_version = old_version };
        // Read before the post: from then on the job is the sequence's too.
        const told = written.notify != null;
        // Handed over after the lock: a stopped sequence drops the job here,
        // and its drop lets go of the record under the lock.
        written.post();
        if (told) return .{ .old_version = old_version, .written = written };
        // Nobody to tell: waited for here.
        written.wait();
        written.take() catch |err| log.err("an IndexedDB database could not be deleted from its backing store ({s})", .{@errorName(err)});
        return .{ .old_version = old_version };
    }

    /// With the lock: every key of `database`, whose id there is `store_id`,
    /// in the backing store, deleted - here, or (a storage sequence) by the
    /// job returned, which takes `notify.*` and holds the record until it is
    /// written.
    fn deleteStoredLocked(self: *IDBServer, database: *UniqueIDBDatabase, store_id: u64, notify: *?Endpoint) backing_store.Error!?*backing_store.CommitJob {
        const backing = self.backingStore() orelse return null;
        const allocator = self.allocator;
        const txn = try backing.begin();
        defer txn.destroy();
        for ([_]u8{ backing_store.tag_schema, backing_store.tag_record, backing_store.tag_index, backing_store.tag_reverse }) |tag| {
            const prefix = txn.buffer(.prefix);
            try prefix.append(allocator, tag);
            try backing_store.appendU64(prefix, allocator, store_id);
            const end = txn.buffer(.upper);
            try backing_store.prefixEnd(end, allocator, prefix.items);
            try txn.deleteRange(prefix.items, end.items);
        }
        const kept = try database.directoryName(allocator);
        defer allocator.free(kept);
        const directory = txn.buffer(.key);
        try backing_store.directoryKey(directory, allocator, kept, database.name);
        try txn.delete(directory.items);
        if (backing.sequence == null) {
            try txn.commit();
            return null;
        }
        const endpoint = notify.*;
        notify.* = null;
        // The job's hold on the record: given back from the sequence.
        database.holders += 1;
        return txn.prepareCommit(endpoint, .{ .server = self, .database = database }) catch |err| {
            database.holders -= 1;
            return err;
        };
    }

    /// Clear Site Data 4.2.5 step 3: every database of `key` goes now,
    /// whoever has it open. No page is asked, as a deletion asks with
    /// versionchange, and none is waited for: each connection is closed by
    /// force (ED 5.2 "close a database connection" with the forced flag),
    /// which its agent hears on its own thread and then aborts what runs
    /// there; what that still writes is refused meanwhile (`IDBDatabase.
    /// revoked`). A request that had begun to open or to delete one begins
    /// anew.
    ///
    /// So in the browsers: Chromium's bucket closes and aborts on its own
    /// sequence before its files go (BucketContext::ForceClose), WebKit on its
    /// server's thread (UniqueIDBDatabase::immediateClose), Firefox by its
    /// parent actors (Database::Invalidate), and all three tell the page with
    /// close. Any thread; nothing of a page runs before it returns.
    pub fn clear(self: *IDBServer, key: StorageKey) void {
        if (self.away) |away| return away.clear(key);
        const allocator = self.allocator;
        var held: std.ArrayListUnmanaged(*UniqueIDBDatabase) = .empty;
        defer {
            for (held.items) |database| self.release(database);
            held.deinit(allocator);
        }
        // Those that the store alone knows, an earlier Browser's on the
        // profile, get a record: while one is there nobody reads the store's
        // copy (`CommitJob.hold`).
        const infos: []DatabaseInfo = self.databaseInfos(key, allocator) catch &.{};
        defer freeInfos(allocator, infos);
        for (infos) |info| {
            held.ensureUnusedCapacity(allocator, 1) catch break;
            held.appendAssumeCapacity(self.uniqueDatabase(key, info.name) catch continue);
        }
        var deliveries: Deliveries = .{};
        var jobs: std.ArrayListUnmanaged(*backing_store.CommitJob) = .empty;
        defer jobs.deinit(allocator);
        {
            self.lock();
            defer self.unlock();
            var it = self.databases.valueIterator();
            while (it.next()) |entry| {
                const database = entry.*;
                if (!database.storage_key.equals(key)) continue;
                self.clearLocked(database, &held, &jobs, &deliveries) catch |err| {
                    log.err("an IndexedDB database could not be cleared ({s})", .{@errorName(err)});
                };
            }
        }
        for (jobs.items) |job| {
            job.post();
            job.abandon();
        }
        self.deliver(&deliveries);
    }

    /// With the lock: `database` goes, held in `held` until its caller lets
    /// go of it. Its deletion on the storage sequence goes to `jobs`, to be
    /// posted after the lock.
    fn clearLocked(self: *IDBServer, database: *UniqueIDBDatabase, held: *std.ArrayListUnmanaged(*UniqueIDBDatabase), jobs: *std.ArrayListUnmanaged(*backing_store.CommitJob), deliveries: *Deliveries) backing_store.Error!void {
        const allocator = self.allocator;
        try held.ensureUnusedCapacity(allocator, 1);
        try jobs.ensureUnusedCapacity(allocator, 1);
        try database.severed.ensureUnusedCapacity(allocator, database.connections.items.len);
        held.appendAssumeCapacity(database);
        database.holders += 1;
        // The connections: neither a request nor a transaction waits for one
        // of them or for what it runs.
        for (database.transactions.items) |transaction| self.destroyTransaction(transaction);
        database.transactions.clearRetainingCapacity();
        for (database.connections.items) |connection| {
            connection.open_transactions = 0;
            database.severed.appendAssumeCapacity(connection);
            self.noteLocked(deliveries, database, .connection, connection.id, connection.endpoint, .forced_close, 0);
        }
        database.connections.clearRetainingCapacity();
        // The request at the head may have begun: it waits for no close and no
        // rollback now, and what it read of the database is over.
        if (database.head()) |entry| {
            entry.upgrade = null;
            if (entry.abandoned) {
                self.removeEntryLocked(database, entry.id, deliveries);
            } else {
                entry.cleared = true;
                if (entry.awaiting_closes) {
                    entry.awaiting_closes = false;
                    self.noteLocked(deliveries, database, .entry, entry.id, entry.endpoint, .advance, 0);
                }
            }
        }
        const durable = database.durable orelse return;
        defer durable.releaseHeapOwnership();
        durable.revoked.store(true, .release);
        database.durable = null;
        // What a commit wrote, or writes at this moment: `persisted` may not
        // say so yet.
        database.persisted = false;
        var nobody: ?Endpoint = null;
        if (try self.deleteStoredLocked(database, durable.store_id, &nobody)) |job| jobs.appendAssumeCapacity(job);
    }

    pub const Opened = struct {
        /// The new connection, made with the caller's allocator; it holds
        /// `database` and its `backing`. Its client is its own
        /// (`IDBDatabase.serverNote`).
        connection: *IDBDatabase,
        old_version: u64,
    };

    /// ED 5.1 steps 4 and 11, every other connection closed: make the
    /// database if it does not exist (version 0), and a connection to it at
    /// `version`. With `pending_upgrade`, the version is published only by
    /// the upgrade transaction's commit (5.7); without, at once (a
    /// single-agent test's synchronous open). `endpoint` passes to the
    /// connection's record. AbortError: the database was cleared since the
    /// request at the head read its version (`start`), which it does again.
    pub fn openConnection(self: *IDBServer, database: *UniqueIDBDatabase, version: u64, pending_upgrade: bool, allocator: Allocator, endpoint: Endpoint) (Allocator.Error || IDBError)!Opened {
        if (self.away) |away| {
            invariant.assert(pending_upgrade, @src());
            return away.openConnection(self, database, version, allocator, endpoint);
        }
        var owned = endpoint;
        errdefer owned.release();
        const record = try self.allocator.create(ConnectionRecord);
        errdefer self.allocator.destroy(record);
        const connection = try allocator.create(IDBDatabase);
        // Until the connection holds its backing, its allocation is this
        // call's; after, its own deinit frees it.
        var connection_made = false;
        errdefer if (!connection_made) allocator.destroy(connection);
        errdefer if (connection_made) connection.releaseHeapOwnership();
        self.lock();
        defer self.unlock();
        if (database.head()) |entry| if (entry.cleared) return IDBError.AbortError;
        // A database made here had no version before (ED 5.1 step 4).
        const made_now = database.durable == null;
        if (made_now) try self.makeDurableLocked(database, if (pending_upgrade) 0 else version);
        const durable = database.durable.?;
        const old_version = if (made_now) 0 else durable.version;
        if (version < old_version) return IDBError.VersionError;
        connection.* = IDBDatabase.init(allocator, database.name, version);
        connection.backing = durable;
        durable.retain();
        connection_made = true;
        try connection.copyConnectionNames();
        try database.connections.append(self.allocator, record);
        record.* = .{ .id = self.nextId(), .endpoint = owned, .client = .{ .context = connection, .call = IDBDatabase.serverNote } };
        connection.server_database = database;
        connection.connection_id = record.id;
        database.holders += 1;
        if (!pending_upgrade) durable.version = version;
        return .{ .connection = connection, .old_version = old_version };
    }

    // -------------------------------------------------------------- connections

    /// ED 5.2 "close a database connection" step 1 - close() was called, or
    /// the connection's agent or wrapper ended: no versionchange is fired at
    /// it, and it is closed (leaves the set, waking a request that waits on
    /// closes) when its last transaction finishes. Idempotent.
    pub fn closePending(self: *IDBServer, database: *UniqueIDBDatabase, id: Id) void {
        var deliveries: Deliveries = .{};
        closing: {
            self.lock();
            defer self.unlock();
            const connection = database.findConnection(id) orelse {
                // Closed by force before: it hears of that no more.
                if (database.takeSevered(id)) |severed| {
                    self.releaseLocked(&deliveries, &severed.endpoint);
                    self.allocator.destroy(severed);
                }
                break :closing;
            };
            self.setClosePendingLocked(connection);
            if (connection.open_transactions == 0) self.removeConnectionLocked(database, connection, &deliveries);
        }
        self.deliver(&deliveries);
    }

    fn setClosePendingLocked(self: *IDBServer, connection: *ConnectionRecord) void {
        if (self.away) |away| if (connection.is_the_browsers and !connection.close_pending) away.say(.{ .close = connection.id });
        connection.close_pending = true;
    }

    /// IndexedDB 2.? connection: "If the execution context where the
    /// connection was created is destroyed (for example due to the user
    /// navigating away from that page), the connection is closed."
    /// `environment` ended - a document unloaded or destroyed, a worker's
    /// global ended (dom.unloading_cleanup): every connection made in it is
    /// close-pending, closed once its transactions finish - and they finish:
    /// the end of its global ends them (`endEnvironment`).
    pub fn closeEnvironment(self: *IDBServer, environment: *const anyopaque) void {
        var deliveries: Deliveries = .{};
        {
            self.lock();
            defer self.unlock();
            var it = self.databases.valueIterator();
            while (it.next()) |entry| {
                const database = entry.*;
                var index: usize = 0;
                while (index < database.connections.items.len) {
                    const connection = database.connections.items[index];
                    if (connection.endpoint.environment != environment) {
                        index += 1;
                        continue;
                    }
                    self.setClosePendingLocked(connection);
                    if (connection.open_transactions == 0) {
                        self.removeConnectionLocked(database, connection, &deliveries);
                    } else index += 1;
                }
            }
        }
        self.deliver(&deliveries);
    }

    /// The end of `environment`'s global, on its thread, or - null, a Browser
    /// that leaves with its pages as they stand - of every environment on
    /// this thread: each unfinished transaction is told, in the order they
    /// were made, so that one that waited for another finds it over; then its
    /// requests leave the connection queues, as `withdraw` has it. A request
    /// that has no task to come - it waits for its upgrade, or for others to
    /// close - would hold its database up for good otherwise.
    pub fn endEnvironment(self: *IDBServer, environment: ?*const anyopaque) void {
        self.tellTransactions(environment, .page_ended);
        if (environment == null) return;
        var deliveries: Deliveries = .{};
        {
            self.lock();
            defer self.unlock();
            var it = self.databases.valueIterator();
            while (it.next()) |entry| {
                const database = entry.*;
                // From the last on: the head's successor is told once, and is not one that goes too.
                var index = database.queue.items.len;
                while (index > 0) {
                    index -= 1;
                    const queued = database.queue.items[index];
                    if (queued.endpoint.environment == environment and !queued.abandoned) self.withdrawLocked(database, queued, &deliveries);
                }
            }
        }
        self.deliver(&deliveries);
    }

    /// The back/forward cache keeps the page of `environment`, whose tasks
    /// wait from here on: each of its transactions is told, on its thread, in
    /// the order they were made.
    pub fn keepEnvironment(self: *IDBServer, environment: *const anyopaque) void {
        self.tellTransactions(environment, .page_kept);
    }

    /// A page is in the back/forward cache now. Whoever waits for something
    /// of it, or of a worker that it keeps suspended, asked before there was
    /// a page to give up (`Endpoint.contend`), and asks again.
    pub fn contendWaiting(self: *IDBServer) void {
        if (self.away) |away| return away.say(.contend_waiting);
        self.lock();
        defer self.unlock();
        var it = self.databases.valueIterator();
        while (it.next()) |entry| {
            const database = entry.*;
            if (database.head()) |head| {
                if (head.awaiting_closes) contendCloses(database, head);
                for (database.queue.items) |queued| {
                    if (queued.endpoint.environment == head.endpoint.environment) continue;
                    head.endpoint.contend();
                    break;
                }
            }
            for (database.transactions.items) |record| {
                if (record.started) continue;
                record.contended = false;
                contendLocked(database, record);
            }
        }
    }

    /// Tell each unfinished transaction of `environment` - null: of every one
    /// on this thread - `note`, in the order they were made.
    fn tellTransactions(self: *IDBServer, environment: ?*const anyopaque, note: Note) void {
        var last: Id = 0;
        while (self.transactionAfter(environment, last)) |found| {
            last = found.id;
            found.client.call(found.client.context, note);
        }
    }

    /// The first unfinished transaction of `environment` made after `last`
    /// (ids rise).
    fn transactionAfter(self: *IDBServer, environment: ?*const anyopaque, last: Id) ?struct { id: Id, client: Client } {
        self.lock();
        defer self.unlock();
        var found: ?*TransactionRecord = null;
        var it = self.databases.valueIterator();
        while (it.next()) |entry| for (entry.*.transactions.items) |record| {
            const endpoint = record.connection.endpoint;
            if (if (environment) |wanted| endpoint.environment != wanted else !endpoint.isHere()) continue;
            if (record.id <= last) continue;
            if (found == null or record.id < found.?.id) found = record;
            break;
        };
        return if (found) |record| .{ .id = record.id, .client = record.client } else null;
    }

    fn removeConnectionLocked(self: *IDBServer, database: *UniqueIDBDatabase, connection: *ConnectionRecord, deliveries: *Deliveries) void {
        for (database.connections.items, 0..) |entry, index| {
            if (entry != connection) continue;
            _ = database.connections.orderedRemove(index);
            break;
        }
        self.releaseLocked(deliveries, &connection.endpoint);
        self.allocator.destroy(connection);
        if (database.connections.items.len != 0) return;
        if (self.away != null) {
            // The copy of its definitions is good while a connection is open.
            if (database.durable) |copy| copy.releaseHeapOwnership();
            database.durable = null;
            return;
        }
        const entry = database.head() orelse return;
        if (!entry.awaiting_closes or entry.abandoned) return;
        entry.awaiting_closes = false;
        self.noteLocked(deliveries, database, .entry, entry.id, entry.endpoint, .advance, 0);
    }

    // ------------------------------------------------------------- transactions

    /// ED 4.4 transaction() step 8 / 5.7 step 3: a new transaction of
    /// connection `connection_id`, last in creation order. `client` is told
    /// `wake` when an earlier transaction finishes and it may start.
    /// InvalidStateError (ED 4.4 transaction() step 2): the connection was
    /// closed by force, of which its agent has not heard yet.
    pub fn createTransaction(self: *IDBServer, database: *UniqueIDBDatabase, connection_id: Id, mode: IDBTransactionMode, scope: []const []const u8, client: Client) (Allocator.Error || error{InvalidStateError})!Id {
        const names = try self.allocator.alloc([]u8, scope.len);
        var copied: usize = 0;
        errdefer {
            for (names[0..copied]) |name| self.allocator.free(name);
            self.allocator.free(names);
        }
        for (scope) |name| {
            names[copied] = try self.allocator.dupe(u8, name);
            copied += 1;
        }
        const record = try self.allocator.create(TransactionRecord);
        errdefer self.allocator.destroy(record);
        self.lock();
        defer self.unlock();
        const connection = database.findConnection(connection_id) orelse return error.InvalidStateError;
        try database.transactions.append(self.allocator, record);
        record.* = .{ .id = self.nextId(), .connection = connection, .mode = mode, .scope = names, .client = client };
        connection.open_transactions += 1;
        if (self.away) |away| {
            away.say(.{ .begin = .{ .transaction = record.id, .connection = connection.id, .mode = mode, .scope = scope } });
        } else if (mode == .versionchange) if (database.head()) |entry| {
            entry.upgrade = record.id;
        };
        return record.id;
    }

    /// ED 2.7.2: whether transaction `id` can start; once it can, it is
    /// started for good (an earlier transaction only ever finishes).
    pub fn tryStart(self: *IDBServer, database: *UniqueIDBDatabase, id: Id) bool {
        self.lock();
        defer self.unlock();
        const record = database.findTransaction(id) orelse return true;
        if (record.started) return true;
        // In a page's process the browser says so (`News.started`).
        if (self.away != null) return false;
        if (!database.canStart(record)) {
            contendLocked(database, record);
            return false;
        }
        record.started = true;
        return true;
    }

    /// `tryStart` as its agent ends, or stands still, and hears no word that
    /// comes later. In a page's process the browser is asked, whose word may be
    /// on its way: a page that commits and goes in one task has not heard it.
    pub fn tryStartLast(self: *IDBServer, database: *UniqueIDBDatabase, id: Id) bool {
        if (self.tryStart(database, id)) return true;
        const away = self.away orelse return false;
        if (!away.hasStarted(id)) return false;
        self.lock();
        defer self.unlock();
        const record = database.findTransaction(id) orelse return true;
        record.started = record.may_start;
        return record.started;
    }

    /// Whether transaction `id`, whose page is kept, is over all the same.
    /// Those that waited for it to be ask again should it not be.
    pub fn setEndsByItself(self: *IDBServer, database: *UniqueIDBDatabase, id: Id, ends: bool) void {
        {
            self.lock();
            defer self.unlock();
            const record = database.findTransaction(id) orelse return;
            if (record.ends_by_itself == ends) return;
            record.ends_by_itself = ends;
            if (self.away) |away| return away.say(.{ .ends_by_itself = .{ .transaction = id, .ends = ends } });
        }
        if (!ends) self.contendWaiting();
    }

    /// With the lock: `record` waits. Those of others before it are asked,
    /// once, to give their pages up where nothing of them runs: for a page
    /// that is kept later it is asked again (`contendWaiting`).
    fn contendLocked(database: *UniqueIDBDatabase, record: *TransactionRecord) void {
        if (record.contended) return;
        record.contended = true;
        for (database.transactions.items) |earlier| {
            if (earlier == record) return;
            if (record.isHeldUpBy(earlier)) earlier.connection.endpoint.contend();
        }
    }

    /// Transaction `id` committed or aborted - and its rollback, if any, is
    /// done: it leaves the scheduler. `publish` is an upgrade's committed
    /// version (ED 5.7: the database's version changes only when the upgrade
    /// commits). Every transaction that can start now is woken; a
    /// close-pending connection left with no transaction is closed; an
    /// upgrade's abandoned request leaves the queue's head.
    pub fn finishTransaction(self: *IDBServer, database: *UniqueIDBDatabase, id: Id, publish: ?u64) void {
        var deliveries = self.unschedule(database, id, publish);
        self.deliver(&deliveries);
    }

    /// `finishTransaction`, for who has something to say before those that
    /// may start now hear so: `deliver` tells them.
    pub fn unschedule(self: *IDBServer, database: *UniqueIDBDatabase, id: Id, publish: ?u64) Deliveries {
        var deliveries: Deliveries = .{};
        var finished: ?*TransactionRecord = null;
        {
            self.lock();
            defer self.unlock();
            for (database.transactions.items, 0..) |record, index| {
                if (record.id != id) continue;
                finished = database.transactions.orderedRemove(index);
                break;
            }
            const record = finished orelse return deliveries;
            if (publish) |committed| if (database.durable) |durable| {
                durable.version = committed;
            };
            if (record.mode == .versionchange) if (database.head()) |entry| {
                if (entry.upgrade == id) {
                    entry.upgrade = null;
                    if (entry.abandoned) self.removeEntryLocked(database, entry.id, &deliveries);
                }
            };
            const connection = record.connection;
            connection.open_transactions -= 1;
            if (self.away) |away| away.say(.{ .finish = id });
            if (connection.close_pending and connection.open_transactions == 0) self.removeConnectionLocked(database, connection, &deliveries);
            if (self.away == null) for (database.transactions.items) |waiting| {
                if (waiting.started or !database.canStart(waiting)) continue;
                self.noteLocked(&deliveries, database, .transaction, waiting.id, waiting.connection.endpoint, .wake, 0);
            };
        }
        self.destroyTransaction(finished.?);
        return deliveries;
    }

    // ------------------------------------------------- a process for each page

    /// In a page's process: the browser decided `news` (BORROWED). On the
    /// channel's reading thread, whose no record is.
    pub fn hearNews(self: *IDBServer, away: *away_mod.DatabaseChannel, news: away_mod.News) void {
        var deliveries: Deliveries = .{};
        defer self.deliver(&deliveries);
        self.lock();
        defer self.unlock();
        switch (news) {
            .advance => |its| {
                const database = away.databases.get(its.database) orelse return;
                const entry = database.findEntry(its.entry) orelse return;
                self.noteLocked(&deliveries, database, .entry, entry.id, entry.endpoint, .advance, 0);
            },
            .versionchange => |its| {
                const connection = if (away.databases.get(its.database)) |database| database.findConnection(its.connection) else null;
                // Closed meanwhile.
                const found = connection orelse return away.say(.{ .acknowledge = its.change });
                self.noteLocked(&deliveries, away.databases.get(its.database).?, .connection, found.id, found.endpoint, .{ .versionchange = .{ .old_version = its.old_version, .new_version = its.new_version, .posted = true } }, its.change);
            },
            .forced_close => |its| {
                const database = away.databases.get(its.database) orelse return;
                self.severLocked(database, its.connection, &deliveries) catch return;
            },
            .started => |its| {
                const database = away.databases.get(its.database) orelse return;
                const record = database.findTransaction(its.transaction) orelse return;
                // Whoever had these stores before it is over, here and in every other process.
                if (its.generators.len != 0) if (database.durable) |copy| {
                    var stores = copy.object_stores.valueIterator();
                    while (stores.next()) |store| for (its.generators) |generator| {
                        if (generator.store == store.record_data.definition_id) store.record_data.key_generator = generator.current;
                    };
                };
                record.may_start = true;
                self.noteLocked(&deliveries, database, .transaction, record.id, record.connection.endpoint, .wake, 0);
            },
            .contend => |environment| {
                var it = self.databases.valueIterator();
                while (it.next()) |database| {
                    for (database.*.connections.items) |connection| if (@intFromPtr(connection.endpoint.environment) == environment) return connection.endpoint.contend();
                    for (database.*.queue.items) |entry| if (@intFromPtr(entry.endpoint.environment) == environment) return entry.endpoint.contend();
                }
            },
        }
    }

    /// With the lock: `clearLocked` in a page's process, for its connection `id`.
    fn severLocked(self: *IDBServer, database: *UniqueIDBDatabase, id: Id, deliveries: *Deliveries) Allocator.Error!void {
        const connection = database.findConnection(id) orelse return;
        try database.severed.ensureUnusedCapacity(self.allocator, 1);
        var index: usize = 0;
        while (index < database.transactions.items.len) {
            const transaction = database.transactions.items[index];
            if (transaction.connection != connection) {
                index += 1;
                continue;
            }
            // (Its own end finds no record, and the browser hears of it here.)
            if (self.away) |away| away.say(.{ .finish = transaction.id });
            _ = database.transactions.orderedRemove(index);
            self.destroyTransaction(transaction);
        }
        connection.open_transactions = 0;
        if (self.away) |away| away.say(.{ .close = id });
        for (database.connections.items, 0..) |its, place| if (its == connection) {
            _ = database.connections.orderedRemove(place);
            break;
        };
        database.severed.appendAssumeCapacity(connection);
        // What it opened is gone; a database that was made since is another.
        const native: *IDBDatabase = @ptrCast(@alignCast(connection.client.context));
        if (native.backing) |copy| {
            copy.revoked.store(true, .release);
            if (database.durable == copy) {
                database.durable = null;
                copy.releaseHeapOwnership();
            }
        }
        self.noteLocked(deliveries, database, .connection, connection.id, connection.endpoint, .forced_close, 0);
    }

    /// In the browser's process, for relay.zig: whether `entry` is the request
    /// at the head of the queue.
    pub fn isHead(self: *IDBServer, database: *UniqueIDBDatabase, entry: Id) bool {
        self.lock();
        defer self.unlock();
        const head = database.head() orelse return false;
        return head.id == entry;
    }

    /// Whether nobody has `database` open: an upgrade or a deletion may be.
    pub fn isAlone(self: *IDBServer, database: *UniqueIDBDatabase) bool {
        self.lock();
        defer self.unlock();
        return database.connections.items.len == 0 and database.transactions.items.len == 0;
    }

    /// `openConnection` for a page's process, which has the connection's object
    /// itself: the connection's record, whose agent `endpoint` (taken) and
    /// `client` are, and the database that it opened, RETAINED.
    pub fn openRecord(self: *IDBServer, database: *UniqueIDBDatabase, version: u64, endpoint: Endpoint, client: Client) (Allocator.Error || IDBError)!struct { id: Id, old_version: u64, durable: *IDBDatabase } {
        var owned = endpoint;
        errdefer owned.release();
        const record = try self.allocator.create(ConnectionRecord);
        errdefer self.allocator.destroy(record);
        self.lock();
        defer self.unlock();
        if (database.head()) |entry| if (entry.cleared) return IDBError.AbortError;
        const made_now = database.durable == null;
        if (made_now) try self.makeDurableLocked(database, 0);
        const durable = database.durable.?;
        if (version < durable.version) return IDBError.VersionError;
        try database.connections.append(self.allocator, record);
        record.* = .{ .id = self.nextId(), .endpoint = owned, .client = client };
        durable.retain();
        return .{ .id = record.id, .old_version = durable.version, .durable = durable };
    }

    /// With the lock: a database of `version` where there is none.
    fn makeDurableLocked(self: *IDBServer, database: *UniqueIDBDatabase, version: u64) Allocator.Error!void {
        const durable = try self.allocator.create(IDBDatabase);
        errdefer self.allocator.destroy(durable);
        const name = try self.allocator.dupe(u8, database.name);
        durable.* = IDBDatabase.init(self.allocator, name, version);
        durable.owned_name = name;
        durable.schema_mutex = &self.mutex;
        database.durable = durable;
        // Its id in the backing store, written by its first upgrade's
        // commit with its directory entry.
        if (self.backingStore()) |backing| durable.store_id = backing.allocateDatabaseId();
        database.persisted = false;
    }

    // ----------------------------------------------------------------- delivery

    /// With the lock: tell record `id` `note` - directly after the lock
    /// drops when `endpoint` is this thread's, else by a task posted to it.
    fn noteLocked(self: *IDBServer, deliveries: *Deliveries, database: *UniqueIDBDatabase, kind: @FieldType(Delivery, "kind"), id: Id, endpoint: Endpoint, note: Note, ack_entry: Id) void {
        const delivery: Delivery = .{ .database = database, .kind = kind, .id = id, .note = note, .ack_entry = ack_entry };
        if (endpoint.isHere()) {
            deliveries.local.append(self.allocator, delivery) catch {
                // Never to be told: a versionchange counts as acknowledged.
                if (note == .versionchange) self.acknowledgeLocked(database, ack_entry);
            };
            return;
        }
        const posted = Posted.create(self, delivery) catch {
            if (note == .versionchange) self.acknowledgeLocked(database, ack_entry);
            return;
        };
        database.holders += 1;
        deliveries.remote.ensureUnusedCapacity(self.allocator, 1) catch {
            database.holders -= 1;
            self.allocator.destroy(posted);
            if (note == .versionchange) self.acknowledgeLocked(database, ack_entry);
            return;
        };
        deliveries.remote.appendAssumeCapacity(.{ .endpoint = endpoint.shared(), .task = posted.task() });
    }

    /// With the lock: an acknowledgement that cannot be posted or told.
    /// Its advance, if it was the last, is lost with it - so it never is:
    /// the request waiting on acknowledgements is told directly when this is
    /// its thread, and is otherwise left for the next acknowledgement or
    /// close (allocation failure only).
    fn acknowledgeLocked(_: *IDBServer, database: *UniqueIDBDatabase, id: Id) void {
        const entry = database.findEntry(id) orelse return;
        if (entry.pending_acks > 0) entry.pending_acks -= 1;
    }

    /// With the lock: `endpoint`'s sink reference goes after the lock
    /// drops (`Deliveries.releases`).
    fn releaseLocked(self: *IDBServer, deliveries: *Deliveries, endpoint: *Endpoint) void {
        if (endpoint.sink == null) return;
        deliveries.releases.append(self.allocator, endpoint.*) catch {
            // No room to defer it: the sink is still held by its loop while
            // its agent has records here, so this is not its last reference.
            endpoint.release();
            return;
        };
        endpoint.sink = null;
    }

    /// After the lock: post what goes to other threads, then tell this
    /// thread's records, each looked up again by id.
    pub fn deliver(self: *IDBServer, deliveries: *Deliveries) void {
        for (deliveries.releases.items) |*endpoint| endpoint.release();
        deliveries.releases.deinit(self.allocator);
        for (deliveries.remote.items) |*remote| {
            remote.endpoint.post(remote.task);
            remote.endpoint.release();
        }
        deliveries.remote.deinit(self.allocator);
        for (deliveries.local.items) |delivery| self.tell(delivery);
        deliveries.local.deinit(self.allocator);
    }

    /// On the record's thread: find it, and tell it.
    fn tell(self: *IDBServer, delivery: Delivery) void {
        if (delivery.note == .forced_close) return self.tellSevered(delivery);
        const client = blk: {
            self.lock();
            defer self.unlock();
            break :blk self.clientLocked(delivery);
        };
        if (client) |found| found.call(found.context, delivery.note);
        if (delivery.note == .versionchange and !(client != null and client.?.acknowledges)) self.acknowledge(delivery.database, delivery.ack_entry);
    }

    /// A connection that was closed by force, on its thread: its record goes,
    /// and then it is told - its agent, which alone frees it, runs this.
    fn tellSevered(self: *IDBServer, delivery: Delivery) void {
        const record = blk: {
            self.lock();
            defer self.unlock();
            break :blk delivery.database.takeSevered(delivery.id);
        } orelse return;
        defer self.allocator.destroy(record);
        // Outside the lock: the last reference closes the sink.
        defer record.endpoint.release();
        record.client.call(record.client.context, delivery.note);
    }

    /// Whom to tell, on the record's thread: a transaction that the browser let
    /// start has started from here on.
    fn clientLocked(_: *IDBServer, delivery: Delivery) ?Client {
        const database = delivery.database;
        return switch (delivery.kind) {
            .entry => if (database.findEntry(delivery.id)) |entry| if (entry.abandoned) null else entry.client else null,
            .connection => if (database.findConnection(delivery.id)) |connection| if (connection.close_pending) null else connection.client else null,
            .transaction => if (database.findTransaction(delivery.id)) |transaction| found: {
                if (delivery.note == .wake and transaction.may_start) transaction.started = true;
                break :found transaction.client;
            } else null,
        };
    }

    /// A note posted to another thread's loop. Holds its database record
    /// (`holders`) until it runs or is dropped; the server outlives it (the
    /// Browser's scope ends after every loop of the Browser, and a loop's end
    /// drops what it did not run).
    const Posted = struct {
        server: *IDBServer,
        delivery: Delivery,

        fn create(server: *IDBServer, delivery: Delivery) Allocator.Error!*Posted {
            const self = try server.allocator.create(Posted);
            self.* = .{ .server = server, .delivery = delivery };
            return self;
        }

        fn task(self: *Posted) Task {
            return .{ .run = run, .drop = drop, .data = self };
        }

        fn run(data: ?*anyopaque) void {
            const self: *Posted = @ptrCast(@alignCast(data.?));
            const server = self.server;
            const delivery = self.delivery;
            server.allocator.destroy(self);
            server.tell(delivery);
            server.release(delivery.database);
        }

        /// Never to run (its loop ended): a versionchange counts as
        /// acknowledged, as for a connection found closed.
        fn drop(data: ?*anyopaque) void {
            const self: *Posted = @ptrCast(@alignCast(data.?));
            const server = self.server;
            const delivery = self.delivery;
            server.allocator.destroy(self);
            if (delivery.note == .versionchange) server.acknowledge(delivery.database, delivery.ack_entry);
            server.release(delivery.database);
        }
    };
};
