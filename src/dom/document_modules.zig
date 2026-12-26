//! A Document's module map and import map, as HTML's module script loading
//! reaches them.
//!
//! HTML keeps a module map - the module scripts fetched so far, by URL and
//! type - and an import map on a script's settings object and global. Crane
//! keeps both on the Document, with the allocator module scripts are made
//! with: a module script lives in the map, and dies with the Document, whose
//! teardown runs the dispose function the loader installed. None of that is
//! reachable from script, so Document installs this hook from its installHooks and
//! html's script_execution builds a module loading environment from it
//! (module_script.Environment). Blink keeps the same on the document's
//! Modulator (core/script/modulator.h): its ModuleMap and its import map.
//!
//! Map values are the loader's module scripts, opaque here: module_script
//! defines them, and dom cannot see html.
//!
//! Spec: https://html.spec.whatwg.org/multipage/webappapis.html#module-map
//! Spec: https://html.spec.whatwg.org/multipage/webappapis.html#import-maps
//!
//! lint-impls: hook for Document

const std = @import("std");
const process_start = @import("process_start.zig");
const Hook = @import("hook.zig").Hook;
const runtime = @import("runtime");

pub const Error = error{ InvalidStateError, OutOfMemory };

/// Frees one module map value, when the Document goes or a new value
/// replaces it. `key` is the value's key in the map, BORROWED for the call:
/// it says what the loader stored under it.
pub const ModuleDisposeFn = *const fn (key: []const u8, module: *anyopaque) void;
/// Frees the Document's module loader, when the Document goes.
pub const DisposeFn = *const fn (module: *anyopaque) void;
pub const VisitLoaderFn = *const fn (loader: *anyopaque, data: ?*anyopaque) void;

const import_map = @import("import_map.zig");

/// What Document supplies.
pub const Implementation = struct {
    /// The allocator the document's module scripts are made with; null for
    /// an object that is no Document.
    allocator: *const fn (document: *runtime.Instance) ?std.mem.Allocator,
    get_module: *const fn (document: *runtime.Instance, key: []const u8) ?*anyopaque,
    /// Stores `module` under `key`, disposing of any module it replaces.
    set_module: *const fn (document: *runtime.Instance, key: []const u8, module: *anyopaque) Error!void,
    set_module_dispose_function: *const fn (document: *runtime.Instance, dispose: ?ModuleDisposeFn) void,
    merge_import_map: *const fn (document: *runtime.Instance, map: *import_map.ImportMap) Error!void,
    find_import: *const fn (document: *runtime.Instance, name: []const u8, base: []const u8, in_folders: bool) ?import_map.Match,
    note_resolved: *const fn (document: *runtime.Instance, base: []const u8, name: []const u8, in_folders: bool) Error!void,
    resolve_module_integrity: ?*const fn (document: *runtime.Instance, url: []const u8) ?[]const u8 = null,
    get_loader: ?*const fn (document: *runtime.Instance) ?*anyopaque = null,
    set_loader: ?*const fn (document: *runtime.Instance, loader: *anyopaque, dispose: DisposeFn) Error!void = null,
    visit_realm_loaders: ?*const fn (realm: runtime.Context, visit: VisitLoaderFn, data: ?*anyopaque) void = null,
};

/// Process-wide, written once at start-up (process_start.zig).
var implementation: Hook(?Implementation) = .init(null);

/// Called by Document's installHooks, once, at process start (process_start.zig).
pub fn install(impl: Implementation) void {
    implementation.install(impl);
}

/// The allocator `document`'s module scripts are made with; null for an
/// object that is no Document.
pub fn allocator(document: *runtime.Instance) ?std.mem.Allocator {
    const impl = implementation.get() orelse return null;
    return impl.allocator(document);
}

/// The module stored in `document`'s module map under `key`.
pub fn getModule(document: *runtime.Instance, key: []const u8) ?*anyopaque {
    const impl = implementation.get() orelse return null;
    return impl.get_module(document, key);
}

/// Store `module` in `document`'s module map under `key`; the map owns it
/// from here on.
pub fn setModule(document: *runtime.Instance, key: []const u8, module: *anyopaque) Error!void {
    const impl = implementation.get() orelse return error.InvalidStateError;
    return impl.set_module(document, key, module);
}

/// How `document` frees its module map's values when it goes.
pub fn setModuleDisposeFunction(document: *runtime.Instance, dispose: ?ModuleDisposeFn) void {
    const impl = implementation.get() orelse return;
    impl.set_module_dispose_function(document, dispose);
}

/// The document owns its asynchronous module loader until teardown, before
/// releasing the module records that the loader's graphs reference.
pub fn getLoader(document: *runtime.Instance) ?*anyopaque {
    const impl = implementation.get() orelse return null;
    const get = impl.get_loader orelse return null;
    return get(document);
}

pub fn setLoader(document: *runtime.Instance, loader: *anyopaque, dispose: DisposeFn) Error!void {
    const impl = implementation.get() orelse return error.InvalidStateError;
    const set = impl.set_loader orelse return error.InvalidStateError;
    try set(document, loader, dispose);
}

/// Includes old documents retained when a Window's realm is reused. The
/// callback must not run script or mutate the document registry.
pub fn visitRealmLoaders(realm: runtime.Context, visit: VisitLoaderFn, data: ?*anyopaque) void {
    const impl = implementation.get() orelse return;
    const visit_loaders = impl.visit_realm_loaders orelse return;
    visit_loaders(realm, visit, data);
}

/// HTML "merge existing and new import maps", given `document`'s Window and `map`, which is emptied. Its strings are of the document's `allocator`.
pub fn mergeImportMap(document: *runtime.Instance, map: *import_map.ImportMap) Error!void {
    const impl = implementation.get() orelse return error.InvalidStateError;
    return impl.merge_import_map(document, map);
}

/// What `name` stands for by `document`'s import map in a script of `base`, or null where the map says nothing of it: "resolve a module specifier",
/// steps 10 and 11 (import_map.ImportMap.find). BORROWED from the map until the next merge.
pub fn findImport(document: *runtime.Instance, name: []const u8, base: []const u8, in_folders: bool) ?import_map.Match {
    const impl = implementation.get() orelse return null;
    return impl.find_import(document, name, base, in_folders);
}

/// HTML "add module to resolved module set": a script of `base` has resolved `name`, which no later import map changes.
pub fn noteResolved(document: *runtime.Instance, base: []const u8, name: []const u8, in_folders: bool) Error!void {
    const impl = implementation.get() orelse return error.InvalidStateError;
    return impl.note_resolved(document, base, name, in_folders);
}

/// HTML resolve a module integrity metadata. The slice is borrowed for the
/// Document's life: entries are never replaced. Null means no entry.
pub fn resolveModuleIntegrity(document: *runtime.Instance, url: []const u8) ?[]const u8 {
    const impl = implementation.get() orelse return null;
    const resolve = impl.resolve_module_integrity orelse return null;
    return resolve(document, url);
}

test "without an installed implementation a document has no module map" {
    const override = implementation.overrideForTest(null);
    defer override.restore();
    // Never dereferenced: with no implementation nothing reads it.
    var document: runtime.Instance = undefined;
    try std.testing.expect(allocator(&document) == null);
    try std.testing.expect(getModule(&document, "javascript-or-wasm:https://example.test/m.js") == null);
    try std.testing.expect(findImport(&document, "a", "https://example.test/", true) == null);
}
