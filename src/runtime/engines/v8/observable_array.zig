//! ObservableArray Exotic Object - the V8 half
//!
//! WebIDL 3.10 "Observable array exotic objects": a Proxy whose target is an
//! Array and whose handler - a null-prototype object - has the eight traps
//! WebIDL defines (defineProperty, deleteProperty, get,
//! getOwnPropertyDescriptor, has, ownKeys, preventExtensions, set), each
//! with its steps numbered below. It is engine machinery, so it lives in the
//! adapter; host code reaches it through the engine protocol's
//! `createObservableArray`. The backing list is the handler's, as WebIDL's
//! [[BackingList]] is: its values are in fields of the handler, or in a V8 Array
//! in one, so the collector traces them from the Proxy and none is a root
//! (`ObservableArrayState`). The handler has its Proxy in a field too, so that
//! one weak handle serves an array: V8 makes room for its handles in blocks
//! and gives none back before the isolate ends (GitHub #1138).
//!
//! The traps are here, with the backing list; what they ask of the engine's
//! own objects - the target's internal methods, a descriptor object, the
//! length conversions - is v8_wrapper.cpp's "Observable array exotic objects"
//! section, which reads each trap's arguments from its callback info and
//! answers into its return slot with no handle made. A key, and an item of an
//! ObservableArray<I>, are read where they are (v8_layout_reads.zig).
//!
//! A world has an array of its own (engine section 4.2a; `inWorld`): a Proxy and
//! a handler of its realm, whose list has that world's wrapper of each platform
//! object. The arrays that several worlds have of one attribute are one backing
//! list: each knows the next (`beside`), and a change of one is made in the
//! others at once (`tellOthers`), so a trap reads its own array alone, in a world
//! as in the page. An array that no other world has read, nearly every one there
//! is, asks one pointer for that. Blink's Proxies share the backing list object
//! and wrap an item as they are asked for it (ObservableArrayExoticObject::Wrap).
//!
//! Spec: https://webidl.spec.whatwg.org/#es-observable-array
//! (specs/whatwg/webidl.md 3.10; "is an array index" 3.9.7; the attribute
//! setter's steps 4.5.10.10). Where the browsers differ from the steps the
//! comments say how; the two places they split are the user's rulings
//! (`forward_receiver`, `descriptor_from`).

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const runtime = @import("runtime");
const engine = @import("engine");
const v8 = @import("ffi.zig");
const layout = @import("v8_layout.zig");
const conversions = @import("conversions.zig");
const protocol_conversions = @import("protocol_conversions.zig");
const protocol_support = @import("protocol_support.zig");
const protocol_worlds = @import("protocol_worlds.zig");
const Context = runtime.Context;
const JSValue = runtime.JSValue;
const EngineError = runtime.EngineError;
/// The agent records, where each agent's registry lives.
const protocol_agents = @import("protocol_agents.zig");
const context_manager = @import("context_manager.zig");

/// A value the set steps were given, converted to the array's T: for an
/// ObservableArray<I>, its platform object.
const ConvertedValue = union(enum) {
    any,
    instance: *runtime.Instance,
};

/// The state of an ObservableArray exotic object, whose number its handler has in a
/// field and which its agent's registry keeps under that (`Registry`).
///
/// WebIDL's [[BackingList]] is a slot of the Proxy's handler (WebIDL 3.10
/// "create an observable array exotic object", step 2): its values live
/// exactly as long as the array. Two halves keep it here, and every change
/// writes both, in the same step:
///
/// - the handler's list: the values as JavaScript values, in fields of the
///   handler while there is room for all of them (`inFields`) and in a V8 Array
///   in one of its fields when there is not (v8_wrapper.cpp
///   ObservableArrayField) - Proxy -> handler -> each value, edges the
///   collector traces, never a root. For an ObservableArray<any> this IS the
///   backing list; for an ObservableArray<I> it is what keeps each platform
///   object's wrapper (and so the platform object) alive for as long as the
///   array.
/// - `instances`: for an ObservableArray<I>, the backing list's IDL values -
///   for an interface type the IDL value is the platform object - in order:
///   what the owner's hooks and the host read, with no engine call. Links,
///   not holds: the list keeps each wrapper, and with it the object.
///
/// The list was native strong engine handles, each value a root: an adopted
/// CSSStyleSheet reaches its realm's native context through its map, the
/// realm reaches the array (its owner's traced slot), and the collection
/// that would have freed the list waited on the list - every popup, frame
/// or page that left a sheet adopted kept its realm for its agent's life
/// (lane hleakcss1; heap snapshots: each leaked native context reached only
/// by (Global handles) -> CSSStyleSheet). Blink splits it the same way:
/// ObservableArrayImplHelper::backing_list_ holds the IDL values (traced
/// Members), and the Proxy's target keeps the backing list object's wrapper
/// under a private property (chromium 70d757bc028e, third_party/blink/
/// renderer/platform/bindings/observable_array.cc, ObservableArrayExoticObject
/// ::Wrap; observable_array.h, ObservableArrayImplHelper::Trace).
pub const ObservableArrayState = struct {
    allocator: std.mem.Allocator,

    /// The handler, WEAK: the array's one handle, whose collection frees the
    /// state. The Proxy is in a field of it (v8_wrapper.cpp ObservableArrayField),
    /// so the collector finds the two dead together: whoever has the handler has
    /// the array - no page has, but a DevTools client is shown a Proxy's. Not
    /// empty while the array lives, nor in a trap, whose this value it is.
    handler: *v8.Object,

    /// The array was collected, and this state goes at the agent's next safe
    /// point (`unlinkCollected`).
    collected: bool = false,

    /// For an ObservableArray<I>: the backing list's platform objects, the
    /// same length and order as the handler's list (empty for <any>).
    instances: std.ArrayList(*runtime.Instance) = .empty,

    /// For an ObservableArray<any>: how many values the handler's list has.
    values: u32 = 0,

    /// The agent's registry this state is in, until the array is collected, and
    /// its number there.
    registry: ?*Registry,
    number: u32,

    /// The array's T, and its owner's algorithms (engine.createObservableArray).
    element: engine.ObservableArrayElement = .any,
    hooks: ?*const engine.ObservableArrayHooks = null,
    /// A link to the owner, with its slab generation: no hook runs for an
    /// owner that has been freed.
    owner: ?*runtime.Instance = null,
    owner_generation: u64 = 0,

    /// The world whose the array is (engine.WorldId), and the next of the arrays
    /// that other worlds have of the same list: a ring, this one in it. Null for an
    /// array that is alone.
    world: engine.WorldId = engine.main_world,
    beside: ?*ObservableArrayState = null,

    /// The handle goes with the state (its disposal ends its weak arm); the
    /// values are the list's, in the engine's heap. V8 API calls: never from a
    /// first-pass weak callback.
    fn destroyWithHandle(self: *ObservableArrayState) void {
        v8.v8_Value_Dispose(@ptrCast(self.handler));
        self.instances.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    /// The array is gone: its owner forgets the name that it has of it - the
    /// page's; it has none of another world's. Inside the collection: the hook
    /// reads the owner alone.
    fn tellCollected(self: *ObservableArrayState) void {
        self.collected = true;
        if (self.world != engine.main_world) return;
        const hooks = self.hooks orelse return;
        const tell = hooks.collected orelse return;
        tell(self.liveOwner() orelse return);
    }

    /// The ring goes on without this array.
    fn leaveOthers(self: *ObservableArrayState) void {
        const next = self.beside orelse return;
        var before = next;
        while (before.beside.? != self) before = before.beside.?;
        before.beside = if (before == next) null else next;
        self.beside = null;
    }

    /// The array of `world` that has this list; null where that world has none.
    fn arrayOf(self: *ObservableArrayState, world: engine.WorldId) ?*ObservableArrayState {
        if (self.world == world) return self;
        var other = self.beside orelse return null;
        while (other != self) : (other = other.beside.?) if (other.world == world) return other;
        return null;
    }

    /// An array of a world, and its Proxy, OWNED, which keeps it.
    const Own = struct { state: *ObservableArrayState, value: *v8.Value };

    /// The array that `world`, whose realm's context is `context`, has of this list:
    /// made now, with the list as it is, where it has none. Null where the world is
    /// the page's and it has none, and for an owner that has gone.
    fn ownOf(self: *ObservableArrayState, isolate: *v8.Isolate, context: *v8.Context, world: engine.WorldId) error{OutOfMemory}!?Own {
        if (self.arrayOf(world)) |there| return .{ .state = there, .value = v8.v8_ObservableArray_Value(there.handler) };
        const owner = self.liveOwner() orelse return null;
        if (world == engine.main_world) return null;
        const realm = context_manager.get(context) orelse return null;
        const made: *ObservableArrayState = @ptrCast(@alignCast(create(realm, .{ .element = self.element, .hooks = self.hooks, .owner = owner }) catch return error.OutOfMemory));
        const own: Own = .{ .state = made, .value = v8.v8_ObservableArray_Value(made.handler) };
        made.beside = self.beside orelse self;
        self.beside = made;
        made.follow(isolate, self);
        // It lives as long as the array that it was made for, or its world.
        protocol_worlds.keepInWorld(context, @ptrCast(self.handler), own.value);
        return own;
    }

    /// The list has changed: it is the other worlds' too. The array of a world
    /// that has ended, or of an owner that has gone, is a list by itself from here
    /// on.
    fn tellOthers(self: *ObservableArrayState) void {
        var other = self.beside orelse return;
        const isolate = v8.v8_Isolate_GetCurrent() orelse return;
        while (other != self) {
            // The collector takes none of it while its values are made.
            const held = v8.v8_ObservableArray_Value(other.handler);
            defer v8.v8_Value_Dispose(held);
            const here = other.isOwners();
            if (here) other.follow(isolate, self);
            const next = other.beside.?;
            if (!here) other.leaveOthers();
            other = next;
        }
    }

    /// Whether the owner has this array yet: it is there, and the array's world.
    fn isOwners(self: *const ObservableArrayState) bool {
        const owner = self.liveOwner() orelse return false;
        return protocol_worlds.worldRealmFor(owner.ctx, self.world) != null;
    }

    /// This array has the values that `other`, another world's, has, each as this
    /// one's world has it (protocol_worlds.acrossWorlds). With no memory for them it
    /// has none, so that the next change brings each.
    fn follow(self: *ObservableArrayState, isolate: *v8.Isolate, other: *ObservableArrayState) void {
        const count = self.followed(isolate, other) catch none: {
            v8.v8_ObservableArray_Shorten(self.handler, self.length(), 0);
            break :none 0;
        };
        self.setCount(count);
        if (self.element == .platform_object) @memcpy(self.instances.items, other.instances.items[0..count]);
    }

    fn followed(self: *ObservableArrayState, isolate: *v8.Isolate, other: *ObservableArrayState) error{OutOfMemory}!u32 {
        const count = other.length();
        try self.instances.ensureTotalCapacity(self.allocator, other.instances.items.len);
        const context = v8.v8_Object_GetCreationContext(self.handler) orelse return error.OutOfMemory;
        defer v8.v8_Context_Dispose(context);
        const values = try self.allocator.alloc(*v8.Value, count);
        defer self.allocator.free(values);
        var kept: u32 = 0;
        defer for (values[0..kept]) |value| v8.v8_Value_Dispose(value);
        while (kept < count) : (kept += 1) {
            const value = v8.v8_ObservableArray_Item(other.handler, kept, count) orelse return error.OutOfMemory;
            const own = protocol_worlds.acrossWorlds(isolate, value, context) catch |err| {
                v8.v8_Value_Dispose(value);
                return err;
            };
            if (own != null) v8.v8_Value_Dispose(value);
            values[kept] = own orelse value;
        }
        v8.v8_ObservableArray_KeepValues(self.handler, self.length(), values.ptr, count);
        return count;
    }

    fn liveOwner(self: *const ObservableArrayState) ?*runtime.Instance {
        const owner = self.owner orelse return null;
        if (runtime.SlabAllocator.generationOf(owner) != self.owner_generation) return null;
        return owner;
    }

    /// The backing list's size: an index is below 2^32 - 1, so it is a u32.
    fn length(self: *const ObservableArrayState) u32 {
        return switch (self.element) {
            .platform_object => @intCast(self.instances.items.len),
            .any => self.values,
        };
    }

    /// The backing list's value at `index` (< length) for the owner's hooks
    /// and the host: the platform object. Null for a value that is none.
    fn instanceAt(self: *const ObservableArrayState, index: u32) ?*runtime.Instance {
        switch (self.element) {
            .platform_object => return self.instances.items[index],
            .any => {
                const value = v8.v8_ObservableArray_Item(self.handler, index, self.values) orelse return null;
                defer v8.v8_Value_Dispose(value);
                // It outlives the handle: the list keeps its wrapper.
                return conversions.platformObjectOf(value);
            },
        }
    }

    /// WebIDL "set the length" for a new length at or under the size: each
    /// value from the end down to `new_length` deleted (its delete steps),
    /// then the list shortened once.
    fn removeFrom(self: *ObservableArrayState, new_length: u32) void {
        self.deleteFrom(new_length);
        v8.v8_ObservableArray_Shorten(self.handler, self.length(), new_length);
        self.setCount(new_length);
    }

    /// The list has `count` values, whose platform objects `instances` has.
    fn setCount(self: *ObservableArrayState, count: u32) void {
        switch (self.element) {
            // The length alone: what goes is not written over, as ReleaseSafe
            // writes over what a list lets go.
            .platform_object => self.instances.items.len = count,
            .any => self.values = count,
        }
    }

    /// Whether a list of `count` values is in fields of its own handler
    /// (v8_wrapper.cpp kObservableArrayRoom).
    inline fn inFields(count: u32) bool {
        return count <= layout.observable_array_fields.room;
    }

    /// WebIDL "set the indexed value" step 1 for `value`: converted to T -
    /// for an ObservableArray<I>, the platform object; null (a TypeError
    /// pending) when it is not one.
    fn convert(self: *const ObservableArrayState, isolate: *v8.Isolate, value: *v8.Value) ?ConvertedValue {
        switch (self.element) {
            .any => return .any,
            .platform_object => |brand| {
                // Its own wrapper is read where it is; any other value is asked for one.
                const wrapped = conversions.wrappedInstance(layout.wrappedValue(isolate, layout.objectOfHandle(value))) orelse conversions.platformObjectOf(value);
                if (wrapped) |instance| if (brand(instance)) return .{ .instance = instance };
                conversions.throwTypeError(isolate, "The value is not of the observable array's type");
                return null;
            },
        }
    }

    /// WebIDL "set the indexed value" steps 2-4 for the converted `value`
    /// (BORROWED: the list keeps the value itself, in the engine's heap) at
    /// `index` (<= length): the replaced value's delete steps, the owner's
    /// set steps, then the value stored - in the handler's list and, for an
    /// ObservableArray<I>, as its platform object. False, with nothing
    /// stored, when a set step threw (its exception pending) or the engine
    /// could not store it.
    fn storeIndexedValue(self: *ObservableArrayState, isolate: *v8.Isolate, index: u32, converted: ConvertedValue, value: *v8.Value) bool {
        const len = self.length();
        // Room first, so that the two halves never disagree.
        if (converted == .instance and index == len) self.instances.ensureUnusedCapacity(self.allocator, 1) catch return false;
        if (index < len) self.deleteIndexedValue(index);
        self.setSteps(index, converted) catch |err| {
            throwSetStepsError(isolate, err);
            return false;
        };
        if (!v8.v8_ObservableArray_KeepItem(self.handler, len, index, value)) return false;
        switch (converted) {
            .any => self.values = @max(self.values, index + 1),
            .instance => |instance| if (index < len) {
                self.instances.items[index] = instance;
            } else {
                self.instances.appendAssumeCapacity(instance);
            },
        }
        return true;
    }

    /// WebIDL 3.10.9 "set the length" given handler and newLen, after its
    /// steps 1-3 (ToUint32, ToNumber, the RangeError:
    /// v8_ObservableArray_ToLength) gave `uint32_len`.
    fn setTheLength(self: *ObservableArrayState, uint32_len: u32) bool {
        // 4. Let oldLen be handler.[[BackingList]]'s size.
        const old_len = self.length();
        // 5. If uint32Len > oldLen, then return false.
        if (uint32_len > old_len) return false;
        // 6. Let indexToDelete be oldLen - 1.
        // 7. While indexToDelete >= uint32Len: the delete steps for
        //    handler.[[BackingList]][indexToDelete], then the last item
        //    removed - every delete step from the end down, then the list
        //    shortened once (removeFrom). Nothing for the length it has, which
        //    Array.prototype.push and pop set after their own set or delete.
        if (uint32_len < old_len) {
            self.removeFrom(uint32_len);
            self.notifyChanged(uint32_len);
        }
        // 8. Return true.
        return true;
    }

    /// WebIDL 3.10.9 "set the indexed value" given handler, P (`index`, an
    /// array index) and V (`value`, BORROWED). Null with an exception pending
    /// (a value that is no T, a set step that threw).
    fn setTheIndexedValue(self: *ObservableArrayState, isolate: *v8.Isolate, index: u32, value: *v8.Value) ?bool {
        // 1. Let oldLen be handler.[[BackingList]]'s size.
        const old_len = self.length();
        // 2. Let index be ! ToUint32(P).
        // 3. If index > oldLen, return false.
        if (index > old_len) return false;
        // 4. Let idlValue be the result of converting V to the type given by
        //    handler.[[Type]].
        const converted = self.convert(isolate, value) orelse return null;
        // 5. If index < oldLen, then perform the algorithm steps given by
        //    handler.[[DeleteAlgorithm]], given handler.[[BackingList]][index]
        //    and index.
        // 6. Perform the algorithm steps given by handler.[[SetAlgorithm]],
        //    given idlValue and index.
        // 7. If index = oldLen, then append idlValue to handler.[[BackingList]].
        // 8. Otherwise, set handler.[[BackingList]][index] to idlValue.
        // (False from the store: a set step's error is pending - or the
        // engine could not store the value, and the trap's undefined answer
        // is a false.)
        if (!self.storeIndexedValue(isolate, index, converted, value)) return null;
        self.notifyChanged(index);
        // 9. Return true.
        return true;
    }

    /// The owner's set steps ([[SetAlgorithm]]) for the converted value at
    /// `index`, and the error they returned, not yet thrown: no engine call
    /// may run while an exception is pending, and the setter stores the
    /// values before it first (`throwSetStepsError`).
    fn setSteps(self: *ObservableArrayState, index: usize, converted: ConvertedValue) anyerror!void {
        switch (converted) {
            .any => {},
            .instance => |instance| if (self.hooks) |hooks| if (hooks.set_indexed_value) |set| if (self.liveOwner()) |owner| {
                try set(owner, index, instance);
            },
        }
    }

    /// A set step's error, thrown in the realm: a DOMException of its name
    /// (error.NotAllowedError is a NotAllowedError).
    fn throwSetStepsError(isolate: *v8.Isolate, err: anyerror) void {
        conversions.throwDOMException(isolate, @errorName(err), "The value cannot be set");
    }

    /// The platform objects in `value`, V of the attribute's setter for a T
    /// that is an interface, when converting it to sequence<T> is reading them:
    /// `value` is an Array of the current realm that iterates by default, whose
    /// items are all its own and there - its map says all of it
    /// (ffi.v8_Isolate_PlainArrayMap, v8_layout_reads.zig packedItems) - and each
    /// item is a T. No step of the text's (WebIDL 3.2.21) runs a page's code
    /// then: not the iterator, which nobody replaced; nor a getter; nor an
    /// item's conversion, which looks at an object and asks it nothing. So
    /// they are read all at once. Null for any other value, of which nothing a
    /// page could see was asked. In `room`, or - `many` - in memory of
    /// `allocator`.
    ///
    /// Blink reads the Array index by index into its backing list, each item
    /// through NativeValueTraits (ObservableArrayImplHelper::PerformAttributeSet,
    /// native_value_traits_impl.h); Gecko converts by the array's iteration
    /// into a Sequence, then sets each through the handler (the setter of its
    /// ObservableArray attributes, Codegen.py).
    fn plainItems(self: *const ObservableArrayState, isolate: *v8.Isolate, value: *v8.Value, room: *[few]*runtime.Instance, many: *std.ArrayList(*runtime.Instance)) error{OutOfMemory}!?[]const *runtime.Instance {
        const brand = switch (self.element) {
            .any => return null,
            .platform_object => |brand| brand,
        };
        const map = v8.v8_Isolate_PlainArrayMap(isolate);
        const array = layout.objectOfHandle(value);
        const items = layout.packedItems(isolate, array, map) orelse return null;
        if (comptime layout.compared) invariant.assert(v8.v8_Sequence_IteratesByDefault(value), @src());
        const instances = if (items.len <= few) room[0..items.len] else made: {
            try many.resize(self.allocator, items.len);
            break :made many.items;
        };
        for (items, instances) |item, *instance| {
            instance.* = conversions.wrappedInstance(layout.wrappedValue(isolate, layout.expand(array, item))) orelse return null;
            if (!brand(instance.*)) return null;
        }
        protocol_agents.countReadPath(isolate, "sequence_array_fast_reads");
        return instances;
    }

    /// How many new values are read on the stack.
    const few = 16;

    /// newValues of the attribute's setter, converted: how many, for an
    /// ObservableArray<I> its platform objects, and what the handler's list
    /// is to keep, BORROWED - the items of the page's own Array
    /// (`plainItems`), or these values.
    const NewValues = struct {
        count: u32,
        instances: []const *runtime.Instance,
        kept: union(enum) { items_of: *v8.Value, values: []const *v8.Value },
    };

    /// WebIDL 4.5.10.10, the setter of an attribute of an observable array
    /// type, from its step 2 on. Errors are the engine's, or a pending
    /// exception.
    fn assign(self: *ObservableArrayState, isolate: *v8.Isolate, new: NewValues) engine.Error!void {
        // Room first, so that the two halves never disagree.
        try self.instances.ensureTotalCapacity(self.allocator, new.instances.len);
        const had = self.length();
        // 2. Let oa be idlObject's attribute's backing observable array exotic
        //    object: this one.
        // 3. Set the length of oa.[[ProxyHandler]] to 0: each value's delete
        //    steps, from the last ("set the length" step 7); the list itself is
        //    written once, below.
        self.deleteFrom(0);
        // 4. Let i be 0.
        // 5. While i < newValues's size:
        //    1. Perform the algorithm steps given by
        //       oa.[[ProxyHandler]].[[SetAlgorithm]], given newValues[i] and i.
        //    2. Append newValues[i] to oa.[[ProxyHandler]].[[BackingList]].
        // A set step's error stops there and throws, the values before it
        // appended. The set steps run no script, so the appends are made after
        // them, as one store - the list ends the same - and the error is
        // thrown after the store: no engine call runs with an exception
        // pending (an API store made then lost the NotAllowedError).
        var kept: u32 = 0;
        var set_error: ?anyerror = null;
        while (kept < new.count) : (kept += 1) {
            self.setSteps(kept, if (self.element == .any) .any else .{ .instance = new.instances[kept] }) catch |err| {
                set_error = err;
                break;
            };
        }
        self.setCount(kept);
        if (self.element == .platform_object) @memcpy(self.instances.items, new.instances[0..kept]);
        switch (new.kept) {
            .items_of => |array| v8.v8_ObservableArray_KeepItems(self.handler, had, array, kept),
            .values => |values| v8.v8_ObservableArray_KeepValues(self.handler, had, values.ptr, kept),
        }
        self.notifyChanged(0);
        if (set_error) |err| {
            throwSetStepsError(isolate, err);
            return error.ExceptionPending;
        }
        // 6. Return undefined.
    }

    /// The arrays that other worlds have of the list, and the owner's `changed`
    /// hook, with the list's values now, of which those before `first` are the ones
    /// it had there.
    fn notifyChanged(self: *ObservableArrayState, first: u32) void {
        self.tellOthers();
        const hooks = self.hooks orelse return;
        const changed = hooks.changed orelse return;
        const owner = self.liveOwner() orelse return;
        switch (self.element) {
            .platform_object => changed(owner, self.instances.items, first),
            .any => {
                var values: std.ArrayList(*runtime.Instance) = .empty;
                defer values.deinit(self.allocator);
                for (0..self.values) |index| if (self.instanceAt(@intCast(index))) |instance| values.append(self.allocator, instance) catch return;
                // (Of these, the ones that are platform objects.)
                changed(owner, values.items, 0);
            },
        }
    }

    /// WebIDL "delete an indexed value": the owner's delete steps for the
    /// value at `index`.
    fn deleteIndexedValue(self: *ObservableArrayState, index: u32) void {
        const hooks = self.hooks orelse return;
        const delete = hooks.delete_indexed_value orelse return;
        const owner = self.liveOwner() orelse return;
        delete(owner, index, self.instanceAt(index) orelse return);
    }

    /// The delete steps of each value from the last down to `first` ("set the
    /// length", step 7).
    fn deleteFrom(self: *ObservableArrayState, first: u32) void {
        const hooks = self.hooks orelse return;
        if (hooks.delete_indexed_value == null) return;
        var index = self.length();
        while (index > first) {
            index -= 1;
            self.deleteIndexedValue(index);
        }
    }
};

/// newValues of an attribute's setter as V's iteration makes them (WebIDL
/// 3.2.21): each item converted to T before the next is asked for. The values
/// are held until the array has them (`release`).
const ConvertedItems = struct {
    state: *const ObservableArrayState,
    isolate: *v8.Isolate,
    values: std.ArrayList(*v8.Value) = .empty,
    instances: std.ArrayList(*runtime.Instance) = .empty,

    /// The next item, `value` (OWNED).
    fn item(self: *ConvertedItems, value: *v8.Value) engine.Error!void {
        errdefer v8.v8_Value_Dispose(value);
        const allocator = self.state.allocator;
        switch (self.state.convert(self.isolate, value) orelse return error.ExceptionPending) {
            .any => {},
            .instance => |instance| try self.instances.append(allocator, instance),
        }
        try self.values.append(allocator, value);
    }

    fn newValues(self: *const ConvertedItems) ObservableArrayState.NewValues {
        return .{ .count = @intCast(self.values.items.len), .instances = self.instances.items, .kept = .{ .values = self.values.items } };
    }

    fn release(self: *ConvertedItems) void {
        for (self.values.items) |value| v8.v8_Value_Dispose(value);
        self.values.deinit(self.state.allocator);
        self.instances.deinit(self.state.allocator);
    }
};

/// One agent's live ObservableArray states (instances B2): kept on its agent
/// record (protocol_agents.observableArraysOf), made by its first array, and
/// freed by its end (`destroy`) - whichever kind of agent it is - before its
/// isolate's last collections. Read and written on the agent's own thread
/// only, where V8 also runs the arrays' weak callbacks: no lock.
///
/// Each has a number, a place in one list, which its handler has in a field
/// (ffi.v8_ObservableArray_New): so a trap finds the state of its this value with
/// a few loads (`stateOfTrap`). The handler had the state's address, and V8 keeps
/// an address in a table of its own and gives it back in ninety instructions. A
/// number may be another array's by now, or be a page's own in an object that is
/// no handler: it leads to this array if the state's handler is that object.
pub const Registry = struct {
    allocator: std.mem.Allocator,
    places: std.ArrayList(Place) = .empty,
    /// The first place that no array has, each of which names the next.
    free: ?u32 = null,
    live: usize = 0,
    /// Where the engine has the property name "length" (ffi.v8_Isolate_LengthKey).
    length_key: u32,

    const Place = union(enum) { state: *ObservableArrayState, free: ?u32 };

    pub fn create(allocator: std.mem.Allocator) !*Registry {
        const isolate = v8.v8_Isolate_GetCurrent() orelse return error.NoIsolate;
        const self = try allocator.create(Registry);
        self.* = .{ .allocator = allocator, .length_key = v8.v8_Isolate_LengthKey(isolate) };
        return self;
    }

    /// The agent's end: every state still alive is freed, its handler's weak
    /// handle disarmed first so that no collection reaches a freed state.
    /// The agent's isolate is entered.
    pub fn destroy(self: *Registry) void {
        // Disposing each handler's Global ends its arm (no finalizer runs for
        // it later).
        for (self.places.items) |place| switch (place) {
            .state => |state| state.destroyWithHandle(),
            .free => {},
        };
        self.places.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    /// How many of the agent's arrays are alive.
    pub fn count(self: *const Registry) usize {
        return self.live;
    }

    /// A number for `state`, which is there under it from here on.
    fn add(self: *Registry, state: *ObservableArrayState) error{OutOfMemory}!u32 {
        const number = self.free orelse {
            try self.places.append(self.allocator, .{ .state = state });
            self.live += 1;
            return @intCast(self.places.items.len - 1);
        };
        self.free = self.places.items[number].free;
        self.places.items[number] = .{ .state = state };
        self.live += 1;
        return number;
    }

    /// The array of `number` is gone. Asks for no memory: V8 is collecting.
    fn remove(self: *Registry, number: u32) void {
        self.places.items[number] = .{ .free = self.free };
        self.free = number;
        self.live -= 1;
    }

    /// The state of the array whose handler is the object `handler`, which has
    /// `number` where a handler has its number; null for any other object.
    inline fn stateAt(self: *const Registry, number: i32, handler: layout.Tagged) ?*ObservableArrayState {
        if (number < 0 or @as(usize, @intCast(number)) >= self.places.items.len) return null;
        const state = switch (self.places.items[@intCast(number)]) {
            .state => |state| state,
            .free => return null,
        };
        return if (layout.objectOfHandle(state.handler) == handler) state else null;
    }

    /// Whether `state` is one of these: a Debug build's question, of a name whose
    /// state may be gone.
    fn has(self: *const Registry, state: *const ObservableArrayState) bool {
        for (self.places.items) |place| if (place == .state and place.state == state) return true;
        return false;
    }
};

/// How many ObservableArrays of the agent whose isolate this is are alive;
/// 0 for an isolate createAgent did not make. On the agent's thread.
pub fn liveCount(isolate: *v8.Isolate) usize {
    const registry = protocol_agents.observableArraysOf(isolate) orelse return 0;
    return registry.count();
}

/// The handler was collected, and the Proxy with it - V8's first pass, where no
/// V8 API may run (ffi.v8_Global_SetWeakFinalizer): the registry's entry goes, so
/// the agent's end cannot reach the state as well, and the owner is told.
fn unlinkCollected(data: ?*anyopaque, _: usize) callconv(.c) void {
    const state: *ObservableArrayState = @ptrCast(@alignCast(data orelse return));
    if (state.registry) |registry| registry.remove(state.number);
    state.registry = null;
    state.leaveOthers();
    state.tellCollected();
}

/// After that collection, at the agent's safe point (never inside V8's
/// collector: ffi.v8_Global_SetWeakFinalizer), V8 API allowed: the handle and
/// the state go. The list and its values went with the handler, in the
/// engine's heap.
fn finalizeCollected(data: ?*anyopaque, _: usize) callconv(.c) void {
    const state: *ObservableArrayState = @ptrCast(@alignCast(data orelse return));
    state.destroyWithHandle();
}

/// WebIDL 3.10 "create an observable array exotic object" in the realm `ctx`
/// (v8_wrapper.cpp v8_ObservableArray_New: steps 1-22 - an Array target, a
/// null-prototype handler with the eight traps below, the Proxy), with this
/// array's state in the handler: [[Type]] (`options.element`) and the owner's
/// [[SetAlgorithm]] and [[DeleteAlgorithm]] (`options.hooks`). Its
/// [[BackingList]] starts empty.
pub fn create(ctx: Context, options: engine.ObservableArrayOptions) !*engine.ObservableArray {
    const allocator = ctx.allocator;
    const v8_ctx: *v8.Context = ctx.getEngineContextAs(v8.Context) orelse return error.NoContext;
    const isolate = v8.v8_Isolate_GetCurrent() orelse return error.NoIsolate;

    // The agent's: its end frees what the collector has not.
    const registry = protocol_agents.observableArraysOf(isolate) orelse return error.NoAgent;
    const state = try allocator.create(ObservableArrayState);
    errdefer allocator.destroy(state);
    const number = try registry.add(state);
    errdefer registry.remove(number);
    var made_traps = false;
    const handler = v8.v8_ObservableArray_New(v8_ctx, @intCast(number), &trap_table, &made_traps) orelse return error.OutOfMemory;
    if (made_traps) protocol_agents.countReadPath(isolate, "observable_array_trap_sets");
    state.* = .{ .allocator = allocator, .handler = handler, .registry = registry, .number = number, .element = options.element, .hooks = options.hooks, .world = protocol_worlds.worldOf(ctx) };
    if (options.owner) |owner| {
        state.owner = owner;
        state.owner_generation = runtime.SlabAllocator.generationOf(owner);
    }

    // Its collection frees the state (unlinkCollected, then finalizeCollected
    // at the agent's next safe point).
    v8.v8_Global_SetWeakFinalizer(@ptrCast(handler), @ptrCast(state), unlinkCollected, finalizeCollected);
    return @ptrCast(state);
}

/// The Engine table's `createObservableArray` (WebIDL "create an observable
/// array exotic object" in `realm`). The object is the engine's: the weak
/// callback frees its state when script can no longer reach it, and the
/// agent's end frees what is left (`Registry.destroy`).
pub fn createObservableArray(realm: Context, options: engine.ObservableArrayOptions) EngineError!*engine.ObservableArray {
    return create(realm, options) catch |err| switch (err) {
        error.OutOfMemory => EngineError.OutOfMemory,
        else => EngineError.OperationFailed,
    };
}

/// `value`, an observable array that reaches script of the realm whose context
/// `context` is, a realm of `world`, which it is not of (protocol_worlds.
/// acrossWorlds): that world's own array of the same list. OWNED. Null for a value
/// that is no observable array, for one whose owner has gone, and where the page's
/// own is asked for and there is none: its owner makes that one.
pub fn inWorld(isolate: *v8.Isolate, value: *v8.Value, context: *v8.Context, world: engine.WorldId) error{OutOfMemory}!?*v8.Value {
    const number = v8.v8_ObservableArray_NumberOf(value);
    if (number < 0) return null;
    const registry = protocol_agents.observableArraysOf(isolate) orelse return null;
    const state = switch (registry.places.items[@intCast(number)]) {
        .state => |state| state,
        .free => return null,
    };
    const own = try state.ownOf(isolate, context, world) orelse return null;
    return own.value;
}

// ============================================================================
// The two choices the browsers split on (golden rule 2; both the user's
// rulings)
// ============================================================================

/// [ruling oarray2-2] (the user, 2026-11-29: spec + majority). get step 5 and set step 4 call the
/// target's [[Get]](P, Receiver) and [[Set]](P, V, Receiver) with the trap's
/// Receiver, as WebIDL 3.10.3 and 3.10.8 say - Firefox
/// (ObservableArrayProxyHandler.cpp: ForwardingProxyHandler::get/set with the
/// receiver) and Safari (JSObservableArray.cpp: a JSArray whose put keeps
/// its PutPropertySlot) do the same. false: the target as receiver, as
/// Blink's TrapGet/TrapSet (v8_target->Get(context, property)) do. With it,
/// an Array.prototype accessor's `this` is the array (or the object reading
/// through it), and a primitive Receiver (Reflect.get(array, P, 1)) is
/// walked by hand (v8_wrapper.cpp ObservableArrayOrdinaryGet; R3, the same
/// ruling).
pub const forward_receiver = true;

/// How defineProperty's step 2 reads descriptorObj (oarray2 R2).
pub const DescriptorFrom = enum {
    /// Its own fields: descriptorObj is FromPropertyDescriptor of the
    /// caller's descriptor (V8's Proxy [[DefineOwnProperty]], ES 10.5.6 step
    /// 7), so its own fields are that descriptor exactly and step 2's "!"
    /// holds - what Firefox and Safari do, neither of which hands the trap an
    /// object.
    own_fields,
    /// ToPropertyDescriptor's [[HasProperty]] reads, as the text says and
    /// Blink does (V8ObjectToPropertyDescriptor): a getter a page put on
    /// Object.prototype as "get" between the caller's conversion and the
    /// trap's makes the trap throw a TypeError ("!" notwithstanding).
    has_property,
};

/// [ruling oarray2-3] (the user, 2026-11-29): the descriptor object's own
/// fields - the caller's descriptor, as Firefox and Safari read it, which
/// keeps 3.10.1 step 2's "!" true; Chrome's [[HasProperty]] re-read and its
/// TypeError are not followed. So
/// css/cssom/adoptedstylesheets-observablearray.html "defineProperty should
/// reject accessors that become non-callable during descriptor conversion"
/// fails here as in Firefox 161 and Safari 27.2; Chrome 158 passes it
/// (wpt.fyi, 2026-11-29). The subtest asserts a throw from a "!" step.
pub const descriptor_from: DescriptorFrom = .own_fields;

// ============================================================================
// The traps (WebIDL 3.10.1-3.10.8)
// ============================================================================
//
// Each trap is a native function V8 calls with (target, P, ...) and the
// handler as its this value, whose slots are this array's state (step 1 of each:
// "Let handler be the this value"; `stateOfTrap`).
// Every argument is read in place (v8_ObservableArray_Key, the Target*
// helpers): a trap makes no handle for its target, key or data. A value a
// trap stores is read with info.get - an owned Global, released - and a
// result it makes is set into the return slot.

/// The traps, in the order v8_ObservableArray_New takes them.
const trap_table = [8]v8.FunctionCallback{
    definePropertyTrap,
    deletePropertyTrap,
    getTrap,
    getOwnPropertyDescriptorTrap,
    hasTrap,
    ownKeysTrap,
    preventExtensionsTrap,
    setTrap,
};

/// What a trap's P is: "length", an array index (WebIDL 3.9.7), or anything
/// else (a Symbol, any other String).
const Key = union(enum) {
    other,
    index: u32,
    length,

    inline fn of(state: *const ObservableArrayState, info: *const v8.FunctionCallbackInfo) Key {
        if (layout.argumentCount(info) < 2) return .other;
        // V8's own "length", which every property of that name has.
        const key: Key = if (state.registry) |registry| if (layout.argumentAddress(info, 1) == registry.length_key) .length else named(info) else named(info);
        if (comptime layout.compared) invariant.assert(std.meta.eql(key, ofAny(info)), @src());
        return key;
    }

    noinline fn named(info: *const v8.FunctionCallbackInfo) Key {
        return ofText(layout.oneByteArgument(info, 1) orelse return ofAny(info));
    }

    /// The key of the String `text`: "is an array index" (WebIDL 3.9.7) by its
    /// characters, as v8_wrapper.cpp ObservableArrayKeyOf says why.
    inline fn ofText(text: []const u8) Key {
        if (text.len == 1) {
            const digit = text[0] -% '0';
            return if (digit <= 9) .{ .index = digit } else .other;
        }
        if (std.mem.eql(u8, text, "length")) return .length;
        if (text.len == 0 or text.len > 10 or text[0] == '0') return .other;
        var index: u64 = 0;
        for (text) |c| {
            if (c < '0' or c > '9') return .other;
            index = index * 10 + (c - '0');
        }
        return if (index < std.math.maxInt(u32)) .{ .index = @intCast(index) } else .other;
    }

    /// The same, asked of the engine: a String that is kept some other way, or
    /// no String.
    fn ofAny(info: *const v8.FunctionCallbackInfo) Key {
        var index: u32 = 0;
        return switch (v8.v8_ObservableArray_Key(info, 1, &index)) {
            1 => .{ .index = index },
            2 => .length,
            else => .other,
        };
    }
};

/// The state of the array whose handler the trap's this value is (no handle). Null
/// once the agent has let its arrays go, when a trap answers undefined; and for
/// any other this value, with the TypeError pending that a method throws of an
/// object which is none of its interface's.
inline fn stateOfTrap(info: *const v8.FunctionCallbackInfo) ?*ObservableArrayState {
    const isolate = layout.isolateOf(info);
    const registry = protocol_agents.observableArraysInCall(isolate) orelse return null;
    if (layout.receiverNumber(info, layout.observable_array_fields.number, layout.observable_array_fields.count)) |number| {
        if (registry.stateAt(number, layout.receiverObject(info))) |state| return state;
    }
    refuse(isolate);
    return null;
}

noinline fn refuse(isolate: *v8.Isolate) void {
    conversions.throwTypeError(isolate, "Illegal invocation");
}

fn returnUndefined(info: *const v8.FunctionCallbackInfo) void {
    layout.returnUndefined(layout.isolateOf(info), info);
}

fn returnBoolean(info: *const v8.FunctionCallbackInfo, value: bool) void {
    layout.returnBool(layout.isolateOf(info), info, value);
}

/// WebIDL 3.10.1 defineProperty, given O, P and descriptorObj.
fn definePropertyTrap(info: *const v8.FunctionCallbackInfo) callconv(.c) void {
    // 1. Let handler be the this value.
    const state = stateOfTrap(info) orelse return;
    const key = Key.of(state, info);
    // 2. Let descriptor be ! ToPropertyDescriptor(descriptorObj) - and, for
    //    a P that is neither "length" nor an array index, step 5 (5. Return
    //    ? O.[[DefineOwnProperty]](P, descriptor)), both in
    //    v8_ObservableArray_DefineProperty.
    const key_kind: c_int = switch (key) {
        .other => 0,
        .index => 1,
        .length => 2,
    };
    var descriptor: v8.ObservableArrayDescriptor = .{};
    switch (v8.v8_ObservableArray_DefineProperty(info, key_kind, descriptor_from == .own_fields, &descriptor)) {
        // An exception is pending.
        0 => return,
        // Step 5 answered.
        2 => return,
        else => {},
    }
    defer if (descriptor.value) |value| v8.v8_Value_Dispose(value);
    switch (key) {
        .other => invariant.fail(@src(), "the key is an index or length here"),
        // 3. If P is "length", then:
        .length => {
            // 1. If IsAccessorDescriptor(descriptor) is true, then return false.
            if (descriptor.is_accessor) return returnBoolean(info, false);
            // 2. If descriptor.[[Configurable]] is present and has the value true, then return false.
            if (descriptor.has_configurable and descriptor.configurable) return returnBoolean(info, false);
            // 3. If descriptor.[[Enumerable]] is present and has the value true, then return false.
            if (descriptor.has_enumerable and descriptor.enumerable) return returnBoolean(info, false);
            // 4. If descriptor.[[Writable]] is present and has the value false, then return false.
            if (descriptor.has_writable and !descriptor.writable) return returnBoolean(info, false);
            // 5. If descriptor.[[Value]] is present, then return the result of
            //    setting the length given handler and descriptor.[[Value]].
            //    (Blink sets the length even with no [[Value]], from
            //    undefined - a RangeError; Firefox, Safari and the steps return
            //    true.)
            if (descriptor.value) |value| {
                var new_len: u32 = 0;
                if (!v8.v8_ObservableArray_ToLength(info, -1, value, &new_len)) return;
                return returnBoolean(info, state.setTheLength(new_len));
            }
            // 6. Return true.
            return returnBoolean(info, true);
        },
        // 4. If P is an array index, then:
        .index => |index| {
            // 1. If IsAccessorDescriptor(descriptor) is true, then return false.
            if (descriptor.is_accessor) return returnBoolean(info, false);
            // 2. If descriptor.[[Configurable]] is present and has the value false, then return false.
            if (descriptor.has_configurable and !descriptor.configurable) return returnBoolean(info, false);
            // 3. If descriptor.[[Enumerable]] is present and has the value false, then return false.
            if (descriptor.has_enumerable and !descriptor.enumerable) return returnBoolean(info, false);
            // 4. If descriptor.[[Writable]] is present and has the value false, then return false.
            if (descriptor.has_writable and !descriptor.writable) return returnBoolean(info, false);
            // 5. If descriptor.[[Value]] is present, then return the result of
            //    setting the indexed value given handler, P, and
            //    descriptor.[[Value]]. (Blink sets it even with no [[Value]],
            //    converting undefined - a TypeError for an interface type;
            //    Firefox, Safari and the steps return true.)
            if (descriptor.value) |value| {
                const result = state.setTheIndexedValue(info.getIsolate(), index, value) orelse return;
                return returnBoolean(info, result);
            }
            // 6. Return true.
            return returnBoolean(info, true);
        },
    }
}

/// WebIDL 3.10.2 deleteProperty, given O and P.
fn deletePropertyTrap(info: *const v8.FunctionCallbackInfo) callconv(.c) void {
    // 1. Let handler be the this value.
    const state = stateOfTrap(info) orelse return;
    switch (Key.of(state, info)) {
        // 2. If P is "length", then return false.
        .length => return returnBoolean(info, false),
        // 3. If P is an array index, then:
        .index => |index| {
            // 1. Let oldLen be handler.[[BackingList]]'s size.
            const old_len = state.length();
            // 2. Let index be ! ToUint32(P).
            // 3. If index != oldLen - 1, then return false.
            if (old_len == 0 or index != old_len - 1) return returnBoolean(info, false);
            // 4. Perform the algorithm steps given by handler.[[DeleteAlgorithm]],
            //    given handler.[[BackingList]][index] and index.
            // 5. Remove the last item from handler.[[BackingList]].
            state.removeFrom(index);
            state.notifyChanged(index);
            // 6. Return true.
            return returnBoolean(info, true);
        },
        // 4. Return ? O.[[Delete]](P).
        .other => v8.v8_ObservableArray_TargetDelete(info),
    }
}

/// WebIDL 3.10.3 get, given O, P, and Receiver.
fn getTrap(info: *const v8.FunctionCallbackInfo) callconv(.c) void {
    // 1. Let handler be the this value.
    const state = stateOfTrap(info) orelse return;
    // 2. Let length be handler.[[BackingList]]'s size.
    const length = state.length();
    switch (Key.of(state, info)) {
        // 3. If P is "length", then return length.
        .length => layout.returnInteger(info, length),
        // 4. If P is an array index, then:
        .index => |index| {
            // 1. Let index be ! ToUint32(P).
            // 2. If index >= length, then return undefined.
            if (index >= length) return returnUndefined(info);
            // 3. Let jsValue be the result of converting
            //    handler.[[BackingList]][index] to a JavaScript value.
            // 4. Assert: the above step never throws an exception.
            // 5. Return jsValue.
            // Straight from the list into the return slot: no handle made.
            const fields = layout.observable_array_fields;
            if (ObservableArrayState.inFields(length)) return layout.returnReceiverItem(info, fields.first_item, fields.room, index);
            if (state.element == .platform_object and layout.returnPackedItem(layout.isolateOf(info), info, fields.list, index)) return;
            v8.v8_ObservableArray_ReturnItem(info, index, length);
        },
        // 5. Return ? O.[[Get]](P, Receiver).
        .other => v8.v8_ObservableArray_TargetGet(info, forward_receiver),
    }
}

/// WebIDL 3.10.4 getOwnPropertyDescriptor, given O and P.
fn getOwnPropertyDescriptorTrap(info: *const v8.FunctionCallbackInfo) callconv(.c) void {
    // 1. Let handler be the this value.
    const state = stateOfTrap(info) orelse return;
    // 2. Let length be handler.[[BackingList]]'s size.
    const length = state.length();
    switch (Key.of(state, info)) {
        // 3. If P is "length", then return ! FromPropertyDescriptor(
        //    PropertyDescriptor{[[Configurable]]: false, [[Enumerable]]:
        //    false, [[Writable]]: true, [[Value]]: length }).
        .length => v8.v8_ObservableArray_ReturnLengthDescriptor(info, length),
        // 4. If P is an array index, then
        .index => |index| {
            // 1. Let index be ! ToUint32(P).
            // 2. If index >= length, then return undefined.
            if (index >= length) return returnUndefined(info);
            // 3. Let jsValue be the result of converting
            //    handler.[[BackingList]][index] to a JavaScript value.
            // 4. Assert: the above step never throws an exception.
            // 5. Return FromPropertyDescriptor(PropertyDescriptor{
            //    [[Configurable]]: true, [[Enumerable]]: true, [[Writable]]:
            //    true, [[Value]]: jsValue }).
            v8.v8_ObservableArray_ReturnElementDescriptor(info, index, length);
        },
        // 5. Return FromPropertyDescriptor(? O.[[GetOwnProperty]](P)).
        .other => v8.v8_ObservableArray_TargetGetOwnPropertyDescriptor(info),
    }
}

/// WebIDL 3.10.5 has, given O and P.
fn hasTrap(info: *const v8.FunctionCallbackInfo) callconv(.c) void {
    // 1. Let handler be the this value.
    const state = stateOfTrap(info) orelse return;
    switch (Key.of(state, info)) {
        // 2. If P is "length", then return true.
        .length => returnBoolean(info, true),
        // 3. If P is an array index, then:
        //    1. Let index be ! ToUint32(P).
        //    2. If index < handler.[[BackingList]]'s size, then return true.
        //    3. Return false.
        .index => |index| returnBoolean(info, index < state.length()),
        // 4. Return ? O.[[HasProperty]](P).
        .other => v8.v8_ObservableArray_TargetHas(info),
    }
}

/// WebIDL 3.10.6 ownKeys, given O.
fn ownKeysTrap(info: *const v8.FunctionCallbackInfo) callconv(.c) void {
    // 1. Let handler be the this value.
    const state = stateOfTrap(info) orelse return;
    // 2. Let length be handler.[[BackingList]]'s size.
    // 3-7. The strings of 0 to length - 1, then ! O.[[OwnPropertyKeys]](),
    //      as one Array (v8_ObservableArray_ReturnOwnKeys).
    v8.v8_ObservableArray_ReturnOwnKeys(info, state.length());
}

/// WebIDL 3.10.7 preventExtensions: "1. Return false." The array stays
/// extensible, so its indices can always be reported (Chrome and Firefox
/// agree; Safari's JSObservableArray lets Object.preventExtensions succeed).
fn preventExtensionsTrap(info: *const v8.FunctionCallbackInfo) callconv(.c) void {
    _ = stateOfTrap(info) orelse return;
    returnBoolean(info, false);
}

/// WebIDL 3.10.8 set, given O, P, V, and Receiver.
fn setTrap(info: *const v8.FunctionCallbackInfo) callconv(.c) void {
    // 1. Let handler be the this value.
    const state = stateOfTrap(info) orelse return;
    switch (Key.of(state, info)) {
        // 2. If P is "length", then return the result of setting the length
        //    given handler and V.
        .length => {
            // A small integer from 0 up is what both conversions make of it.
            const small = layout.smiArgument(info, 2) orelse -1;
            if (small >= 0) return returnBoolean(info, state.setTheLength(@intCast(small)));
            var new_len: u32 = 0;
            if (!v8.v8_ObservableArray_ToLength(info, 2, null, &new_len)) return;
            returnBoolean(info, state.setTheLength(new_len));
        },
        // 3. If P is an array index, then return the result of setting the
        //    indexed value given handler, P, and V.
        .index => |index| {
            if (layout.argumentCount(info) < 3) return returnBoolean(info, false);
            var word: usize = undefined;
            const result = state.setTheIndexedValue(layout.isolateOf(info), index, layout.argumentHandle(info, 2, &word)) orelse return;
            returnBoolean(info, result);
        },
        // 4. Return ? O.[[Set]](P, V, Receiver).
        .other => v8.v8_ObservableArray_TargetSet(info, forward_receiver),
    }
}

/// The state that `array` names (engine.ObservableArray): itself. Null once the
/// array is gone, when nobody should ask for it; a Debug build finds that too
/// when the state has gone since, by its agent's registry.
///
/// (It was found from the Proxy, by its handler, 1,600 instructions of a set:
/// GitHub #678.)
fn stateOf(array: *engine.ObservableArray) ?*ObservableArrayState {
    const state: *ObservableArrayState = @ptrCast(@alignCast(array));
    if (builtin.mode == .debug) if (v8.v8_Isolate_GetCurrent()) |isolate| if (protocol_agents.observableArraysOf(isolate)) |registry| {
        if (!registry.has(state)) return null;
    };
    return if (state.collected) null else state;
}

/// engine.observableArrayValue: a handle of the Proxy, which the handler has.
pub fn observableArrayValue(array: *engine.ObservableArray) engine.Error!engine.Owned {
    const state = stateOf(array) orelse return error.OperationFailed;
    return .{ .value = .{ .handle = .{ .ptr = @ptrCast(v8.v8_ObservableArray_Value(state.handler)) } } };
}

/// The Proxy of `array` as the call's return value, with no handle made. False,
/// and nothing set, for one that is gone.
pub inline fn returnTo(info: *const v8.FunctionCallbackInfo, array: *engine.ObservableArray) bool {
    return layout.returnField(info, (stateOf(array) orelse return false).handler, layout.observable_array_fields.proxy);
}

/// engine.observableArrayItems: the backing list's platform objects.
pub fn observableArrayItems(array: *engine.ObservableArray, allocator: std.mem.Allocator, out: *std.ArrayList(*runtime.Instance)) engine.Error!void {
    const state = stateOf(array) orelse return error.OperationFailed;
    switch (state.element) {
        .platform_object => try out.appendSlice(allocator, state.instances.items),
        .any => for (0..state.values) |index| if (state.instanceAt(@intCast(index))) |instance| try out.append(allocator, instance),
    }
}

/// engine.assignObservableArray: the setter steps of an attribute of an
/// observable array type with type argument T (WebIDL 4.5.10.10), given
/// `value`, V, in the current realm.
pub fn assignObservableArray(array: *engine.ObservableArray, value: JSValue) engine.Error!void {
    const isolate = v8.v8_Isolate_GetCurrent() orelse return error.OperationFailed;
    const named = stateOf(array) orelse return error.OperationFailed;
    // The array of the world that sets the attribute: the page's follows it.
    var own: ?ObservableArrayState.Own = null;
    defer if (own) |theirs| v8.v8_Value_Dispose(theirs.value);
    if (named.liveOwner()) |owner| if (protocol_worlds.realmMayHaveWorlds(owner.ctx)) {
        const context = v8.v8_Isolate_GetCurrentContext(isolate) orelse return error.OperationFailed;
        defer v8.v8_Context_Dispose(context);
        const world = protocol_worlds.worldOfContext(context);
        if (world != named.world) own = try named.ownOf(isolate, context, world);
    };
    const state = if (own) |theirs| theirs.state else named;
    // 1. Let newValues be the result of converting V to an IDL value of type
    //    sequence<T>: all of it, before the backing list changes.
    //    1. If V is not an Object, throw a TypeError.
    const given = protocol_support.handleOf(value) orelse return error.TypeError;
    var room: [ObservableArrayState.few]*runtime.Instance = undefined;
    var many: std.ArrayList(*runtime.Instance) = .empty;
    defer many.deinit(state.allocator);
    // (An Array is an Object.)
    if (try state.plainItems(isolate, given, &room, &many)) |instances| {
        return state.assign(isolate, .{ .count = @intCast(instances.len), .instances = instances, .kept = .{ .items_of = given } });
    }
    if (!v8.v8_Value_IsObject(given)) return error.TypeError;
    var converted: ConvertedItems = .{ .state = state, .isolate = isolate };
    defer converted.release();
    {
        const here: protocol_support.Here = .{ .isolate = isolate, .current = v8.v8_Isolate_GetCurrentContext(isolate) orelse return error.OperationFailed };
        defer here.deinit();
        //    2. Let method be ? GetMethod(V, %Symbol.iterator%).
        //    3. If method is undefined, throw a TypeError.
        const iteration = (try protocol_conversions.Iteration.of(here, given)) orelse return error.TypeError;
        defer iteration.release();
        //    4. Return the result of creating a sequence from V and method.
        try protocol_conversions.createSequence(here, given, iteration, state.allocator, &converted, ConvertedItems.item);
    }
    return state.assign(isolate, converted.newValues());
}

/// engine.replaceObservableArrayItems: the same steps for the host, given
/// newValues as `values` (BORROWED), an IDL value of type sequence<any>.
pub fn replaceObservableArrayItems(array: *engine.ObservableArray, values: []const JSValue) engine.Error!void {
    const state = stateOf(array) orelse return error.OperationFailed;
    const isolate = v8.v8_Isolate_GetCurrent() orelse return error.OperationFailed;
    var converted: ConvertedItems = .{ .state = state, .isolate = isolate };
    defer converted.release();
    for (values) |value| {
        const handle = protocol_support.handleOf(value) orelse return error.TypeError;
        try converted.item(v8.v8_Global_Clone(handle) orelse return error.OperationFailed);
    }
    return state.assign(isolate, converted.newValues());
}
