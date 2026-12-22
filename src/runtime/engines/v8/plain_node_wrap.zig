//! A plain node's wrapper, made in one entry into V8, and the end of one V8
//! drops in a young collection (GitHub #650): the two ends of a wrapper script
//! looks at once.
//!
//! What a wrapper of a node is made from is known before the node is asked
//! for: its realm's prepared object of its interface (v8_wrapper.cpp
//! `preparedObject`), its agent's registry of node wrappers. The binding
//! found each again for every wrapper - the realm twice through three hash
//! tables, the interface by its name - and passed the new object through a
//! strong handle. Here the first wrap of an interface in a realm, made the
//! long way (template_registry.wrapInstanceAsV8Object), leaves a note in the
//! realm's `Table`; every later node of that interface takes the path below:
//! a few tests, its count, and one call that copies the prepared object and
//! links it (v8_NodeWrapper_MakePlain).
//!
//! What Blink does per wrapper is the same table with other names: a hash map
//! in the realm from the interface to its boilerplate object, whose clone is
//! the wrapper (V8PerContextData::CreateWrapperFromCache, bindings/core/v8/
//! v8_per_context_data.h; `wrapper_boilerplates_`, traced references). WebKit
//! asks the realm for the interface's Structure, a hash map too, and
//! allocates the wrapper with it (JSDOMGlobalObject::structures,
//! bindings/js/JSDOMWrapperCache.h getDOMStructure); Gecko keeps a slot for
//! each interface's prototype on the global object and its shape by hash
//! (dom/bindings/BindingUtils.h GetPerInterfaceObjectHandle).
//!
//! ## What takes the long way
//!
//! The table names no interface whose wrapper is more than a copy: a document
//! (its named shadows, `location`), an interface with members added per realm
//! (interface.hasConditionalUnforgeables: none is a node's today). A table is
//! a realm's own, and open only while the realm is attached and in its
//! agent's map; so an object of a realm that has ended, is detached or
//! belongs to another agent finds none. An isolated world's wrapper is its
//! world cache's record and never asks here (conversions.instanceToV8InWorld
//! asks for the main world alone). A constructor's receiver is V8's own
//! object and never asks here either. And a node says itself, in the words it
//! has beside its slot, that its wrap has more to do or cannot be
//! (`NodeBase.wrapsPlainly`): it keeps values for script, something waits for
//! its wrapper, its teardown has begun.
//!
//! ## What the table holds
//!
//! The prepared object is the context's, in its embedder data; the table's
//! handle on it is weak, so it keeps no realm alive - and never empty while
//! the table is open, because an attached realm's context is held strongly.
//!
//! ## The death
//!
//! V8 drops a wrapper script cannot tell from a new one, in a young collection
//! (v8_wrapper.cpp "The young generation"). The wrapper's reference on its node
//! then goes inside the collection, by counting alone, unless it may be the
//! last hold of the node's tree (`dropped`, dom.refcount.wrapperLeaves): such a
//! tree is freed, and a collection frees nothing, so that reference waits on
//! the registry's list for the agent's next safe point (node_wrappers.Registry.
//! record), as every reference of a wrapper a full collection found dead does.

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const runtime = @import("runtime");
const dom = @import("dom");
const ffi = @import("ffi.zig");
const node_wrappers = @import("node_wrappers.zig");
const WrapperCache = @import("wrapper_cache.zig").WrapperCache;

/// A realm's node interfaces whose wrapper is a copy of its prepared object:
/// a field of the realm's WrapperCache, used on its agent's thread.
pub const Table = struct {
    /// The realm's agent's isolate while the table may be asked; null before
    /// the first interface is learned, and from `close` on. The one test that
    /// says the realm is attached, in its agent's map and `isolate`'s.
    isolate: ?*ffi.Isolate = null,
    /// The agent's registry of node wrappers, BORROWED: it outlives every
    /// realm of the agent (node_wrappers.Registry).
    registry: *node_wrappers.Registry = undefined,
    /// Open addressing by the vtable's address, a power of two of them, at
    /// most half used, none ever taken out. OWNED: the realm's allocator's.
    entries: [*]Entry = undefined,
    capacity: u32 = 0,
    count: u32 = 0,
    /// 64 less the bits of `capacity`: an address's place is its product's
    /// high bits.
    shift: u6 = 0,

    const Entry = struct {
        vtable: ?*const runtime.VTable,
        /// The realm's prepared object of the interface, by a weak handle
        /// (v8_Context_PreparedObject). OWNED.
        prepared: *ffi.Object,
    };

    const first_capacity = 16;

    inline fn placeOf(vtable: *const runtime.VTable, shift: u6) usize {
        return (@intFromPtr(vtable) *% 0x9E3779B97F4A7C15) >> shift;
    }

    /// The prepared object of the interface whose vtable is `vtable`, or
    /// null. Only of an open table, which has an entry.
    inline fn find(self: *const Table, vtable: *const runtime.VTable) ?*ffi.Object {
        var at = placeOf(vtable, self.shift);
        while (true) {
            const entry = &self.entries[at];
            if (entry.vtable == vtable) return entry.prepared;
            if (entry.vtable == null) return null;
            at = (at + 1) & (self.capacity - 1);
        }
    }

    fn put(self: *Table, allocator: std.mem.Allocator, vtable: *const runtime.VTable, prepared: *ffi.Object) error{OutOfMemory}!void {
        if ((self.count + 1) * 2 > self.capacity) try self.grow(allocator);
        self.count += 1;
        place(self.entries, self.capacity, self.shift, .{ .vtable = vtable, .prepared = prepared });
    }

    fn grow(self: *Table, allocator: std.mem.Allocator) error{OutOfMemory}!void {
        const capacity: u32 = if (self.capacity == 0) first_capacity else self.capacity * 2;
        const shift: u6 = @intCast(@as(u32, 64) - @ctz(capacity));
        const entries = try allocator.alloc(Entry, capacity);
        for (entries) |*entry| entry.vtable = null;
        for (self.entries[0..self.capacity]) |entry| if (entry.vtable != null) place(entries.ptr, capacity, shift, entry);
        self.free(allocator);
        self.entries = entries.ptr;
        self.capacity = capacity;
        self.shift = shift;
    }

    fn place(entries: [*]Entry, capacity: u32, shift: u6, entry: Entry) void {
        var at = placeOf(entry.vtable.?, shift);
        while (entries[at].vtable != null) at = (at + 1) & (capacity - 1);
        entries[at] = entry;
    }

    fn free(self: *Table, allocator: std.mem.Allocator) void {
        if (self.capacity != 0) allocator.free(self.entries[0..self.capacity]);
    }

    /// The realm leaves its agent's map or is detached, or its cache ends:
    /// every wrap of its nodes takes the long way from here, and the handles
    /// go. Nothing opens the table again (`learn` asks for an attached
    /// realm). On the agent's thread, its isolate alive.
    pub fn close(self: *Table, allocator: std.mem.Allocator) void {
        self.isolate = null;
        for (self.entries[0..self.capacity]) |entry| if (entry.vtable != null) ffi.v8_Object_Dispose(entry.prepared);
        self.free(allocator);
        self.capacity = 0;
        self.count = 0;
    }
};

/// `realm`'s table while it is open: the realm is attached, in its agent's map
/// and `isolate`'s, and some interface's wrapper is a copy in it.
pub inline fn openTable(isolate: *ffi.Isolate, realm: runtime.Context) ?*Table {
    const cache: *WrapperCache = @ptrCast(@alignCast(realm.getV8WrapperCacheStorage() orelse return null));
    return if (cache.plain.isolate == isolate) &cache.plain else null;
}

/// `instance`'s new wrapper, BORROWED as every wrapper the binding answers is
/// (node_wrappers.wrapperOf) - or null when it takes the long way, or has one
/// already. For the main world; `isolate` is current.
///
/// `instance` lives, as for every conversion. A node's teardown severs its
/// wrapper first and says so in its own words, which are asked last.
pub inline fn wrap(isolate: *ffi.Isolate, instance: *runtime.Instance, comptime where: Where) ?*ffi.Object {
    return wrapIn(openTable(isolate, instance.ctx) orelse return null, isolate, instance, where);
}

/// Whether V8 has a handle scope open for what is done here and closes it after: a binding's callback has one of its own
/// (call_frame.zig). Anywhere else the wrap opens one.
pub const Where = enum { in_a_callback, anywhere };

/// `wrap` of an object of the realm whose open table `table` is.
pub inline fn wrapIn(table: *Table, isolate: *ffi.Isolate, instance: *runtime.Instance, comptime where: Where) ?*ffi.Object {
    const prepared = table.find(instance.vtable) orelse return null;
    const registry = table.registry;
    if (registry.ended) return null;
    const node = dom.node_base.ofState(instance.state);
    if (!node.wrapsPlainly()) return null;
    if (comptime builtin.mode == .debug) audit(isolate, @fieldParentPtr("plain", table), registry, instance, node);
    // The wrapper's reference first, before anything can see the wrapper
    // (node_wrappers.adopt, design 4.2 step 1).
    dom.refcount.wrapperTakes(node);
    const slot = &node.wrapper;
    switch (where) {
        .in_a_callback => ffi.v8_NodeWrapper_MakePlainInCallback(isolate, prepared, @ptrCast(slot)),
        .anywhere => ffi.v8_NodeWrapper_MakePlain(isolate, prepared, @ptrCast(slot)),
    }
    runtime.instance_lifecycle.markWrapped(instance);
    registry.live += 1;
    return @ptrCast(slot);
}

/// A young collection dropped the wrapper of the node whose slot `raw_slot` is,
/// and the caller has emptied it. The wrapper's reference goes with it, in place,
/// unless it is the agent's safe point's to let go: then it is recorded, and the
/// answer is true. Inside the collection, on the agent's thread (v8_wrapper.cpp
/// NodeWrapperRootsHandler::ResetRoot): counts and one byte, or the record; no V8
/// call, no free.
pub fn dropped(raw_registry: ?*anyopaque, raw_slot: ?*anyopaque) callconv(.c) bool {
    const registry: *node_wrappers.Registry = @ptrCast(@alignCast(raw_registry.?));
    const slot: *node_wrappers.NodeWrapperSlot = @ptrCast(@alignCast(raw_slot.?));
    const node = dom.refcount.nodeOfWrapperSlot(slot);
    registry.live -= 1;
    // The node stands: its wrapper's reference held it until now.
    const instance = node.registeredInstance() orelse return recorded(registry, node, null);
    // No engine object reaches the node from here ([wrap_tracking]).
    runtime.instance_lifecycle.markLastWrapperGone(instance);
    if (!dom.refcount.wrapperLeaves(node)) return recorded(registry, node, instance);
    if (comptime builtin.mode == .debug) registry.left_in_place += 1;
    return false;
}

/// The reference is the safe point's to let go. Apart: the counts a dropped wrapper leaves in place are nearly every one.
noinline fn recorded(registry: *node_wrappers.Registry, node: *dom.NodeBase, instance: ?*runtime.Instance) bool {
    if (instance) |of| registry.record(node, of) else registry.lost_releases += 1;
    return true;
}

/// Debug builds: what the long way would have found for a node that says its
/// wrap is plain.
fn audit(isolate: *ffi.Isolate, cache: *WrapperCache, registry: *node_wrappers.Registry, instance: *runtime.Instance, node: *dom.NodeBase) void {
    invariant.assert(ffi.v8_Isolate_GetCurrent() == isolate, @src());
    invariant.assert(!registry.in_walk, @src());
    invariant.assert(dom.instance_bridge.getNodeBaseUnaudited(@ptrCast(instance)) == node, @src());
    invariant.assert(cache.in_realm_map and !cache.is_tearing_down and !cache.world and cache.detached_holder == null, @src());
    // Everything that waits for a node's wrapper sets the node's bit
    // (node_wrappers.noteWrapWaits): a source with a clear bit is a keep, an
    // edge or a value this wrap would lose.
    if (node_wrappers.waitsForWrapper(cache, registry, instance)) |what|
        std.debug.panic("#650: a {s} would be wrapped the short way though {s} waits for its wrapper and its node does not say so (node_wrappers.noteWrapWaits)", .{ instance.vtable.name, what });
    @import("isolate_templates.zig").checkNotWrappedAgain(isolate, instance);
}

/// The long way made `instance` a wrapper in `context`, the main world's of
/// the realm whose cache `cache` is, from the template of the interface with
/// registration index `index` and with no step after V8 made it: if it is a
/// node of that realm, the next of its interface needs no more than a copy.
/// Without memory the interface is learned another time.
pub fn learn(cache: *WrapperCache, instance: *runtime.Instance, index: u16, isolate: *ffi.Isolate, context: *ffi.Context) void {
    if (instance.vtable.counted == null) return;
    if (!cache.in_realm_map or cache.world or cache.detached_holder != null) return;
    // Wrapped in its own realm, not in the one that read it because its own
    // has ended.
    if (instance.ctx.engine_ctx != @as(?*anyopaque, @ptrCast(context))) return;
    const table = &cache.plain;
    if (table.capacity != 0 and table.find(instance.vtable) != null) return;
    const registry = node_wrappers.registryOf(isolate) orelse return;
    const prepared = ffi.v8_Context_PreparedObject(context, index) orelse return;
    table.put(cache.allocator, instance.vtable, prepared) catch {
        ffi.v8_Object_Dispose(prepared);
        return;
    };
    table.registry = registry;
    table.isolate = isolate;
}
