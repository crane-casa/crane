//! The "DOM algorithm active" depth (refcount design section 9, risk 4;
//! lane refcount9, B5): the V8 adapter's half of the contract in
//! docs/engine-protocol.md, "Deferred teardown".
//!
//! An agent's deferred teardown queue (runtime.gc.DeferredTeardown) frees
//! nothing while a DOM algorithm is on the agent's stack. The adapter counts
//! the two ways one gets there: every binding entry - script calling a
//! platform object's operation, attribute or constructor (interface.zig) -
//! and every native-to-script callback invocation - a native dispatch, a
//! custom element reaction or an observer callback calling script
//! (protocol.zig's invokeCallbackFunction, constructCallbackFunction,
//! callUserObjectOperation). What the queue owes meanwhile - its memory
//! bound past high_water, a full collection's drain, the finalizers of
//! collected wrappers - runs at the binding
//! exit that brings the depth back to zero: that exit returns into script,
//! with nothing of the DOM below it. A callback's return goes back into the
//! native algorithm that invoked it and runs nothing. One thing runs at a
//! binding's return into a callback's script: the finalizer of an object made
//! since that callback began, which no algorithm on the stack can hold
//! (finalizer_safe_point.zig, "Inside a callback").
//!
//! A binding call is also a frame of the agent's CALL ROOTS
//! (isolate_templates.CallRoots, lane seq1): the platform objects its
//! conversions reached through a property read or an iteration keep their
//! wrappers until it returns (`keepForCall`), as Blink's stack scan, Gecko's
//! OwningNonNull and WebKit's Ref keep what a call converted.
//!
//! The queue is found from the isolate through the isolate's own adapter
//! storage (isolate_templates.IsolateTemplates, V8 data slot 1: every one of
//! V8's four data slots is taken), set by protocol_agents.createAgent and
//! cleared at the agent's end: a binding entry is the hottest path there is.

const std = @import("std");
const runtime = @import("runtime");
const v8 = @import("ffi.zig");
const isolate_templates = @import("isolate_templates.zig");
const waiting_agent = @import("waiting_agent.zig");

const DeferredTeardown = runtime.gc.DeferredTeardown;

/// A binding call on the agent's stack, from `enter` to `leaveToScript`: the
/// agent's queue, whose depth it raised (null for an isolate createAgent did
/// not make, or after its agent's end), and where its call roots begin
/// (isolate_templates.CallRoots; null storage: an isolate with none, which
/// keeps nothing).
pub const Frame = struct {
    queue: ?*DeferredTeardown,
    storage: ?*isolate_templates.IsolateTemplates,
    roots_mark: usize,
};

/// A DOM algorithm begins - a binding call: the agent's queue, its depth
/// raised, and the call's roots begun (`keepForCall`).
pub inline fn enter(isolate: *v8.Isolate) Frame {
    // A binding call begins: an exception text an earlier call recorded is
    // not this call's (runtime.exception_text).
    runtime.exception_text.beginBindingCall();
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return .{ .queue = null, .storage = null, .roots_mark = 0 };
    const roots_mark = storage.call_roots.enter();
    const queue = storage.deferred_teardown orelse return .{ .queue = null, .storage = storage, .roots_mark = roots_mark };
    queue.enterAlgorithm();
    return .{ .queue = queue, .storage = storage, .roots_mark = roots_mark };
}

/// THE CALL ROOTS (isolate_templates.CallRoots): `handle`, the Global a
/// conversion made for a value it converted to a platform object - read
/// through a property or an iteration, not a direct argument, which V8's
/// argument slots root - stays alive until the innermost binding call on
/// the agent's stack returns, so that no later conversion of that call can
/// leave its wrapper to the collector: a collection could finalize the
/// instance, or take what it keeps on traced edges from the wrapper, while
/// the call still holds it. A conversion a native algorithm makes outside
/// any binding call keeps it for the host's native frame it runs in (a
/// task: `enterNative`, lane wedge1); with no frame on the stack at all,
/// `handle` is released now, as before. TAKES the handle; out of memory it
/// is released and the caller's conversion fails.
pub fn keepForCall(isolate: *v8.Isolate, handle: *v8.Value) error{OutOfMemory}!void {
    const storage = isolate_templates.getTemplateStorage(isolate) orelse {
        v8.v8_Value_Dispose(handle);
        return;
    };
    if (storage.call_roots.frames == 0) {
        v8.v8_Value_Dispose(handle);
        return;
    }
    try storage.call_roots.keep(storage.allocator, handle);
}

/// Whether a frame is on the agent's stack, to keep what `keepForCall` is
/// given.
pub fn hasFrame(isolate: *v8.Isolate) bool {
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return false;
    return storage.call_roots.frames != 0;
}

/// THE HAND-OFF ROOTS (isolate_templates.CallRoots; lane wedge1, GitHub
/// #604, [ruling wedge1-2]): `handle`, the Global a native-to-script call
/// made of `instance`'s wrapper for its `this` or an argument, stays alive
/// until the frame below the callback returns - the innermost binding call
/// on the agent's stack, or the host's native frame (`enterNative`) - so
/// that the native algorithm that handed `instance` out, and goes on holding
/// it (a dispatch, from one listener to the next), never holds an instance
/// whose wrapper the collector took with the values it keeps on traced
/// edges. With no frame on the stack, `handle` is released now, as before.
/// TAKES the handle; out of memory it is released (CallRoots.keepHandedOff).
pub fn keepHandedOff(isolate: *v8.Isolate, instance: *const runtime.Instance, handle: *v8.Value) void {
    const storage = isolate_templates.getTemplateStorage(isolate) orelse {
        v8.v8_Value_Dispose(handle);
        return;
    };
    if (storage.call_roots.frames == 0) {
        v8.v8_Value_Dispose(handle);
        return;
    }
    storage.call_roots.keepHandedOff(storage.allocator, instance, handle);
}

/// `keepHandedOff` of `instance`'s wrapper in its relevant realm before it is
/// handed to anybody, for a dispatch that then says at every listener that the
/// event is kept (engine.keepInNativeFrame). The wrapper is made if there is
/// none. False when no frame keeps it.
pub fn keepWrapper(isolate: *v8.Isolate, instance: *runtime.Instance) bool {
    const support = @import("protocol_support.zig");
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return false;
    const roots = &storage.call_roots;
    if (roots.frames == 0) return false;
    if (roots.handedOff(instance) != null) return true;
    // The one it has, or one made in one entry into V8 where its realm knows what of: an event of the browser's own, whose first
    // listener is about to be called (GitHub #947). The long way entered that realm for it, and asked it for the wrapper twice.
    if (@import("conversions.zig").plainWrapper(isolate, instance)) |wrapper| return roots.keepFirst(storage.allocator, instance, v8.v8_Global_Clone(wrapper) orelse return false);
    const wrapper = support.relevantWrapperIn(isolate, instance, @import("engine").main_world) catch return false;
    roots.keepHandedOff(storage.allocator, instance, wrapper);
    // Not for an object with no interface to wrap it with, whose handle is
    // undefined's, nor when the roots had no memory.
    return roots.handedOff(instance) != null and support.lentWrapper(instance) != null;
}

/// The Global the call roots keep of `instance`'s wrapper since a recent
/// hand-off of it, BORROWED until the frame that kept it returns
/// (CallRoots.handedOff) - a callback argument or `this` converted in the
/// main world passes it and makes no Global of its own; null with none.
pub inline fn handedOffHandle(isolate: *v8.Isolate, instance: *const runtime.Instance) ?*v8.Value {
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return null;
    if (storage.call_roots.recent_count == 0) return null;
    return storage.call_roots.handedOff(instance);
}

/// engine.enterNativeFrame on V8 ([ruling wedge1-3]): a native algorithm the
/// host runs with no binding call below it - a task and its microtask
/// checkpoint - is a frame of the agent's call roots, so what it converts
/// (`keepForCall`) and what it hands to script (`keepHandedOff`) is kept
/// until it leaves. It raises no DOM-algorithm depth: the finalizers the
/// queue owes still run where they ran (dom_algorithm's binding exits, the
/// loop's safe points). Where the frame begins in the call roots; maxInt for
/// an isolate with no storage, which keeps nothing.
///
/// An agent that waits for its isolate counts its frames (waiting_agent.Waiting), and the
/// isolate's call roots begin with as many: what is kept from then on is kept until the
/// frame is left.
pub fn enterNative(agent: *runtime.Agent) usize {
    const isolate = waiting_agent.existingIsolate(agent) orelse {
        // (None is entered in one that ends.)
        const waiting = waiting_agent.recordNamed(agent).?.waiting orelse return no_frame;
        waiting.native_frames += 1;
        return waiting_frame;
    };
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return no_frame;
    return storage.call_roots.enter();
}

/// `enterNative`'s for an isolate with no record of the adapter's.
const no_frame = std.math.maxInt(usize);
/// And for an agent that waited for its isolate.
const waiting_frame = no_frame - 1;

/// The frame of `mark` is left, and what was kept in it goes.
pub fn leaveNative(agent: *runtime.Agent, mark: usize) void {
    if (mark == no_frame) return;
    const isolate = waiting_agent.existingIsolate(agent) orelse {
        if (waiting_agent.recordNamed(agent).?.waiting) |waiting| waiting.native_frames -= 1;
        return;
    };
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return;
    // Nothing was kept before the isolate was there.
    storage.call_roots.leave(storage.allocator, if (mark == waiting_frame) 0 else mark);
}

/// A callback invocation on the agent's stack, from `enterCallback` to
/// `leaveCallback`: its queue (null for a realm with no agent, or an isolate
/// with no queue) and the invocation it found innermost.
pub const Callback = struct {
    queue: ?*DeferredTeardown,
    outer: DeferredTeardown.OuterCallback = .{ .active = 0, .depth = 0 },
};

/// `enter` for a callback invoked in `realm` - a native algorithm calls
/// script: besides the depth, the agent's callback clock ticks and this
/// invocation becomes the innermost one (DeferredTeardown.Callbacks), which
/// is what a binding's return into the callback's script compares a fresh
/// finalizer's stamp with.
pub inline fn enterCallback(realm: runtime.Context) Callback {
    const isolate = waiting_agent.existingIsolate(realm.agent orelse return .{ .queue = null }) orelse return .{ .queue = null };
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return .{ .queue = null };
    const queue = storage.deferred_teardown orelse return .{ .queue = null };
    return .{ .queue = queue, .outer = queue.enterCallback(entryOf(realm)) };
}

/// Where the callback begins in its Browser's allocation order
/// (DeferredTeardown.Callbacks.entry_generation): the realm's slab's next
/// generation now - an object that carries one at or above it was made from
/// here on (SlabAllocator.generationNow says which were and carry a lower
/// one) - and that slab; nothing known, so nothing fresh, for a realm with
/// no scope.
fn entryOf(realm: runtime.Context) DeferredTeardown.Entry {
    const scope = realm.browserScope() orelse return .{};
    return .{ .slab = &scope.slab, .generation = scope.slab.generationNow() };
}

/// A binding returns into script: first its call roots go - it has returned,
/// its arguments are freed - then, at depth zero, the queue runs what it
/// owes - the finalizers of the wrappers V8's collector found dead
/// (finalizer_safe_point.zig, through the queue's finalizer steps), a relief,
/// a drain, and the report of the agent's DOM memory to V8
/// (external_memory.zig, through the queue's report steps); returning into a
/// callback's own script it runs the FRESH finalizers alone - those of
/// objects a script-called constructor made since that callback began. All
/// behind the one check of what is owed.
pub inline fn leaveToScript(frame: Frame) void {
    if (frame.storage) |s| s.call_roots.leave(s.allocator, frame.roots_mark);
    if (frame.queue) |q| q.leaveAlgorithmToScript();
}

/// Whether a binding call that returned to script now would run anything
/// there (`leaveToScript`), for a call that is no bracket of its own: what is
/// owed is one byte, and mostly nothing. True for an isolate with no queue,
/// whose calls are not counted.
pub inline fn owesAtReturn(isolate: *v8.Isolate) bool {
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return true;
    const queue = storage.deferred_teardown orelse return true;
    return queue.owesHere();
}

/// What a call that is no bracket of its own owes as it returns to script (`owesAtReturn`), paid: the last thing the call does, with its
/// answer in the return slot and nothing of the engine's or of a node's in its hand. For one that would leave something behind if the
/// generic callback answered it: the object that it is called on would have a native half for good (number_objects.zig).
pub inline fn payAtReturn(isolate: *v8.Isolate) void {
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return;
    if (storage.deferred_teardown) |queue| queue.returnToScript();
}

/// When an object the binding call under way constructed was made, on its agent's callback clock
/// (DeferredTeardown.freshStamp).
pub inline fn freshStamp(isolate: *v8.Isolate) u32 {
    const storage = isolate_templates.getTemplateStorage(isolate) orelse return 0;
    return if (storage.deferred_teardown) |queue| queue.freshStamp() else 0;
}

/// A callback returns into its native caller: nothing runs, and the
/// invocation below is the innermost again.
pub inline fn leaveCallback(callback: Callback) void {
    if (callback.queue) |q| q.leaveCallback(callback.outer);
}

/// Set (or, null, clear) the agent's queue on its isolate. On the agent's
/// thread; a set the storage cannot be made for (out of memory) leaves the
/// agent uncounted - it then frees between tasks only.
pub fn install(isolate: *v8.Isolate, queue: ?*DeferredTeardown) void {
    if (queue == null) {
        if (isolate_templates.getTemplateStorage(isolate)) |storage| storage.deferred_teardown = null;
        return;
    }
    const storage = isolate_templates.storageFor(isolate) orelse return;
    storage.deferred_teardown = queue;
}
