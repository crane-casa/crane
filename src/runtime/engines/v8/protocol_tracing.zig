//! The engine protocol's traced edges (design 4.12, "Platform objects"), as
//! V8 draws them: `traceChild`, `traceValue`, `tracedValue` and
//! `forgetTracedChild`.
//!
//! Blink keeps a platform object's children alive by TRACING them from the
//! owner (LocalDOMWindow::Trace visits navigator_, TreeScope::Trace visits
//! selection_); a child is then reachable exactly while its owner is, and an
//! owner and child that refer to each other still die together. V8 offers the
//! same edge to an embedder without a C++ heap: a private property on the
//! owner's wrapper holding the child's wrapper. Script cannot see a private
//! property, the collector traces it like any other, and it is no root - the
//! difference from the strong Global a `same_object.Pin` holds, which keeps
//! the child (and through its map, its realm) alive whatever becomes of the
//! owner. The binding draws this edge for every [SameObject] attribute script
//! reads (interface.zig, `recordSameObjectEdge`), and so does the owner whose
//! generated cache keeps the child it made (`drawEdge`), once for both.
//!
//! The edge needs the owner's wrapper to live as long as the owner. A Window's
//! wrapper is its realm's global object, and a Window's edges hang from what
//! that object keeps: the retained store its GlobalAnchor traces
//! (realm_global.retainedStore; V8 >= 14 gives no handle to the global object
//! itself, crbug.com/333672197) - never the WindowProxy: a navigation hands the
//! proxy to the next Window (createWindowRealm, `.window_proxy_of`), and a
//! private property set through it lands on whichever global object it
//! reaches now (LookupIterator::GetStoreTarget), where the old Window's edge
//! in a slot would replace the new Window's.
//!
//! An owner script has not seen yet gets no wrapper here (`holderOf`): its
//! edges wait, the child held strongly, in its realm's wrapper cache, which
//! draws them on the wrapper when the binding makes it - a constructor's
//! `this` or a dispatched event's first wrap. An owner an isolated world's
//! script holds is no such owner: its wrapper in its realm is made for the
//! edge (`holderForEdge`), and every world's wrapper of it keeps that one
//! (protocol_worlds.wrapped) - Blink's every-world wrapper keeping the
//! object (lane worlds2, GitHub #108).

const std = @import("std");
const builtin = @import("builtin");
const runtime = @import("runtime");
const engine = @import("engine");
const invariant = @import("invariant");

const ffi = @import("ffi.zig");
const support = @import("protocol_support.zig");
const protocol_realms = @import("protocol_realms.zig");
const protocol_worlds = @import("protocol_worlds.zig");
const protocol_agents = @import("protocol_agents.zig");
const realm_entry = @import("realm_entry.zig");
const template_registry = @import("template_registry.zig");
const WrapperCache = @import("wrapper_cache.zig").WrapperCache;
const mainRecordOf = @import("wrapper_cache.zig").mainRecordOf;
const plain_node_wrap = @import("plain_node_wrap.zig");
const plain_object_wrap = @import("plain_object_wrap.zig");
const young_objects = @import("young_objects.zig");
const waiting_realm = @import("waiting_realm.zig");

const Instance = engine.Instance;
const Context = engine.Context;
const Tracer = @import("node_wrappers.zig").Tracer;
const TracedSlot = engine.TracedSlot;

/// The private key of `slot`: a namespace of these edges' own - but a
/// [SameObject] attribute's is the binding's key for it
/// (v8_Object_LinkSameObject). Null when the name does not fit (no edge rather
/// than a truncated key two slots could share).
fn keyOf(buffer: []u8, slot: TracedSlot) ?[]const u8 {
    if (slot.same_object) return std.fmt.bufPrint(buffer, "crane:SameObject:{s}", .{slot.name}) catch null;
    return std.fmt.bufPrint(buffer, "crane:traced:{s}", .{slot.name}) catch null;
}

/// Draw `slot`'s edge, under its `key` or in its field (`fieldOf`), from
/// `object` - what `owner`'s edges hang from (`holderOf`) - to `child_wrapper`.
///
/// A [SameObject] attribute's is the binding's own link, both ways, which the
/// child's wrapper remembers: the script's read the child was made for finds
/// the pair linked. It linked them again (GitHub #767), under keys of its own.
/// A Window's edges hang from its realm's retained store, no wrapper of the
/// Window's: the edge back to the Window is the binding's to draw.
fn drawEdge(isolate: *ffi.Isolate, owner: *Instance, object: *ffi.Value, slot: TracedSlot, key: []const u8, child_wrapper: *ffi.Value) void {
    if (slot.same_object and !protocol_realms.isRealmWindow(owner)) {
        protocol_agents.countReadPath(isolate, "same_object_links");
        return ffi.v8_Object_LinkSameObject(isolate, @ptrCast(object), owner, slot.name.ptr, slot.name.len, child_wrapper);
    }
    if (fieldOf(owner, slot)) |field| {
        invariant.assert(ffi.v8_Object_SetTracedField(isolate, @ptrCast(object), field, child_wrapper), @src());
        return;
    }
    ffi.v8_Object_SetPrivateRef(@ptrCast(object), key.ptr, @intCast(key.len), child_wrapper);
}

/// The internal field `owner`'s wrapper keeps `slot`'s edge in, or null for
/// one kept by name (engine.TracedSlot.field).
fn fieldOf(owner: *Instance, slot: TracedSlot) ?u8 {
    const field = slot.field orelse return null;
    return if (field < owner.vtable.traced_fields) field else null;
}

/// The wrapper cache of `instance`'s realm, when its wrapper there is the only
/// one it can have and `isolate` - the one the thread is in - is its agent: no
/// isolated world in its realm group, a realm that is still there and is not
/// ending. Its wrapper is then read and written with no realm entered.
fn soleCacheOf(isolate: *ffi.Isolate, instance: *Instance) ?*WrapperCache {
    const realm = instance.ctx;
    if (realm.engine_ctx == null or realm_entry.agentOf(realm) != isolate) return null;
    if (protocol_worlds.realmMayHaveWorlds(realm)) return null;
    const cache: *WrapperCache = @ptrCast(@alignCast(realm.getV8WrapperCacheStorage() orelse return null));
    if (cache.is_tearing_down or !cache.in_realm_map or protocol_realms.isRealmWindow(instance)) return null;
    return cache;
}

/// `child`'s edge drawn in `owner`'s `field`, for an owner that has its
/// wrapper: true once drawn. False with nothing done: `traceChildChecked`
/// draws it the way that asks more.
///
/// A [SameObject] attribute's (`TracedSlot.same_object`) ties the two as
/// v8_Object_LinkSameObject does, which the child's record remembers, but for
/// the edge back: the slot says that its child has no need of its owner. The
/// record may outlive that owner then and name its address; the only object
/// whose read compares it is the one the child was made for.
fn drawInField(owner: *Instance, slot: TracedSlot, field: u8, child: *Instance) engine.Error!bool {
    const isolate = ffi.v8_Isolate_GetCurrent() orelse return false;
    const owner_cache = soleCacheOf(isolate, owner) orelse return false;
    const child_cache = soleCacheOf(isolate, child) orelse return false;
    const wrapper = owner_cache.get(owner) orelse return false;
    const made = child_cache.get(child) orelse try makeWrapper(isolate, child, wrapper) orelse return false;
    if (!ffi.v8_Object_SetTracedField(isolate, wrapper, field, @ptrCast(made))) return false;
    if (slot.same_object) if (mainRecordOf(child)) |record| {
        young_objects.settle(record);
        record.same_object_owner = owner;
    };
    return true;
}

/// `instance`'s wrapper, for a link the caller draws at once: BORROWED from its
/// realm's cache as `makeWrapper`'s, or a handle of the caller's own (`owned`)
/// where only the way that asks more finds it.
pub const LinkedWrapper = struct {
    wrapper: *ffi.Value,
    owned: bool,

    pub fn deinit(self: LinkedWrapper) void {
        if (self.owned) ffi.v8_Global_Dispose(self.wrapper);
    }
};

pub fn wrapperForLink(isolate: *ffi.Isolate, instance: *Instance) engine.Error!LinkedWrapper {
    if (soleCacheOf(isolate, instance)) |cache| {
        if (cache.get(instance) orelse try makeWrapper(isolate, instance, null)) |wrapper| return .{ .wrapper = @ptrCast(wrapper), .owned = false };
    }
    const wrapper: LinkedWrapper = .{ .wrapper = try support.relevantWrapper(isolate, instance), .owned = true };
    if (ffi.v8_Value_IsObject(wrapper.wrapper)) return wrapper;
    wrapper.deinit();
    return error.OperationFailed;
}

/// `instance`'s wrapper, in its own realm, for one that has none there
/// (`soleCacheOf`): BORROWED from the realm's cache, which holds it weakly, so
/// good until the engine next allocates. Making it may collect `other`, a
/// wrapper its caller has the same way: kept meanwhile. Null when there is
/// nothing to make it from - an interface with no template. A copy of the
/// realm's prepared object where that is all there is to it, as a conversion
/// makes it (conversions.instanceToV8InWorld).
fn makeWrapper(isolate: *ffi.Isolate, instance: *Instance, other: ?*ffi.Object) engine.Error!?*ffi.Object {
    var keep: ffi.WrapperKeep = .{};
    if (other) |wrapper| keep.enter(isolate, wrapper);
    defer if (other != null) keep.leave();
    const plain = if (instance.vtable.counted != null) plain_node_wrap.wrap(isolate, instance, .anywhere) else plain_object_wrap.wrap(isolate, instance);
    if (plain) |wrapper| return wrapper;
    const context: *ffi.Context = @ptrCast(@alignCast(instance.ctx.engine_ctx.?));
    return template_registry.wrapInstanceAsV8Object(instance, template_registry.getInstanceInterfaceName(instance), isolate, context) catch |err| {
        return if (err == error.OutOfMemory) error.OutOfMemory else null;
    };
}

/// engine.traceEachOther: both edges in one call into V8 when each object has
/// a field for its own; the two calls otherwise.
pub fn traceEachOther(a: *Instance, to_b: TracedSlot, b: *Instance, to_a: TracedSlot) engine.Error!void {
    if (fieldOf(a, to_b)) |a_field| if (fieldOf(b, to_a)) |b_field| {
        if (try drawInFields(a, a_field, b, b_field, to_b.same_object)) return;
    };
    try traceChildChecked(a, b, to_b);
    try traceChildChecked(b, a, to_a);
    const protocol = @import("protocol.zig");
    if (!protocol.hasWrapper(a) or !protocol.hasWrapper(b)) return error.OutOfMemory;
}

fn drawInFields(a: *Instance, a_field: u8, b: *Instance, b_field: u8, same_object: bool) engine.Error!bool {
    const isolate = ffi.v8_Isolate_GetCurrent() orelse return false;
    const a_cache = soleCacheOf(isolate, a) orelse return false;
    const b_cache = soleCacheOf(isolate, b) orelse return false;
    const b_found = b_cache.get(b);
    const a_wrapper = a_cache.get(a) orelse try makeWrapper(isolate, a, b_found) orelse return false;
    const b_wrapper = b_found orelse try makeWrapper(isolate, b, a_wrapper) orelse return false;
    return ffi.v8_Object_TraceEachOther(isolate, a_wrapper, a_field, b_wrapper, b_field, if (same_object) a else null);
}

/// What an owner's edges hang from.
const Holder = union(enum) {
    /// A Window's retained store, or an ordinary owner's wrapper: a Global
    /// the caller releases (v8_Global_Dispose).
    object: *ffi.Value,
    /// An owner script has not seen yet (no wrapper in its realm): its edges
    /// wait in its realm's wrapper cache for the wrapper (`deferEdge`).
    unwrapped: *WrapperCache,
    /// Nothing to hang an edge from (a Window whose global is gone, an owner
    /// whose realm has no cache).
    none,
};

/// Where `owner`'s edges hang. Never makes a wrapper: an owner's wrapper
/// made here, before script has seen the owner, is what the collector would
/// then free the owner with - a Zig-made event before its dispatch - and a
/// constructor's `this`, cached only once the constructor returns, would
/// replace it, edges and all. A Window's edges hang from its realm's retained
/// store, which lives with its global object.
fn holderOf(owner: *Instance) Holder {
    switch (protocol_realms.tracedEdgeHolderOfWindow(owner)) {
        .retained_store => |store| return .{ .object = store },
        .gone => return .none,
        .not_a_realm_window => {},
    }
    const storage = owner.ctx.getV8WrapperCacheStorage() orelse return .none;
    const cache: *WrapperCache = @ptrCast(@alignCast(storage));
    if (cache.is_tearing_down) return .none;
    // The wrapper the owner's realm already has: the cache's handle,
    // BORROWED, so cloned for the caller to release like the others.
    const cached = cache.get(owner) orelse return .{ .unwrapped = cache };
    const wrapper = ffi.v8_Global_Clone(@ptrCast(cached)) orelse return .none;
    if (!ffi.v8_Value_IsObject(wrapper)) {
        ffi.v8_Global_Dispose(wrapper);
        return .none;
    }
    return .{ .object = wrapper };
}

/// Where an edge `owner` draws now hangs (traceChildChecked,
/// traceValueChecked): `holderOf`'s answer - but for an owner its realm has
/// not wrapped while an isolated world of its realm group has, its wrapper
/// in its realm, made here (lane worlds2, queue 143, GitHub #108). That
/// owner is no owner script has not seen: a world's script holds it, and
/// waiting for its own realm's wrapper held the child STRONGLY until a
/// teardown that never came whenever the child kept the owner - by a counted
/// hold (an SVGAnimated* value holds its element), or through the world's
/// own wrappers (a TreeWalker the world kept on its root, an event on its
/// target): the owner and its tree stayed until the realm ended. Blink waits
/// for no world's wrapper: every world's wrapper keeps the object, whose
/// Trace visits its children (DOMDataStore's ephemeron map and the inline
/// main-world wrapper, platform/bindings/dom_data_store.h, dom_data_store.cc
/// DOMDataStore::Trace, script_wrappable.cc ScriptWrappable::Trace;
/// chromium 58b238199b93, BSD-3: the design, read - no code). Crane's object
/// is the wrapper made here, which every world's wrapper of the owner keeps
/// and is kept by: a node's through the walk (node_wrappers.traceHolder),
/// any other's by the links its wrap draws (protocol_worlds.wrapped). The
/// caller has `owner`'s realm entered, so the wrap is in that realm.
/// OutOfMemory when the wrap ran out; a wrap refused for any other reason
/// leaves the wait, as before.
fn holderForEdge(isolate: *ffi.Isolate, owner: *Instance) engine.Error!Holder {
    const holder = holderOf(owner);
    if (holder != .unwrapped) return holder;
    if (!protocol_worlds.realmMayHaveWorlds(owner.ctx) or !protocol_worlds.hasWrapperInOtherWorld(owner)) return holder;
    const made = support.relevantWrapper(isolate, owner) catch |err| {
        try onlyMemory(err);
        return holder;
    };
    if (!ffi.v8_Value_IsObject(made)) {
        ffi.v8_Global_Dispose(made);
        return holder;
    }
    return .{ .object = made };
}

/// engine.traceChildChecked: `slot`'s internal field of `owner`'s wrapper
/// (`fieldOf`), or a private property on it - its retained store, for a
/// Window - holding `child`'s wrapper, made in its
/// relevant realm if script has not seen it. An owner no realm of its group
/// has wrapped yet keeps the child strongly in its realm's wrapper cache
/// until it gets one; an owner an isolated world wrapped gets its wrapper in
/// its realm made for the edge (`holderForEdge`).
///
/// The failure reported is Crane's own bookkeeping running out of memory
/// (lane traceerr1; ruling traceerr1-2): the child's wrapper cache record,
/// or the hold an owner script has not seen keeps its child in. The edge
/// itself, a private property on V8's heap, cannot fail but by ending the
/// process, as in the browsers. A wrap that ran out of memory left the child
/// unwrapped (template_registry's discarded bind), so its owner still owns
/// it. What fails for any other reason - a realm being torn down, which
/// wraps nothing more, an object with no template - draws no edge and is no
/// failure, as before (`onlyMemory`).
///
/// An owner script has not seen keeps its child in its realm's wrapper
/// cache, whose storage for the edge is reserved BEFORE the child is wrapped
/// (WrapperCache.reserveDeferredEdge): a failure there wraps nothing, and a
/// wrap that succeeds is always kept.
pub fn traceChildChecked(owner: *Instance, child: *Instance, slot: TracedSlot) engine.Error!void {
    const field = fieldOf(owner, slot);
    if (field) |f| if (try drawInField(owner, slot, f, child)) return;
    var buffer: [128]u8 = undefined;
    // A slot name too long for a key is a caller's bug, never memory: no
    // edge rather than one two slots could share.
    const key = keyOf(&buffer, slot) orelse return error.OperationFailed;
    if (try waiting_realm.trace(owner, child, slot)) return;
    // An owner whose realm ended has no wrapper left to hang an edge from.
    if (owner.ctx.engineContext() == null) return;
    // The owner's realm, entered: SetPrivate needs a context, and the edge is
    // the owner's.
    const entered = support.enter(owner.ctx) catch |err| return onlyMemory(err);
    defer entered.leave();
    // What the edge hangs from, held for the length of the call: a Global of
    // the owner's wrapper (or its Window's retained store), so nothing made
    // below can collect it.
    const holder = try holderForEdge(entered.isolate, owner);
    defer switch (holder) {
        .object => |object| ffi.v8_Global_Dispose(object),
        .unwrapped, .none => {},
    };
    // An unwrapped owner's edge storage first, so a failure wraps nothing.
    if (holder == .unwrapped) try holder.unwrapped.reserveDeferredEdge(owner, key, field);
    // The child's wrapper, held for the length of the call too.
    const child_wrapper = support.relevantWrapper(entered.isolate, child) catch |err| {
        if (holder == .unwrapped) holder.unwrapped.cancelDeferredEdge(owner, key);
        return onlyMemory(err);
    };
    if (!ffi.v8_Value_IsObject(child_wrapper)) {
        ffi.v8_Global_Dispose(child_wrapper);
        if (holder == .unwrapped) holder.unwrapped.cancelDeferredEdge(owner, key);
        return;
    }
    switch (holder) {
        .object => |object| {
            defer ffi.v8_Global_Dispose(child_wrapper);
            drawEdge(entered.isolate, owner, object, slot, key, child_wrapper);
        },
        // The cache takes the child's Global over, on failure too.
        .unwrapped => |cache| try cache.fillDeferredEdge(owner, key, child_wrapper),
        .none => ffi.v8_Global_Dispose(child_wrapper),
    }
}

/// engine.traceChildFromWrappers (lane isoedge1, queue 124, GitHub #91;
/// [ruling isoedge1-1]): the private property `traceChildChecked` sets, on
/// EVERY wrapper `owner` has - its realm's (`holderOf`: a Window's retained
/// store) and each other realm's of its group
/// (protocol_worlds.setPrivateOnOtherWorldWrappers) - and never a wait: an
/// owner its realm has not wrapped holds nothing in its realm's cache
/// (`holderOf`'s `.unwrapped` is no holder here). The wait was what kept a
/// live collection of an owner only an isolated world wrapped: it held the
/// collection strongly, the collection held its owner, and the owner's
/// teardown that ends the wait never came. Blink keeps an object from any
/// world's wrapper (platform/bindings/dom_data_store.h: the main world's
/// inline, the others' in an ephemeron map), and its collections from the
/// object (core/dom/node_lists_node_data.h's Members).
///
/// The child's wrapper is made once, before any edge, and only for an
/// owner some wrapper of which can hold it: its failure changes nothing.
pub fn traceChildFromWrappers(owner: *Instance, child: *Instance, slot: TracedSlot) engine.Error!engine.TracedFrom {
    invariant.assert(slot.field == null, @src());
    if (owner.ctx.engine_ctx == null) return .none;
    const entered = support.enter(owner.ctx) catch |err| {
        try onlyMemory(err);
        return .none;
    };
    defer entered.leave();
    // The owner's realm's wrapper, held for the length of the call.
    const holder = holderOf(owner);
    defer switch (holder) {
        .object => |object| ffi.v8_Global_Dispose(object),
        .unwrapped, .none => {},
    };
    const own = holder == .object;
    // Another realm's: one load while the Browser has made no world.
    const others = protocol_worlds.realmMayHaveWorlds(owner.ctx) and protocol_worlds.hasWrapperInOtherWorld(owner);
    if (!own and !others) return .none;
    // The child's wrapper, held for the length of the call.
    const child_wrapper = support.relevantWrapper(entered.isolate, child) catch |err| {
        try onlyMemory(err);
        return .none;
    };
    defer ffi.v8_Global_Dispose(child_wrapper);
    if (!ffi.v8_Value_IsObject(child_wrapper)) return .none;
    // The walk visits the owner from any wrapper of its tree and names the
    // child's. An owner that only isolated worlds have wrapped keeps the child by
    // their wrappers' edges, as every child: the binding ties the world's own
    // wrapper of it to them.
    if (slot.by_walk and own and @import("wrapper_cache.zig").keepByWalk(child)) {
        ffi.v8_Value_NoteSameObjectOwner(entered.isolate, child_wrapper, owner);
        return .relevant_realm;
    }
    var buffer: [128]u8 = undefined;
    // A slot name too long for a key is a caller's bug, never memory.
    const key = keyOf(&buffer, slot) orelse return error.OperationFailed;
    if (own) drawEdge(entered.isolate, owner, holder.object, slot, key, child_wrapper);
    // Each other realm's wrapper read now: making the child's wrapper may
    // have collected one. Always in these edges' own namespace: a world's
    // binding keeps the world's own wrapper of the child under the attribute's
    // key.
    var world_buffer: [128]u8 = undefined;
    const world_key = keyOf(&world_buffer, .{ .name = slot.name }) orelse return error.OperationFailed;
    const drawn = if (others) protocol_worlds.setPrivateOnOtherWorldWrappers(owner, world_key, child_wrapper) else 0;
    if (own) return .relevant_realm;
    return if (drawn > 0) .other_worlds else .none;
}

/// The checked operations' failure: out of memory only. Anything else a
/// step here meets - a realm being torn down, another agent's object - is
/// what the void forms answered with no edge and no failure, and still is.
fn onlyMemory(err: engine.Error) engine.Error!void {
    if (err == error.OutOfMemory) return error.OutOfMemory;
}

/// `traceChildChecked` with its failure dropped, for wrapper_cache's
/// keepOpaqueRoot (engine.keepOpaqueRoot's member that is not a node) until
/// that operation reports failure itself: DEBT, counted by
/// `zig build lint-traced-edges` (lane traceerr1).
pub fn traceChild(owner: *Instance, child: *Instance, slot: TracedSlot) void {
    traceChildChecked(owner, child, slot) catch {};
}

/// engine.traceValueChecked: a private property on `owner`'s wrapper - its
/// retained store, for a Window - holding `value` (a platform object as its
/// wrapper in its relevant realm), in `traceChildChecked`'s namespace. An
/// owner no realm of its group has wrapped yet keeps the value strongly in
/// its realm's wrapper cache until it gets one, as `traceChildChecked` does
/// - and `tracedValue` reads it there; one an isolated world wrapped gets
/// its wrapper in its realm made for the edge (`holderForEdge`). Its
/// failures are `traceChildChecked`'s.
pub fn traceValueChecked(owner: *Instance, value: engine.JSValue, slot: TracedSlot) engine.Error!void {
    invariant.assert(slot.field == null, @src());
    var buffer: [128]u8 = undefined;
    const key = keyOf(&buffer, slot) orelse return error.OperationFailed;
    if (owner.ctx.engineContext() == null) return;
    const entered = support.enter(owner.ctx) catch |err| return onlyMemory(err);
    defer entered.leave();
    const holder = try holderForEdge(entered.isolate, owner);
    defer switch (holder) {
        .object => |object| ffi.v8_Global_Dispose(object),
        .unwrapped, .none => {},
    };
    // An unwrapped owner's edge storage first, as traceChildChecked's.
    if (holder == .unwrapped) try holder.unwrapped.reserveDeferredEdge(owner, key, null);
    // Held for the length of the call, so nothing made below collects it.
    const held = support.ownGlobal(entered, value) catch |err| {
        if (holder == .unwrapped) holder.unwrapped.cancelDeferredEdge(owner, key);
        return onlyMemory(err);
    };
    switch (holder) {
        .object => |object| {
            defer ffi.v8_Global_Dispose(held);
            ffi.v8_Object_SetPrivateRef(@ptrCast(object), key.ptr, @intCast(key.len), held);
        },
        // The cache takes the Global over, on failure too.
        .unwrapped => |cache| try cache.fillDeferredEdge(owner, key, held),
        .none => ffi.v8_Global_Dispose(held),
    }
}

/// engine.valueInPlace: what the field `place` of `owner`'s wrapper holds.
pub fn valueInPlace(owner: *Instance, place: u8) ?engine.Owned {
    invariant.assert(place < owner.vtable.traced_fields, @src());
    const record = mainRecordOf(owner) orelse {
        if (builtin.mode == .debug) checkOwnerWrapperLive(owner, .{ .name = "a value in a place" });
        return null;
    };
    return support.owned(ffi.v8_Object_TracedField(ffi.v8_Isolate_GetCurrent() orelse return null, record.handle(), place) orelse return null);
}

/// engine.keepValueInPlace: the field `place` of `owner`'s wrapper holds `value` from here.
pub fn keepValueInPlace(owner: *Instance, place: u8, value: engine.JSValue) bool {
    invariant.assert(place < owner.vtable.traced_fields, @src());
    const record = mainRecordOf(owner) orelse return false;
    const held = support.handleOf(value) orelse support.lentWrapper(switch (value) {
        .instance => |instance| instance,
        else => return false,
    }) orelse return false;
    return ffi.v8_Object_SetTracedField(ffi.v8_Isolate_GetCurrent() orelse return false, record.handle(), place, held);
}

/// engine.tracedValue: the private property `traceValue` set on `owner`'s
/// wrapper, or the value waiting in its realm's wrapper cache for that
/// wrapper; null when there is neither. Never makes a wrapper.
pub fn tracedValue(owner: *Instance, slot: TracedSlot) ?engine.Owned {
    switch (directTracedValue(owner, slot)) {
        .read => |value| return value,
        .not_read => {},
    }
    var buffer: [128]u8 = undefined;
    const key = keyOf(&buffer, slot) orelse return null;
    if (owner.ctx.engine_ctx == null) return null;
    const entered = support.enter(owner.ctx) catch return null;
    defer entered.leave();
    switch (holderOf(owner)) {
        .object => |holder| {
            defer ffi.v8_Global_Dispose(holder);
            const value = ffi.v8_Object_GetPrivateRef(@ptrCast(holder), key.ptr, @intCast(key.len)) orelse return null;
            return support.owned(value);
        },
        .unwrapped => |cache| {
            if (builtin.mode == .debug) checkOwnerWrapperLive(owner, slot);
            const waiting = cache.deferredEdge(owner, key) orelse return null;
            return support.owned(ffi.v8_Global_Clone(waiting) orelse return null);
        },
        .none => return null,
    }
}

/// `tracedValue` read straight off `owner`'s wrapper (lane evt657, GitHub
/// #657): on the thread that has the owner's agent's isolate entered, for an
/// owner its realm has wrapped - every owner script reads a slot of - with the
/// slot's key the agent's own (`TracedKeys`). The same holder the old way
/// reads (`holderOf`: the realm's wrapper cache's handle) and the same read
/// in the holder's own realm (v8_Object_GetPrivateByKey reads in its creation
/// context, as the old way entered the owner's realm), so the same answer
/// from any realm or world that asks; but no realm entered, no holder handle
/// copied, the key neither formatted nor looked up in V8's registry of
/// private symbols, one property lookup where there were two. An `e.detail`
/// read cost 4,476 instructions so (linux-2, main 081f928ea). `.not_read`
/// for anything else - a realm's Window (its edges hang from its realm's
/// retained store), an owner its realm has not wrapped (the edge waits in
/// the cache), another thread, a realm ending - which the old way reads.
///
/// Blink reads CustomEvent's detail from a TraceWrapperV8Reference in the
/// object (CustomEvent::detail_, WorldSafeV8Reference), WebKit from a
/// JSValueInWrappedObject, Gecko from a JS::Heap<JS::Value>: a field read
/// each. Crane keeps the value on an edge from the wrapper (no root), and
/// this makes reading that edge as near a field read as V8's API allows.
fn directTracedValue(owner: *Instance, slot: TracedSlot) union(enum) { read: ?engine.Owned, not_read } {
    if (owner.ctx.engine_ctx == null) return .not_read;
    const isolate = realm_entry.agentOf(owner.ctx) orelse return .not_read;
    const record = protocol_agents.fastRecordOf(isolate) orelse return .not_read;
    if (protocol_realms.isRealmWindow(owner)) return .not_read;
    const storage = owner.ctx.getV8WrapperCacheStorage() orelse return .not_read;
    const cache: *WrapperCache = @ptrCast(@alignCast(storage));
    if (cache.is_tearing_down) return .not_read;
    const holder = cache.get(owner) orelse return .not_read;
    const key = record.traced_keys.of(record.allocator, isolate, slot) orelse return .not_read;
    var status: c_int = -1;
    const value = ffi.v8_Object_GetPrivateByKey(isolate, @ptrCast(holder), key, &status);
    if (status < 0) return .not_read;
    if (builtin.mode == .debug) record.read_path_counts.traced_value_direct_reads += 1;
    return .{ .read = if (value) |held| support.owned(held) else null };
}

/// The private keys of the slots an agent's script has read (lane evt657,
/// GitHub #657): `keyOf`'s key for each slot name, made by its first direct
/// read and kept on the agent's record until its end - one per slot kind, so
/// bounded by the slot names the engine has (TracedSlot values are the
/// impls' constants), never by what script does. Found by where the name's
/// bytes are (a slot name is a constant: one address for every read of it),
/// then checked against the copy kept with it: a name at an address another
/// name was at before (a name made in a buffer) is no hit, and is read the
/// old way - never with another slot's key.
pub const TracedKeys = struct {
    keys: std.AutoHashMapUnmanaged(Site, Entry) = .empty,

    const Site = struct { ptr: usize, len: usize };
    const Entry = struct { name: []u8, key: *ffi.PrivateKey };

    /// `slot`'s key, made on first use; null when it could not be made or
    /// the name's address now holds another name (the caller reads the old
    /// way).
    fn of(self: *TracedKeys, allocator: std.mem.Allocator, isolate: *ffi.Isolate, slot: TracedSlot) ?*ffi.PrivateKey {
        const site: Site = .{ .ptr = @intFromPtr(slot.name.ptr), .len = slot.name.len };
        if (self.keys.get(site)) |entry| {
            return if (std.mem.eql(u8, entry.name, slot.name)) entry.key else null;
        }
        var buffer: [128]u8 = undefined;
        const name = keyOf(&buffer, slot) orelse return null;
        const key = ffi.v8_PrivateKey_New(isolate, name.ptr, @intCast(name.len)) orelse return null;
        const owned_name = allocator.dupe(u8, slot.name) catch {
            ffi.v8_PrivateKey_Dispose(key);
            return null;
        };
        self.keys.put(allocator, site, .{ .name = owned_name, .key = key }) catch {
            allocator.free(owned_name);
            ffi.v8_PrivateKey_Dispose(key);
            return null;
        };
        return key;
    }

    /// The agent's end (protocol_agents.forgetAgent), on its thread with its
    /// isolate entered, before the isolate goes: every key released.
    pub fn deinit(self: *TracedKeys, allocator: std.mem.Allocator) void {
        var entries = self.keys.valueIterator();
        while (entries.next()) |entry| {
            ffi.v8_PrivateKey_Dispose(entry.key);
            allocator.free(entry.name);
        }
        self.keys.deinit(allocator);
        self.* = .{};
    }
};

/// THE DEBUG GUARD (lane wedge1, GitHub #604, [rulings wedge1-2,
/// wedge1-5]): a traced value read from `owner` with no wrapper in its realm
/// after the collector took the one it had while `owner` lived on - a
/// non-node instance whose finalizer is owed (instance_lifecycle.
/// wrapper_collected), a node whose last wrapper went while its counts kept
/// it (`wrapper_gone`). Whatever `owner` kept on traced edges went with that
/// wrapper: native code is reading a half-torn object, because a holder kept
/// the instance without keeping its wrapper (engine.traceChildChecked's
/// rule). A Debug build fails here, naming both; a teardown's own reads are
/// not native code using the object, and are left alone.
fn checkOwnerWrapperLive(owner: *Instance, slot: TracedSlot) void {
    const flags = runtime.instance_lifecycle.get(owner) orelse return;
    if (flags.cleanup_started) return;
    const lost = flags.wrapper_collected or (flags.wrapped and flags.wrapper_gone and owner.vtable.counted != null);
    if (!lost) return;
    std.debug.panic("#604: {s}.{s} read after the collector took the wrapper its value hung on - a native holder kept the instance without keeping its wrapper (keep it: same_object.Pin, node_holds.TaskHold, a frame's root)", .{ owner.vtable.name, slot.name });
}

/// engine.keepValueTraced on V8 (lane rc9): inline primitives take no handle;
/// heap values (.handle, .instance, .string) are kept in a HoldCell of the
/// agent's hold slab (no root in a full collection, a root in a young one).
/// A value that is a handle already is copied with no realm entered: a cell
/// belongs to the agent, which is the thread's (lane node650).
pub fn keepValueTraced(realm: Context, value: engine.JSValue) engine.Error!engine.TracedValueHold {
    if (engine.TracedValueHold.byValue(value)) |kept| return kept;
    if (support.inItsAgent(realm)) {
        if (support.handleOf(value)) |handle| return holdOf(handle);
        // A platform object that has its wrapper.
        if (value == .instance) if (support.lentWrapper(value.instance)) |wrapper| return holdOf(wrapper);
    }
    const entered = try support.enter(realm);
    defer entered.leave();
    // A handle of an agent that is not entered yet, copied as above.
    if (support.handleOf(value)) |handle| return holdOf(handle);
    // A .string or .instance: materialize as a temporary Global in its
    // relevant realm, copy into a HoldCell, then dispose the temporary Global.
    const global = try support.ownGlobal(entered, value);
    defer ffi.v8_Global_Dispose(global);
    return holdOf(global);
}

/// A traced hold of `handle`'s value (BORROWED), in the current agent's slab.
fn holdOf(handle: *ffi.Value) engine.Error!engine.TracedValueHold {
    const cell = ffi.v8_TracedHold_New(handle) orelse return error.OperationFailed;
    return .{ .traced = .{ .handle = cell } };
}

/// engine.noteUnwrappedTracedOwner on V8: register an unwrapped owner in its
/// realm's wrapper cache so full collections trace its TracedHold values until
/// it receives a wrapper; error.OutOfMemory when it could not be registered.
pub fn noteUnwrappedTracedOwner(owner: *Instance) engine.Error!void {
    return @import("wrapper_cache.zig").noteUnwrappedTracedOwner(owner);
}

/// engine.forgetUnwrappedTracedOwner on V8: remove a pending unwrapped-owner
/// registration on unwrapped teardown.
pub fn forgetUnwrappedTracedOwner(owner: *Instance) void {
    @import("wrapper_cache.zig").forgetUnwrappedTracedOwner(owner);
}

/// engine.TracedHold's value on V8: the hold's cell read through the
/// Global<Value> readers (v8_wrapper.cpp, "engine.TracedHold": one location
/// word each) - BORROWED; undefined once the collector took it (the cell was
/// written empty in that collection's pause) or the agent ended.
pub fn tracedHoldValue(hold: engine.TracedHold) engine.JSValue {
    const handle = hold.handle orelse return engine.JSValue.jsUndefined;
    compareEmpty(hold);
    if (tracedHoldIsEmpty(hold)) {
        // THE DEBUG GUARD (lane wedge1, GitHub #604, [ruling wedge1-2]): a
        // hold the collector emptied is read. Its owner's trace did not reach
        // it - its owner's wrapper died - while native code still reads the
        // value through the owner: the value is lost. A reader that expects a
        // collected hold asks `isEmpty` first, and reads nothing.
        if (builtin.mode == .debug and ffi.v8_TracedHold_WasCollected(handle)) std.debug.panic("#604: a traced hold read after the collector emptied it - its owner's wrapper died while native code still used the owner (keep the owner's wrapper: same_object.Pin, node_holds.TaskHold, a frame's root)", .{});
        return engine.JSValue.jsUndefined;
    }
    return engine.JSValue.fromHandle(handle);
}

/// engine.TracedHold.isEmpty on V8: the hold's cell starts with its reference
/// (v8_wrapper.cpp's static_asserts at HoldCell), one word as a node's wrapper
/// slot is. A Debug build asks V8 too, of each hold that is read or ended
/// (`compareEmpty`): not here, where tests that link no engine come.
pub fn tracedHoldIsEmpty(hold: engine.TracedHold) bool {
    const reference: *const engine.NodeWrapperSlot = @ptrCast(@alignCast(hold.handle orelse return true));
    return reference.isEmpty();
}

fn compareEmpty(hold: engine.TracedHold) void {
    if (builtin.mode != .debug) return;
    if (tracedHoldIsEmpty(hold) != ffi.v8_TracedHold_IsEmpty(hold.handle)) @panic("a traced hold's cell does not start with its reference: V8 answers otherwise whether it is empty (protocol_tracing.tracedHoldIsEmpty)");
}

/// engine.TracedHold.release on V8: the cell's TracedReference reset and the
/// cell given back to its agent's slab. A hold the collector took has no V8
/// handle left to reset, and one released after its agent's end makes no V8
/// call (v8_wrapper.cpp, "the agent's hold slab": the teardown order).
pub fn releaseTracedHold(hold: engine.TracedHold) void {
    compareEmpty(hold);
    ffi.v8_TracedHold_Dispose(hold.handle);
}

/// engine.traceHeld on V8: the visitor of the collection's atomic pause
/// traces the hold's TracedReference and its cell is stamped with the
/// collection's number - the pause's sweep empties every hold left unstamped
/// (V8 reports a traced reference's death in a full collection to nobody).
pub fn traceHeld(tracer: *Tracer, hold: engine.TracedHold) void {
    ffi.v8_Tracer_TraceHeld(tracer.visitor, hold.handle);
}

/// engine.traceWrapperOf on V8: a node's wrapper through its slot (and its
/// world wrappers, `traceNodeWrapper`); any other instance's wrapper through
/// the record its realm's cache keeps it by, and each isolated world's
/// (protocol_worlds.traceWorldWrappers' rule) - read-only lookups, in the
/// atomic pause. A record held by a weak Global (its wrapper was born
/// modified) is not traceable: its wrapper lives by script.
pub fn traceWrapperOf(tracer: *Tracer, instance: *Instance) void {
    if (instance.vtable.counted != null) {
        const slot = @import("node_wrappers.zig").slotOfInstance(instance) orelse return;
        @import("node_wrappers.zig").traceNodeWrapper(tracer, slot);
        return;
    }
    // The record's traced reference (WrapperCache.traceWorldEntry reads any
    // cache's record so - not only a world's).
    if (instance.ctx.getV8WrapperCacheStorage()) |storage| {
        const cache: *const WrapperCache = @ptrCast(@alignCast(storage));
        cache.traceWorldEntry(instance, tracer.visitor);
    }
    if (tracer.registry.worlds) |worlds| protocol_worlds.traceWorldWrappers(worlds, instance, tracer.visitor);
}

/// engine.wrapForWalk on V8: the record has a droppable traced reference from the
/// start (plain_object_wrap.firstRecord), which the walk traces and V8 asks in a
/// young collection whether the wrapper is an unmodified API object, and keeps it
/// whatever the binding writes on the wrapper (wrapper_cache.keepByWalk).
pub fn wrapForWalk(instance: *Instance) engine.Error!void {
    const wrapper_cache = @import("wrapper_cache.zig");
    invariant.assert(instance.vtable.counted == null, @src());
    if (wrapper_cache.mainRecordOf(instance) == null) {
        const isolate = ffi.v8_Isolate_GetCurrent() orelse return error.OperationFailed;
        if (@import("plain_object_wrap.zig").firstRecord(isolate, instance) == null) ffi.v8_Global_Dispose(try support.relevantWrapperIn(isolate, instance, engine.main_world));
    }
    _ = wrapper_cache.keepByWalk(instance);
}

/// engine.forgetTracedChild: the edge waiting for `owner`'s wrapper, if any,
/// is dropped - no engine call, only a handle released - and then, for an
/// owner that has a wrapper, the private property `traceChild` set in `slot`
/// is deleted, or its field emptied. Never makes a wrapper. Only for an owner that is done with the
/// child: a [SameObject] child's wrapper goes on naming the owner it was
/// linked to, so the owner's next read of that child would draw nothing.
///
/// An owner that may be freed unwrapped calls this from its teardown. That
/// teardown can run while the collector does (the owner's own wrapper was
/// collected); the wrapper cache removed the owner's entry before freeing it,
/// so the owner reads as unwrapped then, and nothing past the first step runs.
pub fn forgetTracedChild(owner: *Instance, slot: TracedSlot) void {
    const storage = owner.ctx.getV8WrapperCacheStorage() orelse return waiting_realm.forget(owner, slot);
    const cache: *WrapperCache = @ptrCast(@alignCast(storage));
    if (cache.is_tearing_down) return;
    const found = cache.get(owner);
    // What nearly every owner is that ends its edges here: the collector took
    // its wrapper, and them with it, and no edge of anybody's waits for one.
    if (found == null and cache.edges_before_wrap.count() == 0) return;
    var buffer: [128]u8 = undefined;
    const key = keyOf(&buffer, slot) orelse return;
    cache.forgetDeferredEdge(owner, key);
    // An owner with no wrapper has no edge on one.
    const wrapper = found orelse return;
    if (owner.ctx.engine_ctx == null) return;
    if (fieldOf(owner, slot)) |field| {
        if (realm_entry.agentOf(owner.ctx)) |isolate| if (isolate == ffi.v8_Isolate_GetCurrent()) {
            invariant.assert(ffi.v8_Object_SetTracedField(isolate, wrapper, field, null), @src());
            return;
        };
        const entered = support.enter(owner.ctx) catch return;
        defer entered.leave();
        invariant.assert(ffi.v8_Object_SetTracedField(entered.isolate, wrapper, field, null), @src());
        return;
    }
    const entered = support.enter(owner.ctx) catch return;
    defer entered.leave();
    switch (holderOf(owner)) {
        .object => |holder| {
            defer ffi.v8_Global_Dispose(holder);
            ffi.v8_Object_DeletePrivateRef(@ptrCast(holder), key.ptr, @intCast(key.len));
        },
        .unwrapped, .none => {},
    }
}
