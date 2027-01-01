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
//! The table names no interface whose wrapper is more than a copy: one with
//! members added per realm (interface.hasConditionalUnforgeables: none is a
//! node's today). A document's is a copy with its own `location`, which the
//! prepared object has; one with a named element has a property more for each
//! name, and says that itself (dom.tree_ordered_map `wrapHasMoreToDo`). So V8's
//! young collections, which take no object of their own accord that has a
//! property from birth, let go of a document that a page parsed and dropped,
//! and of its tree (young_nodes.zig `Known`; GitHub #2423). A table is
//! a realm's own, and open only while the realm is attached and in its
//! agent's map; so an object of a realm that has ended, is detached or
//! belongs to another agent finds none. An isolated world's wrapper is its
//! world cache's record and never asks here (conversions.instanceToV8InWorld
//! asks for the main world alone). A constructor's receiver is V8's own
//! object: it is no copy, and is linked in the same entry (`takeReceiver`). And
//! a node says itself, in the words it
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
const layout = @import("v8_layout.zig");
const node_wrappers = @import("node_wrappers.zig");
const PreparedTable = @import("prepared_table.zig").PreparedTable;
const WrapperCache = @import("wrapper_cache.zig").WrapperCache;

/// A realm's node interfaces whose wrapper is a copy of its prepared object:
/// a field of the realm's WrapperCache, used on its agent's thread.
pub const Table = struct {
    /// Open while the realm is attached, in its agent's map and that agent
    /// may still run script: one test says all three. OWNED.
    objects: PreparedTable(void) = .{},
    /// The agent's registry of node wrappers, BORROWED: it outlives every
    /// realm of the agent (node_wrappers.Registry).
    registry: *node_wrappers.Registry = undefined,
    /// The agent's next open table, or null for its last
    /// (node_wrappers.Registry `open_tables`).
    next_open: ?*Table = null,

    /// `PreparedTable.close`, and out of its agent's list.
    pub fn close(self: *Table, allocator: std.mem.Allocator) void {
        if (self.objects.isolate != null) self.leave();
        self.objects.close(allocator);
    }

    /// Asked no more: out of its agent's list. Its handles stay until `close`.
    fn leave(self: *Table) void {
        if (self.objects.isolate) |isolate| {
            // The last element made may have been this realm's (direct_members.Made names the table), and the last `new Image()`.
            if (ffi.v8_Isolate_LastCall(isolate)) |last| {
                last.made = .{};
                last.image = .{};
            }
            // Nor is any of its constructors known any more (`learnConstructor`).
            if (@import("isolate_templates.zig").getTemplateStorage(isolate)) |storage| storage.constructors.forget(@fieldParentPtr("plain", self), null);
        }
        self.objects.isolate = null;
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

/// The next member that makes an element asks its frame's words again (ffi.LastCall.Made): the node or the table the last one
/// named goes.
pub fn forgetMade(isolate: *ffi.Isolate) void {
    if (ffi.v8_Isolate_LastCall(isolate)) |last| last.made = .{};
}

/// `realm`'s table while it is open: the realm is attached, in its agent's map
/// and `isolate`'s, and some interface's wrapper is a copy in it.
pub inline fn openTable(isolate: *ffi.Isolate, realm: runtime.Context) ?*Table {
    // The word read as what it is (wrapper_cache.zig sets it): a cast of its
    // value would test its alignment at every wrap.
    const word: ?*anyopaque = realm.getV8WrapperCacheStorage();
    const cache = @as(*const ?*WrapperCache, @ptrCast(&word)).* orelse return null;
    return if (cache.plain.objects.isolate == isolate) &cache.plain else null;
}

/// Whether `realm` is attached, in its agent's map and `isolate`'s, as far as a wrapper made in it says: some node's is a copy there
/// (`openTable`), or, in a page that has asked for no node, some other object's (plain_object_wrap.zig).
pub inline fn isOpen(isolate: *ffi.Isolate, realm: runtime.Context) bool {
    const word: ?*anyopaque = realm.getV8WrapperCacheStorage();
    const cache = @as(*const ?*WrapperCache, @ptrCast(&word)).* orelse return false;
    return cache.plain.objects.isolate == isolate or cache.plain_objects.isolate == isolate;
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
    const known = table.objects.find(instance.vtable) orelse return null;
    const wrapper = wrapWith(table, isolate, known.prepared, node, instance, where) orelse return null;
    // In no tree, so script made it a moment ago, or took it out: V8 frees it with the wrapper in its next young
    // collection if script drops it, and is told of it after that one (GitHub #837).
    if (node.parent_node == null) dom.instance_bridge.youngFromHere(instance);
    return wrapper;
}

/// Whether V8 has a handle scope open for what is done here and closes it after: a binding's callback has one of its own
/// (call_frame.zig). Anywhere else the wrap opens one.
pub const Where = enum { in_a_callback, anywhere };

/// `wrap` of the node `node`, whose instance `instance` is, of the realm whose
/// open table `table` is: made by itself for this wrapper, and counted so
/// (dom.instance_bridge.registerMade).
pub inline fn wrapIn(table: *Table, isolate: *ffi.Isolate, node: *dom.NodeBase, instance: *runtime.Instance, comptime where: Where) ?*ffi.Object {
    const known = table.objects.find(instance.vtable) orelse return null;
    return wrapWith(table, isolate, known.prepared, node, instance, where);
}

inline fn wrapWith(table: *Table, isolate: *ffi.Isolate, prepared: *ffi.Object, node: *dom.NodeBase, instance: *runtime.Instance, comptime where: Where) ?*ffi.Object {
    if (!node.wrapsPlainly()) return null;
    if (comptime builtin.mode == .debug) audit(isolate, @fieldParentPtr("plain", table), table.registry, instance, node);
    // The wrapper's reference first, before anything can see the wrapper
    // (node_wrappers.adopt, design 4.2 step 1).
    dom.refcount.wrapperTakes(node);
    const slot = &node.wrapper;
    if (!table.registry.young.make(isolate, prepared, slot)) switch (where) {
        .in_a_callback => ffi.v8_NodeWrapper_MakePlainInCallback(isolate, prepared, @ptrCast(slot)),
        .anywhere => ffi.v8_NodeWrapper_MakePlain(isolate, prepared, @ptrCast(slot)),
    };
    runtime.instance_lifecycle.markWrapped(instance);
    if (comptime node_wrappers.counts_live) table.registry.live += 1;
    return @ptrCast(slot);
}

/// The object V8 made for the construct call `info` is the wrapper of `node` from here, `instance`'s, of the realm whose open table
/// `table` is, and there is no copy to make: a text, a comment or a fragment that script made by `new`, or an element of a custom
/// element's class (GitHub #951). The map of that one is the class's, so V8 takes it for an object that script has changed: once it has
/// a handle, it stays through the young collections, whatever its slot says of being droppable. False, with nothing done, when
/// something waits for its wrapper.
pub inline fn takeReceiver(table: *Table, isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, node: *dom.NodeBase, instance: *runtime.Instance) bool {
    if (!node.wrapsPlainly()) return false;
    if (comptime builtin.mode == .debug) audit(isolate, @fieldParentPtr("plain", table), table.registry, instance, node);
    // The wrapper's reference first (node_wrappers.adopt, design 4.2 step 1).
    dom.refcount.wrapperTakes(node);
    if (!table.registry.young.takeReceiver(isolate, info, &node.wrapper)) ffi.v8_NodeWrapper_TakeReceiver(info, @ptrCast(&node.wrapper));
    runtime.instance_lifecycle.markWrapped(instance);
    if (comptime node_wrappers.counts_live) table.registry.live += 1;
    return true;
}

/// plain_object_wrap.learnConstructor of a node's interface.
pub fn learnConstructor(cache: *WrapperCache, instance: *runtime.Instance, info: *const ffi.FunctionCallbackInfo, isolate: *ffi.Isolate) void {
    const isolate_templates = @import("isolate_templates.zig");
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return;
    const object = layout.constructed(info) orelse return;
    if (storage.constructors.find(instance.vtable, object) != null) return;
    const table = &cache.plain;
    if (!table.objects.knows(instance.vtable)) {
        // The realm's prepared object is made with the first object the binding makes of the interface.
        const context: *ffi.Context = @ptrCast(@alignCast(instance.ctx.engine_ctx orelse return));
        const registered = isolate_templates.registeredFor(storage, instance.vtable) orelse return;
        const made = ffi.v8_FunctionTemplate_NewWrapper(registered.template, context, registered.index) orelse return;
        ffi.v8_Object_Dispose(made);
        learn(cache, instance, registered.index, isolate, context);
        if (!table.objects.knows(instance.vtable)) return;
    }
    const known = table.objects.find(instance.vtable).?;
    // A subclass's object, another NewTarget's, one given another prototype.
    if (table.objects.isolate != isolate or !layout.sameMap(known.prepared, layout.constructed(info).?)) return;
    // What a wrap asks of an object's facts, a node's own words say.
    storage.constructors.add(.{ .vtable = instance.vtable, .prepared = known.prepared, .cache = cache, .realm = instance.ctx, .map = layout.mapOf(layout.constructed(info).?), .facts = .{ .held = .{ .code = 0, .bytes = 0 }, .bits = 0, .weak = false, .holds_nodes = false } });
}

/// `judge` for a wrapper by itself, where V8 finds it (v8_wrapper.cpp
/// NodeWrapperRootsHandler::ResetRoot): in a collection nobody hears the end of,
/// or without memory for the list of them.
pub fn dropped(raw_registry: ?*anyopaque, raw_slot: ?*anyopaque) callconv(.c) void {
    judge(@ptrCast(@alignCast(raw_registry.?)), @ptrCast(@alignCast(raw_slot.?)));
}

/// `judge` of `slot`'s node comes soon: its counts, and the word that says where its Instance is.
pub inline fn expectNode(slot: *node_wrappers.NodeWrapperSlot) void {
    @prefetch(&dom.refcount.nodeOfWrapperSlot(slot).rc, .{ .rw = .write });
}

/// And of a node that was expected: its Instance, for the byte of its life and its generation.
pub inline fn expectInstance(slot: *node_wrappers.NodeWrapperSlot) void {
    if (dom.refcount.nodeOfWrapperSlot(slot).registeredInstance()) |instance| @prefetch(instance, .{ .rw = .write });
}

/// A young collection dropped the wrapper of the node whose slot `slot` is,
/// and has emptied it. The wrapper's reference goes with it, in place,
/// unless it is the agent's safe point's to let go: then it is recorded. Inside
/// the collection, on the agent's thread (node_wrappers.Registry.judgeDropped,
/// for all it dropped): counts and one byte, or the record; no V8 call, no free.
pub inline fn judge(registry: *node_wrappers.Registry, slot: *node_wrappers.NodeWrapperSlot) void {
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

/// `judge` for a node its own two counts do not decide.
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
    // Wrapped in its own realm, not in the one that read it because its own
    // has ended.
    if (instance.ctx.engine_ctx != @as(?*anyopaque, @ptrCast(context))) return;
    learnInterface(cache, instance.vtable, index, isolate, context);
}

/// `learn` of a node's interface that `context` has a prepared object of.
fn learnInterface(cache: *WrapperCache, vtable: *const runtime.VTable, index: u16, isolate: *ffi.Isolate, context: *ffi.Context) void {
    if (!cache.in_realm_map or cache.world or cache.detached_holder != null) return;
    const table = &cache.plain;
    if (table.objects.knows(vtable)) return;
    const registry = node_wrappers.registryOf(isolate) orelse return;
    if (registry.ended) return;
    const prepared = ffi.v8_Context_PreparedObject(context, index) orelse return;
    table.objects.put(cache.allocator, vtable, prepared, {}) catch {
        ffi.v8_Object_Dispose(prepared);
        return;
    };
    if (table.objects.isolate != null) return;
    table.registry = registry;
    table.objects.isolate = isolate;
    table.next_open = registry.open_tables;
    registry.open_tables = table;
}

/// `openTable` of a realm that may have wrapped no node yet: a page of components may make nothing but custom elements, each of which has the
/// object of its class for its wrapper, and no copy. It is opened with `vtable`'s interface, a node's, whose prepared object is made with
/// the first object that the binding makes of it. Null for a realm whose nodes take the long way (`learn`). May collect; for an attached
/// realm of `isolate`, the current one.
pub inline fn openedTable(isolate: *ffi.Isolate, realm: runtime.Context, vtable: *const runtime.VTable) ?*Table {
    return openTable(isolate, realm) orelse openWith(isolate, realm, vtable);
}

noinline fn openWith(isolate: *ffi.Isolate, realm: runtime.Context, vtable: *const runtime.VTable) ?*Table {
    const isolate_templates = @import("isolate_templates.zig");
    const cache: *WrapperCache = @ptrCast(@alignCast(realm.getV8WrapperCacheStorage() orelse return null));
    const context: *ffi.Context = @ptrCast(@alignCast(realm.engine_ctx orelse return null));
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return null;
    const registered = isolate_templates.registeredFor(storage, vtable) orelse return null;
    const made = ffi.v8_FunctionTemplate_NewWrapper(registered.template, context, registered.index) orelse return null;
    ffi.v8_Object_Dispose(made);
    learnInterface(cache, vtable, registered.index, isolate, context);
    return openTable(isolate, realm);
}
