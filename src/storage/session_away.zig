//! A tab's session storage beyond its page (GitHub #2558, docs/research/a-process-for-each-page.md). It is the tab's, and a page's process may end at any moment: so the
//! browser's process has it, and the page's reads a copy of its own, the shed of its tab (standard.zig `StorageShed`), which costs it nothing.
//!
//!   page                                  browser
//!   write: one change, as it is made      applies it
//!   copy: a tab that it has opened has    copies
//!     what the tab of its opener has
//!   load: in a tab that had another       the whole area
//!     process, each area at its first
//!     use, and the page waits
//!                                         changed: what the page has of an
//!                                           area is not true any more
//!
//! Each change is said by itself before the script that made it goes on, and not with the others of its task, as localStorage's are (away.zig). What the system has taken of a
//! process outlives it, and the browser reads all of it before it takes the process for dead (devtools/remote_renderer.zig `readerMain`). So nobody sees the end of a page
//! whose last change is not here.
//!
//! Two processes have one tab for a while where its client took it from a page whose script runs (devtools/server.zig `leaveUnseen`; GitHub #2559): the one that was
//! left writes until its end. Then both speak to the same areas, and the other one of who writes is told that the area has changed: it asks for it at its next use.
//! Its own changes are ahead of that question on its stream, so the answer has them. Who tells has the areas' lock, and waits for nobody (ipc.Channel: the browser's end
//! never waits).
//!
//! The page never waits for somebody who waits for it: the thread that takes its changes does nothing
//! but that (ipc.Channel: a listener never blocks), so when the stream is full it is soon less so.
//!
//! In Chrome a renderer's copy says each change to the storage service by itself, where a tab's areas outlive its renderers. In Firefox the parent process has them,
//! written as the page goes and at checkpoints. In WebKit the network process has them, for each page.

const std = @import("std");
const Allocator = std.mem.Allocator;
const invariant = @import("invariant");
const dropping = @import("dropping");
const hot = invariant.hot;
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

/// What the browser has of one tab: an area for each storage key. It is counted: one reference for each of the tab's processes, and for who takes it from one to
/// the next.
pub const SessionAreas = struct {
    /// Thread-safe.
    allocator: Allocator,
    refs: std.atomic.Value(u32) = .init(1),
    mutex: std.Io.Mutex = .init,
    /// Under `mutex`, as `areas`: whose process has the tab. Two, for a while.
    relays: [2]?*SessionStorageRelay = @splat(null),
    /// The tab's number.
    tab: u64 = 0,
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
        errdefer self.release();
        var shelves = shed.shelves.iterator();
        while (shelves.next()) |entry| {
            const bottle = (entry.value_ptr.getDefaultBucket() orelse continue).getBottle(.sessionStorage) orelse continue;
            if (bottle.map.count() == 0) continue;
            const area = try self.areaOf(entry.key_ptr.*);
            var each = bottle.map.iterator();
            while (each.next()) |one| try area.put(allocator, one.key_ptr.*, one.value_ptr.*);
        }
        if (self.areas.count() != 0) return self;
        self.release();
        return null;
    }

    pub fn retain(self: *SessionAreas) *SessionAreas {
        _ = self.refs.fetchAdd(1, .monotonic);
        return self;
    }

    pub fn release(self: *SessionAreas) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        var each = self.areas.iterator();
        while (each.next()) |entry| {
            var key = entry.key_ptr.*;
            key.deinit();
            entry.value_ptr.deinit(self.allocator);
        }
        self.areas.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    /// `relay`'s process has `tab`, whose areas they are, from here on. A third one is told of no change: a tab has no more than two.
    fn join(self: *SessionAreas, relay: *SessionStorageRelay, tab: u64) void {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        self.tab = tab;
        for (&self.relays) |*slot| if (slot.* == null) {
            slot.* = relay;
            return;
        };
    }

    fn part(self: *SessionAreas, relay: *SessionStorageRelay) void {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        for (&self.relays) |*slot| if (slot.* == relay) {
            slot.* = null;
        };
    }

    /// How many bytes its names and values are.
    pub fn held(self: *SessionAreas) u64 {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        var all: u64 = 0;
        var each = self.areas.valueIterator();
        while (each.next()) |area| all += area.bytes;
        return all;
    }

    fn clone(self: *SessionAreas) Allocator.Error!*SessionAreas {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        const copy = try create(self.allocator);
        errdefer copy.release();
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

    /// A change that a page of `by`'s process has made. One that its own process had no room for never comes, and none of a process that says otherwise is taken.
    fn change(self: *SessionAreas, by: *SessionStorageRelay, key: StorageKey, name: ?[]const u8, value: ?[]const u8) Allocator.Error!void {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        defer for (self.relays) |relay| if (relay) |other| if (other != by) {
            _ = other.channel.tell(.session_storage, ToPage, .{ .changed = .{ .tab = self.tab, .key = .of(key) } });
        };
        try self.apply(key, name, value);
    }

    /// (Under `mutex`.)
    fn apply(self: *SessionAreas, key: StorageKey, name: ?[]const u8, value: ?[]const u8) Allocator.Error!void {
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

const ToPage = union(enum) {
    /// Another process has changed this area of the tab.
    changed: struct { tab: u64, key: Key },
};

/// The page's end: what the sheds of its process's tabs say their changes to (`StorageShed.away`). The window thread's.
pub const SessionStorageChannel = struct {
    allocator: Allocator,
    /// BORROWED: the process's.
    channel: *ipc.Channel,
    mutex: std.Io.Mutex = .init,
    /// Under `mutex`: what the sheds have.
    told: std.ArrayListUnmanaged(*ToldArea) = .empty,
    /// Another process has one of the tabs too, or had: an area that no page of this one has used may have something (`StorageShed.asks`).
    is_shared: std.atomic.Value(bool) = .init(false),

    pub fn create(allocator: Allocator, channel: *ipc.Channel) Allocator.Error!*SessionStorageChannel {
        const self = try allocator.create(SessionStorageChannel);
        self.* = .{ .allocator = allocator, .channel = channel };
        channel.listen(.session_storage, .{ .context = self, .heard = heard });
        return self;
    }

    pub fn destroy(self: *SessionStorageChannel) void {
        self.told.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    fn heard(context: *anyopaque, _: *ipc.Channel, message: ipc.Message) ipc.wire.Error!void {
        const self: *SessionStorageChannel = @ptrCast(@alignCast(context));
        if (message.call != null) return error.Malformed;
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        switch (try ipc.wire.decode(message.bytes, arena.allocator(), ToPage)) {
            .changed => |its| {
                self.is_shared.store(true, .release);
                lock(&self.mutex);
                defer unlock(&self.mutex);
                for (self.told.items) |area| if (area.tab == its.tab and area.key.equals(its.key.storageKey())) area.is_old.store(true, .release);
            },
        }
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
    /// Another process has changed the area since this one's copy was made.
    is_old: std.atomic.Value(bool) = .init(false),

    pub fn create(allocator: Allocator, away: *SessionStorageChannel, tab: u64, key: StorageKey) Allocator.Error!*ToldArea {
        const self = try allocator.create(ToldArea);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .away = away, .tab = tab, .key = try key.clone(allocator) };
        errdefer self.key.deinit();
        lock(&away.mutex);
        defer unlock(&away.mutex);
        try away.told.append(away.allocator, self);
        return self;
    }

    pub fn destroy(self: *ToldArea) void {
        {
            lock(&self.away.mutex);
            defer unlock(&self.away.mutex);
            _ = self.away.told.swapRemove(std.mem.indexOfScalar(*ToldArea, self.away.told.items, self).?);
        }
        self.key.deinit();
        self.allocator.destroy(self);
    }

    /// Before `map`, the page's copy, is read: what it has is taken anew where another process has changed it, and the thread waits then. Whether that was so.
    pub fn renew(self: *ToldArea, map: *std.StringHashMap([]u8), memory: Allocator) callconv(hot) bool {
        if (!self.is_old.load(.monotonic)) return false;
        self.takeAnew(map, memory);
        return true;
    }

    fn takeAnew(self: *ToldArea, map: *std.StringHashMap([]u8), memory: Allocator) void {
        self.is_old.store(false, .seq_cst);
        var anew: std.StringHashMap([]u8) = .init(map.allocator);
        self.away.load(self.tab, self.key, &anew, memory) catch |err| {
            // The process ends now, or there is no memory for it: the page goes on with what it has, and asks again.
            log.warn("a page's session storage is not taken anew: {t}", .{err});
            emptied(&anew, memory);
            anew.deinit();
            return self.is_old.store(true, .release);
        };
        emptied(map, memory);
        map.deinit();
        map.* = anew;
    }

    fn emptied(map: *std.StringHashMap([]u8), memory: Allocator) void {
        var each = map.iterator();
        while (each.next()) |entry| {
            memory.free(entry.key_ptr.*);
            memory.free(entry.value_ptr.*);
        }
        dropping.all(map);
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
    /// Under `mutex`. A reference, each, that it has joined. (A process that names a tab which is not its own has written for nobody: those are asked for by the browser's own list of its tabs.)
    tabs: std.AutoArrayHashMapUnmanaged(u64, *SessionAreas) = .empty,

    /// Before `channel` runs. It is let go (`destroy`) once that runs no more.
    pub fn create(allocator: Allocator, channel: *ipc.Channel) Allocator.Error!*SessionStorageRelay {
        const self = try allocator.create(SessionStorageRelay);
        self.* = .{ .allocator = allocator, .channel = channel.retain() };
        channel.listen(.session_storage, .{ .context = self, .heard = heard });
        return self;
    }

    pub fn destroy(self: *SessionStorageRelay) void {
        for (self.tabs.values()) |areas| self.letGo(areas);
        self.tabs.deinit(self.allocator);
        self.channel.release();
        self.allocator.destroy(self);
    }

    fn letGo(self: *SessionStorageRelay, areas: *SessionAreas) void {
        areas.part(self);
        areas.release();
    }

    /// `tab`, which the process is to make, has `areas` already, those of its last one. Their reference is taken, but where there is no memory.
    pub fn give(self: *SessionStorageRelay, tab: u64, areas: *SessionAreas) Allocator.Error!void {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        const slot = try self.tabs.getOrPut(self.allocator, tab);
        if (slot.found_existing) self.letGo(slot.value_ptr.*);
        slot.value_ptr.* = areas;
        areas.join(self, tab);
    }

    /// The areas of `tab`, which its next process is to have too, by a reference, whether there is something in them or not. Null: there is no memory for them.
    pub fn share(self: *SessionStorageRelay, tab: u64) ?*SessionAreas {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        return (self.areasOf(tab) catch return null).retain();
    }

    /// (Under `mutex`.)
    fn areasOf(self: *SessionStorageRelay, tab: u64) Allocator.Error!*SessionAreas {
        if (self.tabs.get(tab)) |areas| return areas;
        try self.tabs.ensureUnusedCapacity(self.allocator, 1);
        const made = try SessionAreas.create(self.allocator);
        self.tabs.putAssumeCapacity(tab, made);
        made.join(self, tab);
        return made;
    }

    /// The process has gone: what its tabs had is the caller's now.
    pub fn takeAll(self: *SessionStorageRelay) @FieldType(SessionStorageRelay, "tabs") {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        for (self.tabs.values()) |areas| areas.part(self);
        defer self.tabs = .empty;
        return self.tabs;
    }

    /// `tab` has closed.
    pub fn forget(self: *SessionStorageRelay, tab: u64) void {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        if (self.tabs.fetchSwapRemove(tab)) |gone| self.letGo(gone.value);
    }

    /// Another process stands in for one that went before it had begun, whose tabs are this one's to make: `left` is what `takeAll` took there.
    pub fn takeOver(self: *SessionStorageRelay, left: *@FieldType(SessionStorageRelay, "tabs")) void {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        invariant.assert(self.tabs.count() == 0, @src());
        std.mem.swap(@TypeOf(self.tabs), &self.tabs, left);
        for (self.tabs.keys(), self.tabs.values()) |tab, areas| areas.join(self, tab);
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
                if (its.value == null and !self.tabs.contains(its.tab)) return;
                try (try self.areasOf(its.tab)).change(self, its.key.storageKey(), its.name, its.value);
            },
            .copy => |its| {
                const from = self.tabs.get(its.from) orelse return;
                if (self.tabs.contains(its.to)) return error.Malformed;
                try self.tabs.ensureUnusedCapacity(self.allocator, 1);
                const copy = try from.clone();
                self.tabs.putAssumeCapacity(its.to, copy);
                copy.join(self, its.to);
            },
            .load => |its| {
                const arena = arena_state.allocator();
                const areas = self.tabs.get(its.tab) orelse return self.channel.answerWith(.session_storage, message.call.?, []const Entry, &.{});
                // (Until the answer is said: a change that comes behind it is told behind it.)
                lock(&areas.mutex);
                defer unlock(&areas.mutex);
                const area = areas.areas.getPtr(its.key.storageKey());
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
