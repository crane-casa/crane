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
    /// Open addressing by the interface's key, a power of two of them, at
    /// most half used, none ever taken out. OWNED: the realm's allocator's.
    entries: [*]Entry = undefined,
    /// One less than how many there are; 0 for none.
    mask: u32 = 0,
    count: u32 = 0,
    /// The agent's next open table, or null for its last
    /// (node_wrappers.Registry `open_tables`).
    next_open: ?*Table = null,

    const Entry = struct {
        vtable: ?*const runtime.VTable,
        /// The realm's prepared object of the interface, by a weak handle
        /// (v8_Context_PreparedObject). OWNED.
        prepared: *ffi.Object,
    };

    const first_capacity = 16;

    /// An interface's place: a number of its name's, the same in every build
    /// (GitHub #865). By the vtable's address it was where the linker had put
    /// it, and two common interfaces with one place cost each wrapper of the
    /// second a look more. This multiplier keeps the commonest node
    /// interfaces apart, as many as a table of each size takes (a test below
    /// names them).
    inline fn placeOf(vtable: *const runtime.VTable, mask: u32) usize {
        return ((vtable.interface_key *% 0x51BC758F) >> 16) & mask;
    }

    fn all(self: *const Table) []Entry {
        return if (self.mask == 0) &.{} else self.entries[0 .. self.mask + 1];
    }

    /// The prepared object of the interface whose vtable is `vtable`, or
    /// null. Only of an open table, which has an entry.
    inline fn find(self: *const Table, vtable: *const runtime.VTable) ?*ffi.Object {
        const at = placeOf(vtable, self.mask);
        const entry = &self.entries[at];
        return if (entry.vtable == vtable) entry.prepared else self.findPast(vtable, at);
    }

    /// Another interface has its place.
    noinline fn findPast(self: *const Table, vtable: *const runtime.VTable, place_of: usize) ?*ffi.Object {
        var at = place_of;
        while (self.entries[at].vtable != null) {
            at = (at + 1) & self.mask;
            if (self.entries[at].vtable == vtable) return self.entries[at].prepared;
        }
        return null;
    }

    fn put(self: *Table, allocator: std.mem.Allocator, vtable: *const runtime.VTable, prepared: *ffi.Object) error{OutOfMemory}!void {
        if ((self.count + 1) * 2 > self.all().len) try self.grow(allocator);
        self.count += 1;
        place(self.entries, self.mask, .{ .vtable = vtable, .prepared = prepared });
    }

    fn grow(self: *Table, allocator: std.mem.Allocator) error{OutOfMemory}!void {
        const entries = try allocator.alloc(Entry, @max(first_capacity, self.all().len * 2));
        const mask: u32 = @intCast(entries.len - 1);
        for (entries) |*entry| entry.vtable = null;
        for (self.all()) |entry| if (entry.vtable != null) place(entries.ptr, mask, entry);
        allocator.free(self.all());
        self.entries = entries.ptr;
        self.mask = mask;
    }

    fn place(entries: [*]Entry, mask: u32, entry: Entry) void {
        var at = placeOf(entry.vtable.?, mask);
        while (entries[at].vtable != null) at = (at + 1) & mask;
        entries[at] = entry;
    }

    /// The realm leaves its agent's map or is detached, or its cache ends:
    /// every wrap of its nodes takes the long way from here, and the handles
    /// go. Nothing opens the table again (`learn` asks for an attached
    /// realm). On the agent's thread, its isolate alive.
    pub fn close(self: *Table, allocator: std.mem.Allocator) void {
        if (self.isolate != null) self.leave();
        for (self.all()) |entry| if (entry.vtable != null) ffi.v8_Object_Dispose(entry.prepared);
        allocator.free(self.all());
        self.mask = 0;
        self.count = 0;
    }

    /// Asked no more: out of its agent's list. Its handles stay until `close`.
    fn leave(self: *Table) void {
        self.isolate = null;
        var link = &self.registry.open_tables;
        while (link.*) |table| : (link = &table.next_open) if (table == self) {
            link.* = self.next_open;
            break;
        };
        self.next_open = null;
    }

    /// `registry`'s agent will run no more script: no realm of its wraps a
    /// node the short way from here on (node_wrappers `ended`).
    pub fn closeAllOf(registry: *node_wrappers.Registry) void {
        while (registry.open_tables) |table| table.leave();
    }
};

/// `realm`'s table while it is open: the realm is attached, in its agent's map
/// and `isolate`'s, and some interface's wrapper is a copy in it.
pub inline fn openTable(isolate: *ffi.Isolate, realm: runtime.Context) ?*Table {
    // The word read as what it is (wrapper_cache.zig sets it): a cast of its
    // value would test its alignment at every wrap.
    const word: ?*anyopaque = realm.getV8WrapperCacheStorage();
    const cache = @as(*const ?*WrapperCache, @ptrCast(&word)).* orelse return null;
    return if (cache.plain.isolate == isolate) &cache.plain else null;
}

/// The wrapper of `instance`, BORROWED as every wrapper the binding answers is
/// (node_wrappers.wrapperOf): the one it has, or a new one - or null when it is
/// no node, or takes the long way. For the main world; `isolate` is current.
///
/// `instance` lives, as for every conversion. A node's teardown severs its
/// wrapper first, and says so in its own words, which a new one asks last.
pub inline fn wrap(isolate: *ffi.Isolate, instance: *runtime.Instance, comptime where: Where) ?*ffi.Object {
    if (instance.vtable.counted == null) return null;
    const table = openTable(isolate, instance.ctx) orelse return null;
    const node = dom.node_base.ofState(instance.state);
    // Its slot holds it, and the slot's address is the handle: what the long way answers for a node of an attached realm
    // after two hundred instructions of look-ups (template_registry.wrapInstanceAsV8Object).
    if (!node.wrapper.isEmpty()) {
        if (comptime builtin.mode == .debug) invariant.assert(node_wrappers.wrapperOfInstance(instance) == @as(*ffi.Object, @ptrCast(&node.wrapper)), @src());
        return @ptrCast(&node.wrapper);
    }
    const prepared = table.find(instance.vtable) orelse return null;
    return wrapWith(table, isolate, prepared, node, instance, where);
}

/// Whether V8 has a handle scope open for what is done here and closes it after: a binding's callback has one of its own
/// (call_frame.zig). Anywhere else the wrap opens one.
pub const Where = enum { in_a_callback, anywhere };

/// `wrap` of the node `node`, whose instance `instance` is, of the realm whose
/// open table `table` is.
pub inline fn wrapIn(table: *Table, isolate: *ffi.Isolate, node: *dom.NodeBase, instance: *runtime.Instance, comptime where: Where) ?*ffi.Object {
    return wrapWith(table, isolate, table.find(instance.vtable) orelse return null, node, instance, where);
}

inline fn wrapWith(table: *Table, isolate: *ffi.Isolate, prepared: *ffi.Object, node: *dom.NodeBase, instance: *runtime.Instance, comptime where: Where) ?*ffi.Object {
    if (!node.wrapsPlainly()) return null;
    if (comptime builtin.mode == .debug) audit(isolate, @fieldParentPtr("plain", table), table.registry, instance, node);
    // The wrapper's reference first, before anything can see the wrapper
    // (node_wrappers.adopt, design 4.2 step 1).
    dom.refcount.wrapperTakes(node);
    const slot = &node.wrapper;
    switch (where) {
        .in_a_callback => ffi.v8_NodeWrapper_MakePlainInCallback(isolate, prepared, @ptrCast(slot)),
        .anywhere => ffi.v8_NodeWrapper_MakePlain(isolate, prepared, @ptrCast(slot)),
    }
    runtime.instance_lifecycle.markWrapped(instance);
    if (comptime node_wrappers.counts_live) table.registry.live += 1;
    return @ptrCast(slot);
}

/// A young collection dropped the wrapper of the node whose slot `raw_slot` is,
/// and the caller has emptied it. The wrapper's reference goes with it, in place,
/// unless it is the agent's safe point's to let go: then it is recorded. Inside
/// the collection, on the agent's thread (v8_wrapper.cpp
/// NodeWrapperRootsHandler::ResetRoot): counts and one byte, or the record; no V8
/// call, no free.
pub fn dropped(raw_registry: ?*anyopaque, raw_slot: ?*anyopaque) callconv(.c) void {
    const registry: *node_wrappers.Registry = @ptrCast(@alignCast(raw_registry.?));
    const slot: *node_wrappers.NodeWrapperSlot = @ptrCast(@alignCast(raw_slot.?));
    const node = dom.refcount.nodeOfWrapperSlot(slot);
    if (comptime node_wrappers.counts_live) registry.live -= 1;
    // The node stands: its wrapper's reference held it until now.
    const instance = node.registeredInstance() orelse return recorded(registry, node, null);
    // No engine object reaches the node from here ([wrap_tracking]).
    runtime.instance_lifecycle.markLastWrapperGone(instance);
    if (dom.refcount.wrapperLeavesHere(node)) |left| {
        if (left) {
            if (comptime builtin.mode == .debug) registry.left_in_place += 1;
            return;
        }
        if (registry.recordInRoom(node, instance)) return;
        return recorded(registry, node, instance);
    }
    return droppedAny(registry, node, instance);
}

/// `dropped` for a node its own two counts do not decide.
noinline fn droppedAny(registry: *node_wrappers.Registry, node: *dom.NodeBase, instance: *runtime.Instance) callconv(.c) void {
    if (!dom.refcount.wrapperLeavesAny(node)) return recorded(registry, node, instance);
    if (comptime builtin.mode == .debug) registry.left_in_place += 1;
}

/// The reference is the safe point's to let go, and the list of them may have to grow for it.
noinline fn recorded(registry: *node_wrappers.Registry, node: *dom.NodeBase, instance: ?*runtime.Instance) callconv(.c) void {
    if (instance) |of| registry.record(node, of) else registry.lost_releases += 1;
}

/// Debug builds: what the long way would have found for a node that says its
/// wrap is plain.
fn audit(isolate: *ffi.Isolate, cache: *WrapperCache, registry: *node_wrappers.Registry, instance: *runtime.Instance, node: *dom.NodeBase) void {
    invariant.assert(ffi.v8_Isolate_GetCurrent() == isolate, @src());
    invariant.assert(!registry.in_walk and !registry.ended, @src());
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
    if (table.mask != 0 and table.find(instance.vtable) != null) return;
    const registry = node_wrappers.registryOf(isolate) orelse return;
    if (registry.ended) return;
    const prepared = ffi.v8_Context_PreparedObject(context, index) orelse return;
    table.put(cache.allocator, instance.vtable, prepared) catch {
        ffi.v8_Object_Dispose(prepared);
        return;
    };
    if (table.isolate != null) return;
    table.registry = registry;
    table.isolate = isolate;
    table.next_open = registry.open_tables;
    registry.open_tables = table;
}

test "an interface's place in a realm's table is its name's, wherever its vtable lies" {
    const none = struct {};
    const interface: runtime.VTable = .{ .name = "HTMLDivElement", .interface_key = runtime.interfaceKey("HTMLDivElement"), .deinit = null, .methods_ptr = &none };
    const builds: [5]runtime.VTable = @splat(interface);
    for ([_]u32{ 15, 31, 63, 127 }) |mask| for (&builds) |*vtable| try std.testing.expectEqual(Table.placeOf(&builds[0], mask), Table.placeOf(vtable, mask));
}

test "the interfaces most of a page's nodes have are each in a place of their own" {
    const names = [_][]const u8{
        "Text",             "HTMLDivElement",    "HTMLSpanElement",     "HTMLAnchorElement", "HTMLLIElement",    "HTMLParagraphElement",    "HTMLElement",        "HTMLTableCellElement",
        "HTMLImageElement", "HTMLUListElement",  "HTMLTableRowElement", "HTMLButtonElement", "HTMLInputElement", "Comment",                 "HTMLHeadingElement", "HTMLScriptElement",
        "HTMLLinkElement",  "HTMLOptionElement", "SVGPathElement",      "SVGSVGElement",     "HTMLHtmlElement",  "HTMLHeadElement",         "HTMLBodyElement",    "HTMLMetaElement",
        "HTMLStyleElement", "HTMLSourceElement", "HTMLLabelElement",    "HTMLFormElement",   "HTMLTableElement", "HTMLTableSectionElement", "HTMLSelectElement",  "HTMLPictureElement",
    };
    for ([_]u32{ 15, 31, 63, 127 }) |mask| {
        var taken: [128]bool = @splat(false);
        // A table is at most half full.
        for (names[0..@min(names.len, (mask + 1) / 2)]) |name| {
            const vtable: runtime.VTable = .{ .name = name, .interface_key = runtime.interfaceKey(name), .deinit = null, .methods_ptr = &names };
            const place = Table.placeOf(&vtable, mask);
            errdefer std.debug.print("{s} at {d} of {d}\n", .{ name, place, mask + 1 });
            try std.testing.expect(!taken[place]);
            taken[place] = true;
        }
    }
}
