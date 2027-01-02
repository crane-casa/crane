//! One Browser's permission values and weak status subscriptions. Window
//! and worker threads reach it through BrowserScope. Delivery follows
//! dom/cookie_change_listeners.zig: retain the receiving TaskSink, copy only
//! values, and check the registration's slab generation on the target thread.
const std = @import("std");
const runtime = @import("runtime");
const types = @import("types.zig");
const query = @import("query.zig");
const OverrideStore = @import("override_store.zig").OverrideStore;
const ChangeBatch = @import("change_batch.zig").ChangeBatch;
const PermissionChannel = @import("away.zig").PermissionChannel;

pub const BrowserStore = struct {
    /// A Browser's permission values are its Profile's when the Browser
    /// shares one (runtime.BrowserScope.ScopeOwner; lane conc1 B4): a
    /// permission's state is the user agent's (Permissions 3), and every
    /// Browser's PermissionStatus objects hear a change. A realm's
    /// subscriptions leave at its global's end (`unlistenRealm`).
    pub const scope_owner = .profile;

    allocator: std.mem.Allocator,
    mutex: std.Io.Mutex = .init,
    /// What a client that drives the browser has set (Permissions B).
    overrides: OverrideStore,
    /// The permission store entries of the origins themselves (Permissions 5.2
    /// steps 6-7): what the browser has answered to a page that asked. A client's
    /// word goes before one, and when the client takes its word back the entry
    /// stands.
    answered: OverrideStore,
    entries: std.ArrayListUnmanaged(Entry) = .empty,
    /// Under `mutex`: who says to the pages of other processes what changes (away.zig).
    hearers: ?*Hearer = null,
    /// In a page's process: this is a copy of what the browser's has for the keys that were
    /// asked for (away.zig; GitHub #691). Set before anything reads it. BORROWED.
    away: ?@import("ipc").Only(*PermissionChannel) = null,
    /// There, under `mutex`: whose the tasks of `replace` are (`gather`). A share of it.
    gathering: ?*ChangeBatch = null,

    /// Told, with the store standing still (`stand`), of the permission key for which something
    /// has been said; an empty one (OverrideStore.everywhere): for all.
    pub const Hearer = struct {
        context: *anyopaque,
        changed: *const fn (context: *anyopaque, key: []const u8) void,
        next: ?*Hearer = null,
    };

    pub const Deliver = *const fn (*runtime.Instance, types.PermissionState) void;
    const Entry = struct {
        listener: *runtime.Instance,
        generation: u64,
        /// The listener's realm, recorded on its own thread when it
        /// listened: compared (`listenersIn`), never dereferenced - an
        /// entry of another thread's realm is never read through.
        realm: runtime.Context,
        thread: std.Thread.Id,
        sink: ?*runtime.TaskSink,
        deliver: Deliver,
        key: []u8,
        descriptor: types.PermissionDescriptor,
        /// The state the listener has without an override - the one it was
        /// given when it listened - which a reset of the overrides returns
        /// it to (`resetOverrides`).
        fallback: types.PermissionState,
    };

    pub fn init(allocator: std.mem.Allocator) BrowserStore {
        return .{ .allocator = allocator, .overrides = .init(allocator), .answered = .init(allocator) };
    }

    pub fn deinit(self: *BrowserStore) void {
        if (self.gathering) |batch| batch.release();
        // BrowserScope ends after all of its realms and task sinks.
        for (self.entries.items) |entry| self.freeEntry(entry);
        self.entries.deinit(self.allocator);
        self.overrides.deinit();
        self.answered.deinit();
    }

    fn freeEntry(self: *BrowserStore, entry: Entry) void {
        self.allocator.free(entry.key);
        if (entry.sink) |sink| sink.release();
    }

    /// Nothing is said for anybody until `goOn`.
    pub fn stand(self: *BrowserStore) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
    }

    pub fn goOn(self: *BrowserStore) void {
        std.Io.Threaded.mutexUnlock(&self.mutex);
    }

    pub fn hear(self: *BrowserStore, hearer: *Hearer) void {
        self.stand();
        defer self.goOn();
        hearer.next = self.hearers;
        self.hearers = hearer;
    }

    /// Once this returns `hearer` is told of nothing more.
    pub fn stopHearing(self: *BrowserStore, hearer: *Hearer) void {
        self.stand();
        defer self.goOn();
        var link = &self.hearers;
        while (link.*) |one| : (link = &one.next) if (one == hearer) {
            link.* = one.next;
            return;
        };
    }

    /// Under the lock.
    fn sayChanged(self: *BrowserStore, keys: OverrideStore.Keys) void {
        var next = self.hearers;
        while (next) |hearer| : (next = hearer.next) {
            hearer.changed(hearer.context, keys.origin);
            if (!std.mem.eql(u8, keys.origin, keys.sites)) hearer.changed(hearer.context, keys.sites);
        }
    }

    /// In a page's process: the tasks by which the listeners hear of what the browser's says,
    /// until `gathered`. The caller owns the returned batch share, as `set`'s.
    pub fn gather(self: *BrowserStore) std.mem.Allocator.Error!*ChangeBatch {
        const batch = try ChangeBatch.create(self.allocator);
        self.stand();
        defer self.goOn();
        if (self.gathering) |old| old.release();
        self.gathering = batch.retain();
        return batch;
    }

    pub fn gathered(self: *BrowserStore) void {
        self.stand();
        defer self.goOn();
        if (self.gathering) |batch| batch.release();
        self.gathering = null;
    }

    /// In a page's process: what the browser's has for `key`, and for all, is this now. The
    /// listeners whose state that changes hear of it.
    pub fn replace(self: *BrowserStore, key: []const u8, overrides: []const OverrideStore.Entry, answered: []const OverrideStore.Entry) void {
        const own = ChangeBatch.create(self.allocator) catch return;
        defer own.release();
        var local: std.ArrayListUnmanaged(*Delivery) = .empty;
        defer local.deinit(self.allocator);
        {
            self.stand();
            defer self.goOn();
            const batch = self.gathering orelse own;
            const before = self.allocator.alloc(types.PermissionState, self.entries.items.len) catch return;
            defer self.allocator.free(before);
            for (self.entries.items, before) |entry, *state| state.* = self.stateFor(entry);
            self.overrides.replace(key, overrides);
            self.answered.replace(key, answered);
            for (self.entries.items, before) |entry, state| {
                const now = self.stateFor(entry);
                if (now != state) self.post(entry, now, batch, &local);
            }
        }
        for (local.items) |delivery| Delivery.run(delivery);
    }

    /// Under the lock.
    fn stateFor(self: *BrowserStore, entry: Entry) types.PermissionState {
        return query.resultState(entry.descriptor, self.said(entry.key, entry.descriptor) orelse entry.fallback);
    }

    /// Register and read the initial state under one lock: a worker cannot
    /// change the override between the query's state read and subscription.
    pub fn listen(self: *BrowserStore, listener: *runtime.Instance, key: []const u8, descriptor: types.PermissionDescriptor, fallback: types.PermissionState, deliver: Deliver) std.mem.Allocator.Error!types.PermissionState {
        const owned_key = try self.allocator.dupe(u8, key);
        errdefer self.allocator.free(owned_key);
        return try self.listenOwned(listener, owned_key, self.allocator, descriptor, fallback, deliver);
    }

    /// Consume the caller's key only on successful registration. Every Entry
    /// belongs to the store allocator: move matching allocations, otherwise
    /// copy privately and release the incoming allocation only after append.
    /// On failure the caller still owns its original bytes. No allocator or
    /// pointer to a caller's ownership slot is retained in the registration.
    pub fn listenOwned(self: *BrowserStore, listener: *runtime.Instance, key: []u8, key_allocator: std.mem.Allocator, descriptor: types.PermissionDescriptor, fallback: types.PermissionState, deliver: Deliver) std.mem.Allocator.Error!types.PermissionState {
        const same_allocator = key_allocator.ptr == self.allocator.ptr and key_allocator.vtable == self.allocator.vtable;
        const owned_key = if (same_allocator) key else try self.allocator.dupe(u8, key);
        errdefer if (!same_allocator) self.allocator.free(owned_key);
        const sink = if (listener.ctx.task_sink) |s| s.retain() else null;
        errdefer if (sink) |s| s.release();
        if (self.away) |away| away.need(self, key);
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        const state = query.resultState(descriptor, self.said(key, descriptor) orelse fallback);
        try self.entries.append(self.allocator, .{
            .listener = listener,
            .generation = runtime.SlabAllocator.generationOf(listener),
            .realm = listener.ctx,
            .thread = std.Thread.getCurrentId(),
            .sink = sink,
            .deliver = deliver,
            .key = owned_key,
            .descriptor = descriptor,
            .fallback = fallback,
        });
        if (!same_allocator) key_allocator.free(key);
        return state;
    }

    /// `listener`, which is registered, hears that its permission is `state` in a task of its own, as of a change that is made now. False: it has no loop for
    /// that, or there is no memory.
    pub fn tellLater(self: *BrowserStore, listener: *runtime.Instance, state: types.PermissionState) bool {
        const batch = ChangeBatch.create(self.allocator) catch return false;
        defer batch.release();
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        for (self.entries.items) |entry| {
            if (entry.listener != listener) continue;
            const sink = entry.sink orelse return false;
            const delivery = Delivery.create(self, entry, state, batch) catch return false;
            _ = sink.post(.{ .run = Delivery.run, .drop = Delivery.drop, .data = delivery, .source = .permissions });
            return true;
        }
        return false;
    }

    /// `realm`'s global ends (PermissionStatus's teardown step, on its own
    /// thread): every subscription of the realm leaves now, its sink
    /// released - not when each status is torn down. A Profile's store
    /// outlives the realm's Browser (lane conc1 B4), and an entry left would
    /// keep the Browser's sink and be compared with a realm address its heap
    /// may reuse.
    pub fn unlistenRealm(self: *BrowserStore, realm: runtime.Context) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        var i: usize = 0;
        while (i < self.entries.items.len) {
            if (self.entries.items[i].realm != realm) {
                i += 1;
                continue;
            }
            self.freeEntry(self.entries.swapRemove(i));
        }
        if (self.entries.items.len == 0) self.entries.clearAndFree(self.allocator);
    }

    pub fn unlisten(self: *BrowserStore, listener: *runtime.Instance) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        var i: usize = 0;
        while (i < self.entries.items.len) {
            if (self.entries.items[i].listener != listener) {
                i += 1;
                continue;
            }
            self.freeEntry(self.entries.swapRemove(i));
        }
        if (self.entries.items.len == 0) self.entries.clearAndFree(self.allocator);
    }

    /// A status registered here, as `listenersIn` gives it: its slab
    /// generation says whether the slot is still that status.
    pub const Listener = struct { instance: *runtime.Instance, generation: u64 };

    /// The statuses registered from `realm`, OWNED by the caller (free with
    /// `allocator`). Read under the lock; the caller - on `realm`'s own
    /// thread - checks each generation before reading a status, since one
    /// may be torn down between this read and that.
    pub fn listenersIn(self: *BrowserStore, realm: runtime.Context, allocator: std.mem.Allocator) std.mem.Allocator.Error![]Listener {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        var found: std.ArrayListUnmanaged(Listener) = .empty;
        errdefer found.deinit(allocator);
        for (self.entries.items) |entry| {
            if (entry.realm != realm) continue;
            try found.append(allocator, .{ .instance = entry.listener, .generation = entry.generation });
        }
        return found.toOwnedSlice(allocator);
    }

    /// What has been said of the permission: by a client, else by the browser
    /// itself; null where nobody has said anything. Any thread, `mutex` not held: in a page's
    /// process the first question for `key` waits for the browser's answer, which is kept under it.
    pub fn get(self: *BrowserStore, key: []const u8, descriptor: types.PermissionDescriptor) ?types.PermissionState {
        if (self.away) |away| away.need(self, key);
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        return self.said(key, descriptor);
    }

    fn said(self: *BrowserStore, key: []const u8, descriptor: types.PermissionDescriptor) ?types.PermissionState {
        return self.overrides.get(key, descriptor) orelse self.answered.get(key, descriptor);
    }

    /// Give `entry`'s listener `state` on its own thread: a task on its sink,
    /// or - an engine host without a loop, on this thread - `local`, run by
    /// the caller once the subscription lock is released. Under the lock.
    fn post(self: *BrowserStore, entry: Entry, state: types.PermissionState, batch: *ChangeBatch, local: *std.ArrayListUnmanaged(*Delivery)) void {
        const delivery = Delivery.create(self, entry, state, batch) catch return;
        if (entry.sink) |sink| {
            // post owns the record even when it immediately drops it.
            // Drop releases bytes/counts only, never this mutex.
            _ = sink.post(.{ .run = Delivery.run, .drop = Delivery.drop, .data = delivery, .source = .permissions });
        } else if (entry.thread == std.Thread.getCurrentId()) {
            local.append(self.allocator, delivery) catch Delivery.drop(delivery);
        } else {
            Delivery.drop(delivery);
        }
    }

    fn isListening(self: *BrowserStore, listener: *runtime.Instance, generation: u64) bool {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        for (self.entries.items) |entry| {
            if (entry.listener == listener and entry.generation == generation) return true;
        }
        return false;
    }

    /// Permissions B "set a permission", steps 4-7, for the permission key `key`, or for
    /// every one (OverrideStore.everywhere). Every matching status
    /// receives its update on its own thread. The caller owns the returned
    /// batch share, and waits for isDone before completing its command.
    pub fn set(self: *BrowserStore, key: []const u8, descriptor: types.PermissionDescriptor, state: types.PermissionState) std.mem.Allocator.Error!*ChangeBatch {
        return self.setEach(.{ .origin = key, .sites = key }, &.{descriptor}, state);
    }

    /// `set` for each of `descriptors` at once: where they are the names of one permission
    /// nobody finds two states of it.
    pub fn setEach(self: *BrowserStore, keys: OverrideStore.Keys, descriptors: []const types.PermissionDescriptor, state: types.PermissionState) std.mem.Allocator.Error!*ChangeBatch {
        return self.setIn(&self.overrides, keys, descriptors, state);
    }

    /// The browser's own answer to a page that asked for the permission that `descriptors`
    /// name (Permissions 5.2 step 7, "set a permission store entry"): the statuses hear of
    /// it as `set`'s do. A page's process waits here for the browser's, which has it for all.
    pub fn answer(self: *BrowserStore, key: []const u8, descriptors: []const types.PermissionDescriptor, state: types.PermissionState) std.mem.Allocator.Error!void {
        if (self.away) |away| return away.answer(self, key, descriptors, state);
        (try self.setIn(&self.answered, .{ .origin = key, .sites = key }, descriptors, state)).release();
    }

    fn setIn(self: *BrowserStore, store: *OverrideStore, keys: OverrideStore.Keys, descriptors: []const types.PermissionDescriptor, state: types.PermissionState) std.mem.Allocator.Error!*ChangeBatch {
        const batch = try ChangeBatch.create(self.allocator);
        errdefer batch.release();
        var local: std.ArrayListUnmanaged(*Delivery) = .empty;
        defer local.deinit(self.allocator);
        {
            std.Io.Threaded.mutexLockUncancelable(&self.mutex);
            defer std.Io.Threaded.mutexUnlock(&self.mutex);
            for (descriptors) |descriptor| for (OverrideStore.partsOf(descriptor.name)) |name| {
                _ = try store.set(keys.of(descriptor.name), .{ .name = name, .extra = descriptor.extra }, state);
            };
            for (descriptors) |descriptor| self.tell(keys, descriptor.name, batch, &local);
            self.sayChanged(keys);
        }
        for (local.items) |delivery| Delivery.run(delivery);
        return batch;
    }

    /// `granted` are granted for `keys` and every other permission denied (CDP
    /// Browser.grantPermissions). The caller owns the returned batch share, as `set`'s.
    pub fn grantAlone(self: *BrowserStore, keys: OverrideStore.Keys, granted: []const types.PermissionDescriptor) std.mem.Allocator.Error!*ChangeBatch {
        const batch = try ChangeBatch.create(self.allocator);
        errdefer batch.release();
        var local: std.ArrayListUnmanaged(*Delivery) = .empty;
        defer local.deinit(self.allocator);
        {
            std.Io.Threaded.mutexLockUncancelable(&self.mutex);
            defer std.Io.Threaded.mutexUnlock(&self.mutex);
            try self.overrides.grantAlone(keys, granted);
            self.tell(keys, null, batch, &local);
            self.sayChanged(keys);
        }
        for (local.items) |delivery| Delivery.run(delivery);
        return batch;
    }

    /// The listeners of `keys` - of every key, for OverrideStore.everywhere - hear the
    /// state that the overrides give `name` (null: each permission) now. Under the lock.
    fn tell(self: *BrowserStore, keys: OverrideStore.Keys, name: ?types.PermissionName, batch: *ChangeBatch, local: *std.ArrayListUnmanaged(*Delivery)) void {
        for (self.entries.items) |*entry| {
            if (name) |one| if (!share(entry.descriptor.name, one)) continue;
            const key = keys.of(entry.descriptor.name);
            if (key.len != 0 and !std.mem.eql(u8, entry.key, key)) continue;
            const now = self.said(entry.key, entry.descriptor) orelse continue;
            const next = query.resultState(entry.descriptor, now);
            // A queued update can be skipped by an inactive document.
            // Only the target knows its actual state; it compares that
            // state when this task runs, including repeated overrides.
            self.post(entry.*, next, batch, local);
        }
    }

    /// Whether a change of `changed` can be one of `name`: they stand for a
    /// permission that is the same.
    fn share(name: types.PermissionName, changed: types.PermissionName) bool {
        for (OverrideStore.partsOf(name)) |one| if (std.mem.indexOfScalar(types.PermissionName, OverrideStore.partsOf(changed), one) != null) return true;
        return false;
    }

    /// Drop every automation override, and tell each listener whose state
    /// that changes its state without one. The automation's reset between
    /// tests: wptrunner's Chrome executor sends CDP Browser.resetPermissions
    /// before every test (ChromeDriverTestharnessProtocolPart.
    /// reset_browser_state), which Chromium implements as
    /// PermissionControllerImpl::ResetPermissionOverrides - the overrides
    /// replaced by none, then NotifyChangedSubscriptions for every
    /// subscription whose status they changed. The caller owns the returned
    /// batch share, as `set`'s.
    pub fn resetOverrides(self: *BrowserStore) std.mem.Allocator.Error!*ChangeBatch {
        const batch = try ChangeBatch.create(self.allocator);
        errdefer batch.release();
        var local: std.ArrayListUnmanaged(*Delivery) = .empty;
        defer local.deinit(self.allocator);
        {
            std.Io.Threaded.mutexLockUncancelable(&self.mutex);
            defer std.Io.Threaded.mutexUnlock(&self.mutex);
            for (self.entries.items) |entry| {
                const overridden = self.overrides.get(entry.key, entry.descriptor) orelse continue;
                const before = query.resultState(entry.descriptor, overridden);
                const after = query.resultState(entry.descriptor, self.answered.get(entry.key, entry.descriptor) orelse entry.fallback);
                if (before == after) continue;
                self.post(entry, after, batch, &local);
            }
            self.overrides.clear();
            self.sayChanged(.{});
        }
        for (local.items) |delivery| Delivery.run(delivery);
        return batch;
    }
};

const Delivery = struct {
    allocator: std.mem.Allocator,
    // The Browser's supplement outlives every one of its queues.
    store: *BrowserStore,
    listener: *runtime.Instance,
    generation: u64,
    deliver: BrowserStore.Deliver,
    state: types.PermissionState,
    batch: *ChangeBatch,

    fn create(store: *BrowserStore, entry: BrowserStore.Entry, state: types.PermissionState, batch: *ChangeBatch) !*Delivery {
        const self = try store.allocator.create(Delivery);
        self.* = .{
            .allocator = store.allocator,
            .store = store,
            .listener = entry.listener,
            .generation = entry.generation,
            .deliver = entry.deliver,
            .state = state,
            .batch = batch,
        };
        batch.startTask();
        return self;
    }

    fn finish(self: *Delivery) void {
        // runtime/task_sink.zig guarantees exactly one run OR drop for each
        // accepted record (including a post rejected by a closed sink).
        // The batch asserts its remaining count before giving back this share.
        const batch = self.batch;
        self.allocator.destroy(self);
        batch.finishTask();
    }

    fn run(data: ?*anyopaque) void {
        const self: *Delivery = @ptrCast(@alignCast(data.?));
        defer self.finish();
        if (!self.store.isListening(self.listener, self.generation)) return;
        if (runtime.SlabAllocator.generationOf(self.listener) != self.generation) return;
        self.deliver(self.listener, self.state);
    }

    fn drop(data: ?*anyopaque) void {
        // Any thread: bytes and atomic counts only, no realm access.
        const self: *Delivery = @ptrCast(@alignCast(data.?));
        self.finish();
    }
};
