//! Transform streams: the internal slots and abstract operations of WHATWG
//! Streams § 6 (TransformStream, TransformStreamDefaultController), and
//! § 9.3's "set up a TransformStream" for other specifications.
//!
//! The writable side is a WritableStream whose sink is this file's default
//! sink algorithms (§ 6.4.3); the readable side is a ReadableStream whose
//! source is the default source algorithms (§ 6.4.4). Step numbers are the
//! spec's.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const js = @import("streams_js.zig");
const sw = @import("streams_writable.zig");
const srd = @import("streams_readable.zig");
const engine = @import("engine");
const Hook = @import("hook.zig").Hook;
const List = @import("hook.zig").List;

const Value = js.Value;
const Realm = js.Realm;
const InternalPromise = runtime.InternalPromise;

// ============================================================================
// Internal slots
// ============================================================================

/// § 6.2.2 TransformStream internal slots. [[controller]], [[readable]] and
/// [[writable]] are traced edges (js.slot), and each of them keeps this
/// stream back: a script that keeps only `readable` keeps the transform it
/// pulls through.
pub const Stream = struct {
    /// Kept in the object's own State (runtime.OwnState).
    pub const embedded_in_state = true;
    pub const traced_fields = js.fieldsOf(&.{ js.slot.controller, js.slot.readable, js.slot.writable });

    allocator: std.mem.Allocator,
    /// [[backpressure]]; null is the spec's initial undefined.
    backpressure: ?bool = null,
    controller: ?*runtime.Instance = null,
    readable: ?*runtime.Instance = null,
    writable: ?*runtime.Instance = null,
    // The promises of 6.4's algorithms that no script can reach
    // (runtime.InternalPromise). Each is reacted to before control returns to
    // script, by the only algorithm that is given it, so none is ever an
    // unhandled rejection, as [[PromiseIsHandled]] is always true of the
    // spec's. A reaction waiting on one holds nothing: the sides and this
    // stream reach each other by traced edges, and a stream whose wait nobody
    // can end goes with it - Blink's TransformStream::Trace visits
    // backpressure_change_promise_, and the reactions are the promise's.
    /// [[backpressureChangePromise]]: resolved and replaced in one step
    /// (TransformStreamSetBackpressure), so always pending; undefined, and
    /// never read, while [[backpressure]] is.
    backpressure_change_promise: InternalPromise,
    /// InitializeTransformStream's startPromise, which both sides' start
    /// algorithms return. No internal slot of the stream (6.2.2): step 1's
    /// algorithm closes over it. One that never settles - start() threw, or
    /// returned a promise that never does - keeps nothing alive here
    /// (lane ctor1, tests/v8/ctor1_transform_stream_start_test.zig).
    start_promise: InternalPromise,
    /// What TransformStreamDefaultSinkWriteAlgorithm step 3.3 returns, the
    /// result of reacting to [[backpressureChangePromise]]: the writable
    /// side's sinkWritePromise while a write waits for room. One is enough:
    /// a writable stream has one write in flight, until this has settled.
    write_promise: InternalPromise,
    /// Step 3.3's reaction, then the one by which `write_promise` takes over
    /// `transform_promise` (step 3.3.5): one after the other, for one write.
    write_wait: InternalPromise.Reaction = undefined,
    /// What TransformStreamDefaultControllerPerformTransform returns, the
    /// result of reacting to transformPromise. One, as `write_promise`.
    transform_promise: InternalPromise,
    /// HTML [[Detached]]: set once the stream is transferred
    /// (StructuredSerializeWithTransfer step 5.6).
    detached: bool = false,

    pub fn deinit(self: *Stream) void {
        self.backpressure_change_promise.deinit();
        self.start_promise.deinit();
        self.write_promise.deinit();
        self.transform_promise.deinit();
    }

    /// runtime.VTable.ends_plainly: no promise of its algorithms keeps a reason or another promise. (An edge is its wrapper's, and goes with that.)
    pub fn endsPlainly(state: anytype) bool {
        comptime runtime.endKnowsFields(Stream, &.{ "allocator", "backpressure", "controller", "readable", "writable", "backpressure_change_promise", "start_promise", "write_promise", "write_wait", "transform_promise", "detached" });
        const self: *const Stream = &state._embedded;
        return self.backpressure_change_promise.result == null and self.start_promise.result == null and self.write_promise.result == null and self.transform_promise.result == null;
    }

    /// The room of the steps that wait for one: a stream that has ended mostly has those of its readable side's last pull, which nothing will let run.
    pub fn letGo(state: anytype) void {
        const self: *Stream = &state._embedded;
        self.deinit();
    }
};

/// The transformer's algorithms (§ 6.3.2 [[transformAlgorithm]] etc.).
/// Each returns a promise (js.Promised).
pub const Transformer = struct {
    ctx: ?*anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        transform: *const fn (ctx: ?*anyopaque, realm: Realm, controller: *runtime.Instance, chunk: Value) js.Error!js.Promised,
        flush: *const fn (ctx: ?*anyopaque, realm: Realm, controller: *runtime.Instance) js.Error!js.Promised,
        cancel: *const fn (ctx: ?*anyopaque, realm: Realm, controller: *runtime.Instance, reason: Value) js.Error!js.Promised,
        deinit: *const fn (ctx: ?*anyopaque, allocator: std.mem.Allocator) void,
        /// The controller takes the algorithms over: it traces what they
        /// close over (a JavaScript transformer's values). Null for native
        /// algorithms.
        /// Fails when the controller could not keep what the transformer's
        /// algorithms run on (lane traceerr1): the setup fails.
        attach: ?*const fn (ctx: ?*anyopaque, controller: *runtime.Instance) error{OutOfMemory}!void = null,
        /// The controller's traceHeldNodes, while it has the algorithms: what
        /// they run with (js.AlgorithmValues). In the collection's atomic
        /// pause. Null for native algorithms.
        trace: ?*const fn (ctx: ?*anyopaque, tracer: *engine.Tracer) void = null,
    };

    /// The transformer as its controller has it, script's own moved into
    /// `script`, a part of the controller.
    fn keptIn(self: Transformer, script: *JsTransformer) Transformer {
        if (self.vtable != &JsTransformer.vtable) return self;
        const given: *JsTransformer = @ptrCast(@alignCast(self.ctx.?));
        script.* = given.*;
        given.* = .{};
        return script.algorithms();
    }
};

/// § 6.3.2 TransformStreamDefaultController internal slots.
pub const Controller = struct {
    /// Kept in the object's own State (runtime.OwnState).
    pub const embedded_in_state = true;
    pub const traced_fields = js.fieldsOf(&.{js.slot.stream});

    allocator: std.mem.Allocator,
    /// The controller these are the slots of: the owner of [[finishPromise]]
    /// and of the reason its steps carry (js.slot.finish_reason).
    instance: *runtime.Instance,
    /// Kept by a traced edge (js.slot.stream), as the stream keeps this.
    stream: *runtime.Instance,
    /// Null once ClearAlgorithms has run.
    transformer: ?Transformer,
    /// What `transformer` runs with when it is script's own.
    script: JsTransformer = .{},
    /// [[finishPromise]]: "if it is not undefined, return it" reads it settled
    /// too. No page has it - an abort or a cancel hands on a promise of its
    /// own - and a close, which most transforms end with, needs no engine's.
    finish_promise: ?js.LazyPromise = null,

    pub fn deinit(self: *Controller) void {
        clearAlgorithms(self);
        if (self.finish_promise) |*finish| finish.deinit();
    }

    /// runtime.VTable.ends_plainly: its algorithms are cleared, as those of a transform that has ended are.
    pub fn endsPlainly(state: anytype) bool {
        comptime runtime.endKnowsFields(Controller, &.{ "allocator", "instance", "stream", "transformer", "script", "finish_promise" });
        const self: *const Controller = &state._embedded;
        return self.transformer == null and (self.finish_promise == null or self.finish_promise.?.holdsNothing());
    }

    /// VTable.trace_held_nodes (runtime.lifetime.heldNodesOf): what
    /// [[finishPromise]] keeps (lane leak2), and what the algorithms run with,
    /// traced from the controller.
    pub fn traceHeldNodes(instance: *runtime.Instance, tracer: *engine.Tracer) void {
        const self = controllerOf(instance) orelse return;
        if (self.finish_promise) |*finish| finish.trace(tracer);
        if (self.transformer) |transformer| if (transformer.vtable.trace) |trace| trace(transformer.ctx, tracer);
    }
};

/// Each object's internal slots, kept in its own State (`streams_readable.
/// stream_slots`).
pub const stream_slots = runtime.OwnState(interfaces.TransformStream.State, Stream);
pub const controller_slots = runtime.OwnState(interfaces.TransformStreamDefaultController.State, Controller);

pub fn streamOf(instance: *runtime.Instance) ?*Stream {
    return stream_slots.get(instance);
}

pub fn controllerOf(instance: *runtime.Instance) ?*Controller {
    return controller_slots.get(instance);
}

fn streamSlots(instance: *runtime.Instance) *Stream {
    return streamOf(instance).?;
}

// ============================================================================
// Transformer from an author object (§ 6.4.2 SetUpTransformStreamDefault-
// ControllerFromTransformer steps 2-7)
// ============================================================================

/// The algorithms of the Transformer dictionary, and the object itself as the
/// callbacks' "callback this value".
///
/// Made by the constructor (`convertTransformer`) and moved into the
/// controller's own State when that is made (`Transformer.keptIn`), which
/// traces them (`attach`, setUpController) until ClearAlgorithms.
///
/// `start` is not one of the controller's algorithms: the constructor takes it
/// out before the controller takes the rest over, and invokes it itself (steps
/// 12-13) with the transformer as `this`. start() may clear the algorithms -
/// controller.terminate() and controller.error() run ClearAlgorithms - so
/// nothing of the constructor's call may be one of them (lane crashes9).
/// Gecko's constructor invokes its local transformerDict.mStart with
/// transformerObj (dom/streams/TransformStream.cpp, TransformStream::
/// Constructor step 12); Blink calls "start" on the transformer object itself,
/// CallOrNoop1(script_state, transformer, "start", ...) (core/streams/
/// transform_stream.cc, TransformStream::InitInternal) - neither through the
/// controller's algorithms.
pub const JsTransformer = struct {
    values: js.AlgorithmValues(Member) = .{},

    pub const Member = enum { this, transform, flush, cancel };

    /// Its algorithms, for the controller that is made with them.
    pub fn algorithms(self: *JsTransformer) Transformer {
        return .{ .ctx = self, .vtable = &vtable };
    }

    fn attachErased(ctx: ?*anyopaque, controller: *runtime.Instance) error{OutOfMemory}!void {
        const self: *JsTransformer = @ptrCast(@alignCast(ctx.?));
        // `this` for the calls that use it.
        if (!self.values.has(.transform) and !self.values.has(.flush) and !self.values.has(.cancel)) self.values.drop(.this);
        try self.values.keepTraced(controller);
    }

    fn traceErased(ctx: ?*anyopaque, tracer: *engine.Tracer) void {
        const self: *JsTransformer = @ptrCast(@alignCast(ctx.?));
        self.values.trace(tracer);
    }

    fn deinitErased(ctx: ?*anyopaque, _: std.mem.Allocator) void {
        const self: *JsTransformer = @ptrCast(@alignCast(ctx.?));
        self.values.release();
    }

    fn transformErased(ctx: ?*anyopaque, realm: Realm, controller: *runtime.Instance, chunk: Value) js.Error!js.Promised {
        const self: *JsTransformer = @ptrCast(@alignCast(ctx.?));
        // Step 5: invoke transform with « chunk, controller ».
        const f = self.values.get(realm, .transform) orelse return defaultTransform(realm, controller, chunk);
        return realm.invokeAlgorithm(callbacks.call.TransformerTransformCallback, f, self.values.get(realm, .this), .{ .chunk = chunk.value, .controller = controller });
    }

    fn flushErased(ctx: ?*anyopaque, realm: Realm, controller: *runtime.Instance) js.Error!js.Promised {
        const self: *JsTransformer = @ptrCast(@alignCast(ctx.?));
        // Steps 3 and 6: invoke flush with « controller ».
        const f = self.values.get(realm, .flush) orelse return .resolved;
        return realm.invokeAlgorithm(callbacks.call.TransformerFlushCallback, f, self.values.get(realm, .this), .{ .controller = controller });
    }

    fn cancelErased(ctx: ?*anyopaque, realm: Realm, _: *runtime.Instance, reason: Value) js.Error!js.Promised {
        const self: *JsTransformer = @ptrCast(@alignCast(ctx.?));
        // Steps 4 and 7: invoke cancel with « reason ».
        const f = self.values.get(realm, .cancel) orelse return .resolved;
        return realm.invokeAlgorithm(callbacks.call.TransformerCancelCallback, f, self.values.get(realm, .this), .{ .reason = reason.value });
    }

    const vtable = Transformer.VTable{
        .transform = transformErased,
        .flush = flushErased,
        .cancel = cancelErased,
        .deinit = deinitErased,
        .attach = attachErased,
        .trace = traceErased,
    };
};

/// Step 2: the default transformAlgorithm - enqueue the chunk unchanged.
fn defaultTransform(realm: Realm, controller: *runtime.Instance, chunk: Value) js.Error!js.Promised {
    // 2.1 Let result be TransformStreamDefaultControllerEnqueue(controller, chunk).
    if (try controllerEnqueueCompletion(realm, controller, chunk)) |e| {
        defer js.dispose(e);
        // 2.2 An abrupt completion is a rejected promise.
        return .{ .promise = try realm.promiseRejectedWith(e) };
    }
    // 2.3
    return .resolved;
}

/// What § 6.2.4's constructor uses of the Transformer dictionary.
pub const TransformerDict = struct {
    transformer: JsTransformer = .{},
    /// transformerDict["start"], the constructor's own.
    start: js.Given = .absent,

    pub fn release(self: *TransformerDict) void {
        self.transformer.values.release();
        self.start.drop();
    }
};

/// § 6.2.4 constructor steps 2-4: `transformer` converted to an IDL value of
/// type Transformer. `object`, which is the algorithms' callback this value, is
/// BORROWED until the controller has taken them over; null (step 1) converts as
/// an object with no member. OWNED (`release`).
pub fn convertTransformer(realm: Realm, allocator: std.mem.Allocator, object: ?Value) js.Error!TransformerDict {
    const given = object orelse return .{};
    // Step 2.
    var converted = engine.convertFromJS(dictionaries.Transformer, realm.ctx, given.value, allocator) catch |err| return js.fromEngineError(err);
    defer converted.release(allocator);
    const dict = &converted.value;
    // Steps 3-4: "If transformerDict["readableType"] exists, throw a
    // RangeError", and writableType - once every member has been read and
    // converted (GitHub #777).
    if (dict.readableType != null) return sw.throwRangeError(realm, "Invalid readableType specified");
    if (dict.writableType != null) return sw.throwRangeError(realm, "Invalid writableType specified");
    return .{
        .transformer = .{ .values = .{ .given = .init(.{
            .this = .lend(given.value),
            .transform = .take(&dict.transform),
            .flush = .take(&dict.flush),
            .cancel = .take(&dict.cancel),
        }) } },
        .start = .take(&dict.start),
    };
}

// ============================================================================
// § 6.4.1 Working with transform streams
// ============================================================================

pub fn newStream(ctx: runtime.Context) !*runtime.Instance {
    const instance = try interfaces.TransformStream.init(ctx.allocator, ctx);
    errdefer runtime.Instance.deinit(instance);
    const slots = try stream_slots.create(instance);
    slots.* = .{
        .allocator = ctx.allocator,
        .backpressure_change_promise = .init(instance),
        .start_promise = .init(instance),
        .write_promise = .init(instance),
        .transform_promise = .init(instance),
    };
    return instance;
}

/// InitializeTransformStream(stream, startPromise, writableHighWaterMark,
/// writableSizeAlgorithm, readableHighWaterMark, readableSizeAlgorithm), with
/// the stream's own startPromise: the caller settles it.
pub fn initialize(
    realm: Realm,
    stream_instance: *runtime.Instance,
    writable_hwm: f64,
    writable_size: sw.SizeAlgorithm,
    readable_hwm: f64,
    readable_size: sw.SizeAlgorithm,
) !void {
    const stream = streamSlots(stream_instance);
    // Step 1: Let startAlgorithm be an algorithm that returns startPromise -
    // run by each side's setup below, once (`startAlgorithm`).
    // Both sides keep this stream (their controllers trace it, `attachSide`)
    // and it keeps both: each side's start step holds this stream until a
    // microtask at the soonest, so the new stream is its maker's by
    // then (until the first side's setup traces it, it has no wrapper to be
    // collected with).
    // Steps 1-5: the writable side, whose sink is this stream.
    stream.writable = try sw.createWritableStream(realm, stream_instance.ctx, .{ .ctx = stream_instance, .vtable = &sink_vtable }, writable_hwm, writable_size);
    try engine.traceChildChecked(stream_instance, stream.writable.?, js.slot.writable);
    // Steps 6-8: the readable side, whose source is this stream.
    stream.readable = try srd.createReadableStream(realm, stream_instance.ctx, .{ .ctx = stream_instance, .vtable = &source_vtable }, readable_hwm, readable_size);
    try engine.traceChildChecked(stream_instance, stream.readable.?, js.slot.readable);
    // The sides' controllers traced this stream, which made its wrapper; one
    // the engine could not cache leaves it nobody's (the caller frees it).
    if (!engine.hasWrapper(stream_instance)) return error.OutOfMemory;
    // Steps 9-10: backpressure starts undefined and is set to true.
    stream.backpressure = null;
    setBackpressure(stream, true);
    // Step 11: Set stream.[[controller]] to undefined.
    stream.controller = null;
}

/// "Resolve startPromise with" what start() returned (the constructor's step
/// 12). A value that is no object fulfills it: no `then` is looked up on it.
/// An object needs the engine's promise resolve functions - its own `then` may
/// be script's - so startPromise follows an engine promise resolved with it,
/// one more promise only this stream's sides react to.
pub fn resolveStartPromise(realm: Realm, stream_instance: *runtime.Instance, value: Value) js.Error!void {
    const stream = streamSlots(stream_instance);
    if (!js.isObject(value)) return stream.start_promise.fulfill();
    stream.start_promise.follow(engine.createResolvedPromise(realm.ctx, value.value) catch |err| return js.fromEngineError(err));
}

/// TransformStreamError(stream, e)
pub fn errorStream(realm: Realm, stream_instance: *runtime.Instance, e: Value) void {
    const stream = streamSlots(stream_instance);
    // Step 1: Perform ! ReadableStreamDefaultControllerError(stream.[[readable]].[[controller]], e).
    if (stream.readable) |r| srd.defaultControllerError(realm, srd.streamOf(r).?.controller.?, e);
    // Step 2: Perform ! TransformStreamErrorWritableAndUnblockWrite(stream, e).
    errorWritableAndUnblockWrite(realm, stream_instance, e);
}

/// TransformStreamErrorWritableAndUnblockWrite(stream, e)
fn errorWritableAndUnblockWrite(realm: Realm, stream_instance: *runtime.Instance, e: Value) void {
    const stream = streamSlots(stream_instance);
    // Step 1: Perform ! TransformStreamDefaultControllerClearAlgorithms(stream.[[controller]]).
    if (stream.controller) |c| clearAlgorithms(controllerOf(c).?);
    // Step 2: Perform ! WritableStreamDefaultControllerErrorIfNeeded(stream.[[writable]].[[controller]], e).
    if (stream.writable) |w| sw.controllerErrorIfNeeded(realm, sw.streamOf(w).?.controller.?, e);
    // Step 3: Perform ! TransformStreamUnblockWrite(stream).
    unblockWrite(stream);
}

/// TransformStreamSetBackpressure(stream, backpressure)
fn setBackpressure(stream: *Stream, backpressure: bool) void {
    // Step 2: If stream.[[backpressureChangePromise]] is not undefined,
    // resolve it with undefined.
    stream.backpressure_change_promise.fulfill();
    // Step 3: Set stream.[[backpressureChangePromise]] to a new promise.
    stream.backpressure_change_promise.renew();
    // Step 4
    stream.backpressure = backpressure;
}

/// TransformStreamUnblockWrite(stream)
fn unblockWrite(stream: *Stream) void {
    if (stream.backpressure == true) setBackpressure(stream, false);
}

// ============================================================================
// § 6.4.2 Default controllers
// ============================================================================

pub fn newController(ctx: runtime.Context, stream_instance: *runtime.Instance, transformer: Transformer) !*runtime.Instance {
    const instance = try interfaces.TransformStreamDefaultController.init(ctx.allocator, ctx);
    errdefer runtime.Instance.deinit(instance);
    const slots = try controller_slots.create(instance);
    slots.* = .{ .allocator = ctx.allocator, .instance = instance, .stream = stream_instance, .transformer = null };
    slots.transformer = transformer.keptIn(&slots.script);
    return instance;
}

/// SetUpTransformStreamDefaultController(stream, controller, ...)
pub fn setUpController(realm: Realm, stream_instance: *runtime.Instance, controller_instance: *runtime.Instance) !void {
    _ = realm;
    // Steps 3-7: link them - each keeps the other; the algorithms are in the
    // controller's slots, and it takes them over (their values traced).
    streamSlots(stream_instance).controller = controller_instance;
    js.traceBoth(stream_instance, js.slot.controller, controller_instance, js.slot.stream) catch |err| {
        streamSlots(stream_instance).controller = null;
        return err;
    };
    const c = controllerOf(controller_instance).?;
    if (c.transformer) |t| if (t.vtable.attach) |attach| try attach(t.ctx, controller_instance);
}

/// TransformStreamDefaultControllerClearAlgorithms(controller)
fn clearAlgorithms(c: *Controller) void {
    if (c.transformer) |t| t.vtable.deinit(t.ctx, c.allocator);
    c.transformer = null;
}

/// TransformStreamDefaultControllerEnqueue(controller, chunk), returning its
/// abrupt completion's value (owned) instead of throwing it.
pub fn controllerEnqueueCompletion(realm: Realm, controller_instance: *runtime.Instance, chunk: Value) js.Error!?Value {
    const c = controllerOf(controller_instance).?;
    const stream = streamSlots(c.stream);
    // Step 2: Let readableController be stream.[[readable]].[[controller]].
    const readable_controller = srd.streamOf(stream.readable.?).?.controller.?;
    // Step 3: a readable side that cannot take a chunk is a TypeError.
    if (!srd.defaultCanCloseOrEnqueue(srd.defaultControllerOf(readable_controller).?)) {
        return try realm.typeError("Readable side is not in a state that permits enqueue");
    }
    // Step 4: Let enqueueResult be ReadableStreamDefaultControllerEnqueue(readableController, chunk).
    if (try srd.defaultControllerEnqueueCompletion(realm, readable_controller, chunk)) |e| {
        defer js.dispose(e);
        // 5.1 Perform ! TransformStreamErrorWritableAndUnblockWrite(stream, enqueueResult.[[Value]]).
        errorWritableAndUnblockWrite(realm, c.stream, e);
        // 5.2 Throw stream.[[readable]].[[storedError]].
        const readable = srd.streamOf(stream.readable.?).?;
        if (!readable.has_stored_error) return try js.clone(e);
        return srd.storedError(readable);
    }
    // Steps 6-7: publish backpressure.
    const backpressure = srd.defaultHasBackpressure(srd.defaultControllerOf(readable_controller).?);
    if (stream.backpressure == null or backpressure != stream.backpressure.?) setBackpressure(stream, true);
    return null;
}

/// TransformStreamDefaultControllerError(controller, e)
pub fn controllerError(realm: Realm, controller_instance: *runtime.Instance, e: Value) void {
    errorStream(realm, controllerOf(controller_instance).?.stream, e);
}

/// TransformStreamDefaultControllerPerformTransform(controller, chunk): the
/// stream's `transform_promise`.
fn performTransform(realm: Realm, controller_instance: *runtime.Instance, chunk: Value) js.Error!*InternalPromise {
    const c = controllerOf(controller_instance).?;
    const stream_instance = c.stream;
    const result = &streamSlots(stream_instance).transform_promise;
    result.renew();
    // Step 1: Let transformPromise be the result of the transform algorithm.
    const transform_promise = blk: {
        const t = c.transformer orelse break :blk js.Promised.resolved;
        break :blk try t.vtable.transform(t.ctx, realm, controller_instance, chunk);
    };
    defer transform_promise.deinit();
    // Step 2: Return the result of reacting to transformPromise with the
    // rejection steps below - holding the stream until it settles.
    realm.reactToPromised(transform_promise, stream_instance, null, onTransformFulfilled, onTransformRejected) catch result.fulfill();
    return result;
}

fn onTransformFulfilled(stream_instance: *runtime.Instance, _: Value) void {
    const stream = streamOf(stream_instance) orelse return;
    stream.transform_promise.fulfill();
}

fn onTransformRejected(stream_instance: *runtime.Instance, r: Value) void {
    const stream = streamOf(stream_instance) orelse return;
    const realm = Realm.of(stream_instance) catch return;
    // 2.1 Perform ! TransformStreamError(controller.[[stream]], r).
    errorStream(realm, stream_instance, r);
    // 2.2 Throw r.
    stream.transform_promise.reject(r.value);
}

/// TransformStreamDefaultControllerTerminate(controller)
pub fn controllerTerminate(realm: Realm, controller_instance: *runtime.Instance) js.Error!void {
    const c = controllerOf(controller_instance).?;
    const stream = streamSlots(c.stream);
    // Steps 2-3: close the readable side.
    srd.defaultControllerClose(realm, srd.streamOf(stream.readable.?).?.controller.?);
    // Steps 4-5: error the writable side with a TypeError.
    const e = try realm.typeError("TransformStream terminated");
    defer js.dispose(e);
    errorWritableAndUnblockWrite(realm, c.stream, e);
}

/// ReadableStreamDefaultControllerGetDesiredSize of the readable side.
pub fn controllerDesiredSize(controller_instance: *runtime.Instance) ?f64 {
    const c = controllerOf(controller_instance).?;
    const stream = streamSlots(c.stream);
    const readable_controller = srd.streamOf(stream.readable.?).?.controller.?;
    return srd.defaultGetDesiredSize(srd.defaultControllerOf(readable_controller).?);
}

// ============================================================================
// § 6.4.3 Default sinks and § 6.4.4 default sources
// ============================================================================

fn startAlgorithm(ctx: ?*anyopaque, _: Realm, _: *runtime.Instance) js.Error!js.Started {
    const stream_instance: *runtime.Instance = @ptrCast(@alignCast(ctx.?));
    // InitializeTransformStream step 1: an algorithm that returns startPromise.
    return .{ .internal = &streamSlots(stream_instance).start_promise };
}

/// TransformStreamDefaultSinkWriteAlgorithm(stream, chunk).
fn sinkWrite(ctx: ?*anyopaque, realm: Realm, _: *runtime.Instance, chunk: Value) js.Error!js.Promised {
    const stream_instance: *runtime.Instance = @ptrCast(@alignCast(ctx.?));
    const stream = streamSlots(stream_instance);
    // Step 3: wait out backpressure first.
    if (stream.backpressure == true) {
        // 3.1 Let backpressureChangePromise be stream.[[backpressureChangePromise]].
        // 3.3 Return the result of reacting to it with the steps below. They
        // return a promise (step 3.3.5), so the specification resolves this
        // result with it, and a page's own Promise.prototype.then is read and
        // called for it (ECMA-262 27.2.1.3.2 step 9, 27.2.2.2); not here
        // (runtime.InternalPromise, docs/deviations.md).
        stream.write_promise.renew();
        stream.write_wait = .init(realm.ctx, stream_instance, &backpressure_wait);
        stream.backpressure_change_promise.react(&stream.write_wait);
        return .{ .internal = &stream.write_promise };
    }
    // Step 4: Return ! TransformStreamDefaultControllerPerformTransform(controller, chunk).
    return .{ .internal = try performTransform(realm, stream.controller.?, chunk) };
}

/// Step 3.3's reaction. It keeps nothing. The chunk it transforms is the
/// writable side's write in flight, at the head of that controller's [[queue]]
/// until the write settles, where the fulfillment steps read it
/// (sw.inFlightChunk): Blink's ResponseFunction traces its chunk_
/// (transform_stream.cc), and a strong hold of it here was a root that a write
/// waiting for backpressure that never changes - nothing reads the readable
/// side - kept, with its realm (lane leak2). The stream, held here until lane
/// str652, is expected to be reached some other way until backpressure
/// changes; if it is not, nobody is left to change it.
const backpressure_wait: InternalPromise.Reaction.Steps = .{ .fulfilled = backpressureChanged, .rejected = neverRejected, .dropped = waitDropped };

/// 3.3's fulfillment steps.
fn backpressureChanged(reaction: *InternalPromise.Reaction) void {
    const stream_instance = reaction.object;
    const realm = Realm.ofContext(reaction.realm) catch return;
    const stream = streamOf(stream_instance) orelse return;
    // 3.3.1-3.3.2 Let writable be stream.[[writable]], and state its state.
    const writable = sw.streamOf(stream.writable.?).?;
    // 3.3.3 If state is "erroring", throw writable.[[storedError]].
    if (writable.state == .erroring) {
        const stored_error = sw.storedError(writable);
        defer js.dispose(stored_error);
        return stream.write_promise.reject(stored_error.value);
    }
    // 3.3.5 Return ! TransformStreamDefaultControllerPerformTransform(controller, chunk):
    // what the steps return resolves the reaction's promise.
    const chunk = sw.inFlightChunk(writable.controller.?) orelse return stream.write_promise.fulfill();
    defer js.dispose(chunk);
    const transformed = performTransform(realm, stream.controller.?, chunk) catch return stream.write_promise.fulfill();
    stream.write_wait = .init(realm.ctx, stream_instance, &write_adoption);
    transformed.reactInJob(&stream.write_wait) catch stream.write_promise.fulfill();
}

/// [[backpressureChangePromise]] is only ever resolved.
fn neverRejected(_: *InternalPromise.Reaction, _: runtime.JSValue) void {}

/// The reaction is a part of the stream: nothing of its own to free.
fn waitDropped(_: *InternalPromise.Reaction) void {}

/// `write_promise`, resolved with `transform_promise`, settles as it did.
const write_adoption: InternalPromise.Reaction.Steps = .{ .fulfilled = writeTransformed, .rejected = writeFailed, .dropped = waitDropped };

fn writeTransformed(reaction: *InternalPromise.Reaction) void {
    const stream = streamOf(reaction.object) orelse return;
    stream.write_promise.fulfill();
}

fn writeFailed(reaction: *InternalPromise.Reaction, reason: runtime.JSValue) void {
    const stream = streamOf(reaction.object) orelse return;
    stream.write_promise.reject(reason);
    // The reason it kept for this reaction is no longer wanted.
    stream.transform_promise.renew();
}

/// TransformStreamDefaultSinkAbortAlgorithm(stream, reason)
fn sinkAbort(ctx: ?*anyopaque, realm: Realm, _: *runtime.Instance, reason: Value) js.Error!Value {
    const stream_instance: *runtime.Instance = @ptrCast(@alignCast(ctx.?));
    return (try finishWith(realm, stream_instance, .abort, reason)).read();
}

/// TransformStreamDefaultSinkCloseAlgorithm(stream)
fn sinkClose(ctx: ?*anyopaque, realm: Realm, _: *runtime.Instance) js.Error!js.Promised {
    const stream_instance: *runtime.Instance = @ptrCast(@alignCast(ctx.?));
    return .{ .lazy = try finishWith(realm, stream_instance, .close, null) };
}

/// TransformStreamDefaultSourceCancelAlgorithm(stream, reason)
fn sourceCancel(ctx: ?*anyopaque, realm: Realm, _: *runtime.Instance, reason: Value) js.Error!Value {
    const stream_instance: *runtime.Instance = @ptrCast(@alignCast(ctx.?));
    return (try finishWith(realm, stream_instance, .cancel, reason)).read();
}

/// TransformStreamDefaultSourcePullAlgorithm(stream)
fn sourcePull(ctx: ?*anyopaque, _: Realm, _: *runtime.Instance) js.Error!js.Promised {
    const stream_instance: *runtime.Instance = @ptrCast(@alignCast(ctx.?));
    const stream = streamSlots(stream_instance);
    // Step 3: Perform ! TransformStreamSetBackpressure(stream, false).
    setBackpressure(stream, false);
    // Step 4: Return stream.[[backpressureChangePromise]].
    return .{ .internal = &stream.backpressure_change_promise };
}

const FinishKind = enum { abort, close, cancel };

/// The three algorithms that settle controller.[[finishPromise]]: the sink's
/// abort (§ 6.4.3) and close, and the source's cancel (§ 6.4.4).
fn finishWith(realm: Realm, stream_instance: *runtime.Instance, comptime kind: FinishKind, reason: ?Value) js.Error!*js.LazyPromise {
    const stream = streamSlots(stream_instance);
    const c = controllerOf(stream.controller.?).?;
    // Step 2: already finishing: the same promise.
    if (c.finish_promise) |*f| return f;
    // Step 4: Let controller.[[finishPromise]] be a new promise.
    c.finish_promise = .init(c.instance);
    // Step 5: Let the algorithm's promise be the result of cancel or flush.
    const p: js.Promised = blk: {
        const t = c.transformer orelse break :blk .resolved;
        break :blk switch (kind) {
            .abort, .cancel => try t.vtable.cancel(t.ctx, realm, stream.controller.?, reason.?),
            .close => try t.vtable.flush(t.ctx, realm, stream.controller.?),
        };
    };
    defer p.deinit();
    // Step 6: Perform ! TransformStreamDefaultControllerClearAlgorithms(controller).
    clearAlgorithms(c);
    // Step 7: react, holding the stream until the flush or cancel promise
    // settles. The reason the steps use is traced from the controller until
    // they run (js.slot.finish_reason): Blink's reaction traces it, as a
    // member of its callable; a strong hold of it was a root a flush or
    // cancel that never settles kept, with its realm (lane leak2). The
    // controller sets a finish going once ([[finishPromise]], step 2), so
    // the slot is this reaction's.
    if (reason) |r| try js.keepTracedChecked(c.instance, js.slot.finish_reason, r);
    const steps = FinishSteps(kind);
    realm.reactToPromised(p, stream_instance, null, steps.fulfilled, steps.rejected) catch forgetFinishReason(c);
    // Step 8: Return controller.[[finishPromise]].
    return &c.finish_promise.?;
}

/// The reason the abort or cancel steps use has done its work.
fn forgetFinishReason(c: *Controller) void {
    js.forgetTraced(c.instance, js.slot.finish_reason);
}

/// Step 7's reaction to the flush or cancel promise.
fn FinishSteps(comptime kind: FinishKind) type {
    return struct {
        /// 7.1: the algorithm's promise was fulfilled.
        fn fulfilled(stream_instance: *runtime.Instance, _: Value) void {
            const stream = streamOf(stream_instance) orelse return;
            const realm = Realm.of(stream_instance) catch return;
            const c = controllerOf(stream.controller.?).?;
            const finish_promise = if (c.finish_promise) |*finish| finish else return;
            // The abort's or cancel's reason: undefined when its slot could
            // not be read.
            const reason: Value = if (kind == .close) .{ .value = .undefined, .realm = realm.ctx } else js.readTraced(realm, c.instance, js.slot.finish_reason) orelse .{ .value = .undefined, .realm = realm.ctx };
            defer js.dispose(reason);
            if (kind != .close) forgetFinishReason(c);
            switch (kind) {
                .abort, .close => {
                    const readable = srd.streamOf(stream.readable.?).?;
                    // 7.1.1 An errored readable side rejects with its error.
                    if (readable.state == .errored) {
                        const stored_error = srd.storedError(readable);
                        defer js.dispose(stored_error);
                        return finish_promise.reject(stored_error);
                    }
                    // 7.1.2 Otherwise error (abort) or close (close) it, and resolve.
                    const readable_controller = readable.controller.?;
                    if (kind == .abort) srd.defaultControllerError(realm, readable_controller, reason) else srd.defaultControllerClose(realm, readable_controller);
                    finish_promise.resolve();
                },
                .cancel => {
                    const writable = sw.streamOf(stream.writable.?).?;
                    // 7.1.1 An errored writable side rejects with its error.
                    if (writable.state == .errored) {
                        const stored_error = sw.storedError(writable);
                        defer js.dispose(stored_error);
                        return finish_promise.reject(stored_error);
                    }
                    // 7.1.2 Otherwise error it if needed, unblock, and resolve.
                    sw.controllerErrorIfNeeded(realm, writable.controller.?, reason);
                    unblockWrite(stream);
                    finish_promise.resolve();
                },
            }
        }

        /// 7.2: the algorithm's promise was rejected with r.
        fn rejected(stream_instance: *runtime.Instance, r: Value) void {
            const stream = streamOf(stream_instance) orelse return;
            const realm = Realm.of(stream_instance) catch return;
            const c = controllerOf(stream.controller.?).?;
            const finish_promise = if (c.finish_promise) |*finish| finish else return;
            if (kind != .close) forgetFinishReason(c);
            switch (kind) {
                .abort, .close => srd.defaultControllerError(realm, srd.streamOf(stream.readable.?).?.controller.?, r),
                .cancel => {
                    sw.controllerErrorIfNeeded(realm, sw.streamOf(stream.writable.?).?.controller.?, r);
                    unblockWrite(stream);
                },
            }
            finish_promise.reject(r);
        }
    };
}

const sink_vtable = sw.Sink.VTable{
    .start = startAlgorithm,
    .write = sinkWrite,
    .close = sinkClose,
    .abort = sinkAbort,
    .deinit = noDeinit,
    .attach = attachSide,
};

const source_vtable = srd.Source.VTable{
    .start = startAlgorithm,
    .pull = sourcePull,
    .cancel = sourceCancel,
    .deinit = noDeinit,
    .attach = attachSide,
};

fn noDeinit(_: ?*anyopaque, _: std.mem.Allocator) void {}

/// A side's controller keeps the transform stream its algorithms run on
/// (`ctx`): `readable` alone keeps the transform it pulls through.
fn attachSide(ctx: ?*anyopaque, controller: *runtime.Instance) error{OutOfMemory}!void {
    const stream_instance: *runtime.Instance = @ptrCast(@alignCast(ctx.?));
    engine.traceChildChecked(controller, stream_instance, js.slot.source) catch return error.OutOfMemory;
}

/// newWithSides' edges: the stream keeps both sides, and each side's
/// controller the stream (lane traceerr1: any that fails fails the steps).
fn drawSideEdges(stream_instance: *runtime.Instance, readable: *runtime.Instance, writable: *runtime.Instance) engine.Error!void {
    try engine.traceChildChecked(stream_instance, writable, js.slot.writable);
    try engine.traceChildChecked(stream_instance, readable, js.slot.readable);
    if (srd.streamOf(readable)) |side| if (side.controller) |controller| try engine.traceChildChecked(controller, stream_instance, js.slot.source);
    if (sw.streamOf(writable)) |side| if (side.controller) |controller| try engine.traceChildChecked(controller, stream_instance, js.slot.source);
}

/// TransformStream's transfer-receiving steps 3-5 (§ 6.2.5): a new
/// TransformStream of `ctx` whose [[readable]] and [[writable]] are the sides
/// already received in this realm, with [[backpressure]],
/// [[backpressureChangePromise]] and [[controller]] undefined - no
/// transformer runs here; the transform happens where the original is. Each
/// side's controller keeps it, as an initialized stream's sides do
/// (`attachSide`), and that edge makes its wrapper: the wrapper cache owns it.
pub fn newWithSides(ctx: runtime.Context, readable: *runtime.Instance, writable: *runtime.Instance) !*runtime.Instance {
    const stream_instance = try newStream(ctx);
    const generation = runtime.SlabAllocator.generationOf(stream_instance);
    const stream = streamSlots(stream_instance);
    // Steps 3-4.
    stream.readable = readable;
    stream.writable = writable;
    // Step 5: backpressure, its promise and the controller stay undefined.
    drawSideEdges(stream_instance, readable, writable) catch |err| {
        stream_instance.releaseIfUnwrapped(generation);
        return err;
    };
    if (!engine.hasWrapper(stream_instance)) {
        stream_instance.releaseIfUnwrapped(generation);
        return error.OutOfMemory;
    }
    return stream_instance;
}

// ============================================================================
// § 9.3 "Set up a TransformStream" for other specifications
// ============================================================================

/// Set up a new TransformStream whose algorithms are `transformer`'s: HWM 1
/// and 0, size 1, startPromise resolved with undefined. The stream is
/// wrapped, so the wrapper cache owns it.
/// Ownership of `transformer` passes at this call, including on failure.
/// Failed setup destroys its native algorithms once. Objects already held by
/// the realm's wrapper cache remain its responsibility until realm teardown.
pub fn setUp(realm: Realm, ctx: runtime.Context, transformer: Transformer) !*runtime.Instance {
    var owns_transformer = true;
    errdefer if (owns_transformer) transformer.vtable.deinit(transformer.ctx, ctx.allocator);
    const stream_instance = try newStream(ctx);
    const stream_generation = runtime.SlabAllocator.generationOf(stream_instance);
    errdefer stream_instance.releaseIfUnwrapped(stream_generation);
    // Step 8: Let startPromise be a promise resolved with undefined.
    streamSlots(stream_instance).start_promise.fulfill();
    // Step 9: InitializeTransformStream(stream, startPromise, 1, size 1, 0, size 1).
    try initialize(realm, stream_instance, 1, .one, 0, .one);
    // Steps 10-11: a new controller with the given algorithms.
    const controller = try newController(ctx, stream_instance, transformer);
    owns_transformer = false;
    const controller_generation = runtime.SlabAllocator.generationOf(controller);
    errdefer {
        clearAlgorithms(controllerOf(controller).?);
        controller.releaseIfUnwrapped(controller_generation);
    }
    try setUpController(realm, stream_instance, controller);
    return stream_instance;
}

/// "Enqueue" `chunk` into a TransformStream (§ 9.3). Returns the abrupt
/// completion's value (owned), if any.
pub fn enqueue(realm: Realm, stream_instance: *runtime.Instance, chunk: Value) js.Error!?Value {
    return controllerEnqueueCompletion(realm, streamSlots(stream_instance).controller.?, chunk);
}

// ============================================================================
// GenericTransformStream mixin hook
// ============================================================================
// lint-impls: hook for CompressionStream, DecompressionStream, TextDecoderStream, TextEncoderStream

pub const GenericTransformGetter = *const fn (instance: *runtime.Instance) ?*runtime.Instance;

var generic_transform_getters: Hook(List(GenericTransformGetter, 8)) = .init(.empty);

/// Register a GenericTransformStream includer's backing-TransformStream getter
/// (called from its installHooks() at process start; idempotent).
pub fn installGenericTransform(getter: GenericTransformGetter) void {
    const list = generic_transform_getters.installing();
    if (!list.contains(getter)) list.append(getter);
}

/// Return the backing TransformStream of a GenericTransformStream includer,
/// or null if `instance` is not one of the registered includers or has no
/// backing transform.
pub fn genericTransformOf(instance: *runtime.Instance) ?*runtime.Instance {
    for (generic_transform_getters.read().slice()) |getter| {
        if (getter(instance)) |transform| return transform;
    }
    return null;
}
