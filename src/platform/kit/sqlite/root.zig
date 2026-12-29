//! kit/sqlite: the storage engine (docs/platform-protocol.md 6.6) over SQLite,
//! for a Browser with a profile directory - every platform's (the user's
//! ruling, 2026-11-21: "SQLite everywhere"; Firefox and Safari keep their
//! profile state in SQLite, Chrome its cookies). A Browser with no profile
//! directory keeps kit/memory_store.
//!
//! Layout: one database file per store, `<profile>/stores/<hex(name)>.sqlite`,
//! holding one table, `kv(key BLOB PRIMARY KEY, value BLOB) WITHOUT ROWID`. A
//! BLOB compares with memcmp() and a shorter prefix first (sqlite.org
//! datatype3 "Comparison Expressions", collating sequence BINARY), which is
//! 6.6's one key order: lexicographic over unsigned bytes. A file per store
//! lets two stores' writers work at once, as 6.6's "one writer at a time" is
//! per store; deleteStore removes the files.
//!
//! Connections: SQLite's transactions are per connection, and 6.6 runs one
//! transaction per calling thread, so each transaction takes a connection of
//! its own from the store's idle list (opened on demand, returned at its
//! end): readers run beside the writer, each on its snapshot - WAL readers
//! see the database as of their read transaction's start, which `begin`
//! takes at once. One writer per store: a second write transaction while one
//! is open is error.Conflict at once, as kit/memory_store answers.
//!
//! Pragmas, where the engines that keep their profiles in SQLite agree:
//! - journal_mode=WAL: WebKit's SQLiteDatabase::open (Source/WebCore/
//!   platform/sql/SQLiteDatabase.cpp, useWALJournalMode: "PRAGMA
//!   journal_mode=WAL;") and Firefox's profile databases, whose mozStorage
//!   connection assumes it ("Normal is the suggested value for WAL journals",
//!   storage/mozStorageConnection.cpp Connection::initializeInternal).
//! - synchronous: they differ - mozStorage sets NORMAL (initializeInternal:
//!   "PRAGMA synchronous = NORMAL;", OFF on Android), WebKit leaves SQLite's
//!   default, FULL (SQLiteDatabase only offers setSynchronous()). 6.6 says a
//!   persistent store's commit is "durable on return", which in WAL mode is
//!   FULL's guarantee alone (NORMAL may roll back the last commits after a
//!   power loss: sqlite.org pragma.html#pragma_synchronous): FULL, WebKit's.
//! - busy_timeout 100 ms: mozStorage's DEFAULT_ASYNC_BUSY_TIMEOUT_MS. Only a
//!   checkpoint can make a reader wait: the profile lock keeps every other
//!   process out (kit/posix ProfileLock), and writers never queue (Conflict).
//! - temp_store=MEMORY: WebKit's SQLiteDatabase::open.
//!
//! The write-ahead log: a commit is written there, and copied into the store
//! by a checkpoint, at the commit that brings the log to 1000 pages (4 MB:
//! `logGrew`, as SQLite's own hook does it). Both end where a transaction still reads from the log: what
//! came after that one began is not copied, and the file is begun again only
//! once nobody reads from it (sqlite.org/wal.html, "Avoiding Excessively
//! Large WAL Files": "checkpoint starvation"). It never gets shorter by
//! itself, not at the Browser's end or at the next start either. So a commit
//! that finds it over `log_limit` copies it whole and cuts it to nothing
//! (`PRAGMA wal_checkpoint(TRUNCATE)`), if nobody reads; the protocol's
//! `compactStore` does it when the store's owner asks, or for every store at
//! the profile's end and its start (GitHub #1902). WebKit cuts a log at each
//! commit that finds 1000 pages in it (platform/sql/SQLiteDatabase.cpp,
//! walAutomaticTruncationHook), Firefox IndexedDB's when its connection is
//! idle and when it closes (dom/indexedDB/ActorsParent.cpp,
//! CheckpointMode::Truncate).
//!
//! The C API is declared here (`c`): no header is needed on any host, only
//! the library, which the adapters declare (their platform_build.zig, src/platform/
//! platform_build_protocol.zig).
const std = @import("std");
const invariant = @import("invariant");
const platform = @import("platform");
const host = @import("host");

const Bytes = platform.Bytes;
const StoreError = platform.StoreError;

/// The SQLite C API this store uses (sqlite.org/c3ref).
const c = struct {
    const sqlite3 = opaque {};
    const sqlite3_stmt = opaque {};

    const OK = 0;
    const BUSY = 5;
    const LOCKED = 6;
    const NOMEM = 7;
    const READONLY = 8;
    const IOERR = 10;
    const CORRUPT = 11;
    const FULL = 13;
    const CANTOPEN = 14;
    const NOTADB = 26;
    const ROW = 100;
    const DONE = 101;

    const OPEN_READWRITE = 0x00000002;
    const OPEN_CREATE = 0x00000004;
    const OPEN_URI = 0x00000040;
    const OPEN_NOMUTEX = 0x00008000;

    /// SQLITE_TRANSIENT: SQLite copies the bound bytes before the call
    /// returns. sqlite3.h defines it as `((sqlite3_destructor_type)-1)`, a
    /// value no function is at: the destructor's type is `align(1)` so the
    /// all-ones address is a valid value of it on every target (a function
    /// pointer is 4-aligned on aarch64, where a plain `*const fn` refuses
    /// it at compile time).
    const Destructor = ?*align(1) const fn (?*anyopaque) callconv(.c) void;
    const TRANSIENT: Destructor = @ptrFromInt(std.math.maxInt(usize));

    extern fn sqlite3_open_v2(filename: [*:0]const u8, db: *?*sqlite3, flags: c_int, vfs: ?[*:0]const u8) c_int;
    extern fn sqlite3_close_v2(db: ?*sqlite3) c_int;
    extern fn sqlite3_exec(db: *sqlite3, sql: [*:0]const u8, callback: ?*const anyopaque, arg: ?*anyopaque, errmsg: ?*?[*:0]u8) c_int;
    extern fn sqlite3_busy_timeout(db: *sqlite3, ms: c_int) c_int;
    const WalHook = *const fn (context: ?*anyopaque, db: *sqlite3, name: [*:0]const u8, pages: c_int) callconv(.c) c_int;
    extern fn sqlite3_wal_hook(db: *sqlite3, hook: ?WalHook, context: ?*anyopaque) ?*anyopaque;
    extern fn sqlite3_wal_checkpoint(db: *sqlite3, name: ?[*:0]const u8) c_int;
    const PREPARE_PERSISTENT: c_uint = 0x01;
    extern fn sqlite3_prepare_v3(db: *sqlite3, sql: [*]const u8, bytes: c_int, flags: c_uint, stmt: *?*sqlite3_stmt, tail: ?*?[*]const u8) c_int;
    extern fn sqlite3_step(stmt: *sqlite3_stmt) c_int;
    extern fn sqlite3_reset(stmt: *sqlite3_stmt) c_int;
    extern fn sqlite3_clear_bindings(stmt: *sqlite3_stmt) c_int;
    extern fn sqlite3_finalize(stmt: ?*sqlite3_stmt) c_int;
    extern fn sqlite3_bind_blob(stmt: *sqlite3_stmt, index: c_int, value: ?*const anyopaque, bytes: c_int, destructor: Destructor) c_int;
    extern fn sqlite3_column_blob(stmt: *sqlite3_stmt, column: c_int) ?*const anyopaque;
    extern fn sqlite3_column_bytes(stmt: *sqlite3_stmt, column: c_int) c_int;
    extern fn sqlite3_column_int64(stmt: *sqlite3_stmt, column: c_int) i64;
};

fn lock(mutex: *std.Io.Mutex) void {
    std.Io.Threaded.mutexLockUncancelable(mutex);
}

fn unlock(mutex: *std.Io.Mutex) void {
    std.Io.Threaded.mutexUnlock(mutex);
}

/// A result code as the protocol's StoreError (primary codes: the low byte
/// of an extended one).
fn storeError(code: c_int) StoreError {
    return switch (code & 0xff) {
        c.NOMEM => error.OutOfMemory,
        c.BUSY, c.LOCKED => error.Conflict,
        c.CORRUPT, c.NOTADB => error.Corrupt,
        c.FULL => error.QuotaExceeded,
        else => error.Io,
    };
}

fn check(code: c_int) StoreError!void {
    if (code != c.OK) return storeError(code);
}

/// The one table of a store file, and the connection's settings.
const schema =
    \\PRAGMA journal_mode=WAL;
    \\PRAGMA synchronous=FULL;
    \\PRAGMA temp_store=MEMORY;
    \\CREATE TABLE IF NOT EXISTS kv(key BLOB PRIMARY KEY NOT NULL, value BLOB NOT NULL) WITHOUT ROWID;
;

/// The pages of a log which a commit copies into the store, SQLite's own
/// number (sqlite.org/c3ref/wal_autocheckpoint.html).
const copied_pages = 1000;

/// How large a store's log stays, on the disk: twice what a commit copies,
/// so that the small commits never come here.
const log_limit = 8 << 20;

/// SQLite's pages, where nobody asks for others (sqlite.org/pgszchng2016.html).
const page_bytes = 4096;

/// How long a connection waits for a lock (the pragmas above).
const busy_ms = 100;

/// What a connection is asked again and again. SQLite compiles a statement's text
/// each time that it is prepared, which cost as much as what a small put does.
const Usual = enum {
    begin_write,
    begin_read,
    first_read,
    commit,
    rollback,
    get,
    put,
    delete,

    fn text(self: Usual) []const u8 {
        return switch (self) {
            .begin_write => "BEGIN IMMEDIATE;",
            .begin_read => "BEGIN DEFERRED;",
            .first_read => "SELECT count(*) FROM kv WHERE 0;",
            .commit => "COMMIT;",
            .rollback => "ROLLBACK;",
            .get => "SELECT value FROM kv WHERE key = ?1;",
            .put => "INSERT OR REPLACE INTO kv(key, value) VALUES(?1, ?2);",
            .delete => "DELETE FROM kv WHERE key = ?1;",
        };
    }
};

/// One connection to a store's file.
const Connection = struct {
    db: *c.sqlite3,
    /// The usual statements, each compiled when it is first asked for, OWNED:
    /// `close` ends them. Between two uses each is reset and holds no value.
    kept: std.EnumArray(Usual, ?*c.sqlite3_stmt) = .initFill(null),

    fn open(data: *StoreData) StoreError!Connection {
        var db: ?*c.sqlite3 = null;
        const code = c.sqlite3_open_v2(data.path.ptr, &db, c.OPEN_READWRITE | c.OPEN_CREATE | c.OPEN_URI | c.OPEN_NOMUTEX, null);
        if (code != c.OK) {
            _ = c.sqlite3_close_v2(db);
            return storeError(code);
        }
        const handle = db.?;
        errdefer _ = c.sqlite3_close_v2(handle);
        _ = c.sqlite3_busy_timeout(handle, busy_ms);
        // In the place of SQLite's own, which only copies.
        _ = c.sqlite3_wal_hook(handle, logGrew, data);
        try check(c.sqlite3_exec(handle, schema, null, null, null));
        return .{ .db = handle };
    }

    /// A commit has left `pages` in the log.
    fn logGrew(context: ?*anyopaque, db: *c.sqlite3, name: [*:0]const u8, pages: c_int) callconv(.c) c_int {
        const data: *StoreData = @ptrCast(@alignCast(context.?));
        if (pages > log_limit / page_bytes) data.log_is_due.store(true, .monotonic);
        // As SQLite's own hook (main.c, sqlite3WalDefaultHook), whatever comes
        // of it: the commit stands.
        if (pages >= copied_pages) _ = c.sqlite3_wal_checkpoint(db, name);
        return c.OK;
    }

    /// Copy the whole log into the store and cut it to nothing: not while a
    /// transaction reads from it, for whose end this waits `ms` at most.
    fn emptyLog(self: Connection, ms: c_int) void {
        _ = c.sqlite3_busy_timeout(self.db, ms);
        defer _ = c.sqlite3_busy_timeout(self.db, busy_ms);
        // What it could not do its row says; the file does as well.
        self.exec("PRAGMA wal_checkpoint(TRUNCATE);") catch {};
    }

    fn close(self: Connection) void {
        for (self.kept.values) |stmt| _ = c.sqlite3_finalize(stmt);
        _ = c.sqlite3_close_v2(self.db);
    }

    /// The usual statement `which`, for one use, which `done` ends.
    fn usual(self: *Connection, which: Usual) StoreError!*c.sqlite3_stmt {
        if (self.kept.get(which)) |stmt| return stmt;
        const stmt = try self.compile(which.text(), c.PREPARE_PERSISTENT);
        self.kept.set(which, stmt);
        return stmt;
    }

    /// (What reset says is what the last step said, which its caller has heard.)
    fn done(stmt: *c.sqlite3_stmt) void {
        _ = c.sqlite3_reset(stmt);
        _ = c.sqlite3_clear_bindings(stmt);
    }

    /// The usual statement `which`, which takes no value and gives none that anybody reads.
    fn run(self: *Connection, which: Usual) StoreError!void {
        const stmt = try self.usual(which);
        defer done(stmt);
        return switch (c.sqlite3_step(stmt)) {
            c.ROW, c.DONE => {},
            else => |code| storeError(code),
        };
    }

    fn exec(self: Connection, sql: [:0]const u8) StoreError!void {
        return check(c.sqlite3_exec(self.db, sql.ptr, null, null, null));
    }

    /// A statement for this once, OWNED by the caller.
    fn prepare(self: *Connection, sql: []const u8) StoreError!*c.sqlite3_stmt {
        return self.compile(sql, 0);
    }

    fn compile(self: *Connection, sql: []const u8, flags: c_uint) StoreError!*c.sqlite3_stmt {
        var stmt: ?*c.sqlite3_stmt = null;
        const code = c.sqlite3_prepare_v3(self.db, sql.ptr, @intCast(sql.len), flags, &stmt, null);
        if (code != c.OK) {
            _ = c.sqlite3_finalize(stmt);
            return storeError(code);
        }
        return stmt.?;
    }
};

fn bindBytes(stmt: *c.sqlite3_stmt, index: c_int, bytes: []const u8) StoreError!void {
    // A zero-length BLOB, never NULL: a key or value of no bytes is one.
    const empty = [_]u8{0};
    const ptr: *const anyopaque = if (bytes.len == 0) &empty else bytes.ptr;
    try check(c.sqlite3_bind_blob(stmt, index, ptr, @intCast(bytes.len), c.TRANSIENT));
}

fn columnBytes(stmt: *c.sqlite3_stmt, column: c_int) []const u8 {
    const len: usize = @intCast(c.sqlite3_column_bytes(stmt, column));
    if (len == 0) return &.{};
    const ptr: [*]const u8 = @ptrCast(c.sqlite3_column_blob(stmt, column) orelse return &.{});
    return ptr[0..len];
}

/// One store: its file and its idle connections.
const StoreData = struct {
    /// The protocol handle of this store is this field's address (as
    /// kit/memory_store's): kit/browser_state tells the engines apart by it.
    engine: platform.StorageEngine = .sqlite,
    allocator: std.mem.Allocator,
    name: []u8,
    /// The file's path, or a shared-cache memory URI for an in_memory store.
    path: [:0]u8,
    mutex: std.Io.Mutex = .init,
    writer_open: bool = false,
    idle: std.ArrayList(Connection) = .empty,
    /// The path of its write-ahead log; null for an in_memory store, which
    /// has none.
    log: ?[]u8 = null,
    /// Whether the log may be over its limit, so that a commit has to look at
    /// the file: set by a commit that has left so much there (`logGrew`),
    /// by a write that was taken back, whose size nobody says, and by a try
    /// to empty the log that a transaction which reads has stopped.
    log_is_due: std.atomic.Value(bool) = .init(false),
    /// An in_memory store's own connection, kept open for the store's life:
    /// a shared-cache memory database lives while one is.
    anchor: ?Connection = null,

    fn take(self: *StoreData) StoreError!Connection {
        lock(&self.mutex);
        const reused = self.idle.pop();
        unlock(&self.mutex);
        return reused orelse Connection.open(self);
    }

    fn give(self: *StoreData, connection: Connection) void {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        self.idle.append(self.allocator, connection) catch connection.close();
    }

    /// Whether its log is as large as one may stay.
    fn hasLargeLog(self: *const StoreData) bool {
        const path = self.log orelse return false;
        const info = std.Io.Dir.cwd().statFile(host.io(), path, .{}) catch return false;
        return info.size > log_limit;
    }

    /// Its log is not large, or not any more. False: a transaction reads
    /// from it, or the disk said no.
    fn emptyLog(self: *StoreData, readers: platform.StoreReaders) bool {
        // First: what grows it from now on says so again.
        self.log_is_due.store(false, .monotonic);
        if (!self.hasLargeLog()) return true;
        if (self.take()) |connection| {
            defer self.give(connection);
            connection.emptyLog(if (readers == .wait) busy_ms else 0);
            if (!self.hasLargeLog()) return true;
        } else |_| {}
        self.log_is_due.store(true, .monotonic);
        return false;
    }

    fn destroy(self: *StoreData) void {
        for (self.idle.items) |connection| connection.close();
        self.idle.deinit(self.allocator);
        if (self.anchor) |connection| connection.close();
        if (self.log) |path| self.allocator.free(path);
        self.allocator.free(self.path);
        self.allocator.free(self.name);
        self.allocator.destroy(self);
    }
};

/// A Browser's stores under its profile directory. Embedded in kit/browser_state.
pub const Stores = struct {
    allocator: std.mem.Allocator,
    /// `<profile>/stores`, owned.
    directory: []u8,
    mutex: std.Io.Mutex = .init,
    stores: std.ArrayList(*StoreData) = .empty,

    /// The stores of the profile at `profile_dir` (made when missing).
    pub fn open(allocator: std.mem.Allocator, profile_dir: []const u8) StoreError!Stores {
        const directory = std.fs.path.join(allocator, &.{ profile_dir, "stores" }) catch return error.OutOfMemory;
        errdefer allocator.free(directory);
        std.Io.Dir.cwd().createDirPath(host.io(), directory) catch return error.Io;
        return .{ .allocator = allocator, .directory = directory };
    }

    pub fn deinit(self: *Stores) void {
        for (self.stores.items) |data| data.destroy();
        self.stores.deinit(self.allocator);
        self.allocator.free(self.directory);
    }

    fn lookup(self: *Stores, name: []const u8) ?usize {
        for (self.stores.items, 0..) |data, i| {
            if (std.mem.eql(u8, data.name, name)) return i;
        }
        return null;
    }

    /// `<directory>/<hex(name)>.sqlite`: any name, as a safe file name.
    fn pathOf(self: *const Stores, name: []const u8) StoreError![:0]u8 {
        const hex = std.fmt.allocPrint(self.allocator, "{x}", .{name}) catch return error.OutOfMemory;
        defer self.allocator.free(hex);
        return std.fmt.allocPrintSentinel(self.allocator, "{s}/{s}.sqlite", .{ self.directory, hex }, 0) catch error.OutOfMemory;
    }

    /// The protocol's `openStore`: the named store's file, made when
    /// `options.create`; NotFound otherwise when it has none. An in_memory
    /// store is a shared-cache memory database of its own.
    pub fn openStore(self: *Stores, name: platform.Str, options: platform.StoreOptions) StoreError!*platform.Store {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        if (self.lookup(name.slice())) |i| return @ptrCast(&self.stores.items[i].engine);
        const data = try self.allocator.create(StoreData);
        errdefer self.allocator.destroy(data);
        const owned_name = try self.allocator.dupe(u8, name.slice());
        errdefer self.allocator.free(owned_name);
        const path: [:0]u8 = if (options.in_memory)
            std.fmt.allocPrintSentinel(self.allocator, "file:crane-memory-{x}?mode=memory&cache=shared", .{@intFromPtr(data)}, 0) catch return error.OutOfMemory
        else
            try self.pathOf(name.slice());
        errdefer self.allocator.free(path);
        if (!options.in_memory and !options.create) {
            std.Io.Dir.cwd().access(host.io(), path, .{}) catch return error.NotFound;
        }
        const log: ?[]u8 = if (options.in_memory) null else try std.mem.concat(self.allocator, u8, &.{ path, "-wal" });
        errdefer if (log) |owned| self.allocator.free(owned);
        data.* = .{ .allocator = self.allocator, .name = owned_name, .path = path, .log = log };
        // The first connection makes the file and its table now, so a store
        // that cannot be made fails at its open.
        const first = try Connection.open(data);
        if (options.in_memory) data.anchor = first else data.idle.append(self.allocator, first) catch {
            first.close();
            return error.OutOfMemory;
        };
        errdefer if (data.anchor) |anchor| anchor.close();
        try self.stores.append(self.allocator, data);
        return @ptrCast(&data.engine);
    }

    /// `emptyLog` for every store of the profile. A log is there before its store is
    /// opened where the Browser before was ended by force, or was of a
    /// version that let it grow.
    pub fn emptyLogs(self: *Stores, readers: platform.StoreReaders) bool {
        var directory = std.Io.Dir.cwd().openDir(host.io(), self.directory, .{ .iterate = true }) catch return false;
        defer directory.close(host.io());
        var entries = directory.iterate();
        var all = true;
        while (entries.next(host.io()) catch return false) |entry| {
            const hex = std.mem.cutSuffix(u8, entry.name, ".sqlite-wal") orelse continue;
            const name = self.allocator.alloc(u8, hex.len / 2) catch return false;
            defer self.allocator.free(name);
            _ = std.fmt.hexToBytes(name, hex) catch continue;
            const store = self.openStore(.from(name), .{ .create = false }) catch continue;
            if (!emptyLog(store, readers)) all = false;
        }
        return all;
    }

    /// The protocol's `deleteStore`: the store and its files go.
    pub fn deleteStore(self: *Stores, name: platform.Str) StoreError!void {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        const i = self.lookup(name.slice()) orelse {
            // A store of an earlier Browser on this profile, never opened by
            // this one: its files.
            const path = try self.pathOf(name.slice());
            defer self.allocator.free(path);
            return deleteFiles(self.allocator, path, true);
        };
        const data = self.stores.orderedRemove(i);
        const in_memory = data.anchor != null;
        const path = self.allocator.dupe(u8, data.path) catch {
            data.destroy();
            return error.OutOfMemory;
        };
        defer self.allocator.free(path);
        data.destroy();
        if (!in_memory) try deleteFiles(self.allocator, path, false);
    }
};

/// A store file and its WAL companions.
fn deleteFiles(allocator: std.mem.Allocator, path: []const u8, must_exist: bool) StoreError!void {
    const io = host.io();
    const cwd = std.Io.Dir.cwd();
    cwd.deleteFile(io, path) catch |err| switch (err) {
        error.FileNotFound => if (must_exist) return error.NotFound,
        else => return error.Io,
    };
    for ([_][]const u8{ "-wal", "-shm" }) |suffix| {
        const companion = std.fmt.allocPrint(allocator, "{s}{s}", .{ path, suffix }) catch return error.OutOfMemory;
        defer allocator.free(companion);
        cwd.deleteFile(io, companion) catch {};
    }
}

fn storeData(store: *platform.Store) *StoreData {
    const engine: *platform.StorageEngine = @ptrCast(@alignCast(store));
    return @alignCast(@fieldParentPtr("engine", engine));
}

/// Stores live as long as their Browser (or until deleted): closing a handle
/// leaves the data in place, as kit/memory_store's.
pub fn closeStore(store: *platform.Store) void {
    _ = store;
}

/// The protocol's `compactStore`, for one store.
pub fn emptyLog(store: *platform.Store, readers: platform.StoreReaders) bool {
    return storeData(store).emptyLog(readers);
}

const Transaction = struct {
    /// The handle is this field's address (see StoreData.engine).
    engine: platform.StorageEngine = .sqlite,
    data: *StoreData,
    mode: platform.TransactionMode,
    connection: Connection,
};

fn transactionOf(transaction: *platform.StoreTransaction) *Transaction {
    const engine: *platform.StorageEngine = @ptrCast(@alignCast(transaction));
    return @alignCast(@fieldParentPtr("engine", engine));
}

pub fn beginTransaction(store: *platform.Store, mode: platform.TransactionMode) StoreError!*platform.StoreTransaction {
    const data = storeData(store);
    if (mode == .write) {
        lock(&data.mutex);
        defer unlock(&data.mutex);
        if (data.writer_open) return error.Conflict;
        data.writer_open = true;
    }
    errdefer if (mode == .write) {
        lock(&data.mutex);
        data.writer_open = false;
        unlock(&data.mutex);
    };
    var connection = try data.take();
    errdefer data.give(connection);
    // A write transaction takes the write lock at once (IMMEDIATE); a read
    // one takes its snapshot at once - a WAL read transaction starts at its
    // first read - so it sees the store as of its begin, as 6.6 asks.
    switch (mode) {
        .write => try connection.run(.begin_write),
        .read => {
            try connection.run(.begin_read);
            connection.run(.first_read) catch |err| {
                connection.run(.rollback) catch {};
                return err;
            };
        },
    }
    const transaction = data.allocator.create(Transaction) catch {
        connection.run(.rollback) catch {};
        return error.OutOfMemory;
    };
    transaction.* = .{ .data = data, .mode = mode, .connection = connection };
    return @ptrCast(&transaction.engine);
}

fn end(transaction: *Transaction) void {
    const data = transaction.data;
    data.give(transaction.connection);
    if (transaction.mode == .write) {
        lock(&data.mutex);
        data.writer_open = false;
        unlock(&data.mutex);
    }
    data.allocator.destroy(transaction);
}

/// Durable on return (synchronous=FULL in WAL mode): the commit's frames are
/// synced to the WAL before COMMIT returns.
pub fn commitTransaction(handle: *platform.StoreTransaction) StoreError!void {
    const transaction = transactionOf(handle);
    const data = transaction.data;
    {
        defer end(transaction);
        transaction.connection.run(.commit) catch |err| {
            takeBack(transaction);
            return err;
        };
    }
    if (data.log_is_due.load(.monotonic)) _ = data.emptyLog(.now);
}

pub fn abortTransaction(handle: *platform.StoreTransaction) void {
    const transaction = transactionOf(handle);
    takeBack(transaction);
    end(transaction);
}

fn takeBack(transaction: *Transaction) void {
    transaction.connection.run(.rollback) catch {};
    if (transaction.mode == .write) transaction.data.log_is_due.store(true, .monotonic);
}

pub fn storeGet(handle: *platform.StoreTransaction, allocator: std.mem.Allocator, key: Bytes) StoreError!?[]u8 {
    const transaction = transactionOf(handle);
    const stmt = try transaction.connection.usual(.get);
    defer Connection.done(stmt);
    try bindBytes(stmt, 1, key.slice());
    return switch (c.sqlite3_step(stmt)) {
        c.ROW => try allocator.dupe(u8, columnBytes(stmt, 0)),
        c.DONE => null,
        else => |code| storeError(code),
    };
}

fn stepDone(stmt: *c.sqlite3_stmt) StoreError!void {
    const code = c.sqlite3_step(stmt);
    if (code != c.DONE) return storeError(code);
}

pub fn storePut(handle: *platform.StoreTransaction, key: Bytes, value: Bytes) StoreError!void {
    const transaction = transactionOf(handle);
    if (transaction.mode != .write) return error.Conflict;
    const stmt = try transaction.connection.usual(.put);
    defer Connection.done(stmt);
    try bindBytes(stmt, 1, key.slice());
    try bindBytes(stmt, 2, value.slice());
    try stepDone(stmt);
}

pub fn storeDelete(handle: *platform.StoreTransaction, key: Bytes) StoreError!void {
    const transaction = transactionOf(handle);
    if (transaction.mode != .write) return error.Conflict;
    const stmt = try transaction.connection.usual(.delete);
    defer Connection.done(stmt);
    try bindBytes(stmt, 1, key.slice());
    try stepDone(stmt);
}

/// The WHERE clause of `range` over `key` (bound as ?1 and ?2), and the
/// bounds it binds, in order.
const RangeSql = struct {
    clause: []const u8,
    binds_lower: bool,
    binds_upper: bool,

    fn of(range: platform.KeyRange) RangeSql {
        // [lower: none, open, closed][upper: none, open, closed]
        const table = [3][3][]const u8{
            .{ "1", "key < ?2", "key <= ?2" },
            .{ "key > ?1", "key > ?1 AND key < ?2", "key > ?1 AND key <= ?2" },
            .{ "key >= ?1", "key >= ?1 AND key < ?2", "key >= ?1 AND key <= ?2" },
        };
        const lower: usize = if (!range.has_lower) 0 else if (range.lower_open) 1 else 2;
        const upper: usize = if (!range.has_upper) 0 else if (range.upper_open) 1 else 2;
        return .{ .clause = table[lower][upper], .binds_lower = range.has_lower, .binds_upper = range.has_upper };
    }

    fn bind(self: RangeSql, stmt: *c.sqlite3_stmt, range: platform.KeyRange) StoreError!void {
        if (self.binds_lower) try bindBytes(stmt, 1, range.lower.slice());
        if (self.binds_upper) try bindBytes(stmt, 2, range.upper.slice());
    }
};

pub fn storeDeleteRange(handle: *platform.StoreTransaction, range: platform.KeyRange) StoreError!void {
    const transaction = transactionOf(handle);
    if (transaction.mode != .write) return error.Conflict;
    const where = RangeSql.of(range);
    var sql_buffer: [128]u8 = undefined;
    const sql = std.fmt.bufPrint(&sql_buffer, "DELETE FROM kv WHERE {s};", .{where.clause}) catch |err| invariant.unexpected(err, @src());
    const stmt = try transaction.connection.prepare(sql);
    defer _ = c.sqlite3_finalize(stmt);
    try where.bind(stmt, range);
    try stepDone(stmt);
}

const Cursor = struct {
    /// The handle is this field's address (see StoreData.engine).
    engine: platform.StorageEngine = .sqlite,
    allocator: std.mem.Allocator,
    stmt: *c.sqlite3_stmt,
    done: bool = false,
};

pub fn openCursor(handle: *platform.StoreTransaction, range: platform.KeyRange, direction: platform.CursorDirection) StoreError!*platform.StoreCursor {
    const transaction = transactionOf(handle);
    const where = RangeSql.of(range);
    var sql_buffer: [160]u8 = undefined;
    const sql = std.fmt.bufPrint(&sql_buffer, "SELECT key, value FROM kv WHERE {s} ORDER BY key {s};", .{ where.clause, if (direction == .forward) "ASC" else "DESC" }) catch |err| invariant.unexpected(err, @src());
    const stmt = try transaction.connection.prepare(sql);
    errdefer _ = c.sqlite3_finalize(stmt);
    // The bounds are bound now, copied by SQLite (SQLITE_TRANSIENT): the
    // caller's Bytes are borrowed for this call only.
    try where.bind(stmt, range);
    const cursor = try transaction.data.allocator.create(Cursor);
    cursor.* = .{ .allocator = transaction.data.allocator, .stmt = stmt };
    return @ptrCast(&cursor.engine);
}

fn cursorOf(handle: *platform.StoreCursor) *Cursor {
    const engine: *platform.StorageEngine = @ptrCast(@alignCast(handle));
    return @alignCast(@fieldParentPtr("engine", engine));
}

pub fn cursorNext(handle: *platform.StoreCursor, allocator: std.mem.Allocator) StoreError!?platform.KeyValue {
    const cursor = cursorOf(handle);
    if (cursor.done) return null;
    switch (c.sqlite3_step(cursor.stmt)) {
        c.ROW => {
            const key = try allocator.dupe(u8, columnBytes(cursor.stmt, 0));
            errdefer allocator.free(key);
            const value = try allocator.dupe(u8, columnBytes(cursor.stmt, 1));
            return .{ .key = Bytes.from(key), .value = Bytes.from(value) };
        },
        c.DONE => {
            cursor.done = true;
            return null;
        },
        else => |code| return storeError(code),
    }
}

pub fn closeCursor(handle: *platform.StoreCursor) void {
    const cursor = cursorOf(handle);
    _ = c.sqlite3_finalize(cursor.stmt);
    cursor.allocator.destroy(cursor);
}

/// `length` of a blob is in its row's header: a value's pages are not read.
pub fn storeSize(handle: *platform.StoreTransaction, range: platform.KeyRange) StoreError!u64 {
    const transaction = transactionOf(handle);
    const where = RangeSql.of(range);
    var sql_buffer: [160]u8 = undefined;
    const sql = std.fmt.bufPrint(&sql_buffer, "SELECT coalesce(sum(length(key) + length(value)), 0) FROM kv WHERE {s};", .{where.clause}) catch |err| invariant.unexpected(err, @src());
    const stmt = try transaction.connection.prepare(sql);
    defer _ = c.sqlite3_finalize(stmt);
    try where.bind(stmt, range);
    return switch (c.sqlite3_step(stmt)) {
        c.ROW => @intCast(@max(0, c.sqlite3_column_int64(stmt, 0))),
        else => |code| storeError(code),
    };
}
