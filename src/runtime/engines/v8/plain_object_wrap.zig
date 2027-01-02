//! The wrapper of an object that is no node, made in one entry into V8 (GitHub #650): what plain_node_wrap.zig does for
//! nodes.
//!
//! Native code makes an object - a DOMRect, a NodeList, a MutationRecord, the event of a click - and script is handed it.
//! What the wrapper is made from is known by then: its realm's prepared object of the interface (v8_wrapper.cpp
//! `preparedObject`), a record of its realm's cache (wrapper_cache.zig `Cell`). The binding found each again for every
//! wrap: the realm by its context's id, the cache through the realm, the interface by its name's key, the object's record
//! three times; and it held the new object by a strong handle until the record had it. The first wrap of an interface in a
//! realm, made that long way (template_registry.wrapInstanceAsV8Object), leaves a note in the realm's `Table`; every later
//! one takes the path below: a few tests, a record, and one call that copies the prepared object and links it
//! (v8_PlatformWrapper_MakePlain).
//!
//! Blink's V8DOMWrapper::CreateWrapper is the same: the realm's boilerplate object of the interface, cloned
//! (V8PerContextData::CreateWrapperFromCache), its native pointer set, and one traced reference in the object itself
//! (DOMDataStore::SetWrapper). WebKit's createWrapper takes the realm's Structure of the interface and allocates the
//! wrapper with its Ref inside (bindings/js/JSDOMWrapperCache.h); Gecko's Wrap finds the prototype by the interface's slot
//! on the global object (dom/bindings/BindingUtils.h).
//!
//! ## What takes the long way
//!
//! The table names no interface whose wrapper is more than a copy: a Window's is its realm's global, a Location's a proxy,
//! an interface with members added per realm gets them there. An object whose realm has ended, is detached or belongs to
//! another agent finds no open table. An isolated world's wrapper is its world cache's record and never asks here
//! (conversions.instanceToV8InWorld asks for the main world alone). And an object something waits for asks its cache
//! (`WrapperCache.wrapWaits`): a keep or an edge from before script saw it, a wrapper it has in another world -
//! `setConstructed` sees to each.
//!
//! ## A constructor's object
//!
//! `new Event('x')`: V8 makes the object and calls the binding with it (`HandleApiConstruct`), and what the binding needs
//! is the same - but the realm is not known from an object native code made. The object V8 made says it: a copy of what
//! the interface's template gives in one realm, its map is the map of that realm's prepared object, and no other realm's,
//! no subclass's and no isolated world's object has it. So an agent keeps the constructors its realms were called by
//! (`Constructors`), and the object's map leads the call to its own. The object is then linked and held as a copy is, by
//! v8_PlatformWrapper_TakeReceiver. Blink's constructor callback finds its realm from the function's context, and links the
//! same receiver (V8DOMWrapper::AssociateObjectWithWrapper).
//!
//! It is young there: nothing but its record stands beside it before a collection finds it alive (young_objects.zig).
//!
//! ## The death
//!
//! As any other record's: its finalizer, at the agent's next safe point (wrapper_cache.zig `died`).

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const runtime = @import("runtime");
const ffi = @import("ffi.zig");
const layout = @import("v8_layout.zig");
const dom_algorithm = @import("dom_algorithm.zig");
const wrapper_cache = @import("wrapper_cache.zig");
const young_objects = @import("young_objects.zig");
const WrapperCache = wrapper_cache.WrapperCache;
const Outside = @import("interface_bindings.zig").Outside;

/// What a wrap needs to know of an interface beside the realm's prepared object of it (wrapper_cache.plainFactsOf).
pub const Facts = struct {
    /// What an object of it puts into its agent's figure; `code` 0 when its State decides.
    held: Held,
    /// How its State decides, where one block of it does: `fixed` bytes that every object of the interface holds, and what this says
    /// of the block, which is `at` bytes into the State: a list's array. Null: `wrapper_cache.heldNow` goes over all of them.
    outside: ?*const fn (block: *const anyopaque) Outside = null,
    at: u32 = 0,
    fixed: u32 = 0,
    /// What the record of a new one says (`WrapperCache.newPlainBits`), but for what its State adds (`Outside.lone`).
    bits: u32,
    /// Its wrapper is held by a weak handle: V8 would keep it through a young collection.
    weak: bool,
    /// Its anchor traces the nodes and the values that it holds for script (VTable.trace_held_nodes).
    holds_nodes: bool,

    /// A share of the figure as its record keeps it (`Cell.Stamp.held`), and in the bytes that V8 is told of.
    pub const Held = struct {
        code: u8,
        bytes: u32,

        pub fn of(code: u8) Held {
            return .{ .code = code, .bytes = @intCast(wrapper_cache.heldOf(code)) };
        }
    };

    /// `held` and `bits` of `instance`, an object of the interface.
    inline fn of(self: *const Facts, instance: *const runtime.Instance) struct { held: Held, bits: u32 } {
        if (self.held.code != 0) return .{ .held = self.held, .bits = self.bits };
        const outside = self.outside orelse return .{ .held = .of(wrapper_cache.heldNow(instance)), .bits = self.bits };
        const told = outside(@as([*]const u8, @ptrCast(instance.state)) + self.at);
        const code = wrapper_cache.heldCode(self.fixed + told.bytes);
        if (comptime builtin.mode == .debug) invariant.assert(code == wrapper_cache.heldNow(instance), @src());
        return .{ .held = .of(code), .bits = self.bits | @as(u32, @intFromBool(told.lone)) << comptime @bitOffsetOf(wrapper_cache.Cell.Bits, "lone") };
    }

    /// `Cell.Bits.lone` of a record made for `instance` step by step.
    pub fn isLone(self: *const Facts, instance: *const runtime.Instance) bool {
        return @as(wrapper_cache.Cell.Bits, @bitCast(self.of(instance).bits)).lone;
    }
};

/// A realm's interfaces whose objects are no nodes and whose wrapper is a copy: a field of the realm's WrapperCache.
pub const Table = @import("prepared_table.zig").PreparedTable(Facts);

/// A realm's constructor of an interface, called before with nothing special about the object V8 made: the next object of
/// that map is that realm's.
pub const Constructor = struct {
    vtable: *const runtime.VTable,
    /// The realm's prepared object of the interface: BORROWED of its `Table`, whose `close` takes this out.
    prepared: *const ffi.Object,
    cache: *WrapperCache,
    realm: runtime.Context,
    /// The map of the prepared object when the constructor was put here: its place.
    map: u32,
    facts: Facts,
};

/// The constructors an agent's realms answer from the call's own words: a field of the agent's storage
/// (isolate_templates.IsolateTemplates). The map of the object V8 made says its place, so a page that constructs objects of
/// many interfaces, or in many realms, asks no more of a call than one with a single constructor.
///
/// The place only leads to a constructor; that the maps are the same (`layout.sameMap`) says it is the call's. A full
/// collection may move a map - V8 keeps them in the old space - and its constructor is then not found where the map now
/// leads: the generic callback answers that call and leaves the constructor at its new place (`add`).
pub const Constructors = struct {
    known: [places]Constructor = undefined,
    /// Which of them there are, a bit for each.
    taken: u64 = 0,

    const places = 64;
    /// How many places from its own one may be at: as many as a reader looks at.
    const reach = 4;

    inline fn placeOf(map: u32) usize {
        return (map *% 0x9E3779B9) >> comptime (@as(u6, 32) - std.math.log2_int(u32, places));
    }

    inline fn has(self: *const Constructors, at: usize) bool {
        return (self.taken >> @intCast(at)) & 1 != 0;
    }

    pub inline fn find(self: *const Constructors, vtable: *const runtime.VTable, object: layout.Tagged) ?*const Constructor {
        const place = placeOf(layout.mapOf(object));
        inline for (0..reach) |step| {
            const at = (place + step) % places;
            // None is past an empty place (`put`, `forget`).
            if (!self.has(at)) return null;
            const one = &self.known[at];
            if (one.vtable == vtable and layout.sameMap(one.prepared, object)) return one;
        }
        return null;
    }

    /// `one` is known from here, and what was known of its interface in its realm is not: its map was elsewhere.
    pub fn add(self: *Constructors, one: Constructor) void {
        self.forget(one.cache, one.vtable);
        self.put(one);
    }

    /// With every place it may take taken, the one at its own is the generic callback's again.
    fn put(self: *Constructors, one: Constructor) void {
        const place = placeOf(one.map);
        const at = for (0..reach) |step| {
            const at = (place + step) % places;
            if (!self.has(at)) break at;
        } else place;
        self.known[at] = one;
        self.taken |= @as(u64, 1) << @intCast(at);
    }

    /// `cache`'s realm's constructor of `vtable`'s interface goes, or with null all of them. The others are put again: a
    /// reader stops at an empty place.
    pub fn forget(self: *Constructors, cache: *const WrapperCache, vtable: ?*const runtime.VTable) void {
        const before = self.*;
        self.taken = 0;
        for (&before.known, 0..) |*one, at| {
            if (!before.has(at)) continue;
            if (one.cache == cache and (vtable == null or one.vtable == vtable)) continue;
            self.put(one.*);
        }
    }
};

/// The object V8 made for the construct call `info` is the wrapper of `instance` from here, which `known`'s realm just made
/// for it. On an error nothing was done. On `isolate`'s thread, in the call.
pub inline fn takeReceiver(isolate: *ffi.Isolate, info: *const ffi.FunctionCallbackInfo, known: *const Constructor, instance: *runtime.Instance) error{OutOfMemory}!void {
    const cache = known.cache;
    const facts = &known.facts;
    if (comptime builtin.mode == .debug) {
        audit(isolate, cache, instance, facts);
        invariant.assert(!cache.constructedWaits(instance), @src());
    }
    const it = facts.of(instance);
    const record = try cache.takeCell(instance, it.held.code);
    // Made by this call, for script: fresh inside a callback (finalizer_safe_point.zig).
    const made = dom_algorithm.freshStamp(isolate);
    if (!young_objects.takeReceiver(cache, info, record, made, it.bits, it.held.bytes)) try holdReceiver(cache, info, facts, record, made, it.bits, it.held.bytes);
    cache.tracedByWrapper(instance);
}

/// The object V8 made for the construct call `info` gets all that stands beside a wrapper: no young collection would ask about it. On an error
/// nothing was done, and `record` is the pool's again.
noinline fn holdReceiver(cache: *WrapperCache, info: *const ffi.FunctionCallbackInfo, facts: *const Facts, record: *wrapper_cache.Cell, made: u32, bits: u32, held: usize) error{OutOfMemory}!void {
    if (facts.holds_nodes) try listed(cache, record);
    ffi.v8_PlatformWrapper_TakeReceiver(info, @ptrCast(record), made, bits, facts.holds_nodes, held);
    if (facts.weak) cache.tookPlain(record, true) else cache.tookPlain(record, false);
}

/// The generic callback answered the construct call `info` is with `instance`: when nothing was special about it, the next
/// one of its interface and realm is answered from the call's own words. Without memory, the one after.
pub fn learnConstructor(cache: *WrapperCache, instance: *runtime.Instance, info: *const ffi.FunctionCallbackInfo, isolate: *ffi.Isolate) void {
    const storage = @import("isolate_templates.zig").getTemplateStorage(isolate) orelse return;
    const object = layout.constructed(info) orelse return;
    if (storage.constructors.find(instance.vtable, object) != null) return;
    if (prepare(cache, instance, isolate)) addConstructor(cache, instance.vtable, instance.ctx, info, isolate);
}

/// Whether `cache`'s realm has a prepared object of the interface of `instance`, one of its objects: made now if it had none. It is
/// made with the first object that the binding makes of the interface, whose wrapper a constructor's is not.
pub fn prepare(cache: *WrapperCache, instance: *runtime.Instance, isolate: *ffi.Isolate) bool {
    const isolate_templates = @import("isolate_templates.zig");
    if (cache.plain_objects.knows(instance.vtable)) return true;
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return false;
    const context: *ffi.Context = @ptrCast(@alignCast(instance.ctx.engine_ctx orelse return false));
    const registered = isolate_templates.registeredFor(storage, instance.vtable) orelse return false;
    // The prototype carries everything WebIDL puts on it, @@toStringTag among it, only with the realm's interface object: what the copies
    // are made of is given to script without its name having been read (template_registry.wrapInstanceAsV8Object builds it at the same place).
    const entry = @import("context_manager.zig").getEntry(context) orelse return false;
    @import("template_registry.zig").ensureInterfaceObjectBuilt(entry, registered.index, instance.vtable.name, isolate, context);
    const made = ffi.v8_FunctionTemplate_NewWrapper(registered.template, context, registered.index) orelse return false;
    ffi.v8_Object_Dispose(made);
    learn(cache, instance, registered.index, isolate, context);
    return cache.plain_objects.knows(instance.vtable);
}

/// The constructor of the interface of `vtable` in `realm`, whose cache `cache` is and which has a prepared object of it, is known by the
/// map of the object that V8 made for the construct call `info`, if that is the prepared one's: not a subclass's object, another
/// NewTarget's, or one given another prototype.
pub fn addConstructor(cache: *WrapperCache, vtable: *const runtime.VTable, realm: runtime.Context, info: *const ffi.FunctionCallbackInfo, isolate: *ffi.Isolate) void {
    const storage = @import("isolate_templates.zig").getTemplateStorage(isolate) orelse return;
    const table = &cache.plain_objects;
    const known = table.find(vtable) orelse return;
    const object = layout.constructed(info) orelse return;
    if (table.isolate != isolate or !layout.sameMap(known.prepared, object)) return;
    storage.constructors.add(.{ .vtable = vtable, .prepared = known.prepared, .cache = cache, .realm = realm, .map = layout.mapOf(object), .facts = known.facts });
}

/// The realm leaves its agent's map or is detached, or its cache ends: its table closes and its constructors are the
/// generic callback's again.
pub fn close(cache: *WrapperCache) void {
    if (cache.plain_objects.isolate) |isolate| if (@import("isolate_templates.zig").getTemplateStorage(isolate)) |storage| storage.constructors.forget(cache, null);
    cache.plain_objects.close(cache.allocator);
    // The storage it kept for its next objects goes: nobody asks this realm for one again.
    if (cache.dead_objects) |objects| objects.destroy();
    cache.dead_objects = null;
}

/// The wrapper of `instance`, which is no node, BORROWED (`Cell.handle`): the one it has, or a new one. Null for the long
/// way. For the main world; `isolate` is current, and `instance` lives.
pub inline fn wrap(isolate: *ffi.Isolate, instance: *runtime.Instance) ?*ffi.Object {
    const cache, const known = plainOf(isolate, instance) orelse return null;
    if (wrapper_cache.mainRecordOf(instance)) |record| return record.handle();
    return (wrapNew(.young, cache, isolate, known, instance) orelse return null).handle();
}

/// `wrap` of an object that has none yet, for a caller that notes an owner in its record: that one, settled at once (young_objects.settle).
pub inline fn firstRecord(isolate: *ffi.Isolate, instance: *runtime.Instance) ?*wrapper_cache.Cell {
    if (comptime builtin.mode == .debug) invariant.assert(wrapper_cache.mainRecordOf(instance) == null, @src());
    const cache, const known = plainOf(isolate, instance) orelse return null;
    return wrapNew(.settled, cache, isolate, known, instance);
}

inline fn plainOf(isolate: *ffi.Isolate, instance: *runtime.Instance) ?struct { *WrapperCache, *const Table.Entry } {
    const cache: *WrapperCache = @ptrCast(@alignCast(instance.ctx.getV8WrapperCacheStorage() orelse return null));
    if (cache.plain_objects.isolate != isolate) return null;
    return .{ cache, cache.plain_objects.find(instance.vtable) orelse return null };
}

/// What stands beside a new wrapper.
const Beside = enum { young, settled };

fn wrapNew(comptime beside: Beside, cache: *WrapperCache, isolate: *ffi.Isolate, known: *const Table.Entry, instance: *runtime.Instance) ?*wrapper_cache.Cell {
    if (cache.wrapWaits(instance)) return null;
    const facts = &known.facts;
    if (comptime builtin.mode == .debug) audit(isolate, cache, instance, facts);
    const it = facts.of(instance);
    // Its cache's weak processing passes the record by until it has the wrapper: the copy may collect.
    const record = cache.takeCell(instance, it.held.code) catch return null;
    if (comptime beside == .settled) {
        holdCopy(cache, isolate, known, record, it.bits, it.held.bytes) catch return null;
    } else if (!young_objects.takeCopy(cache, known.prepared, record, it.bits, it.held.bytes)) holdCopy(cache, isolate, known, record, it.bits, it.held.bytes) catch return null;
    cache.tracedByWrapper(instance);
    return record;
}

/// The object that `record` was taken for is on its realm's list of the unwrapped (`WrapperCache.tracedByWrapper`) while its wrapper gets an anchor:
/// one that is made, on the agent's C++ heap, may have V8 collect before anything leads from the wrapper to the object, and by then the object
/// may hold values for script that only its wrapper is to trace (young_objects.zig `Names.arm`).
fn listed(cache: *WrapperCache, record: *wrapper_cache.Cell) error{OutOfMemory}!void {
    cache.unwrapped_traced_owners.note(cache.allocator, record.instance, cache.walks != 0) catch |err| {
        cache.putBack(record);
        return err;
    };
}

/// A copy of the prepared object with all that stands beside a wrapper. On an error nothing was done, and `record` is the pool's again.
noinline fn holdCopy(cache: *WrapperCache, isolate: *ffi.Isolate, known: *const Table.Entry, record: *wrapper_cache.Cell, bits: u32, held: usize) error{OutOfMemory}!void {
    if (known.facts.holds_nodes) try listed(cache, record);
    ffi.v8_PlatformWrapper_MakePlain(isolate, known.prepared, @ptrCast(record), bits, known.facts.holds_nodes, held);
    if (known.facts.weak) cache.tookPlain(record, true) else cache.tookPlain(record, false);
}

/// Whether `cache`'s realm is one that `learn` leaves a prepared object in: the main world's, attached, with a table of its own.
pub fn learns(cache: *const WrapperCache) bool {
    return cache.in_realm_map and !cache.world and cache.detached_holder == null and cache.registered and cache.anchors;
}

/// Debug builds: what the long way would have found.
fn audit(isolate: *ffi.Isolate, cache: *WrapperCache, instance: *runtime.Instance, facts: *const Facts) void {
    invariant.assert(ffi.v8_Isolate_GetCurrent() == isolate, @src());
    invariant.assert(cache.in_realm_map and !cache.is_tearing_down and !cache.world and cache.detached_holder == null and cache.registered and cache.anchors, @src());
    invariant.assert(!cache.hasDeferredEdges(instance), @src());
    invariant.assert(std.meta.eql(facts.*, wrapper_cache.plainFactsOf(instance)), @src());
    @import("isolate_templates.zig").checkNotWrappedAgain(isolate, instance);
}

/// The long way made `instance` a wrapper in `context`, the main world's of the realm whose cache `cache` is, from the
/// template of the interface with registration index `index` and with no step after V8 made it: if it is an object of that
/// realm, the next of its interface needs no more than a copy. Without memory the interface is learned another time.
pub fn learn(cache: *WrapperCache, instance: *runtime.Instance, index: u16, isolate: *ffi.Isolate, context: *ffi.Context) void {
    if (!learns(cache)) return;
    // Wrapped in its own realm, not in the one that read it because its own has ended.
    if (instance.ctx.engine_ctx != @as(?*anyopaque, @ptrCast(context))) return;
    const table = &cache.plain_objects;
    if (table.knows(instance.vtable)) return;
    const prepared = ffi.v8_Context_PreparedObject(context, index) orelse return;
    table.put(cache.allocator, instance.vtable, prepared, wrapper_cache.plainFactsOf(instance)) catch {
        ffi.v8_Object_Dispose(prepared);
        return;
    };
    table.isolate = isolate;
}
