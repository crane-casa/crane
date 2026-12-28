//! JavaScript interop for the Streams implementation, over the engine
//! protocol (`@import("engine")`).
//!
//! The Streams algorithms are written in terms of four JavaScript notions -
//! values, promises you can settle, reactions to a promise, and invoking an
//! author callback - and each needs one exact behaviour that the older
//! streams code approximated (errors became TypeError strings, `start()` ran
//! with `this` undefined). This file is that behaviour, once, on engine
//! operations: no engine handle type appears here or in its consumers.
//!
//! ## Values
//!
//! A `Value` is an engine value together with the realm it belongs to, so the
//! realm-less `clone(v)` and `dispose(v)` keep working: holding a value needs
//! a realm (`engine.retainValue`), and a JavaScriptCore value always pairs
//! with its context anyway. A comment on each function says who owns what it
//! returns; "owned" means the caller disposes it exactly once. Disposing a
//! primitive, or a platform object named by `.instance`, does nothing -
//! neither holds an engine resource - so every Value may be disposed alike.
//!
//! ## Lifetime of the objects the reactions point at
//!
//! Streams objects reach each other through Zig pointers, and a streams
//! object lives exactly as long as its wrapper: the wrappers are weak, as any
//! platform object's, and the collector frees an instance with its wrapper.
//! So every pointer that must stay valid is one of three things
//! (tmp/plans/streams-lifetime-design.md; Blink's core/streams classes
//! Trace() the same members):
//! - a traced edge (engine.traceChild): between the objects of one stream - a
//!   stream and its controller, its reader, a BYOB request - from a controller
//!   to what its algorithms close over, and between the objects an algorithm
//!   of the specification's own runs on - a pipe's two ends, a tee's source and
//!   its branches; peers die together;
//! - a link of the promise that steps wait for (`Realm.reactKeeping`): it keeps
//!   the object they run on for as long as it can settle, and nothing roots it;
//! - a `Hold` (below): work on its way - a queued microtask's steps, a chunk
//!   that a pipe or a tee has taken, a network source - keeps what it will
//!   touch until it ends, given back in exactly one of its ends. A stream that
//!   no constructor's call keeps is held by its setup; every stream is then
//!   held by its start step until that has run (a microtask at the soonest),
//!   so whoever made it has it by then. Script's own readable stream gives
//!   that hold back when it is closed, errored or cancelled first: the binding
//!   has it by then.
//! The JavaScript values a controller runs (an underlying source's
//! callbacks and `this`, a size function) are traced from it too
//! (`AlgorithmValues`): a strong handle on a closure that reaches the
//! controller would keep the whole stream for its realm's life.

const std = @import("std");
const invariant = @import("invariant");
const runtime = @import("runtime");
const engine = @import("engine");

/// An engine value and the realm it belongs to.
pub const Value = struct {
    value: runtime.JSValue,
    realm: runtime.Context,
};

pub const Error = error{
    /// A JavaScript exception is pending; the binding lets it propagate
    /// instead of throwing a second one.
    ExceptionPending,
    NoIsolate,
    NoContext,
    OutOfMemory,
    /// The engine refused to create a value or run a call (termination, no
    /// realm behind the context, out of handles).
    V8Failure,
};

/// An engine failure as this file's error: what is pending stays pending,
/// anything else is a failure to act.
pub fn fromEngineError(err: engine.Error) Error {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.ExceptionPending => error.ExceptionPending,
        else => error.V8Failure,
    };
}

/// An engine result as a Value of `realm`: the Owned's value, now the Value's
/// holder's to dispose.
pub fn adopt(realm: runtime.Context, owned: engine.Owned) Value {
    return .{ .value = owned.take(), .realm = realm };
}

/// The realm a streams object runs in.
pub const Realm = struct {
    ctx: runtime.Context,

    pub fn of(instance: *const runtime.Instance) Error!Realm {
        return ofContext(instance.ctx);
    }

    /// A realm with no engine realm behind it (retired, or never made) runs
    /// nothing.
    pub fn ofContext(ctx: runtime.Context) Error!Realm {
        if (ctx.engine_ctx == null) return error.NoContext;
        return .{ .ctx = ctx };
    }

    // ------------------------------------------------------------------
    // Values
    // ------------------------------------------------------------------

    /// Owned (a primitive: nothing to dispose).
    pub fn undefinedValue(self: Realm) Error!Value {
        return .{ .value = .undefined, .realm = self.ctx };
    }

    /// Owned (a primitive).
    pub fn number(self: Realm, n: f64) Value {
        return .{ .value = .{ .number = n }, .realm = self.ctx };
    }

    /// Owned.
    pub fn string(self: Realm, s: []const u8) Error!Value {
        const held = engine.retainValue(self.ctx, runtime.JSValue.fromStringRef(s)) catch |err| return fromEngineError(err);
        return adopt(self.ctx, held);
    }

    /// Owned copy of a value the binding handed in. The binding never
    /// disposes a `runtime.JSValue` argument's handle, and impl-to-impl
    /// callers keep theirs, so the argument is treated as BORROWED and held
    /// anew. A platform object is held as its wrapper, in its relevant realm.
    pub fn fromRuntime(self: Realm, value: runtime.JSValue) Error!Value {
        const held = engine.retainValue(self.ctx, value) catch |err| return fromEngineError(err);
        return adopt(self.ctx, held);
    }

    /// Owned; `.undefined` when the optional argument was not passed.
    pub fn fromOptional(self: Realm, value: anytype) Error!Value {
        return if (value.was_passed) self.fromRuntime(value.value) else self.undefinedValue();
    }

    /// `instance` as a Value - an argument to a call, which the engine
    /// converts to its wrapper there. Makes no wrapper: one made and let go
    /// here could be collected before anything held it (lesson "a wrapper
    /// made and released before you take your hold"); the instance must be
    /// kept by an edge or a `Hold` while the Value is used. Borrowed:
    /// disposing it does nothing.
    pub fn instanceValue(self: Realm, object: *runtime.Instance) Value {
        return .{ .value = .{ .instance = object }, .realm = self.ctx };
    }

    // ------------------------------------------------------------------
    // Errors
    // ------------------------------------------------------------------

    /// Owned: a new TypeError of this realm.
    pub fn typeError(self: Realm, message: []const u8) Error!Value {
        const e = engine.createSimpleException(self.ctx, .TypeError, message) catch |err| return fromEngineError(err);
        return adopt(self.ctx, e);
    }

    /// Owned: a new RangeError of this realm.
    pub fn rangeError(self: Realm, message: []const u8) Error!Value {
        const e = engine.createSimpleException(self.ctx, .RangeError, message) catch |err| return fromEngineError(err);
        return adopt(self.ctx, e);
    }

    /// Throw `value` into the calling script. Returns the error an impl
    /// returns so the binding leaves the exception in flight.
    pub fn throwValue(self: Realm, value: Value) error{ExceptionPending} {
        engine.throwValue(self.ctx, value.value) catch {};
        return error.ExceptionPending;
    }

    // ------------------------------------------------------------------
    // Calls
    // ------------------------------------------------------------------

    /// WebIDL "invoke a callback function" with "rethrow", through
    /// `Callback`'s generated invoker (a `callbacks.call` module of a callback
    /// whose return type is `any`: the start algorithms' callbacks): call
    /// `function` with `this` (undefined when null) and `args`, converted by
    /// the generated invoker in F's realm, and return its completion. Both
    /// arms are owned.
    pub fn invokeAny(self: Realm, comptime Callback: type, function: Value, this: ?Value, args: Callback.Args) Error!Completion {
        if (comptime Callback.Return != runtime.JSValue) @compileError("invokeAny is for a callback returning any");
        // Borrowed for the call: the function stays its holder's.
        const callback = self.callbackOf(function);
        const returned = Callback.invoke(self.ctx, &callback, thisOf(this), args, .rethrow, self.ctx.allocator) catch |err|
            return fromEngineError(err);
        return switch (returned) {
            // `any`: the held value IS its handle, which the Value takes.
            .normal => |held| .{ .normal = adopt(self.ctx, held.js) },
            .throw => |e| .{ .thrown = adopt(self.ctx, e) },
        };
    }

    /// Invoke an algorithm that is script's own function - a pull, write,
    /// close, transform, flush or cancel, whose callback type `Callback`
    /// returns a promise - for steps that react to what it returns and show it
    /// to nobody (`reactToPromised`). A promise is made only for an object, or
    /// for what the function threw: one resolved with anything else is
    /// fulfilled at once and has no other reader (`Promised.resolved`).
    /// `function` and `this` are the algorithm's holder's: the call reads them
    /// before it runs script, which may end that holder.
    pub fn invokeAlgorithm(self: Realm, comptime Callback: type, function: Value, this: ?Value, args: Callback.Args) Error!Promised {
        const callback = self.callbackOf(function);
        const made = Callback.invokeResult(self.ctx, &callback, thisOf(this), args) catch |err| return fromEngineError(err);
        return if (made) |promise| .{ .promise = self.adoptOwned(promise) } else .resolved;
    }

    /// Adopt an `engine.Owned` value (e.g. a Promise from a generated callback
    /// invoker) as a streams `Value` of this realm.
    pub fn adoptOwned(self: Realm, owned: engine.Owned) Value {
        return adopt(self.ctx, owned);
    }

    /// Borrow `function` as an `engine.CallbackFunction` with this realm as
    /// its callback context.
    pub fn callbackOf(self: Realm, function: Value) engine.CallbackFunction {
        return .{ .function = .{ .value = function.value }, .context = self.ctx };
    }

    /// Convert an optional streams `this` value into `engine.CallbackThis`.
    pub fn thisOf(this: ?Value) engine.CallbackThis {
        return if (this) |t| .{ .value = t.value } else .undefined;
    }

    // ------------------------------------------------------------------
    // Promises
    // ------------------------------------------------------------------

    /// WebIDL "a promise resolved with" (3.2.24.1): always a new promise,
    /// resolved with `value` - so a thenable is adopted and TransformStream's
    /// startPromise vs cancelPromise microtask order matches WHATWG Streams.
    /// Owned.
    pub fn promiseResolvedWith(self: Realm, value: Value) Error!Value {
        const promise = engine.createResolvedPromise(self.ctx, value.value) catch |err| return fromEngineError(err);
        return adopt(self.ctx, promise);
    }

    /// Owned.
    pub fn promiseResolvedWithUndefined(self: Realm) Error!Value {
        return self.promiseResolvedWith(try self.undefinedValue());
    }

    /// WebIDL "a promise rejected with". Owned.
    pub fn promiseRejectedWith(self: Realm, reason: Value) Error!Value {
        const promise = engine.createRejectedPromise(self.ctx, reason.value) catch |err| return fromEngineError(err);
        return adopt(self.ctx, promise);
    }

    /// Owned: a promise rejected with a new TypeError.
    pub fn promiseRejectedWithTypeError(self: Realm, message: []const u8) Error!Value {
        const err = try self.typeError(message);
        defer dispose(err);
        return self.promiseRejectedWith(err);
    }

    /// WebIDL "react to" `promise`. `ctx` must stay valid until one of the
    /// handlers runs. The settled value is borrowed by the handler, as a
    /// Value of the realm the reaction runs in - the one it was made in.
    ///
    /// Exactly one of `on_fulfilled`, `on_rejected` and `on_dropped` runs
    /// (engine.PromiseReactionSteps): `on_dropped` when the reaction ends
    /// without a handler - its realm ended first, or the collector took the
    /// promise unsettled. Whatever `ctx` owns or holds - its memory, a `Hold`
    /// on the streams object it points at - is let go at the end of each
    /// handler and by `on_dropped`. On an error none of them runs: `ctx`
    /// stays the caller's. Steps on a streams object itself go through
    /// `reactKeeping`, which keeps it.
    pub fn react(
        self: Realm,
        promise: Value,
        comptime Ctx: type,
        ctx: *Ctx,
        comptime on_fulfilled: fn (*Ctx, Value) void,
        comptime on_rejected: fn (*Ctx, Value) void,
        comptime on_dropped: fn (*Ctx) void,
    ) Error!void {
        return self.reactOn(promise, null, Ctx, ctx, on_fulfilled, on_rejected, on_dropped);
    }

    /// `react` with steps that run on `object`, when one is given, which the
    /// promise keeps until they have (`reactKeeping`).
    pub fn reactOn(
        self: Realm,
        promise: Value,
        object: ?*runtime.Instance,
        comptime Ctx: type,
        ctx: *Ctx,
        comptime on_fulfilled: fn (*Ctx, Value) void,
        comptime on_rejected: fn (*Ctx, Value) void,
        comptime on_dropped: fn (*Ctx) void,
    ) Error!void {
        const Steps = struct {
            const steps: engine.PromiseReactionSteps = .{
                .fulfilled = fulfilled,
                .rejected = rejected,
                .dropped = dropped,
            };

            /// The reaction's function was made in the reacting realm, so
            /// that is the current realm while it runs.
            fn realmOfReaction() ?runtime.Context {
                return engine.currentRealm();
            }

            fn fulfilled(data: ?*anyopaque, value: runtime.JSValue) void {
                const realm = realmOfReaction() orelse return dropped(data);
                on_fulfilled(@ptrCast(@alignCast(data.?)), .{ .value = value, .realm = realm });
            }

            fn rejected(data: ?*anyopaque, reason: runtime.JSValue) void {
                const realm = realmOfReaction() orelse return dropped(data);
                on_rejected(@ptrCast(@alignCast(data.?)), .{ .value = reason, .realm = realm });
            }

            fn dropped(data: ?*anyopaque) void {
                on_dropped(@ptrCast(@alignCast(data.?)));
            }
        };
        (if (object) |kept| engine.reactToPromiseFor(self.ctx, promise.value, &Steps.steps, ctx, kept) else engine.reactToPromise(self.ctx, promise.value, &Steps.steps, ctx)) catch |err| return fromEngineError(err);
    }

    /// `react` with steps on `object` - a controller, a stream - that the
    /// reaction keeps until it ends: the steps run with it alive however little
    /// else reaches it. The promise is usually script's (a source's start() or
    /// pull(), a sink's write()): until script settles it nothing else may
    /// reach the stream, and the step must still find it. The promise keeps it,
    /// and nothing roots it (engine.reactToPromiseFor): a stream script dropped
    /// goes with a promise that nobody can settle any more. A step is skipped
    /// for an object its own realm's end freed meanwhile.
    pub fn reactKeeping(
        self: Realm,
        promise: Value,
        object: *runtime.Instance,
        comptime on_fulfilled: fn (*runtime.Instance, Value) void,
        comptime on_rejected: fn (*runtime.Instance, Value) void,
    ) Error!void {
        const Steps = struct {
            fn fulfilled(data: ?*anyopaque, value: runtime.JSValue) void {
                on_fulfilled(@ptrCast(@alignCast(data.?)), .{ .value = value, .realm = engine.currentRealm() orelse return });
            }

            fn rejected(data: ?*anyopaque, reason: runtime.JSValue) void {
                on_rejected(@ptrCast(@alignCast(data.?)), .{ .value = reason, .realm = engine.currentRealm() orelse return });
            }

            const steps: engine.PromiseReactionSteps = .{ .fulfilled = fulfilled, .rejected = rejected };
        };
        engine.reactToPromiseFor(self.ctx, promise.value, &Steps.steps, object, object) catch |err| return fromEngineError(err);
    }

    /// "Let startPromise be a promise resolved with startResult", and "upon
    /// fulfillment of", "upon rejection of" it: `reactToPromised`'s steps on
    /// `object`.
    ///
    /// An object is adopted by that new promise: two turns more than its own
    /// settling. A `result` that is no object resolves it at once: no `then`
    /// is looked up on it, and it never rejects (ECMA-262 27.2.1.3.2 "Promise
    /// Resolve Functions" step 8) - what is left is `Promised.resolved`.
    pub fn reactToResult(
        self: Realm,
        result: Value,
        object: *runtime.Instance,
        keeper: ?*?*ReactionHold,
        comptime on_fulfilled: fn (*runtime.Instance, Value) void,
        comptime on_rejected: fn (*runtime.Instance, Value) void,
    ) Error!void {
        const promised: Promised = if (isObject(result)) .{ .promise = try self.promiseResolvedWith(result) } else .resolved;
        defer promised.deinit();
        return self.reactToPromised(promised, object, keeper, on_fulfilled, on_rejected);
    }

    /// `reactToResult` when start()'s result is `promise`, one of the
    /// specification's own (a TransformStream's startPromise): the new promise
    /// adopts it in the turns the engine's would take, and is only ever these
    /// steps' memory.
    pub fn reactToInternalResult(
        self: Realm,
        promise: *runtime.InternalPromise,
        object: *runtime.Instance,
        comptime on_fulfilled: fn (*runtime.Instance, Value) void,
        comptime on_rejected: fn (*runtime.Instance, Value) void,
    ) Error!void {
        const Waiting = WaitingSteps(on_fulfilled, on_rejected);
        const waiting = try Waiting.make(self, object);
        waiting.reaction.steps = &Waiting.adopting;
        promise.reactInJob(&waiting.reaction) catch |err| {
            Waiting.dropped(&waiting.reaction);
            return fromEngineError(err);
        };
    }

    /// "Upon fulfillment of", "upon rejection of" the promise an algorithm
    /// returned (BORROWED): `reactKeeping`'s steps on `object`, one turn after
    /// it settles.
    ///
    /// Of a promise resolved with undefined all that anyone can tell is the
    /// microtask its reaction takes, so the steps are that microtask - a realm
    /// microtask (engine.queueRealmMicrotask), queued now, first in, first out
    /// with script's own promise jobs, where the reaction's job would be -
    /// with no promise, no function and no derived promise made (lane str652:
    /// they were about a third of what a stream costs).
    ///
    /// `object` is held until the microtask has run: a stream script dropped at
    /// once must still get its pull(), whenever the collector runs. `keeper`,
    /// when given, is where `object` keeps the hold meanwhile, so that it can
    /// give it back early (`ReactionHold.giveEarly`) once the steps can do
    /// nothing observable: a readable controller's pull and start once its
    /// algorithms are cleared. While steps wait on an internal promise nothing
    /// holds it (runtime.InternalPromise).
    pub fn reactToPromised(
        self: Realm,
        promised: Promised,
        object: *runtime.Instance,
        keeper: ?*?*ReactionHold,
        comptime on_fulfilled: fn (*runtime.Instance, Value) void,
        comptime on_rejected: fn (*runtime.Instance, Value) void,
    ) Error!void {
        switch (promised) {
            .promise => |promise| return self.reactKeeping(promise, object, on_fulfilled, on_rejected),
            .internal => |promise| return promise.react(&(try WaitingSteps(on_fulfilled, on_rejected).make(self, object)).reaction),
            .lazy => |promise| return promise.react(&(try WaitingSteps(on_fulfilled, on_rejected).make(self, object)).reaction),
            .resolved => {},
        }
        const Steps = struct {
            fn run(data: ?*anyopaque, value: runtime.JSValue) void {
                const held: *HeldSteps = @ptrCast(@alignCast(data.?));
                defer held.finish();
                const instance = held.reaction_hold.begin() orelse return;
                on_fulfilled(instance, .{ .value = value, .realm = instance.ctx });
            }

            fn dropped(data: ?*anyopaque) void {
                const held: *HeldSteps = @ptrCast(@alignCast(data.?));
                held.finish();
            }

            const steps: engine.PromiseReactionSteps = .{ .fulfilled = run, .dropped = dropped };
        };
        const held = try HeldSteps.take(self.ctx.allocator, object, keeper);
        engine.queueRealmMicrotask(self.ctx, &Steps.steps, held) catch |err| {
            held.finish();
            return fromEngineError(err);
        };
    }
};

/// The promise a pull, write or close algorithm returns, as the steps that
/// called it react to it (`Realm.reactToPromised`). Which promise it is decides
/// how many turns those steps take, so it is said, never told from a value: an
/// algorithm's own promise is reacted to, where start()'s RESULT - any value -
/// resolves a new one (`Realm.reactToResult`).
pub const Promised = union(enum) {
    /// "A promise resolved with undefined" that nothing but that reaction would
    /// ever see: none is made.
    resolved,
    /// A promise of the engine's: script's own, or one that settles later.
    /// OWNED.
    promise: Value,
    /// A promise script can never reach (BORROWED from the object whose slot
    /// it is): reacted to before anything else runs.
    internal: *runtime.InternalPromise,
    /// The same of one that script may have been given, or that has settled.
    lazy: *LazyPromise,

    pub fn deinit(self: Promised) void {
        switch (self) {
            .resolved, .internal, .lazy => {},
            .promise => |promise| dispose(promise),
        }
    }
};

/// Steps on `object` waiting for an internal promise: memory of their own -
/// the promise may outlive the object, and the object the promise - freed at
/// their one end.
fn WaitingSteps(comptime on_fulfilled: fn (*runtime.Instance, Value) void, comptime on_rejected: fn (*runtime.Instance, Value) void) type {
    return struct {
        const Self = @This();
        const Reaction = runtime.InternalPromise.Reaction;

        reaction: Reaction,
        allocator: std.mem.Allocator,

        const steps: Reaction.Steps = .{ .fulfilled = fulfilled, .rejected = rejected, .dropped = dropped };
        /// The steps of a promise resolved with the internal one, run as it
        /// takes that one's outcome.
        const adopting: Reaction.Steps = .{ .fulfilled = adoptedFulfilled, .rejected = adoptedRejected, .dropped = dropped };

        fn make(realm: Realm, object: *runtime.Instance) Error!*Self {
            const self = try realm.ctx.allocator.create(Self);
            self.* = .{ .reaction = .init(realm.ctx, object, &steps), .allocator = realm.ctx.allocator };
            return self;
        }

        fn of(reaction: *Reaction) *Self {
            return @fieldParentPtr("reaction", reaction);
        }

        fn fulfilled(reaction: *Reaction) void {
            const object = reaction.object;
            const realm = reaction.realm;
            dropped(reaction);
            on_fulfilled(object, .{ .value = .undefined, .realm = realm });
        }

        fn rejected(reaction: *Reaction, reason: runtime.JSValue) void {
            const object = reaction.object;
            const realm = reaction.realm;
            dropped(reaction);
            on_rejected(object, .{ .value = reason, .realm = realm });
        }

        fn dropped(reaction: *Reaction) void {
            const self = of(reaction);
            self.allocator.destroy(self);
        }

        fn adoptedFulfilled(reaction: *Reaction) void {
            var promise: runtime.InternalPromise = .init(reaction.object);
            reaction.steps = &steps;
            promise.react(reaction);
            promise.fulfill();
        }

        fn adoptedRejected(reaction: *Reaction, reason: runtime.JSValue) void {
            var promise: runtime.InternalPromise = .init(reaction.object);
            reaction.steps = &steps;
            promise.react(reaction);
            promise.reject(reason);
        }
    };
}

/// The data of a microtask's steps on an object they hold
/// (`Realm.reactToPromised`): freed by `finish`, at their one end.
const HeldSteps = struct {
    reaction_hold: ReactionHold,
    allocator: std.mem.Allocator,

    /// Holds `object`; `keeper`, when given, keeps the hold for it.
    fn take(allocator: std.mem.Allocator, object: *runtime.Instance, keeper: ?*?*ReactionHold) Error!*HeldSteps {
        const held = try allocator.create(HeldSteps);
        const hold = Hold.take(object) catch |err| {
            allocator.destroy(held);
            return err;
        };
        held.* = .{ .reaction_hold = .{ .hold = hold, .keeper = keeper }, .allocator = allocator };
        if (keeper) |k| k.* = &held.reaction_hold;
        return held;
    }

    fn finish(held: *HeldSteps) void {
        const allocator = held.allocator;
        held.reaction_hold.give();
        allocator.destroy(held);
    }
};

/// A queued microtask's hold on the object of its steps
/// (`Realm.reactToPromised`), which the object may give back before they run.
/// Given exactly once: by the steps' end, or earlier by the object - after
/// which it may be collected, and the steps, which check the hold's liveness,
/// skip it.
pub const ReactionHold = struct {
    hold: Hold,
    given: bool = false,
    /// Where the object keeps this while it is held (a controller's field);
    /// cleared when it is given. Read only while not given - while the hold
    /// keeps the object, and the field with it, alive.
    keeper: ?*?*ReactionHold = null,

    fn give(self: *ReactionHold) void {
        if (self.given) return;
        self.given = true;
        self.forgetKeeper();
        self.hold.give();
    }

    fn forgetKeeper(self: *ReactionHold) void {
        const k = self.keeper orelse return;
        if (k.* == self) k.* = null;
        self.keeper = null;
    }

    /// The reaction's steps begin: the object they run on, or null when they
    /// have none - its realm's end freed it, or it gave the hold back early,
    /// and then they can do nothing. From here to their end the hold is the
    /// steps' own: a pull() that closes its stream (ClearAlgorithms gives a
    /// PENDING hold early) returns into steps that still use the controller.
    fn begin(self: *ReactionHold) ?*runtime.Instance {
        if (self.given or !self.hold.alive()) return null;
        self.forgetKeeper();
        return self.hold.instance;
    }

    /// The object's early give of the hold `at` keeps, if one is: the
    /// reaction's steps can no longer do anything observable.
    pub fn giveEarly(at: *?*ReactionHold) void {
        const reaction_hold = at.* orelse return;
        reaction_hold.give();
    }
};

/// The traced edges and values of streams objects (engine.TracedSlot), one
/// per member - Blink's Trace() of the same members: a ReadableStream visits
/// readable_stream_controller_ and reader_, a reader its
/// owner_readable_stream_, a controller its stream and its algorithms
/// (core/streams). Names are per owner; the namespace is streams code's alone
/// (no streams interface has a [SameObject] attribute).
///
/// An edge every object of its interface has is a field of the wrapper
/// (engine.TracedSlot.field): its interface's InternalState names them
/// (`fieldsOf`).
pub const slot = struct {
    /// A stream's [[controller]]; a TransformStream's [[controller]]; a BYOB
    /// request's [[controller]].
    pub const controller: engine.TracedSlot = .{ .name = "streams:controller", .field = 0 };
    /// A ReadableStream's [[reader]].
    pub const reader: engine.TracedSlot = .{ .name = "streams:reader", .field = 1 };
    /// A WritableStream's [[writer]].
    pub const writer: engine.TracedSlot = .{ .name = "streams:writer", .field = 1 };
    /// A controller's, a reader's or a writer's [[stream]].
    pub const stream: engine.TracedSlot = .{ .name = "streams:stream", .field = 0 };
    /// A byte controller's [[byobRequest]].
    pub const byob_request: engine.TracedSlot = .{ .name = "streams:byobRequest", .field = 2 };
    /// The platform object a controller's algorithms close over: a
    /// TransformStream (both its sides), a tee's source stream (both
    /// branches), a Blob (its stream()).
    pub const source: engine.TracedSlot = .{ .name = "streams:source", .field = 1 };
    /// A pipe's reader and writer, each the other's (Blink's PipeToEngine
    /// traces both): with their streams' edges, whatever can still move one end
    /// of the pipe keeps the other.
    pub const pipe_reader: engine.TracedSlot = .{ .name = "streams:pipeReader", .field = 1 };
    pub const pipe_writer: engine.TracedSlot = .{ .name = "streams:pipeWriter", .field = 1 };
    /// The Request or Response whose body the reader of a read of all of it is
    /// for (webidl/impls/fetch_body.zig `FullRead`): what the read's last steps
    /// ask, kept by what can still give the stream a chunk.
    pub const body_owner: engine.TracedSlot = .{ .name = "streams:bodyOwner" };
    /// The TransformStream of a TextDecoderStream, TextEncoderStream,
    /// CompressionStream or DecompressionStream (their [[transform]]).
    pub const transform_stream: engine.TracedSlot = .{ .name = "streams:transformStream", .field = 0 };
    /// A TransformStream's [[readable]] and [[writable]].
    pub const readable: engine.TracedSlot = .{ .name = "streams:readable", .field = 1 };
    pub const writable: engine.TracedSlot = .{ .name = "streams:writable", .field = 2 };
    /// A tee's branches, kept by its source stream (Blink's TeeEngine traces
    /// both; an unread branch lives as long as its source, as in Chrome).
    pub const tee_branch1: engine.TracedSlot = .{ .name = "streams:teeBranch1" };
    pub const tee_branch2: engine.TracedSlot = .{ .name = "streams:teeBranch2" };
    /// A writable controller's [[abortController]].
    pub const abort_controller: engine.TracedSlot = .{ .name = "streams:abortController", .field = 2 };
    /// A cross-realm transform's (Streams 8.2): its controller keeps the
    /// MessagePort its algorithms post to, and the port keeps the controller
    /// its message handler runs - Blink's CrossRealmTransformReadable and
    /// ...Writable trace message_port_ and controller_, its listeners the
    /// transform (core/streams/transferable_streams.cc).
    pub const port: engine.TracedSlot = .{ .name = "streams:port" };
    pub const cross_realm_controller: engine.TracedSlot = .{ .name = "streams:crossRealmController" };
    /// A stream's [[storedError]], a ReadableStream's or a WritableStream's
    /// (Blink's ReadableStream::Trace and WritableStream::Trace visit
    /// stored_error_). An error routinely reaches its stream - through its
    /// stack trace's closures, or a property - so a strong handle on it kept
    /// an errored stream, and every realm its error reached, for its realm's
    /// life (lane rc10: streams/readable-byte-streams/crashtests/
    /// from-cross-realm-error.html).
    pub const stored_error: engine.TracedSlot = .{ .name = "streams:storedError" };
    /// A ReadableStreamBYOBRequest's [[view]] (Blink:
    /// ReadableStreamBYOBRequest::Trace visits view_).
    pub const view: engine.TracedSlot = .{ .name = "streams:view" };
    /// A WritableStream's [[pendingAbortRequest]]'s [[reason]] (Blink:
    /// WritableStream::PendingAbortRequest::Trace visits reason_,
    /// writable_stream.cc). Lane leak2: a strong handle on it kept an
    /// aborting stream, and its realm once detached, while a write stayed in
    /// flight.
    pub const pending_abort_reason: engine.TracedSlot = .{ .name = "streams:pendingAbortReason" };
    /// A tee's cancelPromise and its two cancel reasons, kept by the teed
    /// stream - a tee locks its stream for good, so one tee per stream
    /// (Blink: TeeEngine::Trace and ByteStreamTeeEngine::Trace visit
    /// cancel_promise_ and reason_[0..1], tee_engine.h,
    /// byte_stream_tee_engine.h).
    pub const tee_cancel_promise: engine.TracedSlot = .{ .name = "streams:tee:cancelPromise" };
    pub const tee_reason1: engine.TracedSlot = .{ .name = "streams:tee:reason1" };
    pub const tee_reason2: engine.TracedSlot = .{ .name = "streams:tee:reason2" };
    /// A TransformStreamDefaultController's [[finishPromise]], and the
    /// reason its abort or cancel steps carry to the reaction that settles
    /// it (Blink keeps the reason in that reaction's callable, a traced
    /// member).
    pub const finish_reason: engine.TracedSlot = .{ .name = "streams:finishReason" };
    /// ReadableStreamPipeTo's shutdown error, kept by the pipe's reader - a
    /// reader the pipe acquired for itself (Blink: PipeToEngine::Trace
    /// visits shutdown_error_, pipe_to_engine.h).
    pub const pipe_error: engine.TracedSlot = .{ .name = "streams:pipe:error" };
};

/// An InternalState's `traced_fields`: how many places its interface's wrappers
/// have for traced edges (runtime.lifetime.tracedFieldsOf) - one for each of
/// `slots`, in the order of their fields.
pub fn fieldsOf(comptime slots: []const engine.TracedSlot) u8 {
    comptime {
        for (slots, 0..) |at, place| if ((at.field orelse 255) != place) @compileError(at.name ++ " is not in the field its place in the list says");
        return slots.len;
    }
}

/// `owner` and `member` keep each other: two traced edges, `member` in
/// `owner`'s `to_member` and `owner` in `member`'s `to_owner` - a stream and
/// its controller, its reader. They are kept whole while anything reaches
/// either, and collected together otherwise.
///
/// The edges make both wrappers, and the wrapper cache owns both from then
/// on. A wrapper the engine could not cache (out of memory: the edge is
/// silently not drawn) leaves its object owned by nobody, so that is
/// error.OutOfMemory - the caller's failure path frees what is unwrapped,
/// as a failed `wrap` once made it (tests/v8/sa_transform_setup_oom_test.zig
/// fails each allocation of a setup in turn).
pub fn traceBoth(owner: *runtime.Instance, to_member: engine.TracedSlot, member: *runtime.Instance, to_owner: engine.TracedSlot) error{OutOfMemory}!void {
    engine.traceEachOther(owner, to_member, member, to_owner) catch return error.OutOfMemory;
}

/// End both edges `traceBoth` drew (a reader released, a BYOB request
/// invalidated).
pub fn forgetBoth(owner: *runtime.Instance, to_member: engine.TracedSlot, member: *runtime.Instance, to_owner: engine.TracedSlot) void {
    engine.forgetTracedChild(owner, to_member);
    engine.forgetTracedChild(member, to_owner);
}

/// A counted keep on a streams object, for work still pending that will touch
/// it (runtime.ObjectHold: who gives it back, and when it has no end left).
pub const Hold = runtime.ObjectHold;

/// Keep `value` - a JavaScript value a streams object runs or hands to
/// script, such as an underlying source's pull() - as a value traced from
/// `owner` (engine.traceValueChecked), in slot `at`: it lives as long as
/// `owner` does, and a value that reaches back to `owner` (a source whose
/// closure keeps its controller) goes with it. `value` stays its holder's. A
/// strong handle instead kept the closure, and through it the whole stream,
/// for the realm's life.
///
/// error.OutOfMemory when the value could not be kept (a platform object
/// whose wrapper could not be recorded, or a value that could not wait for
/// `owner`'s wrapper): the slot keeps what it kept before, so the caller
/// either fails its step or ends the slot (`forgetTraced`) - a reader must
/// never find an older value there as if it were this one (lane traceerr1's
/// rule for a traced edge that can fail; lane leak2).
pub fn keepTracedChecked(owner: *runtime.Instance, at: engine.TracedSlot, value: Value) error{OutOfMemory}!void {
    engine.traceValueChecked(owner, value.value, at) catch return error.OutOfMemory;
}

/// `keepTracedChecked`, or, when the value could not be kept, the slot
/// ended: a reader then finds no value (undefined, or null where the slot's
/// reader says so) - never an older one.
pub fn keepTracedOrForget(owner: *runtime.Instance, at: engine.TracedSlot, value: Value) void {
    keepTracedChecked(owner, at, value) catch forgetTraced(owner, at);
}

/// The value `keepTraced` keeps in `owner`'s slot `at`, as a Value of `realm`.
/// Owned (dispose it); null when the slot holds none.
pub fn readTraced(realm: Realm, owner: *runtime.Instance, at: engine.TracedSlot) ?Value {
    const held = engine.tracedValue(owner, at) orelse return null;
    return adopt(realm.ctx, held);
}

/// End `keepTraced`'s value in `owner`'s slot `at` (ClearAlgorithms).
pub fn forgetTraced(owner: *runtime.Instance, at: engine.TracedSlot) void {
    engine.forgetTracedChild(owner, at);
}

/// A value a streams object keeps in its own memory - a chunk in a
/// controller's [[queue]] - traced from that object, never held strongly:
/// the object's InternalState declares `traceHeldNodes`
/// (runtime.lifetime.heldNodesOf), which calls `trace` for each, from its
/// wrapper's anchor. Blink: QueueWithSizes::ValueSizePair holds a
/// TraceWrapperV8Reference<v8::Value> its Trace visits, and both
/// controllers' Trace visit their queue_ (chromium
/// third_party/blink/renderer/core/streams/queue_with_sizes.cc,
/// readable_stream_default_controller.cc, writable_stream_default_
/// controller.cc; main 466b3eef72dad0c76853558ba4b7cb56109f21bf).
///
/// A strong handle per chunk was a root: a chunk that reaches its stream (an
/// object script tagged with it, a closure) kept the stream for its realm's
/// life, and once the realm was detached - its document destroyed with the
/// chunk still queued - any queued chunk kept the realm, because a handle to
/// any object of a realm reaches its native context (lane leak2, queue 34).
///
/// OWNED: `release` exactly once. A value out of its list is no longer
/// traced: the steps that go on using it after they dequeue it hold it
/// strongly until they are done, or a collection on the way could empty the
/// hold.
pub const TracedValue = struct {
    hold: engine.TracedValueHold,
    realm: runtime.Context,

    /// `value` (BORROWED) kept for `owner` (engine.keepValueTraced).
    /// `owner` - a controller - has its wrapper already: its setup's edges
    /// (traceBoth with its stream) make it before any chunk can be enqueued,
    /// so no unwrapped-owner registration is asked for - keepValueTracedFor's
    /// wrapper cache lookup per chunk was a cost of its own (lane leak2's cost
    /// pair, streams.enqueue-read). Out of memory, nothing is kept.
    pub fn keep(owner: *runtime.Instance, value: Value) Error!TracedValue {
        _ = owner;
        const hold = engine.keepValueTraced(value.realm, value.value) catch |err| return fromEngineError(err);
        return .{ .hold = hold, .realm = value.realm };
    }

    /// The value, BORROWED while its owner has this.
    pub fn get(self: TracedValue) Value {
        return .{ .value = self.hold.value(), .realm = self.realm };
    }

    /// A strong hold of the value, OWNED, for steps that use it once it is
    /// out of the list; this hold is left as it is (the caller ends it once
    /// the value is out of the list).
    pub fn holdStrongly(self: TracedValue) Error!Value {
        return clone(self.get());
    }

    pub fn release(self: TracedValue) void {
        self.hold.release();
    }

    /// From the owner's `traceHeldNodes`, in the collection's atomic pause.
    pub fn trace(self: TracedValue, tracer: *engine.Tracer) void {
        self.hold.trace(tracer);
    }
};

/// An object of script's that a stream's algorithms use: a function an
/// underlying source's, an underlying sink's or a transformer's dictionary had,
/// the object that dictionary was read from, a strategy's size function. One
/// handle of the engine's: its realm is its controller's.
///
/// LENT by the constructor's call or OWNED until a controller takes it over
/// (`keepTraced`, in its setup), and then traced from it, by its
/// `traceHeldNodes`: a function whose closure keeps the controller - `start(c)
/// { this.c = c }` is the usual shape - goes with it, where a strong handle
/// kept the closure, and through it the stream, for the realm's life. Blink's
/// controllers trace the same members (core/streams: a StreamAlgorithm's Trace;
/// the V8 callback function objects of underlying_source_wrapper.cc are
/// Members).
pub const Given = union(enum) {
    absent,
    /// Its caller's, an argument of the constructor's call: that lasts longer
    /// than the setup.
    lent: Handle,
    owned: Handle,
    traced: engine.TracedHold,

    const Handle = runtime.JSValue.EngineHandle;

    /// `value`, an object the caller keeps until a controller has taken it over.
    pub fn lend(value: runtime.JSValue) Given {
        return .{ .lent = value.handle };
    }

    /// Callback function member `member` of a dictionary engine.convertFromJS
    /// made, taken out of it; absent when the dictionary had none.
    pub fn take(member: *?runtime.BorrowedCallbackFunction) Given {
        const callback = member.* orelse return .absent;
        member.* = null;
        return .{ .owned = callback.function.handle };
    }

    /// The object, BORROWED; null when absent. Enough for a call: the engine
    /// reads the function and its this before any script runs, so the function
    /// may end its own algorithms.
    pub fn get(self: Given, realm: Realm) ?Value {
        return switch (self) {
            .absent => null,
            .lent, .owned => |handle| .{ .value = .{ .handle = handle }, .realm = realm.ctx },
            .traced => |hold| .{ .value = hold.value(), .realm = realm.ctx },
        };
    }

    /// Traced from `controller` from here on. One that could not be kept stays
    /// as it is: the setup fails, and `drop` ends it.
    pub fn keepTraced(self: *Given, controller: *runtime.Instance) error{OutOfMemory}!void {
        switch (self.*) {
            .absent, .traced => {},
            .lent, .owned => |handle| {
                const kept = engine.keepValueTraced(controller.ctx, .{ .handle = handle }) catch return error.OutOfMemory;
                self.drop();
                self.* = .{ .traced = kept.traced };
            },
        }
    }

    /// From the controller's `traceHeldNodes`, in the collection's atomic
    /// pause.
    pub fn trace(self: Given, tracer: *engine.Tracer) void {
        if (self == .traced) engine.traceHeld(tracer, self.traced);
    }

    pub fn drop(self: *Given) void {
        const given = self.*;
        self.* = .absent;
        switch (given) {
            .absent, .lent => {},
            .owned => |handle| engine.releaseValue(.{ .value = .{ .handle = handle } }),
            .traced => |hold| hold.release(),
        }
    }
};

/// What an underlying source's, an underlying sink's or a transformer's
/// algorithms run with: the functions script gave (`Member`'s names) and the
/// object they came from, their callback this value (`Given`).
///
/// Made on the constructor's frame and moved into its controller's own State.
/// They were private properties of the controller's wrapper. Each call read
/// two of them back - a property lookup, a handle made and ended - and a pull
/// or a write is a call a chunk; then a block of their own, made and freed with
/// every stream (lane str652, GitHub #652).
pub fn AlgorithmValues(comptime Member: type) type {
    return struct {
        const Self = @This();

        given: std.EnumArray(Member, Given) = .initFill(.absent),

        pub fn has(self: *const Self, member: Member) bool {
            return self.given.getPtrConst(member).* != .absent;
        }

        /// `member`, BORROWED; null when absent (`Given.get`).
        pub fn get(self: *const Self, realm: Realm, member: Member) ?Value {
            return self.given.getPtrConst(member).get(realm);
        }

        pub fn drop(self: *Self, member: Member) void {
            self.given.getPtr(member).drop();
        }

        /// Every value traced from `controller`, which has the algorithms from
        /// here.
        pub fn keepTraced(self: *Self, controller: *runtime.Instance) error{OutOfMemory}!void {
            for (&self.given.values) |*given| try given.keepTraced(controller);
        }

        /// From the controller's `traceHeldNodes`, in the collection's atomic
        /// pause.
        pub fn trace(self: *const Self, tracer: *engine.Tracer) void {
            for (&self.given.values) |*given| given.trace(tracer);
        }

        /// ClearAlgorithms.
        pub fn release(self: *Self) void {
            for (&self.given.values) |*given| given.drop();
        }
    };
}

/// What an algorithm of the specification's own keeps, traced from the object
/// it acquired to run on - a pipe's promise from its writer, that of a body's
/// full read from its reader - for as long as it runs. A part of the
/// algorithm's state, which takes it off the object at its end.
pub const AlgorithmTrace = struct {
    /// In the collection's atomic pause.
    trace: *const fn (self: *const AlgorithmTrace, tracer: *engine.Tracer) void,
};

/// The `optional object` a stream's constructor was given, BORROWED from its
/// call; null when it is missing, as undefined is. Any other value that is no
/// object throws.
pub fn objectArgument(realm: Realm, argument: anytype) error{TypeError}!?Value {
    if (!argument.was_passed) return null;
    switch (argument.value) {
        .undefined => return null,
        .handle => {
            const value: Value = .{ .value = argument.value, .realm = realm.ctx };
            return if (isObject(value)) value else error.TypeError;
        },
        else => return error.TypeError,
    }
}

/// Who keeps a new stream while its controller is set up.
pub const Maker = enum {
    /// The constructor's call, whose object the stream's wrapper is
    /// (engine.bindConstructed).
    constructor,
    /// Nobody yet: the setup has to.
    algorithm,

    /// Taken by the setup of `controller`, whose edge keeps its stream.
    pub fn hold(self: Maker, controller: *runtime.Instance) Error!?Hold {
        return if (self == .algorithm) try Hold.take(controller) else null;
    }
};

/// What a stream answers a method with, `{ value, done }`: a new ordinary
/// object of the promise's realm - the reader's, whichever realm the chunk came
/// from.
pub const ResultOf = enum {
    /// read()'s, a ReadableStreamReadResult: its members in lexicographic order
    /// (WebIDL 3.2.17).
    read,
    /// An asynchronous iterator's next()'s: ECMA-262 CreateIterResultObject.
    next,

    const read_shape: engine.DictionaryShape = .of(&.{ "done", "value" });
    const next_shape: engine.DictionaryShape = .of(&.{ "value", "done" });

    /// A new promise of `realm`, resolved with it. Owned.
    pub fn promise(self: ResultOf, realm: Realm, value: runtime.JSValue, done: bool) Error!Value {
        const made = switch (self) {
            .read => engine.createPromiseResolvedWithDictionary(realm.ctx, &read_shape, &.{ .{ .boolean = done }, value }),
            .next => engine.createPromiseResolvedWithDictionary(realm.ctx, &next_shape, &.{ value, .{ .boolean = done } }),
        } catch |err| return fromEngineError(err);
        return adopt(realm.ctx, made);
    }

    /// `held`, a promise of `realm`, resolved with it. An engine failure (a
    /// terminating agent) leaves the promise pending for good.
    pub fn resolve(self: ResultOf, realm: Realm, held: engine.HeldPromise, value: runtime.JSValue, done: bool) void {
        const resolved = switch (self) {
            .read => engine.resolveHeldPromiseWithDictionary(realm.ctx, held, &read_shape, &.{ .{ .boolean = done }, value }),
            .next => engine.resolveHeldPromiseWithDictionary(realm.ctx, held, &next_shape, &.{ value, .{ .boolean = done } }),
        };
        resolved catch {};
    }
};

/// CreateArrayFromList(values). Owned.
pub fn arrayFrom(realm: Realm, values: []const Value) Error!Value {
    var buffer: [8]runtime.JSValue = undefined;
    if (values.len > buffer.len) return error.V8Failure;
    for (values, 0..) |v, i| buffer[i] = v.value;
    const array = engine.createSequenceOfValues(realm.ctx, buffer[0..values.len]) catch |err| return fromEngineError(err);
    return adopt(realm.ctx, array);
}

/// Streams 7.2.2 and 7.3.2: `instance`'s relevant global object's size function,
/// which the global object keeps under `key` (engine.globalBuiltinFunction). A
/// client's isolated world has a global object of its own for each Window, and
/// its size functions with it, as Blink keeps one for each ScriptState
/// (ByteLengthQueuingStrategy::GetCachedSizeFunction): the page's cannot cross to
/// that world, which read null (GitHub #1647). The result is a hold of the
/// function, which the binding releases, as it does every JSValue a getter
/// returns.
pub fn relevantGlobalFunction(instance: *runtime.Instance, key: []const u8, length: u32, function: *const runtime.BuiltinFunction) !runtime.JSValue {
    const world = if (engine.currentRealm()) |current| engine.worldOf(current) else engine.main_world;
    const realm = engine.worldRealmFor(instance.ctx, world) orelse instance.ctx;
    return (try engine.globalBuiltinFunction(realm, key, "size", length, function)).take();
}

/// HTML "queue a microtask" running `callback(ctx)` - or, when it never runs,
/// `dropped(ctx)`, so that whatever `ctx` holds is let go either way. A realm
/// microtask (engine.queueRealmMicrotask): `dropped` runs when the realm ends
/// with it queued, or when the agent's queue is discarded under it (a
/// terminated checkpoint: a worker's termination, a script deadline).
///
/// `dropped` is required. This used engine.queueMicrotask, which has no
/// dropped end, and the data of every microtask that never ran leaked - lane
/// leaks1: fetch_body's read loop (the WPT runner's three empty-stack
/// reports, FileAPI/BlobURL/cross-partition.https.html) and the tees' chunk
/// steps (tests/v8/microtask_dropped_end_test.zig).
pub fn queueMicrotask(realm: Realm, comptime Ctx: type, ctx: *Ctx, comptime callback: fn (*Ctx) void, comptime dropped: fn (*Ctx) void) void {
    const Steps = struct {
        fn run(data: ?*anyopaque, _: runtime.JSValue) void {
            callback(@ptrCast(@alignCast(data.?)));
        }

        fn drop(data: ?*anyopaque) void {
            dropped(@ptrCast(@alignCast(data.?)));
        }

        const steps: engine.PromiseReactionSteps = .{ .fulfilled = run, .dropped = drop };
    };
    const queued: engine.Error!void = if (realm.ctx.agent != null) engine.queueRealmMicrotask(realm.ctx, &Steps.steps, ctx) else error.NotSupported;
    queued catch |err| switch (err) {
        // The realm's end is under way, or its agent is being stopped: the
        // steps would run in nothing.
        error.OperationFailed => dropped(ctx),
        // No microtask queue behind the realm (an engine without one; a
        // realm with no engine, a unit test's) or no memory: run the steps
        // now. Later than a microtask would be never happens, so the read
        // loop they continue does not stall; the cost is that they run inside
        // the caller's steps instead of after them.
        else => callback(ctx),
    };
}

/// Owned boolean (a primitive).
pub fn boolean(realm: Realm, b: bool) Error!Value {
    return .{ .value = .{ .boolean = b }, .realm = realm.ctx };
}

// ============================================================================
// ArrayBuffers and views (Streams § 8.3)
// ============================================================================

/// An ArrayBufferView's kind, by its constructor ([[TypedArrayName]], or a
/// DataView).
pub const ViewKind = enum {
    int8,
    uint8,
    uint8_clamped,
    int16,
    uint16,
    int32,
    uint32,
    float32,
    float64,
    bigint64,
    biguint64,
    data_view,
    float16,

    /// Element size from the typed array constructors table (1 for DataView).
    pub fn elementSize(self: ViewKind) usize {
        return switch (self) {
            .int8, .uint8, .uint8_clamped, .data_view => 1,
            .int16, .uint16, .float16 => 2,
            .int32, .uint32, .float32 => 4,
            .float64, .bigint64, .biguint64 => 8,
        };
    }

    fn toEngine(self: ViewKind) engine.ViewType {
        return switch (self) {
            .int8 => .int8_array,
            .uint8 => .uint8_array,
            .uint8_clamped => .uint8_clamped_array,
            .int16 => .int16_array,
            .uint16 => .uint16_array,
            .int32 => .int32_array,
            .uint32 => .uint32_array,
            .float32 => .float32_array,
            .float64 => .float64_array,
            .bigint64 => .bigint64_array,
            .biguint64 => .biguint64_array,
            .data_view => .data_view,
            .float16 => .float16_array,
        };
    }

    fn fromEngine(view_type: engine.ViewType) ViewKind {
        return switch (view_type) {
            .int8_array => .int8,
            .uint8_array => .uint8,
            .uint8_clamped_array => .uint8_clamped,
            .int16_array => .int16,
            .uint16_array => .uint16,
            .int32_array => .int32,
            .uint32_array => .uint32,
            .float32_array => .float32,
            .float64_array => .float64,
            .bigint64_array => .bigint64,
            .biguint64_array => .biguint64,
            .data_view => .data_view,
            .float16_array => .float16,
        };
    }
};

/// What an ArrayBufferView is, and the buffer it views.
pub const ViewInfo = struct {
    kind: ViewKind,
    byte_offset: usize,
    byte_length: usize,
    /// [[ArrayLength]], or the byte length for a DataView.
    length: usize,
    /// The viewed buffer's byte length: 0 when it is detached.
    buffer_byte_length: usize,
    buffer_detached: bool,
    buffer_shared: bool,
};

pub fn describeView(view: Value) ?ViewInfo {
    const description = engine.describeArrayBufferView(view.realm, view.value) orelse return null;
    const kind = ViewKind.fromEngine(description.view_type);
    var buffer_byte_length: usize = 0;
    if (!description.detached) {
        if (engine.getViewedArrayBuffer(view.realm, view.value)) |buffer| {
            defer buffer.release();
            if (engine.borrowArrayBufferBytes(view.realm, buffer.value)) |bytes| buffer_byte_length = bytes.len;
        } else |_| {}
    }
    return .{
        .kind = kind,
        .byte_offset = description.byte_offset,
        .byte_length = description.byte_length,
        .length = description.byte_length / kind.elementSize(),
        .buffer_byte_length = buffer_byte_length,
        .buffer_detached = description.detached,
        .buffer_shared = description.shared,
    };
}

/// view.[[ViewedArrayBuffer]]. Owned.
pub fn viewBuffer(view: Value) Error!Value {
    const buffer = engine.getViewedArrayBuffer(view.realm, view.value) catch |err| return fromEngineError(err);
    return adopt(view.realm, buffer);
}

/// Construct(ctor-of-kind, « buffer, byteOffset, length »): `length` in
/// elements (bytes for a DataView). Owned.
pub fn newView(kind: ViewKind, buffer: Value, byte_offset: usize, length: usize) Error!Value {
    const view = engine.createArrayBufferView(buffer.realm, kind.toEngine(), buffer.value, byte_offset, length) catch |err|
        return fromEngineError(err);
    return adopt(buffer.realm, view);
}

/// TransferArrayBuffer(O). Owned; null when it cannot be transferred.
pub fn transferBuffer(buffer: Value) ?Value {
    const transferred = engine.transferArrayBuffer(buffer.realm, buffer.value) catch return null;
    return adopt(buffer.realm, transferred);
}

pub fn canTransferBuffer(buffer: Value) bool {
    return engine.canTransferArrayBuffer(buffer.realm, buffer.value);
}

pub fn isDetachedBuffer(buffer: Value) bool {
    return engine.isDetachedBuffer(buffer.realm, buffer.value);
}

/// The bytes of an ArrayBuffer, borrowed until script next runs or the
/// buffer detaches; null when detached.
pub fn bufferBytes(buffer: Value) ?[]u8 {
    return engine.borrowArrayBufferBytes(buffer.realm, buffer.value);
}

/// AllocateArrayBuffer(%ArrayBuffer% of `realm`, n). Owned; null on
/// allocation failure.
pub fn allocateBufferIn(realm: Realm, byte_length: usize) ?Value {
    const buffer = engine.allocateArrayBuffer(realm.ctx, byte_length) catch return null;
    return adopt(realm.ctx, buffer);
}

/// The same with a copy of `bytes` in it, which no zeros were written for before.
pub fn bufferOf(realm: Realm, bytes: []const u8) ?Value {
    return adopt(realm.ctx, engine.createArrayBuffer(realm.ctx, bytes) catch return null);
}

/// What a start algorithm returned: its completion, or - a TransformStream's,
/// "an algorithm that returns startPromise" - a promise script never reaches,
/// BORROWED from its stream.
pub const Started = union(enum) {
    normal: Value,
    thrown: Value,
    internal: *runtime.InternalPromise,

    pub fn of(completion: Completion) Started {
        return switch (completion) {
            .normal => |value| .{ .normal = value },
            .thrown => |value| .{ .thrown = value },
        };
    }

    pub fn deinit(self: Started) void {
        switch (self) {
            .normal, .thrown => |value| dispose(value),
            .internal => {},
        }
    }
};

/// The completion of a call: a normal return value or a thrown value.
pub const Completion = union(enum) {
    normal: Value,
    thrown: Value,

    pub fn deinit(self: Completion) void {
        switch (self) {
            .normal, .thrown => |v| dispose(v),
        }
    }
};

/// A promise script reads off an attribute: a reader's or a writer's
/// [[closedPromise]], a writer's [[readyPromise]].
///
/// Most are never read - a pipe's reader and writer are the pipe's own, a loop
/// of read() asks for no `closed` - and a writer's [[readyPromise]] is replaced
/// at every change of backpressure. So the engine's promise is made when script
/// first reads the attribute (`read`), in the state the slot has by then, and
/// is the same object from there on, until the specification sets the slot to a
/// new promise (`renew`). Without it the slot is its state, the reason it was
/// rejected with, and the specification's own steps that wait on it - a pipe's,
/// a tee's - as any promise script never has is (runtime.InternalPromise).
/// Blink, Gecko and WebKit make each with its object
/// (writable_stream_default_writer.cc, WritableStreamDefaultWriter.cpp,
/// WritableStreamInternals.js).
///
/// Script cannot tell. A promise that settled before it was read is one made
/// settled, reacted to in the same turn; one read before is settled where the
/// specification settles it. Its [[PromiseIsHandled]] is true wherever the
/// specification rejects one of these slots, so an unread rejection is no
/// `unhandledrejection` either way (`reject`).
///
/// A field of the object whose slot it is, traced from it (`trace`, in its
/// `traceHeldNodes`); `deinit` at the object's end.
pub const LazyPromise = struct {
    /// The error that a reader's or a writer's promises are rejected with when it is released: a TypeError, made when somebody first asks for it. Script asks
    /// for few. What a pipe, a tee or a body's reader releases script never has, and an error, with the stack that it takes note of, was a tenth of what a
    /// short pipe costs. A part of the reader or writer, one for all of its promises: they are rejected with the same error.
    pub const Released = struct {
        of: enum { reader, writer },
        made: ?engine.TracedValueHold = null,

        pub fn release(self: *Released) void {
            if (self.made) |kept| kept.release();
            self.made = null;
        }

        /// BORROWED. Undefined where it cannot be made, or kept.
        fn get(self: *Released, owner: *runtime.Instance) Value {
            if (self.made == null) make: {
                const realm = Realm.of(owner) catch break :make;
                const e = realm.typeError(switch (self.of) {
                    .reader => "Reader was released",
                    .writer => "Writer was released",
                }) catch break :make;
                defer dispose(e);
                self.made = engine.keepValueTraced(e.realm, e.value) catch null;
            }
            return .{ .value = if (self.made) |kept| kept.value() else .undefined, .realm = owner.ctx };
        }

        /// From the owner's `traceHeldNodes`, whichever of its promises has the error: between two of them that are rejected with it, a collection may come.
        pub fn trace(self: *const Released, tracer: *engine.Tracer) void {
            if (self.made) |kept| kept.trace(tracer);
        }
    };

    /// The slot's state, and the steps waiting on it.
    internal: runtime.InternalPromise,
    /// Why it was rejected: traced, since an error routinely reaches its stream
    /// (js.slot.stored_error). Null too when it could not be kept (out of
    /// memory): undefined then.
    reason: ?TracedValue = null,
    /// It was rejected with this instead (`rejectReleased`).
    released: ?*Released = null,
    /// The engine's promise, once script has read it.
    made: Made = .none,

    const Made = union(enum) {
        none,
        /// Traced with its capability (engine.keepPromiseCapabilityTraced).
        pending: engine.PromiseCapability,
        settled: TracedValue,
    };

    /// "A new promise", for `owner`'s slot.
    pub fn init(owner: *runtime.Instance) LazyPromise {
        return .{ .internal = .init(owner) };
    }

    /// The owner's end.
    pub fn deinit(self: *LazyPromise) void {
        self.internal.deinit();
        self.release();
    }

    /// "Set the slot to a new promise." The one before it stays script's.
    pub fn renew(self: *LazyPromise) void {
        self.internal.renew();
        self.release();
    }

    /// Whether its owner's end has nothing to do for it: no steps wait, script never had it, and it keeps no reason.
    pub fn holdsNothing(self: *const LazyPromise) bool {
        return self.internal.holdsNothing() and self.reason == null and self.made == .none;
    }

    fn release(self: *LazyPromise) void {
        const reason = self.reason;
        const made = self.made;
        self.reason = null;
        self.released = null;
        self.made = .none;
        if (reason) |kept| kept.release();
        switch (made) {
            .none => {},
            .pending => |capability| {
                var ended = capability;
                engine.releasePromiseCapability(&ended);
            },
            .settled => |promise| promise.release(),
        }
    }

    pub fn isPending(self: *const LazyPromise) bool {
        return self.internal.state == .pending;
    }

    /// "Resolve the slot with undefined". Settled already, it stays as it is.
    pub fn resolve(self: *LazyPromise) void {
        if (!self.isPending()) return;
        self.internal.fulfill();
        self.settleMade(null);
    }

    /// "Reject the slot with `reason`" (BORROWED) and "set its
    /// [[PromiseIsHandled]] to true", which the specification always does
    /// together. Settled already, it stays as it is.
    pub fn reject(self: *LazyPromise, reason: Value) void {
        if (!self.isPending()) return;
        self.reason = TracedValue.keep(self.internal.owner, reason) catch null;
        self.internal.rejectWaiting(reason.value);
        self.settleMade(reason);
    }

    /// The slot is rejected with a reader's or a writer's TypeError at its
    /// release ("ReadableStreamReaderGenericRelease" steps 4 to 6,
    /// "WritableStreamDefaultWriterEnsureReadyPromiseRejected" and its
    /// closed counterpart): settled already, it is a new promise.
    pub fn rejectReleased(self: *LazyPromise, released: *Released) void {
        if (!self.isPending()) self.renew();
        // Script has the promise, or steps wait for it: they are told now.
        if (self.made != .none or self.internal.first != null) return self.reject(released.get(self.internal.owner));
        self.released = released;
        self.internal.rejectWaiting(.undefined);
    }

    /// The promise script has, settled: after the slot's own waiting steps,
    /// which were there first (`react`).
    fn settleMade(self: *LazyPromise, rejection: ?Value) void {
        var capability = switch (self.made) {
            .none, .settled => return,
            .pending => |capability| capability,
        };
        const realm = self.internal.owner.ctx;
        const settled = if (rejection) |reason| engine.rejectPromise(&capability, reason.value) else engine.resolvePromise(&capability, .undefined);
        // On an error (a terminating agent) script's promise stays pending: it
        // runs no more of script's reactions.
        settled catch {};
        // The capability keeps the promise, traced, until another hold does:
        // settling can allocate, and an allocation collect.
        const kept: ?TracedValue = blk: {
            const promise = capability.promiseValue() orelse break :blk null;
            if (rejection != null) engine.markPromiseAsHandled(realm, promise);
            break :blk TracedValue.keep(self.internal.owner, .{ .value = promise, .realm = realm }) catch null;
        };
        self.made = if (kept) |promise| .{ .settled = promise } else .none;
        engine.releasePromiseCapability(&capability);
    }

    /// The slot's promise, for script. OWNED.
    pub fn read(self: *LazyPromise) Error!Value {
        const owner = self.internal.owner;
        switch (self.made) {
            .settled => |promise| return promise.holdStrongly(),
            .pending => |*capability| {
                const promise = capability.promiseValue() orelse return error.OutOfMemory;
                return clone(.{ .value = promise, .realm = owner.ctx });
            },
            .none => {},
        }
        const realm: Realm = try .of(owner);
        const promise: Value = switch (self.internal.state) {
            .pending => {
                var capability = engine.createPromise(realm.ctx) catch |err| return fromEngineError(err);
                errdefer engine.releasePromiseCapability(&capability);
                const promise = engine.retainValue(realm.ctx, capability.promiseValue().?) catch |err| return fromEngineError(err);
                // Out of memory it stays a root while its realm is attached, as
                // `Deferred.keepCapabilityTraced`.
                engine.keepPromiseCapabilityTraced(owner, &capability) catch {};
                self.made = .{ .pending = capability };
                return adopt(realm.ctx, promise);
            },
            .fulfilled => try realm.promiseResolvedWithUndefined(),
            .rejected => blk: {
                const rejected = try realm.promiseRejectedWith(self.reasonValue());
                engine.markPromiseAsHandled(realm.ctx, rejected.value);
                break :blk rejected;
            },
            .following => invariant.fail(@src(), "closed and ready are only ever resolved with undefined"),
        };
        errdefer dispose(promise);
        self.made = .{ .settled = try TracedValue.keep(owner, promise) };
        return promise;
    }

    /// BORROWED.
    fn reasonValue(self: *const LazyPromise) Value {
        if (self.released) |released| return released.get(self.internal.owner);
        return if (self.reason) |reason| reason.get() else .{ .value = .undefined, .realm = self.internal.owner.ctx };
    }

    /// WebIDL "react to" the slot's promise, for the specification's own steps
    /// (runtime.InternalPromise.react says what `reaction`'s memory must be).
    /// In order with script's reactions: those made before script had the
    /// promise wait in the slot, which settles first; after, on the promise.
    pub fn react(self: *LazyPromise, reaction: *runtime.InternalPromise.Reaction) void {
        switch (self.made) {
            .pending => |*capability| if (capability.promiseValue()) |promise| return reaction.followEngine(promise),
            .none, .settled => {},
        }
        if (self.internal.state == .rejected) return self.internal.reactRejected(reaction, self.reasonValue().value);
        self.internal.react(reaction);
    }

    /// From the owner's `traceHeldNodes`, in the collection's atomic pause.
    pub fn trace(self: *const LazyPromise, tracer: *engine.Tracer) void {
        if (self.reason) |reason| reason.trace(tracer);
        switch (self.made) {
            .none => {},
            .pending => |*capability| engine.tracePromiseCapability(tracer, capability),
            .settled => |promise| promise.trace(tracer),
        }
    }
};

/// A promise together with the capability to settle it - the spec's
/// "a new promise", later "resolve"d or "reject"ed.
///
/// [[PromiseState]] has no engine operation (JavaScriptCore has none): a
/// Deferred's promise is settled only through the Deferred, so the Deferred
/// records it, in a cell of its own that its copies share.
///
/// (A reader's and a writer's own promises, which script reads off an
/// attribute, are a `LazyPromise`.)
///
/// Settling also releases the capability: a settled Deferred never settles
/// again, so its resolver and the capability's promise - two of the three
/// handles a pending Deferred holds - are released then, and a settled one
/// keeps its own hold on the promise alone. Every copy carries the same
/// capability and reads the shared cell before touching it: settled means
/// released (resolve, reject and deinit leave it alone). The cell stays one
/// byte: a capability in it put every Deferred in a larger size class of the
/// allocator, whose buckets the streams' churn mapped and unmapped (lane
/// leakcheck1's gc_bench: +17-23% instructions per Response.text()). A
/// Deferred lives as long as the object that keeps it, so the two counted per
/// settled promise per live stream.
pub const Deferred = struct {
    /// OWNED while the promise is pending; released by the settle that
    /// sets `settled` (or by deinit, if none did).
    capability: engine.PromiseCapability,
    /// Owned: the Deferred's own hold on the promise, which outlives the
    /// capability (`deinitResolverOnly` keeps it for the caller).
    promise: Value,
    /// Whether resolve or reject has run, and whether the capability has
    /// been released (at the end of that settle). Allocated with
    /// `allocator`; shared by every copy.
    settled: *Cell,
    allocator: std.mem.Allocator,
    /// The streams object that keeps the promise, and where (`traceFrom`):
    /// `promise` holds no handle then - only its realm - and every read of
    /// the promise goes through the object's slot (`promiseOf`).
    traced: ?Traced = null,

    pub const Traced = struct {
        owner: *runtime.Instance,
        slot: engine.TracedSlot,
    };

    /// The state every copy of a Deferred reads. Two bytes, in the
    /// allocator's smallest class, as the one-byte flag it replaces.
    pub const Cell = struct {
        /// resolve or reject has run (or is running: set first, as the
        /// resolving functions set alreadyResolved).
        settled: bool = false,
        /// The capability has been released - by the settle's end, or by
        /// deinit. A capability kept traced (`keepCapabilityTraced`) is
        /// traced until then, the settle's own run included: resolving can
        /// allocate (reaction jobs, a thenable's `then`), and a collection
        /// there must not empty the hold before the settle has read it back
        /// for its object's slot (lane leak2).
        released: bool = false,
    };

    pub fn init(realm: Realm) Error!Deferred {
        var capability = engine.createPromise(realm.ctx) catch |err| return fromEngineError(err);
        errdefer engine.releasePromiseCapability(&capability);
        const promise = engine.retainValue(realm.ctx, capability.promiseValue().?) catch |err| return fromEngineError(err);
        errdefer promise.release();
        const allocator = realm.ctx.allocator;
        const settled = try allocator.create(Cell);
        settled.* = .{};
        return .{
            .capability = capability,
            .promise = adopt(realm.ctx, promise),
            .settled = settled,
            .allocator = allocator,
        };
    }

    /// A new promise already resolved with undefined.
    pub fn initResolved(realm: Realm) Error!Deferred {
        var d = try init(realm);
        d.resolve(realm, try realm.undefinedValue());
        return d;
    }

    /// Settling an already-settled promise is a no-op, as in the spec.
    pub fn resolve(self: Deferred, realm: Realm, value: Value) void {
        _ = realm;
        self.settle(.{ .resolve = value });
    }

    pub fn resolveUndefined(self: Deferred, realm: Realm) void {
        self.resolve(realm, .{ .value = .undefined, .realm = realm.ctx });
    }

    pub fn reject(self: Deferred, realm: Realm, reason: Value) void {
        _ = realm;
        self.settle(.{ .reject = reason });
    }

    /// Resolve or reject the promise once, then release the capability.
    /// Settled is recorded BEFORE the engine settles it, as the resolving
    /// functions set alreadyResolved before anything else (ECMAScript
    /// CreateResolvingFunctions, 27.2.1.3): resolving with an object reads its
    /// `then`, which runs script, and a settle that script reaches is a
    /// no-op - never a second settle of a promise already resolved with a
    /// thenable, nor a second release of the capability. An engine failure
    /// (a terminating agent) leaves the promise pending and settleable.
    fn settle(self: Deferred, how: union(enum) { resolve: Value, reject: Value }) void {
        if (self.settled.settled) return;
        self.settled.settled = true;
        var capability = self.capability;
        const done = switch (how) {
            .resolve => |value| engine.resolvePromise(&capability, value.value),
            .reject => |reason| engine.rejectPromise(&capability, reason.value),
        };
        done catch {
            self.settled.settled = false;
            return;
        };
        // A traced promise goes into its object's slot now, while the
        // capability still holds it (`traceFrom`): from here on only the
        // slot does. One that could not be kept leaves the slot empty, never
        // holding the promise it replaces: a reader then finds none
        // (`promiseOf` answers null) rather than an older one.
        if (self.traced) |t| {
            if (capability.promiseValue()) |promise| keepTracedOrForget(t.owner, t.slot, .{ .value = promise, .realm = self.promise.realm }) else forgetTraced(t.owner, t.slot);
        }
        engine.releasePromiseCapability(&capability);
        self.settled.released = true;
    }

    /// [[PromiseState]] is "pending".
    pub fn isPending(self: Deferred) bool {
        return !self.settled.settled;
    }

    /// From now on `owner` keeps the promise, and the Deferred lets go of its
    /// own hold: a streams object's promise slot - a tee's cancelPromise, a
    /// transform controller's [[finishPromise]] - lives as long as its
    /// object, and a promise whose result or reactions reach back to the
    /// object no longer keeps it from the collector. While the promise is pending its capability holds
    /// it (realm-tagged: protocol_realms weakens it at the realm's detach),
    /// and it is read from there; it goes into `owner`'s slot `at` - traced
    /// (keepTraced) - when it settles (`settle`), or now if it has. `owner`
    /// is wrapped already (every streams object is, from its setup:
    /// traceBoth).
    ///
    /// The slot is never emptied: a later promise of the same slot takes it
    /// over when it settles, and it goes with the object's wrapper.
    pub fn traceFrom(self: *Deferred, owner: *runtime.Instance, at: engine.TracedSlot) void {
        if (self.traced != null) return;
        if (self.settled.settled) keepTracedOrForget(owner, at, self.promise);
        dispose(self.promise);
        self.promise = .{ .value = .undefined, .realm = self.promise.realm };
        self.traced = .{ .owner = owner, .slot = at };
    }

    /// The promise has been handed out - a method's return value, a pull's
    /// result - and from here on the Deferred only settles it: it lets go of
    /// its own hold. While the promise is pending its capability holds it
    /// (realm-tagged: protocol_realms weakens it at the realm's detach), and
    /// once it is settled nothing here does - whoever it was handed to
    /// keeps it. A handed-over Deferred's promise is read only while it is
    /// pending (`pendingPromise`; `promiseOf` reads it so too); `deinit` stays
    /// as it was.
    ///
    /// A Deferred's own hold is a strong engine handle, and a read a
    /// destroyed document never finishes keeps its Deferred: a body read's
    /// promise (fetch_body.FullRead) and its stream's pull promise
    /// (fetch_body.PipeStream) rooted the realm of a closed popup for the
    /// Browser's life (lane hleakoac1), and so did every streams promise a
    /// stalled read, write, pipe, tee or transform kept (lane leak2).
    /// `traceFrom` would also do, at the price of a private property set per
    /// settled promise, for a slot nothing reads.
    pub fn handOver(self: *Deferred) void {
        dispose(self.takePromise());
    }

    /// The promise as a result to hand out - a method's return value, a
    /// reaction's result - OWNED by the caller: the Deferred's own hold,
    /// moved, so no second handle is made, and the Deferred handed over
    /// (`handOver`) from here on. The spec's "a new promise" that an
    /// algorithm returns and only settles afterwards is this.
    pub fn takePromise(self: *Deferred) Value {
        invariant.assert(self.traced == null, @src());
        const promise = self.promise;
        self.promise = .{ .value = .undefined, .realm = promise.realm };
        return promise;
    }

    /// Whether the promise was handed over (`takePromise`, `handOver`): the
    /// Deferred holds it no more.
    fn handedOver(self: Deferred) bool {
        return self.traced == null and self.promise.value == .undefined;
    }

    /// The promise while it is pending, OWNED (dispose it): a hold of its
    /// capability's promise - the capability holds it until it settles.
    /// Null once it has settled (a handed-over Deferred keeps nothing then),
    /// or out of memory. For a promise handed out and read again only while
    /// pending: a WritableStream's [[pendingAbortRequest]]'s (WritableStream-
    /// Abort step 5: it leaves the slot before it settles), a
    /// TransformStream's [[backpressureChangePromise]] (resolved and
    /// replaced in one step, TransformStreamSetBackpressure).
    pub fn pendingPromise(self: Deferred) ?Value {
        if (self.settled.settled) return null;
        const promise = self.capability.promiseValue() orelse return null;
        return clone(.{ .value = promise, .realm = self.promise.realm }) catch null;
    }

    /// From now on `owner` keeps the pending promise's capability as its
    /// member, traced from it (engine.keepPromiseCapabilityTraced), and no
    /// longer as a root: `owner`'s InternalState traces it in its
    /// `traceHeldNodes` (`traceCapability`) for as long as it keeps this
    /// Deferred, and settles it there, or makes it strong
    /// (`holdCapabilityStrongly`) before it lets it go unsettled - a tee's
    /// cancelPromise, whose branches are closed first, a pipe's promise, whose
    /// writer is released first. Blink: ScriptPromiseResolverBase::Trace
    /// visits resolver_, and the resolver is a Member of the writer, the
    /// stream (lane leak2, ruling leak2-2). Out of memory, or an engine without it,
    /// the capability stays strong - a root while its realm is attached, as
    /// before. Every copy of the Deferred shares the capability's state.
    pub fn keepCapabilityTraced(self: *Deferred, owner: *runtime.Instance) void {
        if (self.settled.settled) return;
        engine.keepPromiseCapabilityTraced(owner, &self.capability) catch {};
    }

    /// The owner's `traceHeldNodes` step for this Deferred, in the
    /// collection's atomic pause: a pending capability kept traced is
    /// marked - until the capability is released (`Cell.released`), so
    /// through the settle that ends it too.
    pub fn traceCapability(self: *const Deferred, tracer: *engine.Tracer) void {
        if (self.settled.released) return;
        engine.tracePromiseCapability(tracer, &self.capability);
    }

    /// The Deferred leaves its owner's traced set before it settles: its
    /// capability holds its promise strongly again
    /// (engine.keepPromiseCapabilityStrong), before anything that could
    /// collect runs - a traced hold no trace reached is emptied by the next
    /// full collection, even while script holds the promise, and its settle
    /// would then do nothing. Out of memory, it stays traced: if a
    /// collection then comes before its settle, the promise never settles -
    /// an OUT-OF-MEMORY-ONLY outcome (ruling traceerr1-2's policy).
    pub fn holdCapabilityStrongly(self: *Deferred) void {
        if (self.settled.settled) return;
        engine.keepPromiseCapabilityStrong(&self.capability) catch {};
    }

    /// The promise, OWNED (dispose it): a second hold for an untraced
    /// Deferred; for a traced one, a hold of its capability's promise while
    /// pending and a read of its object's slot once settled; for a
    /// handed-over one, `pendingPromise`. Null when there is none to give
    /// (out of memory, the owner's realm went, or a handed-over promise
    /// settled).
    pub fn promiseOf(self: Deferred) ?Value {
        if (self.traced) |t| {
            if (!self.settled.settled) return self.pendingPromise();
            return readTraced(.{ .ctx = self.promise.realm }, t.owner, t.slot);
        }
        if (self.handedOver()) return self.pendingPromise();
        return clone(self.promise) catch null;
    }

    /// A traced promise's slot is left as it is: the next promise of the
    /// slot takes it over when it settles, or it goes with its object
    /// (`traceFrom`).
    pub fn deinit(self: Deferred) void {
        self.deinitResolverOnly();
        if (self.traced == null) dispose(self.promise);
    }

    /// Release the capability, if the promise is still pending, and the
    /// cell, keeping `promise` for the caller.
    pub fn deinitResolverOnly(self: Deferred) void {
        if (!self.settled.settled) {
            var capability = self.capability;
            engine.releasePromiseCapability(&capability);
            self.settled.released = true;
        }
        self.allocator.destroy(self.settled);
    }
};

/// Owned: a second hold on `value`.
pub fn clone(value: Value) Error!Value {
    const held = engine.retainValue(value.realm, value.value) catch |err| return fromEngineError(err);
    return adopt(value.realm, held);
}

pub fn dispose(value: Value) void {
    engine.releaseValue(.{ .value = value.value });
}

pub fn disposeOptional(value: *?Value) void {
    if (value.*) |v| dispose(v);
    value.* = null;
}

/// The value BORROWED, as an engine operation takes it. Never an impl's
/// result: the binding releases what an impl returns - a value the impl keeps
/// goes back as `toReturnKept`, one made for the return as `toReturnOwned`.
pub fn toReturn(value: Value) runtime.JSValue {
    return (engine.Owned{ .value = value.value }).borrow();
}

/// A value the impl keeps (a stored promise), as the call's result: a hold of
/// the binding's own, which it releases once it is the result.
pub fn toReturnKept(value: Value) Error!runtime.JSValue {
    const held = engine.retainValue(value.realm, value.value) catch |err| return fromEngineError(err);
    return held.take();
}

/// A value made only to be returned, handed over: the binding releases it
/// once it is the call's result. Only for a value the impl keeps nowhere - a
/// stored promise (a writer's [[closeRequest]], say) must use `toReturnKept`,
/// or the binding frees it under its holder.
pub fn toReturnOwned(value: Value) runtime.JSValue {
    return value.value;
}

/// An IDL value's engine handle - an ArrayBufferView argument's, say - as a
/// Value of `realm`, owned: the caller disposes it, as the IDL value's owner
/// would have.
pub fn adoptHandle(realm: Realm, handle: *anyopaque) Value {
    return .{
        .value = .{ .handle = .{ .ptr = handle } },
        .realm = realm.ctx,
    };
}

/// The engine handle `value` is, BORROWED - for an IDL value that carries
/// one (an ArrayBufferView's `js`). Null for a value that is none (a
/// primitive, or a platform object named by `.instance`).
pub fn handleOf(value: Value) ?*anyopaque {
    return switch (value.value) {
        .handle => |h| h.ptr,
        else => null,
    };
}

pub fn isUndefined(value: Value) bool {
    return switch (value.value) {
        .undefined => true,
        .handle => engine.typeOf(value.realm, value.value) == .undefined,
        else => false,
    };
}

pub fn isFunction(value: Value) bool {
    return engine.isCallable(value.realm, value.value);
}

/// Type(value) is Object - functions included.
pub fn isObject(value: Value) bool {
    return switch (value.value) {
        .instance => true,
        .handle => engine.typeOf(value.realm, value.value) == .object,
        else => false,
    };
}
