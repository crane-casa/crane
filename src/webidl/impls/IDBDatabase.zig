//! Implementation for IDBDatabase interface
//!
//! Connects WebIDL interface to IndexedDB backend at src/storage/indexeddb/database.zig
//!
//! Spec: https://w3c.github.io/IndexedDB/#idbdatabase
//!
//! IDBDatabase represents a connection to a database. It provides methods to:
//! - Create and delete object stores
//! - Create transactions for reading/writing data
//! - Close the database connection

const std = @import("std");
const webidl = @import("webidl");
const engine = @import("engine");
const dom = @import("dom");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const IDBDatabaseInterface = interfaces.IDBDatabase;

// Backend imports
const storage = @import("storage");
const BackendDatabase = storage.indexeddb.IDBDatabase;
const BackendTransactionMode = storage.indexeddb.IDBTransactionMode;

pub const State = IDBDatabaseInterface.State;

pub const ImplError = error{
    InvalidState,
    OutOfMemory,
    NotFound,
    ConstraintError,
    InvalidAccessError,
    TransactionInactiveError,
};

/// Internal state for IDBDatabase
///
/// Stores the backend database instance and event handlers.
/// Note: EventHandler is already `?*const fn(...)`, so we don't wrap in another optional
pub const InternalState = struct {
    allocator: std.mem.Allocator,

    /// Backend database
    database: *BackendDatabase,
    upgrade_transaction: ?*runtime.Instance = null,
    factory: ?*runtime.Instance = null,
    factory_generation: u64 = 0,
    /// The server closed the connection by force: close is fired once what
    /// ran in it has told its end (`closeEventWhenDone`).
    owes_close_event: bool = false,
    /// close has not been fired yet, though it may be on its way.
    hears_close: bool = false,
    /// Kept for what it listens for (`syncKept`).
    keep: dom.same_object.Pin = .{},

    /// Event handlers (EventHandler = ?*const fn, so null = no handler)
    onabort: typedefs.EventHandler,
    onclose: typedefs.EventHandler,
    onerror: typedefs.EventHandler,
    onversionchange: typedefs.EventHandler,

    pub fn deinit(self: *InternalState, allocator: std.mem.Allocator) void {
        self.database.releaseHeapOwnership();
        allocator.destroy(self);
    }
};

/// Initialize instance (creates the instance)
pub fn init(
    allocator: std.mem.Allocator,
    comptime StateType: type,
    vtable: *const runtime.VTable,
    ctx: runtime.Context,
) !*runtime.Instance {
    const instance = try interfaces.EventTarget.initWithState(allocator, StateType, vtable, ctx);
    errdefer runtime.Instance.deinit(instance);

    const state = instance.getState(StateType);

    state.own._internal = null;
    // `listenersChanged`. It allocates nothing for an object whose chain ran
    // EventTarget's steps.
    try dom.event_listener_changes.watch(instance);
    const internal = try allocator.create(InternalState);
    errdefer allocator.destroy(internal);
    const database = try allocator.create(BackendDatabase);
    database.* = BackendDatabase.init(allocator, "unnamed", 1);
    internal.* = .{ .allocator = allocator, .database = database, .onabort = null, .onclose = null, .onerror = null, .onversionchange = null };
    state.own._internal = internal;

    return instance;
}

/// Deinitialize instance
pub fn deinit(instance: *runtime.Instance) void {
    const state = instance.getState(State);
    if (state.own._internal) |internal| {
        // The connection's object is gone (collected, or its realm ended): it
        // hears no versionchange again, and the Browser's server closes it
        // once its transactions finish (ED 5.2; agent end).
        internal.database.version_change_hook = null;
        internal.database.closePending();
        engine.forgetTracedChild(instance, .{ .name = "idb.factory" });
        engine.forgetTracedChild(instance, .{ .name = "idb.upgrade" });
        internal.deinit(internal.allocator);
        state.own._internal = null;
    }
    interfaces.EventTarget.deinit(instance);
}

/// Getter for name
///
/// Returns the name of the database.
/// Note: Returns owned DOMString - interface layer will free after V8 conversion.
pub fn get_name(instance: *runtime.Instance) anyerror!runtime.DOMString {
    const state = instance.getState(State);
    const internal = state.own._internal orelse return error.InvalidState;
    return try runtime.DOMString.initDupe(instance.ctx.allocator, internal.database.name);
}

/// Getter for version
///
/// Returns the version of the database.
pub fn get_version(instance: *runtime.Instance) anyerror!u64 {
    const state = instance.getState(State);
    const internal = state.own._internal orelse return error.InvalidState;
    return internal.database.version;
}

/// Getter for objectStoreNames
///
/// Returns a DOMStringList of object store names.
pub fn get_objectStoreNames(instance: *runtime.Instance) anyerror!*runtime.Instance {
    const state = instance.getState(State);
    const internal = state.own._internal orelse return error.InvalidState;

    // Create a sorted name list steps 1-2: fresh, copied snapshot every call.
    const names = try internal.database.objectStoreNames();
    defer internal.allocator.free(names);
    return dom.string_lists.create(instance.ctx, names);
}

/// Operation: transaction
///
/// Creates a new transaction on the database.
///
/// Spec: https://w3c.github.io/IndexedDB/#dom-idbdatabase-transaction
pub fn call_transaction(instance: *runtime.Instance, storeNames: typedefs.DOMStringOrSequenceOfDOMString, mode: webidl.Opt(enums.IDBTransactionMode), options: webidl.Opt(dictionaries.IDBTransactionOptions)) anyerror!*runtime.Instance {
    const allocator = instance.ctx.allocator;
    // storeNames is (DOMString or sequence<DOMString>), converted by the
    // binding before the method's steps (WebIDL 3.2.25: an Object with
    // @@iterator - an Array, a DOMStringList - is the sequence). The names
    // are borrowed for the call.
    const one_name = [_]runtime.DOMString{if (storeNames == .domstring) storeNames.domstring else runtime.DOMString.empty};
    const names: []const runtime.DOMString = switch (storeNames) {
        .domstring => &one_name,
        .domstring_sequence => |sequence| sequence,
    };
    const internal = instance.getState(State).own._internal orelse return error.InvalidStateError;
    // Steps 1-2: live upgrade and close-pending checks.
    if (internal.database.version_change_transaction != null or internal.database.closed) return error.InvalidStateError;
    var scope: std.ArrayList([]const u8) = .empty;
    defer scope.deinit(allocator);
    // Step 3: the set of unique names, borrowed from the converted argument.
    for (names) |entry| {
        const name = entry.asSlice();
        var duplicate = false;
        for (scope.items) |existing| if (std.mem.eql(u8, existing, name)) {
            duplicate = true;
            break;
        };
        if (!duplicate) try scope.append(allocator, name);
    }
    // Steps 4-6: missing name, empty scope, then invalid versionchange mode.
    if (!internal.database.hasObjectStores(scope.items)) return error.NotFoundError;
    if (scope.items.len == 0) return error.InvalidAccessError;
    const backend_mode: BackendTransactionMode = switch (if (mode.wasPassed()) mode.value else ._readonly_) {
        ._readonly_ => .readonly,
        ._readwrite_ => .readwrite,
        ._versionchange_ => return error.TypeError,
    };
    const durability: storage.indexeddb.IDBTransactionDurability = switch (if (options.wasPassed()) options.value.durability orelse ._default_ else ._default_) {
        ._default_ => .default,
        ._strict_ => .strict,
        ._relaxed_ => .relaxed,
    };
    // Steps 7-9: backend owns its scope snapshot; the owner hook transfers it.
    const transaction = try internal.database.transaction(scope.items, backend_mode, .{ .durability = durability });
    errdefer {
        transaction.deinit();
        allocator.destroy(transaction);
    }
    const wrapper = try interfaces.IDBTransaction.init(allocator, instance.ctx);
    errdefer runtime.Instance.deinit(wrapper);
    try dom.indexeddb.attachTransaction(wrapper, transaction, instance);
    return wrapper;
}

/// Operation: createObjectStore
///
/// Creates a new object store in the database.
///
/// Spec: https://w3c.github.io/IndexedDB/#dom-idbdatabase-createobjectstore
///
/// Note: Can only be called during a versionchange transaction.
pub fn call_createObjectStore(instance: *runtime.Instance, name: runtime.DOMString, options: webidl.Opt(dictionaries.IDBObjectStoreParameters)) anyerror!*runtime.Instance {
    // Convert the dictionary's nullable string/sequence union before running
    // the method. Native 4.4 steps 1-8 then apply validation in spec order.
    const converted = if (options.wasPassed()) options.value else dictionaries.IDBObjectStoreParameters{};
    var path: ?dom.indexeddb_keys.Path = if (converted.keyPath) |key_path| try dom.indexeddb_keys.keyPath(key_path, instance.ctx.allocator) else null;
    defer if (path) |*owned| owned.deinit();
    const internal = instance.getState(State).own._internal orelse return error.InvalidStateError;
    const backend_options = storage.indexeddb.database.IDBObjectStoreParameters{
        .key_path = if (path) |owned| if (owned.value == .single) owned.value.single else null else null,
        .compound_key_path = if (path) |owned| if (owned.value == .array) owned.value.array else null else null,
        .auto_increment = converted.autoIncrement orelse false,
    };
    const store = internal.database.createObjectStore(name.asSlice(), backend_options) catch |err| {
        return switch (err) {
            error.InvalidKeyPathError => error.SyntaxError,
            else => err,
        };
    };

    // createObjectStore returns the same handle as transaction.objectStore.
    // The native creation handle is temporary; the transaction owns its cache.
    defer {
        store.deinit();
        internal.database.allocator.destroy(store);
    }
    return interfaces.IDBTransaction.call_objectStore(internal.upgrade_transaction.?, name);
}

/// Operation: close
///
/// Closes the database connection.
///
/// Spec: https://w3c.github.io/IndexedDB/#dom-idbdatabase-close
pub fn call_close(instance: *runtime.Instance) anyerror!void {
    const state = instance.getState(State);
    const internal = state.own._internal orelse return error.InvalidState;

    // ED 5.2 "close a database connection" step 1: close pending; the
    // Browser's server closes it once its transactions finish (step 2) and
    // then lets a request waiting on it go on.
    internal.database.closed = true;
    internal.database.closePending();
    syncKept(instance, internal);
}

/// Operation: deleteObjectStore
///
/// Deletes an object store from the database.
///
/// Spec: https://w3c.github.io/IndexedDB/#dom-idbdatabase-deleteobjectstore
///
/// Note: Can only be called during a versionchange transaction.
pub fn call_deleteObjectStore(instance: *runtime.Instance, name: runtime.DOMString) anyerror!void {
    const internal = instance.getState(State).own._internal orelse return error.InvalidStateError;
    try internal.database.deleteObjectStore(name.asSlice());
}

pub fn installHooks() void {
    dom.event_listener_changes.installStep(&listenersChanged);
    dom.indexeddb.installDatabases(.{ .is_closing = isClosing, .set_factory = setFactory, .attach = attachDatabase, .begin_upgrade = beginUpgrade, .end_upgrade = endUpgrade, .transaction_finished = transactionFinished });
}

/// dom.event_listener_changes: the listeners of `target` are others.
fn listenersChanged(target: *runtime.Instance) void {
    const internal = (target.stateAs(State) orelse return).own._internal orelse return;
    syncKept(target, internal);
}

/// 4.4: "An IDBDatabase object must not be garbage collected if its associated
/// connection's close pending flag is false and it has one or more event
/// listeners registers whose type is one of abort, error, or versionchange."
/// Pages keep the connection nowhere but in the listener that closes it for a
/// newer version of the page.
///
/// And one that listens for `close` alone, until that is fired: the user clears
/// the storage, and the page hears of it. Blink keeps an open connection for any
/// listener at all (IDBDatabase::HasPendingActivity), WebKit for the three types
/// or a transaction (IDBDatabase::virtualHasPendingActivity), Gecko for none.
fn syncKept(instance: *runtime.Instance, internal: *InternalState) void {
    const types = dom.event_listener_types;
    const wanted = (!internal.database.closed or internal.hears_close) and
        (types.hasListenersOfType(instance, "versionchange") or types.hasListenersOfType(instance, "close") or
            types.hasListenersOfType(instance, "abort") or types.hasListenersOfType(instance, "error"));
    // A keep the engine could not record is not taken: the next change of the
    // listeners tries again.
    if (wanted) internal.keep.hold(instance) catch {} else internal.keep.release();
}

/// An upgrade transaction of this connection finished: its factory's open
/// request may take its final step. (Every other wake is the server's.) A
/// connection that was closed by force may have come to its end by it.
fn transactionFinished(instance: *runtime.Instance) void {
    const internal = instance.getState(State).own._internal orelse return;
    closeEventWhenDone(instance, internal);
    const factory = internal.factory orelse return;
    if (runtime.SlabAllocator.generationOf(factory) == internal.factory_generation)
        dom.indexeddb.wakeFactoryTransactions(factory);
}

/// The server's versionchange for this connection (ED 5.1 step 10.2): on
/// this thread - within the requester's own database task when it is of
/// this agent, else as a task of this agent's loop (`posted`), entering the
/// connection's realm first (lesson
/// architecture-a-task-from-a-sink-runs-outside-every-realm).
fn versionChangeHook(context: *anyopaque, old_version: u64, new_version: ?u64, posted: bool) void {
    const instance: *runtime.Instance = @ptrCast(@alignCast(context));
    var change: VersionChange = .{ .instance = instance, .old_version = old_version, .new_version = new_version };
    if (!instance.ctx.hasEngine()) return;
    if (posted) engine.runTaskInRealm(instance.ctx, VersionChange.steps, &change) catch {} else VersionChange.steps(&change);
}

const VersionChange = struct {
    instance: *runtime.Instance,
    old_version: u64,
    new_version: ?u64,

    fn steps(data: ?*anyopaque) void {
        const self: *VersionChange = @ptrCast(@alignCast(data.?));
        self.fire() catch {};
    }

    fn fire(self: *VersionChange) !void {
        const realm = self.instance.ctx;
        if (!realm.hasEngine()) return;
        if (cachedWindowOf(realm)) |window| {
            // A connection of a page the back/forward cache keeps cannot
            // answer versionchange: the page is evicted instead, and its end
            // closes the connection, so the upgrade goes on (Blink's
            // kIgnoreEventAndEvict for IndexedDB versionchange;
            // IndexedDB/back-forward-cache-open-connection.window.js passes
            // in Chrome 155, Firefox 158 and Safari 27).
            dom.bfcache.evict(window, .ignored_event);
            return;
        }
        const internal = self.instance.getState(State).own._internal orelse return;
        if (internal.database.closed) return;
        // Nobody hears it. One that nobody holds may have been collected, and
        // wait for its end: it is not an event's target any more.
        if (!dom.event_listener_types.hasListenersOfType(self.instance, "versionchange")) return;
        const event = try interfaces.IDBVersionChangeEvent.call_constructor(realm, runtime.DOMString.initInterned("versionchange"), webidl.Opt(dictionaries.IDBVersionChangeEventInit).passed(.{ .base = .{}, .oldVersion = self.old_version, .newVersion = self.new_version }));
        const root = try engine.retainValue(realm, .{ .instance = event });
        defer root.release();
        _ = try dom.fire_event.dispatchTrusted(self.instance, event);
    }
};

/// ED 5.2 "close a database connection" with the forced flag, for this
/// connection (server `Note.forced_close`: its database was cleared): "1.
/// Set connection's close pending flag to true. 2. If the forced flag is
/// true, then for each transaction created using connection run abort a
/// transaction with transaction and newly created "AbortError" DOMException.
/// 3. Wait for all transactions created using connection to complete. (...)
/// 4. If the forced flag is true, then fire an event named close at
/// connection."
///
/// On its thread, but wherever that was, below script that waits for the
/// response that cleared the storage too: from here on nothing begins in the
/// connection, and what script hears of it are tasks of its realm. Those of a
/// page that the back/forward cache keeps wait until it is shown again: unlike
/// versionchange nobody waits for an answer, so the page may stay.
fn forcedCloseHook(context: *anyopaque) void {
    const instance: *runtime.Instance = @ptrCast(@alignCast(context));
    const internal = (instance.stateAs(State) orelse return).own._internal orelse return;
    // A page that closed it itself hears no close (ED 2.1.1).
    internal.owes_close_event = !internal.database.closed;
    internal.hears_close = internal.owes_close_event;
    internal.database.closed = true;
    if (internal.database.version_change_transaction) |upgrade| upgrade.abortByForce();
    for (internal.database.transactions.items) |transaction| transaction.abortByForce();
    closeEventWhenDone(instance, internal);
}

/// Step 4 above, once no transaction of the connection has something to tell:
/// a task, behind the one that fires the last transaction's own event.
fn closeEventWhenDone(instance: *runtime.Instance, internal: *InternalState) void {
    if (!internal.owes_close_event or !runsNothing(internal.database)) return;
    internal.owes_close_event = false;
    const allocator = instance.ctx.allocator;
    const event = allocator.create(CloseEvent) catch return;
    event.* = .{ .allocator = allocator, .instance = instance, .generation = runtime.SlabAllocator.generationOf(instance), .realm = instance.ctx };
    _ = dom.indexeddb.queueDatabaseTask(instance.ctx, .{ .callback = CloseEvent.run, .context = event, .drop = CloseEvent.drop, .source = .database_access }) catch return CloseEvent.drop(event);
}

/// Whether no transaction of `database` has a task left (impls/IDBTransaction
/// TransactionTask, which its `wake_hook` names).
fn runsNothing(database: *const BackendDatabase) bool {
    if (database.version_change_transaction) |upgrade| if (upgrade.wake_hook != null) return false;
    for (database.transactions.items) |transaction| if (transaction.wake_hook != null) return false;
    return true;
}

const CloseEvent = struct {
    allocator: std.mem.Allocator,
    /// Kept for a listener of it (`syncKept`), and by nothing for the event: a
    /// connection that was collected has none to hear it.
    instance: *runtime.Instance,
    generation: u64,
    realm: runtime.Context,

    fn run(data: ?*anyopaque) void {
        const self: *CloseEvent = @ptrCast(@alignCast(data.?));
        defer drop(self);
        if (!self.realm.hasEngine()) return;
        engine.runTaskInRealm(self.realm, steps, self) catch {};
    }

    fn steps(data: ?*anyopaque) void {
        const self: *CloseEvent = @ptrCast(@alignCast(data.?));
        self.fire() catch {};
    }

    fn fire(self: *CloseEvent) !void {
        if (runtime.SlabAllocator.generationOf(self.instance) != self.generation) return;
        defer self.heard();
        if (!dom.event_listener_types.hasListenersOfType(self.instance, "close")) return; // As in VersionChange.fire.
        const event = try interfaces.Event.call_constructor(self.realm, runtime.DOMString.initInterned("close"), webidl.Opt(dictionaries.EventInit).passed(.{}));
        const root = try engine.retainValue(self.realm, .{ .instance = event });
        defer root.release();
        _ = try dom.fire_event.dispatchTrusted(self.instance, event);
    }

    /// It has heard the last event that it can hear.
    fn heard(self: *CloseEvent) void {
        if (runtime.SlabAllocator.generationOf(self.instance) != self.generation) return;
        const internal = (self.instance.stateAs(State) orelse return).own._internal orelse return;
        internal.hears_close = false;
        syncKept(self.instance, internal);
    }

    fn drop(data: ?*anyopaque) void {
        const self: *CloseEvent = @ptrCast(@alignCast(data.?));
        self.allocator.destroy(self);
    }
};

/// The Window of `realm` when it belongs to a page the back/forward cache
/// keeps. Asked on `realm`'s own thread: a worker's global is never cached,
/// and the cache is read only on its window thread.
fn cachedWindowOf(realm: runtime.Context) ?*runtime.Instance {
    const record = realm.getRealm() orelse return null;
    const global: *runtime.Instance = @ptrCast(@alignCast(record.global_object orelse return null));
    if (global.stateAs(interfaces.Window.State) == null) return null;
    return if (dom.bfcache.holds(global)) global else null;
}

fn attachDatabase(instance: *runtime.Instance, database: *BackendDatabase) !void {
    const internal = instance.getState(State).own._internal orelse return error.InvalidStateError;
    // Backend names borrow their caller's string. The connection owns its copy.
    const name = try database.allocator.dupe(u8, database.name);
    internal.database.releaseHeapOwnership();
    if (database.owned_name) |old| database.allocator.free(old);
    database.owned_name = name;
    database.name = name;
    database.version_change_hook = .{ .context = instance, .call = versionChangeHook, .forced_close = forcedCloseHook };
    internal.database = database;
}
fn beginUpgrade(instance: *runtime.Instance) !*runtime.Instance {
    const internal = instance.getState(State).own._internal orelse return error.InvalidStateError;
    const transaction = try internal.allocator.create(storage.indexeddb.IDBTransaction);
    errdefer internal.allocator.destroy(transaction);
    transaction.* = storage.indexeddb.IDBTransaction.init(internal.allocator, internal.database, &.{}, .versionchange);
    errdefer transaction.deinit();
    // 5.7 step 3: the upgrade joins the server's scheduler - excluding every
    // other transaction, and holding its request's place in the queue until
    // it finishes (rolled back, if its agent ends).
    try transaction.register();
    const wrapper = try interfaces.IDBTransaction.init(internal.allocator, instance.ctx);
    // The edge before the transaction's task is queued (lane traceerr1):
    // nothing may fail after it. A failed edge left the wrapper unwrapped,
    // and plainly freed; once wrapped, it goes with its wrapper.
    engine.traceChildChecked(instance, wrapper, .{ .name = "idb.upgrade" }) catch |err| {
        runtime.Instance.deinit(wrapper);
        return err;
    };
    errdefer {
        engine.forgetTracedChild(instance, .{ .name = "idb.upgrade" });
        runtime.gc.releaseOwned(wrapper);
    }
    try dom.indexeddb.attachTransaction(wrapper, transaction, instance);
    internal.database.version_change_transaction = transaction;
    internal.upgrade_transaction = wrapper;
    return wrapper;
}
fn endUpgrade(instance: *runtime.Instance) void {
    const internal = instance.getState(State).own._internal orelse return;
    internal.database.version_change_transaction = null;
    internal.upgrade_transaction = null;
    engine.forgetTracedChild(instance, .{ .name = "idb.upgrade" });
}

fn setFactory(instance: *runtime.Instance, factory: *runtime.Instance) void {
    const internal = instance.getState(State).own._internal orelse return;
    internal.factory = factory;
    internal.factory_generation = runtime.SlabAllocator.generationOf(factory);
    // traced-edges: leak-shape: the factory is read only when its slab generation is still factory_generation, so a lost edge never reads a freed factory
    engine.traceChild(instance, factory, .{ .name = "idb.factory" });
}

fn isClosing(instance: *runtime.Instance) bool {
    return (instance.getState(State).own._internal orelse return true).database.closed;
}
