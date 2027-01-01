//! Writable streams: the internal slots and abstract operations of
//! WHATWG Streams § 5 (WritableStream, WritableStreamDefaultWriter,
//! WritableStreamDefaultController).
//!
//! The spec's abstract operations reach across all three classes' slots, so
//! they live here, once, and the three impl files are thin IDL shells over
//! them - no impl calls another impl. Step numbers are the spec's.
//!
//! Values and promises go through `streams_js.zig`; see its header for the
//! one-handle-kind rule and why the objects reactions point at stay valid.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const js = @import("streams_js.zig");
/// The queues' first-in, first-out list (lane str652, GitHub #652).
const streams_queue = @import("streams_queue.zig");
const engine = @import("engine");
const invariant = @import("invariant");

const Value = js.Value;
const Realm = js.Realm;
const Deferred = js.Deferred;

// ============================================================================
// Internal slots
// ============================================================================

pub const StreamState = enum { writable, closed, erroring, errored };

/// § 5.2.2 "pending abort request". Its promise is handed out
/// (WritableStreamAbort step 12) and read again only while it is the
/// pending request (step 5), always pending then: its capability holds it
/// (Deferred.pendingPromise). Its [[reason]] is traced from the stream
/// (`Stream.pending_abort_reason`) - Blink's
/// PendingAbortRequest::Trace visits resolver_ and reason_
/// (writable_stream.cc). Each was a strong hold: an abort waiting for a
/// write that never settles kept a reason that reaches its stream, and the
/// stream - its document destroyed - kept its realm (lane leak2).
///
/// Once the stream is errored nothing asks for the pending request any more
/// (WritableStreamFinishErroring step 10 sets it to undefined); its promise
/// stays in the slot, traced, until the abort algorithm's promise settles it.
pub const PendingAbortRequest = struct {
    promise: Deferred,
    was_already_erroring: bool,
};

/// § 5.2.2 WritableStream internal slots.
pub const Stream = struct {
    /// Kept in the object's own State (runtime.OwnState).
    pub const embedded_in_state = true;
    pub const traced_fields = js.fieldsOf(&.{ js.slot.controller, js.slot.writer, js.slot.source });

    allocator: std.mem.Allocator,
    /// The WritableStream these are the slots of.
    instance: *runtime.Instance,
    /// The TransformStream this is the [[writable]] of, for one that was made with it: this is a part of that.
    side_of: ?*runtime.Instance = null,
    state: StreamState = .writable,
    /// [[storedError]] (`storedError`), as a ReadableStream's.
    stored_error: js.Kept = .{},
    writer: ?*runtime.Instance = null,
    /// The writer that a pipe took for itself (`acquireWriterFor`), a part of the stream: [[writer]], or released.
    own_writer: ?*runtime.Instance = null,
    parts: js.PartBytes = .{},
    /// A part of the stream (js.give) until script is given it.
    controller: ?*runtime.Instance = null,
    controller_given: bool = false,
    /// The write and close requests' promises are handed out (Writable-
    /// StreamAddWriteRequest, WritableStreamClose) and only settled here:
    /// while one is pending its capability holds it, and nothing else does
    /// (Deferred.takePromise; lane leak2).
    in_flight_write_request: ?Request = null,
    close_request: ?Request = null,
    in_flight_close_request: ?Request = null,
    pending_abort_request: ?PendingAbortRequest = null,
    /// [[pendingAbortRequest]]'s [[reason]], while the request waits and that is not undefined.
    pending_abort_reason: js.Kept = .{},
    write_requests: streams_queue.FifoWithRoom(Request) = .empty,
    backpressure: bool = false,
    /// HTML [[Detached]] (a transferable object's): set once the stream is
    /// transferred (StructuredSerializeWithTransfer step 5.6); its transfer
    /// pipe may end and release its lock, but it never transfers again.
    detached: bool = false,
    pub fn deinit(self: *Stream) void {
        self.stored_error.clear(self.allocator);
        self.pending_abort_reason.clear(self.allocator);
        if (self.in_flight_write_request) |request| request.drop();
        if (self.close_request) |request| request.drop();
        if (self.in_flight_close_request) |request| request.drop();
        if (self.pending_abort_request) |r| r.promise.deinit();
        for (self.write_requests.items()) |request| request.drop();
        self.write_requests.deinit(self.allocator);
        if (self.ownController()) |controller| js.endPart(controller);
        if (self.own_writer) |writer| js.endPart(writer);
    }

    /// [[controller]], while it is a part of the stream.
    fn ownController(self: *const Stream) ?*runtime.Instance {
        return if (self.controller_given) null else self.controller;
    }

    /// As a ReadableStream's.
    fn partsChanged(self: *Stream) void {
        self.parts = .{};
        if (self.ownController()) |controller| self.parts.add(controller);
        if (self.own_writer) |writer| self.parts.add(writer);
        engine.instanceStorageChanged(self.instance);
    }

    /// runtime.VTable.ends_plainly: no request of it waits. (An edge is its wrapper's, and goes with that.)
    pub fn endsPlainly(state: anytype) bool {
        comptime runtime.endKnowsFields(Stream, &.{ "allocator", "instance", "side_of", "state", "stored_error", "writer", "own_writer", "parts", "controller", "controller_given", "in_flight_write_request", "close_request", "in_flight_close_request", "pending_abort_request", "pending_abort_reason", "write_requests", "backpressure", "detached" });
        const self: *const Stream = &state._embedded;
        return self.isPlain();
    }

    pub fn isPlain(self: *const Stream) bool {
        if (self.ownController()) |controller| if (!controllerSlots(controller).isPlain()) return false;
        if (self.own_writer) |writer| if (!writerOf(writer).?.isPlain()) return false;
        return !self.stored_error.isSet() and !self.pending_abort_reason.isSet() and self.in_flight_write_request == null and self.close_request == null and self.in_flight_close_request == null and self.pending_abort_request == null and self.write_requests.len() == 0;
    }

    /// The room of its queue, and its parts.
    pub fn letGo(state: anytype) void {
        const self: *Stream = &state._embedded;
        self.letPartsGo();
    }

    /// VTable.root_of.
    pub fn rootOf(instance: *runtime.Instance) *runtime.Instance {
        const self = streamOf(instance) orelse return instance;
        return runtime.lifetime.rootOf(self.side_of orelse return instance);
    }

    pub fn letPartsGo(self: *Stream) void {
        // None is left to `deinit`.
        defer self.own_writer = null;
        defer self.controller = null;
        self.write_requests.deinit(self.allocator);
        if (self.own_writer) |writer| js.letPartGo(writer);
        const controller = self.ownController() orelse return;
        controllerSlots(controller).queue.deinit(self.allocator);
        js.letPartGo(controller);
    }

    /// VTable.trace_held_nodes (runtime.lifetime.heldNodesOf): the pending
    /// promises of the stream's requests - [[writeRequests]],
    /// [[inFlightWriteRequest]], [[closeRequest]], [[inFlightCloseRequest]],
    /// [[pendingAbortRequest]]'s with its reason -, [[storedError]], and what
    /// its parts keep, traced from the stream, never roots
    /// (Blink: WritableStream::Trace visits each, PendingAbortRequest::Trace
    /// its resolver_; lane leak2). A request settles in its slot and leaves
    /// it after, so no settle finds its promise collected.
    pub fn traceHeldNodes(instance: *runtime.Instance, tracer: *engine.Tracer) void {
        const self = streamOf(instance) orelse return;
        for (self.write_requests.items()) |*request| request.trace(tracer);
        if (self.in_flight_write_request) |*request| request.trace(tracer);
        if (self.close_request) |*request| request.trace(tracer);
        if (self.in_flight_close_request) |*request| request.trace(tracer);
        if (self.pending_abort_request) |*request| request.promise.traceCapability(tracer);
        self.pending_abort_reason.trace(tracer);
        self.stored_error.trace(tracer);
        if (self.ownController()) |controller| Controller.traceHeldNodes(controller, tracer);
        if (self.own_writer) |writer| Writer.traceHeldNodes(writer, tracer);
    }
};

/// stream.[[storedError]], OWNED (dispose it): undefined when none is kept -
/// never set, cleared, or its stream's realm gone.
pub fn storedError(stream: *const Stream) Value {
    return stream.stored_error.getOrUndefined(.{ .ctx = stream.instance.ctx });
}

/// A write's or a close's promise, as the stream keeps it until it settles.
pub const Request = union(enum) {
    /// Handed out: script's, or an algorithm's that shows it to script.
    promise: Deferred,
    /// A pipe's, which nobody but the pipe ever sees: none is made. The pipe's steps that wait for it, if any do. (Blink makes one for each write,
    /// core/streams/pipe_to_engine.cc last_write_; Gecko, dom/streams/ReadableStreamPipeTo.cpp mLastWritePromise; WebKit,
    /// Modules/streams/StreamPipeToUtilities.cpp m_pendingWritePromise, which it marks as handled.)
    pipe: ?*Reaction,

    const Reaction = runtime.InternalPromise.Reaction;

    fn resolve(self: Request, realm: Realm) void {
        switch (self) {
            .promise => |d| d.resolveUndefined(realm),
            .pipe => {},
        }
    }

    fn reject(self: Request, realm: Realm, reason: Value) void {
        switch (self) {
            .promise => |d| d.reject(realm, reason),
            .pipe => {},
        }
    }

    /// It has settled, with `reason` where it was rejected, and has left its slot.
    fn end(self: Request, reason: ?Value) void {
        switch (self) {
            .promise => |d| d.deinit(),
            .pipe => |waiting| if (waiting) |reaction| reaction.settled(if (reason) |r| r.value else null),
        }
    }

    /// The stream goes, and nothing settles it.
    fn drop(self: Request) void {
        switch (self) {
            .promise => |d| d.deinit(),
            .pipe => |waiting| if (waiting) |reaction| reaction.steps.dropped(reaction),
        }
    }

    fn trace(self: *const Request, tracer: *engine.Tracer) void {
        switch (self.*) {
            .promise => |*d| d.traceCapability(tracer),
            .pipe => {},
        }
    }
};

/// § 5.3.2 WritableStreamDefaultWriter internal slots.
pub const Writer = struct {
    /// Kept in the object's own State (runtime.OwnState).
    pub const embedded_in_state = true;
    pub const traced_fields = js.fieldsOf(&.{js.slot.stream});

    allocator: std.mem.Allocator,
    /// The writer these are the slots of.
    instance: *runtime.Instance,
    stream: ?*runtime.Instance = null,
    /// The stream this is a part of, [[stream]] or no more, for a writer that a
    /// pipe took for itself; null for script's.
    part_of: ?*runtime.Instance = null,
    closed_promise: js.LazyPromise,
    ready_promise: js.LazyPromise,
    released: js.LazyPromise.Released = .{ .of = .writer },
    /// The pipe this is the writer of.
    pipe: ?*const js.AlgorithmTrace = null,

    pub fn deinit(self: *Writer) void {
        self.closed_promise.deinit();
        self.ready_promise.deinit();
        self.released.release();
    }

    /// runtime.VTable.ends_plainly: nobody waits for it, and script never had a promise of it.
    pub fn endsPlainly(state: anytype) bool {
        comptime runtime.endKnowsFields(Writer, &.{ "allocator", "instance", "stream", "part_of", "closed_promise", "ready_promise", "released", "pipe" });
        const self: *const Writer = &state._embedded;
        return self.isPlain();
    }

    fn isPlain(self: *const Writer) bool {
        return self.pipe == null and self.released.made == null and self.closed_promise.holdsNothing() and self.ready_promise.holdsNothing();
    }

    /// VTable.root_of.
    pub fn rootOf(instance: *runtime.Instance) *runtime.Instance {
        const self = writerOf(instance) orelse return instance;
        return runtime.lifetime.rootOf(self.part_of orelse return instance);
    }

    /// VTable.trace_held_nodes (runtime.lifetime.heldNodesOf): what
    /// [[closedPromise]] and [[readyPromise]] keep, traced from the writer (Blink: WritableStreamDefaultWriter::Trace visits
    /// closed_resolver_ and ready_resolver_; lane leak2).
    pub fn traceHeldNodes(instance: *runtime.Instance, tracer: *engine.Tracer) void {
        const self = writerOf(instance) orelse return;
        self.closed_promise.trace(tracer);
        self.ready_promise.trace(tracer);
        self.released.trace(tracer);
        if (self.pipe) |pipe| pipe.trace(pipe, tracer);
    }
};

/// The underlying sink's algorithms (§ 5.4.2 [[writeAlgorithm]] etc.): either
/// author callbacks (`UnderlyingSink`) or engine-provided ones.
pub const Sink = struct {
    ctx: ?*anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        /// startAlgorithm. Its completion is returned as-is: a throw is the
        /// setup's abrupt completion. Both arms owned.
        start: *const fn (ctx: ?*anyopaque, realm: Realm, controller: *runtime.Instance) js.Error!js.Started,
        /// writeAlgorithm and closeAlgorithm: the promise each returns
        /// (`Realm.reactToPromised`).
        write: *const fn (ctx: ?*anyopaque, realm: Realm, controller: *runtime.Instance, chunk: Value) js.Error!js.Promised,
        close: *const fn (ctx: ?*anyopaque, realm: Realm, controller: *runtime.Instance) js.Error!js.Promised,
        /// abortAlgorithm: an owned promise.
        abort: *const fn (ctx: ?*anyopaque, realm: Realm, controller: *runtime.Instance, reason: Value) js.Error!Value,
        /// Release what `ctx` owns. Runs once, at ClearAlgorithms or teardown.
        deinit: *const fn (ctx: ?*anyopaque, allocator: std.mem.Allocator) void,
        /// The controller takes the algorithms over: it traces what they close
        /// over (the dictionary's values; a TransformStream). Null for
        /// algorithms that close over nothing script can reach.
        /// Fails when the controller could not keep what the sink's
        /// algorithms run on (lane traceerr1): the setup fails.
        attach: ?*const fn (ctx: ?*anyopaque, controller: *runtime.Instance) error{OutOfMemory}!void = null,
        /// The controller's traceHeldNodes, while it has the algorithms: what
        /// they run with (js.AlgorithmValues). In the collection's atomic
        /// pause. Null for algorithms that keep nothing so.
        trace: ?*const fn (ctx: ?*anyopaque, tracer: *engine.Tracer) void = null,
    };

    /// The sink as its controller has it, script's own moved into `script`, a
    /// part of the controller.
    fn keptIn(self: Sink, script: *UnderlyingSink) Sink {
        if (self.vtable != &UnderlyingSink.vtable) return self;
        const given: *UnderlyingSink = @ptrCast(@alignCast(self.ctx.?));
        script.* = given.*;
        given.* = .{};
        return script.algorithms();
    }
};

/// [[strategySizeAlgorithm]]: strategy["size"], or - when there is none, or
/// ClearAlgorithms has set it to undefined - what returns 1.
pub const SizeAlgorithm = struct {
    /// Lent by the constructor's call - the binding's dictionary - until the
    /// controller takes it over (`keepTraced`); then a size function whose
    /// closure reaches the stream goes with it, where a strong handle kept both
    /// for the realm's life.
    size: js.Given = .absent,

    /// ExtractSizeAlgorithm without strategy["size"].
    pub const one: SizeAlgorithm = .{};

    /// The controller takes `self` over, when it is set up.
    pub fn keepTraced(self: *SizeAlgorithm, controller: *runtime.Instance) error{OutOfMemory}!void {
        try self.size.keepTraced(controller);
    }

    /// From the controller's traceHeldNodes, in the collection's atomic pause.
    pub fn trace(self: SizeAlgorithm, tracer: *engine.Tracer) void {
        self.size.trace(tracer);
    }

    /// The function to call for a chunk, BORROWED (the engine reads it before
    /// any script runs: the function may end its own algorithms); null for an
    /// algorithm that returns 1.
    pub fn function(self: SizeAlgorithm, realm: Realm) ?Value {
        return self.size.get(realm);
    }

    /// ClearAlgorithms' "set [[strategySizeAlgorithm]] to undefined".
    pub fn clear(self: *SizeAlgorithm) void {
        self.size.drop();
    }
};

/// § 8.1 value-with-size of a writable controller's [[queue]]: a chunk,
/// traced from the controller (js.TracedValue; `Controller.traceHeldNodes`) -
/// never held strongly - or the close sentinel.
pub const QueueEntry = union(enum) {
    chunk: struct { value: js.TracedValue, size: f64 },
    close_sentinel,
};

/// § 5.4.2 WritableStreamDefaultController internal slots.
pub const Controller = struct {
    /// Kept in the object's own State (runtime.OwnState).
    pub const embedded_in_state = true;
    pub const traced_fields = js.fieldsOf(&.{ js.slot.stream, js.slot.abort_controller });

    allocator: std.mem.Allocator,
    /// The controller these are the slots of.
    instance: *runtime.Instance,
    /// Whose part this is; once script has this, an edge (js.slot.stream) keeps
    /// it.
    stream: *runtime.Instance,
    /// Null once ClearAlgorithms has run.
    sink: ?Sink,
    /// What `sink` runs with when it is script's own.
    script: UnderlyingSink = .{},
    size_algorithm: SizeAlgorithm = .one,
    strategy_hwm: f64,
    queue: streams_queue.FifoWithRoom(QueueEntry) = .empty,
    queue_total_size: f64 = 0,
    started: bool = false,
    /// [[abortController]], kept by a traced edge (js.slot.abort_controller);
    /// the AbortController keeps its signal (its own edge once the signal is
    /// handed out). Two strong handles held them before - for the realm's
    /// life, with the controller. Null until something asks for it
    /// (`abortController`).
    abort_controller: ?*runtime.Instance = null,

    pub fn deinit(self: *Controller) void {
        clearAlgorithms(self);
        resetQueue(self);
        self.queue.deinit(self.allocator);
    }

    /// runtime.VTable.ends_plainly: its algorithms are cleared, as those of a stream that has closed or failed are, and all chunks written.
    pub fn endsPlainly(state: anytype) bool {
        comptime runtime.endKnowsFields(Controller, &.{ "allocator", "instance", "stream", "sink", "script", "size_algorithm", "strategy_hwm", "queue", "queue_total_size", "started", "abort_controller" });
        const self: *const Controller = &state._embedded;
        return self.isPlain();
    }

    fn isPlain(self: *const Controller) bool {
        return self.sink == null and self.size_algorithm.size == .absent and self.queue.len() == 0;
    }

    pub fn letGo(state: anytype) void {
        const self: *Controller = &state._embedded;
        self.queue.deinit(self.allocator);
    }

    /// VTable.root_of.
    pub fn rootOf(instance: *runtime.Instance) *runtime.Instance {
        const self = controllerOf(instance) orelse return instance;
        return runtime.lifetime.rootOf(self.stream);
    }

    /// VTable.trace_held_nodes (runtime.lifetime.heldNodesOf), and for its stream
    /// while it is a part of that: the chunks in [[queue]] (Blink:
    /// WritableStreamDefaultController::Trace visits queue_,
    /// QueueWithSizes::ValueSizePair::Trace its value_ - chromium
    /// third_party/blink/renderer/core/streams/queue_with_sizes.cc). A
    /// strong handle per chunk kept a chunk that reaches its stream, the
    /// stream with it, and - its document destroyed with a write in flight -
    /// its realm (lane leak2).
    pub fn traceHeldNodes(instance: *runtime.Instance, tracer: *engine.Tracer) void {
        const self = controllerOf(instance) orelse return;
        for (self.queue.items()) |entry| switch (entry) {
            .chunk => |c| c.value.trace(tracer),
            .close_sentinel => {},
        };
        if (self.sink) |sink| if (sink.vtable.trace) |trace| trace(sink.ctx, tracer);
        self.size_algorithm.trace(tracer);
    }
};

// ============================================================================
// Slot access (brand-checked)
// ============================================================================

/// Each object's internal slots, kept in its own State (`streams_readable.
/// stream_slots`).
pub const stream_slots = runtime.OwnState(interfaces.WritableStream.State, Stream);
pub const writer_slots = runtime.OwnState(interfaces.WritableStreamDefaultWriter.State, Writer);
pub const controller_slots = runtime.OwnState(interfaces.WritableStreamDefaultController.State, Controller);

pub fn streamOf(instance: *runtime.Instance) ?*Stream {
    return stream_slots.get(instance);
}

pub fn writerOf(instance: *runtime.Instance) ?*Writer {
    return writer_slots.get(instance);
}

pub fn controllerOf(instance: *runtime.Instance) ?*Controller {
    return controller_slots.get(instance);
}

fn streamSlots(instance: *runtime.Instance) *Stream {
    return streamOf(instance).?;
}

fn controllerSlots(instance: *runtime.Instance) *Controller {
    return controllerOf(instance).?;
}

/// Hand `value` (owned, kept nowhere else) to script as the call's result:
/// the binding releases it once it has set it.
pub fn give(value: Value) runtime.JSValue {
    return js.toReturnOwned(value);
}

// ============================================================================
// Underlying sink from an author object (§ 5.4.4 SetUpWritableStreamDefault-
// ControllerFromUnderlyingSink steps 2-9)
// ============================================================================

/// The algorithms of the UnderlyingSink dictionary (§ 5.2.3), and the object
/// itself as the callbacks' "callback this value".
///
/// Made by the constructor (`convertUnderlyingSink`) and moved into the
/// controller's own State when that is made (`Sink.keptIn`). The controller
/// traces them from the end of its start step on (`attach`), until
/// ClearAlgorithms, as the readable side's UnderlyingSource, for the same
/// reason: a sink whose closure keeps its controller kept the whole stream for
/// the realm's life through a strong handle. `start` runs once, before.
pub const UnderlyingSink = struct {
    values: js.AlgorithmValues(Member) = .{},

    pub const Member = enum { this, start, write, close, abort };

    /// Its algorithms, for the controller that is made with them.
    pub fn algorithms(self: *UnderlyingSink) Sink {
        return .{ .ctx = self, .vtable = &vtable };
    }

    fn attachErased(ctx: ?*anyopaque, controller: *runtime.Instance) error{OutOfMemory}!void {
        const self: *UnderlyingSink = @ptrCast(@alignCast(ctx.?));
        // start has run: nothing keeps it.
        self.values.drop(.start);
        // `this` only for the calls that use it.
        if (!self.values.has(.write) and !self.values.has(.close) and !self.values.has(.abort)) self.values.drop(.this);
        try self.values.keepTraced(controller);
    }

    fn traceErased(ctx: ?*anyopaque, tracer: *engine.Tracer) void {
        const self: *UnderlyingSink = @ptrCast(@alignCast(ctx.?));
        self.values.trace(tracer);
    }

    fn deinitErased(ctx: ?*anyopaque, _: std.mem.Allocator) void {
        const self: *UnderlyingSink = @ptrCast(@alignCast(ctx.?));
        self.values.release();
    }

    /// Runs before `attach`: the dictionary's own values, borrowed.
    fn startErased(ctx: ?*anyopaque, realm: Realm, controller: *runtime.Instance) js.Error!js.Started {
        const self: *UnderlyingSink = @ptrCast(@alignCast(ctx.?));
        // Step 2: an algorithm that returns undefined.
        const start_fn = self.values.get(realm, .start) orelse return .{ .normal = try realm.undefinedValue() };
        // Step 6: invoke start with « controller », exception behavior
        // "rethrow", callback this value underlyingSink.
        return .of(try realm.invokeAny(callbacks.call.UnderlyingSinkStartCallback, start_fn, self.values.get(realm, .this), .{ .controller = try giveController(controller) }));
    }

    fn writeErased(ctx: ?*anyopaque, realm: Realm, controller: *runtime.Instance, chunk: Value) js.Error!js.Promised {
        const self: *UnderlyingSink = @ptrCast(@alignCast(ctx.?));
        // Step 3: an algorithm that returns a promise resolved with undefined.
        const write_fn = self.values.get(realm, .write) orelse return .resolved;
        // Step 7: invoke write with « chunk, controller ».
        return realm.invokeAlgorithm(callbacks.call.UnderlyingSinkWriteCallback, write_fn, self.values.get(realm, .this), .{ .chunk = chunk.value, .controller = try giveController(controller) });
    }

    fn closeErased(ctx: ?*anyopaque, realm: Realm, controller: *runtime.Instance) js.Error!js.Promised {
        _ = controller;
        const self: *UnderlyingSink = @ptrCast(@alignCast(ctx.?));
        // Steps 4 and 8: invoke close with « ».
        const close_fn = self.values.get(realm, .close) orelse return .resolved;
        return realm.invokeAlgorithm(callbacks.call.UnderlyingSinkCloseCallback, close_fn, self.values.get(realm, .this), .{});
    }

    fn abortErased(ctx: ?*anyopaque, realm: Realm, controller: *runtime.Instance, reason: Value) js.Error!Value {
        _ = controller;
        const self: *UnderlyingSink = @ptrCast(@alignCast(ctx.?));
        // Steps 5 and 9: invoke abort with « reason ».
        const abort_fn = self.values.get(realm, .abort) orelse return realm.promiseResolvedWithUndefined();
        const cb = realm.callbackOf(abort_fn);
        const promise = callbacks.call.UnderlyingSinkAbortCallback.invoke(realm.ctx, &cb, Realm.thisOf(self.values.get(realm, .this)), .{ .reason = .passed(reason.value) }) catch |err|
            return js.fromEngineError(err);
        return realm.adoptOwned(promise);
    }

    const vtable = Sink.VTable{
        .start = startErased,
        .write = writeErased,
        .close = closeErased,
        .abort = abortErased,
        .deinit = deinitErased,
        .attach = attachErased,
        .trace = traceErased,
    };
};

/// § 5.2.4 constructor steps 2-3: `underlyingSink` converted to an IDL value
/// of type UnderlyingSink. `object`, which is the algorithms' callback this
/// value, is BORROWED until the controller has taken them over; null (step 1)
/// converts as an object with no member. The caller releases the result's
/// values if it makes no controller with them.
pub fn convertUnderlyingSink(realm: Realm, allocator: std.mem.Allocator, object: ?Value) js.Error!UnderlyingSink {
    const given = object orelse return .{};
    // Step 2.
    var converted = engine.convertFromJS(dictionaries.UnderlyingSink, realm.ctx, given.value, allocator) catch |err| return js.fromEngineError(err);
    defer converted.release(allocator);
    const dict = &converted.value;
    // Step 3: "If underlyingSinkDict["type"] exists, throw a RangeError" -
    // once every member has been read and converted (GitHub #777).
    if (dict.type != null) return throwRangeError(realm, "WritableStream type must be undefined");
    return .{ .values = .{ .given = .init(.{
        .this = .lend(given.value),
        .start = .take(&dict.start),
        .write = .take(&dict.write),
        .close = .take(&dict.close),
        .abort = .take(&dict.abort),
    }) } };
}

pub fn throwRangeError(realm: Realm, message: []const u8) js.Error {
    const err = realm.rangeError(message) catch |e| return e;
    defer js.dispose(err);
    return realm.throwValue(err);
}

// ============================================================================
// Queuing strategy (§ 7.4 / § 8.1)
// ============================================================================

/// ExtractHighWaterMark(strategy, defaultHWM)
pub fn extractHighWaterMark(strategy: dictionaries.QueuingStrategy, default_hwm: f64) error{RangeError}!f64 {
    // Step 1: If strategy["highWaterMark"] does not exist, return defaultHWM.
    const hwm = strategy.highWaterMark orelse return default_hwm;
    // Step 3: If highWaterMark is NaN or highWaterMark < 0, throw a RangeError.
    if (std.math.isNan(hwm) or hwm < 0) return error.RangeError;
    return hwm;
}

/// ExtractSizeAlgorithm(strategy). `size` is the dictionary's callback member,
/// which the binding keeps for as long as the constructor's call lasts: lent to
/// the algorithm until its controller takes it over. Its callback context is
/// the controller's realm (`Realm.callbackOf`).
pub fn extractSizeAlgorithm(strategy: dictionaries.QueuingStrategy) SizeAlgorithm {
    const size = strategy.size orelse return .one;
    return .{ .size = .lend(size.function) };
}

/// IsNonNegativeNumber(v), for a size already known to be a Number.
fn isNonNegativeNumber(v: f64) bool {
    return !std.math.isNan(v) and v >= 0;
}

fn resetQueue(controller: *Controller) void {
    for (controller.queue.items()) |entry| switch (entry) {
        .chunk => |c| c.value.release(),
        .close_sentinel => {},
    };
    controller.queue.clearRetainingCapacity();
    controller.queue_total_size = 0;
}

/// DequeueValue(container)
fn dequeueValue(controller: *Controller) QueueEntry {
    // Steps 1-3: remove the first value-with-size.
    const entry = controller.queue.popFront();
    // Step 4: subtract its size.
    const size = switch (entry) {
        .chunk => |c| c.size,
        .close_sentinel => 0,
    };
    controller.queue_total_size -= size;
    // Step 5: rounding errors can leave the total a hair below zero.
    if (controller.queue_total_size < 0) controller.queue_total_size = 0;
    return entry;
}

// ============================================================================
// § 5.5.1 Working with writable streams
// ============================================================================

/// InitializeWritableStream(stream): a new instance with fresh slots.
pub fn newStream(ctx: runtime.Context) !*runtime.Instance {
    return newStreamOf(interfaces.WritableStream, ctx);
}

/// `newStream` of `Interface`, WritableStream or one that inherits it.
fn newStreamOf(comptime Interface: type, ctx: runtime.Context) !*runtime.Instance {
    const instance = try Interface.init(ctx.allocator, ctx);
    errdefer runtime.Instance.deinit(instance);
    const slots = try stream_slots.create(instance);
    // Steps 1-4: writable, every slot undefined, no write requests, no
    // backpressure.
    slots.* = .{ .allocator = ctx.allocator, .instance = instance };
    return instance;
}

/// IsWritableStreamLocked(stream)
pub fn isLocked(stream: *Stream) bool {
    return stream.writer != null;
}

/// AcquireWritableStreamDefaultWriter(stream)
pub fn acquireWriter(stream_instance: *runtime.Instance) !*runtime.Instance {
    // Step 1: Let writer be a new WritableStreamDefaultWriter.
    const writer = try newWriter(stream_instance.ctx);
    errdefer runtime.Instance.deinit(writer);
    // Step 2: Perform ? SetUpWritableStreamDefaultWriter(writer, stream).
    try setUpWriter(writer, stream_instance);
    return writer;
}

/// `acquireWriter` for a pipe, which keeps the writer to itself: a part of the stream (js.give), which script never has. One before it, which has
/// been released - the stream was not locked -, goes here.
pub fn acquireWriterFor(stream_instance: *runtime.Instance) !*runtime.Instance {
    const stream = streamSlots(stream_instance);
    if (isLocked(stream)) return error.TypeError;
    const writer = try newWriter(stream_instance.ctx);
    if (stream.own_writer) |spent| js.endPart(spent);
    writerOf(writer).?.part_of = stream_instance;
    stream.own_writer = writer;
    stream.partsChanged();
    linkWriter(writer, stream_instance);
    return writer;
}

pub fn newWriter(ctx: runtime.Context) !*runtime.Instance {
    const instance = try interfaces.WritableStreamDefaultWriter.init(ctx.allocator, ctx);
    errdefer runtime.Instance.deinit(instance);
    const slots = try writer_slots.create(instance);
    slots.* = .{ .allocator = ctx.allocator, .instance = instance, .closed_promise = .init(instance), .ready_promise = .init(instance) };
    return instance;
}

/// SetUpWritableStreamDefaultWriter(writer, stream)
pub fn setUpWriter(writer_instance: *runtime.Instance, stream_instance: *runtime.Instance) !void {
    // Step 1: If ! IsWritableStreamLocked(stream) is true, throw a TypeError.
    if (isLocked(streamSlots(stream_instance))) return error.TypeError;
    // Each keeps the other.
    try js.traceBoth(stream_instance, js.slot.writer, writer_instance, js.slot.stream);
    linkWriter(writer_instance, stream_instance);
}

/// SetUpWritableStreamDefaultWriter's steps 2-8.
fn linkWriter(writer_instance: *runtime.Instance, stream_instance: *runtime.Instance) void {
    const writer = writerOf(writer_instance).?;
    const stream = streamSlots(stream_instance);
    // Steps 2-3: Set writer.[[stream]] to stream and stream.[[writer]] to writer.
    writer.stream = stream_instance;
    stream.writer = writer_instance;
    // Step 4: Let state be stream.[[state]].
    // The writer has both promises, pending ("a new promise").
    const ready = &writer.ready_promise;
    const closed = &writer.closed_promise;
    switch (stream.state) {
        // Step 5
        .writable => {
            // 5.1-5.2: a pending ready promise under backpressure, else resolved.
            if (closeQueuedOrInFlight(stream) or !stream.backpressure) ready.resolve();
            // 5.3: a pending closed promise.
        },
        // Step 6
        .erroring => {
            // 6.1-6.2, marked handled.
            const stored_error = storedError(stream);
            defer js.dispose(stored_error);
            ready.reject(stored_error);
            // 6.3: a pending closed promise.
        },
        // Step 7
        .closed => {
            ready.resolve();
            closed.resolve();
        },
        // Step 8
        .errored => {
            // 8.2-8.6, each marked handled.
            const stored_error = storedError(stream);
            defer js.dispose(stored_error);
            ready.reject(stored_error);
            closed.reject(stored_error);
        },
    }
}

/// WritableStreamAbort(stream, reason). Returns an owned promise.
pub fn abort(realm: Realm, stream_instance: *runtime.Instance, reason_in: Value) js.Error!Value {
    const stream = streamSlots(stream_instance);
    // Step 1: If state is "closed" or "errored", return a promise resolved
    // with undefined.
    if (stream.state == .closed or stream.state == .errored) return realm.promiseResolvedWithUndefined();
    // Step 2: Signal abort on stream.[[controller]].[[abortController]] with
    // reason.
    signalAbort(realm, controllerSlots(stream.controller.?), reason_in);
    // Step 3-4: re-check - signalling abort ran author code.
    const state = stream.state;
    if (state == .closed or state == .errored) return realm.promiseResolvedWithUndefined();
    // Step 5: If a pending abort request exists, return its promise - still
    // pending: it leaves the stream before it settles.
    if (stream.pending_abort_request) |request| return request.promise.pendingPromise() orelse error.OutOfMemory;
    // Step 6: Assert: state is "writable" or "erroring".
    // Steps 7-8: an abort of a stream already erroring does not replace its
    // error: the reason becomes undefined.
    const was_already_erroring = state == .erroring;
    // Step 9: Let promise be a new promise - handed out at step 12.
    var promise = try Deferred.init(realm);
    errdefer promise.deinit();
    // Step 10: Set stream.[[pendingAbortRequest]] (an undefined reason is no
    // value to keep).
    if (!was_already_erroring) try stream.pending_abort_reason.set(stream.allocator, reason_in);
    const result = promise.takePromise();
    promise.keepCapabilityTraced(stream_instance);
    stream.pending_abort_request = .{ .promise = promise, .was_already_erroring = was_already_erroring };
    // Step 11: If wasAlreadyErroring is false, perform ! WritableStreamStartErroring(stream, reason).
    if (!was_already_erroring) startErroring(realm, stream_instance, reason_in);
    // Step 12: Return promise.
    return result;
}

/// WritableStreamClose(stream). Returns an owned promise.
pub fn close(realm: Realm, stream_instance: *runtime.Instance) js.Error!Value {
    const stream = streamSlots(stream_instance);
    // Steps 1-2: closed or errored streams reject with a TypeError.
    if (stream.state == .closed or stream.state == .errored)
        return realm.promiseRejectedWithTypeError("The stream is closed or errored");
    // Steps 3-4: Assert: writable or erroring, and no close queued or in flight.
    // Step 5: Let promise be a new promise - handed out at step 10.
    var promise = try Deferred.init(realm);
    const result = promise.takePromise();
    // Step 6: Set stream.[[closeRequest]] to promise - its pending
    // capability traced from the stream (lane leak2).
    promise.keepCapabilityTraced(stream_instance);
    closeWith(realm, stream, .{ .promise = promise });
    // Step 10: Return promise.
    return result;
}

/// WritableStreamClose's steps 6 to 9, for a stream that is writable or
/// erroring, and is not closing.
fn closeWith(realm: Realm, stream: *Stream, request: Request) void {
    stream.close_request = request;
    // Steps 7-8: a close releases backpressure on the writer.
    if (stream.writer) |writer_instance| {
        if (stream.backpressure and stream.state == .writable) {
            writerOf(writer_instance).?.ready_promise.resolve();
        }
    }
    // Step 9: Perform ! WritableStreamDefaultControllerClose(stream.[[controller]]).
    controllerClose(realm, stream.controller.?);
}

// ============================================================================
// § 5.5.2 Interfacing with controllers
// ============================================================================

/// WritableStreamAddWriteRequest(stream). Returns an owned promise.
fn addWriteRequest(realm: Realm, stream: *Stream) js.Error!Value {
    // Steps 1-2: Assert: locked and writable.
    // Step 3: Let promise be a new promise - handed out at step 5.
    var promise = try Deferred.init(realm);
    errdefer promise.deinit();
    const result = promise.takePromise();
    errdefer js.dispose(result);
    // Step 4: Append promise to stream.[[writeRequests]] - its pending
    // capability traced from the stream from here on (lane leak2).
    try stream.write_requests.append(stream.allocator, .{ .promise = promise });
    stream.write_requests.items()[stream.write_requests.len() - 1].promise.keepCapabilityTraced(stream.instance);
    // Step 5: Return promise.
    return result;
}

/// ReadableStreamPipeTo's "wait until every chunk that has been read has been
/// written (i.e. the corresponding promises have settled)": `reaction`'s steps
/// run when the last of stream's write requests has settled - the in-flight
/// one when none is queued. When there is none every write has, since a
/// request leaves these slots as it settles (WritableStreamFinishInFlightWrite,
/// ...WithError, FinishErroring step 6), and they run in the next microtask, as
/// a reaction to a promise that has settled does. The pipe holds the stream's
/// writer, and has written: the last request is its own.
pub fn reactToLastWrite(stream: *Stream, reaction: *Request.Reaction) void {
    const last = if (stream.write_requests.len() > 0)
        &stream.write_requests.items()[stream.write_requests.len() - 1]
    else if (stream.in_flight_write_request) |*request| request else return reaction.settled(null);
    invariant.assert(last.* == .pipe and last.pipe == null, @src());
    last.pipe = reaction;
}

/// WritableStreamCloseQueuedOrInFlight(stream)
pub fn closeQueuedOrInFlight(stream: *const Stream) bool {
    return stream.close_request != null or stream.in_flight_close_request != null;
}

/// WritableStreamDealWithRejection(stream, error)
fn dealWithRejection(realm: Realm, stream_instance: *runtime.Instance, err: Value) void {
    const stream = streamSlots(stream_instance);
    // Step 2: If state is "writable", start erroring and return.
    if (stream.state == .writable) {
        startErroring(realm, stream_instance, err);
        return;
    }
    // Step 3: Assert: state is "erroring".
    // Step 4: Perform ! WritableStreamFinishErroring(stream).
    finishErroring(realm, stream_instance);
}

/// WritableStreamFinishErroring(stream)
fn finishErroring(realm: Realm, stream_instance: *runtime.Instance) void {
    const stream = streamSlots(stream_instance);
    // Steps 1-2: Assert: erroring, and no operation marked in flight.
    // Step 3: Set stream.[[state]] to "errored".
    stream.state = .errored;
    // Step 4: Perform ! stream.[[controller]].[[ErrorSteps]]().
    errorSteps(controllerSlots(stream.controller.?));
    // Step 5: Let storedError be stream.[[storedError]].
    const stored_error = storedError(stream);
    defer js.dispose(stored_error);
    // Step 6: Reject every write request with storedError - each in the
    // list, which the stream's trace reads, and each ended only once the list
    // is empty (lane leak2).
    for (stream.write_requests.items()) |request| request.reject(realm, stored_error);
    // Step 7: Set stream.[[writeRequests]] to an empty list.
    var rejected = stream.write_requests;
    stream.write_requests = .empty;
    for (rejected.items()) |request| request.end(stored_error);
    rejected.clearRetainingCapacity();
    stream.write_requests = rejected;
    // Step 8: If there is no pending abort request, reject the close and
    // closed promises and return.
    const abort_request = stream.pending_abort_request orelse {
        rejectCloseAndClosedPromiseIfNeeded(realm, stream);
        return;
    };
    // Steps 9-10: take the abort request (`PendingAbortRequest`: its promise
    // stays where the stream's trace reads it).
    // Step 11: an abort of a stream that was already erroring rejects with
    // the stored error.
    if (abort_request.was_already_erroring) return finishAbort(realm, stream, stored_error);
    // Step 12: Let promise be ! stream.[[controller]].[[AbortSteps]](reason).
    const reason = stream.pending_abort_reason.getOrUndefined(realm);
    defer js.dispose(reason);
    stream.pending_abort_reason.clear(stream.allocator);
    const promise = abortSteps(realm, stream.controller.?, reason) catch return dropAbortRequest(stream);
    defer js.dispose(promise);
    // Steps 13-14: settle the abort request's promise with the abort
    // algorithm's outcome, then reject the close and closed promises.
    realm.reactKeeping(promise, stream_instance, onAbortFulfilled, onAbortRejected) catch dropAbortRequest(stream);
}

fn onAbortFulfilled(stream_instance: *runtime.Instance, _: Value) void {
    const stream = streamOf(stream_instance) orelse return;
    finishAbort(Realm.of(stream_instance) catch return, stream, null);
}

fn onAbortRejected(stream_instance: *runtime.Instance, reason: Value) void {
    const stream = streamOf(stream_instance) orelse return;
    finishAbort(Realm.of(stream_instance) catch return, stream, reason);
}

/// WritableStreamFinishErroring steps 11, 13 and 14: settle the abort
/// request's promise, rejected with `reason` or resolved with undefined, and
/// then reject the close and closed promises if needed.
fn finishAbort(realm: Realm, stream: *Stream, reason: ?Value) void {
    // Settled in its slot, which the stream's trace reads, then cleared.
    const request = stream.pending_abort_request orelse return;
    if (reason) |r| request.promise.reject(realm, r) else request.promise.resolveUndefined(realm);
    dropAbortRequest(stream);
    rejectCloseAndClosedPromiseIfNeeded(realm, stream);
}

/// The abort request leaves the stream, with its promise settled or never to
/// be (out of memory).
fn dropAbortRequest(stream: *Stream) void {
    const request = stream.pending_abort_request orelse return;
    stream.pending_abort_request = null;
    request.promise.deinit();
    stream.pending_abort_reason.clear(stream.allocator);
}

/// WritableStreamFinishInFlightClose(stream)
fn finishInFlightClose(realm: Realm, stream_instance: *runtime.Instance) void {
    const stream = streamSlots(stream_instance);
    // Steps 1-3: resolve and clear the in-flight close request.
    // (Settled in its slot, which the stream's trace reads, then cleared.)
    const request = stream.in_flight_close_request.?;
    request.resolve(realm);
    stream.in_flight_close_request = null;
    request.end(null);
    // Step 4-5: Assert: writable or erroring.
    // Step 6: An erroring stream that closes anyway drops its error and
    // resolves a pending abort.
    if (stream.state == .erroring) {
        stream.stored_error.clear(stream.allocator);
        if (stream.pending_abort_request) |abort_request| {
            abort_request.promise.resolveUndefined(realm);
            dropAbortRequest(stream);
        }
    }
    // Step 7: Set stream.[[state]] to "closed".
    stream.state = .closed;
    // Steps 8-9: resolve the writer's closed promise.
    if (stream.writer) |writer_instance| {
        writerOf(writer_instance).?.closed_promise.resolve();
    }
}

/// WritableStreamFinishInFlightCloseWithError(stream, error)
fn finishInFlightCloseWithError(realm: Realm, stream_instance: *runtime.Instance, err: Value) void {
    const stream = streamSlots(stream_instance);
    // Steps 1-3: reject and clear the in-flight close request.
    // (Each settled in its slot, which the stream's trace reads, then
    // cleared.)
    const request = stream.in_flight_close_request.?;
    request.reject(realm, err);
    stream.in_flight_close_request = null;
    request.end(err);
    // Step 5: reject a pending abort with the same error.
    if (stream.pending_abort_request) |abort_request| {
        abort_request.promise.reject(realm, err);
        dropAbortRequest(stream);
    }
    // Step 6: Perform ! WritableStreamDealWithRejection(stream, error).
    dealWithRejection(realm, stream_instance, err);
}

/// WritableStreamFinishInFlightWrite(stream)
fn finishInFlightWrite(realm: Realm, stream: *Stream) void {
    // Steps 1-3: resolve and clear the in-flight write request.
    // (Settled in its slot, which the stream's trace reads, then cleared.)
    const request = stream.in_flight_write_request.?;
    request.resolve(realm);
    stream.in_flight_write_request = null;
    request.end(null);
}

/// WritableStreamFinishInFlightWriteWithError(stream, error)
fn finishInFlightWriteWithError(realm: Realm, stream_instance: *runtime.Instance, err: Value) void {
    const stream = streamSlots(stream_instance);
    // Steps 1-3: reject and clear the in-flight write request.
    // (Settled in its slot, which the stream's trace reads, then cleared.)
    const request = stream.in_flight_write_request.?;
    request.reject(realm, err);
    stream.in_flight_write_request = null;
    request.end(err);
    // Step 5: Perform ! WritableStreamDealWithRejection(stream, error).
    dealWithRejection(realm, stream_instance, err);
}

/// WritableStreamHasOperationMarkedInFlight(stream)
fn hasOperationMarkedInFlight(stream: *const Stream) bool {
    return stream.in_flight_write_request != null or stream.in_flight_close_request != null;
}

/// WritableStreamMarkCloseRequestInFlight(stream)
fn markCloseRequestInFlight(stream: *Stream) void {
    stream.in_flight_close_request = stream.close_request;
    stream.close_request = null;
}

/// WritableStreamMarkFirstWriteRequestInFlight(stream)
fn markFirstWriteRequestInFlight(stream: *Stream) void {
    stream.in_flight_write_request = stream.write_requests.popFront();
}

/// WritableStreamRejectCloseAndClosedPromiseIfNeeded(stream)
fn rejectCloseAndClosedPromiseIfNeeded(realm: Realm, stream: *Stream) void {
    // Step 1: Assert: stream.[[state]] is "errored".
    if (!stream.stored_error.isSet()) return;
    const stored_error = storedError(stream);
    defer js.dispose(stored_error);
    // Step 2: reject and clear a queued close request.
    if (stream.close_request) |request| {
        request.reject(realm, stored_error);
        stream.close_request = null;
        request.end(stored_error);
    }
    // Steps 3-4: reject the writer's closed promise, marked handled.
    if (stream.writer) |writer_instance| {
        writerOf(writer_instance).?.closed_promise.reject(stored_error);
    }
}

/// WritableStreamStartErroring(stream, reason)
fn startErroring(realm: Realm, stream_instance: *runtime.Instance, reason: Value) void {
    const stream = streamSlots(stream_instance);
    // Steps 1-4: Assert: no stored error, writable, has a controller.
    const controller = controllerSlots(stream.controller.?);
    // Step 5: Set stream.[[state]] to "erroring".
    stream.state = .erroring;
    // Step 6: Set stream.[[storedError]] to reason. One that could not be
    // kept (out of memory) reads as undefined, never as an older error.
    stream.stored_error.set(stream.allocator, reason) catch {};
    // Steps 7-8: reject the writer's ready promise.
    if (stream.writer) |writer_instance| ensurePromiseRejected(&writerOf(writer_instance).?.ready_promise, reason);
    // Step 9: finish erroring now when nothing is in flight and the sink has
    // started.
    if (!hasOperationMarkedInFlight(stream) and controller.started) finishErroring(realm, stream_instance);
}

/// WritableStreamUpdateBackpressure(stream, backpressure)
fn updateBackpressure(stream: *Stream, backpressure: bool) void {
    // Steps 1-2: Assert: writable, no close queued or in flight.
    // Steps 3-4: a change of backpressure replaces or resolves the ready
    // promise.
    if (stream.writer) |writer_instance| {
        if (backpressure != stream.backpressure) {
            const writer = writerOf(writer_instance).?;
            if (backpressure) {
                // 4.1: Set writer.[[readyPromise]] to a new promise.
                writer.ready_promise.renew();
            } else {
                // 4.2: Resolve writer.[[readyPromise]] with undefined.
                writer.ready_promise.resolve();
            }
        }
    }
    // Step 5: Set stream.[[backpressure]] to backpressure.
    stream.backpressure = backpressure;
}

// ============================================================================
// § 5.5.3 Writers
// ============================================================================

/// WritableStreamDefaultWriterAbort(writer, reason)
pub fn writerAbort(realm: Realm, writer: *Writer, reason: Value) js.Error!Value {
    // Steps 1-3: Return ! WritableStreamAbort(stream, reason).
    return abort(realm, writer.stream.?, reason);
}

/// WritableStreamDefaultWriterClose(writer)
pub fn writerClose(realm: Realm, writer: *Writer) js.Error!Value {
    // Steps 1-3: Return ! WritableStreamClose(stream).
    return close(realm, writer.stream.?);
}

/// WritableStreamDefaultWriterCloseWithErrorPropagation(writer), for a pipe:
/// `reaction` is its steps that react to the promise.
pub fn pipeClose(realm: Realm, writer: *Writer, reaction: *Request.Reaction) void {
    const stream = streamSlots(writer.stream.?);
    // Step 4: already closing or closed: resolved.
    if (closeQueuedOrInFlight(stream) or stream.state == .closed) return reaction.settled(null);
    // Step 5: errored: rejected with the stored error.
    if (stream.state == .errored) {
        const stored_error = storedError(stream);
        defer js.dispose(stored_error);
        return reaction.settled(stored_error.value);
    }
    // Steps 6-7: Return ! WritableStreamDefaultWriterClose(writer).
    closeWith(realm, stream, .{ .pipe = reaction });
}

/// A new promise rejected with stream.[[storedError]]. Owned.
fn rejectedWithStoredError(realm: Realm, stream: *const Stream) js.Error!Value {
    const stored_error = storedError(stream);
    defer js.dispose(stored_error);
    return realm.promiseRejectedWith(stored_error);
}

/// WritableStreamDefaultWriterEnsureClosedPromiseRejected(writer, error) and
/// WritableStreamDefaultWriterEnsureReadyPromiseRejected(writer, error), on the
/// writer's slot of that name.
fn ensurePromiseRejected(promise: *js.LazyPromise, err: Value) void {
    // Step 1: If the promise is pending, reject it with error.
    // Step 2: Otherwise, set the slot to a promise rejected with error.
    // Step 3: Set [[PromiseIsHandled]] to true.
    if (!promise.isPending()) promise.renew();
    promise.reject(err);
}

/// WritableStreamDefaultWriterGetDesiredSize(writer)
pub fn writerGetDesiredSize(writer: *Writer) ?f64 {
    const stream = streamSlots(writer.stream.?);
    // Step 3: errored or erroring: null.
    if (stream.state == .errored or stream.state == .erroring) return null;
    // Step 4: closed: 0.
    if (stream.state == .closed) return 0;
    // Step 5: Return ! WritableStreamDefaultControllerGetDesiredSize(controller).
    return getDesiredSize(controllerSlots(stream.controller.?));
}

/// WritableStreamDefaultWriterRelease(writer)
pub fn writerRelease(writer_instance: *runtime.Instance) void {
    const writer = writerOf(writer_instance).?;
    // Steps 1-3: Assert: stream is not undefined and stream.[[writer]] is writer.
    const stream = streamSlots(writer.stream.?);
    // Step 4: Let releasedError be a new TypeError.
    // Steps 5-6
    writer.ready_promise.rejectReleased(&writer.released);
    writer.closed_promise.rejectReleased(&writer.released);
    // Step 7: Set stream.[[writer]] to undefined.
    const stream_instance = writer.stream.?;
    stream.writer = null;
    // Step 8: Set writer.[[stream]] to undefined - and neither keeps the
    // other any more.
    writer.stream = null;
    if (writer.part_of == null) js.forgetBoth(stream_instance, js.slot.writer, writer_instance, js.slot.stream);
}

/// WritableStreamDefaultWriterWrite(writer, chunk), for a pipe, which asks the
/// stream when the last of its writes has settled (`reactToLastWrite`), and
/// nothing of one that is not made.
pub fn pipeWrite(realm: Realm, writer: *Writer, chunk: Value) js.Error!void {
    const stream_instance = writer.stream.?;
    const stream = streamSlots(stream_instance);
    // Steps 3-4
    const controller_instance = stream.controller.?;
    const chunk_size = getChunkSize(realm, controller_instance, chunk);
    // Steps 5-9: no write is made.
    if (writer.stream != stream_instance or stream.state != .writable or closeQueuedOrInFlight(stream)) return;
    // Steps 10-12
    try stream.write_requests.append(stream.allocator, .{ .pipe = null });
    controllerWrite(realm, controller_instance, chunk, chunk_size);
}

/// WritableStreamDefaultWriterWrite(writer, chunk). Returns an owned promise.
pub fn writerWrite(realm: Realm, writer: *Writer, chunk: Value) js.Error!Value {
    // Step 1: Let stream be writer.[[stream]].
    const stream_instance = writer.stream.?;
    const stream = streamSlots(stream_instance);
    // Step 3: Let controller be stream.[[controller]].
    const controller_instance = stream.controller.?;
    // Step 4: Let chunkSize be ! WritableStreamDefaultControllerGetChunkSize(controller, chunk).
    const chunk_size = getChunkSize(realm, controller_instance, chunk);
    // Step 5: The size algorithm can release the writer.
    if (writer.stream != stream_instance) return realm.promiseRejectedWithTypeError("Writer was released while writing");
    // Step 7: errored: rejected with the stored error.
    if (stream.state == .errored) return rejectedWithStoredError(realm, stream);
    // Step 8: closing or closed: rejected with a TypeError.
    if (closeQueuedOrInFlight(stream) or stream.state == .closed)
        return realm.promiseRejectedWithTypeError("The stream is closing or closed");
    // Step 9: erroring: rejected with the stored error.
    if (stream.state == .erroring) return rejectedWithStoredError(realm, stream);
    // Step 10: Assert: state is "writable".
    // Step 11: Let promise be ! WritableStreamAddWriteRequest(stream).
    const promise = try addWriteRequest(realm, stream);
    // Step 12: Perform ! WritableStreamDefaultControllerWrite(controller, chunk, chunkSize).
    controllerWrite(realm, controller_instance, chunk, chunk_size);
    // Step 13: Return promise.
    return promise;
}

// ============================================================================
// § 5.5.4 Default controllers
// ============================================================================

pub fn newController(ctx: runtime.Context, stream_instance: *runtime.Instance, sink: Sink, hwm: f64, size: SizeAlgorithm) !*runtime.Instance {
    const instance = try interfaces.WritableStreamDefaultController.init(ctx.allocator, ctx);
    errdefer runtime.Instance.deinit(instance);
    const slots = try controller_slots.create(instance);
    slots.* = .{
        .allocator = ctx.allocator,
        .instance = instance,
        .stream = stream_instance,
        .sink = null,
        .size_algorithm = size,
        .strategy_hwm = hwm,
    };
    slots.sink = sink.keptIn(&slots.script);
    return instance;
}

/// The controller `instance`, for script: given it (js.give) if it was not yet. BORROWED.
fn giveController(instance: *runtime.Instance) js.Error!*runtime.Instance {
    const stream_instance = controllerSlots(instance).stream;
    const stream = streamSlots(stream_instance);
    if (!stream.controller_given) {
        try js.give(stream_instance, js.slot.controller, instance, js.slot.stream);
        stream.controller_given = true;
        if (stream.parts.bytes != 0) stream.partsChanged();
    }
    return instance;
}

/// SetUpWritableStreamDefaultController(stream, controller, startAlgorithm,
/// writeAlgorithm, closeAlgorithm, abortAlgorithm, highWaterMark,
/// sizeAlgorithm). The algorithms and strategy are already in the
/// controller's slots (newController). A throwing startAlgorithm is thrown
/// into script and reported as error.ExceptionPending.
pub fn setUpController(realm: Realm, stream_instance: *runtime.Instance, controller_instance: *runtime.Instance, maker: js.Maker) js.Error!void {
    const stream = streamSlots(stream_instance);
    const controller = controllerSlots(controller_instance);
    // Steps 3-4: link stream and controller - a part of the stream from here,
    // which frees it with itself, however the setup ends.
    stream.controller = controller_instance;
    if (maker != .constructor) stream.parts.add(controller_instance);
    // The setup holds the stream, or the constructor's call does; the start
    // step holds it from the setup's end until start's promise settles - a
    // microtask at the soonest, so the new stream's maker has it by then.
    const setup_hold = try maker.hold(stream_instance);
    defer if (setup_hold) |hold| hold.release();
    try controller.size_algorithm.keepTraced(controller_instance);
    // Step 5: Perform ! ResetQueue(controller).
    resetQueue(controller);
    // Step 6: Set controller.[[abortController]] to a new AbortController -
    // made when it is first asked for (`abortController`).
    // Step 7: Set controller.[[started]] to false.
    controller.started = false;
    // Steps 8-12: strategy and algorithms are already in place.
    // Steps 13-14: publish the initial backpressure.
    updateBackpressure(stream, getBackpressure(controller));
    // Step 15: Let startResult be the result of performing startAlgorithm.
    // (This may throw an exception.)
    const sink = controller.sink.?;
    const start_result = sink.vtable.start(sink.ctx, realm, controller_instance);
    // The controller takes the other algorithms over once start has run,
    // however it ended - one that script kept from a start() that threw still
    // has them (start may have cleared them: controller.sink is null then).
    if (controller.sink) |s| if (s.vtable.attach) |attach| attach(s.ctx, controller_instance) catch |err| {
        if (start_result) |result| result.deinit() else |_| {}
        return err;
    };
    if (maker == .constructor and !stream.controller_given) stream.partsChanged();
    const start_value = switch (try start_result) {
        .normal => |v| v,
        .thrown => |e| {
            defer js.dispose(e);
            return realm.throwValue(e);
        },
        // A transform stream's startPromise: steps 16-18 as below.
        .internal => |promise| return realm.reactToInternalResult(promise, controller_instance, onStartFulfilled, onStartRejected),
    };
    defer js.dispose(start_value);
    // Step 16: Let startPromise be a promise resolved with startResult.
    // Steps 17-18, holding the controller until start's promise settles - to
    // the end, with no early give: a writable stream can neither close nor
    // error before its start step has run (AdvanceQueueIfNeeded and
    // StartErroring wait for [[started]]), and what script keeps of it, a
    // writer's `closed` promise, settles from that step.
    try realm.reactToResult(start_value, controller_instance, null, onStartFulfilled, onStartRejected);
}

fn onStartFulfilled(controller_instance: *runtime.Instance, _: Value) void {
    const controller = controllerOf(controller_instance) orelse return;
    const realm = Realm.of(controller_instance) catch return;
    // 17.1 Assert: stream is writable or erroring.
    // 17.2 Set controller.[[started]] to true.
    controller.started = true;
    // 17.3 Perform ! WritableStreamDefaultControllerAdvanceQueueIfNeeded(controller).
    advanceQueueIfNeeded(realm, controller_instance);
}

fn onStartRejected(controller_instance: *runtime.Instance, reason: Value) void {
    const controller = controllerOf(controller_instance) orelse return;
    const realm = Realm.of(controller_instance) catch return;
    // 18.1 Assert: stream is writable or erroring.
    // 18.2 Set controller.[[started]] to true.
    controller.started = true;
    // 18.3 Perform ! WritableStreamDealWithRejection(stream, r).
    dealWithRejection(realm, controller.stream, reason);
}

/// WritableStreamDefaultControllerAdvanceQueueIfNeeded(controller)
fn advanceQueueIfNeeded(realm: Realm, controller_instance: *runtime.Instance) void {
    const controller = controllerSlots(controller_instance);
    const stream = streamSlots(controller.stream);
    // Step 2: If controller.[[started]] is false, return.
    if (!controller.started) return;
    // Step 3: If stream.[[inFlightWriteRequest]] is not undefined, return.
    if (stream.in_flight_write_request != null) return;
    // Steps 4-5: Assert: state is not "closed" or "errored".
    // Step 6: erroring: finish erroring and return.
    if (stream.state == .erroring) {
        finishErroring(realm, controller.stream);
        return;
    }
    // Step 7: If controller.[[queue]] is empty, return.
    if (controller.queue.len() == 0) return;
    // Steps 8-10: process the value at the head of the queue.
    // Step 8: PeekQueueValue - the chunk stays at the head of [[queue]],
    // traced, until its write settles (ProcessWrite 4.4); BORROWED from it.
    switch (controller.queue.items()[0]) {
        .close_sentinel => processClose(realm, controller_instance),
        .chunk => |c| processWrite(realm, controller_instance, c.value.get()),
    }
}

/// The chunk of the write in flight on the controller `controller_instance`,
/// OWNED (dispose it): the head of its [[queue]], where it stays until the
/// write settles - AdvanceQueueIfNeeded step 8 peeks it (PeekQueueValue) and
/// ProcessWrite dequeues it only on fulfilment (step 4.4), and ResetQueue
/// runs only once nothing is in flight (FinishErroring's assert). Blink
/// peeks it too (writable_stream_default_controller.cc AdvanceQueueIfNeeded,
/// queue_->PeekQueueValue; DequeueValue in ProcessWriteResolveFunction).
/// For a sink write algorithm that waits before it uses its chunk - a
/// TransformStream's under backpressure, a transferred stream's for the
/// other side's pull: they read it here when the wait ends, and hold nothing
/// meanwhile (a strong hold of it was a root a wait that never ends kept,
/// with its realm: lane leak2). Null when the head is no chunk, or out of
/// memory.
pub fn inFlightChunk(controller_instance: *runtime.Instance) ?Value {
    const controller = controllerOf(controller_instance) orelse return null;
    if (controller.queue.len() == 0) return null;
    return switch (controller.queue.items()[0]) {
        .chunk => |c| c.value.holdStrongly() catch null,
        .close_sentinel => null,
    };
}

/// WritableStreamDefaultControllerClearAlgorithms(controller)
pub fn clearAlgorithms(controller: *Controller) void {
    // Steps 1-3: drop the write, close and abort algorithms.
    if (controller.sink) |sink| sink.vtable.deinit(sink.ctx, controller.allocator);
    controller.sink = null;
    // Step 4: drop the size algorithm.
    controller.size_algorithm.clear();
}

/// WritableStreamDefaultControllerClose(controller)
fn controllerClose(realm: Realm, controller_instance: *runtime.Instance) void {
    const controller = controllerSlots(controller_instance);
    // Step 1: Perform ! EnqueueValueWithSize(controller, close sentinel, 0).
    controller.queue.append(controller.allocator, .close_sentinel) catch return;
    // Step 2: Perform ! WritableStreamDefaultControllerAdvanceQueueIfNeeded(controller).
    advanceQueueIfNeeded(realm, controller_instance);
}

/// WritableStreamDefaultControllerError(controller, error)
pub fn controllerError(realm: Realm, controller_instance: *runtime.Instance, err: Value) void {
    const controller = controllerSlots(controller_instance);
    // Step 2: Assert: stream.[[state]] is "writable".
    // Step 3: Perform ! WritableStreamDefaultControllerClearAlgorithms(controller).
    clearAlgorithms(controller);
    // Step 4: Perform ! WritableStreamStartErroring(stream, error).
    startErroring(realm, controller.stream, err);
}

/// WritableStreamDefaultControllerErrorIfNeeded(controller, error)
pub fn controllerErrorIfNeeded(realm: Realm, controller_instance: *runtime.Instance, err: Value) void {
    const controller = controllerSlots(controller_instance);
    if (streamSlots(controller.stream).state == .writable) controllerError(realm, controller_instance, err);
}

/// WritableStreamDefaultControllerGetBackpressure(controller)
fn getBackpressure(controller: *Controller) bool {
    return getDesiredSize(controller) <= 0;
}

/// WritableStreamDefaultControllerGetChunkSize(controller, chunk)
fn getChunkSize(realm: Realm, controller_instance: *runtime.Instance, chunk: Value) f64 {
    const controller = controllerSlots(controller_instance);
    // Step 1: undefined once cleared (the stream is no longer writable), and
    // none given: 1.
    const size_fn = controller.size_algorithm.function(realm) orelse return 1;
    // Step 2: Let returnValue be the result of performing the size algorithm,
    // passing in chunk, and interpreting the result as a completion record.
    // Generated `QueuingStrategySize.invoke` converts the return to
    // `unrestricted double` inside the callback's associated realm (WebIDL
    // 3.12 step 13).
    const cb = realm.callbackOf(size_fn);
    const returned = callbacks.call.QueuingStrategySize.invoke(realm.ctx, &cb, .undefined, .{ .chunk = chunk.value }, .rethrow, realm.ctx.allocator) catch return 1;
    switch (returned) {
        .normal => |held| {
            defer held.release(realm.ctx.allocator);
            return held.value;
        },
        // Step 3: If returnValue is an abrupt completion, perform
        // ! WritableStreamDefaultControllerErrorIfNeeded(controller,
        // returnValue.[[Value]]) and return 1.
        .throw => |e| {
            const thrown = realm.adoptOwned(e);
            defer js.dispose(thrown);
            controllerErrorIfNeeded(realm, controller_instance, thrown);
            return 1;
        },
    }
}

/// WritableStreamDefaultControllerGetDesiredSize(controller)
fn getDesiredSize(controller: *const Controller) f64 {
    return controller.strategy_hwm - controller.queue_total_size;
}

/// WritableStreamDefaultControllerProcessClose(controller)
fn processClose(realm: Realm, controller_instance: *runtime.Instance) void {
    const controller = controllerSlots(controller_instance);
    const stream_instance = controller.stream;
    const stream = streamSlots(stream_instance);
    // Step 2: Perform ! WritableStreamMarkCloseRequestInFlight(stream).
    markCloseRequestInFlight(stream);
    // Step 3: Perform ! DequeueValue(controller).
    _ = dequeueValue(controller);
    // Step 4: Assert: controller.[[queue]] is empty.
    // Step 5: Let sinkClosePromise be the result of performing the close algorithm.
    const sink_close_promise = blk: {
        const sink = controller.sink orelse break :blk js.Promised.resolved;
        break :blk sink.vtable.close(sink.ctx, realm, controller_instance);
    } catch return;
    defer sink_close_promise.deinit();
    // Step 6: Perform ! WritableStreamDefaultControllerClearAlgorithms(controller).
    clearAlgorithms(controller);
    // Steps 7-8, holding the stream until the sink's close settles.
    realm.reactToPromised(sink_close_promise, stream_instance, null, onSinkCloseFulfilled, onSinkCloseRejected) catch {};
}

fn onSinkCloseFulfilled(stream_instance: *runtime.Instance, _: Value) void {
    const realm = Realm.of(stream_instance) catch return;
    // 7.1 Perform ! WritableStreamFinishInFlightClose(stream).
    finishInFlightClose(realm, stream_instance);
}

fn onSinkCloseRejected(stream_instance: *runtime.Instance, reason: Value) void {
    const realm = Realm.of(stream_instance) catch return;
    // 8.1 Perform ! WritableStreamFinishInFlightCloseWithError(stream, reason).
    finishInFlightCloseWithError(realm, stream_instance, reason);
}

/// WritableStreamDefaultControllerProcessWrite(controller, chunk)
fn processWrite(realm: Realm, controller_instance: *runtime.Instance, chunk: Value) void {
    const controller = controllerSlots(controller_instance);
    const stream = streamSlots(controller.stream);
    // Step 2: Perform ! WritableStreamMarkFirstWriteRequestInFlight(stream).
    markFirstWriteRequestInFlight(stream);
    // Step 3: Let sinkWritePromise be the result of performing the write
    // algorithm, passing in chunk.
    const sink_write_promise = blk: {
        const sink = controller.sink orelse break :blk js.Promised.resolved;
        break :blk sink.vtable.write(sink.ctx, realm, controller_instance, chunk);
    } catch return;
    defer sink_write_promise.deinit();
    // Steps 4-5, holding the controller until the sink's write settles.
    realm.reactToPromised(sink_write_promise, controller_instance, null, onSinkWriteFulfilled, onSinkWriteRejected) catch {};
}

fn onSinkWriteFulfilled(controller_instance: *runtime.Instance, _: Value) void {
    const controller = controllerOf(controller_instance) orelse return;
    const realm = Realm.of(controller_instance) catch return;
    const stream = streamSlots(controller.stream);
    // 4.1 Perform ! WritableStreamFinishInFlightWrite(stream).
    finishInFlightWrite(realm, stream);
    // 4.2-4.3 Let state be stream.[[state]]; assert writable or erroring.
    const state = stream.state;
    // 4.4 Perform ! DequeueValue(controller).
    switch (dequeueValue(controller)) {
        .chunk => |c| c.value.release(),
        .close_sentinel => {},
    }
    // 4.5 Publish backpressure while still writable and not closing.
    if (!closeQueuedOrInFlight(stream) and state == .writable) {
        updateBackpressure(stream, getBackpressure(controller));
    }
    // 4.6 Perform ! WritableStreamDefaultControllerAdvanceQueueIfNeeded(controller).
    advanceQueueIfNeeded(realm, controller_instance);
}

fn onSinkWriteRejected(controller_instance: *runtime.Instance, reason: Value) void {
    const controller = controllerOf(controller_instance) orelse return;
    const realm = Realm.of(controller_instance) catch return;
    // 5.1 If stream.[[state]] is "writable", clear the algorithms.
    if (streamSlots(controller.stream).state == .writable) clearAlgorithms(controller);
    // 5.2 Perform ! WritableStreamFinishInFlightWriteWithError(stream, reason).
    finishInFlightWriteWithError(realm, controller.stream, reason);
}

/// WritableStreamDefaultControllerWrite(controller, chunk, chunkSize)
fn controllerWrite(realm: Realm, controller_instance: *runtime.Instance, chunk: Value, chunk_size: f64) void {
    const controller = controllerSlots(controller_instance);
    // Step 1: Let enqueueResult be EnqueueValueWithSize(controller, chunk, chunkSize).
    // EnqueueValueWithSize steps 2-3: a size that is negative, NaN or +∞ is a
    // RangeError.
    if (!isNonNegativeNumber(chunk_size) or std.math.isInf(chunk_size)) {
        // Step 2: an abrupt completion errors the stream if needed.
        const err = realm.rangeError("The chunk size must be a finite, non-negative number") catch return;
        defer js.dispose(err);
        controllerErrorIfNeeded(realm, controller_instance, err);
        return;
    }
    // EnqueueValueWithSize step 4: the chunk, traced from the controller
    // from here on (js.TracedValue).
    const value = js.TracedValue.keep(controller_instance, chunk) catch return;
    controller.queue.append(controller.allocator, .{ .chunk = .{ .value = value, .size = chunk_size } }) catch {
        value.release();
        return;
    };
    controller.queue_total_size += chunk_size;
    // Steps 3-4: publish backpressure while writable and not closing.
    const stream = streamSlots(controller.stream);
    if (!closeQueuedOrInFlight(stream) and stream.state == .writable) {
        updateBackpressure(stream, getBackpressure(controller));
    }
    // Step 5: Perform ! WritableStreamDefaultControllerAdvanceQueueIfNeeded(controller).
    advanceQueueIfNeeded(realm, controller_instance);
}

/// [[AbortSteps]](reason) - § 5.4.4. Returns an owned promise.
fn abortSteps(realm: Realm, controller_instance: *runtime.Instance, reason: Value) js.Error!Value {
    const controller = controllerSlots(controller_instance);
    // Step 1: Let result be the result of performing the abort algorithm.
    const result = blk: {
        const sink = controller.sink orelse break :blk realm.promiseResolvedWithUndefined();
        break :blk sink.vtable.abort(sink.ctx, realm, controller_instance, reason);
    };
    // Step 2: Perform ! WritableStreamDefaultControllerClearAlgorithms(controller).
    clearAlgorithms(controller);
    // Step 3: Return result.
    return result;
}

/// [[ErrorSteps]]() - § 5.4.4: Perform ! ResetQueue(this).
fn errorSteps(controller: *Controller) void {
    resetQueue(controller);
}

/// controller.[[abortController]], made for the first that asks: the
/// controller's `signal`, or an abort. The specification makes it as the
/// controller is set up (SetUpWritableStreamDefaultController step 6), which
/// nothing can tell from this: script reaches it, and its signal, through
/// `signal` alone, and an abort before that read finds it here too. Most
/// writable streams - a transform's writable side among them - are never
/// asked. Null when it could not be made, or its realm has no engine left.
pub fn abortController(controller: *Controller) ?*runtime.Instance {
    if (controller.abort_controller) |made| return made;
    const ac = interfaces.AbortController.call_constructor(controller.instance.ctx) catch return null;
    const generation = runtime.SlabAllocator.generationOf(ac);
    // Kept by an edge from the controller - drawn in the step that makes the
    // wrapper, which nothing else holds (the worker variant of
    // encoding/streams/decode-bad-chunks.any.js once crashed on a wrapper
    // made and let go a step before its hold). An edge that could not be
    // drawn is no edge (lane traceerr1).
    const kept = if (engine.traceChildChecked(controller.instance, ac, js.slot.abort_controller)) |_| engine.hasWrapper(ac) else |_| false;
    if (!kept) {
        // No edge without a wrapper (a realm with no engine left): it
        // cannot stay this controller's, and nothing else frees it.
        ac.releaseIfUnwrapped(generation);
        return null;
    }
    controller.abort_controller = ac;
    return ac;
}

/// Signal abort on controller.[[abortController]] with reason (DOM § 3.2).
///
/// The signal keeps the reason as its [[abort reason]], a value traced from
/// its wrapper (AbortSignal's keepReason). A signal script never read has no
/// wrapper, and a value traced from an unwrapped owner waits for it STRONGLY
/// (engine.traceValueChecked): a reason that reaches its stream - an abort
/// waiting for a write that never settles - kept the stream for its realm's
/// life (lane leak2, tests/html/leak2_streams_value_cycles_test.zig). The
/// signal is made reachable from its controller first (the controller's
/// [SameObject] `signal` edge, AbortController.get_signal), so the reason
/// is kept by edges only - Blink's AbortSignal traces reason_ and its
/// controller signal_. Out of memory, the abort goes on with the reason
/// held as before.
///
/// Nothing is made, or signaled, of a controller that script has not been
/// given: its signal can be seen through it alone, and a stream that is
/// aborted gives it to nobody any more - its sink's write() is not called
/// again, and close() and abort() get none (GitHub #2051).
fn signalAbort(realm: Realm, controller: *Controller, reason: Value) void {
    if (!streamSlots(controller.stream).controller_given) return;
    const ac = abortController(controller) orelse return;
    _ = interfaces.AbortController.get_signal(ac) catch {};
    // Borrowed: the signal takes its own handle to the reason.
    _ = realm;
    const arg = webidl.Opt(runtime.JSValue).passed(js.toReturn(reason));
    interfaces.AbortController.call_abort(ac, arg) catch {};
}

// ============================================================================
// CreateWritableStream (§ 5.5.1), for engine-provided sinks
// ============================================================================

/// CreateWritableStream(startAlgorithm, writeAlgorithm, closeAlgorithm,
/// abortAlgorithm, highWaterMark, sizeAlgorithm). The stream is wrapped
/// before it is returned, so the wrapper cache owns it like one script made -
/// but for one that is a side of `side_of`, a TransformStream, which is a part
/// of that (js.give).
///
/// `sink` is this call's, failure included: the controller owns it once it
/// exists (ClearAlgorithms or its teardown releases it), and it is released
/// here if it never does. What is not wrapped when a step fails - a wrap that
/// failed (template_registry.wrapInstanceAsV8Object) - is freed here, since
/// nothing else will; what is wrapped is the wrapper cache's.
pub fn createWritableStream(realm: Realm, ctx: runtime.Context, sink: Sink, hwm: f64, size: SizeAlgorithm, side_of: ?*runtime.Instance) !*runtime.Instance {
    return createWritableStreamOf(interfaces.WritableStream, realm, ctx, sink, hwm, size, side_of);
}

/// "Set up" a new stream of `Interface`, WritableStream or one that inherits it (9.2.1): `createWritableStream`.
pub fn createWritableStreamOf(comptime Interface: type, realm: Realm, ctx: runtime.Context, sink: Sink, hwm: f64, size: SizeAlgorithm, side_of: ?*runtime.Instance) !*runtime.Instance {
    var owns_algorithms = true;
    errdefer if (owns_algorithms) {
        sink.vtable.deinit(sink.ctx, ctx.allocator);
    };
    // Steps 2-3: Let stream be a new WritableStream; InitializeWritableStream.
    const stream_instance = try newStreamOf(Interface, ctx);
    const stream_generation = runtime.SlabAllocator.generationOf(stream_instance);
    errdefer stream_instance.releaseIfUnwrapped(stream_generation);
    streamSlots(stream_instance).side_of = side_of;
    // Steps 4-5: a new controller, set up with the given algorithms (which
    // wraps the stream; its start step holds it for its maker).
    const controller_instance = try newController(ctx, stream_instance, sink, hwm, size);
    owns_algorithms = false;
    try setUpController(realm, stream_instance, controller_instance, if (side_of == null) .algorithm else .whole);
    return stream_instance;
}

/// Algorithms for a sink that accepts everything and does nothing: start
/// returns undefined and every other algorithm what stands for a promise
/// resolved with undefined. Used where the engine has no sink yet.
pub const noop_sink = Sink{ .ctx = null, .vtable = &noop_vtable };

const noop_vtable = Sink.VTable{
    .start = struct {
        fn f(_: ?*anyopaque, realm: Realm, _: *runtime.Instance) js.Error!js.Started {
            return .{ .normal = try realm.undefinedValue() };
        }
    }.f,
    .write = struct {
        fn f(_: ?*anyopaque, _: Realm, _: *runtime.Instance, _: Value) js.Error!js.Promised {
            return .resolved;
        }
    }.f,
    .close = struct {
        fn f(_: ?*anyopaque, _: Realm, _: *runtime.Instance) js.Error!js.Promised {
            return .resolved;
        }
    }.f,
    .abort = struct {
        fn f(_: ?*anyopaque, realm: Realm, _: *runtime.Instance, _: Value) js.Error!Value {
            return realm.promiseResolvedWithUndefined();
        }
    }.f,
    .deinit = struct {
        fn f(_: ?*anyopaque, _: std.mem.Allocator) void {}
    }.f,
};
