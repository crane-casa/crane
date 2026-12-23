//! The engine protocol's promise reactions (design section 4.9): WebIDL "react
//! to" a promise, as V8 implements it.
//!
//! v8_Promise_React is PerformPromiseThen(promise, F, F, newCapability), F
//! the reaction's function: ONE prototype-less function per reaction
//! (Function::New, ConstructorBehavior::kThrow), both onFulfilled and
//! onRejected, whose [[data]] is its holder - an instance of the isolate's
//! reaction holder template carrying this record in an internal field. The
//! outcome is the promise's state when the job runs; the function is made in
//! the reacting realm, so the steps run there (v8_wrapper.cpp says why it is
//! not two constructible functions - 21,900 instructions a reaction against
//! about 11,000 - nor a call-as-function object, which stack traces show;
//! lane str652, GitHub #652). The promise it derives is marked handled:
//! "react to" returns nothing here, so nothing observes it (WebIDL allows not
//! creating it at all).
//!
//! A reaction ends one of three ways, and its record (`Reaction`) with it -
//! exactly one of the host's fulfilled, rejected and dropped steps runs
//! (engine.PromiseReactionSteps):
//! - its promise settles: the step for the outcome, or `dropped` when the
//!   host gave none;
//! - its realm ends first: the record is on the realm's list
//!   (realm_finalizers.zig), which the realm's end drains - the reaction is
//!   disarmed (v8_Reaction_Disarm), so its function, which another realm's
//!   promise may still run later, does nothing, and `dropped` runs;
//! - the collector takes its function with the promise unsettled: the
//!   record's handle of the function's holder is weak, and its finalizer runs
//!   `dropped` at the agent's safe point after the collection (never inside
//!   it: v8-weak-callback-info.h allows no engine call there). Weak, never
//!   strong - a strong handle would keep the realm alive
//!   (docs/lessons/architecture-an-api-callback-s-current-context-is-the-
//!   callee-s-realm.md).

const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");

const ffi = @import("ffi.zig");
const support = @import("protocol_support.zig");
const realm_finalizers = @import("realm_finalizers.zig");
const protocol_scripts = @import("protocol_scripts.zig");

const protocol_agents = @import("protocol_agents.zig");

const Context = engine.Context;
const JSValue = engine.JSValue;
const Error = engine.Error;

pub const Reaction = struct {
    allocator: std.mem.Allocator,
    isolate: *ffi.Isolate,
    steps: *const engine.PromiseReactionSteps,
    data: ?*anyopaque,
    /// The object the steps run on, which the holder keeps
    /// (`reactToPromiseFor`), and its slot's generation when the reaction was
    /// made: read to know whether it is still there.
    object: ?*engine.Instance = null,
    object_generation: u64 = 0,
    /// The reaction function's holder, WEAK: empty once the collector took
    /// it, with the function. Disposed when the reaction ends.
    holder: ?*ffi.Value = null,
    /// On its realm's list until it ends.
    node: realm_finalizers.Node = .{ .drop = droppedByRealm },
    /// Intrusive link while parked on `AgentRecord.free_reactions`.
    next_free: ?*Reaction = null,

    /// What the host's step needs once its record has ended.
    const Host = struct {
        steps: *const engine.PromiseReactionSteps,
        data: ?*anyopaque,
        object: ?*engine.Instance,
        object_generation: u64,

        /// Whether the object the steps run on is gone: its own realm's end
        /// frees it whoever keeps its wrapper.
        fn gone(self: Host) bool {
            const object = self.object orelse return false;
            return runtime.SlabAllocator.generationOf(object) != self.object_generation;
        }
    };

    /// Release what the record holds - its place on the realm's list, its
    /// holder handle (disposing it cancels a finalizer still to come) -
    /// and return it to the agent's L1-hot freelist (or destroy it).
    /// Returns what the host's step needs.
    fn end(self: *Reaction) Host {
        return self.endHow(.dispose);
    }

    /// `end`, where `.pool` (the reaction's own settlement only) gives its
    /// function's holder to its realm's pool (realm_finalizers.ReactionPool)
    /// for the realm's next reaction. A function whose reaction ended any
    /// other way - its realm's end, the collector, a failure - is never
    /// pooled: another realm's promise may still run it, and it must find
    /// nothing.
    fn endHow(self: *Reaction, how: enum { dispose, pool }) Host {
        const host: Host = .{ .steps = self.steps, .data = self.data, .object = self.object, .object_generation = self.object_generation };
        const list = self.node.list;
        self.node.unlink();
        if (self.holder) |holder| {
            if (how == .pool and list != null and !list.?.ended) {
                ffi.v8_Reaction_Pool(holder);
                list.?.reaction_pool.give(holder);
            } else ffi.v8_Global_Dispose(holder);
        }
        protocol_agents.releaseReaction(self);
        return host;
    }

    /// Exactly once, when the promise settles (and the reaction was not
    /// ended first): `value` is a new Global this owns.
    fn settled(raw: ?*anyopaque, value: ?*ffi.Value, rejected: bool) callconv(.c) void {
        const self: *Reaction = @ptrCast(@alignCast(raw.?));
        // Its function ran - V8 calls it once - and its holder is disarmed
        // (the trampoline cleared it): the realm may re-arm it.
        const host = self.endHow(.pool);
        defer if (value) |v| ffi.v8_Global_Dispose(v);
        const argument: JSValue = if (value) |v| support.borrowed(v) else JSValue.jsUndefined;
        // HTML HostEnqueuePromiseJob: the job runs between "prepare to run
        // script" and "clean up after running script" with its realm's
        // settings, so the JavaScript execution context stack is not empty
        // while the host's step runs: a callback it invokes (an error event
        // listener, a stream's algorithm) performs no microtask checkpoint
        // of its own when it returns, and the checkpoint running this job
        // goes on afterwards. (V8 runs it as a microtask, where it would
        // also refuse a nested checkpoint; the scope is what makes the
        // host's view - hasRunningScript, the entry realm - HTML's.) Every
        // host reaction - module evaluation, fetch, streams, module loading,
        // queueRealmMicrotask - runs here. The steps may end the realm they
        // run in, so the scope holds its own handle of the context (JobScope):
        // the reaction function's, which V8 entered to call it - the realm
        // the reaction was made in.
        const isolate = ffi.v8_Isolate_GetCurrent() orelse return runSteps(host, argument, rejected);
        const scope = protocol_scripts.prepareToRunJob(isolate);
        defer if (scope) |s| protocol_scripts.cleanUpAfterRunningJob(s);
        runSteps(host, argument, rejected);
    }

    fn runSteps(host: Host, argument: JSValue, rejected: bool) void {
        if (host.gone()) return if (host.steps.dropped) |dropped| dropped(host.data);
        if (rejected) {
            // onRejectedSteps: 1. Let reason be R converted to `any`.
            // 2. If there is a set of steps to be run if the promise was
            //    rejected, then let result be the result of performing them,
            //    given reason. Otherwise, let result be a promise rejected with
            //    reason - the derived promise's, which nothing observes.
            if (host.steps.rejected) |rejected_steps| return rejected_steps(host.data, argument);
        } else {
            // onFulfilledSteps: 1. Let value be V converted to T (the steps'
            //    own conversion). 2. If there is a set of steps to be run if
            //    the promise was fulfilled, then let result be the result of
            //    performing them, given value. Otherwise, let result be value.
            if (host.steps.fulfilled) |fulfilled_steps| return fulfilled_steps(host.data, argument);
        }
        // No step for this outcome: the reaction ends without one.
        if (host.steps.dropped) |dropped| dropped(host.data);
        // 3. Return result, converted to a JavaScript value: the derived
        //    promise's value, which nothing observes.
    }

    /// The agent's safe point after the collector took the holder - and with
    /// it the reaction's function - while the promise was unsettled (never
    /// inside V8's collector: ffi.v8_Global_SetWeakFinalizer); `dropped` is the
    /// host's and may touch the engine.
    fn collected(raw: ?*anyopaque, _: usize) callconv(.c) void {
        const self: *Reaction = @ptrCast(@alignCast(raw.?));
        const host = self.end();
        if (host.steps.dropped) |dropped| dropped(host.data);
    }

    /// The realm ended first (realm_finalizers.List.drain; already
    /// unlinked): disarm the function - another realm's promise may still
    /// hold it - and drop.
    fn droppedByRealm(node: *realm_finalizers.Node) void {
        const self: *Reaction = @fieldParentPtr("node", node);
        if (self.holder) |holder| ffi.v8_Reaction_Disarm(holder);
        const host = self.end();
        if (host.steps.dropped) |dropped| dropped(host.data);
    }
};

/// WebIDL "react to" `promise`: `steps` upon fulfillment and upon rejection,
/// in `realm`. `steps` and `data` are BORROWED until one of the steps runs
/// (engine.PromiseReactionSteps); on an error none ever does.
pub fn reactToPromise(realm: Context, promise: JSValue, steps: *const engine.PromiseReactionSteps, data: ?*anyopaque) Error!void {
    return react(realm, promise, steps, data, null);
}

/// engine.reactToPromiseFor: the reaction's holder keeps `object`'s wrapper.
pub fn reactToPromiseFor(realm: Context, promise: JSValue, steps: *const engine.PromiseReactionSteps, data: ?*anyopaque, object: *engine.Instance) Error!void {
    return react(realm, promise, steps, data, object);
}

fn react(realm: Context, promise: JSValue, steps: *const engine.PromiseReactionSteps, data: ?*anyopaque, object: ?*engine.Instance) Error!void {
    const entered = try support.enter(realm);
    defer entered.leave();
    const target = support.handleOf(promise) orelse return error.TypeError;
    if (!ffi.v8_Value_IsPromise(target)) return error.TypeError;
    // A realm whose end is under way runs no reaction: its list is drained.
    const list = realm_finalizers.listOf(realm);
    if (list) |l| if (l.ended) return error.OperationFailed;

    const reaction = protocol_agents.acquireReaction(entered.isolate) catch return error.OutOfMemory;
    reaction.* = .{
        .allocator = reaction.allocator,
        .isolate = entered.isolate,
        .steps = steps,
        .data = data,
        .object = object,
        .object_generation = if (object) |o| runtime.SlabAllocator.generationOf(o) else 0,
    };
    // Read by the calls below before they make anything.
    const linked: ?@import("protocol_tracing.zig").LinkedWrapper = if (object) |o| @import("protocol_tracing.zig").wrapperForLink(entered.isolate, o) catch |err| {
        protocol_agents.releaseReaction(reaction);
        return err;
    } else null;
    defer if (linked) |l| l.deinit();
    const kept: ?*ffi.Value = if (linked) |l| l.wrapper else null;
    // 1-4. onFulfilled and onRejected: CreateBuiltinFunction over the steps -
    //      one function serving as both (v8_Promise_React).
    // 5-6. Let newCapability be ? NewPromiseCapability(%Promise% of the
    //      promise's realm) - V8's derived promise.
    // 7. Perform PerformPromiseThen(promise.[[Promise]], onFulfilled,
    //    onRejected, newCapability).
    // A function of the realm's pool, re-armed (batch B1b), or a new one.
    var holder: ?*ffi.Value = null;
    if (list) |l| {
        while (l.reaction_pool.take()) |pooled| {
            if (ffi.v8_Promise_ReactAgain(entered.context(), target, kept, pooled, Reaction.settled, reaction)) {
                holder = pooled;
                break;
            }
            ffi.v8_Reaction_PoolRelease(pooled);
        }
    }
    if (holder == null and !ffi.v8_Promise_React(entered.context(), target, kept, Reaction.settled, reaction, &holder)) {
        protocol_agents.releaseReaction(reaction);
        return error.OperationFailed;
    }
    reaction.holder = holder;
    if (list) |l| l.add(&reaction.node) catch {
        // The realm's end began in between: no step will ever run.
        if (holder) |h| ffi.v8_Reaction_Disarm(h);
        _ = reaction.end();
        return error.OperationFailed;
    };
    if (holder) |h| ffi.v8_Global_SetWeakFinalizer(h, reaction, null, Reaction.collected);
    // 8. Return newCapability: not observed (see above).
}
