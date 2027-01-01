//! A tab's session storage beyond its page (GitHub #2558, docs/research/a-process-for-each-page.md). It is the tab's, and a page's process may end at any moment: so the
//! browser's process has it, and the page's reads a copy of its own, the shed of its tab (standard.zig `StorageShed`), which costs it nothing.
//!
//!   page                                  browser
//!   write: one change, as it is made      applies it
//!   copy: a tab that it has opened has    copies
//!     what the tab of its opener has
//!   load: in a tab whose last page's      the whole area
//!     process has gone, each area at its
//!     first use, and the page waits
//!
//! Each change is said by itself before the script that made it goes on, and not with the others of its task, as localStorage's are (away.zig). What the system has taken of a
//! process outlives it, and the browser reads all of it before it takes the process for dead (devtools/remote_renderer.zig `threadMain`). So nobody sees the end of a page
//! whose last change is not here.
//!
//! No other process writes to a tab's areas: nothing comes back. And the page never waits for somebody who waits for it: the thread that takes its changes does nothing
//! but that (ipc.Channel: a listener never blocks), so when the stream is full it is soon less so.
//!
//! Chrome: CachedStorageArea in the renderer, whose each change goes to the storage service by itself, where a tab's areas are a namespace that outlives its renderers
//! (components/services/storage/dom_storage/session_storage_impl.cc). Firefox: SessionStorageManager in the content process, and its areas in the parent
//! (BackgroundSessionStorageManager), written as the page goes and at checkpoints. WebKit: a SessionStorageManager for each page in the network process.

const std = @import("std");
const Allocator = std.mem.Allocator;
const invariant = @import("invariant");
const ipc = @import("ipc");
const TombstoneGuard = @import("infra").tombstones.TombstoneGuard;
const standard = @import("standard.zig");
const StorageKey = standard.StorageKey;
const StorageShed = standard.StorageShed;
const Key = @import("away.zig").Key;
const Entry = @import("away.zig").Entry;

const log = std.log.scoped(.storage);

fn lock(mutex: *std.Io.Mutex) void {
    std.Io.Threaded.mutexLockUncancelable(mutex);
}

fn unlock(mutex: *std.Io.Mutex) void {
    std.Io.Threaded.mutexUnlock(mutex);
}

/// What the browser has of one tab: an area for each storage key. Its holder's alone.
pub const SessionAreas = struct {
    /// Thread-safe.
    allocator: Allocator,
    areas: std.HashMapUnmanaged(StorageKey, Area, StorageKey.HashContext, std.hash_map.default_max_load_percentage) = .empty,
    areas_guard: TombstoneGuard = .{},

    const Area = struct {
        map: std.StringHashMapUnmanaged([]u8) = .empty,
        map_guard: TombstoneGuard = .{},
        /// Of all names and values.
        bytes: u64 = 0,

        fn deinit(self: *Area, allocator: Allocator) void {
            var each = self.map.iterator();
            while (each.next()) |entry| {
                allocator.free(entry.key_ptr.*);
                allocator.free(entry.value_ptr.*);
            }
            self.map.deinit(allocator);
            self.* = undefined;
        }

        fn clone(self: *const Area, allocator: Allocator) Allocator.Error!Area {
            var copy: Area = .{};
            errdefer copy.deinit(allocator);
            try copy.map.ensureTotalCapacity(allocator, self.map.count());
            var each = self.map.iterator();
            while (each.next()) |entry| try copy.put(allocator, entry.key_ptr.*, entry.value_ptr.*);
            return copy;
        }

        fn put(self: *Area, allocator: Allocator, name: []const u8, value: []const u8) Allocator.Error!void {
            const text = try allocator.dupe(u8, value);
            errdefer allocator.free(text);
            if (self.map.getPtr(name)) |old| {
                self.bytes = self.bytes - old.len + text.len;
                allocator.free(old.*);
                old.* = text;
                return;
            }
            const own = try allocator.dupe(u8, name);
            errdefer allocator.free(own);
            self.map_guard.beforeInsert(&self.map);
            try self.map.putNoClobber(allocator, own, text);
            self.bytes += own.len + text.len;
        }

        fn remove(self: *Area, allocator: Allocator, name: []const u8) void {
            const gone = self.map.fetchRemove(name) orelse return;
            self.map_guard.noteRemoval(&self.map);
            self.bytes -= gone.key.len + gone.value.len;
            allocator.free(gone.key);
            allocator.free(gone.value);
        }
    };

    pub fn create(allocator: Allocator) Allocator.Error!*SessionAreas {
        const self = try allocator.create(SessionAreas);
        self.* = .{ .allocator = allocator };
        return self;
    }

    /// Those of a tab whose Browser is at its end, in this process. Null: it has none.
    pub fn ofShed(allocator: Allocator, shed: *const StorageShed) Allocator.Error!?*SessionAreas {
        const self = try create(allocator);
        errdefer self.destroy();
        var shelves = shed.shelves.iterator();
        while (shelves.next()) |entry| {
            const bottle = (entry.value_ptr.getDefaultBucket() orelse continue).getBottle(.sessionStorage) orelse continue;
            if (bottle.map.count() == 0) continue;
            const area = try self.areaOf(entry.key_ptr.*);
            var each = bottle.map.iterator();
            while (each.next()) |one| try area.put(allocator, one.key_ptr.*, one.value_ptr.*);
        }
        if (!self.isEmpty()) return self;
        self.destroy();
        return null;
    }

    pub fn destroy(self: *SessionAreas) void {
        var each = self.areas.iterator();
        while (each.next()) |entry| {
            var key = entry.key_ptr.*;
            key.deinit();
            entry.value_ptr.deinit(self.allocator);
        }
        self.areas.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    pub fn isEmpty(self: *const SessionAreas) bool {
        return self.areas.count() == 0;
    }

    /// How many bytes its names and values are.
    pub fn held(self: *const SessionAreas) u64 {
        var all: u64 = 0;
        var each = self.areas.valueIterator();
        while (each.next()) |area| all += area.bytes;
        return all;
    }

    fn clone(self: *const SessionAreas) Allocator.Error!*SessionAreas {
        const copy = try create(self.allocator);
        errdefer copy.destroy();
        try copy.areas.ensureTotalCapacity(self.allocator, self.areas.count());
        var each = self.areas.iterator();
        while (each.next()) |entry| {
            var key = try entry.key_ptr.clone(self.allocator);
            errdefer key.deinit();
            copy.areas.putAssumeCapacityNoClobber(key, try entry.value_ptr.clone(self.allocator));
        }
        return copy;
    }

    /// A new tab of this process begins with them: into its `shed`.
    pub fn fill(self: *const SessionAreas, shed: *StorageShed) !void {
        var each = self.areas.iterator();
        while (each.next()) |entry| {
            const into = (try standard.obtainSessionStorageBottleMap(shed, entry.key_ptr.*, .sessionStorage)) orelse continue;
            var texts = entry.value_ptr.map.iterator();
            while (texts.next()) |one| try into.set(one.key_ptr.*, one.value_ptr.*);
        }
    }

    fn areaOf(self: *SessionAreas, key: StorageKey) Allocator.Error!*Area {
        if (self.areas.getPtr(key)) |area| return area;
        var own = try key.clone(self.allocator);
        errdefer own.deinit();
        self.areas_guard.beforeInsert(&self.areas);
        try self.areas.putNoClobber(self.allocator, own, .{});
        return self.areas.getPtr(own).?;
    }

    /// A page's change. One that its own process had no room for never comes, and none of a process that says otherwise is taken.
    fn change(self: *SessionAreas, key: StorageKey, name: ?[]const u8, value: ?[]const u8) Allocator.Error!void {
        const own = name orelse {
            // `clear()`: the area goes whole, and is made again by the next one that is written.
            const gone = self.areas.fetchRemove(key) orelse return;
            self.areas_guard.noteRemoval(&self.areas);
            var of = gone.key;
            of.deinit();
            var area = gone.value;
            return area.deinit(self.allocator);
        };
        const text = value orelse return (self.areas.getPtr(key) orelse return).remove(self.allocator, own);
        const area = try self.areaOf(key);
        const had: u64 = if (area.map.get(own)) |old| old.len else 0;
        const more: u64 = if (area.map.contains(own)) text.len else own.len + text.len;
        if (area.bytes - had + more > standard.FIVE_MEBIBYTES) return log.warn("a page's session storage is larger than it may be", .{});
        try area.put(self.allocator, own, text);
    }
};

const FromPage = union(enum) {
    /// A value for `name`, none (`removeItem`), or no name (`clear`).
    write: struct { tab: u64, key: Key, name: ?[]const u8, value: ?[]const u8 },
    copy: struct { from: u64, to: u64 },
    /// A call: all entries of the area.
    load: struct { tab: u64, key: Key },
};

/// The page's end: what the sheds of its process's tabs say their changes to (`StorageShed.away`). The window thread's.
pub const SessionStorageChannel = struct {
    allocator: Allocator,
    /// BORROWED: the process's.
    channel: *ipc.Channel,

    pub fn create(allocator: Allocator, channel: *ipc.Channel) Allocator.Error!*SessionStorageChannel {
        const self = try allocator.create(SessionStorageChannel);
        self.* = .{ .allocator = allocator, .channel = channel };
        channel.listen(.session_storage, .{ .context = self, .heard = heard });
        return self;
    }

    pub fn destroy(self: *SessionStorageChannel) void {
        self.allocator.destroy(self);
    }

    /// The browser says nothing of itself.
    fn heard(_: *anyopaque, _: *ipc.Channel, _: ipc.Message) ipc.wire.Error!void {
        return error.Malformed;
    }

    /// The tab `to`, which is new, has what `from` has.
    pub fn copy(self: *SessionStorageChannel, from: u64, to: u64) void {
        _ = self.channel.tell(.session_storage, FromPage, .{ .copy = .{ .from = from, .to = to } });
    }

    /// The area of `key` in `tab` into `into`, which is empty, and whose names and values `memory` makes. The thread waits.
    pub fn load(self: *SessionStorageChannel, tab: u64, key: StorageKey, into: *std.StringHashMap([]u8), memory: Allocator) error{ OutOfMemory, BrowserGone }!void {
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        const entries = self.channel.ask(.session_storage, FromPage, .{ .load = .{ .tab = tab, .key = .of(key) } }, []const Entry, arena.allocator()) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            // The process ends now.
            else => error.BrowserGone,
        };
        try into.ensureUnusedCapacity(@intCast(entries.len));
        for (entries) |entry| {
            const name = try memory.dupe(u8, entry.name);
            errdefer memory.free(name);
            into.putAssumeCapacity(name, try memory.dupe(u8, entry.value));
        }
    }
};

/// Whose the changes of one area in a page's process are (`StorageBottle.told`).
pub const ToldArea = struct {
    allocator: Allocator,
    away: *SessionStorageChannel,
    tab: u64,
    /// OWNED.
    key: StorageKey,

    pub fn create(allocator: Allocator, away: *SessionStorageChannel, tab: u64, key: StorageKey) Allocator.Error!*ToldArea {
        const self = try allocator.create(ToldArea);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .away = away, .tab = tab, .key = try key.clone(allocator) };
        return self;
    }

    pub fn destroy(self: *ToldArea) void {
        self.key.deinit();
        self.allocator.destroy(self);
    }

    /// `name` has `value` now; null: it is no more. No name: none is.
    pub fn tell(self: *const ToldArea, name: ?[]const u8, value: ?[]const u8) void {
        _ = self.away.channel.tell(.session_storage, FromPage, .{ .write = .{ .tab = self.tab, .key = .of(self.key), .name = name, .value = value } });
    }
};

/// The browser's end, for one page's process: the areas of its tabs.
pub const SessionStorageRelay = struct {
    /// Thread-safe.
    allocator: Allocator,
    channel: *ipc.Channel,
    mutex: std.Io.Mutex = .init,
    /// Under `mutex`. OWNED, each. (A process that names a tab which is not its own has written for nobody: those are asked for by the browser's own list of its tabs.)
    tabs: std.AutoArrayHashMapUnmanaged(u64, *SessionAreas) = .empty,

    /// Before `channel` runs. It is let go (`destroy`) once that runs no more.
    pub fn create(allocator: Allocator, channel: *ipc.Channel) Allocator.Error!*SessionStorageRelay {
        const self = try allocator.create(SessionStorageRelay);
        self.* = .{ .allocator = allocator, .channel = channel.retain() };
        channel.listen(.session_storage, .{ .context = self, .heard = heard });
        return self;
    }

    pub fn destroy(self: *SessionStorageRelay) void {
        for (self.tabs.values()) |areas| areas.destroy();
        self.tabs.deinit(self.allocator);
        self.channel.release();
        self.allocator.destroy(self);
    }

    /// `tab`, which the process is to make, has `areas` already, those that its last one has left. They are taken, but where there is no memory.
    pub fn give(self: *SessionStorageRelay, tab: u64, areas: *SessionAreas) Allocator.Error!void {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        const slot = try self.tabs.getOrPut(self.allocator, tab);
        if (slot.found_existing) slot.value_ptr.*.destroy();
        slot.value_ptr.* = areas;
    }

    /// The process has gone: what its tabs had is the caller's now.
    pub fn takeAll(self: *SessionStorageRelay) @FieldType(SessionStorageRelay, "tabs") {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        defer self.tabs = .empty;
        return self.tabs;
    }

    /// `tab` has closed.
    pub fn forget(self: *SessionStorageRelay, tab: u64) void {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        if (self.tabs.fetchSwapRemove(tab)) |gone| gone.value.destroy();
    }

    /// Another process stands in for one that went before it had begun, whose tabs are this one's to make: `left` is what `takeAll` took there.
    pub fn takeOver(self: *SessionStorageRelay, left: *@FieldType(SessionStorageRelay, "tabs")) void {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        invariant.assert(self.tabs.count() == 0, @src());
        std.mem.swap(@TypeOf(self.tabs), &self.tabs, left);
    }

    /// How many tabs have something here, and how much in all.
    pub fn held(self: *SessionStorageRelay) struct { tabs: usize, bytes: u64 } {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        var bytes: u64 = 0;
        for (self.tabs.values()) |areas| bytes += areas.held();
        return .{ .tabs = self.tabs.count(), .bytes = bytes };
    }

    fn heard(context: *anyopaque, _: *ipc.Channel, message: ipc.Message) ipc.wire.Error!void {
        const self: *SessionStorageRelay = @ptrCast(@alignCast(context));
        var arena_state: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena_state.deinit();
        const said = try ipc.wire.decode(message.bytes, arena_state.allocator(), FromPage);
        if ((said == .load) != (message.call != null)) return error.Malformed;
        lock(&self.mutex);
        defer unlock(&self.mutex);
        switch (said) {
            .write => |its| {
                // (Script's strings are WTF-8 here.)
                for ([_]?[]const u8{ its.name, its.value }) |text| if (!std.unicode.wtf8ValidateSlice(text orelse continue)) return error.Malformed;
                if (its.name == null and its.value != null) return error.Malformed;
                const areas = self.tabs.get(its.tab) orelse areas: {
                    if (its.value == null) return;
                    const made = try SessionAreas.create(self.allocator);
                    self.tabs.put(self.allocator, its.tab, made) catch |err| {
                        made.destroy();
                        return err;
                    };
                    break :areas made;
                };
                try areas.change(its.key.storageKey(), its.name, its.value);
            },
            .copy => |its| {
                const from = self.tabs.get(its.from) orelse return;
                if (self.tabs.contains(its.to)) return error.Malformed;
                const copy = try from.clone();
                self.tabs.put(self.allocator, its.to, copy) catch |err| {
                    copy.destroy();
                    return err;
                };
            },
            .load => |its| {
                const arena = arena_state.allocator();
                const area = if (self.tabs.get(its.tab)) |areas| areas.areas.getPtr(its.key.storageKey()) else null;
                const entries = try arena.alloc(Entry, if (area) |one| one.map.count() else 0);
                if (area) |one| {
                    var each = one.map.iterator();
                    for (entries) |*entry| {
                        const text = each.next().?;
                        entry.* = .{ .name = text.key_ptr.*, .value = text.value_ptr.* };
                    }
                }
                self.channel.answerWith(.session_storage, message.call.?, []const Entry, entries);
            },
        }
    }
};
