//! The storage event across the Browsers of a Profile (lane conc1 B3, GH
//! #208; tmp/plans/conc1-design.md section 10, rulings conc1-20/21).
//!
//! HTML 12.2.1 "broadcast": "3. Let remoteStorages be all Storage objects
//! excluding storage whose type is storage's type, [whose] relevant settings
//! object's origin is same origin with storage's ... 4. For each
//! remoteStorage of remoteStorages: queue a global task on the DOM
//! manipulation task source given remoteStorage's relevant global object to
//! fire an event named storage". All Storage objects of the user agent: a
//! Browser that shares its Profile's local storage (storage.UserAgentStorage
//! `shared`) has other Browsers' Windows among them, each on its own thread.
//!
//! The changing Browser fires at its own Windows as before (the Storage
//! implementation's broadcast) and tells every other Browser of the Profile
//! when its cached area's record is checkpointed (storage.cached_area, GH
//! #413 #413-5b: at the end of the task, in the shared area's apply order),
//! through the storage's hearers: each Browser's `Relay`
//! copies the change and posts it to its own Browser's task sink; there, on
//! the Browser's window thread, `fire` - the Storage implementation's step,
//! installed at process start (no other code names the implementation) -
//! queues the global task on the DOM manipulation task source at each of
//! that Browser's Windows whose storage key is the area's (step 4), as
//! Chromium's StorageArea dispatches to the frames of each renderer that
//! holds the area (third_party/blink/renderer/modules/storage/
//! storage_area.cc, StorageArea::KeyChanged from the browser process's
//! StorageAreaImpl observers).
//! lint-impls: hook for Storage

const std = @import("std");
const Allocator = std.mem.Allocator;
const runtime = @import("runtime");
const storage = @import("storage");
const Hook = @import("hook.zig").Hook;
const invariant = @import("invariant");

const UserAgentStorage = storage.UserAgentStorage;

/// A shared area's change, copied for one other Browser (OWNED).
pub const Change = struct {
    allocator: Allocator,
    key: ?[]u8 = null,
    old_value: ?[]u8 = null,
    new_value: ?[]u8 = null,
    url: []u8 = &.{},
    storage_key: storage.StorageKey,
    /// No storage event: the receiving Browser's cached copy of the area
    /// reloads (UserAgentStorage.Change.reload; GH #413, #413-5b).
    reload: bool = false,
    /// No storage event: a page's process's own writes have been applied
    /// (UserAgentStorage.Change.written; GitHub #691).
    written: u64 = 0,

    fn create(allocator: Allocator, from: *const UserAgentStorage.Change) !*Change {
        const self = try allocator.create(Change);
        errdefer allocator.destroy(self);
        var storage_key = try from.storage_key.clone(allocator);
        errdefer storage_key.deinit();
        self.* = .{ .allocator = allocator, .storage_key = storage_key, .reload = from.reload, .written = from.written };
        errdefer self.freeParts();
        if (from.key) |v| self.key = try allocator.dupe(u8, v);
        if (from.old_value) |v| self.old_value = try allocator.dupe(u8, v);
        if (from.new_value) |v| self.new_value = try allocator.dupe(u8, v);
        self.url = try allocator.dupe(u8, from.url);
        return self;
    }

    /// BORROWED.
    pub fn told(self: *const Change) UserAgentStorage.Change {
        return .{ .key = self.key, .old_value = self.old_value, .new_value = self.new_value, .url = self.url, .storage_key = self.storage_key, .reload = self.reload, .written = self.written };
    }

    fn freeParts(self: *Change) void {
        if (self.key) |v| self.allocator.free(v);
        if (self.old_value) |v| self.allocator.free(v);
        if (self.new_value) |v| self.allocator.free(v);
        self.allocator.free(self.url);
        self.storage_key.deinit();
    }

    fn destroy(self: *Change) void {
        self.freeParts();
        self.allocator.destroy(self);
    }
};

/// The Storage implementation's step: fire the storage event for `change`
/// at `scope`'s Browser's Windows whose storage key is the change's - each
/// by a global task on the DOM manipulation task source (HTML 12.2.1
/// broadcast step 4). On that Browser's window thread; `change` BORROWED.
pub const Fire = *const fn (scope: *runtime.BrowserScope, change: *const Change) void;

var fire_steps: Hook(?Fire) = .init(null);

/// The Storage implementation's `installHooks`, at process start.
pub fn installFire(steps: Fire) void {
    fire_steps.install(steps);
}

/// The Storage implementation's other step, for a storage that a response
/// cleared (Clear Site Data 4.2.5): clear() on the session storage area of
/// `storage_key` in every tab of `scope`'s Browser, with the event at the
/// Windows of each that had something. On that Browser's window thread; the
/// key BORROWED.
pub const ClearSessions = *const fn (scope: *runtime.BrowserScope, storage_key: storage.StorageKey) void;

var clear_steps: Hook(?ClearSessions) = .init(null);

/// The Storage implementation's `installHooks`, at process start.
pub fn installClearSessions(steps: ClearSessions) void {
    clear_steps.install(steps);
}

/// Clear Site Data 4.2.5 step 2, "execute clear()" on each session storage
/// area of `storage_key` that `scope`'s Browser has. Its window thread.
pub fn clearSessions(scope: *runtime.BrowserScope, storage_key: storage.StorageKey) void {
    if (clear_steps.get()) |steps| steps(scope, storage_key);
}

/// Clear Site Data 4.2.5 step 1, "execute clear()" on the local storage area
/// of `storage_key` in `user_agent_storage`, and the storage event at every
/// Window of the key: `here` is the Browser whose window thread this is, whose
/// Windows and whose copy of the area know of it before this returns; the
/// others of its Profile by a task each (`Relay`). A Browser with a storage of
/// its own calls this on its window thread, a Profile's storage is cleared on
/// any (`here` null: on none of theirs).
///
/// In a page's process the browser's has cleared the area by now, and said so before it said
/// what had it cleared: that is what `here` has yet to hear.
pub fn clearLocal(user_agent_storage: *UserAgentStorage, storage_key: storage.StorageKey, here: ?*runtime.BrowserScope) void {
    if (user_agent_storage.away != null) {
        if (here) |scope| if (scope.existing(Relay)) |relay| relay.catchUp();
        return;
    }
    const own = if (here) |scope| if (scope.existing(Relay)) |relay| &relay.hearer else null else null;
    const cleared = user_agent_storage.clearLocalArea(storage_key, own) catch |err| {
        std.log.scoped(.storage).err("a local storage area could not be cleared ({s})", .{@errorName(err)});
        return;
    };
    if (!cleared) return;
    const change: Change = .{ .allocator = user_agent_storage.allocator, .storage_key = storage_key };
    if (here) |scope| if (fire_steps.get()) |steps| steps(scope, &change);
}

/// `scope`'s Browser, whose window thread this is, knows from here on of all that others have
/// changed of its local storage until now, before its task for that has run.
pub fn hearNow(scope: *runtime.BrowserScope) void {
    if (scope.existing(Relay)) |relay| relay.catchUp();
}

// ============================================================================
// A host that looks into web storage (CDP's DOMStorage domain; GitHub #714)
// ============================================================================

pub const Kind = @import("html_core").web_storage.StorageType;
pub const StorageKey = storage.StorageKey;

/// A change of a storage area that a Browser's pages have, whoever made it.
pub const Heard = struct {
    kind: Kind,
    /// The tab whose session storage it is. A local storage is every tab's.
    tab: u64 = 0,
    storage_key: storage.StorageKey,
    /// Null, and both values: every item went.
    key: ?[]const u8 = null,
    old_value: ?[]const u8 = null,
    new_value: ?[]const u8 = null,
};

/// `heard` runs in the write, on the Browser's window thread: it runs no script and writes
/// nothing. What it is told is BORROWED.
pub const Listener = struct {
    context: *anyopaque,
    heard: *const fn (context: *anyopaque, change: *const Heard) void,
};

/// A Browser's listeners, a supplement of its scope. Its window thread's.
pub const Listeners = struct {
    pub const scope_slot: runtime.BrowserScope.Slot = .storage_listeners;

    allocator: Allocator,
    items: std.ArrayListUnmanaged(Listener) = .empty,

    pub fn init(allocator: Allocator) Listeners {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Listeners) void {
        self.items.deinit(self.allocator);
    }

    pub fn add(self: *Listeners, listener: Listener) Allocator.Error!void {
        try self.items.append(self.allocator, listener);
    }

    pub fn remove(self: *Listeners, context: *anyopaque) void {
        for (self.items.items, 0..) |listener, i| if (listener.context == context) {
            _ = self.items.orderedRemove(i);
            return;
        };
    }
};

/// The Storage implementation's: `change` is `scope`'s listeners' to hear.
pub fn tell(scope: *runtime.BrowserScope, change: Heard) void {
    const listeners = scope.existing(Listeners) orelse return;
    for (listeners.items.items) |listener| listener.heard(listener.context, &change);
}

pub const Write = union(enum) {
    set: struct { key: []const u8, value: []const u8 },
    remove: []const u8,
    clear,
};

pub const WriteError = error{ QuotaExceededError, SecurityError, OutOfMemory };

/// The Storage implementation's step for `write`.
pub const WriteFor = *const fn (window: *runtime.Instance, kind: Kind, change: Write) WriteError!void;

var write_steps: Hook(?WriteFor) = .init(null);

/// The Storage implementation's `installHooks`, at process start.
pub fn installWrite(steps: WriteFor) void {
    write_steps.install(steps);
}

/// The user's change of `window`'s storage area, made by a host and by no document: every
/// Window that has the area hears of it (the storage event), `window` among them. In
/// `window`'s realm.
pub fn write(window: *runtime.Instance, kind: Kind, change: Write) WriteError!void {
    const steps = write_steps.get() orelse return error.SecurityError;
    return steps(window, kind, change);
}

/// One Browser's hearer of its Profile's shared local storage: a supplement
/// of the Browser's scope (renderer-owned), hearing from `hearIn` until its
/// Browser's end.
pub const Relay = struct {
    /// Thread-safe: a copy is made on the changing Browser's thread and
    /// freed on this one's.
    allocator: Allocator,
    /// The storage heard, while it is.
    heard: ?*UserAgentStorage = null,
    /// This Browser's scope and its window thread's task sink (retained).
    scope: ?*runtime.BrowserScope = null,
    sink: ?*runtime.TaskSink = null,
    hearer: UserAgentStorage.Hearer = .{ .context = undefined, .changed = &changed },
    mutex: std.Io.Mutex = .init,
    /// Under `mutex`: what was heard and the window thread has not been told of yet, in the
    /// order heard. The first has a task there. Each OWNED.
    coming: std.ArrayListUnmanaged(*Change) = .empty,

    pub fn init(allocator: Allocator) Relay {
        return .{ .allocator = allocator };
    }

    /// Browser.init's, for a Browser made with a Profile: `user_agent_storage`
    /// (its Profile's, shared) tells this Browser, through `sink` - its
    /// window thread's - of every change another Browser makes.
    pub fn hearIn(self: *Relay, user_agent_storage: *UserAgentStorage, scope: *runtime.BrowserScope, sink: *runtime.TaskSink) void {
        invariant.assert(self.heard == null, @src());
        self.scope = scope;
        self.sink = sink.retain();
        self.hearer.context = self;
        self.heard = user_agent_storage;
        user_agent_storage.hear(&self.hearer);
    }

    /// Stop hearing: Browser.deinit's, before its event loop and its sink
    /// end. Once it returns no change reaches this Browser.
    pub fn stop(self: *Relay) void {
        if (self.heard) |heard| heard.stopHearing(&self.hearer);
        self.heard = null;
        if (self.sink) |sink| sink.release();
        self.sink = null;
    }

    pub fn deinit(self: *Relay) void {
        self.stop();
        for (self.coming.items) |change| change.destroy();
        self.coming.deinit(self.allocator);
    }

    /// The hearer's hook, on the changing Browser's thread: a copy of the
    /// change, for this Browser's window thread, which has a task for it.
    fn changed(context: *anyopaque, change: *const UserAgentStorage.Change) void {
        const self: *Relay = @ptrCast(@alignCast(context));
        const sink = self.sink orelse return;
        const copy = Change.create(self.allocator, change) catch return;
        const is_first = is_first: {
            std.Io.Threaded.mutexLockUncancelable(&self.mutex);
            defer std.Io.Threaded.mutexUnlock(&self.mutex);
            self.coming.append(self.allocator, copy) catch return copy.destroy();
            break :is_first self.coming.items.len == 1;
        };
        if (is_first) _ = sink.post(.{ .run = run, .drop = drop, .data = self, .source = .dom_manipulation });
    }

    fn run(data: ?*anyopaque) void {
        const self: *Relay = @ptrCast(@alignCast(data.?));
        self.catchUp();
    }

    /// (The loop ends, and the Browser's scope, which has this, after it.)
    fn drop(_: ?*anyopaque) void {}

    /// This Browser's window thread, on which this runs, knows now of all that was heard, each
    /// once and in its order.
    pub fn catchUp(self: *Relay) void {
        var coming = coming: {
            std.Io.Threaded.mutexLockUncancelable(&self.mutex);
            defer std.Io.Threaded.mutexUnlock(&self.mutex);
            defer self.coming = .empty;
            break :coming self.coming;
        };
        defer coming.deinit(self.allocator);
        for (coming.items) |change| {
            defer change.destroy();
            if (self.scope) |scope| if (fire_steps.get()) |steps| steps(scope, change);
        }
    }
};

/// `window` shows a document from now on. In a page's process the browser's says what the pages
/// of other processes write to its local storage, whether its script reads that or not
/// (storage.LocalStorageChannel.hear); in one process every Browser hears every area. On its
/// Browser's window thread.
pub fn hearFor(window: *runtime.Instance) void {
    const scope = window.ctx.browser_scope orelse return;
    const areas = scope.existing(UserAgentStorage) orelse return;
    const away = areas.away orelse return;
    const key = (@import("global_settings.zig").storageKeyOf(window) catch return) orelse return;
    // (No memory for it: its windows hear nothing of the others'.)
    away.hear(key) catch {};
}

/// `realm`'s Browser's own hearer of its Profile's shared storage (its
/// Relay's), or null: its cached areas' (storage.CachedAreas.bind), whose
/// checkpoints tell every hearer but it (GH #413, #413-5b).
pub fn ownHearerOf(realm: runtime.Context) ?*const UserAgentStorage.Hearer {
    const scope = realm.browserScope() orelse return null;
    const relay = scope.existing(Relay) orelse return null;
    return &relay.hearer;
}
