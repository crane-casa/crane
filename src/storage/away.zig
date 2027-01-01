//! The localStorage of a page's process (GitHub #691, docs/research/a-process-for-each-page.md):
//! the areas are in the browser's, with its profile directory, and two pages of one site in
//! two processes have one area.
//!
//! A page reads its own copy, as each of a Profile's Browsers does in one process
//! (cached_area.zig), and what that copy did with the shared area under its lock crosses here:
//!
//!   page                                  browser
//!   load, and the page waits              the whole area
//!   write: what a task has written,       applies it in order, tells every other
//!     in order, once it ends                process that hears the area, and then
//!                                         written: this one
//!   hear: a window would hear the area
//!                                         changed: what another page wrote
//!                                         reload: what was written was not all taken
//!
//! What comes from both sides at once: the browser's order is the area's. A page that hears of a
//! change to a name that it has written itself, and not heard back of (`written`), leaves its
//! copy as it is, for its own write is the later one; its windows hear the event all the same.
//!
//! Chrome: CachedStorageArea in the renderer, StorageAreaImpl in the storage service, which
//! sends every write at once, and the renderer leaves changes to the keys that it has written
//! aside until its own come back (third_party/blink/renderer/modules/storage/
//! cached_storage_area.cc KeyChanged, `pending_mutations_by_key_`). Firefox: LSSnapshot, whose
//! writes go to the parent process together when the task ends (dom/localstorage/
//! LSSnapshot.cpp). WebKit: StorageAreaMap, with a count of the changes that are out
//! (Source/WebKit/WebProcess/WebStorage/StorageAreaMap.cpp, `m_pendingValueChanges`).

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const ipc = @import("ipc");
const standard = @import("standard.zig");
const cached_area = @import("cached_area.zig");
const UserAgentStorage = standard.UserAgentStorage;
const StorageKey = standard.StorageKey;

const log = std.log.scoped(.storage);

/// What a test does between two steps of the browser's end (`LocalStorageRelay.probe`), on the thread that reads the page's channel.
pub const Probe = if (builtin.is_test) struct {
    context: *anyopaque,
    /// A page's writes are applied, and the area is let go.
    applied: *const fn (context: *anyopaque) void,
} else noreturn;

fn lock(mutex: *std.Io.Mutex) void {
    std.Io.Threaded.mutexLockUncancelable(mutex);
}

fn unlock(mutex: *std.Io.Mutex) void {
    std.Io.Threaded.mutexUnlock(mutex);
}

pub const Key = struct {
    origin: []const u8,
    top_level_site: []const u8,
    has_cross_site_ancestor: bool,

    pub fn of(key: StorageKey) Key {
        return .{ .origin = key.origin, .top_level_site = key.top_level_site, .has_cross_site_ancestor = key.has_cross_site_ancestor };
    }

    pub fn storageKey(self: Key) StorageKey {
        return .initBorrowed(self.origin, self.top_level_site, self.has_cross_site_ancestor);
    }
};

/// One write: a value for `name`, none (`removeItem`), or no name (`clear`). `url` is the
/// document's that wrote it.
pub const Op = struct {
    name: ?[]const u8,
    value: ?[]const u8,
    url: []const u8,
};

const FromPage = union(enum) {
    /// A call: `Loaded`. Its changes are said from then on, as after `hear`.
    load: Key,
    write: struct { key: Key, number: u64, ops: []const Op },
    hear: Key,
};

const Loaded = union(enum) {
    entries: []const Entry,
    /// The key has no storage.
    refused,
};

pub const Entry = struct { name: []const u8, value: []const u8 };

const FromBrowser = union(enum) {
    changed: struct { key: Key, op: Op, old_value: ?[]const u8 },
    written: struct { key: Key, number: u64 },
    reload: Key,
};

/// The page's end: what the `UserAgentStorage` of its process has in place of areas
/// (`UserAgentStorage.away`). The window thread's, but for what the channel's own does.
pub const LocalStorageChannel = struct {
    /// Thread-safe.
    allocator: Allocator,
    /// BORROWED: the process's.
    channel: *ipc.Channel,
    /// Whose hearers hear of the changes, once a Browser has it (`serve`). BORROWED: it is
    /// there as long as the channel runs.
    storage: std.atomic.Value(?*UserAgentStorage) = .init(null),
    /// The areas whose changes the browser's process says (`hear`). OWNED.
    heard_keys: std.ArrayListUnmanaged(StorageKey) = .empty,
    last: u64 = 0,

    /// Before `channel` runs.
    pub fn create(allocator: Allocator, channel: *ipc.Channel) Allocator.Error!*LocalStorageChannel {
        const self = try allocator.create(LocalStorageChannel);
        self.* = .{ .allocator = allocator, .channel = channel };
        channel.listen(.local_storage, .{ .context = self, .heard = heard });
        return self;
    }

    /// `channel` runs no more, and nobody has the storage.
    pub fn destroy(self: *LocalStorageChannel) void {
        for (self.heard_keys.items) |*key| key.deinit();
        self.heard_keys.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    /// `storage`'s areas are the browser's from now on. Before any realm asks for one.
    pub fn serve(self: *LocalStorageChannel, storage: *UserAgentStorage) void {
        storage.away = self;
        storage.shared = true;
        self.storage.store(storage, .release);
    }

    pub const Error = error{ OutOfMemory, BrowserGone };

    /// The area of `key` into `into`, whose names and values `memory` makes. The thread waits.
    /// False: the key has no storage.
    pub fn load(self: *LocalStorageChannel, key: StorageKey, into: *std.StringHashMap([]u8), memory: Allocator) Error!bool {
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        const answer = self.channel.ask(.local_storage, FromPage, .{ .load = .of(key) }, Loaded, arena.allocator()) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            // The process ends now.
            else => error.BrowserGone,
        };
        const entries = switch (answer) {
            .entries => |entries| entries,
            .refused => return false,
        };
        try self.note(key);
        try into.ensureUnusedCapacity(@intCast(entries.len));
        for (entries) |entry| {
            const name = try memory.dupe(u8, entry.name);
            errdefer memory.free(name);
            into.putAssumeCapacity(name, try memory.dupe(u8, entry.value));
        }
        return true;
    }

    /// `ops`, the writes of a task to `key`'s area: their number, which `written` says.
    pub fn write(self: *LocalStorageChannel, key: StorageKey, ops: []const Op) u64 {
        self.last += 1;
        _ = self.channel.tell(.local_storage, FromPage, .{ .write = .{ .key = .of(key), .number = self.last, .ops = ops } });
        return self.last;
    }

    /// A window of `key` hears its area: what the other processes' pages write is said here from
    /// now on. Once for each key.
    pub fn hear(self: *LocalStorageChannel, key: StorageKey) Allocator.Error!void {
        if (self.hears(key)) return;
        try self.note(key);
        _ = self.channel.tell(.local_storage, FromPage, .{ .hear = .of(key) });
    }

    fn hears(self: *const LocalStorageChannel, key: StorageKey) bool {
        for (self.heard_keys.items) |one| if (one.equals(key)) return true;
        return false;
    }

    fn note(self: *LocalStorageChannel, key: StorageKey) Allocator.Error!void {
        if (self.hears(key)) return;
        var copy = try key.clone(self.allocator);
        errdefer copy.deinit();
        try self.heard_keys.append(self.allocator, copy);
    }

    /// (The channel's thread: a hearer copies what it is told and posts it to its own.)
    fn heard(context: *anyopaque, _: *ipc.Channel, message: ipc.Message) ipc.wire.Error!void {
        const self: *LocalStorageChannel = @ptrCast(@alignCast(context));
        const storage = self.storage.load(.acquire) orelse return;
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        const change: UserAgentStorage.Change = switch (try ipc.wire.decode(message.bytes, arena.allocator(), FromBrowser)) {
            .changed => |its| .{ .key = its.op.name, .old_value = its.old_value, .new_value = its.op.value, .url = its.op.url, .storage_key = its.key.storageKey() },
            .written => |its| .{ .key = null, .old_value = null, .new_value = null, .url = "", .storage_key = its.key.storageKey(), .written = its.number },
            .reload => |its| .{ .key = null, .old_value = null, .new_value = null, .url = "", .storage_key = its.storageKey(), .reload = true },
        };
        storage.tell(null, &change);
    }
};

/// The browser's end, for one page's process: it writes and hears the areas of `storage`, that
/// of the page's browser context, as a Browser of the Profile does.
///
/// Whether the page may speak for the keys that it names is its record's to say once there is
/// one (fetch/network/relay.zig).
pub const LocalStorageRelay = struct {
    /// Thread-safe.
    allocator: Allocator,
    /// BORROWED: there after every relay.
    storage: *UserAgentStorage,
    channel: *ipc.Channel,
    hearer: UserAgentStorage.Hearer,
    /// LOCK ORDER: the storage's `mutex`, then this one.
    mutex: std.Io.Mutex = .init,
    /// Under `mutex`: the areas whose changes the page hears. OWNED.
    keys: std.ArrayListUnmanaged(StorageKey) = .empty,
    /// Before the page writes.
    probe: ?Probe = null,

    /// Before `channel` runs. It is let go (`destroy`) once that runs no more.
    pub fn create(allocator: Allocator, storage: *UserAgentStorage, channel: *ipc.Channel) Allocator.Error!*LocalStorageRelay {
        const self = try allocator.create(LocalStorageRelay);
        self.* = .{ .allocator = allocator, .storage = storage, .channel = channel.retain(), .hearer = .{ .context = self, .changed = changed } };
        storage.hear(&self.hearer);
        channel.listen(.local_storage, .{ .context = self, .heard = heard });
        return self;
    }

    pub fn destroy(self: *LocalStorageRelay) void {
        self.storage.stopHearing(&self.hearer);
        for (self.keys.items) |*key| key.deinit();
        self.keys.deinit(self.allocator);
        self.channel.release();
        self.allocator.destroy(self);
    }

    fn heard(context: *anyopaque, _: *ipc.Channel, message: ipc.Message) ipc.wire.Error!void {
        const self: *LocalStorageRelay = @ptrCast(@alignCast(context));
        var arena_state: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const said = try ipc.wire.decode(message.bytes, arena, FromPage);
        if ((said == .load) != (message.call != null)) return error.Malformed;
        switch (said) {
            .load => |key| self.load(key.storageKey(), message.call.?, arena) catch |err| {
                log.warn("a page's process was not given its localStorage: {t}", .{err});
                self.channel.refuse(.local_storage, message.call.?);
            },
            .write => |its| {
                // (Script's strings are WTF-8 here.)
                for (its.ops) |op| for ([_]?[]const u8{ op.name, op.value, op.url }) |text| {
                    if (!std.unicode.wtf8ValidateSlice(text orelse continue)) return error.Malformed;
                };
                self.write(its.key, its.ops, its.number);
                if (self.probe) |probe| probe.applied(probe.context);
            },
            // (No memory for it: its windows hear nothing of the others'.)
            .hear => |key| self.hear(key.storageKey()) catch {},
        }
    }

    /// The answer goes out while the area is held, so that what is written after it is said
    /// after it.
    fn load(self: *LocalStorageRelay, key: StorageKey, call: ipc.CallId, arena: Allocator) !void {
        self.storage.lock();
        defer self.storage.unlock();
        const bottle = (try self.storage.localBottleLocked(key)) orelse return self.channel.answerWith(.local_storage, call, Loaded, .refused);
        const entries = try arena.alloc(Entry, bottle.map.count());
        var each = bottle.map.iterator();
        for (entries) |*entry| {
            const its = each.next().?;
            entry.* = .{ .name = its.key_ptr.*, .value = its.value_ptr.* };
        }
        try self.hear(key);
        self.channel.answerWith(.local_storage, call, Loaded, .{ .entries = entries });
    }

    /// The page hears that its `ops`, which have this `number`, are written while the area is held. A page takes a change that it hears of before that for an earlier
    /// one than its own, and leaves it: said behind the lock, it could come behind a change that another page had made since, which the page then never had
    /// (GitHub #2564).
    fn write(self: *LocalStorageRelay, of: Key, ops: []const Op, number: u64) void {
        const key = of.storageKey();
        var is_whole = false;
        {
            self.storage.lock();
            defer self.storage.unlock();
            if (self.storage.localBottleLocked(key) catch null) |bottle| {
                is_whole = true;
                var usage = bottle.estimateUsage();
                const map = bottle.sharedProxy(self.storage);
                // (Its own word for the quota is no word for it.)
                const quota = bottle.quota orelse standard.FIVE_MEBIBYTES;
                for (ops) |op| {
                    if (!cached_area.applyOp(self.storage, &self.hearer, map, key, op, quota, &usage, self.allocator)) is_whole = false;
                }
            }
            self.say(.{ .written = .{ .key = of, .number = number } });
        }
        if (!is_whole) self.say(.{ .reload = .of(key) });
    }

    fn hear(self: *LocalStorageRelay, key: StorageKey) Allocator.Error!void {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        for (self.keys.items) |one| if (one.equals(key)) return;
        var copy = try key.clone(self.allocator);
        errdefer copy.deinit();
        try self.keys.append(self.allocator, copy);
    }

    /// Another page wrote, on its own thread (`UserAgentStorage.Hearer`).
    fn changed(context: *anyopaque, change: *const UserAgentStorage.Change) void {
        const self: *LocalStorageRelay = @ptrCast(@alignCast(context));
        {
            lock(&self.mutex);
            defer unlock(&self.mutex);
            for (self.keys.items) |key| {
                if (key.equals(change.storage_key)) break;
            } else return;
        }
        const key: Key = .of(change.storage_key);
        self.say(if (change.reload) .{ .reload = key } else .{ .changed = .{
            .key = key,
            .op = .{ .name = change.key, .value = change.new_value, .url = change.url },
            .old_value = change.old_value,
        } });
    }

    fn say(self: *LocalStorageRelay, said: FromBrowser) void {
        _ = self.channel.tell(.local_storage, FromBrowser, said);
    }
};
