//! An isolated world's wrapper of a node, in one entry into the engine (GitHub #2148).
//!
//! An automation client reads a page from a world of its own, and most of what it meets there nobody has read in that world before:
//! `[...document.querySelectorAll('li')]` is a first wrapper for each element. The page's own takes a copy of the realm's prepared object of
//! the interface, and its anchor (plain_node_wrap.zig, GitHub #650). A world's was made step by step: the interface's template looked up, the
//! world's realm found four times, a handle made for the object and released again, the object asked what it is, 4,000 instructions in all, and
//! where a list was read the engine had to ask for each item by itself first.
//!
//! Here it is that copy too, with the anchor of a holder of nodes, which is what a world's wrapper of a node has (platform_anchor.bindInWorld),
//! and the record of the world's cache that names it. The first of an interface goes the long way (template_registry.wrapInstanceAsV8Object)
//! and leaves the prepared object here (`learn`). What the long way does beside is asked for before anything is made, and is the long way's:
//! an edge or a keep that waits for the node's first wrapper in any world, whose own realm's is made then; a document, whose wrapper gets
//! the names of its elements; members that an interface has in some realms alone.
//!
//! Blink takes the same way in every world (platform/bindings/v8_dom_wrapper.h, V8DOMWrapper::CreateWrapper, and DOMDataStore::SetWrapper,
//! whose map is by world); WebKit's bindings make a structure once for each global object and an object of it (bindings/js/JSDOMWrapperCache.h,
//! createWrapper); Gecko gives chrome code the page's own object behind an Xray.

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const runtime = @import("runtime");
const ffi = @import("ffi.zig");
const wrapper_cache = @import("wrapper_cache.zig");

const WrapperCache = wrapper_cache.WrapperCache;
const Cell = wrapper_cache.Cell;

/// A world's node interfaces whose wrapper is a copy: a field of its realm's WrapperCache, open as the tables of the page's are.
pub const Table = @import("prepared_table.zig").PreparedTable(void);

/// What a new record says: its wrapper is held by a droppable traced reference, and holds the node by a count.
const new_bits: Cell.Bits = .{ .in_use = true, .listed = true, .world_counted = true };

/// The wrapper of `instance`, a node, in the world and the realm whose cache `cache` is, by its record there: a new one. Null, with nothing
/// done, for a node that has one, and for the long way. What it is held by keeps nothing: it is given to script before anything allocates.
pub fn wrap(isolate: *ffi.Isolate, cache: *WrapperCache, instance: *runtime.Instance) ?*Cell {
    if (cache.world_nodes.isolate != isolate or instance.ctx != cache.world_main) return null;
    const known = cache.world_nodes.find(instance.vtable) orelse return null;
    const own = wrapper_cache.cacheOf(instance) orelse return null;
    if (own.wrapWaitsInWorld(instance)) return null;
    if (comptime builtin.mode == .debug) audit(isolate, cache, instance);
    cache.world_records.reserve(cache.allocator) catch return null;
    // The caches pass the record by until it has the wrapper: the copy and its anchor may collect.
    const record = cache.takeCell(instance, 0) catch return null;
    const node = runtime.lifetime.wrapperAcquired(instance) orelse {
        cache.putBack(record);
        return null;
    };
    ffi.v8_PlatformWrapper_MakeForWorld(isolate, known.prepared, record.raw(), @bitCast(new_bits));
    cache.tookForWorld(record);
    // One that keeps values for script stays through young collections, as the page's does (WrapperCache.setConstructed).
    if (runtime.lifetime.keepsValues(node)) ffi.v8_NodeWrapper_KeepInYoungCollections(isolate, @ptrCast(record), true);
    own.unwrapped_traced_owners.remove(instance);
    return record;
}

/// Debug builds: what the long way would have found.
fn audit(isolate: *ffi.Isolate, cache: *WrapperCache, instance: *runtime.Instance) void {
    invariant.assert(ffi.v8_Isolate_GetCurrent() == isolate, @src());
    invariant.assert(learns(cache) and cache.recordOf(instance) == null, @src());
    invariant.assert(instance.vtable.counted != null, @src());
}

/// Whether `cache`'s realm is one that `learn` leaves a prepared object in: an isolated world's, attached.
fn learns(cache: *const WrapperCache) bool {
    return cache.world and cache.world_main != null and cache.in_realm_map and !cache.is_tearing_down and cache.detached_holder == null and cache.registered and cache.anchors;
}

/// The long way made `instance`, a node, a wrapper in `context`, an isolated world's whose cache `cache` is, from the template of the
/// interface with registration index `index` and with no step after V8 made it: the next of its interface there needs no more than a copy.
/// Without memory the interface is learned another time.
pub fn learn(cache: *WrapperCache, instance: *runtime.Instance, index: u16, isolate: *ffi.Isolate, context: *ffi.Context) void {
    if (!learns(cache) or instance.ctx != cache.world_main) return;
    const table = &cache.world_nodes;
    if (table.knows(instance.vtable)) return;
    const prepared = ffi.v8_Context_PreparedObject(context, index) orelse return;
    table.put(cache.allocator, instance.vtable, prepared, {}) catch {
        ffi.v8_Object_Dispose(prepared);
        return;
    };
    table.isolate = isolate;
}
