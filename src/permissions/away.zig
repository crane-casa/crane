//! The permissions of a page's process (GitHub #691, docs/research/a-process-for-each-page.md):
//! what a client that drives the browser has set, and what the browser has answered to a page
//! that asked, is the browser context's, and the browser's process has it.
//!
//! A page's process has a copy of what has been said for the permission keys that its pages ask
//! for, one key at a time: the first question for one is asked there (`Entries`, and the thread
//! waits), and from then on every change of it is said on the same stream, before anything that
//! a client says after it. So a page that reads `Notification.permission` in a loop asks once,
//! and a key that no page of the process has asked for is not heard of: it names another site.
//!
//! Chrome's renderer asks the browser process each time (PermissionService::HasPermission,
//! third_party/blink/public/mojom/permissions/permission.mojom) and observes for a
//! PermissionStatus (AddPermissionObserver); Firefox sends a content process every permission
//! of the origins that it loads (PermissionManager, ContentParent::TransmitPermissionsForPrincipal);
//! WebKit's web process asks at each query (WebPermissionController::query).

const std = @import("std");
const Allocator = std.mem.Allocator;
const ipc = @import("ipc");
const types = @import("types.zig");
const BrowserStore = @import("browser_store.zig").BrowserStore;
const OverrideStore = @import("override_store.zig").OverrideStore;

const log = std.log.scoped(.permissions);

fn lock(mutex: *std.Io.Mutex) void {
    std.Io.Threaded.mutexLockUncancelable(mutex);
}

fn unlock(mutex: *std.Io.Mutex) void {
    std.Io.Threaded.mutexUnlock(mutex);
}

/// Each is a call, whose answer is `Entries`: what has been said for the key. Its changes are said
/// from then on.
const FromPage = union(enum) {
    ask: []const u8,
    /// The browser has answered a page that asked for a permission (`BrowserStore.answer`), and
    /// this is what it has said by each of the permission's names.
    answer: struct { key: []const u8, descriptors: []const Descriptor, state: types.PermissionState },

    fn keyOf(self: FromPage) []const u8 {
        return switch (self) {
            .ask => |key| key,
            .answer => |its| its.key,
        };
    }
};

/// What has been said for a key and, `everywhere`, for all: whole each time, for it is little.
const Entries = struct {
    key: []const u8,
    overrides: []const OverrideStore.Entry,
    answered: []const OverrideStore.Entry,
};

/// types.PermissionDescriptor, whose extra is one word (`OverrideStore.strength`).
const Descriptor = struct {
    name: types.PermissionName,
    is_strong: bool,

    fn of(descriptor: types.PermissionDescriptor) Descriptor {
        return .{ .name = descriptor.name, .is_strong = OverrideStore.isStrong(descriptor) };
    }

    fn descriptorOf(self: Descriptor) types.PermissionDescriptor {
        return OverrideStore.descriptorOf(self.name, self.is_strong);
    }
};

/// The page's end: what the `BrowserStore` of its process asks (`BrowserStore.away`). Any thread
/// but the channel's own.
pub const PermissionChannel = struct {
    /// Thread-safe.
    allocator: Allocator,
    /// BORROWED: the process's.
    channel: *ipc.Channel,
    /// Whose copy this keeps, once a Browser has it (`serve`). BORROWED: it is there as long
    /// as the channel runs.
    store: std.atomic.Value(?*BrowserStore) = .init(null),
    mutex: std.Io.Mutex = .init,
    /// Under `mutex`: the keys that were asked for. OWNED.
    keys: std.StringArrayHashMapUnmanaged(void) = .empty,

    /// Before `channel` runs.
    pub fn create(allocator: Allocator, channel: *ipc.Channel) Allocator.Error!*PermissionChannel {
        const self = try allocator.create(PermissionChannel);
        self.* = .{ .allocator = allocator, .channel = channel };
        channel.listen(.permissions, .{ .context = self, .heard = heard });
        return self;
    }

    /// `channel` runs no more, and nobody has the store.
    pub fn destroy(self: *PermissionChannel) void {
        for (self.keys.keys()) |key| self.allocator.free(key);
        self.keys.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    /// `store` is a copy from now on. Before anything reads it.
    pub fn serve(self: *PermissionChannel, store: *BrowserStore) void {
        store.away = self;
        self.store.store(store, .release);
    }

    /// `store` has what has been said for `key`: it is asked for once.
    pub fn need(self: *PermissionChannel, store: *BrowserStore, key: []const u8) void {
        {
            lock(&self.mutex);
            defer unlock(&self.mutex);
            if (self.keys.contains(key)) return;
        }
        self.call(store, .{ .ask = key });
    }

    /// The browser's process answers `question`, and `store` has what was said for its key by then.
    fn call(self: *PermissionChannel, store: *BrowserStore, question: FromPage) void {
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        // (Nothing has been said, for whom the browser's process does not answer: this one ends.)
        const entries = self.channel.ask(.permissions, FromPage, question, Entries, arena.allocator()) catch return;
        // A change that was said after the answer has overtaken it where it is there already.
        lock(&self.mutex);
        defer unlock(&self.mutex);
        const key = question.keyOf();
        const place = self.keys.getOrPut(self.allocator, key) catch return;
        if (place.found_existing) return;
        place.key_ptr.* = self.allocator.dupe(u8, key) catch return self.keys.swapRemoveAt(place.index);
        store.replace(key, entries.overrides, entries.answered);
    }

    /// Every change of what is said for `key` that the browser's process has said by now has been
    /// heard here: the thread waits for its word, which comes behind them.
    pub fn catchUp(self: *PermissionChannel, key: []const u8) void {
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        _ = self.channel.ask(.permissions, FromPage, .{ .ask = key }, Entries, arena.allocator()) catch return;
    }

    /// `BrowserStore.answer` in a page's process: said to the browser's, whose word `store` has when
    /// this returns. (Kept here too, before the browser's process had heard of it, the answer was
    /// undone by what that one said last without it: GitHub #2254.)
    pub fn answer(self: *PermissionChannel, store: *BrowserStore, key: []const u8, descriptors: []const types.PermissionDescriptor, state: types.PermissionState) Allocator.Error!void {
        const said = try self.allocator.alloc(Descriptor, descriptors.len);
        defer self.allocator.free(said);
        for (said, descriptors) |*one, descriptor| one.* = .of(descriptor);
        self.call(store, .{ .answer = .{ .key = key, .descriptors = said, .state = state } });
    }

    fn heard(context: *anyopaque, _: *ipc.Channel, message: ipc.Message) ipc.wire.Error!void {
        const self: *PermissionChannel = @ptrCast(@alignCast(context));
        const store = self.store.load(.acquire) orelse return;
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        const entries = try ipc.wire.decode(message.bytes, arena.allocator(), Entries);
        lock(&self.mutex);
        defer unlock(&self.mutex);
        const place = try self.keys.getOrPut(self.allocator, entries.key);
        if (!place.found_existing) place.key_ptr.* = self.allocator.dupe(u8, entries.key) catch |err| {
            self.keys.swapRemoveAt(place.index);
            return err;
        };
        store.replace(entries.key, entries.overrides, entries.answered);
    }
};

/// The browser's end, for one page's process: `store` is that of the page's browser context.
///
/// Whether the page may speak for the keys that it names is its record's to say once there is
/// one (fetch/network/relay.zig).
pub const PermissionRelay = struct {
    /// Thread-safe.
    allocator: Allocator,
    /// BORROWED: there after every relay.
    store: *BrowserStore,
    channel: *ipc.Channel,
    hearer: BrowserStore.Hearer,
    /// LOCK ORDER: the store's `mutex`, then this one.
    mutex: std.Io.Mutex = .init,
    /// Under `mutex`: the keys whose changes the page hears. OWNED.
    keys: std.StringArrayHashMapUnmanaged(void) = .empty,

    /// Before `channel` runs. It is let go (`destroy`) once that runs no more.
    pub fn create(allocator: Allocator, store: *BrowserStore, channel: *ipc.Channel) Allocator.Error!*PermissionRelay {
        const self = try allocator.create(PermissionRelay);
        self.* = .{ .allocator = allocator, .store = store, .channel = channel.retain(), .hearer = .{ .context = self, .changed = changed } };
        store.hear(&self.hearer);
        channel.listen(.permissions, .{ .context = self, .heard = heard });
        return self;
    }

    pub fn destroy(self: *PermissionRelay) void {
        self.store.stopHearing(&self.hearer);
        for (self.keys.keys()) |key| self.allocator.free(key);
        self.keys.deinit(self.allocator);
        self.channel.release();
        self.allocator.destroy(self);
    }

    fn heard(context: *anyopaque, _: *ipc.Channel, message: ipc.Message) ipc.wire.Error!void {
        const self: *PermissionRelay = @ptrCast(@alignCast(context));
        var arena_state: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const said = try ipc.wire.decode(message.bytes, arena, FromPage);
        const call = message.call orelse return error.Malformed;
        // (An answer of the browser's to a page is no more than "denied": nobody is there who
        // could say more. `Notification.requestPermission`.)
        if (said == .answer and said.answer.state != .denied) return error.Malformed;
        self.answerTo(arena, call, said) catch |err| {
            if (said == .answer) log.warn("a page's answer was not kept: {t}", .{err});
            self.channel.refuse(.permissions, call);
        };
    }

    fn answerTo(self: *PermissionRelay, arena: Allocator, call: ipc.CallId, said: FromPage) Allocator.Error!void {
        const key = said.keyOf();
        // First: the page hears the change that is its own answer before it goes on.
        try self.note(key);
        switch (said) {
            .ask => {},
            .answer => |its| {
                const descriptors = try arena.alloc(types.PermissionDescriptor, its.descriptors.len);
                for (descriptors, its.descriptors) |*descriptor, one| descriptor.* = one.descriptorOf();
                try self.store.answer(key, descriptors, its.state);
            },
        }
        // Told while the store stands still: what changes after this is said after it.
        self.store.stand();
        defer self.store.goOn();
        self.channel.answerWith(.permissions, call, Entries, try self.entriesOf(arena, key));
    }

    fn note(self: *PermissionRelay, key: []const u8) Allocator.Error!void {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        const place = try self.keys.getOrPut(self.allocator, key);
        if (!place.found_existing) place.key_ptr.* = self.allocator.dupe(u8, key) catch |err| {
            self.keys.swapRemoveAt(place.index);
            return err;
        };
    }

    fn entriesOf(self: *PermissionRelay, arena: Allocator, key: []const u8) Allocator.Error!Entries {
        return .{
            .key = key,
            .overrides = try self.store.overrides.entriesOf(arena, key),
            .answered = try self.store.answered.entriesOf(arena, key),
        };
    }

    /// Something was said for `key`, or for all (`BrowserStore.Hearer`: the store stands still).
    fn changed(context: *anyopaque, key: []const u8) void {
        const self: *PermissionRelay = @ptrCast(@alignCast(context));
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        lock(&self.mutex);
        defer unlock(&self.mutex);
        for (self.keys.keys()) |one| {
            if (key.len != 0 and !std.mem.eql(u8, one, key)) continue;
            const entries = self.entriesOf(arena.allocator(), one) catch return;
            _ = self.channel.tell(.permissions, Entries, entries);
        }
    }
};
