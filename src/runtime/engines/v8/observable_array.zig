//! ObservableArray Exotic Object - the V8 half
//!
//! WebIDL 3.10 "Observable array exotic objects": a Proxy whose target is an
//! Array and whose handler - a null-prototype object - has the eight traps
//! WebIDL defines (defineProperty, deleteProperty, get,
//! getOwnPropertyDescriptor, has, ownKeys, preventExtensions, set), each
//! with its steps numbered below. It is engine machinery, so it lives in the
//! adapter; host code reaches it through the engine protocol's
//! `createObservableArray`. The backing list is the handler's, as WebIDL's
//! [[BackingList]] is: a V8 Array in a field of the handler, so the collector
//! traces the values from the Proxy and none is a root
//! (`ObservableArrayState`).
//!
//! The traps are here, with the backing list; what they ask of the engine's
//! own objects - the target's internal methods, a descriptor object, the
//! length conversions - is v8_wrapper.cpp's "Observable array exotic objects"
//! section, which reads each trap's arguments from its callback info and
//! answers into its return slot with no handle made. A key, and an item of an
//! ObservableArray<I>, are read where they are (v8_layout_reads.zig).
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
const Context = runtime.Context;
const JSValue = runtime.JSValue;
const EngineError = runtime.EngineError;
/// The agent records, where each agent's registry lives.
const protocol_agents = @import("protocol_agents.zig");

/// A value the set steps were given, converted to the array's T: for an
/// ObservableArray<I>, its platform object.
const ConvertedValue = union(enum) {
    any,
    instance: *runtime.Instance,
};

/// The state of an ObservableArray exotic object, which its handler names in a
/// field and its agent's registry keeps.
///
/// WebIDL's [[BackingList]] is a slot of the Proxy's handler (WebIDL 3.10
/// "create an observable array exotic object", step 2): its values live
/// exactly as long as the array. Two halves keep it here, and every change
/// writes both, in the same step:
///
/// - the handler's list: the values as JavaScript values, in a V8 Array in a
///   field of the handler (v8_wrapper.cpp ObservableArrayField) - Proxy ->
///   handler -> Array -> each value, edges the collector traces, never a root.
///   For an ObservableArray<any> this IS the backing list; for an
///   ObservableArray<I> it is what keeps each platform object's wrapper (and
///   so the platform object) alive for as long as the array.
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

    /// The handler, WEAK: its collection frees the state, so nothing that has
    /// the handler finds a freed one - no page has, but a DevTools client is
    /// shown a Proxy's. Not empty while the array lives, nor in a trap, whose
    /// this value it is.
    handler: *v8.Object,

    /// The Proxy, WEAK: the array as script has it, and the host's handle of it
    /// (engine.observableArrayValue).
    proxy: *v8.Object,

    /// The Proxy was collected (`proxyCollected`): the array is gone, though a
    /// DevTools client may have its handler still.
    collected: bool = false,

    /// For an ObservableArray<I>: the backing list's platform objects, the
    /// same length and order as the handler's list (empty for <any>).
    instances: std.ArrayList(*runtime.Instance) = .empty,

    /// For an ObservableArray<any>: how many values the handler's list has.
    values: u32 = 0,

    /// The agent's registry this state is in (null for an isolate
    /// createAgent did not make, whose states only the collector frees).
    registry: ?*Registry = null,

    /// The array's T, and its owner's algorithms (engine.createObservableArray).
    element: engine.ObservableArrayElement = .any,
    hooks: ?*const engine.ObservableArrayHooks = null,
    /// A link to the owner, with its slab generation: no hook runs for an
    /// owner that has been freed.
    owner: ?*runtime.Instance = null,
    owner_generation: u64 = 0,

    /// The handles go with the state (the handler's disposal ends its weak
    /// arm); the values are the list's, in the engine's heap. V8 API calls:
    /// never from a first-pass weak callback.
    fn destroyWithHandles(self: *ObservableArrayState) void {
        v8.v8_ObservableArray_Forget(self.handler);
        v8.v8_Value_Dispose(@ptrCast(self.handler));
        v8.v8_Value_Dispose(@ptrCast(self.proxy));
        self.instances.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    /// The Proxy is gone, and the array with it: its owner forgets the name that
    /// it has of it. Inside the collection, which finds the Proxy dead before the
    /// handler or with it: the hook reads the owner alone.
    fn tellCollected(self: *ObservableArrayState) void {
        self.collected = true;
        const hooks = self.hooks orelse return;
        const tell = hooks.collected orelse return;
        tell(self.liveOwner() orelse return);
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
                const value = v8.v8_ObservableArray_Item(self.handler, index) orelse return null;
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
        v8.v8_ObservableArray_Shorten(self.handler, new_length);
        switch (self.element) {
            .platform_object => self.instances.shrinkRetainingCapacity(new_length),
            .any => self.values = new_length,
        }
    }

    /// WebIDL "set the indexed value" step 1 for `value`: converted to T -
    /// for an ObservableArray<I>, the platform object; null (a TypeError
    /// pending) when it is not one.
    fn convert(self: *const ObservableArrayState, isolate: *v8.Isolate, value: *v8.Value) ?ConvertedValue {
        switch (self.element) {
            .any => return .any,
            .platform_object => |brand| {
                if (conversions.platformObjectOf(value)) |instance| if (brand(instance)) return .{ .instance = instance };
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
        if (!v8.v8_ObservableArray_KeepItem(self.handler, index, value)) return false;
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
            self.notifyChanged();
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
        self.notifyChanged();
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
    /// `value` is an Array that iterates by default - the question
    /// protocol_conversions.createSequence asks (ffi.v8_Sequence_IteratesByDefault)
    /// - and just like the handler's list, an Array of its realm whose items
    /// are all its own and there (v8_layout_reads.zig packedItems), and each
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
        const array = layout.objectOfHandle(value);
        const list = layout.objectField(layout.objectOfHandle(self.handler), layout.observable_array_list_field);
        const items = layout.packedItems(isolate, array, list) orelse return null;
        if (!v8.v8_Sequence_IteratesByDefault(value)) return null;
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
        switch (self.element) {
            .platform_object => {
                self.instances.clearRetainingCapacity();
                self.instances.appendSliceAssumeCapacity(new.instances[0..kept]);
            },
            .any => self.values = kept,
        }
        switch (new.kept) {
            .items_of => |array| v8.v8_ObservableArray_KeepCopy(self.handler, array, kept),
            .values => |values| v8.v8_ObservableArray_KeepValues(self.handler, values.ptr, kept),
        }
        self.notifyChanged();
        if (set_error) |err| {
            throwSetStepsError(isolate, err);
            return error.ExceptionPending;
        }
        // 6. Return undefined.
    }

    /// The owner's `changed` hook, with the list's values now.
    fn notifyChanged(self: *ObservableArrayState) void {
        const hooks = self.hooks orelse return;
        const changed = hooks.changed orelse return;
        const owner = self.liveOwner() orelse return;
        switch (self.element) {
            .platform_object => changed(owner, self.instances.items),
            .any => {
                var values: std.ArrayList(*runtime.Instance) = .empty;
                defer values.deinit(self.allocator);
                for (0..self.values) |index| if (self.instanceAt(@intCast(index))) |instance| values.append(self.allocator, instance) catch return;
                changed(owner, values.items);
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
/// It was one map for the process, under a mutex every thread took - and
/// every collected array's weak callback scanned the whole map, every
/// agent's entries, to find its own; only a thread's host agent's end freed
/// what was left (context_manager.deinit), so a worker agent's arrays waited
/// for the collector.
pub const Registry = struct {
    allocator: std.mem.Allocator,
    states: std.AutoHashMapUnmanaged(*ObservableArrayState, void) = .empty,

    pub fn create(allocator: std.mem.Allocator) !*Registry {
        const self = try allocator.create(Registry);
        self.* = .{ .allocator = allocator };
        return self;
    }

    /// The agent's end: every state still alive is freed, its proxy's weak
    /// handle disarmed first so that no collection reaches a freed state.
    /// The agent's isolate is entered.
    pub fn destroy(self: *Registry) void {
        // Disposing each handler's Global ends its arm (no finalizer runs for
        // it later).
        var states = self.states.keyIterator();
        while (states.next()) |state| state.*.destroyWithHandles();
        self.states.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    /// How many of the agent's arrays are alive.
    pub fn count(self: *const Registry) usize {
        return self.states.count();
    }
};

/// How many ObservableArrays of the agent whose isolate this is are alive;
/// 0 for an isolate createAgent did not make. On the agent's thread.
pub fn liveCount(isolate: *v8.Isolate) usize {
    const registry = protocol_agents.observableArraysOf(isolate) orelse return 0;
    return registry.count();
}

/// The handler was collected - V8's first pass, where no V8 API may run
/// (ffi.v8_Global_SetWeakFinalizer): only the registry's entry goes, so the
/// agent's end cannot reach the state as well.
fn unlinkCollected(data: ?*anyopaque, _: usize) callconv(.c) void {
    const state: *ObservableArrayState = @ptrCast(@alignCast(data orelse return));
    if (state.registry) |registry| _ = registry.states.remove(state);
    state.registry = null;
}

/// After that collection, at the agent's safe point (never inside V8's
/// collector: ffi.v8_Global_SetWeakFinalizer), V8 API allowed: the two handles
/// and the state go. The list and its values went with the handler, in the
/// engine's heap.
fn finalizeCollected(data: ?*anyopaque, _: usize) callconv(.c) void {
    const state: *ObservableArrayState = @ptrCast(@alignCast(data orelse return));
    state.destroyWithHandles();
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

    const state = try allocator.create(ObservableArrayState);
    errdefer allocator.destroy(state);
    // The two Globals, handed over below.
    var made_traps = false;
    var made_handler: ?*v8.Object = null;
    const proxy = v8.v8_ObservableArray_New(v8_ctx, state, &trap_table, &made_traps, &made_handler) orelse return error.OutOfMemory;
    if (made_traps) protocol_agents.countReadPath(isolate, "observable_array_trap_sets");
    errdefer v8.v8_Object_Dispose(proxy);
    const handler = made_handler orelse return error.OutOfMemory;
    errdefer v8.v8_Object_Dispose(handler);
    state.* = .{ .allocator = allocator, .handler = handler, .proxy = proxy, .element = options.element, .hooks = options.hooks };
    if (options.owner) |owner| {
        state.owner = owner;
        state.owner_generation = runtime.SlabAllocator.generationOf(owner);
    }

    // The agent's: its end frees what the collector has not.
    if (protocol_agents.observableArraysOf(isolate)) |registry| {
        try registry.states.put(registry.allocator, state, {});
        state.registry = registry;
    }

    // The handler's collection frees the state (unlinkCollected, then
    // finalizeCollected at the agent's next safe point).
    v8.v8_Global_SetWeakFinalizer(@ptrCast(handler), @ptrCast(state), unlinkCollected, finalizeCollected);
    v8.v8_Global_SetWeak(@ptrCast(proxy), @ptrCast(state), proxyCollected);
    return @ptrCast(state);
}

/// The Proxy was collected - V8's first pass, where no V8 API may run: the
/// owner is told. Its handle goes with the state, when the handler does: not
/// before, for the Proxy keeps the handler, and the state is freed when the
/// collection that takes the handler is over (`finalizeCollected`).
fn proxyCollected(data: ?*anyopaque, _: usize) callconv(.c) void {
    const state: *ObservableArrayState = @ptrCast(@alignCast(data orelse return));
    state.tellCollected();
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
// handler as its this value; its data is this array's state (step 1 of each:
// "Let handler be the this value" - the handler's slots are the state).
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

    fn of(info: *const v8.FunctionCallbackInfo) Key {
        const text = layout.oneByteArgument(info, 1) orelse return ofAny(info);
        const key = ofText(text);
        if (comptime layout.compared) invariant.assert(std.meta.eql(key, ofAny(info)), @src());
        return key;
    }

    /// The key of the String `text`: "is an array index" (WebIDL 3.9.7) by its
    /// characters, as v8_wrapper.cpp ObservableArrayKeyOf says why.
    fn ofText(text: []const u8) Key {
        if (std.mem.eql(u8, text, "length")) return .length;
        if (text.len == 0 or text.len > 10 or (text.len > 1 and text[0] == '0')) return .other;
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

/// The array's state, from the trap's this value (no handle).
fn stateOfTrap(info: *const v8.FunctionCallbackInfo) ?*ObservableArrayState {
    const state = v8.v8_ObservableArray_State(info) orelse return null;
    return @ptrCast(@alignCast(state));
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
    const state = stateOfTrap(info) orelse return returnBoolean(info, false);
    const key = Key.of(info);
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
    const state = stateOfTrap(info) orelse return returnBoolean(info, false);
    switch (Key.of(info)) {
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
            state.notifyChanged();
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
    const state = stateOfTrap(info) orelse return returnUndefined(info);
    // 2. Let length be handler.[[BackingList]]'s size.
    const length = state.length();
    switch (Key.of(info)) {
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
            if (state.element == .platform_object and layout.returnPackedItem(layout.isolateOf(info), info, layout.observable_array_list_field, index)) return;
            v8.v8_ObservableArray_ReturnItem(info, index);
        },
        // 5. Return ? O.[[Get]](P, Receiver).
        .other => v8.v8_ObservableArray_TargetGet(info, forward_receiver),
    }
}

/// WebIDL 3.10.4 getOwnPropertyDescriptor, given O and P.
fn getOwnPropertyDescriptorTrap(info: *const v8.FunctionCallbackInfo) callconv(.c) void {
    // 1. Let handler be the this value.
    const state = stateOfTrap(info) orelse return returnUndefined(info);
    // 2. Let length be handler.[[BackingList]]'s size.
    const length = state.length();
    switch (Key.of(info)) {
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
            v8.v8_ObservableArray_ReturnElementDescriptor(info, index);
        },
        // 5. Return FromPropertyDescriptor(? O.[[GetOwnProperty]](P)).
        .other => v8.v8_ObservableArray_TargetGetOwnPropertyDescriptor(info),
    }
}

/// WebIDL 3.10.5 has, given O and P.
fn hasTrap(info: *const v8.FunctionCallbackInfo) callconv(.c) void {
    // 1. Let handler be the this value.
    const state = stateOfTrap(info) orelse return returnBoolean(info, false);
    switch (Key.of(info)) {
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
    returnBoolean(info, false);
}

/// WebIDL 3.10.8 set, given O, P, V, and Receiver.
fn setTrap(info: *const v8.FunctionCallbackInfo) callconv(.c) void {
    // 1. Let handler be the this value.
    const state = stateOfTrap(info) orelse return returnBoolean(info, false);
    switch (Key.of(info)) {
        // 2. If P is "length", then return the result of setting the length
        //    given handler and V.
        .length => {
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
/// It was found from the Proxy, by its handler (GitHub #678).
fn stateOf(array: *engine.ObservableArray) ?*ObservableArrayState {
    const state: *ObservableArrayState = @ptrCast(@alignCast(array));
    if (builtin.mode == .debug) if (v8.v8_Isolate_GetCurrent()) |isolate| if (protocol_agents.observableArraysOf(isolate)) |registry| {
        if (!registry.states.contains(state)) return null;
    };
    return if (state.collected) null else state;
}

/// engine.observableArrayValue: the state's own handle of the Proxy.
pub fn observableArrayValue(array: *engine.ObservableArray) JSValue {
    const state = stateOf(array) orelse return .undefined;
    return .{ .handle = .{ .ptr = @ptrCast(state.proxy) } };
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
    const state = stateOf(array) orelse return error.OperationFailed;
    const isolate = v8.v8_Isolate_GetCurrent() orelse return error.OperationFailed;
    // 1. Let newValues be the result of converting V to an IDL value of type
    //    sequence<T>: all of it, before the backing list changes.
    //    1. If V is not an Object, throw a TypeError.
    const given = protocol_support.handleOf(value) orelse return error.TypeError;
    if (!v8.v8_Value_IsObject(given)) return error.TypeError;
    var room: [ObservableArrayState.few]*runtime.Instance = undefined;
    var many: std.ArrayList(*runtime.Instance) = .empty;
    defer many.deinit(state.allocator);
    if (try state.plainItems(isolate, given, &room, &many)) |instances| {
        return state.assign(isolate, .{ .count = @intCast(instances.len), .instances = instances, .kept = .{ .items_of = given } });
    }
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
