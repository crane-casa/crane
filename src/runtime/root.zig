//! WebIDL Runtime Library
//!
//! This module provides runtime support for generated WebIDL bindings.
//!
//! Core Components:
//! - Instance: WebIDL interface instances with state and vtable
//! - VTable: Virtual function table for interface methods
//! - Type system: WebIDL types (DOMString, sequences, etc.)
//! - Timer: Host-agnostic timer interface for setTimeout/clearTimeout

const std = @import("std");

/// The mode this module is compiled in, which is not always its program's: the
/// bug-finding WPT runner is ReleaseSafe with Crane's modules in Debug, and says
/// so by this (GitHub #940).
pub const compiled_mode = @import("builtin").mode;

pub const Instance = @import("instance.zig").Instance;

/// CEReactions - Custom Element Reactions
///
/// The bracket every [CEReactions] member's generated delegate runs (HTML
/// 4.13.6): `const ce_scope = begin(instance); defer end(ce_scope);`. `begin`
/// pushes a new element queue onto "this object's relevant agent's custom
/// element reactions stack" - `this_object` is the member's instance, or null
/// for a static member (the agent is then the current realm's) - and returns
/// what `end` needs, captured while the receiver is certainly alive. `end`
/// pops the queue and invokes its reactions from that alone: it dereferences
/// neither the receiver nor any realm, any of which can end while the member
/// runs script (removing an iframe ends its realm and frees its Instances) -
/// the reactions run under `engine.withPendingExceptionSetAside(scope.agent,
/// ...)`, which needs only the agent. The HTML owner installs the steps once
/// at process start; the runtime tier only carries their agent-owned scope.
pub const CEReactions = @import("ce_reactions.zig");
/// The text an impl gives the exception its failing binding call throws
/// (exception_text.zig): recorded with the error, taken by the engine
/// adapter's conversion of it.
pub const exception_text = @import("exception_text.zig");
pub const VTable = @import("instance.zig").VTable;
pub const KeptAnswer = @import("instance.zig").KeptAnswer;
pub const MethodMap = @import("instance.zig").MethodMap;
pub const Method = @import("instance.zig").Method;

// State ancestry: the machinery behind Instance.stateAs, which replaces the
// derived-to-base @ptrCast in getState. See tests/runtime/state_brand_test.zig.
pub const TypeId = @import("instance.zig").TypeId;
pub const typeId = @import("instance.zig").typeId;
pub const Ancestor = @import("instance.zig").Ancestor;
pub const Ancestry = @import("instance.zig").Ancestry;
pub const Level = @import("instance.zig").Level;
pub const faultOf = @import("instance.zig").faultOf;
pub const ancestorsOf = @import("instance.zig").ancestorsOf;
pub const depthOf = @import("instance.zig").depthOf;

// Runtime context and logging
pub const Context = @import("context.zig").Context;
pub const ContextData = @import("context.zig").ContextData;
pub const Emulates = @import("context.zig").Emulates;
pub const ConsoleState = @import("context.zig").ConsoleState;
pub const createNullContext = @import("context.zig").createNullContext;
pub const Logger = @import("logger.zig").Logger;

// Realm and context type infrastructure (WHATWG HTML/WebIDL)
pub const realm = @import("realm.zig");
pub const ContextType = realm.ContextType;
pub const RealmInfo = realm.RealmInfo;
pub const Realm = realm.Realm;
pub const Intrinsics = realm.Intrinsics;
pub const LogLevel = @import("logger.zig").LogLevel;

// Environment Settings Object (WHATWG HTML §8.1.5)
pub const environment_settings = @import("environment_settings.zig");
pub const Origin = environment_settings.Origin;
pub const ConsoleValue = @import("console_value.zig").ConsoleValue;

// Engine-agnostic JavaScript value type
// Use this in impl files instead of v8.JSValue
pub const js_value = @import("js_value.zig");
pub const JSValue = js_value.JSValue;
pub const OptionalJSValue = js_value.OptionalJSValue;

// WebIDL type system
pub const types = @import("types.zig");
pub const DOMString = types.DOMString;
pub const USVString = types.USVString;
pub const ByteString = types.ByteString;

// WebIDL primitive types
pub const Boolean = types.Boolean;
pub const Long = types.Long;
pub const UnsignedLong = types.UnsignedLong;
pub const LongLong = types.LongLong;
pub const UnsignedLongLong = types.UnsignedLongLong;
pub const Float = types.Float;
pub const Double = types.Double;
pub const Any = types.Any;
pub const Object = types.Object;

// WebIDL parameterized types
pub const FrozenArray = types.FrozenArray;
pub const sequence = types.sequence;
pub const Promise = types.Promise;
pub const ObservableArray = types.ObservableArray;
pub const record = types.record;

// JavaScript built-in types (V8 provides these, we define Zig-side wrappers)
// These wrap V8's ArrayBuffer/TypedArray objects
pub const ArrayBuffer = types.ArrayBuffer;
pub const SharedArrayBuffer = types.SharedArrayBuffer;
pub const DataView = types.DataView;
pub const Int8Array = types.Int8Array;
pub const Int16Array = types.Int16Array;
pub const Int32Array = types.Int32Array;
pub const Uint8Array = types.Uint8Array;
pub const Uint8ClampedArray = types.Uint8ClampedArray;
pub const Uint16Array = types.Uint16Array;
pub const Uint32Array = types.Uint32Array;
pub const Float32Array = types.Float32Array;
pub const Float64Array = types.Float64Array;
pub const BigInt64Array = types.BigInt64Array;
pub const BigUint64Array = types.BigUint64Array;

// ArrayBufferView introspection for Streams BYOB operations
pub const arraybuffer_view = @import("arraybuffer_view.zig");

// Memory allocators
pub const SlabAllocator = @import("slab_allocator.zig").SlabAllocator;
/// The storage of dead objects of one type, for the next ones of it (GitHub #650).
pub const DeadStorage = @import("dead_storage.zig").DeadStorage;
pub const DeadObjectStorage = @import("dead_storage.zig").DeadObjectStorage;
pub const DeadBlocks = @import("dead_storage.zig").DeadBlocks;
pub const DeadOfNodes = @import("dead_storage.zig").DeadOfNodes;
/// A realm's, for its objects that are no nodes.
pub const DeadObjects = @import("dead_objects.zig").DeadObjects;
/// The interfaces whose dead objects leave their storage there.
pub const dead_object_interfaces = @import("dead_objects.zig").interfaces;
pub const ArenaAllocator = @import("arena_allocator.zig").ArenaAllocator;
/// The state arena's size classes: the scheme it uses and every scheme's classes
/// (lane perf2 batch 5; the fallback is one constant away).
pub const arena_classes = struct {
    pub const ClassScheme = @import("arena_allocator.zig").ClassScheme;
    pub const scheme = @import("arena_allocator.zig").class_scheme;
    pub const SizeClasses = @import("arena_allocator.zig").SizeClasses;
};

/// The arena of `instance`'s Browser (docs/instances.md): where its state,
/// and the internal state its impl keeps for it, are allocated and returned.
/// Found from the instance's address (BrowserScope.ofInstance).
pub fn arenaOf(instance: *const Instance) *ArenaAllocator {
    return &BrowserScope.ofInstance(instance).arena;
}

/// The allocator of `instance`'s Browser (docs/instances.md): what its impl
/// allocates the memory its state owns from - the allocator its constructor
/// was given, which is its realm's Browser's (asserted where a node is made:
/// Node's initOwn) - found from its address, so a state need not keep a copy
/// (lane perf2 batch 5: 16 bytes per level per object).
pub fn allocatorOf(instance: *const Instance) std.mem.Allocator {
    // A Browser's: its heap's general allocator (allocator-hardening batch
    // B: the objects and bytes partitions); a scope made without a Browser:
    // the host's (BrowserScope.allocator).
    return BrowserScope.ofInstance(instance).allocator;
}

/// The satellite allocator of `instance`'s Browser (allocator-hardening
/// batch B2, item 3): node-linked satellites in the cage's `.satellite`
/// partition (window agent's thread only, lock-free).
pub fn satelliteAllocatorOf(instance: *const Instance) std.mem.Allocator {
    return BrowserScope.ofInstance(instance).satelliteAllocator();
}

/// Whether `allocator` IS `instance`'s Browser's (`allocatorOf`): the same
/// allocator object, not merely an equivalent one. A state that frees through
/// `allocatorOf` what it was made with needs this to hold for every object
/// made - true in a Browser, whose realms are given the allocator its scope
/// was made with; a test realm must be given its scope's allocator too
/// (lane perf2 batch 6;
/// docs/lessons/architecture-a-nodes-creation-allocator-is-its-browsers-only-inside-a-browser.md).
pub fn isScopeAllocator(instance: *const Instance, allocator: std.mem.Allocator) bool {
    // Any general allocator over the Browser's heap frees what another made
    // (each free is routed by its address and validated: heap.general), so
    // "the same" is "of this heap" there; the host's allocator otherwise.
    return BrowserScope.ofInstance(instance).isGeneralAllocator(allocator);
}

// Compile-time utilities
pub const buildVTable = @import("vtable_builder.zig").buildVTable;
pub const interfaceKey = @import("vtable_builder.zig").interfaceKey;
/// A table of names asked at compile time, by what makes vtables and by an engine's bindings.
pub const rows_by_name = @import("rows_by_name.zig");
pub const buildVTableWithDeinit = @import("vtable_builder.zig").buildVTableWithDeinit;
/// The levels of a State chain that declare DOM steps (VTable.node_steps), most derived first:
/// what a test pins a kind's step order by (lane ins653).
pub const nodeStepsLevels = @import("node_steps_of.zig").declaringLevels;
/// A State chain's plain teardown (VTable.plain_teardown): what its declarations are composed with,
/// and its levels, for a test (lane parse2).
pub const PlainTeardownShape = @import("plain_teardown_of.zig").Shape;
pub const plainTeardownLevels = @import("plain_teardown_of.zig").declaringLevels;
/// What a level's `endsPlainly` begins with (VTable.ends_plainly, GitHub #650).
pub const endKnowsFields = @import("plain_end_of.zig").knowsFields;
/// The `endsPlainly` of a level that never holds anything.
pub const HoldsNothing = @import("plain_end_of.zig").HoldsNothing;
/// Debug builds: that a plain end leaves the destruction chain nothing to give back.
pub const auditPlainEnd = @import("plain_end_of.zig").auditPlainEnd;
pub const FlattenedState = @import("field_merger.zig").FlattenedState;

// GC integration
pub const gc = @import("gc_integration.zig");
/// The holds native frames take on what script must not see change (a
/// held computed style), counted and checked in Debug (lane cs1).
pub const native_holds = @import("native_holds.zig");
/// The keep pending work has on an object it will touch (lane str652).
pub const ObjectHold = @import("object_hold.zig").ObjectHold;
/// A promise of a specification's own that script can never reach (lane
/// str652).
pub const InternalPromise = @import("internal_promise.zig").InternalPromise;
/// The wrapper's counted reference (refcount design 2.1): which types count
/// (`VTable.counted`) and how the adapter takes and releases the reference.
pub const lifetime = @import("lifetime.zig");
pub const onObjectFreed = gc.onObjectFreed;

// Cleanup coordination (RC2 fix - prevents dual cleanup path conflicts)
pub const cleanup_coordinator = @import("cleanup_coordinator.zig");
pub const CleanupCoordinator = cleanup_coordinator.CleanupCoordinator;
pub const CleanupPhase = cleanup_coordinator.CleanupPhase;
pub const isContextTearingDown = cleanup_coordinator.isContextTearingDown;

// Instance lifecycle tracking (RC2 fix - tracks cleanup state per instance)
pub const instance_lifecycle = @import("instance_lifecycle.zig");
/// What may keep a Window past its realm's end, and whether its slot may go
/// back (lane winslot1).
pub const window_holders = @import("window_holders.zig");
pub const LifecycleFlags = instance_lifecycle.LifecycleFlags;

// Internal state registry and accessors
// Provides type-safe access to impl internal state from external code
pub const internal_state = @import("internal_state.zig");
pub const getInternal = internal_state.getInternal;
pub const setInternal = internal_state.setInternal;
pub const removeInternal = internal_state.removeInternal;
pub const hasInternal = internal_state.hasInternal;

// JS Engine abstraction
pub const jsengine = @import("jsengine.zig");
pub const EngineError = @import("engine_types.zig").EngineError;
pub const MainThreadCallback = @import("engine_types.zig").MainThreadCallback;
pub const PromiseFulfillCallback = @import("engine_types.zig").PromiseFulfillCallback;
pub const PromiseRejectCallback = @import("engine_types.zig").PromiseRejectCallback;
pub const ErrorInfo = @import("engine_types.zig").ErrorInfo;
pub const ThrowSite = @import("engine_types.zig").ThrowSite;
pub const ReportExceptionFn = @import("engine_types.zig").ReportExceptionFn;
pub const RealmSteps = @import("engine_types.zig").RealmSteps;
// Lane regions for re-exports of each lane's Engine types.
// ---- lane: page-realm ----
pub const CallbackThis = @import("engine_types.zig").CallbackThis;
pub const BorrowedCallbackFunction = @import("engine_types.zig").BorrowedCallbackFunction;
pub const BorrowedCallbackInterface = @import("engine_types.zig").BorrowedCallbackInterface;
pub const HandleOwner = @import("engine_types.zig").HandleOwner;
pub const holdsBorrowedCallback = @import("engine_types.zig").holdsBorrowedCallback;
pub const WindowTimerHandler = @import("engine_types.zig").WindowTimerHandler;
pub const WindowOperations = @import("engine_types.zig").WindowOperations;
// ---- end lane: page-realm ----
// ---- lane: runtime-impls ----
pub const SimpleExceptionKind = @import("engine_types.zig").SimpleExceptionKind;
pub const DictionaryMember = @import("engine_types.zig").DictionaryMember;
pub const ArrayBufferViewDescription = @import("engine_types.zig").ArrayBufferViewDescription;
// ---- end lane: runtime-impls ----
// ---- lane: engine-boundary ----
pub const SerializedWithTransfer = @import("engine_types.zig").SerializedWithTransfer;
pub const SerializedForStorage = @import("engine_types.zig").SerializedForStorage;
pub const SharedMemory = @import("engine_types.zig").SharedMemory;
pub const TransferableState = @import("engine_types.zig").TransferableState;
pub const TransferableCheck = @import("engine_types.zig").TransferableCheck;
pub const Agent = @import("engine_types.zig").Agent;
pub const WorkerRealmOptions = @import("engine_types.zig").WorkerRealmOptions;
pub const WorkerRealm = @import("engine_types.zig").WorkerRealm;
pub const WorkletRealmOptions = @import("engine_types.zig").WorkletRealmOptions;
pub const WorkletRealm = @import("engine_types.zig").WorkletRealm;
pub const BuiltinSteps = @import("engine_types.zig").BuiltinSteps;
pub const BuiltinFunction = @import("engine_types.zig").BuiltinFunction;
pub const StringConversion = @import("engine_types.zig").StringConversion;
pub const StringRecordEntry = @import("engine_types.zig").StringRecordEntry;
// ---- end lane: engine-boundary ----
pub const ForEachCallback = @import("engine_types.zig").ForEachCallback;

// HTML 2.7.1 serializable objects: the engine-neutral records a [Serializable]
// interface's serialization and deserialization steps fill and read.
pub const serialization_record = @import("serialization_record.zig");
pub const SerializationRecord = serialization_record.SerializationRecord;
pub const DeserializationRecord = serialization_record.DeserializationRecord;
pub const SerializableSteps = serialization_record.SerializableSteps;
pub const SerializedAttachments = serialization_record.SerializedAttachments;

// Engine Context abstraction - type-safe wrapper for engine_ctx pointers
// Replaces direct use of engine_ctx: *anyopaque with structured type

// WebIDL binding descriptor types
pub const binding_types = @import("binding_types.zig");
pub const TypeDescriptor = binding_types.TypeDescriptor;
pub const TypeKind = binding_types.TypeKind;
pub const PrimitiveType = binding_types.PrimitiveType;
pub const MethodDescriptor = binding_types.MethodDescriptor;
pub const PropertyDescriptor = binding_types.PropertyDescriptor;
pub const InterfaceDescriptor = binding_types.InterfaceDescriptor;
pub const DictionaryDescriptor = binding_types.DictionaryDescriptor;
pub const EnumDescriptor = binding_types.EnumDescriptor;
pub const CallbackDescriptor = binding_types.CallbackDescriptor;

// Binding generator (comptime interface descriptor generation)
pub const binding_generator = @import("binding_generator.zig");
pub const InterfaceBindingGenerator = binding_generator.InterfaceBindingGenerator;
pub const generateDescriptor = binding_generator.generateDescriptor;
pub const getDescriptorPtr = binding_generator.getDescriptorPtr;

// NOTE: the JavaScript engine is reached through the engine protocol,
// @import("engine") (src/runtime/engine_protocol.zig), bound by build.zig to
// the adapter -Dengine= selects; V8's is src/runtime/engines/v8/.

// Timer interface - Host-agnostic timer support for setTimeout/clearTimeout
// Each host (V8+libuv, etc.) provides its own implementation
pub const timer = @import("timer.zig");
/// The host's timer backend (setTimeout's and the event loop's): engine-neutral,
/// needing only a monotonic clock.
pub const native_timer = @import("native_timer.zig");
pub const TimerId = timer.TimerId;
pub const TimerCallback = timer.TimerCallback;
pub const TimerInterface = timer.TimerInterface;
/// The host's event loop, as a realm records it (ContextData.event_loop):
/// what host algorithms queue their tasks on.
pub const EventLoop = @import("event_loop").EventLoop;
/// What an EventLoop queues: a task, a microtask (for a host that implements
/// one - the Browser's).
pub const EventLoopTask = @import("event_loop").Task;
pub const ScheduledTasks = @import("event_loop").ScheduledTasks;
pub const ScheduledTask = @import("event_loop").ScheduledTask;
pub const ScheduledPriority = @import("event_loop").ScheduledPriority;
pub const EventLoopMicrotask = @import("event_loop").Microtask;
/// HTML's "queue a global task" and "queue an element task": the task's
/// loop is the global's agent's and its document the global's (a Window's).
pub const global_tasks = @import("global_tasks.zig");
pub const TimerVTable = timer.TimerVTable;
pub const TimerError = timer.TimerError;
/// A timer's destructor for its user_data: run when the timer will never
/// fire (`TimerInterface.setTimeoutOwned`).
pub const TimerDrop = timer.TimerDrop;
/// One timer, in the memory of what it is for (`TimerInterface.setTimeoutIn`).
pub const TimerMemory = timer.TimerMemory;

/// A loop's inbox for tasks posted from other threads (a worker's messages,
/// a port's "has messages", a worker's end): engine-neutral, reference
/// counted, closed by its loop's end.
pub const task_sink = @import("task_sink.zig");
pub const TaskSink = task_sink.TaskSink;
pub const CrossThreadTask = task_sink.CrossThreadTask;

/// Where a script made an exception, the engine's, counted.
pub const ScriptTrace = @import("script_trace.zig").ScriptTrace;

/// A Browser thread's pause - HTML's "pause" for its dialogs, and the
/// debugger's nested message loop - and its queue of session messages.
pub const browser_pause = @import("browser_pause.zig");
pub const BrowserPause = browser_pause.BrowserPause;

/// A Browser's scope: its per-Browser state, as supplements reached through
/// the realm (ContextData.browser_scope; docs/instances.md rule 2).
pub const BrowserScope = @import("browser_scope.zig").BrowserScope;
/// The span engine every State block and Instance slot of a Browser lives in
/// (src/runtime/heap/: allocator-hardening batch A).
pub const heap = @import("heap/root.zig");
/// A tab's state, reached through the realm (ContextData.tab_scope;
/// docs/instances.md rule 2): made and closed by its top-level browsing
/// context's record.
pub const TabScope = @import("tab_scope.zig").TabScope;
/// An impl's internal state per instance, in the instance's Browser's side
/// table (instances B1) - for the types enumerated while their Browser runs.
pub const InstanceRegistry = @import("instance_registry.zig").InstanceRegistry;
/// An impl's internal state in its instance's own generated State
/// (`own._internal`): no table, found from the object itself.
pub const OwnState = @import("own_state.zig").OwnState;
pub const newIsZeroed = @import("own_state.zig").newIsZeroed;
pub const ownStateCount = @import("own_state.zig").countSet;
/// What an operation whose object may have no native half answers.
pub const HeldResult = @import("held_result.zig").HeldResult;

// Typed callback wrappers for type-safe callback handling
// Replaces *anyopaque user data with typed alternatives
pub const typed_callback = @import("typed_callback.zig");
// Work/completion callbacks for thread pool operations
pub const SelfContainedWorkCallback = typed_callback.SelfContainedWorkCallback;
// Promise callback types
// Context callback (for DOM/parser patterns)
// Legacy interop

// Convenience re-exports
pub const initRuntime = initializeRuntime;
pub const deinitRuntime = deinitializeRuntime;

// WebIDL helper functions
// These are used by generated code for validation and clamping

/// Clamp a numeric value to a valid range
/// Used by WebIDL operations that require clamping semantics
pub fn clamp(comptime T: type, value: anytype) T {
    const type_info = @typeInfo(T);

    // For integers, clamp to type min/max
    if (type_info == .int) {
        const min_val = std.math.minInt(T);
        const max_val = std.math.maxInt(T);

        // Convert input to i64/u64 for comparison
        const val_i64 = switch (@typeInfo(@TypeOf(value))) {
            .int => |int_info| if (int_info.signedness == .signed)
                @as(i64, @intCast(value))
            else
                @as(i64, @intCast(value)),
            .float => @as(i64, @intFromFloat(value)),
            else => @compileError("clamp requires numeric type"),
        };

        if (val_i64 < min_val) return min_val;
        if (val_i64 > max_val) return max_val;
        return @intCast(val_i64);
    }

    // For floats, just convert
    if (type_info == .float) {
        return @floatCast(value);
    }

    @compileError("clamp only supports integer and float types");
}

/// Start the runtime without a Browser: the standalone scope
/// (BrowserScope.standalone), whose slab and arena serve every realm no
/// Browser made - unit tests' realms, and a host that runs the runtime on its
/// own. A Browser never uses it: each has its own scope (Browser.init).
///
/// Thread safety: Not thread-safe, call once during startup
///
/// Example:
/// ```zig
/// runtime.initRuntime(allocator);
/// defer runtime.deinitRuntime();
/// ```
pub fn initializeRuntime(allocator: std.mem.Allocator) void {
    const scope = allocator.create(BrowserScope) catch @panic("out of memory starting the runtime");
    scope.* = BrowserScope.init(allocator);
    BrowserScope.setStandalone(scope);
}

/// End the runtime `initializeRuntime` started: the standalone scope ends,
/// with every object still in it.
///
/// Thread safety: Not thread-safe, call once during shutdown
pub fn deinitializeRuntime() void {
    const scope = BrowserScope.standalone() orelse return;
    BrowserScope.setStandalone(null);
    const allocator = scope.allocator;
    scope.deinit();
    allocator.destroy(scope);
}

/// Set a property on a runtime.Instance target using JavaScript [[Set]] semantics
///
/// This is used by [PutForwards] extended attribute to forward property assignments.
/// Per WebIDL spec §4.3.10: the assignment is performed by invoking the [[Set]]
/// internal method of the object with the forwarded property name.
///
/// Arguments:
///   - target: The target runtime.Instance (e.g., CSSStyleDeclaration)
///   - property_name: Name of the property to set (e.g., "cssText")
///   - value: String value to assign
///
/// Errors: the engine protocol's - NotSupported with no engine behind the
/// realm, ExceptionPending when [[Set]] threw.
pub fn setPropertyOnInstance(target: *Instance, property_name: []const u8, value: DOMString) !void {
    // The platform object converts to its wrapper in its relevant realm
    // (R28), which is where the forwarded [[Set]] runs.
    try @import("engine").setProperty(target.ctx, .{ .instance = target }, property_name, JSValue.fromStringRef(value.asSlice()));
}

/// Set a property on a JSValue target using JavaScript [[Set]] semantics
///
/// This is used by [PutForwards] extended attribute when the getter returns a JSValue
/// (as opposed to an Instance). Per WebIDL spec §4.3.10: setting the attribute forwards
/// the assignment to a property on the attribute's current value.
///
/// Arguments:
///   - ctx_instance: A runtime.Instance whose realm the [[Set]] runs in
///   - target: The target JSValue (an object)
///   - property_name: Name of the property to set (e.g., "cssText")
///   - value: String value to assign
///
/// Errors: the engine protocol's - TypeError when `target` is not an object.
pub fn setPropertyOnJSValue(ctx_instance: *Instance, target: JSValue, property_name: []const u8, value: DOMString) !void {
    try @import("engine").setProperty(ctx_instance.ctx, target, property_name, JSValue.fromStringRef(value.asSlice()));
}

/// The setter steps of a [Replaceable] attribute (WebIDL 3.7.6, the attribute setter, step 4.5.5), and HTML's `opener` setter's
/// second step: ? CreateDataPropertyOrThrow(jsValue, id, V), a data property of `this` that hides the attribute -
/// PropertyDescriptor{[[Value]]: V, [[Writable]]: true, [[Enumerable]]: true, [[Configurable]]: true}.
///
/// jsValue is `target` as the script that runs the setter has it. An isolated world's script has a wrapper of its own of every
/// object, its window among them, so the property is made on that one: in the realm the running setter is of, a world's own. In
/// `target.ctx`, the page's, the world read its old value back and the page got the world's object, by which it could run code
/// in the world. The three browsers define it on the receiver of the call: Blink bind_gen/interface.py make_steps_of_replaceable
/// (`${v8_receiver}->CreateDataProperty(${current_context}, ...)`), WebKit CodeGeneratorJS.pm (`createDataProperty(&thisObject,
/// &lexicalGlobalObject, ...)`), Gecko Codegen.py CGSpecializedReplaceableSetter (`JS_DefineProperty(cx, obj, ...)`).
///
/// Arguments:
///   - target: The target runtime.Instance (e.g., Window)
///   - property_name: Name of the property to define (e.g., "scrollX")
///   - value: Any JavaScript value to assign, BORROWED
///
/// Errors: the engine protocol's.
pub fn defineOwnProperty(target: *Instance, property_name: []const u8, value: JSValue) !void {
    const engine = @import("engine");
    const running = engine.currentRealm() orelse target.ctx;
    // No world's realm is its own main realm.
    const in_world = engine.mainRealmOf(running) != running;
    try engine.defineOwnProperty(if (in_world) running else target.ctx, .{ .instance = target }, property_name, value, .{
        .writable = true,
        .enumerable = true,
        .configurable = true,
    });
}

// The files whose own tests src-runtime runs (build.zig; lane core1, the
// integrator's leave 2026-11-24): Zig collects a file's test blocks only when
// something analyzes its import.
test {
    _ = browser_pause;
    _ = CEReactions;
    _ = cleanup_coordinator;
    _ = lifetime;
    _ = native_timer;
    _ = @import("typedefs/DOMString.zig");
    _ = heap;
    _ = rows_by_name;
}
