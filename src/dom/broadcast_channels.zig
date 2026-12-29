//! The BroadcastChannels of a user agent that are not closed (HTML 9.6), in creation order:
//! what postMessage's destinations are drawn from, and the order that they are sorted in (its
//! step 8).
//!
//! A supplement of the Profile's scope: HTML's destinations are every BroadcastChannel of the
//! user agent with the name and storage key, in any of the Browsers of a Profile, whose windows
//! and frames run on its thread and each worker on a thread of its own (docs/instances.md). An
//! entry has what another thread may compare without touching the channel - its name and its
//! storage key, copied when it is made - and its realm's TaskSink: what is said to it is a task
//! posted there, which runs on the channel's own thread (`Entry.deliver`, the interface's).
//!
//! Where each page has a process of its own (GitHub #691), each process has a registry of its
//! own channels, and the browser's one of none; what is posted goes on to a `Hearer`, the
//! other processes' (broadcast_away.zig).

const std = @import("std");
const Allocator = std.mem.Allocator;
const runtime = @import("runtime");
const StorageKey = @import("storage").StorageKey;

/// What postMessage posts: step 3's serialized and step 4's sourceOrigin. BORROWED, all of it.
pub const Message = struct {
    serialized: []const u8,
    /// Serialized.
    origin: []const u8,
    shared_memory: ?*runtime.SharedMemory = null,
    /// Its Blobs' data, which is the registry's memory (dom.blob_bytes.attachmentsForProfile).
    attachments: ?*runtime.SerializedAttachments = null,
    /// It can be read in the process that it was made in alone: a destination has a
    /// `messageerror` for it.
    is_unreadable: bool = false,
};

/// A channel that is not closed, as other threads see it. Only `instance`'s own thread
/// dereferences it (`deliver`'s task, generation-checked).
pub const Entry = struct {
    instance: *runtime.Instance,
    generation: u64,
    /// The channel's realm, compared, never dereferenced (an entry of another thread's realm
    /// is never read through).
    realm: runtime.Context,
    /// The channel name. OWNED.
    name: []u8,
    /// Its relevant settings object's complete canonical storage key. OWNED.
    storage_key: []u8,
    /// Its realm's loop's inbox. A reference.
    sink: *runtime.TaskSink,
    /// postMessage step 9 for this destination: post its task to `sink`. Any thread, under the
    /// registry's lock: nothing but the sink's own lock is taken. `allocator` is the
    /// registry's: the destination's thread frees what this one makes.
    deliver: *const fn (entry: *const Entry, message: *const Message, allocator: Allocator) void,

    fn isAt(self: *const Entry, name: []const u8, storage_key: []const u8) bool {
        if (!std.mem.eql(u8, self.name, name)) return false;
        const its = StorageKey.parse(self.storage_key) orelse return false;
        return its.equals(StorageKey.parse(storage_key) orelse return false);
    }
};

/// Whoever hears what is posted to channels that are not in this registry: other processes'
/// (broadcast_away.zig). Its steps run under the registry's lock, and take none that is held
/// where a registry's step is called.
pub const Hearer = struct {
    context: *anyopaque,
    /// `message` was posted to the channels named `name` of `storage_key`.
    said: *const fn (context: *anyopaque, name: []const u8, storage_key: []const u8, message: *const Message) void,
    /// This registry has its first channel named `name` of `storage_key`, or none any more.
    noted: ?*const fn (context: *anyopaque, name: []const u8, storage_key: []const u8, is_open: bool) void = null,
};

/// Who posts: what a message is posted from is no destination of it (step 7).
pub const Source = union(enum) {
    channel: *runtime.Instance,
    hearer: *const Hearer,
};

pub const Registry = struct {
    /// (runtime.BrowserScope.ScopeOwner; lane conc1 B4.) Each entry leaves at its realm's end,
    /// so none outlives its Browser.
    pub const scope_owner = .profile;

    allocator: Allocator,
    /// Protects all that follows. Never held across a channel's steps.
    mutex: std.Io.Mutex = .init,
    entries: std.ArrayListUnmanaged(Entry) = .empty,
    /// BORROWED each.
    hearers: std.ArrayListUnmanaged(*const Hearer) = .empty,

    pub fn init(allocator: Allocator) Registry {
        return .{ .allocator = allocator };
    }

    /// Every channel's realm has ended.
    pub fn deinit(self: *Registry) void {
        for (self.entries.items) |entry| self.free(entry);
        self.entries.deinit(self.allocator);
        self.hearers.deinit(self.allocator);
    }

    pub fn free(self: *Registry, entry: Entry) void {
        self.allocator.free(entry.name);
        self.allocator.free(entry.storage_key);
        entry.sink.release();
    }

    /// For what a hearer keeps beside this list, and asks in its steps.
    pub fn lock(self: *Registry) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
    }

    pub fn unlock(self: *Registry) void {
        std.Io.Threaded.mutexUnlock(&self.mutex);
    }

    pub fn add(self: *Registry, entry: Entry) Allocator.Error!void {
        self.lock();
        defer self.unlock();
        const is_first = !self.has(entry.name, entry.storage_key);
        try self.entries.append(self.allocator, entry);
        if (is_first) self.note(entry.name, entry.storage_key, true);
    }

    pub fn remove(self: *Registry, instance: *runtime.Instance) void {
        const removed: Entry = blk: {
            self.lock();
            defer self.unlock();
            for (self.entries.items, 0..) |entry, i| {
                if (entry.instance == instance) break :blk self.take(i);
            }
            return;
        };
        self.free(removed);
    }

    /// Take `realm`'s channels off the list, into `out` (the caller's).
    pub fn takeRealm(self: *Registry, realm: runtime.Context, out: *std.ArrayListUnmanaged(Entry), allocator: Allocator) void {
        self.lock();
        defer self.unlock();
        var i: usize = 0;
        while (i < self.entries.items.len) {
            if (self.entries.items[i].realm != realm) {
                i += 1;
                continue;
            }
            // No room to hand it over: it leaves the list all the same, its copies freed here
            // (its keep stays, and ends with its realm). A listed entry must not outlive its
            // realm: a Profile's registry outlives the realm's Browser (lane conc1 B4).
            const entry = self.take(i);
            out.append(allocator, entry) catch self.free(entry);
        }
    }

    /// Entry `at` leaves the list, and is the caller's.
    fn take(self: *Registry, at: usize) Entry {
        const entry = self.entries.orderedRemove(at);
        if (!self.has(entry.name, entry.storage_key)) self.note(entry.name, entry.storage_key, false);
        return entry;
    }

    fn has(self: *const Registry, name: []const u8, storage_key: []const u8) bool {
        for (self.entries.items) |*entry| if (entry.isAt(name, storage_key)) return true;
        return false;
    }

    fn note(self: *const Registry, name: []const u8, storage_key: []const u8, is_open: bool) void {
        for (self.hearers.items) |hearer| if (hearer.noted) |noted| noted(hearer.context, name, storage_key, is_open);
    }

    /// `hearer` (BORROWED) hears from now on what is posted, until `stopHearing`.
    pub fn hear(self: *Registry, hearer: *const Hearer) Allocator.Error!void {
        self.lock();
        defer self.unlock();
        try self.hearers.append(self.allocator, hearer);
    }

    /// No step of `hearer` runs once this returns.
    pub fn stopHearing(self: *Registry, hearer: *const Hearer) void {
        self.lock();
        defer self.unlock();
        for (self.hearers.items, 0..) |one, i| if (one == hearer) {
            _ = self.hearers.orderedRemove(i);
            return;
        };
    }

    /// postMessage steps 6 to 9 for a message that `source` posts to the channels named `name`
    /// of `storage_key`.
    ///
    /// A destination may live on another thread: its name and storage key are compared here
    /// from the registry's copies, and whether it is eligible for messaging is decided by its
    /// own task, on its own thread (a stated approximation: the spec decides it now).
    ///
    /// In one go, under the lock: a destination that answers the message at once is heard by
    /// every other one after the message that it answers, as where all of them run on one
    /// thread.
    pub fn post(self: *Registry, source: Source, name: []const u8, storage_key: []const u8, message: *const Message) void {
        self.lock();
        defer self.unlock();
        for (self.entries.items) |*entry| {
            if (source == .channel and entry.instance == source.channel) continue;
            if (entry.isAt(name, storage_key)) entry.deliver(entry, message, self.allocator);
        }
        for (self.hearers.items) |hearer| {
            if (source == .hearer and source.hearer == hearer) continue;
            hearer.said(hearer.context, name, storage_key, message);
        }
    }
};
