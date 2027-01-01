//! The files of every site of a Browser, or of the Profile that several share (File System 3, "bucket file system"; GitHub #273): which names a
//! directory has, what is in each file, who has one open. A page, its workers and the processes of other pages all ask this one.
//!
//! NAMES AND CONTENTS are apart. The tree is rows of a store of the platform (docs/platform-protocol.md 6.6), and a file's row says under which
//! number its content is kept (content.zig): a file `files/<number>` of the profile's folder, or memory where the Browser has none. So a name
//! that a page gives is never one on the disk, and to replace what a file holds is to change one row, whole or not at all.
//!
//!   0x00                                          the next number (u64, big-endian)
//!   0x01 storage key 0x00 directory (u64 BE) name an entry of that directory (`Entry`); the root has the number 0
//!
//! A LOCATOR IS A PATH (2.1): a handle whose file was removed and made again is the new one's, as the specification has it.
//!
//! A writable stream writes into a content of its own, and its close() puts that in the place of the old one. Should the Browser end before,
//! however it ends, the file is as it was, and a content that no row names is removed at the next start (`removeLost`).
//!
//! TWO LOCKS. `queue` is held for a whole operation on the tree: the specification's file system queue. With a profile directory the
//! operations come from one thread anyway, the storage sequence, where a commit may wait for the disk. `mutex` guards what is counted here
//! and is never held while anything waits: to read a `File` takes that one alone, so no page's thread stands behind a commit.

const std = @import("std");
const Allocator = std.mem.Allocator;
const invariant = @import("invariant");
const platform = @import("platform");
const sequence_mod = @import("../sequence.zig");
const content_mod = @import("content.zig");
const Content = content_mod.Content;
pub const Bound = content_mod.Bound;

const log = std.log.scoped(.storage);

const store_name = "files";
const folder_name = "files";

pub const Error = error{
    OutOfMemory,
    /// Nothing has this name, or an entry of the path to it is gone.
    NotFound,
    /// A file where a directory is asked for, or the other way.
    TypeMismatch,
    /// A directory that has something, and is not to go with it.
    NotEmpty,
    /// Somebody has the file open (2.1 "take a lock").
    Locked,
    /// A `File` whose file has changed since (File API 7.1).
    Changed,
    /// The site has its quota, or there is no room for more.
    QuotaExceeded,
    /// The store failed, or the disk.
    StoreFailed,
};

pub const Kind = enum(u8) { file, directory };

pub const Id = u64;

/// Of a file, as it was when it was asked for. `change`: how often a synchronous handle has written into the content by then.
pub const State = struct { content: Id, size: u64, modified_ms: i64, change: u64 = 0 };

/// An entry of a directory.
pub const Child = struct { name: []const u8, kind: Kind };

/// What a file is opened for: a writable stream's, which has a content of its own, or a synchronous handle's, which has the file's.
const Use = enum { stream, handle };

/// A value of the store.
const Entry = struct {
    kind: Kind,
    /// A file's or a directory's own, for good.
    id: Id,
    /// A file's. 0: it is empty, and was never written.
    content: Id = 0,
    size: u64 = 0,
    modified_ms: i64 = 0,

    const length = 1 + 4 * 8;

    fn bytes(self: Entry) [length]u8 {
        var out: [length]u8 = undefined;
        out[0] = @backingInt(self.kind);
        inline for (.{ self.id, self.content, self.size, @as(u64, @bitCast(self.modified_ms)) }, 0..) |number, i| std.mem.writeInt(u64, out[1 + 8 * i ..][0..8], number, .big);
        return out;
    }

    fn of(value: []const u8) Error!Entry {
        if (value.len != length) return error.StoreFailed;
        var numbers: [4]u64 = undefined;
        for (&numbers, 0..) |*number, i| number.* = std.mem.readInt(u64, value[1 + 8 * i ..][0..8], .big);
        return .{ .kind = std.enums.fromInt(Kind, value[0]) orelse return error.StoreFailed, .id = numbers[0], .content = numbers[1], .size = numbers[2], .modified_ms = @bitCast(numbers[3]) };
    }
};

/// Who has a file open: streams, or one handle alone.
const Lock = union(enum) { shared: u32, exclusive };

/// Whose page or worker has a file open, which another wants. (A page that the back/forward cache keeps is given up for him: Chrome.)
pub const Holder = struct {
    context: *anyopaque,
    /// `FileStore.mutex` is held: it asks, posts and never calls back. Any thread.
    contend: *const fn (context: *anyopaque, open: Id) Contention,
    deinit: *const fn (context: *anyopaque) void,
};

pub const Contention = enum {
    /// Its page is shown.
    stays,
    /// Its page will never be shown again: the file is not its any more.
    breaks,
    /// Another process says it (`FileStore.contentionAnswered`).
    asked,
};

/// Who asks for a step that a file which somebody has open may be in the way of.
pub const Asking = struct {
    /// Of what is opened, which takes it. OWNED.
    holder: ?Holder = null,
    /// Who hears that the way is free, where another process says it. BORROWED.
    waiter: ?*Waiter = null,
    /// The files that are in the way, where the step fails with error.Locked. OWNED, by the files' allocator.
    in_way: std.ArrayListUnmanaged(Id) = .empty,

    pub fn deinit(self: *Asking, allocator: Allocator) void {
        if (self.holder) |holder| holder.deinit(holder.context);
        self.in_way.deinit(allocator);
        self.* = .{};
    }
};

pub const Waiter = struct {
    /// Once, on any thread, and as early as in `makeWay`: whether every file that was in the way is free.
    ready: *const fn (waiter: *Waiter, is_free: bool) void,
    /// Under `FileStore.mutex`.
    left: usize = 0,
    is_free: bool = true,
};

/// A file that is open.
const Open = struct {
    /// Under `FileStore.mutex`: `opens` has one, and each operation that is under way.
    refs: u32 = 1,
    use: Use,
    /// BORROWED: the files' own.
    browser: *platform.BrowserPlatform,
    /// OWNED.
    site: []u8,
    directory: Id,
    /// OWNED.
    name: []u8,
    file: Id,
    /// A handle's is the file's. A stream's is its own until it is closed, and 0 behind that.
    content: Id,
    /// A reference.
    bytes: *Content,
    /// The site's data was cleared: there is nothing any more that it could write to.
    is_gone: bool = false,
    /// A handle's: when it wrote last. Null: never.
    written_ms: ?i64 = null,
    /// Under `FileStore.mutex`: it has its part of the file's lock.
    has_lock: bool = true,
    /// OWNED. Null: nobody gives it up.
    holder: ?Holder = null,

    /// Whose the bytes are that it adds.
    fn share(self: *const Open) FileStore.Share {
        return if (self.use == .stream) .open else .kept;
    }
};

/// What is counted for a site, once it was asked for.
const Site = struct {
    /// The sizes of its files, and its rows.
    kept: u64,
    /// What its streams have written and not closed yet.
    open: u64 = 0,
};

pub const FileStore = struct {
    /// A Browser's files are its Profile's where it shares one (runtime.BrowserScope.ScopeOwner).
    pub const scope_owner = .profile;

    /// What a site may have: as navigator.storage.estimate() says.
    pub const default_quota: u64 = 10 << 30;

    allocator: Allocator,
    queue: std.Io.Mutex = .init,
    mutex: std.Io.Mutex = .init,
    /// The storage sequence of a Browser with a profile directory, where the operations run (`attachProfile`, before any realm). Null: on the
    /// caller's thread.
    sequence: ?*sequence_mod.StorageSequence = null,
    /// The Browser is a page's process's: the files are the browser's process's, and every step is asked for there (away.zig;
    /// `FileChannel.serve`, before any realm).
    away: ?@import("ipc").Only(*@import("away.zig").FileChannel) = null,
    /// The folder of the contents, with the sequence. OWNED.
    folder: ?[]u8 = null,
    /// What the contents in memory have together. BORROWED; null: `own_bound`.
    bound: ?*Bound = null,
    /// Under `mutex`, until it has a limit: it is asked for where nothing else bounds the contents.
    own_bound: Bound = .{ .limit = 0 },

    /// Under `queue`: the numbers that the store has given to this Browser, and nobody has.
    next_number: Id = 0,
    numbers_until: Id = 0,

    /// Under `mutex`, all below. The contents in memory, a reference each.
    contents: std.AutoArrayHashMapUnmanaged(Id, *Content) = .empty,
    opens: std.AutoArrayHashMapUnmanaged(Id, *Open) = .empty,
    last_open: Id = 0,
    locks: std.AutoArrayHashMapUnmanaged(Id, Lock) = .empty,
    /// What the processes that have a file open were asked and have not answered, in that order: each answer is the first's of its file. Who waits
    /// for it; null: nobody any more.
    asked: std.ArrayListUnmanaged(struct { open: Id, waiter: ?*Waiter }) = .empty,
    /// How often the handles of this Browser have written into a content, by its number (`State.change`).
    changes: std.AutoArrayHashMapUnmanaged(Id, u64) = .empty,
    /// By storage key, OWNED.
    sites: std.StringArrayHashMapUnmanaged(Site) = .empty,
    /// What a client or the host has set for a site, by its storage key, OWNED.
    quotas: std.StringArrayHashMapUnmanaged(u64) = .empty,

    pub fn init(allocator: Allocator) FileStore {
        return .{ .allocator = allocator };
    }

    /// With the scope, after every realm and the storage sequence.
    pub fn deinit(self: *FileStore) void {
        while (self.opens.pop()) |open| self.destroyOpen(open.value);
        self.opens.deinit(self.allocator);
        for (self.contents.values()) |content| content.release();
        self.contents.deinit(self.allocator);
        self.locks.deinit(self.allocator);
        invariant.assert(self.asked.items.len == 0, @src());
        self.asked.deinit(self.allocator);
        self.changes.deinit(self.allocator);
        for (self.sites.keys()) |key| self.allocator.free(key);
        self.sites.deinit(self.allocator);
        for (self.quotas.keys()) |key| self.allocator.free(key);
        self.quotas.deinit(self.allocator);
        if (self.folder) |folder| self.allocator.free(folder);
        invariant.assert(self.own_bound.used.load(.monotonic) == 0, @src());
    }

    /// The Browser has the profile directory `profile_dir`: what sites write is there, and its operations run on `sequence`. Before any realm.
    pub fn attachProfile(self: *FileStore, browser: *platform.BrowserPlatform, sequence: *sequence_mod.StorageSequence, profile_dir: []const u8) Allocator.Error!void {
        const folder = try std.fs.path.join(self.allocator, &.{ profile_dir, folder_name });
        errdefer self.allocator.free(folder);
        const job = try self.allocator.create(LostJob);
        job.* = .{ .files = self, .browser = browser };
        self.folder = folder;
        self.sequence = sequence;
        sequence.post(&job.job);
    }

    fn lock(mutex: *std.Io.Mutex) void {
        std.Io.Threaded.mutexLockUncancelable(mutex);
    }

    fn unlock(mutex: *std.Io.Mutex) void {
        std.Io.Threaded.mutexUnlock(mutex);
    }

    // ------------------------------------------------------------------
    // Directories (2.4)
    // ------------------------------------------------------------------

    /// getFileHandle() and getDirectoryHandle() (2.4.2, 2.4.3): the directory `path` of `site` has an entry `name` of this kind, or gets one.
    pub fn getChild(self: *FileStore, browser: *platform.BrowserPlatform, site: []const u8, path: []const []const u8, name: []const u8, kind: Kind, create: bool) Error!void {
        lock(&self.queue);
        defer unlock(&self.queue);
        if (create) try self.haveNumbers(browser);
        var txn = (if (create) try Txn.begin(browser, .write, self.allocator) else try Txn.beginExisting(browser, .read, self.allocator)) orelse
            return error.NotFound;
        defer txn.end();
        // 2. Locating an entry: none, a NotFoundError.
        const directory = try txn.directoryAt(site, path);
        // 4. An entry of that name.
        if (try txn.entry(site, directory, name)) |child| return if (child.kind == kind) {} else error.TypeMismatch;
        // 5.
        if (!create) return error.NotFound;
        // 6-9. A new one, empty.
        const row = try rowKey(self.allocator, site, directory, name);
        defer self.allocator.free(row);
        const value = (Entry{ .kind = kind, .id = self.takeNumber(), .modified_ms = platform.wallMillis() }).bytes();
        try self.know(&txn, site);
        try self.grow(site, row.len + value.len, .kept);
        errdefer self.shrink(site, row.len + value.len, .kept);
        try txn.put(row, &value);
        try txn.commit();
    }

    /// removeEntry() (2.4.4). Nothing of a directory goes where a file in it is open.
    pub fn removeChild(self: *FileStore, browser: *platform.BrowserPlatform, site: []const u8, path: []const []const u8, name: []const u8, recursive: bool, asking: ?*Asking) Error!void {
        lock(&self.queue);
        defer unlock(&self.queue);
        var txn = (try Txn.beginExisting(browser, .write, self.allocator)) orelse return error.NotFound;
        defer txn.end();
        const directory = try txn.directoryAt(site, path);
        const child = (try txn.entry(site, directory, name)) orelse return error.NotFound;
        var gone: Gone = .{};
        defer gone.deinit(self.allocator);
        try self.gatherFree(&txn, site, directory, name, child, &gone, asking);
        // (Behind the locks: a directory that could not go either way says so, as in Chrome, Firefox and Safari.)
        if (!recursive and gone.entries.items.len != 1) return error.NotEmpty;
        for (gone.entries.items) |one| try txn.delete(one.row);
        try txn.commit();
        self.letGoOf(site, &gone);
    }

    /// move(), which is in no standard yet, and in Chrome, Firefox and Safari: what has the path
    /// `path` is the entry `name` of the directory `into` from here on. A file takes the place of a file, and a directory that of an empty one.
    /// Nothing that is open moves, nor anything onto what is open.
    pub fn moveChild(self: *FileStore, browser: *platform.BrowserPlatform, site: []const u8, path: []const []const u8, into: []const []const u8, name: []const u8, asking: ?*Asking) Error!void {
        lock(&self.queue);
        defer unlock(&self.queue);
        // The root has no name, and is in nothing.
        if (path.len == 0) return error.NotEmpty;
        var txn = (try Txn.beginExisting(browser, .write, self.allocator)) orelse return error.NotFound;
        defer txn.end();
        const old_name = path[path.len - 1];
        const from = try txn.directoryAt(site, path[0 .. path.len - 1]);
        const entry = (try txn.entry(site, from, old_name)) orelse return error.NotFound;
        // Into itself, or into what is in it.
        if (entry.kind == .directory and into.len >= path.len) {
            for (path, into[0..path.len]) |mine, its| {
                if (!std.mem.eql(u8, mine, its)) break;
            } else return error.NotEmpty;
        }
        const to = try txn.directoryAt(site, into);
        var moved: Gone = .{};
        defer moved.deinit(self.allocator);
        try self.gatherFree(&txn, site, from, old_name, entry, &moved, asking);
        if (to == from and std.mem.eql(u8, old_name, name)) return;
        var gone: Gone = .{};
        defer gone.deinit(self.allocator);
        if (try txn.entry(site, to, name)) |there| {
            if (there.kind != entry.kind) return error.TypeMismatch;
            try self.gatherFree(&txn, site, to, name, there, &gone, asking);
            if (gone.entries.items.len != 1) return error.NotEmpty;
        }
        try self.know(&txn, site);
        const row = try rowKey(self.allocator, site, to, name);
        defer self.allocator.free(row);
        // What is in a directory names it by its number, and stays as it is.
        try txn.delete(moved.entries.items[0].row);
        try txn.put(row, &entry.bytes());
        try txn.commit();
        self.letGoOf(site, &gone);
        lock(&self.mutex);
        defer unlock(&self.mutex);
        if (self.sites.getPtr(site)) |its| its.kept = its.kept + name.len -| old_name.len;
    }

    /// Adds the entry `name` of `directory` to `all`, and everything that is below it, a directory after the one that it is in. error.Locked where
    /// a file of it is open.
    fn gatherFree(self: *FileStore, txn: *Txn, site: []const u8, directory: Id, name: []const u8, entry: Entry, all: *Gone, asking: ?*Asking) Error!void {
        try all.add(self.allocator, try rowKey(self.allocator, site, directory, name), entry);
        var at: usize = 0;
        while (at < all.entries.items.len) : (at += 1) {
            const one = all.entries.items[at].entry;
            if (one.kind != .directory) continue;
            const prefix = try rowKey(self.allocator, site, one.id, "");
            defer self.allocator.free(prefix);
            var cursor = try txn.cursorUnder(prefix, prefix);
            defer cursor.close();
            while (try cursor.next(self.allocator)) |row| {
                defer self.allocator.free(row.value);
                // (`add` has the key, whatever comes of it.)
                try all.add(self.allocator, row.key, Entry.of(row.value) catch .{ .kind = .file, .id = 0 });
            }
        }
        lock(&self.mutex);
        defer unlock(&self.mutex);
        var is_free = true;
        for (all.entries.items) |one| if (self.locks.contains(one.entry.id)) {
            is_free = false;
            if (asking) |its| try its.in_way.append(self.allocator, one.entry.id);
        };
        if (!is_free) return error.Locked;
    }

    /// Up to `most` of the entries of the directory `path`, by name, those after the name `after`: what is made or removed between two of
    /// these is there or is not, and nothing comes twice. OWNED.
    pub fn children(self: *FileStore, browser: *platform.BrowserPlatform, allocator: Allocator, site: []const u8, path: []const []const u8, after: ?[]const u8, most: usize) Error![]Child {
        lock(&self.queue);
        defer unlock(&self.queue);
        var out: std.ArrayListUnmanaged(Child) = .empty;
        errdefer {
            for (out.items) |child| allocator.free(child.name);
            out.deinit(allocator);
        }
        var txn = (try Txn.beginExisting(browser, .read, self.allocator)) orelse
            return if (path.len == 0) out.toOwnedSlice(allocator) else error.NotFound;
        defer txn.end();
        const directory = try txn.directoryAt(site, path);
        const prefix = try rowKey(self.allocator, site, directory, "");
        defer self.allocator.free(prefix);
        // Right behind `after` in the order of bytes is the same with a zero.
        const from = if (after) |name| try std.mem.concat(self.allocator, u8, &.{ prefix, name, "\x00" }) else try self.allocator.dupe(u8, prefix);
        defer self.allocator.free(from);
        var cursor = try txn.cursorUnder(prefix, from);
        defer cursor.close();
        while (out.items.len < most) {
            const row = (try cursor.next(self.allocator)) orelse break;
            defer {
                self.allocator.free(row.key);
                self.allocator.free(row.value);
            }
            const kind = (try Entry.of(row.value)).kind;
            try out.ensureUnusedCapacity(allocator, 1);
            out.appendAssumeCapacity(.{ .name = try allocator.dupe(u8, row.key[prefix.len..]), .kind = kind });
        }
        return out.toOwnedSlice(allocator);
    }

    // ------------------------------------------------------------------
    // Files (2.3)
    // ------------------------------------------------------------------

    /// getFile() (2.3.1): the file `path` as it is now.
    pub fn stateOf(self: *FileStore, browser: *platform.BrowserPlatform, site: []const u8, path: []const []const u8) Error!State {
        lock(&self.queue);
        defer unlock(&self.queue);
        const entry = try self.fileAt(browser, site, path);
        var state: State = .{ .content = entry.content, .size = entry.size, .modified_ms = entry.modified_ms };
        lock(&self.mutex);
        defer unlock(&self.mutex);
        state.change = self.changes.get(entry.content) orelse 0;
        // The row has what a handle writes once it is closed.
        if (self.handleOn(entry.id)) |open| {
            state.size = open.bytes.length();
            state.modified_ms = open.written_ms orelse state.modified_ms;
        }
        return state;
    }

    /// The handle that has `file` open. `mutex` is held.
    fn handleOn(self: *FileStore, file: Id) ?*Open {
        if ((self.locks.get(file) orelse return null) != .exclusive) return null;
        for (self.opens.values()) |open| if (open.use == .handle and open.file == file) return open;
        return null;
    }

    /// The bytes of a `File` that getFile() made when the file `path` had the content `content`, after `change` writes into it: from `offset` on,
    /// as many as `into` takes and the file has. Any thread; it waits for nobody's operation.
    pub fn read(self: *FileStore, browser: *platform.BrowserPlatform, site: []const u8, path: []const []const u8, content: Id, change: u64, offset: u64, into: []u8) Error!usize {
        // By its name, each time: who asks may be another program than Crane's, and the number alone would do for any site's.
        const entry = try self.fileAt(browser, site, path);
        if (entry.content != content) return error.Changed;
        {
            lock(&self.mutex);
            defer unlock(&self.mutex);
            if ((self.changes.get(content) orelse 0) != change) return error.Changed;
        }
        if (content == 0) return 0;
        const bytes = self.contentOf(content) catch |err| return if (err == error.NotFound) error.Changed else err;
        defer bytes.release();
        return bytes.read(offset, into);
    }

    fn fileAt(self: *FileStore, browser: *platform.BrowserPlatform, site: []const u8, path: []const []const u8) Error!Entry {
        if (path.len == 0) return error.NotFound;
        var txn = (try Txn.beginExisting(browser, .read, self.allocator)) orelse return error.NotFound;
        defer txn.end();
        const entry = (try txn.entry(site, try txn.directoryAt(site, path[0 .. path.len - 1]), path[path.len - 1])) orelse return error.NotFound;
        return if (entry.kind == .file) entry else error.NotFound;
    }

    // ------------------------------------------------------------------
    // Writable streams (2.3.2, 2.5)
    // ------------------------------------------------------------------

    pub const Opened = struct { open: Id, size: u64 };

    /// createWritable() (2.3.2): a shared lock on the file `path`, and a content for the stream, with what the file has where `keep`. The caller
    /// ends it, with `closeStream` or `letGo`.
    pub fn openStream(self: *FileStore, browser: *platform.BrowserPlatform, site: []const u8, path: []const []const u8, keep: bool, asking: ?*Asking) Error!Opened {
        lock(&self.queue);
        defer unlock(&self.queue);
        try self.haveNumbers(browser);
        const entry = entry: {
            if (path.len == 0) return error.NotFound;
            var txn = (try Txn.beginExisting(browser, .read, self.allocator)) orelse return error.NotFound;
            defer txn.end();
            const directory = try txn.directoryAt(site, path[0 .. path.len - 1]);
            const entry = (try txn.entry(site, directory, path[path.len - 1])) orelse return error.NotFound;
            if (entry.kind != .file) return error.NotFound;
            try self.know(&txn, site);
            break :entry .{ .directory = directory, .its = entry };
        };
        const content = self.takeNumber();
        const bytes = try self.makeContent(content);
        errdefer self.removeContent(content);
        defer bytes.release();
        {
            lock(&self.mutex);
            defer unlock(&self.mutex);
            if (self.locks.get(entry.its.id)) |held| if (held == .exclusive) {
                if (asking) |its| try its.in_way.append(self.allocator, entry.its.id);
                return error.Locked;
            };
        }
        const size = if (keep) entry.its.size else 0;
        try self.grow(site, size, .open);
        errdefer self.shrink(site, size, .open);
        if (size != 0) {
            const old = self.contentOf(entry.its.content) catch |err| return if (err == error.NotFound) error.StoreFailed else err;
            defer old.release();
            try bytes.copyFrom(old);
        }
        const open = try self.addOpen(.{ .use = .stream, .browser = browser, .site = &.{}, .directory = entry.directory, .name = &.{}, .file = entry.its.id, .content = content, .bytes = bytes }, site, path[path.len - 1], asking);
        return .{ .open = open, .size = size };
    }

    /// Puts `data` at `offset` into what is open: whole, or nothing of it. Of a stream "write a chunk" 3.2.3, of a handle write() (2.6.2).
    pub fn write(self: *FileStore, id: Id, offset: u64, data: []const u8) Error!void {
        const open = try self.openOf(id);
        defer self.releaseOpen(open);
        const size = open.bytes.length();
        const end = std.math.add(u64, offset, data.len) catch return error.QuotaExceeded;
        const more = if (data.len == 0) 0 else end -| size;
        try self.grow(open.site, more, open.share());
        errdefer self.shrink(open.site, more, open.share());
        try self.noteChange(open);
        try open.bytes.write(offset, data);
    }

    /// What is open has `size` bytes from now on ("write a chunk" 3.2.5, and truncate(), 2.6.3).
    pub fn resize(self: *FileStore, id: Id, size: u64) Error!void {
        const open = try self.openOf(id);
        defer self.releaseOpen(open);
        const old = open.bytes.length();
        try self.grow(open.site, size -| old, open.share());
        errdefer self.shrink(open.site, size -| old, open.share());
        try self.noteChange(open);
        try open.bytes.resize(size);
        self.shrink(open.site, old -| size, open.share());
    }

    /// A handle is about to write: a File of before has changed.
    fn noteChange(self: *FileStore, open: *Open) Error!void {
        if (open.use != .handle) return;
        lock(&self.mutex);
        defer unlock(&self.mutex);
        const count = try self.changes.getOrPutValue(self.allocator, open.content, 0);
        count.value_ptr.* += 1;
        open.written_ms = platform.wallMillis();
    }

    /// The stream's closeAlgorithm (2.5): the file has the stream's content from now on, and the lock is released - that too where it fails.
    pub fn closeStream(self: *FileStore, browser: *platform.BrowserPlatform, id: Id) Error!void {
        lock(&self.queue);
        defer unlock(&self.queue);
        const open = self.takeOpen(id) orelse return error.NotFound;
        defer self.releaseOpen(open);
        if (open.is_gone) return error.NotFound;
        const size = open.bytes.length();
        // On the disk before any row names it.
        try open.bytes.sync();
        var txn = (try Txn.beginExisting(browser, .write, self.allocator)) orelse return error.NotFound;
        defer txn.end();
        const old = (try txn.entry(open.site, open.directory, open.name)) orelse return error.NotFound;
        if (old.id != open.file) return error.NotFound;
        const row = try rowKey(self.allocator, open.site, open.directory, open.name);
        defer self.allocator.free(row);
        var new = old;
        new.content = open.content;
        new.size = size;
        new.modified_ms = platform.wallMillis();
        try txn.put(row, &new.bytes());
        try txn.commit();
        // It is the file's, and no longer the stream's (`releaseOpen`).
        open.content = 0;
        {
            lock(&self.mutex);
            defer unlock(&self.mutex);
            if (self.sites.getPtr(open.site)) |site| site.kept = site.kept + size -| old.size;
        }
        if (old.content != 0) self.removeContent(old.content);
    }

    // ------------------------------------------------------------------
    // Synchronous handles (2.3.3, 2.6)
    // ------------------------------------------------------------------

    /// createSyncAccessHandle() (2.3.3): an exclusive lock on the file `path`, whose own content the handle reads and writes. The caller ends it,
    /// with `letGo`.
    pub fn openHandle(self: *FileStore, browser: *platform.BrowserPlatform, site: []const u8, path: []const []const u8, asking: ?*Asking) Error!Opened {
        lock(&self.queue);
        defer unlock(&self.queue);
        if (path.len == 0) return error.NotFound;
        const name = path[path.len - 1];
        try self.haveNumbers(browser);
        var txn = (try Txn.beginExisting(browser, .write, self.allocator)) orelse return error.NotFound;
        defer txn.end();
        const directory = try txn.directoryAt(site, path[0 .. path.len - 1]);
        var entry = (try txn.entry(site, directory, name)) orelse return error.NotFound;
        if (entry.kind != .file) return error.NotFound;
        {
            lock(&self.mutex);
            defer unlock(&self.mutex);
            if (self.locks.contains(entry.id)) {
                if (asking) |its| try its.in_way.append(self.allocator, entry.id);
                return error.Locked;
            }
        }
        try self.know(&txn, site);
        const is_new = entry.content == 0;
        if (is_new) entry.content = self.takeNumber();
        const bytes = if (is_new) try self.makeContent(entry.content) else self.contentOf(entry.content) catch |err| return if (err == error.NotFound) error.StoreFailed else err;
        defer bytes.release();
        errdefer if (is_new) self.removeContent(entry.content);
        // The file has it from here on, whatever becomes of the handle.
        if (is_new) {
            const row = try rowKey(self.allocator, site, directory, name);
            defer self.allocator.free(row);
            try txn.put(row, &entry.bytes());
            try txn.commit();
        }
        const open = try self.addOpen(.{ .use = .handle, .browser = browser, .site = &.{}, .directory = directory, .name = &.{}, .file = entry.id, .content = entry.content, .bytes = bytes }, site, name, asking);
        return .{ .open = open, .size = bytes.length() };
    }

    /// read() (2.6.1): fills `into` from `offset` on. How many bytes there were.
    pub fn readHandle(self: *FileStore, id: Id, offset: u64, into: []u8) Error!usize {
        const open = try self.openOf(id);
        defer self.releaseOpen(open);
        return open.bytes.read(offset, into);
    }

    /// getSize() (2.6.4).
    pub fn sizeOfHandle(self: *FileStore, id: Id) Error!u64 {
        const open = try self.openOf(id);
        defer self.releaseOpen(open);
        return open.bytes.length();
    }

    /// flush() (2.6.5): what was written is on the disk. (The row's size is put right at the next start, if it has to be: `removeLost`.)
    pub fn flushHandle(self: *FileStore, id: Id) Error!void {
        const open = try self.openOf(id);
        defer self.releaseOpen(open);
        return open.bytes.sync();
    }

    /// Nobody has the open file `id` any more: a stream's abortAlgorithm, a handle's close(), or what had it is gone. A stream's text is nobody's,
    /// what a handle wrote is the file's. Its lock is free for every step that is asked for behind this. One that was asked for before it, and
    /// waits for the word of the process that had it (`makeWay`), waits on: whether that page was given up for him its answer says, which may come
    /// behind this. Any thread.
    pub fn letGo(self: *FileStore, id: Id) void {
        // Whoever looks finds it open with its lock, or neither: one that finds the lock alone has nobody to ask for it (`makeWay`).
        if (self.takeUnwritten(id)) |open| return self.releaseOpen(open);
        if (self.sequence) |sequence| if (!sequence.onSequence()) if (self.allocator.create(CloseJob)) |job| {
            job.* = .{ .files = self, .id = id };
            return sequence.post(&job.job);
        } else |_| {};
        self.endWritten(id);
    }

    const CloseJob = struct {
        job: sequence_mod.Job = .{ .run = run, .drop = drop },
        files: *FileStore,
        id: Id,

        fn run(job: *sequence_mod.Job) void {
            const self: *CloseJob = @fieldParentPtr("job", job);
            self.files.endWritten(self.id);
            self.files.allocator.destroy(self);
        }

        fn drop(job: *sequence_mod.Job) void {
            const self: *CloseJob = @fieldParentPtr("job", job);
            if (self.files.takeOpen(self.id)) |open| self.files.releaseOpen(open);
            self.files.allocator.destroy(self);
        }
    };

    /// The file's row learns what the handle `id` has written, and then the handle and its lock go, all in one step of the queue.
    fn endWritten(self: *FileStore, id: Id) void {
        lock(&self.queue);
        defer unlock(&self.queue);
        const open = self.takeOpen(id) orelse return;
        defer self.releaseOpen(open);
        if (open.is_gone) return;
        self.updateRow(open, open.written_ms.?) catch |err| log.warn("the size of a site's file was not written down ({s})", .{@errorName(err)});
    }

    fn updateRow(self: *FileStore, open: *Open, written: i64) Error!void {
        var txn = (try Txn.beginExisting(open.browser, .write, self.allocator)) orelse return;
        defer txn.end();
        var entry = (try txn.entry(open.site, open.directory, open.name)) orelse return;
        if (entry.id != open.file) return;
        entry.size = open.bytes.length();
        entry.modified_ms = written;
        const row = try rowKey(self.allocator, open.site, open.directory, open.name);
        defer self.allocator.free(row);
        try txn.put(row, &entry.bytes());
        try txn.commit();
    }

    // ------------------------------------------------------------------
    // Files that are open, and wanted by another
    // ------------------------------------------------------------------

    pub const Way = enum {
        /// Nobody has them any more.
        free,
        /// Somebody shows the page that has one.
        closed,
        /// The waiter hears it.
        asked,
    };

    /// The files `in_way` are open, and wanted. A page that the back/forward cache keeps with one of them is given up, and what it has open ends:
    /// it would stand in the way of a page that is shown, for as long as it is kept. Chrome does so for these files, and for Web Locks and
    /// IndexedDB as here. In `.asked` `waiter` may have been ready before this returns.
    pub fn makeWay(self: *FileStore, in_way: []const Id, waiter: ?*Waiter) Way {
        var ends: std.ArrayListUnmanaged(Id) = .empty;
        defer ends.deinit(self.allocator);
        const way = self.contend(in_way, waiter, &ends) catch .closed;
        for (ends.items) |id| self.letGo(id);
        return way;
    }

    fn contend(self: *FileStore, in_way: []const Id, waiter: ?*Waiter, ends: *std.ArrayListUnmanaged(Id)) Allocator.Error!Way {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        for (self.opens.values()) |open| if (open.holder == null and std.mem.findScalar(Id, in_way, open.file) != null) return .closed;
        try ends.ensureUnusedCapacity(self.allocator, self.opens.count());
        try self.asked.ensureUnusedCapacity(self.allocator, self.opens.count());
        var way: Way = .free;
        const others = self.asked.items.len;
        for (self.opens.keys(), self.opens.values()) |id, open| {
            if (std.mem.findScalar(Id, in_way, open.file) == null) continue;
            switch (open.holder.?.contend(open.holder.?.context, id)) {
                .stays => way = .closed,
                .breaks => ends.appendAssumeCapacity(id),
                .asked => {
                    self.asked.appendAssumeCapacity(.{ .open = id, .waiter = waiter });
                    if (waiter == null) way = .closed;
                },
            }
        }
        const asked = self.asked.items[others..];
        // (What it answers holds all the same.)
        if (way == .closed) for (asked) |*one| {
            one.waiter = null;
        };
        if (way == .closed or asked.len == 0) return way;
        waiter.?.left = asked.len;
        return .asked;
    }

    /// The process that has `id` open answers what it was asked first (`Contention.asked`): whether it gives it up. Any thread.
    pub fn contentionAnswered(self: *FileStore, id: Id, breaks: bool) void {
        if (breaks) return self.holderGone(id);
        if (self.takeAnswered(id, false)) |answered| answered.tell();
    }

    /// Whoever had `id` open has gone with all that he was asked, or is given up. Any thread.
    pub fn holderGone(self: *FileStore, id: Id) void {
        self.letGo(id);
        self.settle(id);
    }

    /// `id` is open no more, so nobody asks for it again: all who wait for it hear that it is free.
    fn settle(self: *FileStore, id: Id) void {
        while (self.takeAnswered(id, true)) |answered| answered.tell();
    }

    const Answered = struct {
        /// Who has heard of all that he waited for.
        waiter: ?*Waiter,

        fn tell(self: Answered) void {
            if (self.waiter) |waiter| waiter.ready(waiter, waiter.is_free);
        }
    };

    /// The first question about `id` is answered. Null: there is none.
    fn takeAnswered(self: *FileStore, id: Id, is_free: bool) ?Answered {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        for (self.asked.items, 0..) |one, at| if (one.open == id) {
            _ = self.asked.orderedRemove(at);
            const waiter = one.waiter orelse return .{ .waiter = null };
            waiter.left -= 1;
            if (!is_free) waiter.is_free = false;
            return .{ .waiter = if (waiter.left == 0) waiter else null };
        };
        return null;
    }

    /// The reference that `opens` has. Its lock goes when the caller lets that go.
    fn takeOpen(self: *FileStore, id: Id) ?*Open {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        return (self.opens.fetchSwapRemove(id) orelse return null).value;
    }

    /// `takeOpen` of what no handle has written into, with its lock. Null: it is another, or none.
    fn takeUnwritten(self: *FileStore, id: Id) ?*Open {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        const open = self.opens.get(id) orelse return null;
        if (open.written_ms != null) return null;
        _ = self.opens.swapRemove(id);
        // (An operation that is under way keeps it until it is done.)
        if (open.refs == 1) self.releaseLock(open);
        return open;
    }

    /// "Release the lock" (2.1). `mutex` is held.
    fn releaseLock(self: *FileStore, open: *Open) void {
        if (!open.has_lock) return;
        open.has_lock = false;
        if (self.locks.getPtr(open.file)) |held| switch (held.*) {
            .shared => |*count| {
                count.* -= 1;
                if (count.* == 0) _ = self.locks.swapRemove(open.file);
            },
            .exclusive => _ = self.locks.swapRemove(open.file),
        };
    }

    /// `of` is open from here on, with a copy of `site` and `name` and a reference to its content, and has its lock. Its number. `queue` is held, and
    /// nobody has a lock that is in the way.
    fn addOpen(self: *FileStore, of: Open, site: []const u8, name: []const u8, asking: ?*Asking) Error!Id {
        const allocator = self.allocator;
        const open = try allocator.create(Open);
        errdefer allocator.destroy(open);
        open.* = of;
        open.site = try allocator.dupe(u8, site);
        errdefer allocator.free(open.site);
        open.name = try allocator.dupe(u8, name);
        errdefer allocator.free(open.name);
        lock(&self.mutex);
        defer unlock(&self.mutex);
        try self.opens.ensureUnusedCapacity(allocator, 1);
        // "Take a lock" (2.1).
        const held = try self.locks.getOrPut(allocator, open.file);
        switch (open.use) {
            .stream => if (held.found_existing) {
                held.value_ptr.shared += 1;
            } else {
                held.value_ptr.* = .{ .shared = 1 };
            },
            .handle => held.value_ptr.* = .exclusive,
        }
        _ = open.bytes.retain();
        if (asking) |its| std.mem.swap(?Holder, &open.holder, &its.holder);
        self.last_open += 1;
        self.opens.putAssumeCapacity(self.last_open, open);
        return self.last_open;
    }

    /// The last of its references ends it: what it wrote goes, unless a file has it by now, and its lock.
    fn releaseOpen(self: *FileStore, open: *Open) void {
        {
            lock(&self.mutex);
            defer unlock(&self.mutex);
            open.refs -= 1;
            if (open.refs != 0) return;
        }
        const size = open.bytes.length();
        const allocator = self.allocator;
        if (open.use == .stream and open.content != 0) self.removeContent(open.content);
        {
            lock(&self.mutex);
            defer unlock(&self.mutex);
            self.releaseLock(open);
            if (open.use == .stream and !open.is_gone) if (self.sites.getPtr(open.site)) |site| {
                site.open -|= size;
            };
        }
        if (open.holder) |holder| holder.deinit(holder.context);
        open.bytes.release();
        allocator.free(open.site);
        allocator.free(open.name);
        allocator.destroy(open);
    }

    /// At the end of everything.
    fn destroyOpen(self: *FileStore, open: *Open) void {
        if (self.folder != null and open.use == .stream and open.content != 0) self.removeContent(open.content);
        if (open.holder) |holder| holder.deinit(holder.context);
        open.bytes.release();
        self.allocator.free(open.site);
        self.allocator.free(open.name);
        self.allocator.destroy(open);
    }

    /// The open file `id`, a reference.
    fn openOf(self: *FileStore, id: Id) Error!*Open {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        const open = self.opens.get(id) orelse return error.NotFound;
        if (open.is_gone) return error.NotFound;
        open.refs += 1;
        return open;
    }

    // ------------------------------------------------------------------
    // What a site has, and may have
    // ------------------------------------------------------------------

    /// How many bytes of files `site` has (Storage 6 "storage usage"): what is in them, in the streams that write them, and the names.
    pub fn usage(self: *FileStore, browser: *platform.BrowserPlatform, site: []const u8) Error!u64 {
        {
            lock(&self.mutex);
            defer unlock(&self.mutex);
            if (self.sites.get(site)) |its| return its.kept + its.open;
        }
        var txn = (try Txn.beginExisting(browser, .read, self.allocator)) orelse return 0;
        defer txn.end();
        return txn.keptBy(site);
    }

    /// What `site` may have of files and everything else: what was set for it, or `default_quota`; where its files are in memory, never more
    /// than all such files may take.
    pub fn quotaOf(self: *FileStore, site: []const u8) u64 {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        return self.quotaUnderLock(site);
    }

    pub fn hasQuotaOfItsOwn(self: *FileStore, site: []const u8) bool {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        return self.quotas.contains(site);
    }

    fn quotaUnderLock(self: *FileStore, site: []const u8) u64 {
        const its = self.quotas.get(site) orelse default_quota;
        return if (self.folder == null) @min(its, self.boundUnderLock().limit) else its;
    }

    /// Storage.overrideQuotaForOrigin: `site` may have `quota` bytes, or again what every site may.
    pub fn setQuota(self: *FileStore, site: []const u8, quota: ?u64) Allocator.Error!void {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        const new = quota orelse {
            if (self.quotas.fetchSwapRemove(site)) |was| self.allocator.free(was.key);
            return;
        };
        const slot = try self.quotas.getOrPut(self.allocator, site);
        if (!slot.found_existing) slot.key_ptr.* = self.allocator.dupe(u8, site) catch |err| {
            self.quotas.swapRemoveAt(slot.index);
            return err;
        };
        slot.value_ptr.* = new;
    }

    /// `mutex` is held.
    fn boundUnderLock(self: *FileStore) *Bound {
        if (self.bound) |bound| return bound;
        if (self.own_bound.limit == 0) self.own_bound.limit = Bound.init(null).limit;
        return &self.own_bound;
    }

    const Share = enum { kept, open };

    /// What `site` has is counted from here on. `queue` is held.
    fn know(self: *FileStore, txn: *Txn, site: []const u8) Error!void {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        if (self.sites.contains(site)) return;
        const kept = try txn.keptBy(site);
        const key = try self.allocator.dupe(u8, site);
        errdefer self.allocator.free(key);
        try self.sites.put(self.allocator, key, .{ .kept = kept });
    }

    /// `site` gets `more` bytes, if it may have them.
    fn grow(self: *FileStore, site: []const u8, more: u64, share: Share) Error!void {
        if (more == 0) return;
        lock(&self.mutex);
        defer unlock(&self.mutex);
        const its = self.sites.getPtr(site) orelse return error.NotFound;
        if (its.kept +| its.open +| more > self.quotaUnderLock(site)) return error.QuotaExceeded;
        switch (share) {
            .kept => its.kept += more,
            .open => its.open += more,
        }
    }

    fn shrink(self: *FileStore, site: []const u8, less: u64, share: Share) void {
        if (less == 0) return;
        lock(&self.mutex);
        defer unlock(&self.mutex);
        const its = self.sites.getPtr(site) orelse return;
        switch (share) {
            .kept => its.kept -|= less,
            .open => its.open -|= less,
        }
    }

    /// Everything that `site` has goes, by force: who has a file of it open finds nothing behind it (`error.NotFound`). Clear-Site-Data,
    /// Storage.clearDataForOrigin. On the storage sequence, ahead of what a page asks for next; else here. Any thread.
    pub fn clear(self: *FileStore, browser: *platform.BrowserPlatform, site: []const u8) void {
        const sequence = self.sequence orelse return self.clearNow(browser, site);
        const job = self.allocator.create(ClearJob) catch return self.clearNow(browser, site);
        const key = self.allocator.dupe(u8, site) catch {
            self.allocator.destroy(job);
            return self.clearNow(browser, site);
        };
        job.* = .{ .files = self, .browser = browser, .site = key };
        sequence.post(&job.job);
    }

    const ClearJob = struct {
        job: sequence_mod.Job = .{ .run = run, .drop = drop },
        files: *FileStore,
        browser: *platform.BrowserPlatform,
        /// OWNED.
        site: []u8,

        fn run(job: *sequence_mod.Job) void {
            const self: *ClearJob = @fieldParentPtr("job", job);
            self.files.clearNow(self.browser, self.site);
            drop(job);
        }

        fn drop(job: *sequence_mod.Job) void {
            const self: *ClearJob = @fieldParentPtr("job", job);
            const allocator = self.files.allocator;
            allocator.free(self.site);
            allocator.destroy(self);
        }
    };

    fn clearNow(self: *FileStore, browser: *platform.BrowserPlatform, site: []const u8) void {
        self.removeAll(browser, site) catch |err| log.err("a site's files could not be cleared ({s})", .{@errorName(err)});
    }

    fn removeAll(self: *FileStore, browser: *platform.BrowserPlatform, site: []const u8) Error!void {
        lock(&self.queue);
        defer unlock(&self.queue);
        {
            lock(&self.mutex);
            defer unlock(&self.mutex);
            for (self.opens.values()) |open| if (std.mem.eql(u8, open.site, site)) {
                open.is_gone = true;
            };
            if (self.sites.getPtr(site)) |its| its.open = 0;
        }
        var txn = (try Txn.beginExisting(browser, .write, self.allocator)) orelse return;
        defer txn.end();
        const prefix = try sitePrefix(self.allocator, site);
        defer self.allocator.free(prefix);
        var gone: Gone = .{};
        defer gone.deinit(self.allocator);
        {
            var cursor = try txn.cursorUnder(prefix, prefix);
            defer cursor.close();
            while (try cursor.next(self.allocator)) |row| {
                defer self.allocator.free(row.value);
                try gone.add(self.allocator, row.key, Entry.of(row.value) catch .{ .kind = .file, .id = 0 });
            }
        }
        for (gone.entries.items) |one| try txn.delete(one.row);
        try txn.commit();
        self.letGoOf(site, &gone);
        // (A handle may have written more than its file's row has.)
        lock(&self.mutex);
        defer unlock(&self.mutex);
        if (self.sites.getPtr(site)) |its| its.kept = 0;
    }

    /// The entries of `gone` have no rows any more.
    fn letGoOf(self: *FileStore, site: []const u8, gone: *const Gone) void {
        var bytes: u64 = 0;
        for (gone.entries.items) |one| {
            bytes += one.row.len + Entry.length + one.entry.size;
            if (one.entry.content != 0) self.removeContent(one.entry.content);
        }
        self.shrink(site, bytes, .kept);
    }

    // ------------------------------------------------------------------
    // Contents and numbers
    // ------------------------------------------------------------------

    fn pathOf(self: *FileStore, content: Id) Allocator.Error![]u8 {
        return std.fmt.allocPrint(self.allocator, "{s}{c}{d}", .{ self.folder.?, std.fs.path.sep, content });
    }

    /// The new and empty content `id`. A reference.
    fn makeContent(self: *FileStore, id: Id) Error!*Content {
        if (self.folder) |folder| {
            const path = try self.pathOf(id);
            defer self.allocator.free(path);
            return Content.onDisk(self.allocator, path, .new) catch |err| {
                if (err != error.NotFound) return withoutNotFound(err);
                // The first of this profile.
                platform.makeDirectoryPath(.from(folder)) catch return error.StoreFailed;
                return Content.onDisk(self.allocator, path, .new) catch |again| return withoutNotFound(again);
            };
        }
        lock(&self.mutex);
        defer unlock(&self.mutex);
        const content = try Content.inMemory(self.allocator, self.boundUnderLock());
        errdefer content.release();
        try self.contents.put(self.allocator, id, content);
        return content.retain();
    }

    /// The content `id`. A reference.
    fn contentOf(self: *FileStore, id: Id) Error!*Content {
        if (self.folder != null) {
            const path = try self.pathOf(id);
            defer self.allocator.free(path);
            return Content.onDisk(self.allocator, path, .existing);
        }
        lock(&self.mutex);
        defer unlock(&self.mutex);
        return (self.contents.get(id) orelse return error.NotFound).retain();
    }

    /// No row names it, and no stream: who still reads it may finish.
    fn removeContent(self: *FileStore, id: Id) void {
        {
            lock(&self.mutex);
            defer unlock(&self.mutex);
            _ = self.changes.swapRemove(id);
        }
        if (self.folder != null) {
            // (Else it goes at the next start, `removeLost`.)
            const path = self.pathOf(id) catch return;
            defer self.allocator.free(path);
            return platform.deleteFile(.from(path)) catch {};
        }
        const content = content: {
            lock(&self.mutex);
            defer unlock(&self.mutex);
            break :content (self.contents.fetchSwapRemove(id) orelse return).value;
        };
        content.release();
    }

    /// How many numbers this Browser takes from the store at once: a stream takes one, and is no reason for a commit.
    const numbers_at_once = 1024;

    /// There is a number to take, outside of a transaction. `queue` is held.
    fn haveNumbers(self: *FileStore, browser: *platform.BrowserPlatform) Error!void {
        if (self.next_number != self.numbers_until) return;
        var txn = try Txn.begin(browser, .write, self.allocator);
        defer txn.end();
        const first: Id = first: {
            const value = (try txn.get(&numbers_key)) orelse break :first 1;
            defer self.allocator.free(value);
            if (value.len != 8) return error.StoreFailed;
            break :first std.mem.readInt(u64, value[0..8], .big);
        };
        var value: [8]u8 = undefined;
        std.mem.writeInt(u64, &value, first + numbers_at_once, .big);
        try txn.put(&numbers_key, &value);
        try txn.commit();
        self.next_number = first;
        self.numbers_until = first + numbers_at_once;
    }

    fn takeNumber(self: *FileStore) Id {
        invariant.assert(self.next_number != self.numbers_until, @src());
        defer self.next_number += 1;
        return self.next_number;
    }

    /// The profile's contents that no row names go: of streams that an earlier Browser ended with, and of files whose removal it did not come to.
    /// And a file that it ended with while a handle had written into it has the size that it has. The storage sequence's first job here, before
    /// any page has a file.
    fn removeLost(self: *FileStore, browser: *platform.BrowserPlatform) Error!void {
        const entries = platform.listDirectory(self.allocator, .from(self.folder.?)) catch |err| return switch (err) {
            error.NotFound => {},
            error.OutOfMemory => error.OutOfMemory,
            else => error.StoreFailed,
        };
        defer {
            for (entries) |entry| self.allocator.free(entry.name.slice());
            self.allocator.free(entries);
        }
        var named: std.AutoHashMapUnmanaged(Id, void) = .empty;
        defer named.deinit(self.allocator);
        var wrong: Gone = .{};
        defer wrong.deinit(self.allocator);
        if (try Txn.beginExisting(browser, .read, self.allocator)) |begun| {
            var txn = begun;
            defer txn.end();
            var cursor = try txn.cursorUnder(&.{entry_tag}, &.{entry_tag});
            defer cursor.close();
            while (try cursor.next(self.allocator)) |row| {
                defer self.allocator.free(row.value);
                errdefer self.allocator.free(row.key);
                var entry = try Entry.of(row.value);
                try named.put(self.allocator, entry.content, {});
                const size = if (entry.content == 0) 0 else size: {
                    const path = try self.pathOf(entry.content);
                    defer self.allocator.free(path);
                    break :size (platform.fileInfo(.from(path)) catch break :size entry.size).size;
                };
                if (size == entry.size) {
                    self.allocator.free(row.key);
                    continue;
                }
                entry.size = size;
                try wrong.entries.ensureUnusedCapacity(self.allocator, 1);
                wrong.entries.appendAssumeCapacity(.{ .row = row.key, .entry = entry });
            }
        }
        if (wrong.entries.items.len != 0) {
            var txn = try Txn.begin(browser, .write, self.allocator);
            defer txn.end();
            for (wrong.entries.items) |one| try txn.put(one.row, &one.entry.bytes());
            try txn.commit();
        }
        for (entries) |entry| {
            const number = std.fmt.parseUnsigned(Id, entry.name.slice(), 10) catch continue;
            if (!named.contains(number)) self.removeContent(number);
        }
    }

    const LostJob = struct {
        job: sequence_mod.Job = .{ .run = run, .drop = drop },
        files: *FileStore,
        browser: *platform.BrowserPlatform,

        fn run(job: *sequence_mod.Job) void {
            const self: *LostJob = @fieldParentPtr("job", job);
            self.files.removeLost(self.browser) catch |err| log.warn("what earlier Browsers left of files was not removed ({s})", .{@errorName(err)});
            drop(job);
        }

        fn drop(job: *sequence_mod.Job) void {
            const self: *LostJob = @fieldParentPtr("job", job);
            self.files.allocator.destroy(self);
        }
    };
};

fn withoutNotFound(err: content_mod.OpenError) Error {
    return if (err == error.NotFound) error.StoreFailed else err;
}

/// Entries that go, each with its key. Both OWNED.
const Gone = struct {
    const One = struct { row: []u8, entry: Entry };
    entries: std.ArrayListUnmanaged(One) = .empty,

    /// Takes `row`, also where it fails.
    fn add(self: *Gone, allocator: Allocator, row: []u8, entry: Entry) Allocator.Error!void {
        self.entries.append(allocator, .{ .row = row, .entry = entry }) catch |err| {
            allocator.free(row);
            return err;
        };
    }

    fn deinit(self: *Gone, allocator: Allocator) void {
        for (self.entries.items) |one| allocator.free(one.row);
        self.entries.deinit(allocator);
    }
};

// ----------------------------------------------------------------------
// The store, one transaction at a time
// ----------------------------------------------------------------------

const numbers_key = [1]u8{0x00};
const entry_tag = 0x01;

/// What every key of an entry of `site` starts with. OWNED.
fn sitePrefix(allocator: Allocator, site: []const u8) Allocator.Error![]u8 {
    return std.mem.concat(allocator, u8, &.{ &.{entry_tag}, site, "\x00" });
}

/// The key of the entry `name` of the directory `directory` of `site`. OWNED.
fn rowKey(allocator: Allocator, site: []const u8, directory: Id, name: []const u8) Allocator.Error![]u8 {
    var number: [8]u8 = undefined;
    std.mem.writeInt(u64, &number, directory, .big);
    return std.mem.concat(allocator, u8, &.{ &.{entry_tag}, site, "\x00", &number, name });
}

const Row = struct { key: []u8, value: []u8 };

const Txn = struct {
    store: *platform.Store,
    txn: *platform.StoreTransaction,
    allocator: Allocator,
    is_over: bool = false,

    fn begin(browser: *platform.BrowserPlatform, mode: platform.TransactionMode, allocator: Allocator) Error!Txn {
        const store = platform.openStore(browser, .from(store_name), .{}) catch |err| return storeError(err);
        errdefer platform.closeStore(store);
        return .{ .store = store, .txn = platform.beginTransaction(store, mode) catch |err| return storeError(err), .allocator = allocator };
    }

    /// Null, and no store is made, where no site of this Browser has had a file.
    fn beginExisting(browser: *platform.BrowserPlatform, mode: platform.TransactionMode, allocator: Allocator) Error!?Txn {
        const store = platform.openStore(browser, .from(store_name), .{ .create = false }) catch |err| return if (err == error.NotFound) null else storeError(err);
        errdefer platform.closeStore(store);
        return .{ .store = store, .txn = platform.beginTransaction(store, mode) catch |err| return storeError(err), .allocator = allocator };
    }

    /// What was not committed is as if it had never been.
    fn end(self: *Txn) void {
        if (!self.is_over) platform.abortTransaction(self.txn);
        platform.closeStore(self.store);
    }

    /// `end` comes after it all the same.
    fn commit(self: *Txn) Error!void {
        self.is_over = true;
        platform.commitTransaction(self.txn) catch |err| return storeError(err);
    }

    /// OWNED.
    fn get(self: *Txn, key: []const u8) Error!?[]u8 {
        return platform.storeGet(self.txn, self.allocator, .from(key)) catch |err| return storeError(err);
    }

    fn put(self: *Txn, key: []const u8, value: []const u8) Error!void {
        platform.storePut(self.txn, .from(key), .from(value)) catch |err| return storeError(err);
    }

    fn delete(self: *Txn, key: []const u8) Error!void {
        platform.storeDelete(self.txn, .from(key)) catch |err| return storeError(err);
    }

    fn entry(self: *Txn, site: []const u8, directory: Id, name: []const u8) Error!?Entry {
        const key = try rowKey(self.allocator, site, directory, name);
        defer self.allocator.free(key);
        const value = (try self.get(key)) orelse return null;
        defer self.allocator.free(value);
        return try Entry.of(value);
    }

    /// "Locate an entry" of the kind "directory" (2.1): the number of the directory `path`. Every site has a root, which needs no row.
    fn directoryAt(self: *Txn, site: []const u8, path: []const []const u8) Error!Id {
        var at: Id = 0;
        for (path) |name| {
            const its = (try self.entry(site, at, name)) orelse return error.NotFound;
            if (its.kind != .directory) return error.NotFound;
            at = its.id;
        }
        return at;
    }

    /// The bytes that the files of `site` have, and their names.
    fn keptBy(self: *Txn, site: []const u8) Error!u64 {
        const prefix = try sitePrefix(self.allocator, site);
        defer self.allocator.free(prefix);
        var cursor = try self.cursorUnder(prefix, prefix);
        defer cursor.close();
        var bytes: u64 = 0;
        while (try cursor.next(self.allocator)) |row| {
            defer {
                self.allocator.free(row.key);
                self.allocator.free(row.value);
            }
            bytes += row.key.len + row.value.len + (try Entry.of(row.value)).size;
        }
        return bytes;
    }

    /// Over the keys that start with `prefix`, from `from` on. (No prefix is all 0xff: its first byte is a tag.)
    fn cursorUnder(self: *Txn, prefix: []const u8, from: []const u8) Error!Cursor {
        const past = try self.allocator.dupe(u8, prefix);
        defer self.allocator.free(past);
        var last = past.len - 1;
        while (past[last] == 0xff) last -= 1;
        past[last] += 1;
        return .{ .cursor = platform.openCursor(self.txn, .{
            .lower = .from(from),
            .upper = .from(past[0 .. last + 1]),
            .has_lower = true,
            .has_upper = true,
            .upper_open = true,
        }, .forward) catch |err| return storeError(err) };
    }
};

const Cursor = struct {
    cursor: *platform.StoreCursor,

    /// OWNED, the key and the value.
    fn next(self: *Cursor, allocator: Allocator) Error!?Row {
        const row = (platform.cursorNext(self.cursor, allocator) catch |err| return storeError(err)) orelse return null;
        return .{ .key = @constCast(row.key.slice()), .value = @constCast(row.value.slice()) };
    }

    fn close(self: *Cursor) void {
        platform.closeCursor(self.cursor);
    }
};

fn storeError(err: platform.StoreError) Error {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.QuotaExceeded => error.QuotaExceeded,
        else => error.StoreFailed,
    };
}
