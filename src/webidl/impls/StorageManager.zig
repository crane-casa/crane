//! Implementation for StorageManager interface (Storage Standard 7): `navigator.storage`.
//!
//! persisted(), persist() and estimate() are about the storage shelf of the relevant settings object (its storage key), whose stores are the
//! Browser's, or the browser's process's for a page of its own process. Their in-parallel steps run where a cache's do, and their promises
//! are settled from a task as a cache's are (service_worker.cache.api, "StorageManager").
//!
//! Spec: https://storage.spec.whatwg.org/#storagemanager

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const permissions = @import("permissions");
const site = @import("service_worker").cache.api;
const StorageManagerInterface = interfaces.StorageManager;

pub const State = StorageManagerInterface.State;

pub const ImplError = error{
    InvalidState,
    OutOfMemory,
    SecurityError,
};

pub const InternalState = struct {};

/// Initialize instance (creates the instance)
pub fn init(
    allocator: std.mem.Allocator,
    comptime StateType: type,
    vtable: *const runtime.VTable,
    ctx: runtime.Context,
) !*runtime.Instance {
    return runtime.Instance.init(allocator, StateType, vtable, ctx);
}

/// Deinitialize instance
pub fn deinit(instance: *runtime.Instance) void {
    _ = instance; // GC layer handles slab freeing - do NOT call runtime.Instance.deinit()
}

/// Operation: getDirectory
///
/// Returns the root directory of the origin-private file system.
///
/// Spec: https://fs.spec.whatwg.org/#dom-storagemanager-getdirectory
///
/// Note: This requires the File System Access API which is not yet implemented.
pub fn call_getDirectory(instance: *runtime.Instance) anyerror!runtime.JSValue {
    _ = instance;
    // TODO: Implement File System Access API integration
    // Returns Promise<FileSystemDirectoryHandle>
    return error.InvalidState; // Not implemented
}

/// The persisted() method (Storage 7).
/// Spec: https://storage.spec.whatwg.org/#dom-storagemanager-persisted
pub fn call_persisted(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return site.isPersistent(instance);
}

/// The persist() method (Storage 7).
/// Spec: https://storage.spec.whatwg.org/#dom-storagemanager-persist
///
/// Step 5.1, "requesting permission to use "persistent-storage"": what somebody has said of it, a client of DevTools or of the web tests; where
/// nobody has there is nobody to ask, and the answer is no, which is not kept: a page that asks again once leave is
/// given has it. (With no window Chrome 160 says no too, and Firefox 162 never answers.)
pub fn call_persist(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return site.persist(instance, try isGranted(instance.ctx));
}

fn isGranted(realm: runtime.Context) !bool {
    const scope = realm.browserScope() orelse return false;
    const store = scope.existing(permissions.BrowserStore) orelse return false;
    const record = realm.getRealm() orelse return false;
    const global: *runtime.Instance = @ptrCast(@alignCast(record.global_object orelse return false));
    const key = (try dom.global_settings.topLevelOriginOf(global)) orelse return false;
    defer global.ctx.allocator.free(key);
    return store.get(key, .simple(.persistent_storage)) == .granted;
}

/// The estimate() method (Storage 7).
/// Spec: https://storage.spec.whatwg.org/#dom-storagemanager-estimate
pub fn call_estimate(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return site.estimate(instance);
}
