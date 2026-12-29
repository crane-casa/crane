//! Readable streams: the internal slots and abstract operations of WHATWG
//! Streams § 4 - ReadableStream, its two readers, its two controllers and
//! ReadableStreamBYOBRequest - plus ReadableStreamPipeTo, the tees and async
//! iteration.
//!
//! The spec's abstract operations reach across all of these classes' slots,
//! so they live here, once, and the impl files are thin IDL shells over them;
//! no impl calls another impl. Step numbers are the spec's.
//!
//! Values and promises go through `streams_js.zig`; see its header for the
//! one-handle-kind rule. Writable-side operations used by pipeTo come from
//! `streams_writable.zig`.

const std = @import("std");
const invariant = @import("invariant");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dictionaries = @import("dictionaries");
const typedefs = @import("typedefs");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const js = @import("streams_js.zig");
const engine = @import("engine");
const sw = @import("streams_writable.zig");
const st = @import("streams_transform.zig");
/// The queues' first-in, first-out list (lane str652, GitHub #652).
const streams_queue = @import("streams_queue.zig");
/// DOM § 3.3's hook: pipeTo adds an abort algorithm to its signal.
const abort_algorithms = @import("abort_algorithms.zig");

const Value = js.Value;
const Realm = js.Realm;
const Deferred = js.Deferred;
const ViewKind = js.ViewKind;

// ============================================================================
// Internal slots
// ============================================================================

pub const StreamState = enum { readable, closed, errored };

/// § 4.2.2 ReadableStream internal slots.
pub const Stream = struct {
    /// Kept in the object's own State (runtime.OwnState).
    pub const embedded_in_state = true;
    pub const traced_fields = js.fieldsOf(&.{ js.slot.controller, js.slot.reader, js.slot.source });

    allocator: std.mem.Allocator,
    /// The ReadableStream these are the slots of.
    instance: *runtime.Instance,
    /// The TransformStream this is the [[readable]] of, for one that was made with it: this is a part of that.
    side_of: ?*runtime.Instance = null,
    state: StreamState = .readable,
    /// [[storedError]] (`storedError`): an error that reaches its stream goes with it.
    stored_error: js.Kept = .{},
    /// A ReadableStreamDefaultReader or ReadableStreamBYOBReader instance;
    /// a traced edge both ways (js.slot.reader, js.slot.stream) while set, for
    /// one that script has.
    reader: ?*runtime.Instance = null,
    /// The readers that algorithms took for themselves (`acquireReaderFor`),
    /// parts of the stream: [[reader]], or released, the newest first.
    own_readers: ?*runtime.Instance = null,
    parts: js.PartBytes = .{},
    /// A ReadableStreamDefaultController or ReadableByteStreamController
    /// instance: a part of the stream (js.give) until script is given it.
    controller: ?*runtime.Instance = null,
    controller_given: bool = false,
    disturbed: bool = false,
    /// HTML [[Detached]] (a transferable object's): set once the stream is
    /// transferred (StructuredSerializeWithTransfer step 5.6); its transfer
    /// pipe may end and release its lock, but it never transfers again.
    detached: bool = false,

    pub fn deinit(self: *Stream) void {
        self.stored_error.clear(self.allocator);
        if (self.ownController()) |controller| js.endPart(controller);
        var next = self.own_readers;
        while (next) |reader| {
            next = readerSlots(reader).next_own;
            js.endPart(reader);
        }
    }

    /// [[controller]], while it is a part of the stream.
    fn ownController(self: *const Stream) ?*runtime.Instance {
        return if (self.controller_given) null else self.controller;
    }

    /// Which parts it has is not what it was. The engine is told, for a stream that has a wrapper (engine.instanceStorageChanged).
    fn partsChanged(self: *Stream) void {
        self.parts = .{};
        if (self.ownController()) |controller| self.parts.add(controller);
        var next = self.own_readers;
        while (next) |reader| : (next = readerSlots(reader).next_own) self.parts.add(reader);
        engine.instanceStorageChanged(self.instance);
    }

    /// VTable.trace_held_nodes (runtime.lifetime.heldNodesOf): [[storedError]], and what its parts keep (Blink: ReadableStream::Trace visits
    /// stored_error_, readable_stream_controller_ and reader_).
    pub fn traceHeldNodes(instance: *runtime.Instance, tracer: *engine.Tracer) void {
        const self = streamOf(instance) orelse return;
        self.stored_error.trace(tracer);
        var next = self.own_readers;
        while (next) |reader| : (next = readerSlots(reader).next_own) Reader.traceHeldNodes(reader, tracer);
        const controller = self.ownController() orelse return;
        DefaultController.traceHeldNodes(controller, tracer);
        ByteController.traceHeldNodes(controller, tracer);
    }

    /// runtime.VTable.ends_plainly. (An edge is its wrapper's, and goes with that.)
    pub fn endsPlainly(state: anytype) bool {
        comptime runtime.endKnowsFields(Stream, &.{ "allocator", "instance", "side_of", "state", "stored_error", "reader", "own_readers", "parts", "controller", "controller_given", "disturbed", "detached" });
        const self: *const Stream = &state._embedded;
        return self.isPlain();
    }

    pub fn isPlain(self: *const Stream) bool {
        if (self.stored_error.isSet()) return false;
        var next = self.own_readers;
        while (next) |reader| : (next = readerSlots(reader).next_own) if (!readerSlots(reader).isPlain()) return false;
        const controller = self.ownController() orelse return true;
        if (defaultControllerOf(controller)) |c| return c.isPlain();
        return byteControllerOf(controller).?.isPlain();
    }

    /// Its parts, with the room of their queues.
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
        defer self.own_readers = null;
        defer self.controller = null;
        var next = self.own_readers;
        while (next) |reader| {
            const slots = readerSlots(reader);
            next = slots.next_own;
            slots.letRoomGo();
            js.letPartGo(reader);
        }
        const controller = self.ownController() orelse return;
        if (defaultControllerOf(controller)) |c| c.queue.deinit(c.allocator) else byteControllerOf(controller).?.letRoomGo();
        js.letPartGo(controller);
    }
};

/// stream.[[storedError]], OWNED (dispose it): undefined when none is kept -
/// never set, or its stream's realm gone.
pub fn storedError(stream: *const Stream) Value {
    return stream.stored_error.getOrUndefined(.{ .ctx = stream.instance.ctx });
}

/// § 4.4.2 read request.
pub const ReadRequest = RequestOf(.default);
/// § 4.5.2 read-into request.
pub const ReadIntoRequest = RequestOf(.byob);

/// A reader's request: exactly one of its steps runs, once.
fn RequestOf(comptime kind: ReaderKind) type {
    return union(enum) {
        const Self = @This();

        /// One of the specification's own algorithms' - a pipe's, a tee's, a
        /// body's. The steps that run own `ctx` from their call on; `drop`
        /// releases it when none will (teardown).
        own: struct { ctx: *anyopaque, vtable: *const VTable },
        /// A method's - read()'s, an asynchronous iterator's next()'s - from
        /// its call until it is answered or has to wait: on that call's frame.
        asked: *Asked,
        /// A method's that waits in the reader's queue: its promise and
        /// nothing else, traced from the reader.
        waiting: Waiting,

        pub const VTable = struct {
            chunk: *const fn (ctx: *anyopaque, realm: Realm, chunk: Value) void,
            /// A read-into request's receives a view, or null for undefined.
            close: if (kind == .byob) *const fn (ctx: *anyopaque, realm: Realm, chunk: ?Value) void else *const fn (ctx: *anyopaque, realm: Realm) void,
            err: *const fn (ctx: *anyopaque, realm: Realm, e: Value) void,
            drop: *const fn (ctx: *anyopaque) void,
        };

        fn chunkSteps(self: Self, reader: *Reader, realm: Realm, chunk: Value) void {
            switch (self) {
                .own => |request| request.vtable.chunk(request.ctx, realm, chunk),
                .asked => |call| call.settle(reader, chunk.value, false),
                .waiting => |read| read.settle(reader, chunk.value, false),
            }
        }

        /// `chunk`: a read-into request's, null for undefined.
        fn closeSteps(self: Self, reader: *Reader, realm: Realm, chunk: ?Value) void {
            const value: runtime.JSValue = if (chunk) |view| view.value else .undefined;
            switch (self) {
                .own => |request| if (kind == .byob) request.vtable.close(request.ctx, realm, chunk) else request.vtable.close(request.ctx, realm),
                .asked => |call| {
                    // § 4.2.5 step 4's close steps, 1: release the reader.
                    if (call.of == .next) defaultReaderRelease(realm, reader.instance);
                    call.settle(reader, value, true);
                },
                .waiting => |read| {
                    if (read.of == .next) self.releaseFirst(reader, realm) catch return self.drop();
                    read.settle(reader, value, true);
                },
            }
        }

        fn errorSteps(self: Self, reader: *Reader, realm: Realm, e: Value) void {
            switch (self) {
                .own => |request| request.vtable.err(request.ctx, realm, e),
                .asked => |call| {
                    // § 4.2.5 step 4's error steps, 1: release the reader.
                    if (call.of == .next) defaultReaderRelease(realm, reader.instance);
                    call.refuse(reader, e);
                },
                .waiting => |read| {
                    if (read.of == .next) self.releaseFirst(reader, realm) catch return self.drop();
                    read.refuse(reader, e);
                },
            }
        }

        /// An iterator's request, out of the queue, whose reader is released
        /// before its promise settles: releasing allocates, and unlinks the
        /// stream that kept the reader.
        fn releaseFirst(self: Self, reader: *Reader, realm: Realm) error{OutOfMemory}!void {
            var settling: Settling = .{};
            try settling.begin(reader);
            defer settling.end(reader);
            settling.set(Self, (&self)[0..1]);
            defaultReaderRelease(realm, reader.instance);
        }

        /// None of its steps will run: teardown, or no memory for them. A
        /// method's call then has no promise to return but the failure, and
        /// one returned already stays pending.
        fn drop(self: Self) void {
            switch (self) {
                .own => |request| request.vtable.drop(request.ctx),
                .asked => {},
                .waiting => |read| engine.dropHeldPromise(read.promise),
            }
        }

        /// In the collection's atomic pause, for a request in the reader's
        /// queue or on its way out of it.
        fn trace(self: Self, tracer: *engine.Tracer) void {
            switch (self) {
                .own, .asked => {},
                .waiting => |read| engine.traceHeldPromise(tracer, read.promise),
            }
        }

        /// The request as the reader's queue keeps it, or null - with `self`
        /// told - when it could not be made one that waits.
        fn queued(self: Self, reader: *Reader) ?Self {
            return switch (self) {
                .own, .waiting => self,
                .asked => |call| .{ .waiting = call.wait(reader) orelse return null },
            };
        }
    };
}

/// A method's request on the frame of its call: read() (§ 4.4.3, § 4.5.3) or an
/// asynchronous iterator's next() (§ 4.2.5). "A new promise" is made when it is
/// known what it needs: one already settled for a request the stream answers in
/// the call, which nothing keeps, or one that waits. Script cannot tell when.
pub const Asked = struct {
    of: js.ResultOf = .read,
    /// What the call returns, once the reader has been read. OWNED.
    promise: js.Error!Value = error.OutOfMemory,

    fn settle(self: *Asked, reader: *Reader, value: runtime.JSValue, done: bool) void {
        self.promise = self.of.promise(reader.realm(), value, done);
    }

    fn refuse(self: *Asked, reader: *Reader, e: Value) void {
        const read = self.wait(reader) orelse return;
        read.refuse(reader, e);
    }

    /// The promise to return and the request that waits with it. Nothing may
    /// be allocated from the engine's heap until the reader traces it.
    fn wait(self: *Asked, reader: *Reader) ?Waiting {
        const made = engine.createHeldPromise(runtime.lifetime.rootOf(reader.instance)) catch |err| {
            self.promise = js.fromEngineError(err);
            return null;
        };
        self.promise = js.adopt(reader.instance.ctx, made.promise);
        return .{ .of = self.of, .promise = made.held };
    }
};

/// A method's request that waits: the promise its call returned, kept by one
/// hold that the reader traces (engine.HeldPromise) - no record, no capability,
/// no root. A read nothing will ever answer goes with its reader, and roots
/// neither its stream nor its realm.
const Waiting = struct {
    of: js.ResultOf,
    promise: engine.HeldPromise,

    fn settle(self: Waiting, reader: *Reader, value: runtime.JSValue, done: bool) void {
        self.of.resolve(reader.realm(), self.promise, value, done);
    }

    fn refuse(self: Waiting, reader: *Reader, e: Value) void {
        engine.rejectHeldPromise(reader.instance.ctx, self.promise, e.value) catch {};
    }
};

/// Requests that have left a reader's queue and have yet to settle, on the
/// frame of steps that allocate or run script before they do. The reader goes
/// on tracing them - a hold no trace reached is emptied by the next full
/// collection though script has its promise - and is kept until the frame ends:
/// that script may let go of the reader.
const Settling = struct {
    reads: []const ReadRequest = &.{},
    reads_into: []const ReadIntoRequest = &.{},
    outer: ?*Settling = null,
    hold: js.Hold = undefined,

    fn begin(self: *Settling, reader: *Reader) error{OutOfMemory}!void {
        self.hold = try js.Hold.take(reader.instance);
        self.outer = reader.settling;
        reader.settling = self;
    }

    fn end(self: *Settling, reader: *Reader) void {
        reader.settling = self.outer;
        self.hold.give();
    }

    /// Those still to settle. Never one whose steps run: its hold is over.
    fn set(self: *Settling, comptime Request: type, requests: []const Request) void {
        if (Request == ReadRequest) self.reads = requests else self.reads_into = requests;
    }

    fn trace(self: *const Settling, tracer: *engine.Tracer) void {
        for (self.reads) |request| request.trace(tracer);
        for (self.reads_into) |request| request.trace(tracer);
    }
};

/// A reader's queue of requests. Few readers have one that reads into a buffer.
fn Requests(comptime Request: type) type {
    return if (Request == ReadRequest) streams_queue.FifoWithRoom(Request) else streams_queue.Fifo(Request);
}

/// Take every request out of `queue`, `reader`'s, then run their close steps,
/// or their error steps given `e`, in its order.
fn settleAll(comptime Request: type, reader: *Reader, queue: *Requests(Request), realm: Realm, e: ?Value) void {
    var requests = queue.*;
    queue.* = .empty;
    const allocator = reader.allocator;
    defer requests.deinit(allocator);
    const all = requests.items();
    var settling: Settling = .{};
    // One alone leaves none to keep, and its steps may let go of the reader.
    const several = all.len > 1;
    if (several) settling.begin(reader) catch {
        for (all) |request| request.drop();
        return;
    };
    defer if (several) settling.end(reader);
    for (all, 1..) |request, next| {
        if (several) settling.set(Request, all[next..]);
        if (e) |reason| request.errorSteps(reader, realm, reason) else request.closeSteps(reader, realm, null);
    }
}

pub const ReaderKind = enum { default, byob };

/// § 4.3.2 / 4.4.2 / 4.5.2 reader internal slots, for both reader classes.
pub const Reader = struct {
    /// Kept in the object's own State (runtime.OwnState).
    pub const embedded_in_state = true;
    pub const traced_fields = js.fieldsOf(&.{js.slot.stream});

    allocator: std.mem.Allocator,
    /// The reader these are the slots of.
    instance: *runtime.Instance,
    kind: ReaderKind,
    stream: ?*runtime.Instance = null,
    /// The stream this is a part of, [[stream]] or no more, for a reader that
    /// an algorithm took for itself; null for script's. And the next such
    /// (`Stream.own_readers`).
    part_of: ?*runtime.Instance = null,
    next_own: ?*runtime.Instance = null,
    closed_promise: js.LazyPromise,
    released: js.LazyPromise.Released = .{ .of = .reader },
    read_requests: Requests(ReadRequest) = .empty,
    read_into_requests: Requests(ReadIntoRequest) = .empty,
    /// Requests out of either queue that have yet to settle, on the frames that
    /// settle them.
    settling: ?*Settling = null,
    /// The algorithm that took this reader for itself, one that keeps
    /// something: a body's full read (webidl/impls/fetch_body.zig).
    algorithm: ?*const js.AlgorithmTrace = null,

    pub fn deinit(self: *Reader) void {
        for (self.read_requests.items()) |request| request.drop();
        self.read_requests.deinit(self.allocator);
        for (self.read_into_requests.items()) |request| request.drop();
        self.read_into_requests.deinit(self.allocator);
        self.closed_promise.deinit();
        self.released.release();
    }

    /// runtime.VTable.ends_plainly: nobody waits for it, and script never had its promise.
    pub fn endsPlainly(state: anytype) bool {
        comptime runtime.endKnowsFields(Reader, &.{ "allocator", "instance", "kind", "stream", "part_of", "next_own", "closed_promise", "released", "read_requests", "read_into_requests", "settling", "algorithm" });
        const self: *const Reader = &state._embedded;
        return self.isPlain();
    }

    fn isPlain(self: *const Reader) bool {
        return self.read_requests.len() == 0 and self.read_into_requests.len() == 0 and self.settling == null and self.released.made == null and self.closed_promise.holdsNothing();
    }

    /// The room of its queues.
    pub fn letGo(state: anytype) void {
        const self: *Reader = &state._embedded;
        self.letRoomGo();
    }

    fn letRoomGo(self: *Reader) void {
        self.read_requests.deinit(self.allocator);
        self.read_into_requests.deinit(self.allocator);
    }

    /// VTable.root_of.
    pub fn rootOf(instance: *runtime.Instance) *runtime.Instance {
        const self = readerOf(instance) orelse return instance;
        return runtime.lifetime.rootOf(self.part_of orelse return instance);
    }

    /// The realm of the reader and of the promises its methods return.
    fn realm(self: *const Reader) Realm {
        return .{ .ctx = self.instance.ctx };
    }

    /// VTable.trace_held_nodes (runtime.lifetime.heldNodesOf): the pending
    /// promises the reader keeps - [[closedPromise]] and its waiting reads' -
    /// and what the first is rejected with, traced, never roots (Blink:
    /// ReadableStreamGenericReader::Trace visits closed_resolver_,
    /// ReadableStreamDefaultReader::Trace and ReadableStreamBYOBReader::Trace
    /// their read requests, each tracing its resolver; lane leak2).
    pub fn traceHeldNodes(instance: *runtime.Instance, tracer: *engine.Tracer) void {
        const self = readerOf(instance) orelse return;
        self.closed_promise.trace(tracer);
        self.released.trace(tracer);
        for (self.read_requests.items()) |request| request.trace(tracer);
        for (self.read_into_requests.items()) |request| request.trace(tracer);
        var settling = self.settling;
        while (settling) |frame| : (settling = frame.outer) frame.trace(tracer);
        if (self.algorithm) |algorithm| algorithm.trace(algorithm, tracer);
    }
};

/// The underlying source's algorithms (§ 4.6.2 [[pullAlgorithm]] etc.):
/// author callbacks or engine-provided ones.
pub const Source = struct {
    ctx: ?*anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        /// startAlgorithm; a throw is the setup's abrupt completion. Both arms owned.
        start: *const fn (ctx: ?*anyopaque, realm: Realm, controller: *runtime.Instance) js.Error!js.Started,
        /// pullAlgorithm: the promise it returns (`Realm.reactToPromised`).
        pull: *const fn (ctx: ?*anyopaque, realm: Realm, controller: *runtime.Instance) js.Error!js.Promised,
        /// cancelAlgorithm: an owned promise.
        cancel: *const fn (ctx: ?*anyopaque, realm: Realm, controller: *runtime.Instance, reason: Value) js.Error!Value,
        deinit: *const fn (ctx: ?*anyopaque, allocator: std.mem.Allocator) void,
        /// The controller takes the algorithms over: it traces what they close
        /// over (js.slot.source; the dictionary's values, `UnderlyingSource`),
        /// so they live as long as it does and no longer than that. Null for algorithms that close over nothing
        /// script can reach.
        /// Fails when the controller could not keep what the source's
        /// algorithms run on (lane traceerr1): the setup fails.
        attach: ?*const fn (ctx: ?*anyopaque, controller: *runtime.Instance) error{OutOfMemory}!void = null,
        /// The controller's traceHeldNodes, while it has the algorithms:
        /// what they close over that the engine keeps traced from the
        /// controller (the dictionary's values, js.AlgorithmValues;
        /// ReadableStream.from's iterator record,
        /// engine.keepIteratorRecordTraced). In the collection's atomic
        /// pause. Null for algorithms that keep nothing so.
        trace: ?*const fn (ctx: ?*anyopaque, tracer: *engine.Tracer) void = null,
    };

    /// Script's own underlying source, when that is what this is.
    fn scripts(self: Source) ?*UnderlyingSource {
        return if (self.vtable == &UnderlyingSource.vtable) @ptrCast(@alignCast(self.ctx.?)) else null;
    }

    /// The source as its controller has it, script's own moved into `script`,
    /// a part of the controller.
    fn keptIn(self: Source, script: *UnderlyingSource) Source {
        const given = self.scripts() orelse return self;
        script.* = given.*;
        given.* = .{};
        return script.algorithms();
    }
};

/// § 8.1 value-with-size: a chunk in a default controller's [[queue]],
/// traced from the controller (js.TracedValue; `DefaultController.
/// traceHeldNodes`) - never held strongly.
pub const QueueItem = struct { value: js.TracedValue, size: f64 };

/// § 4.6.2 ReadableStreamDefaultController internal slots.
pub const DefaultController = struct {
    /// Kept in the object's own State (runtime.OwnState).
    pub const embedded_in_state = true;
    pub const traced_fields = js.fieldsOf(&.{js.slot.stream});

    allocator: std.mem.Allocator,
    /// The controller these are the slots of.
    instance: *runtime.Instance,
    /// Whose part this is; once script has this, an edge (js.slot.stream) keeps
    /// it.
    stream: *runtime.Instance,
    /// [[pullAlgorithm]] and [[cancelAlgorithm]]; null once cleared.
    source: ?Source,
    /// What `source` runs with when it is script's own.
    script: UnderlyingSource = .{},
    size_algorithm: sw.SizeAlgorithm = .one,
    strategy_hwm: f64,
    /// The hold of a pull's queued steps, whose promise was resolved with
    /// undefined (js.ReactionHold): given back by ClearAlgorithms if they have
    /// not run yet - they do nothing a closed, errored or canceled stream
    /// shows. (A promise script returned keeps the controller itself.) Before
    /// the first pull it is the start step's (`startKeeper`): no pull is made
    /// until that has run.
    pull_reaction: ?*js.ReactionHold = null,
    /// [[queue]]: each chunk traced from this controller (`traceHeldNodes`),
    /// as Blink's controller traces its QueueWithSizes (lane leak2).
    queue: streams_queue.FifoWithRoom(QueueItem) = .empty,
    queue_total_size: f64 = 0,
    started: bool = false,
    close_requested: bool = false,
    pull_again: bool = false,
    pulling: bool = false,
    /// The chunks [[PullSteps]] has dequeued and has yet to hand to their
    /// read request - its pull runs script between the two - a stack of the
    /// steps' own frames, newest first, traced as the queue is (`Dequeued`).
    dequeued: ?*Dequeued = null,

    pub fn deinit(self: *DefaultController) void {
        defaultClearAlgorithms(self);
        defaultResetQueue(self);
        self.queue.deinit(self.allocator);
    }

    /// runtime.VTable.ends_plainly: its algorithms are cleared, as those of a stream that has closed or failed are, and all chunks taken.
    pub fn endsPlainly(state: anytype) bool {
        comptime runtime.endKnowsFields(DefaultController, &.{ "allocator", "instance", "stream", "source", "script", "size_algorithm", "strategy_hwm", "pull_reaction", "queue", "queue_total_size", "started", "close_requested", "pull_again", "pulling", "dequeued" });
        const self: *const DefaultController = &state._embedded;
        return self.isPlain();
    }

    fn isPlain(self: *const DefaultController) bool {
        return self.source == null and self.size_algorithm.size == .absent and self.pull_reaction == null and self.queue.len() == 0 and self.dequeued == null;
    }

    pub fn letGo(state: anytype) void {
        const self: *DefaultController = &state._embedded;
        self.queue.deinit(self.allocator);
    }

    /// VTable.root_of.
    pub fn rootOf(instance: *runtime.Instance) *runtime.Instance {
        const self = defaultControllerOf(instance) orelse return instance;
        return runtime.lifetime.rootOf(self.stream);
    }

    /// VTable.trace_held_nodes (runtime.lifetime.heldNodesOf), and for its stream
    /// while it is a part of that: the chunks in [[queue]] (Blink:
    /// ReadableStreamDefaultController::Trace visits queue_,
    /// QueueWithSizes::ValueSizePair::Trace its value_ - chromium
    /// third_party/blink/renderer/core/streams/queue_with_sizes.cc).
    pub fn traceHeldNodes(instance: *runtime.Instance, tracer: *engine.Tracer) void {
        const self = defaultControllerOf(instance) orelse return;
        for (self.queue.items()) |item| item.value.trace(tracer);
        var dequeued = self.dequeued;
        while (dequeued) |d| : (dequeued = d.next) d.value.trace(tracer);
        if (self.source) |source| if (source.vtable.trace) |trace| trace(source.ctx, tracer);
        self.size_algorithm.trace(tracer);
    }
};

/// A chunk [[PullSteps]] took out of [[queue]] (DequeueValue, step 2.1),
/// kept traced from its controller - on a frame of the steps' own stack,
/// linked from `DefaultController.dequeued` - until step 2.4 hands it to the
/// read request: the pull of step 2.3 runs script in between, which can
/// collect, and a chunk out of the queue would be traced by nothing (lesson
/// architecture-a-traced-hold-no-trace-reaches-is-emptied-though-script-
/// holds-its-value). A strong hold for those steps instead cost a handle
/// made and ended per chunk read (lane leak2's cost pair:
/// streams.enqueue-read +5.4% instructions). Nested steps (a pull that
/// reads) push and pop in turn.
pub const Dequeued = struct {
    value: js.TracedValue,
    next: ?*Dequeued,
};

pub const ReaderType = enum { default, byob, none };

/// A byte controller's ArrayBuffer - a pull-into descriptor's, a queue
/// entry's: traced from the controller while it is in the controller's lists
/// (Blink: ReadableByteStreamController::Trace visits pending_pull_intos_ and
/// queue_, PullIntoDescriptor::Trace and QueueEntry::Trace their buffer -
/// core/streams/readable_byte_stream_controller.cc), held strongly once taken
/// out of them for the steps that consume it.
///
/// Held strongly in the lists, a buffer kept its realm - for a BYOB read the
/// reader's, whose view's buffer was transferred - for as long as the
/// controller lived, and the controller lived while anything of that realm
/// reached its stream: an opener's module scope reading a popup's byte stream
/// kept both realms (lane rc10: streams/readable-byte-streams/crashtests/
/// from-cross-realm.html, (Global handles) -> ArrayBuffer in a heap
/// snapshot). A descriptor or entry out of the lists is traced by nothing,
/// so it holds its buffer strongly until it is consumed: a full collection
/// while the steps run would otherwise empty the hold.
pub const BufferRef = union(enum) {
    /// OWNED: a strong hold.
    strong: Value,
    /// OWNED: traced from the controller (ByteController.traceHeldNodes).
    traced: Traced,

    pub const Traced = struct { hold: engine.TracedValueHold, realm: runtime.Context };

    /// The buffer, BORROWED while this lives.
    pub fn get(self: BufferRef) Value {
        return switch (self) {
            .strong => |v| v,
            .traced => |t| .{ .value = t.hold.value(), .realm = t.realm },
        };
    }

    pub fn release(self: BufferRef) void {
        switch (self) {
            .strong => |v| js.dispose(v),
            .traced => |t| t.hold.release(),
        }
    }

    /// Into the controller `owner`'s lists: traced from it. Out of memory, it
    /// stays a strong hold - a root, as it always was.
    fn toTraced(self: *BufferRef, owner: *runtime.Instance) void {
        const v = switch (self.*) {
            .strong => |v| v,
            .traced => return,
        };
        const hold = engine.keepValueTracedFor(runtime.lifetime.rootOf(owner), v.realm, v.value) catch return;
        js.dispose(v);
        self.* = .{ .traced = .{ .hold = hold, .realm = v.realm } };
    }

    /// Out of the lists: a strong hold of its own. Out of memory, it stays
    /// traced.
    fn toStrong(self: *BufferRef) void {
        const t = switch (self.*) {
            .traced => |t| t,
            .strong => return,
        };
        const held = js.clone(.{ .value = t.hold.value(), .realm = t.realm }) catch return;
        t.hold.release();
        self.* = .{ .strong = held };
    }

    fn trace(self: BufferRef, tracer: *engine.Tracer) void {
        switch (self) {
            .strong => {},
            .traced => |t| t.hold.trace(tracer),
        }
    }

    /// Release this buffer and hold `moved` (OWNED) in its place, as it was
    /// held: traced from `owner` when it was traced.
    fn replace(self: *BufferRef, owner: *runtime.Instance, moved: Value) void {
        const was_traced = self.* == .traced;
        self.release();
        self.* = .{ .strong = moved };
        if (was_traced) self.toTraced(owner);
    }
};

/// § 4.7.2 pull-into descriptor.
pub const PullInto = struct {
    /// Its ArrayBuffer (`BufferRef`).
    buffer: BufferRef,
    buffer_byte_length: usize,
    byte_offset: usize,
    byte_length: usize,
    bytes_filled: usize,
    minimum_fill: usize,
    element_size: usize,
    view_kind: ViewKind,
    reader_type: ReaderType,
};

/// § 4.7.2 readable byte stream queue entry.
pub const ByteEntry = struct {
    /// Its ArrayBuffer (`BufferRef`).
    buffer: BufferRef,
    byte_offset: usize,
    byte_length: usize,
};

/// § 4.7.2 ReadableByteStreamController internal slots.
pub const ByteController = struct {
    /// Kept in the object's own State (runtime.OwnState).
    pub const embedded_in_state = true;
    pub const traced_fields = js.fieldsOf(&.{ js.slot.stream, js.slot.byob_request });

    allocator: std.mem.Allocator,
    /// The controller these are the slots of (see DefaultController).
    instance: *runtime.Instance,
    /// As DefaultController's.
    stream: *runtime.Instance,
    /// As DefaultController's.
    source: ?Source,
    script: UnderlyingSource = .{},
    strategy_hwm: f64,
    /// As DefaultController's.
    pull_reaction: ?*js.ReactionHold = null,
    queue: streams_queue.FifoWithRoom(ByteEntry) = .empty,
    queue_total_size: usize = 0,
    started: bool = false,
    close_requested: bool = false,
    pull_again: bool = false,
    pulling: bool = false,
    auto_allocate_chunk_size: ?u64 = null,
    /// [[byobRequest]]: a part of the controller (js.give) until script is given it. Invalidated, one that script has goes its own way.
    byob_request: ?*runtime.Instance = null,
    byob_request_given: bool = false,
    pending_pull_intos: streams_queue.Fifo(PullInto) = .empty,

    pub fn deinit(self: *ByteController) void {
        byteClearAlgorithms(self);
        byteResetQueue(self);
        self.queue.deinit(self.allocator);
        for (self.pending_pull_intos.items()) |p| p.buffer.release();
        self.pending_pull_intos.deinit(self.allocator);
        if (self.ownRequest()) |request| js.endPart(request);
    }

    /// [[byobRequest]], while it is a part of the controller.
    fn ownRequest(self: *const ByteController) ?*runtime.Instance {
        return if (self.byob_request_given) null else self.byob_request;
    }

    /// runtime.VTable.ends_plainly, as DefaultController's.
    pub fn endsPlainly(state: anytype) bool {
        comptime runtime.endKnowsFields(ByteController, &.{ "allocator", "instance", "stream", "source", "script", "strategy_hwm", "pull_reaction", "queue", "queue_total_size", "started", "close_requested", "pull_again", "pulling", "auto_allocate_chunk_size", "byob_request", "byob_request_given", "pending_pull_intos" });
        const self: *const ByteController = &state._embedded;
        return self.isPlain();
    }

    fn isPlain(self: *const ByteController) bool {
        return self.source == null and self.ownRequest() == null and self.pull_reaction == null and self.queue.len() == 0 and self.pending_pull_intos.len() == 0;
    }

    pub fn letGo(state: anytype) void {
        const self: *ByteController = &state._embedded;
        self.letRoomGo();
    }

    fn letRoomGo(self: *ByteController) void {
        self.queue.deinit(self.allocator);
        self.pending_pull_intos.deinit(self.allocator);
    }

    /// VTable.root_of.
    pub fn rootOf(instance: *runtime.Instance) *runtime.Instance {
        const self = byteControllerOf(instance) orelse return instance;
        return runtime.lifetime.rootOf(self.stream);
    }

    /// VTable.trace_held_nodes (runtime.lifetime.heldNodesOf), and for its
    /// stream while it is a part of that: the buffers in the controller's
    /// lists, and what its algorithms run with.
    pub fn traceHeldNodes(instance: *runtime.Instance, tracer: *engine.Tracer) void {
        const self = byteControllerOf(instance) orelse return;
        for (self.pending_pull_intos.items()) |p| p.buffer.trace(tracer);
        if (self.ownRequest()) |request| ByobRequest.traceHeldNodes(request, tracer);
        for (self.queue.items()) |entry| entry.buffer.trace(tracer);
        if (self.source) |source| if (source.vtable.trace) |trace| trace(source.ctx, tracer);
    }

    /// Append `descriptor` to [[pendingPullIntos]]; its buffer is traced
    /// from the controller from then on. On failure it stays the caller's.
    fn appendPullInto(self: *ByteController, descriptor: PullInto) error{OutOfMemory}!void {
        try self.pending_pull_intos.append(self.allocator, descriptor);
        self.pending_pull_intos.items()[self.pending_pull_intos.len() - 1].buffer.toTraced(self.instance);
    }

    /// Append `entry` to [[queue]], as `appendPullInto`.
    fn appendEntry(self: *ByteController, entry: ByteEntry) error{OutOfMemory}!void {
        try self.queue.append(self.allocator, entry);
        self.queue.items()[self.queue.len() - 1].buffer.toTraced(self.instance);
    }

    /// Remove [[queue]]'s first entry, its buffer held strongly by the caller.
    fn shiftEntry(self: *ByteController) ByteEntry {
        var entry = self.queue.popFront();
        entry.buffer.toStrong();
        return entry;
    }
};

/// § 4.8.2 ReadableStreamBYOBRequest internal slots.
pub const ByobRequest = struct {
    /// Kept in the object's own State (runtime.OwnState).
    pub const embedded_in_state = true;
    pub const traced_fields = js.fieldsOf(&.{js.slot.controller});

    allocator: std.mem.Allocator,
    /// The ReadableStreamBYOBRequest these are the slots of.
    instance: *runtime.Instance,
    controller: ?*runtime.Instance = null,
    /// [[view]] (`viewOf`), never held strongly - the view of a pull-into
    /// descriptor's buffer, an ArrayBuffer of the reader's realm, kept that
    /// realm for as long as the request lived (lane rc10: streams/
    /// readable-byte-streams/crashtests/from-cross-realm.html). Null once
    /// invalidated.
    view: ?js.TracedValue = null,

    pub fn deinit(self: *ByobRequest) void {
        self.clearView();
    }

    fn clearView(self: *ByobRequest) void {
        const view = self.view orelse return;
        self.view = null;
        view.release();
    }

    /// VTable.root_of.
    pub fn rootOf(instance: *runtime.Instance) *runtime.Instance {
        const self = byobRequestOf(instance) orelse return instance;
        return runtime.lifetime.rootOf(self.controller orelse return instance);
    }

    /// VTable.trace_held_nodes (runtime.lifetime.heldNodesOf): [[view]] (Blink: ReadableStreamBYOBRequest::Trace visits view_).
    pub fn traceHeldNodes(instance: *runtime.Instance, tracer: *engine.Tracer) void {
        const self = byobRequestOf(instance) orelse return;
        if (self.view) |view| view.trace(tracer);
    }
};

/// request.[[view]], OWNED (dispose it); null once the request is
/// invalidated, or its view could not be read (its agent gone).
pub fn viewOf(request: *const ByobRequest) ?Value {
    const view = request.view orelse return null;
    if (view.hold.isEmpty()) return null;
    return view.holdStrongly() catch null;
}

// ============================================================================
// Slot access (brand-checked)
// ============================================================================

/// Each object's internal slots are kept in its own State (runtime.OwnState,
/// `embedded_in_state`), as Blink's are members of the object: a stream, its
/// controller and its reader were three allocations more, made and ended with
/// them (lane str652, GitHub #652).
pub const stream_slots = runtime.OwnState(interfaces.ReadableStream.State, Stream);
pub const default_reader_slots = runtime.OwnState(interfaces.ReadableStreamDefaultReader.State, Reader);
pub const byob_reader_slots = runtime.OwnState(interfaces.ReadableStreamBYOBReader.State, Reader);
pub const default_controller_slots = runtime.OwnState(interfaces.ReadableStreamDefaultController.State, DefaultController);
pub const byte_controller_slots = runtime.OwnState(interfaces.ReadableByteStreamController.State, ByteController);
pub const byob_request_slots = runtime.OwnState(interfaces.ReadableStreamBYOBRequest.State, ByobRequest);

pub fn streamOf(instance: *runtime.Instance) ?*Stream {
    return stream_slots.get(instance);
}

pub fn readerOf(instance: *runtime.Instance) ?*Reader {
    return default_reader_slots.get(instance) orelse byob_reader_slots.get(instance);
}

pub fn defaultControllerOf(instance: *runtime.Instance) ?*DefaultController {
    return default_controller_slots.get(instance);
}

pub fn byteControllerOf(instance: *runtime.Instance) ?*ByteController {
    return byte_controller_slots.get(instance);
}

pub fn byobRequestOf(instance: *runtime.Instance) ?*ByobRequest {
    return byob_request_slots.get(instance);
}

fn streamSlots(instance: *runtime.Instance) *Stream {
    return streamOf(instance).?;
}

fn readerSlots(instance: *runtime.Instance) *Reader {
    return readerOf(instance).?;
}

// ============================================================================
// Underlying source from an author object
// (§ 4.9.4 SetUpReadableStreamDefaultControllerFromUnderlyingSource steps 2-7,
//  § 4.9.5 SetUpReadableByteStreamControllerFromUnderlyingSource steps 2-8)
// ============================================================================

/// The algorithms of the UnderlyingSource dictionary (§ 4.2.3), and the object
/// itself as the callbacks' "callback this value".
///
/// Made by the constructor (`convertUnderlyingSource`) and moved into the
/// controller's own State when that is made (`Source.keptIn`). The controller
/// traces them from the end of its start step on (`attach`), until
/// ClearAlgorithms; `start` runs once, before that, and is never traced.
pub const UnderlyingSource = struct {
    values: js.AlgorithmValues(Member) = .{},

    pub const Member = enum { this, start, pull, cancel };

    /// Its algorithms, for the controller that is made with them.
    pub fn algorithms(self: *UnderlyingSource) Source {
        return .{ .ctx = self, .vtable = &vtable };
    }

    fn attachErased(ctx: ?*anyopaque, controller: *runtime.Instance) error{OutOfMemory}!void {
        const self: *UnderlyingSource = @ptrCast(@alignCast(ctx.?));
        // start has run: nothing keeps it.
        self.values.drop(.start);
        // `this` only for the calls that use it.
        if (!self.values.has(.pull) and !self.values.has(.cancel)) self.values.drop(.this);
        try self.values.keepTraced(controller);
    }

    fn traceErased(ctx: ?*anyopaque, tracer: *engine.Tracer) void {
        const self: *UnderlyingSource = @ptrCast(@alignCast(ctx.?));
        self.values.trace(tracer);
    }

    fn deinitErased(ctx: ?*anyopaque, _: std.mem.Allocator) void {
        const self: *UnderlyingSource = @ptrCast(@alignCast(ctx.?));
        self.values.release();
    }

    /// The controller as the callbacks' argument.
    fn controllerArgument(controller: *runtime.Instance) typedefs.ReadableStreamController {
        return if (controller.stateAs(interfaces.ReadableByteStreamController.State) != null)
            .{ .readable_byte_stream_controller = controller }
        else
            .{ .readable_stream_default_controller = controller };
    }

    /// Runs before `attach`: the dictionary's own values, borrowed.
    fn startErased(ctx: ?*anyopaque, realm: Realm, controller: *runtime.Instance) js.Error!js.Started {
        const self: *UnderlyingSource = @ptrCast(@alignCast(ctx.?));
        // An algorithm that returns undefined, unless start exists: invoke it
        // with « controller » and callback this value underlyingSource.
        const start_fn = self.values.get(realm, .start) orelse return .{ .normal = try realm.undefinedValue() };
        return .of(try realm.invokeAny(callbacks.call.UnderlyingSourceStartCallback, start_fn, self.values.get(realm, .this), .{ .controller = controllerArgument(try giveController(controller)) }));
    }

    fn pullErased(ctx: ?*anyopaque, realm: Realm, controller: *runtime.Instance) js.Error!js.Promised {
        const self: *UnderlyingSource = @ptrCast(@alignCast(ctx.?));
        const pull_fn = self.values.get(realm, .pull) orelse return .resolved;
        return realm.invokeAlgorithm(callbacks.call.UnderlyingSourcePullCallback, pull_fn, self.values.get(realm, .this), .{ .controller = controllerArgument(try giveController(controller)) });
    }

    fn cancelErased(ctx: ?*anyopaque, realm: Realm, controller: *runtime.Instance, reason: Value) js.Error!Value {
        _ = controller;
        const self: *UnderlyingSource = @ptrCast(@alignCast(ctx.?));
        const cancel_fn = self.values.get(realm, .cancel) orelse return realm.promiseResolvedWithUndefined();
        const cb = realm.callbackOf(cancel_fn);
        const promise = callbacks.call.UnderlyingSourceCancelCallback.invoke(realm.ctx, &cb, Realm.thisOf(self.values.get(realm, .this)), .{ .reason = .passed(reason.value) }) catch |err|
            return js.fromEngineError(err);
        return realm.adoptOwned(promise);
    }

    const vtable = Source.VTable{
        .start = startErased,
        .pull = pullErased,
        .cancel = cancelErased,
        .deinit = deinitErased,
        .attach = attachErased,
        .trace = traceErased,
    };
};

/// What § 4.2.4's constructor uses of the UnderlyingSource dictionary.
pub const UnderlyingSourceDict = struct {
    source: UnderlyingSource = .{},
    /// type is "bytes".
    bytes: bool = false,
    auto_allocate_chunk_size: ?u64 = null,
};

/// § 4.2.4 constructor step 2: `underlyingSource` converted to an IDL value of
/// type UnderlyingSource. `object`, which is the algorithms' callback this
/// value, is BORROWED until the controller has taken them over; null converts
/// as an object with no member. The caller releases `source`'s values if it
/// makes no controller with them.
pub fn convertUnderlyingSource(realm: Realm, allocator: std.mem.Allocator, object: ?Value) js.Error!UnderlyingSourceDict {
    const given = object orelse return .{};
    var converted = engine.convertFromJS(dictionaries.UnderlyingSource, realm.ctx, given.value, allocator) catch |err| return js.fromEngineError(err);
    defer converted.release(allocator);
    const dict = &converted.value;
    return .{
        .source = .{ .values = .{ .given = .init(.{
            .this = .lend(given.value),
            .start = .take(&dict.start),
            .pull = .take(&dict.pull),
            .cancel = .take(&dict.cancel),
        }) } },
        // ReadableStreamType's one value is "bytes".
        .bytes = dict.type != null,
        .auto_allocate_chunk_size = dict.autoAllocateChunkSize,
    };
}

fn throwTypeError(realm: Realm, message: []const u8) js.Error {
    const err = realm.typeError(message) catch |e| return e;
    defer js.dispose(err);
    return realm.throwValue(err);
}

// ============================================================================
// Queue-with-sizes (§ 8.1) for the default controller
// ============================================================================

fn defaultResetQueue(c: *DefaultController) void {
    for (c.queue.items()) |item| item.value.release();
    c.queue.clearRetainingCapacity();
    c.queue_total_size = 0;
}

fn byteResetQueue(c: *ByteController) void {
    for (c.queue.items()) |entry| entry.buffer.release();
    c.queue.clearRetainingCapacity();
    c.queue_total_size = 0;
}

// ============================================================================
// § 4.9.1 Working with readable streams
// ============================================================================

/// InitializeReadableStream(stream) on a new instance.
pub fn newStream(ctx: runtime.Context) !*runtime.Instance {
    const instance = try interfaces.ReadableStream.init(ctx.allocator, ctx);
    errdefer runtime.Instance.deinit(instance);
    const slots = try stream_slots.create(instance);
    // Steps 1-3: readable, no reader, no stored error, not disturbed.
    slots.* = .{ .allocator = ctx.allocator, .instance = instance };
    return instance;
}

/// IsReadableStreamLocked(stream)
pub fn isLocked(stream: *const Stream) bool {
    return stream.reader != null;
}

/// AcquireReadableStreamDefaultReader(stream)
pub fn acquireDefaultReader(stream_instance: *runtime.Instance) !*runtime.Instance {
    const reader = try newReader(stream_instance.ctx, .default);
    errdefer runtime.Instance.deinit(reader);
    try setUpDefaultReader(reader, stream_instance);
    return reader;
}

/// AcquireReadableStreamBYOBReader(stream)
pub fn acquireByobReader(stream_instance: *runtime.Instance) !*runtime.Instance {
    const reader = try newReader(stream_instance.ctx, .byob);
    errdefer runtime.Instance.deinit(reader);
    try setUpByobReader(reader, stream_instance);
    return reader;
}

/// AcquireReadableStreamDefaultReader(stream) or AcquireReadableStreamBYOBReader(stream) for an algorithm that keeps the reader to itself - a
/// pipe, a tee, a body's read, an asynchronous iterator: a part of the stream (js.give), which script never has. Those before it that are
/// released go here, and the others with the stream: the steps that released one may still be on the stack, and use it (a read request's, which
/// an iterator's next() has).
pub fn acquireReaderFor(stream_instance: *runtime.Instance, kind: ReaderKind) !*runtime.Instance {
    const stream = streamSlots(stream_instance);
    if (refusesReader(stream, kind)) return error.TypeError;
    const reader = try newReader(stream_instance.ctx, kind);
    var last = &stream.own_readers;
    while (last.*) |spent| {
        const slots = readerSlots(spent);
        if (slots.stream == null and slots.settling == null) {
            last.* = slots.next_own;
            js.endPart(spent);
        } else last = &slots.next_own;
    }
    const slots = readerSlots(reader);
    slots.part_of = stream_instance;
    slots.next_own = stream.own_readers;
    stream.own_readers = reader;
    stream.partsChanged();
    linkReader(reader, stream_instance);
    return reader;
}

/// Lock an untouched byte stream for good and let its source go: for a
/// native owner that takes back what the source would have enqueued (Fetch
/// "clone a body", fetch_body.takeBackStream). Null, and nothing changed,
/// when the stream has a chunk queued or is no byte stream: what is queued is
/// the stream's alone. `taking` runs on the source (null for a closed stream,
/// which has none) before it goes. The stream keeps its reader, which nobody
/// else reaches, so it stays locked.
pub fn retireByteStream(stream_instance: *runtime.Instance, context: anytype, comptime taking: fn (@TypeOf(context), ?Source) void) !?void {
    const c = byteControllerOf(streamSlots(stream_instance).controller orelse return null) orelse return null;
    if (c.queue.len() > 0) return null;
    _ = try acquireReaderFor(stream_instance, .default);
    taking(context, c.source);
    byteClearAlgorithms(c);
}

pub fn newReader(ctx: runtime.Context, kind: ReaderKind) !*runtime.Instance {
    const instance = switch (kind) {
        .default => try interfaces.ReadableStreamDefaultReader.init(ctx.allocator, ctx),
        .byob => try interfaces.ReadableStreamBYOBReader.init(ctx.allocator, ctx),
    };
    errdefer runtime.Instance.deinit(instance);
    const slots = switch (kind) {
        .default => try default_reader_slots.create(instance),
        .byob => try byob_reader_slots.create(instance),
    };
    slots.* = .{ .allocator = ctx.allocator, .instance = instance, .kind = kind, .closed_promise = .init(instance) };
    return instance;
}

/// CreateReadableStream(startAlgorithm, pullAlgorithm, cancelAlgorithm,
/// highWaterMark, sizeAlgorithm). Wrapped before it is returned, so the
/// wrapper cache owns it like one script made - but for one that is a side of
/// `side_of`, a TransformStream, which is a part of that (js.give).
///
/// `source` is this call's, failure included - every caller leaves it to it:
/// the controller owns it once it exists (ClearAlgorithms or its teardown
/// releases it), and it is released here if it never does. A stream that is not
/// wrapped when a step fails - a wrap that failed (template_registry.
/// wrapInstanceAsV8Object) - is freed here, since nothing else will, and its
/// controller with it; one that is wrapped is the wrapper cache's.
pub fn createReadableStream(realm: Realm, ctx: runtime.Context, source: Source, hwm: f64, size: sw.SizeAlgorithm, side_of: ?*runtime.Instance) !*runtime.Instance {
    var owns_algorithms = true;
    errdefer if (owns_algorithms) {
        source.vtable.deinit(source.ctx, ctx.allocator);
    };
    // Steps 4-5: a new, initialized ReadableStream.
    const stream_instance = try newStream(ctx);
    const stream_generation = runtime.SlabAllocator.generationOf(stream_instance);
    errdefer stream_instance.releaseIfUnwrapped(stream_generation);
    streamSlots(stream_instance).side_of = side_of;
    // Steps 6-7: a new controller, set up with the given algorithms (which
    // wraps the stream; its start step holds it for its maker).
    const controller = try newDefaultController(ctx, stream_instance, source, hwm, size);
    owns_algorithms = false;
    try setUpDefaultController(realm, stream_instance, controller, if (side_of == null) .algorithm else .whole);
    return stream_instance;
}

/// CreateReadableByteStream(startAlgorithm, pullAlgorithm, cancelAlgorithm).
/// Wrapped before it is returned, as createReadableStream's is.
///
/// `source` is this call's, failure included, as createReadableStream's: on
/// failure its algorithms are cleared before this returns - its deinit runs
/// once, and nothing made here keeps it - so a caller that frees itself after
/// a failed setup (fetch_body's PipeStream, Blob's BlobStream) frees it once.
/// It had no failure path: a setup that failed after its controller existed
/// (its start promise or reaction refused - a terminating agent, a realm
/// whose end is under way) left the controller holding the source its caller
/// then freed, and whoever tore the controller down later - the wrapper
/// cache, or the realm's orphan sweep for one whose wrap made no wrapper (a
/// wrap under termination answers undefined) - freed it again (lane leaks1: a
/// double free of PipeStream in FileAPI/BlobURL/cross-partition.https.html);
/// one nobody tore down leaked. What is not wrapped is freed here; what is
/// wrapped is the wrapper cache's.
pub fn createReadableByteStream(realm: Realm, ctx: runtime.Context, source: Source) !*runtime.Instance {
    var owns_algorithms = true;
    errdefer if (owns_algorithms) source.vtable.deinit(source.ctx, ctx.allocator);
    const stream_instance = try newStream(ctx);
    const stream_generation = runtime.SlabAllocator.generationOf(stream_instance);
    errdefer stream_instance.releaseIfUnwrapped(stream_generation);
    // Step 4: SetUpReadableByteStreamController(..., 0, undefined).
    const controller = try newByteController(ctx, stream_instance, source, 0, null);
    owns_algorithms = false;
    // First of the two (errdefers run last-declared first): a wrapped stream
    // outlives the failure as the wrapper cache's, and its controller must not
    // keep the source; an unwrapped one is released just after, its
    // algorithms already cleared.
    errdefer byteClearAlgorithms(byteControllerOf(controller).?);
    try setUpByteController(realm, stream_instance, controller, .algorithm);
    return stream_instance;
}

/// ReadableStreamCancel(stream, reason). Returns an owned promise.
pub fn cancel(realm: Realm, stream_instance: *runtime.Instance, reason: Value) js.Error!Value {
    const stream = streamSlots(stream_instance);
    // Step 1: Set stream.[[disturbed]] to true.
    stream.disturbed = true;
    // Step 2: closed: resolved with undefined.
    if (stream.state == .closed) return realm.promiseResolvedWithUndefined();
    // Step 3: errored: rejected with the stored error.
    if (stream.state == .errored) {
        const stored_error = storedError(stream);
        defer js.dispose(stored_error);
        return realm.promiseRejectedWith(stored_error);
    }
    // Step 4: Perform ! ReadableStreamClose(stream).
    close(realm, stream_instance);
    // Step 6: a BYOB reader's pending reads complete with undefined.
    if (stream.reader) |reader_instance| {
        const reader = readerSlots(reader_instance);
        if (reader.kind == .byob) settleAll(ReadIntoRequest, reader, &reader.read_into_requests, realm, null);
    }
    // Step 7: Let sourceCancelPromise be ! stream.[[controller]].[[CancelSteps]](reason).
    const source_cancel_promise = try cancelSteps(realm, stream.controller.?, reason);
    defer js.dispose(source_cancel_promise);
    // Step 8: "Return the result of reacting to sourceCancelPromise with a
    // fulfillment step that returns undefined."
    const result = engine.createPromiseOfUndefined(realm.ctx, source_cancel_promise.value) catch |err| return js.fromEngineError(err);
    return realm.adoptOwned(result);
}

/// ReadableStreamClose(stream)
pub fn close(realm: Realm, stream_instance: *runtime.Instance) void {
    const stream = streamSlots(stream_instance);
    // Step 1: Assert: stream.[[state]] is "readable".
    // Step 2: Set stream.[[state]] to "closed".
    stream.state = .closed;
    // Steps 3-4: nothing more without a reader.
    const reader_instance = stream.reader orelse return;
    const reader = readerSlots(reader_instance);
    // Step 5: Resolve reader.[[closedPromise]] with undefined.
    reader.closed_promise.resolve();
    // Step 6: a default reader's pending reads complete as closed.
    if (reader.kind == .default) settleAll(ReadRequest, reader, &reader.read_requests, realm, null);
}

/// ReadableStreamError(stream, e)
pub fn errorStream(realm: Realm, stream_instance: *runtime.Instance, e: Value) void {
    const stream = streamSlots(stream_instance);
    // Steps 1-2: Assert readable; set errored.
    stream.state = .errored;
    // Step 3: Set stream.[[storedError]] to e - traced from the stream. One
    // that could not be kept (out of memory) reads as undefined: a stream
    // errors once, so the slot holds no older error.
    stream.stored_error.set(stream.allocator, e) catch {};
    // Steps 4-5: nothing more without a reader.
    const reader_instance = stream.reader orelse return;
    const reader = readerSlots(reader_instance);
    // Steps 6-7: reject reader.[[closedPromise]] with e, marked handled.
    reader.closed_promise.reject(e);
    // Steps 8-9: error the pending requests.
    switch (reader.kind) {
        .default => defaultReaderErrorReadRequests(realm, reader, e),
        .byob => byobReaderErrorReadIntoRequests(realm, reader, e),
    }
}

// ============================================================================
// § 4.9.2 Interfacing with controllers
// ============================================================================

/// ReadableStreamAddReadIntoRequest(stream, readRequest)
fn addReadIntoRequest(stream: *Stream, request: ReadIntoRequest) void {
    const reader = readerSlots(stream.reader.?);
    putInQueue(ReadIntoRequest, reader, &reader.read_into_requests, request);
}

/// ReadableStreamAddReadRequest(stream, readRequest)
fn addReadRequest(stream: *Stream, request: ReadRequest) void {
    const reader = readerSlots(stream.reader.?);
    putInQueue(ReadRequest, reader, &reader.read_requests, request);
}

/// `request` goes to the end of `queue`, `reader`'s: from there its promise, if
/// a method's call returns one, is the reader's to trace. Without room for it a
/// call fails, and an algorithm's own request is dropped.
fn putInQueue(comptime Request: type, reader: *Reader, queue: *Requests(Request), request: Request) void {
    const waits = request.queued(reader) orelse return;
    queue.append(reader.allocator, waits) catch {
        waits.drop();
        if (request == .asked) {
            if (request.asked.promise) |promise| js.dispose(promise) else |_| {}
            request.asked.promise = error.OutOfMemory;
        }
    };
}

/// ReadableStreamFulfillReadIntoRequest(stream, chunk, done)
fn fulfillReadIntoRequest(realm: Realm, stream: *Stream, chunk: Value, done: bool) void {
    const reader = readerSlots(stream.reader.?);
    // Steps 4-5: take the first request.
    if (reader.read_into_requests.len() == 0) return;
    const request = reader.read_into_requests.popFront();
    // Steps 6-7
    if (done) request.closeSteps(reader, realm, chunk) else request.chunkSteps(reader, realm, chunk);
}

/// ReadableStreamFulfillReadRequest(stream, chunk, done)
fn fulfillReadRequest(realm: Realm, stream: *Stream, chunk: Value, done: bool) void {
    const reader = readerSlots(stream.reader.?);
    if (reader.read_requests.len() == 0) return;
    const request = reader.read_requests.popFront();
    if (done) request.closeSteps(reader, realm, null) else request.chunkSteps(reader, realm, chunk);
}

/// ReadableStreamGetNumReadIntoRequests(stream)
fn getNumReadIntoRequests(stream: *const Stream) usize {
    return readerSlots(stream.reader.?).read_into_requests.len();
}

/// ReadableStreamGetNumReadRequests(stream)
fn getNumReadRequests(stream: *const Stream) usize {
    return readerSlots(stream.reader.?).read_requests.len();
}

/// ReadableStreamHasBYOBReader(stream)
fn hasByobReader(stream: *const Stream) bool {
    const reader = stream.reader orelse return false;
    return readerSlots(reader).kind == .byob;
}

/// ReadableStreamHasDefaultReader(stream)
fn hasDefaultReader(stream: *const Stream) bool {
    const reader = stream.reader orelse return false;
    return readerSlots(reader).kind == .default;
}

// ============================================================================
// § 4.9.3 Readers
// ============================================================================

/// ReadableStreamReaderGenericCancel(reader, reason). Owned promise.
pub fn readerGenericCancel(realm: Realm, reader: *Reader, reason: Value) js.Error!Value {
    // Steps 1-3: Return ! ReadableStreamCancel(stream, reason).
    return cancel(realm, reader.stream.?, reason);
}

/// ReadableStreamReaderGenericInitialize(reader, stream), for a reader that script has: each keeps the other (Blink: the stream traces reader_, the
/// reader its owner_readable_stream_).
fn readerGenericInitialize(reader_instance: *runtime.Instance, stream_instance: *runtime.Instance) js.Error!void {
    try js.traceBoth(stream_instance, js.slot.reader, reader_instance, js.slot.stream);
    linkReader(reader_instance, stream_instance);
}

/// Its steps.
fn linkReader(reader_instance: *runtime.Instance, stream_instance: *runtime.Instance) void {
    const reader = readerSlots(reader_instance);
    const stream = streamSlots(stream_instance);
    // Steps 1-2: link them.
    reader.stream = stream_instance;
    stream.reader = reader_instance;
    // Steps 3-5: the closed promise follows the stream's state.
    switch (stream.state) {
        // 3.1 A new promise: the reader has it.
        .readable => {},
        .closed => reader.closed_promise.resolve(),
        .errored => {
            const stored_error = storedError(stream);
            defer js.dispose(stored_error);
            reader.closed_promise.reject(stored_error);
        },
    }
}

/// ReadableStreamReaderGenericRelease(reader)
fn readerGenericRelease(reader_instance: *runtime.Instance) void {
    const reader = readerSlots(reader_instance);
    // Steps 1-3: Assert: stream is not undefined and stream.[[reader]] is reader.
    const stream_instance = reader.stream.?;
    const stream = streamSlots(stream_instance);
    // Step 4: readable: reject the pending closed promise.
    // Step 5: otherwise a new promise rejected with a TypeError.
    // Step 6: Set [[PromiseIsHandled]] to true.
    reader.closed_promise.rejectReleased(&reader.released);
    // Step 7: Perform ! stream.[[controller]].[[ReleaseSteps]]().
    releaseSteps(stream.controller.?);
    // Steps 8-9: unlink - and neither keeps the other any more.
    stream.reader = null;
    reader.stream = null;
    if (reader.part_of == null) js.forgetBoth(stream_instance, js.slot.reader, reader_instance, js.slot.stream);
}

/// ReadableStreamBYOBReaderErrorReadIntoRequests(reader, e)
fn byobReaderErrorReadIntoRequests(realm: Realm, reader: *Reader, e: Value) void {
    settleAll(ReadIntoRequest, reader, &reader.read_into_requests, realm, e);
}

/// ReadableStreamBYOBReaderRead(reader, view, min, readIntoRequest).
/// `view` is borrowed.
pub fn byobReaderRead(realm: Realm, reader: *Reader, view: Value, min: u64, request: ReadIntoRequest) void {
    const stream_instance = reader.stream.?;
    const stream = streamSlots(stream_instance);
    // Step 3: Set stream.[[disturbed]] to true.
    stream.disturbed = true;
    // Step 4: errored: the error steps, given the stored error.
    if (stream.state == .errored) {
        const stored_error = storedError(stream);
        defer js.dispose(stored_error);
        return request.errorSteps(reader, realm, stored_error);
    }
    // Step 5: Perform ! ReadableByteStreamControllerPullInto(controller, view, min, readIntoRequest).
    bytePullInto(realm, stream.controller.?, reader, view, min, request);
}

/// ReadableStreamBYOBReaderRelease(reader)
pub fn byobReaderRelease(realm: Realm, reader_instance: *runtime.Instance) void {
    // Step 1
    readerGenericRelease(reader_instance);
    // Steps 2-3: pending reads reject with a TypeError.
    const reader = readerSlots(reader_instance);
    if (reader.read_into_requests.len() == 0) return;
    const e = realm.typeError("Reader was released") catch return;
    defer js.dispose(e);
    byobReaderErrorReadIntoRequests(realm, reader, e);
}

/// ReadableStreamDefaultReaderErrorReadRequests(reader, e)
fn defaultReaderErrorReadRequests(realm: Realm, reader: *Reader, e: Value) void {
    settleAll(ReadRequest, reader, &reader.read_requests, realm, e);
}

/// ReadableStreamDefaultReaderRead(reader, readRequest)
pub fn defaultReaderRead(realm: Realm, reader: *Reader, request: ReadRequest) void {
    const stream_instance = reader.stream.?;
    const stream = streamSlots(stream_instance);
    // Step 3: Set stream.[[disturbed]] to true.
    stream.disturbed = true;
    switch (stream.state) {
        // Step 4
        .closed => request.closeSteps(reader, realm, null),
        // Step 5
        .errored => {
            const stored_error = storedError(stream);
            defer js.dispose(stored_error);
            request.errorSteps(reader, realm, stored_error);
        },
        // Step 6: Perform ! stream.[[controller]].[[PullSteps]](readRequest).
        .readable => pullSteps(realm, stream.controller.?, reader, request),
    }
}

/// ReadableStreamDefaultReaderRelease(reader)
pub fn defaultReaderRelease(realm: Realm, reader_instance: *runtime.Instance) void {
    // Step 1
    readerGenericRelease(reader_instance);
    // Steps 2-3: pending reads reject with a TypeError.
    const reader = readerSlots(reader_instance);
    if (reader.read_requests.len() == 0) return;
    const e = realm.typeError("Reader was released") catch return;
    defer js.dispose(e);
    defaultReaderErrorReadRequests(realm, reader, e);
}

/// Whether setting up a reader of `kind` on `stream` is a TypeError: the stream
/// is locked (SetUpReadableStreamDefaultReader step 1, SetUpReadableStreamBYOBReader
/// step 1), or a BYOB reader's is no byte stream (its step 2). A constructor
/// asks before it makes the reader.
pub fn refusesReader(stream: *const Stream, kind: ReaderKind) bool {
    if (isLocked(stream)) return true;
    return kind == .byob and byteControllerOf(stream.controller.?) == null;
}

/// SetUpReadableStreamBYOBReader(reader, stream)
pub fn setUpByobReader(reader_instance: *runtime.Instance, stream_instance: *runtime.Instance) !void {
    // Steps 1-2
    if (refusesReader(streamSlots(stream_instance), .byob)) return error.TypeError;
    // Steps 3-4
    try readerGenericInitialize(reader_instance, stream_instance);
}

/// SetUpReadableStreamDefaultReader(reader, stream)
pub fn setUpDefaultReader(reader_instance: *runtime.Instance, stream_instance: *runtime.Instance) !void {
    // Step 1
    if (refusesReader(streamSlots(stream_instance), .default)) return error.TypeError;
    // Steps 2-3
    try readerGenericInitialize(reader_instance, stream_instance);
}

// ============================================================================
// Controller internal methods, dispatched on the controller class
// (§ 4.6.4 / § 4.7.4 [[CancelSteps]], [[PullSteps]], [[ReleaseSteps]])
// ============================================================================

fn cancelSteps(realm: Realm, controller: *runtime.Instance, reason: Value) js.Error!Value {
    if (defaultControllerOf(controller)) |c| {
        // § 4.6.4 steps 1-4
        defaultResetQueue(c);
        const result = blk: {
            const s = c.source orelse break :blk realm.promiseResolvedWithUndefined();
            break :blk s.vtable.cancel(s.ctx, realm, controller, reason);
        };
        defaultClearAlgorithms(c);
        return result;
    }
    const c = byteControllerOf(controller).?;
    // § 4.7.4 steps 1-5
    byteClearPendingPullIntos(c);
    byteResetQueue(c);
    const result = blk: {
        const s = c.source orelse break :blk realm.promiseResolvedWithUndefined();
        break :blk s.vtable.cancel(s.ctx, realm, controller, reason);
    };
    byteClearAlgorithms(c);
    return result;
}

fn pullSteps(realm: Realm, controller: *runtime.Instance, reader: *Reader, request: ReadRequest) void {
    if (defaultControllerOf(controller)) |c| return defaultPullSteps(realm, controller, c, reader, request);
    bytePullSteps(realm, controller, byteControllerOf(controller).?, reader, request);
}

fn releaseSteps(controller: *runtime.Instance) void {
    // § 4.6.4 [[ReleaseSteps]]: return.
    const c = byteControllerOf(controller) orelse return;
    // § 4.7.4 [[ReleaseSteps]]: keep only the first pending pull-into, detached
    // from any reader.
    if (c.pending_pull_intos.len() == 0) return;
    c.pending_pull_intos.items()[0].reader_type = .none;
    for (c.pending_pull_intos.items()[1..]) |p| p.buffer.release();
    c.pending_pull_intos.shrinkRetainingCapacity(1);
}

/// § 4.6.4 [[PullSteps]](readRequest)
fn defaultPullSteps(realm: Realm, controller_instance: *runtime.Instance, c: *DefaultController, reader: *Reader, request: ReadRequest) void {
    const stream_instance = c.stream;
    // Step 2: take a queued chunk if there is one.
    if (c.queue.len() > 0) {
        // 2.1 Let chunk be ! DequeueValue(this). Out of [[queue]] the chunk
        // stays traced from the controller, on this frame (`Dequeued`),
        // until its chunk steps have it: the pull below runs script.
        const item = c.queue.popFront();
        var dequeued: Dequeued = .{ .value = item.value, .next = c.dequeued };
        c.dequeued = &dequeued;
        defer {
            c.dequeued = dequeued.next;
            dequeued.value.release();
        }
        c.queue_total_size -= item.size;
        if (c.queue_total_size < 0) c.queue_total_size = 0;
        // 2.2-2.3: close once drained after a close request, else pull.
        if (c.close_requested and c.queue.len() == 0) {
            defaultClearAlgorithms(c);
            close(realm, stream_instance);
        } else {
            defaultCallPullIfNeeded(realm, controller_instance);
        }
        // 2.4 Perform readRequest's chunk steps, given chunk.
        request.chunkSteps(reader, realm, dequeued.value.get());
        return;
    }
    // Step 3: otherwise wait for one.
    addReadRequest(streamSlots(stream_instance), request);
    defaultCallPullIfNeeded(realm, controller_instance);
}

// ============================================================================
// § 4.9.4 Default controllers
// ============================================================================

pub fn newDefaultController(ctx: runtime.Context, stream_instance: *runtime.Instance, source: Source, hwm: f64, size: sw.SizeAlgorithm) !*runtime.Instance {
    const instance = try interfaces.ReadableStreamDefaultController.init(ctx.allocator, ctx);
    errdefer runtime.Instance.deinit(instance);
    const slots = try default_controller_slots.create(instance);
    slots.* = .{ .allocator = ctx.allocator, .instance = instance, .stream = stream_instance, .source = null, .size_algorithm = size, .strategy_hwm = hwm };
    slots.source = source.keptIn(&slots.script);
    return instance;
}

/// The controller of `stream_instance`, for script: given it (js.give) if it was not yet. BORROWED.
fn giveController(controller_instance: *runtime.Instance) js.Error!*runtime.Instance {
    const stream_instance = if (defaultControllerOf(controller_instance)) |c| c.stream else byteControllerOf(controller_instance).?.stream;
    const stream = streamSlots(stream_instance);
    if (!stream.controller_given) {
        try js.give(stream_instance, js.slot.controller, controller_instance, js.slot.stream);
        stream.controller_given = true;
        if (stream.parts.bytes != 0) stream.partsChanged();
    }
    return controller_instance;
}

/// ReadableStreamDefaultControllerCallPullIfNeeded(controller)
fn defaultCallPullIfNeeded(realm: Realm, controller_instance: *runtime.Instance) void {
    const c = defaultControllerOf(controller_instance).?;
    // Steps 1-2
    if (!defaultShouldCallPull(c)) return;
    // Step 3: a pull in progress runs again when it finishes.
    if (c.pulling) {
        c.pull_again = true;
        return;
    }
    // Step 5: Set controller.[[pulling]] to true.
    c.pulling = true;
    // Step 6: Let pullPromise be the result of performing the pull algorithm.
    const pull_promise = blk: {
        const s = c.source orelse break :blk js.Promised.resolved;
        break :blk s.vtable.pull(s.ctx, realm, controller_instance);
    } catch return;
    defer pull_promise.deinit();
    if (pullNeedsNoReaction(c.source, pull_promise)) return;
    // Steps 7-8, holding the controller until the pull's promise settles:
    // script's pull() may hand back a promise only a timer reaches.
    realm.reactToPromised(pull_promise, controller_instance, &c.pull_reaction, onDefaultPullFulfilled, onDefaultPullRejected) catch {};
}

/// Whether CallPullIfNeeded may end after its pull, leaving out the reaction
/// to pullPromise: the pull closed or errored the stream (ClearAlgorithms:
/// `source` is gone) and its promise is resolved with undefined, so the steps
/// would set [[pulling]] and [[pullAgain]], which nothing reads any more -
/// ShouldCallPull is false for good - and show nothing.
fn pullNeedsNoReaction(source: ?Source, pull_promise: js.Promised) bool {
    return source == null and pull_promise == .resolved;
}

fn onDefaultPullFulfilled(controller_instance: *runtime.Instance, _: Value) void {
    const c = defaultControllerOf(controller_instance) orelse return;
    const realm = Realm.of(controller_instance) catch return;
    // 7.1 Set controller.[[pulling]] to false.
    c.pulling = false;
    // 7.2 Pull again if asked to meanwhile.
    if (c.pull_again) {
        c.pull_again = false;
        defaultCallPullIfNeeded(realm, controller_instance);
    }
}

fn onDefaultPullRejected(controller_instance: *runtime.Instance, e: Value) void {
    const realm = Realm.of(controller_instance) catch return;
    // 8.1 Perform ! ReadableStreamDefaultControllerError(controller, e).
    defaultControllerError(realm, controller_instance, e);
}

/// ReadableStreamDefaultControllerShouldCallPull(controller)
fn defaultShouldCallPull(c: *DefaultController) bool {
    const stream = streamSlots(c.stream);
    // Step 2
    if (!defaultCanCloseOrEnqueue(c)) return false;
    // Step 3
    if (!c.started) return false;
    // Step 4: a reader waiting for a chunk.
    if (isLocked(stream) and hasDefaultReader(stream) and getNumReadRequests(stream) > 0) return true;
    // Steps 5-8: room in the queue.
    return (defaultGetDesiredSize(c) orelse 0) > 0;
}

/// ReadableStreamDefaultControllerClearAlgorithms(controller)
fn defaultClearAlgorithms(c: *DefaultController) void {
    // A pending pull reaction keeps the controller no longer.
    js.ReactionHold.giveEarly(&c.pull_reaction);
    // Steps 1-2: drop the pull and cancel algorithms.
    if (c.source) |s| s.vtable.deinit(s.ctx, c.allocator);
    c.source = null;
    // Step 3: drop the size algorithm.
    c.size_algorithm.clear();
}

/// ReadableStreamDefaultControllerClose(controller)
pub fn defaultControllerClose(realm: Realm, controller_instance: *runtime.Instance) void {
    const c = defaultControllerOf(controller_instance).?;
    // Step 1
    if (!defaultCanCloseOrEnqueue(c)) return;
    // Step 3: Set controller.[[closeRequested]] to true.
    c.close_requested = true;
    // Step 4: close now when nothing is queued.
    if (c.queue.len() == 0) {
        defaultClearAlgorithms(c);
        close(realm, c.stream);
    }
}

/// ReadableStreamDefaultControllerEnqueue(controller, chunk), throwing its
/// abrupt completion into script (error.ExceptionPending): for the IDL method.
pub fn defaultControllerEnqueue(realm: Realm, controller_instance: *runtime.Instance, chunk: Value) js.Error!void {
    if (try defaultControllerEnqueueCompletion(realm, controller_instance, chunk)) |e| {
        defer js.dispose(e);
        return realm.throwValue(e);
    }
}

/// ReadableStreamDefaultControllerEnqueue(controller, chunk), returning its
/// abrupt completion's value (owned), or null. A throwing size algorithm, or
/// a size EnqueueValueWithSize refuses, errors the stream first.
pub fn defaultControllerEnqueueCompletion(realm: Realm, controller_instance: *runtime.Instance, chunk: Value) js.Error!?Value {
    const c = defaultControllerOf(controller_instance).?;
    // Step 1
    if (!defaultCanCloseOrEnqueue(c)) return null;
    const stream = streamSlots(c.stream);
    // Step 3: a waiting reader takes the chunk directly.
    if (isLocked(stream) and hasDefaultReader(stream) and getNumReadRequests(stream) > 0) {
        fulfillReadRequest(realm, stream, chunk, false);
    } else {
        // 4.1 Let result be the size algorithm's completion for chunk.
        const chunk_size: f64 = if (c.size_algorithm.function(realm)) |f| blk: {
            const cb = realm.callbackOf(f);
            const returned = callbacks.call.QueuingStrategySize.invoke(realm.ctx, &cb, .undefined, .{ .chunk = chunk.value }, .rethrow, realm.ctx.allocator) catch |err|
                return js.fromEngineError(err);
            switch (returned) {
                .normal => |held| {
                    defer held.release(realm.ctx.allocator);
                    break :blk held.value;
                },
                // 4.2 An abrupt completion (from the call or from WebIDL 3.12
                // step 13's ToNumber conversion inside the callback's realm)
                // errors the controller and is returned.
                .throw => |e| {
                    const thrown = realm.adoptOwned(e);
                    defaultControllerError(realm, controller_instance, thrown);
                    return thrown;
                },
            }
        } else 1;
        // 4.4 EnqueueValueWithSize: a size that is not a finite
        // non-negative number is a RangeError.
        if (std.math.isNan(chunk_size) or chunk_size < 0 or std.math.isInf(chunk_size)) {
            const e = try realm.rangeError("The chunk size must be a finite, non-negative number");
            // 4.5 Error the controller and return the completion.
            defaultControllerError(realm, controller_instance, e);
            return e;
        }
        // EnqueueValueWithSize step 4: the chunk, traced from the
        // controller from here on (js.TracedValue).
        const value = try js.TracedValue.keep(controller_instance, chunk);
        c.queue.append(c.allocator, .{ .value = value, .size = chunk_size }) catch {
            value.release();
            return error.OutOfMemory;
        };
        c.queue_total_size += chunk_size;
    }
    // Step 5: Perform ! ReadableStreamDefaultControllerCallPullIfNeeded(controller).
    defaultCallPullIfNeeded(realm, controller_instance);
    return null;
}

/// ReadableStreamDefaultControllerError(controller, e)
pub fn defaultControllerError(realm: Realm, controller_instance: *runtime.Instance, e: Value) void {
    const c = defaultControllerOf(controller_instance).?;
    // Step 2: only a readable stream.
    if (streamSlots(c.stream).state != .readable) return;
    // Steps 3-5
    defaultResetQueue(c);
    defaultClearAlgorithms(c);
    errorStream(realm, c.stream, e);
}

/// ReadableStreamDefaultControllerGetDesiredSize(controller)
pub fn defaultGetDesiredSize(c: *const DefaultController) ?f64 {
    return switch (streamSlots(c.stream).state) {
        .errored => null,
        .closed => 0,
        .readable => c.strategy_hwm - c.queue_total_size,
    };
}

/// ReadableStreamDefaultControllerHasBackpressure(controller)
pub fn defaultHasBackpressure(c: *DefaultController) bool {
    return !defaultShouldCallPull(c);
}

/// ReadableStreamDefaultControllerCanCloseOrEnqueue(controller)
pub fn defaultCanCloseOrEnqueue(c: *const DefaultController) bool {
    return !c.close_requested and streamSlots(c.stream).state == .readable;
}

/// SetUpReadableStreamDefaultController(stream, controller, ...). The
/// algorithms and strategy are already in the controller's slots.
pub fn setUpDefaultController(realm: Realm, stream_instance: *runtime.Instance, controller_instance: *runtime.Instance, maker: js.Maker) js.Error!void {
    const stream = streamSlots(stream_instance);
    const c = defaultControllerOf(controller_instance).?;
    // Steps 2-7: queue empty, flags false; strategy and algorithms in place.
    defaultResetQueue(c);
    // Step 8: Set stream.[[controller]] to controller - a part of the stream
    // from here, which frees it with itself, however the setup ends.
    stream.controller = controller_instance;
    if (maker != .constructor) stream.parts.add(controller_instance);
    // The setup holds the stream, or the constructor's call does; the start
    // step holds it from the setup's end until start's promise settles - a
    // microtask at the soonest, so the new stream's maker has it by then.
    const setup_hold = try maker.hold(stream_instance);
    defer if (setup_hold) |hold| hold.release();
    try c.size_algorithm.keepTraced(controller_instance);
    // Step 9: Let startResult be the result of performing startAlgorithm.
    const s = c.source.?;
    const started = try startWith(s, realm, controller_instance, &c.source);
    if (maker == .constructor and !stream.controller_given) stream.partsChanged();
    const start_value = switch (started) {
        .normal => |v| v,
        .thrown => |e| {
            defer js.dispose(e);
            return realm.throwValue(e);
        },
        // A transform stream's startPromise: steps 10-12 as below.
        .internal => |promise| return realm.reactToInternalResult(promise, controller_instance, onDefaultStartFulfilled, onDefaultStartRejected),
    };
    defer js.dispose(start_value);
    // Steps 10-12 left out where nothing can see them.
    if (startNeedsNoReaction(s, start_value, stream, c.close_requested)) return;
    // Step 10: Let startPromise be a promise resolved with startResult.
    // Steps 11-12, holding the controller until start's promise settles.
    try realm.reactToResult(start_value, controller_instance, startKeeper(s, &c.pull_reaction), onDefaultStartFulfilled, onDefaultStartRejected);
}

/// Where a controller keeps its start step's hold, for ClearAlgorithms to give
/// back: once the stream is closed, errored or cancelled the step can do
/// nothing (`startNeedsNoReaction`), and a stream script dropped is
/// collectable inside the task that made it. Script's own source only: that
/// hold is what keeps a native maker's new stream for it, and one that closes
/// it at once (fetch_body's empty stream) still counts on it.
fn startKeeper(source: Source, pending: *?*js.ReactionHold) ?*?*js.ReactionHold {
    return if (source.scripts() != null) pending else null;
}

/// Whether a setup may end after start, leaving out SetUpReadableStream-
/// DefaultController steps 10-12 (SetUpReadableByteStreamController's 15-17):
/// "Let startPromise be a promise resolved with startResult"; upon its
/// fulfillment set [[started]] and CallPullIfNeeded, upon its rejection
/// ControllerError.
///
/// They do nothing anyone can see when start already closed or errored the
/// stream, or asked for its close, and returned no object:
/// - a primitive resolves a promise with no lookup of `then` and never
///   rejects it (ECMA-262 27.2.1.3.2 step 8), so no script runs and
///   ControllerError never comes;
/// - [[started]] is read by ShouldCallPull alone, after CanCloseOrEnqueue,
///   which is false from the close or the error on: no pull ever follows;
/// - the microtask they queue runs nothing, so script's own keep their order.
/// Taken all the same, they hold the controller, its stream and what reads it
/// until the task ends, though script may have dropped them all (lane str652:
/// 200,000 such streams in one task), and cost a microtask each. A stream
/// closed or errored AFTER its setup gives that hold back (`startKeeper`).
///
/// Script's own underlying source only: a native maker (createReadableStream)
/// may count on that hold to keep the new stream until it has it.
fn startNeedsNoReaction(source: Source, start_value: Value, stream: *const Stream, close_requested: bool) bool {
    if (stream.state == .readable and !close_requested) return false;
    return source.scripts() != null and !js.isObject(start_value);
}

/// `source`'s start algorithm performed. `controller_instance` then takes the
/// other algorithms over (Source.attach), however it ended - a controller that
/// script kept from a start() that threw still has them - unless start cleared
/// them (`at`, where the controller keeps its source, is null).
fn startWith(source: Source, realm: Realm, controller_instance: *runtime.Instance, at: *const ?Source) js.Error!js.Started {
    const started = source.vtable.start(source.ctx, realm, controller_instance);
    const s = at.* orelse return started;
    const attach = s.vtable.attach orelse return started;
    attach(s.ctx, controller_instance) catch |err| {
        if (started) |result| result.deinit() else |_| {}
        return err;
    };
    return started;
}

fn onDefaultStartFulfilled(controller_instance: *runtime.Instance, _: Value) void {
    const c = defaultControllerOf(controller_instance) orelse return;
    const realm = Realm.of(controller_instance) catch return;
    // 11.1 Set controller.[[started]] to true.
    c.started = true;
    // 11.4 Perform ! ReadableStreamDefaultControllerCallPullIfNeeded(controller).
    defaultCallPullIfNeeded(realm, controller_instance);
}

fn onDefaultStartRejected(controller_instance: *runtime.Instance, r: Value) void {
    const realm = Realm.of(controller_instance) catch return;
    // 12.1 Perform ! ReadableStreamDefaultControllerError(controller, r).
    defaultControllerError(realm, controller_instance, r);
}

// ============================================================================
// § 4.9.5 Byte stream controllers
// ============================================================================

pub fn newByteController(ctx: runtime.Context, stream_instance: *runtime.Instance, source: Source, hwm: f64, auto_allocate_chunk_size: ?u64) !*runtime.Instance {
    const instance = try interfaces.ReadableByteStreamController.init(ctx.allocator, ctx);
    errdefer runtime.Instance.deinit(instance);
    const slots = try byte_controller_slots.create(instance);
    slots.* = .{
        .allocator = ctx.allocator,
        .instance = instance,
        .stream = stream_instance,
        .source = null,
        .strategy_hwm = hwm,
        .auto_allocate_chunk_size = auto_allocate_chunk_size,
    };
    slots.source = source.keptIn(&slots.script);
    return instance;
}

/// SetUpReadableByteStreamController(stream, controller, ...). The
/// algorithms, strategy and autoAllocateChunkSize are already in place.
pub fn setUpByteController(realm: Realm, stream_instance: *runtime.Instance, controller_instance: *runtime.Instance, maker: js.Maker) js.Error!void {
    const stream = streamSlots(stream_instance);
    const c = byteControllerOf(controller_instance).?;
    // Steps 3-12: flags false, no BYOB request, empty queue and pull-intos.
    byteResetQueue(c);
    // Step 13: Set stream.[[controller]] to controller, as
    // setUpDefaultController's step 8.
    stream.controller = controller_instance;
    if (maker != .constructor) stream.parts.add(controller_instance);
    const setup_hold = try maker.hold(stream_instance);
    defer if (setup_hold) |hold| hold.release();
    // Step 14: Let startResult be the result of performing startAlgorithm.
    const s = c.source.?;
    const started = try startWith(s, realm, controller_instance, &c.source);
    if (maker == .constructor and !stream.controller_given) stream.partsChanged();
    const start_value = switch (started) {
        .normal => |v| v,
        .thrown => |e| {
            defer js.dispose(e);
            return realm.throwValue(e);
        },
        // A transform stream's startPromise: steps 15-17 as below.
        .internal => |promise| return realm.reactToInternalResult(promise, controller_instance, onByteStartFulfilled, onByteStartRejected),
    };
    defer js.dispose(start_value);
    // Steps 15-17 left out where nothing can see them.
    if (startNeedsNoReaction(s, start_value, stream, c.close_requested)) return;
    // Step 15: Let startPromise be a promise resolved with startResult.
    // Steps 16-17, holding the controller until start's promise settles.
    try realm.reactToResult(start_value, controller_instance, startKeeper(s, &c.pull_reaction), onByteStartFulfilled, onByteStartRejected);
}

fn onByteStartFulfilled(controller_instance: *runtime.Instance, _: Value) void {
    const c = byteControllerOf(controller_instance) orelse return;
    const realm = Realm.of(controller_instance) catch return;
    // 16.1 Set controller.[[started]] to true.
    c.started = true;
    // 16.4 Perform ! ReadableByteStreamControllerCallPullIfNeeded(controller).
    byteCallPullIfNeeded(realm, controller_instance);
}

fn onByteStartRejected(controller_instance: *runtime.Instance, r: Value) void {
    const realm = Realm.of(controller_instance) catch return;
    // 17.1 Perform ! ReadableByteStreamControllerError(controller, r).
    byteControllerError(realm, controller_instance, r);
}

/// ReadableByteStreamControllerCallPullIfNeeded(controller)
fn byteCallPullIfNeeded(realm: Realm, controller_instance: *runtime.Instance) void {
    const c = byteControllerOf(controller_instance).?;
    // Steps 1-2
    if (!byteShouldCallPull(c)) return;
    // Step 3
    if (c.pulling) {
        c.pull_again = true;
        return;
    }
    // Step 5
    c.pulling = true;
    // Step 6
    const pull_promise = blk: {
        const s = c.source orelse break :blk js.Promised.resolved;
        break :blk s.vtable.pull(s.ctx, realm, controller_instance);
    } catch return;
    defer pull_promise.deinit();
    if (pullNeedsNoReaction(c.source, pull_promise)) return;
    // Steps 7-8, holding the controller until the pull's promise settles.
    realm.reactToPromised(pull_promise, controller_instance, &c.pull_reaction, onBytePullFulfilled, onBytePullRejected) catch {};
}

fn onBytePullFulfilled(controller_instance: *runtime.Instance, _: Value) void {
    const c = byteControllerOf(controller_instance) orelse return;
    const realm = Realm.of(controller_instance) catch return;
    // 7.1-7.2
    c.pulling = false;
    if (c.pull_again) {
        c.pull_again = false;
        byteCallPullIfNeeded(realm, controller_instance);
    }
}

fn onBytePullRejected(controller_instance: *runtime.Instance, e: Value) void {
    const realm = Realm.of(controller_instance) catch return;
    // 8.1
    byteControllerError(realm, controller_instance, e);
}

/// ReadableByteStreamControllerClearAlgorithms(controller)
fn byteClearAlgorithms(c: *ByteController) void {
    // A pending pull reaction keeps the controller no longer.
    js.ReactionHold.giveEarly(&c.pull_reaction);
    if (c.source) |s| s.vtable.deinit(s.ctx, c.allocator);
    c.source = null;
}

/// ReadableByteStreamControllerClearPendingPullIntos(controller)
fn byteClearPendingPullIntos(c: *ByteController) void {
    // Step 1
    byteInvalidateByobRequest(c);
    // Step 2
    for (c.pending_pull_intos.items()) |p| p.buffer.release();
    c.pending_pull_intos.clearRetainingCapacity();
}

/// ReadableByteStreamControllerClose(controller). A misaligned pending
/// read errors the stream and is thrown (error.ExceptionPending).
pub fn byteControllerClose(realm: Realm, controller_instance: *runtime.Instance) js.Error!void {
    const c = byteControllerOf(controller_instance).?;
    const stream = streamSlots(c.stream);
    // Step 2
    if (c.close_requested or stream.state != .readable) return;
    // Step 3: queued bytes close once drained.
    if (c.queue_total_size > 0) {
        c.close_requested = true;
        return;
    }
    // Step 4: a partially filled element cannot be completed.
    if (c.pending_pull_intos.len() > 0) {
        const first = c.pending_pull_intos.items()[0];
        if (first.bytes_filled % first.element_size != 0) {
            const e = try realm.typeError("Insufficient bytes to fill elements in the given buffer");
            defer js.dispose(e);
            byteControllerError(realm, controller_instance, e);
            return realm.throwValue(e);
        }
    }
    // Steps 5-6
    byteClearAlgorithms(c);
    close(realm, c.stream);
}

/// ReadableByteStreamControllerCommitPullIntoDescriptor(stream, pullIntoDescriptor).
/// Consumes the descriptor's buffer.
fn byteCommitPullIntoDescriptor(realm: Realm, stream: *Stream, descriptor: PullInto) void {
    // Steps 1-4: done when the stream is closed.
    const done = stream.state == .closed;
    // Step 5
    const filled_view = byteConvertPullIntoDescriptor(descriptor) orelse return;
    defer js.dispose(filled_view);
    // Steps 6-7
    switch (descriptor.reader_type) {
        .default => fulfillReadRequest(realm, stream, filled_view, done),
        .byob => fulfillReadIntoRequest(realm, stream, filled_view, done),
        .none => {},
    }
}

/// ReadableByteStreamControllerConvertPullIntoDescriptor(pullIntoDescriptor).
/// Consumes the descriptor's buffer; returns an owned view.
fn byteConvertPullIntoDescriptor(descriptor: PullInto) ?Value {
    defer descriptor.buffer.release();
    // Step 5: Let buffer be ! TransferArrayBuffer(pullIntoDescriptor's buffer).
    const buffer = js.transferBuffer(descriptor.buffer.get()) orelse return null;
    defer js.dispose(buffer);
    // Step 6: Construct(view constructor, « buffer, byte offset, bytesFilled ÷ elementSize »).
    return js.newView(descriptor.view_kind, buffer, descriptor.byte_offset, descriptor.bytes_filled / descriptor.element_size) catch null;
}

/// ReadableByteStreamControllerEnqueue(controller, chunk). `chunk` is
/// borrowed. A failed transfer is thrown (error.ExceptionPending).
pub fn byteControllerEnqueue(realm: Realm, controller_instance: *runtime.Instance, chunk: Value) js.Error!void {
    const c = byteControllerOf(controller_instance).?;
    const stream = streamSlots(c.stream);
    // Step 2
    if (c.close_requested or stream.state != .readable) return;
    // Steps 3-5
    const info = js.describeView(chunk) orelse return throwTypeError(realm, "chunk is not an ArrayBufferView");
    const buffer = try js.viewBuffer(chunk);
    defer js.dispose(buffer);
    // Step 6: a detached buffer is a TypeError.
    if (js.isDetachedBuffer(buffer)) return throwTypeError(realm, "chunk's buffer is detached");
    // Step 7: Let transferredBuffer be ? TransferArrayBuffer(buffer).
    const transferred = js.transferBuffer(buffer) orelse return throwTypeError(realm, "chunk's buffer cannot be transferred");
    return byteEnqueueTransferred(realm, controller_instance, transferred, info.byte_offset, info.byte_length);
}

/// ReadableByteStreamControllerEnqueue(controller, chunk) where the chunk is a Uint8Array
/// over all of `buffer`, an ArrayBuffer of `length` bytes that an algorithm of Crane's own
/// has just made for it: OWNED, and nobody else has it. Steps 3 to 7 take the chunk's
/// buffer from who enqueued it - by a second ArrayBuffer, whose bytes no script can reach by
/// the first any more. Here nobody could to begin with, and so neither that one nor the
/// view is made.
pub fn byteControllerEnqueueOwn(realm: Realm, controller_instance: *runtime.Instance, buffer: Value, length: usize) js.Error!void {
    const c = byteControllerOf(controller_instance).?;
    // Step 2
    if (c.close_requested or streamSlots(c.stream).state != .readable) return js.dispose(buffer);
    return byteEnqueueTransferred(realm, controller_instance, buffer, 0, length);
}

/// ReadableByteStreamControllerEnqueue from step 8 on: `transferred` is OWNED.
fn byteEnqueueTransferred(realm: Realm, controller_instance: *runtime.Instance, transferred: Value, byte_offset: usize, byte_length: usize) js.Error!void {
    const c = byteControllerOf(controller_instance).?;
    const stream = streamSlots(c.stream);
    var transferred_owned = true;
    defer if (transferred_owned) js.dispose(transferred);
    // Step 8: the first pending pull-into gives up its buffer.
    if (c.pending_pull_intos.len() > 0) {
        const first = &c.pending_pull_intos.items()[0];
        // 8.2
        if (js.isDetachedBuffer(first.buffer.get())) return throwTypeError(realm, "The BYOB request's buffer has been detached");
        // 8.3
        byteInvalidateByobRequest(c);
        // 8.4
        const moved = js.transferBuffer(first.buffer.get()) orelse return throwTypeError(realm, "The BYOB request's buffer cannot be transferred");
        first.buffer.replace(c.instance, moved);
        // 8.5
        if (first.reader_type == .none) try byteEnqueueDetachedPullIntoToQueue(realm, controller_instance, c);
    }
    if (hasDefaultReader(stream)) {
        // 9.1
        byteProcessReadRequestsUsingQueue(realm, c);
        if (getNumReadRequests(stream) == 0) {
            // 9.2
            byteEnqueueChunkToQueue(c, transferred, byte_offset, byte_length);
            transferred_owned = false;
        } else {
            // 9.3.2: a default-reader pull-into is superseded by this chunk.
            if (c.pending_pull_intos.len() > 0) {
                const shifted = byteShiftPendingPullInto(c);
                shifted.buffer.release();
            }
            // 9.3.3-9.3.4
            const view = try js.newView(.uint8, transferred, byte_offset, byte_length);
            defer js.dispose(view);
            fulfillReadRequest(realm, stream, view, false);
        }
    } else if (hasByobReader(stream)) {
        // 10.1
        byteEnqueueChunkToQueue(c, transferred, byte_offset, byte_length);
        transferred_owned = false;
        // 10.2-10.3
        var filled = byteProcessPullIntoDescriptorsUsingQueue(c);
        defer filled.deinit(c.allocator);
        for (filled.items) |d| byteCommitPullIntoDescriptor(realm, stream, d);
    } else {
        // 11.2
        byteEnqueueChunkToQueue(c, transferred, byte_offset, byte_length);
        transferred_owned = false;
    }
    // Step 12
    byteCallPullIfNeeded(realm, controller_instance);
}

/// ReadableByteStreamControllerEnqueueChunkToQueue(controller, buffer, byteOffset, byteLength).
/// Takes ownership of `buffer`.
fn byteEnqueueChunkToQueue(c: *ByteController, buffer: Value, byte_offset: usize, byte_length: usize) void {
    c.appendEntry(.{ .buffer = .{ .strong = buffer }, .byte_offset = byte_offset, .byte_length = byte_length }) catch {
        js.dispose(buffer);
        return;
    };
    c.queue_total_size += byte_length;
}

/// CloneArrayBuffer(buffer, byteOffset, byteLength, %ArrayBuffer%). Owned; null
/// without the memory for it. (One that has been detached has no bytes: zeros.)
fn cloneArrayBuffer(realm: Realm, buffer: Value, byte_offset: usize, byte_length: usize) ?Value {
    if (js.bufferBytes(buffer)) |source| if (byte_offset + byte_length <= source.len) return js.bufferOf(realm, source[byte_offset..][0..byte_length]);
    return js.allocateBufferIn(realm, byte_length);
}

/// ReadableByteStreamControllerEnqueueClonedChunkToQueue(controller, buffer, byteOffset, byteLength)
fn byteEnqueueClonedChunkToQueue(realm: Realm, controller_instance: *runtime.Instance, c: *ByteController, buffer: Value, byte_offset: usize, byte_length: usize) js.Error!void {
    // Step 1: Let cloneResult be CloneArrayBuffer(buffer, byteOffset, byteLength, %ArrayBuffer%).
    const clone_buffer = cloneArrayBuffer(realm, buffer, byte_offset, byte_length) orelse {
        const e = try realm.rangeError("Array buffer allocation failed");
        defer js.dispose(e);
        // Step 2: error the controller and return the completion.
        byteControllerError(realm, controller_instance, e);
        return realm.throwValue(e);
    };
    // Step 3
    byteEnqueueChunkToQueue(c, clone_buffer, 0, byte_length);
}

/// ReadableByteStreamControllerEnqueueDetachedPullIntoToQueue(controller, pullIntoDescriptor)
fn byteEnqueueDetachedPullIntoToQueue(realm: Realm, controller_instance: *runtime.Instance, c: *ByteController) js.Error!void {
    const first = c.pending_pull_intos.items()[0];
    // Step 2
    if (first.bytes_filled > 0) try byteEnqueueClonedChunkToQueue(realm, controller_instance, c, first.buffer.get(), first.byte_offset, first.bytes_filled);
    // Step 3
    const shifted = byteShiftPendingPullInto(c);
    shifted.buffer.release();
}

/// ReadableByteStreamControllerError(controller, e)
pub fn byteControllerError(realm: Realm, controller_instance: *runtime.Instance, e: Value) void {
    const c = byteControllerOf(controller_instance).?;
    // Step 2
    if (streamSlots(c.stream).state != .readable) return;
    // Steps 3-6
    byteClearPendingPullIntos(c);
    byteResetQueue(c);
    byteClearAlgorithms(c);
    errorStream(realm, c.stream, e);
}

/// ReadableByteStreamControllerFillHeadPullIntoDescriptor(controller, size, pullIntoDescriptor)
fn byteFillHeadPullIntoDescriptor(descriptor: *PullInto, size: usize) void {
    descriptor.bytes_filled += size;
}

/// ReadableByteStreamControllerFillPullIntoDescriptorFromQueue(controller, pullIntoDescriptor)
fn byteFillPullIntoDescriptorFromQueue(c: *ByteController, descriptor: *PullInto) bool {
    // Steps 1-2
    const max_bytes_to_copy = @min(c.queue_total_size, descriptor.byte_length - descriptor.bytes_filled);
    const max_bytes_filled = descriptor.bytes_filled + max_bytes_to_copy;
    // Steps 3-4
    var total_remaining = max_bytes_to_copy;
    var ready = false;
    // Steps 7-9: only whole elements, and at least the minimum fill.
    const remainder = max_bytes_filled % descriptor.element_size;
    const max_aligned = max_bytes_filled - remainder;
    if (max_aligned >= descriptor.minimum_fill) {
        total_remaining = max_aligned - descriptor.bytes_filled;
        ready = true;
    }
    const dest = js.bufferBytes(descriptor.buffer.get()) orelse return ready;
    // Step 11
    while (total_remaining > 0 and c.queue.len() > 0) {
        const head = &c.queue.items()[0];
        const bytes_to_copy = @min(total_remaining, head.byte_length);
        const dest_start = descriptor.byte_offset + descriptor.bytes_filled;
        // 11.7-11.8: CanCopyDataBlockBytes, then CopyDataBlockBytes.
        if (js.bufferBytes(head.buffer.get())) |src| {
            if (dest_start + bytes_to_copy <= dest.len and head.byte_offset + bytes_to_copy <= src.len) {
                @memcpy(dest[dest_start..][0..bytes_to_copy], src[head.byte_offset..][0..bytes_to_copy]);
            }
        }
        // 11.9-11.10
        if (head.byte_length == bytes_to_copy) {
            const entry = c.shiftEntry();
            entry.buffer.release();
        } else {
            head.byte_offset += bytes_to_copy;
            head.byte_length -= bytes_to_copy;
        }
        // 11.11-11.13
        c.queue_total_size -= bytes_to_copy;
        byteFillHeadPullIntoDescriptor(descriptor, bytes_to_copy);
        total_remaining -= bytes_to_copy;
    }
    // Step 13
    return ready;
}

/// ReadableByteStreamControllerFillReadRequestFromQueue(controller, readRequest)
fn byteFillReadRequestFromQueue(realm: Realm, c: *ByteController, reader: *Reader, request: ReadRequest) void {
    // Steps 2-4
    const entry = c.shiftEntry();
    defer entry.buffer.release();
    c.queue_total_size -= entry.byte_length;
    const view = blk: {
        // A request that waited is out of the queue by now, and step 5 may
        // call pull().
        var settling: Settling = .{};
        const waited = request == .waiting;
        if (waited) settling.begin(reader) catch return request.drop();
        defer if (waited) settling.end(reader);
        if (waited) settling.set(ReadRequest, (&request)[0..1]);
        // Step 5
        byteHandleQueueDrain(realm, c);
        // Step 6
        break :blk js.newView(.uint8, entry.buffer.get(), entry.byte_offset, entry.byte_length) catch return request.drop();
    };
    defer js.dispose(view);
    // Step 7
    request.chunkSteps(reader, realm, view);
}

/// ReadableByteStreamControllerGetBYOBRequest(controller), for the specification's own steps: the request is a part of the controller.
pub fn byteGetByobRequest(controller_instance: *runtime.Instance) ?*runtime.Instance {
    const c = byteControllerOf(controller_instance).?;
    // Step 1
    if (c.byob_request == null and c.pending_pull_intos.len() > 0) {
        const first = c.pending_pull_intos.items()[0];
        // 1.2 Construct(%Uint8Array%, « buffer, byteOffset + bytesFilled, byteLength − bytesFilled »)
        const view = js.newView(.uint8, first.buffer.get(), first.byte_offset + first.bytes_filled, first.byte_length - first.bytes_filled) catch return null;
        defer js.dispose(view);
        // 1.3-1.6
        const request = interfaces.ReadableStreamBYOBRequest.init(c.allocator, controller_instance.ctx) catch return null;
        const slots = byob_request_slots.create(request) catch {
            runtime.Instance.deinit(request);
            return null;
        };
        slots.* = .{ .allocator = c.allocator, .instance = request, .controller = controller_instance };
        slots.view = js.TracedValue.keep(request, view) catch {
            js.endPart(request);
            return null;
        };
        c.byob_request = request;
        c.byob_request_given = false;
    }
    // Step 2
    return c.byob_request;
}

/// The same for script, which has the controller: given it (js.give) if it was not yet. BORROWED.
pub fn giveByobRequest(controller_instance: *runtime.Instance) error{OutOfMemory}!?*runtime.Instance {
    const request = byteGetByobRequest(controller_instance) orelse return null;
    const c = byteControllerOf(controller_instance).?;
    if (!c.byob_request_given) {
        try js.give(controller_instance, js.slot.byob_request, request, js.slot.controller);
        c.byob_request_given = true;
    }
    return request;
}

/// ReadableByteStreamControllerGetDesiredSize(controller)
pub fn byteGetDesiredSize(c: *const ByteController) ?f64 {
    return switch (streamSlots(c.stream).state) {
        .errored => null,
        .closed => 0,
        .readable => c.strategy_hwm - @as(f64, @floatFromInt(c.queue_total_size)),
    };
}

/// ReadableByteStreamControllerHandleQueueDrain(controller)
fn byteHandleQueueDrain(realm: Realm, c: *ByteController) void {
    // Step 2: drained after a close request: close.
    if (c.queue_total_size == 0 and c.close_requested) {
        byteClearAlgorithms(c);
        close(realm, c.stream);
    } else {
        // Step 3
        const controller_instance = streamSlots(c.stream).controller.?;
        byteCallPullIfNeeded(realm, controller_instance);
    }
}

/// ReadableByteStreamControllerInvalidateBYOBRequest(controller)
fn byteInvalidateByobRequest(c: *ByteController) void {
    const request_instance = c.byob_request orelse return;
    // Step 4
    c.byob_request = null;
    // One that nobody has: steps 2-3 would be seen by none.
    if (!c.byob_request_given) return js.endPart(request_instance);
    // Steps 2-3 - and neither keeps the other any more: script's own from here.
    const request = byobRequestOf(request_instance).?;
    request.controller = null;
    request.clearView();
    js.forgetBoth(c.instance, js.slot.byob_request, request_instance, js.slot.controller);
}

/// ReadableByteStreamControllerProcessPullIntoDescriptorsUsingQueue(controller).
/// The returned descriptors are shifted off the queue and owned by the caller.
fn byteProcessPullIntoDescriptorsUsingQueue(c: *ByteController) std.ArrayList(PullInto) {
    var filled: std.ArrayList(PullInto) = .empty;
    // Step 3
    while (c.pending_pull_intos.len() > 0) {
        if (c.queue_total_size == 0) break;
        const descriptor = &c.pending_pull_intos.items()[0];
        if (byteFillPullIntoDescriptorFromQueue(c, descriptor)) {
            const shifted = byteShiftPendingPullInto(c);
            filled.append(c.allocator, shifted) catch shifted.buffer.release();
        }
    }
    return filled;
}

/// ReadableByteStreamControllerProcessReadRequestsUsingQueue(controller)
fn byteProcessReadRequestsUsingQueue(realm: Realm, c: *ByteController) void {
    const stream = streamSlots(c.stream);
    const reader = readerSlots(stream.reader.?);
    // Step 3
    while (reader.read_requests.len() > 0) {
        if (c.queue_total_size == 0) return;
        byteFillReadRequestFromQueue(realm, c, reader, reader.read_requests.popFront());
    }
}

/// ReadableByteStreamControllerPullInto(controller, view, min, readIntoRequest).
/// `view` is borrowed.
fn bytePullInto(realm: Realm, controller_instance: *runtime.Instance, reader: *Reader, view: Value, min: u64, request: ReadIntoRequest) void {
    const c = byteControllerOf(controller_instance).?;
    const stream = streamSlots(c.stream);
    // Steps 2-4: element size and constructor from the view's kind.
    const info = js.describeView(view) orelse {
        const e = realm.typeError("view is not an ArrayBufferView") catch return request.drop();
        defer js.dispose(e);
        return request.errorSteps(reader, realm, e);
    };
    const element_size = info.kind.elementSize();
    // Step 5: Let minimumFill be min × elementSize.
    const minimum_fill: usize = @as(usize, @intCast(min)) * element_size;
    // Steps 10-12: Let bufferResult be TransferArrayBuffer(view.[[ViewedArrayBuffer]]).
    const view_buffer = js.viewBuffer(view) catch return request.drop();
    defer js.dispose(view_buffer);
    const buffer = js.transferBuffer(view_buffer) orelse {
        // Step 11: an abrupt completion goes to the error steps.
        const e = realm.typeError("The view's buffer cannot be transferred") catch return request.drop();
        defer js.dispose(e);
        return request.errorSteps(reader, realm, e);
    };
    // Step 13
    var descriptor = PullInto{
        .buffer = .{ .strong = buffer },
        .buffer_byte_length = info.buffer_byte_length,
        .byte_offset = info.byte_offset,
        .byte_length = info.byte_length,
        .bytes_filled = 0,
        .minimum_fill = minimum_fill,
        .element_size = element_size,
        .view_kind = info.kind,
        .reader_type = .byob,
    };
    // Step 14: behind other pending reads.
    if (c.pending_pull_intos.len() > 0) {
        c.appendPullInto(descriptor) catch {
            descriptor.buffer.release();
            return request.drop();
        };
        addReadIntoRequest(stream, request);
        return;
    }
    // Step 15: closed: an empty view of the same kind, as a close.
    if (stream.state == .closed) {
        defer js.dispose(buffer);
        const empty = js.newView(info.kind, buffer, info.byte_offset, 0) catch return request.drop();
        defer js.dispose(empty);
        return request.closeSteps(reader, realm, empty);
    }
    // Step 16: fill from queued bytes.
    if (c.queue_total_size > 0) {
        if (byteFillPullIntoDescriptorFromQueue(c, &descriptor)) {
            // 16.1
            const filled_view = byteConvertPullIntoDescriptor(descriptor) orelse return request.drop();
            defer js.dispose(filled_view);
            byteHandleQueueDrain(realm, c);
            return request.chunkSteps(reader, realm, filled_view);
        }
        // 16.2: nothing more is coming.
        if (c.close_requested) {
            descriptor.buffer.release();
            const e = realm.typeError("Insufficient bytes to fill elements in the given buffer") catch return request.drop();
            defer js.dispose(e);
            byteControllerError(realm, controller_instance, e);
            return request.errorSteps(reader, realm, e);
        }
    }
    // Steps 17-19
    c.appendPullInto(descriptor) catch {
        descriptor.buffer.release();
        return request.drop();
    };
    addReadIntoRequest(stream, request);
    byteCallPullIfNeeded(realm, controller_instance);
}

/// § 4.7.4 [[PullSteps]](readRequest)
fn bytePullSteps(realm: Realm, controller_instance: *runtime.Instance, c: *ByteController, reader: *Reader, request: ReadRequest) void {
    const stream = streamSlots(c.stream);
    // Step 3: take queued bytes.
    if (c.queue_total_size > 0) return byteFillReadRequestFromQueue(realm, c, reader, request);
    // Step 5: auto-allocate a buffer for the source to fill.
    if (c.auto_allocate_chunk_size) |size| {
        const buffer = js.allocateBufferIn(realm, @intCast(size)) orelse {
            const e = realm.rangeError("Array buffer allocation failed") catch return request.drop();
            defer js.dispose(e);
            return request.errorSteps(reader, realm, e);
        };
        c.appendPullInto(.{
            .buffer = .{ .strong = buffer },
            .buffer_byte_length = @intCast(size),
            .byte_offset = 0,
            .byte_length = @intCast(size),
            .bytes_filled = 0,
            .minimum_fill = 1,
            .element_size = 1,
            .view_kind = .uint8,
            .reader_type = .default,
        }) catch {
            js.dispose(buffer);
            return request.drop();
        };
    }
    // Steps 6-7
    addReadRequest(stream, request);
    byteCallPullIfNeeded(realm, controller_instance);
}

/// ReadableByteStreamControllerRespond(controller, bytesWritten). Throws
/// (error.ExceptionPending) per steps 4-5.
pub fn byteRespond(realm: Realm, controller_instance: *runtime.Instance, bytes_written: u64) js.Error!void {
    const c = byteControllerOf(controller_instance).?;
    if (c.pending_pull_intos.len() == 0) return throwTypeError(realm, "There is no pending read to respond to");
    const first = &c.pending_pull_intos.items()[0];
    const state = streamSlots(c.stream).state;
    if (state == .closed) {
        // Step 4
        if (bytes_written != 0) return throwTypeError(realm, "bytesWritten must be 0 when the stream is closed");
    } else {
        // Step 5
        if (bytes_written == 0) return throwTypeError(realm, "bytesWritten must be greater than 0 when the stream is readable");
        if (first.bytes_filled + bytes_written > first.byte_length) {
            const e = try realm.rangeError("bytesWritten out of range");
            defer js.dispose(e);
            return realm.throwValue(e);
        }
    }
    // Step 6: Set firstDescriptor's buffer to ! TransferArrayBuffer(its buffer).
    const moved = js.transferBuffer(first.buffer.get()) orelse return throwTypeError(realm, "The BYOB request's buffer cannot be transferred");
    first.buffer.replace(c.instance, moved);
    // Step 7
    try byteRespondInternal(realm, controller_instance, @intCast(bytes_written));
}

/// ReadableByteStreamControllerRespondInClosedState(controller, firstDescriptor)
fn byteRespondInClosedState(realm: Realm, c: *ByteController) void {
    const stream = streamSlots(c.stream);
    // Step 2: a detached pull-into just goes.
    if (c.pending_pull_intos.items()[0].reader_type == .none) {
        const shifted = byteShiftPendingPullInto(c);
        shifted.buffer.release();
    }
    // Step 4: each BYOB read completes, empty.
    if (hasByobReader(stream)) {
        var filled: std.ArrayList(PullInto) = .empty;
        defer filled.deinit(c.allocator);
        while (filled.items.len < getNumReadIntoRequests(stream) and c.pending_pull_intos.len() > 0) {
            filled.append(c.allocator, byteShiftPendingPullInto(c)) catch break;
        }
        for (filled.items) |d| byteCommitPullIntoDescriptor(realm, stream, d);
    }
}

/// ReadableByteStreamControllerRespondInReadableState(controller, bytesWritten, pullIntoDescriptor)
fn byteRespondInReadableState(realm: Realm, controller_instance: *runtime.Instance, c: *ByteController, bytes_written: usize) js.Error!void {
    const stream = streamSlots(c.stream);
    const descriptor = &c.pending_pull_intos.items()[0];
    // Step 2
    byteFillHeadPullIntoDescriptor(descriptor, bytes_written);
    // Step 3: a detached pull-into feeds the queue.
    if (descriptor.reader_type == .none) {
        try byteEnqueueDetachedPullIntoToQueue(realm, controller_instance, c);
        var filled = byteProcessPullIntoDescriptorsUsingQueue(c);
        defer filled.deinit(c.allocator);
        for (filled.items) |d| byteCommitPullIntoDescriptor(realm, stream, d);
        return;
    }
    // Step 4: not yet at the minimum fill: wait for more.
    if (descriptor.bytes_filled < descriptor.minimum_fill) return;
    // Step 5
    var shifted = byteShiftPendingPullInto(c);
    // Steps 6-8: a trailing partial element goes back to the queue.
    const remainder = shifted.bytes_filled % shifted.element_size;
    if (remainder > 0) {
        const end = shifted.byte_offset + shifted.bytes_filled;
        byteEnqueueClonedChunkToQueue(realm, controller_instance, c, shifted.buffer.get(), end - remainder, remainder) catch |err| {
            shifted.buffer.release();
            return err;
        };
    }
    shifted.bytes_filled -= remainder;
    // Step 9
    var filled = byteProcessPullIntoDescriptorsUsingQueue(c);
    defer filled.deinit(c.allocator);
    // Steps 10-11
    byteCommitPullIntoDescriptor(realm, stream, shifted);
    for (filled.items) |d| byteCommitPullIntoDescriptor(realm, stream, d);
}

/// ReadableByteStreamControllerRespondInternal(controller, bytesWritten)
fn byteRespondInternal(realm: Realm, controller_instance: *runtime.Instance, bytes_written: usize) js.Error!void {
    const c = byteControllerOf(controller_instance).?;
    // Step 3
    byteInvalidateByobRequest(c);
    // Steps 4-6
    if (streamSlots(c.stream).state == .closed) {
        byteRespondInClosedState(realm, c);
    } else {
        try byteRespondInReadableState(realm, controller_instance, c, bytes_written);
    }
    // Step 7
    byteCallPullIfNeeded(realm, controller_instance);
}

/// ReadableByteStreamControllerRespondWithNewView(controller, view). `view`
/// is borrowed. Throws (error.ExceptionPending) per steps 5-9.
pub fn byteRespondWithNewView(realm: Realm, controller_instance: *runtime.Instance, view: Value) js.Error!void {
    const c = byteControllerOf(controller_instance).?;
    if (c.pending_pull_intos.len() == 0) return throwTypeError(realm, "There is no pending read to respond to");
    const info = js.describeView(view) orelse return throwTypeError(realm, "view is not an ArrayBufferView");
    const first = &c.pending_pull_intos.items()[0];
    // Steps 5-6
    if (streamSlots(c.stream).state == .closed) {
        if (info.byte_length != 0) return throwTypeError(realm, "The view's length must be 0 when the stream is closed");
    } else {
        if (info.byte_length == 0) return throwTypeError(realm, "The view's length must be greater than 0 when the stream is readable");
    }
    // Steps 7-9
    if (first.byte_offset + first.bytes_filled != info.byte_offset) return throwRange(realm, "The region specified by view does not match byobRequest");
    if (first.buffer_byte_length != info.buffer_byte_length) return throwRange(realm, "The buffer of view has different capacity than byobRequest");
    if (first.bytes_filled + info.byte_length > first.byte_length) return throwRange(realm, "The region specified by view is larger than byobRequest");
    // Steps 10-11: Set firstDescriptor's buffer to ? TransferArrayBuffer(view.[[ViewedArrayBuffer]]).
    const view_buffer = try js.viewBuffer(view);
    defer js.dispose(view_buffer);
    const moved = js.transferBuffer(view_buffer) orelse return throwTypeError(realm, "The view's buffer cannot be transferred");
    first.buffer.replace(c.instance, moved);
    // Step 12
    try byteRespondInternal(realm, controller_instance, info.byte_length);
}

fn throwRange(realm: Realm, message: []const u8) js.Error {
    const e = realm.rangeError(message) catch |err| return err;
    defer js.dispose(e);
    return realm.throwValue(e);
}

/// ReadableByteStreamControllerShiftPendingPullInto(controller)
fn byteShiftPendingPullInto(c: *ByteController) PullInto {
    // Out of the list: its buffer held strongly by the caller (BufferRef).
    var descriptor = c.pending_pull_intos.popFront();
    descriptor.buffer.toStrong();
    return descriptor;
}

/// ReadableByteStreamControllerShouldCallPull(controller)
fn byteShouldCallPull(c: *ByteController) bool {
    const stream = streamSlots(c.stream);
    // Steps 2-4
    if (stream.state != .readable or c.close_requested or !c.started) return false;
    // Steps 5-6: a reader waiting.
    if (hasDefaultReader(stream) and getNumReadRequests(stream) > 0) return true;
    if (hasByobReader(stream) and getNumReadIntoRequests(stream) > 0) return true;
    // Steps 7-10
    return (byteGetDesiredSize(c) orelse 0) > 0;
}

// ============================================================================
// ReadableStreamPipeTo (§ 4.9.1)
// ============================================================================

const PipeState = struct {
    allocator: std.mem.Allocator,
    source: *runtime.Instance,
    dest: *runtime.Instance,
    reader: *runtime.Instance,
    writer: *runtime.Instance,
    /// The two streams' slots when the pipe began. The reader and the writer
    /// are parts of them, and they are linked with each other
    /// (js.slot.pipe_destination), so the four live and go together: with what
    /// can still move either end, a source's producer or a sink's promise, and
    /// no longer, as Blink's PipeToEngine and what it traces. Only their
    /// realm's end frees one alone (`whole`).
    generations: [2]u64,
    writer_generation: u64,
    /// The destination, and through it the source, held while nothing else may
    /// reach them: from a chunk's read until its microtask has written it.
    in_flight: ?js.Hold = null,
    /// The same for as long as a signal can end the pipe: its abort must find
    /// it though script has nothing else of it. Given back when the pipe begins
    /// to shut down - what the shutdown waits for keeps it from there - or the
    /// signal goes, whichever is first. (It roots the pipe, where a link
    /// of the signal's would keep a detached realm's pipe with a signal of
    /// another realm: a pipe that never ends stays when only its own functions
    /// reach the signal.)
    signal_hold: ?js.Hold = null,
    /// What the writer traces for the pipe.
    traced: js.AlgorithmTrace = .{ .trace = tracePipe },
    prevent_close: bool,
    prevent_abort: bool,
    prevent_cancel: bool,
    signal: ?*runtime.Instance,
    shutting_down: bool = false,
    /// A write was made. The pipe keeps no write's promise: shutdown's "wait
    /// until every chunk that has been read has been written" reads dest's
    /// last pending write request (`pipeAfterWrites`). Kept here, the last
    /// write's promise was a strong hold that a write a destroyed document
    /// never finishes kept, with its realm (lane leak2).
    wrote: bool = false,
    /// Owned until the queued write takes it, or its reaction is dropped.
    pending_chunk: ?Value = null,
    /// A chunk has been read but its queued write has not started yet.
    write_pending: bool = false,
    shutdown_waiting_for_chunk: bool = false,
    /// Step 13's promise, handed out (Deferred.takePromise): only its
    /// capability, traced from the writer, keeps it while the pipe runs. Null
    /// for a pipe whose promise nobody gets (`pipeUnseen`).
    promise: ?Deferred,
    /// "Getting a promise to wait for all" of the abort algorithm's actions,
    /// while it waits: its promise is traced from the writer.
    actions: ?*WaitAll = null,
    /// Pending reactions, read requests and the pipe itself, each holding one reference.
    refs: usize = 1,
    /// A shutdown action to run once writes finish, and the error that goes
    /// with it (`pipeError`): traced as the rest of the pipe is (`tracePipe`).
    pending_action: ?Action = null,
    shutdown_error: js.Kept = .{},
    finalized: bool = false,
    /// abortAlgorithm is on the signal and holds a reference.
    abort_registered: bool = false,
    /// The pipe's waits for its reader's and its writer's promises (`await`):
    /// a part of this state, which each keeps while it waits.
    source_closed: Reaction = undefined,
    dest_closed: Reaction = undefined,
    ready: Reaction = undefined,
    /// For its last write, and for its shutdown's close: one after the other.
    settled: Reaction = undefined,
    /// `ready` waits: the loop has one step waiting at most.
    waits_for_ready: bool = false,
    /// Bumped by every write, so a wait for writes can tell one started meanwhile.
    write_count: usize = 0,
    waited_write_count: usize = 0,

    const Action = enum { abort_dest, cancel_source, close_dest, abort_both, none };

    const Reaction = runtime.InternalPromise.Reaction;
    const Wait = enum { source_closed, dest_closed, ready };

    fn streams(self: *const PipeState) [2]*runtime.Instance {
        return .{ self.source, self.dest };
    }

    /// Whether both streams are still there, and the pipe's reader and writer
    /// with them: those stay until the pipe has released them, and longer
    /// (`acquireReaderFor`), and it asks for neither then (`finalized`).
    fn whole(self: *const PipeState) bool {
        for (self.streams(), self.generations) |stream, generation| if (runtime.SlabAllocator.generationOf(stream) != generation) return false;
        return true;
    }

    fn retain(self: *PipeState) *PipeState {
        self.refs += 1;
        return self;
    }

    fn release(self: *PipeState) void {
        self.refs -= 1;
        // The signal's alone is left: nothing can go on with the pipe, and its
        // abort would find nothing to end.
        if (self.refs == 1) self.leaveSignal();
        if (self.refs > 0) return;
        // Its signal would run an algorithm on freed memory (GitHub #819).
        invariant.assert(!self.abort_registered, @src());
        self.shutdown_error.clear(self.allocator);
        js.disposeOptional(&self.pending_chunk);
        if (self.promise) |promise| promise.deinit();
        // (A writer that outlives a pipe which never finished: the source's realm ends. Or the destination ends, and its writer's end drops
        // what the pipe waited for.)
        if (runtime.SlabAllocator.generationOf(self.writer) == self.writer_generation) if (sw.writerOf(self.writer)) |writer| if (writer.pipe == &self.traced) {
            writer.pipe = null;
        };
        const held = [_]?js.Hold{ self.in_flight, self.signal_hold };
        self.allocator.destroy(self);
        for (held) |maybe| if (maybe) |hold| hold.give();
    }

    /// "Finalize" step 4: remove abortAlgorithm from signal, and with it its
    /// reference; the caller has one, or `release` ends the pipe. The signal's
    /// abort steps do not run one they had not come to, and one they have
    /// begun is over by itself (pipeAbortAlgorithmErased).
    fn leaveSignal(self: *PipeState) void {
        if (!self.abort_registered or !abort_algorithms.removeListed(self.signal.?, self)) return;
        self.abort_registered = false;
        self.refs -= 1;
    }

    /// The signal ends the pipe no more. The caller gives the hold, when its
    /// steps are over.
    fn takeSignalHold(self: *PipeState) ?js.Hold {
        const hold = self.signal_hold;
        self.signal_hold = null;
        return hold;
    }

    fn tracePipe(traced: *const js.AlgorithmTrace, tracer: *engine.Tracer) void {
        const self: *const PipeState = @alignCast(@fieldParentPtr("traced", traced));
        if (self.promise) |*promise| promise.traceCapability(tracer);
        if (self.actions) |all| all.deferred.traceCapability(tracer);
        self.shutdown_error.trace(tracer);
    }
};

/// ReadableStreamPipeTo(source, dest, preventClose, preventAbort, preventCancel, signal).
/// Returns an owned promise.
pub fn pipeTo(
    realm: Realm,
    source: *runtime.Instance,
    dest: *runtime.Instance,
    prevent_close: bool,
    prevent_abort: bool,
    prevent_cancel: bool,
    signal: ?*runtime.Instance,
) js.Error!Value {
    return (try startPipe(realm, source, dest, prevent_close, prevent_abort, prevent_cancel, signal, true)).?;
}

/// The same for an algorithm that sets the promise's [[PromiseIsHandled]] to
/// true and gives it to nobody: whether it settles, and with what, is not to be
/// seen, and none is made.
pub fn pipeUnseen(
    realm: Realm,
    source: *runtime.Instance,
    dest: *runtime.Instance,
    prevent_close: bool,
    prevent_abort: bool,
    prevent_cancel: bool,
    signal: ?*runtime.Instance,
) js.Error!void {
    _ = try startPipe(realm, source, dest, prevent_close, prevent_abort, prevent_cancel, signal, false);
}

fn startPipe(
    realm: Realm,
    source: *runtime.Instance,
    dest: *runtime.Instance,
    prevent_close: bool,
    prevent_abort: bool,
    prevent_cancel: bool,
    signal: ?*runtime.Instance,
    is_seen: bool,
) js.Error!?Value {
    const allocator = streamSlots(source).allocator;
    // The two are linked, each by its own wrapper: one that is a side of a
    // transform has it from here.
    if (streamSlots(source).side_of) |transform| _ = try st.giveReadable(transform);
    if (sw.streamOf(dest).?.side_of) |transform| _ = try st.giveWritable(transform);
    // Steps 9-10: Acquire the reader and the writer.
    const reader = acquireReaderFor(source, .default) catch return error.V8Failure;
    const writer = sw.acquireWriterFor(dest) catch {
        defaultReaderRelease(realm, reader);
        return error.V8Failure;
    };
    // Step 11: Set source.[[disturbed]] to true.
    streamSlots(source).disturbed = true;
    // Steps 12-13
    const promise: ?Deferred = if (is_seen) try .init(realm) else null;
    // The pipe's objects are linked for its length, or it does not start.
    js.traceBoth(source, js.slot.pipe_destination, dest, js.slot.pipe_source) catch |err| {
        if (promise) |made| made.deinit();
        return err;
    };
    const state = allocator.create(PipeState) catch |err| {
        if (promise) |made| made.deinit();
        return err;
    };
    state.* = .{
        .allocator = allocator,
        .source = source,
        .dest = dest,
        .reader = reader,
        .writer = writer,
        .prevent_close = prevent_close,
        .prevent_abort = prevent_abort,
        .prevent_cancel = prevent_cancel,
        .signal = signal,
        .generations = undefined,
        .writer_generation = runtime.SlabAllocator.generationOf(writer),
        .promise = promise,
    };
    for (state.streams(), &state.generations) |stream, *generation| generation.* = runtime.SlabAllocator.generationOf(stream);
    // The pipe only settles its promise: handed out.
    const result: ?Value = if (state.promise) |*made| made.takePromise() else null;
    sw.writerOf(writer).?.pipe = &state.traced;
    if (state.promise) |*made| made.keepCapabilityTraced(writer);

    // Step 14: the signal.
    if (signal) |sig| {
        if (interfaces.AbortSignal.get_aborted(sig) catch false) {
            // 14.2 If signal is aborted, perform abortAlgorithm and return promise.
            pipeAbortAlgorithm(state);
            state.release();
            return result;
        }
        // 14.3 Add abortAlgorithm to signal.
        if (abort_algorithms.add(sig, .{ .ctx = state.retain(), .run = pipeAbortAlgorithmErased, .drop = pipeAbortDropped })) |_| {
            state.abort_registered = true;
            state.signal_hold = js.Hold.take(writer) catch null;
        } else |_| {
            state.refs -= 1;
        }
    }

    // Step 15, "errors must be propagated forward": now, or once the reader's
    // closed promise says so - as "closing must be propagated forward" (its
    // fulfillment). One wait for both: they are two reactions to one promise,
    // of which one does something.
    const source_slots = streamSlots(source);
    if (source_slots.state == .errored) {
        const stored_error = storedError(source_slots);
        defer js.dispose(stored_error);
        pipeSourceErrored(state, stored_error);
    } else if (source_slots.state == .readable) {
        pipeWait(realm, state, .source_closed, &readerSlots(reader).closed_promise);
    }
    // "Errors must be propagated backward".
    const dest_slots = sw.streamOf(dest).?;
    if (dest_slots.state == .errored) {
        const stored_error = sw.storedError(dest_slots);
        defer js.dispose(stored_error);
        pipeDestErrored(state, stored_error);
    } else if (dest_slots.state != .closed) {
        pipeWait(realm, state, .dest_closed, &sw.writerOf(writer).?.closed_promise);
    }
    // "Closing must be propagated forward".
    if (source_slots.state == .closed) pipeSourceClosed(state);
    // "Closing must be propagated backward".
    if (sw.closeQueuedOrInFlight(dest_slots) or dest_slots.state == .closed) {
        const dest_closed = realm.typeError("the destination writable stream closed before all data could be piped to it") catch |err| {
            if (result) |made| js.dispose(made);
            state.release();
            return err;
        };
        defer js.dispose(dest_closed);
        if (!prevent_cancel) {
            pipeShutdownWithAction(state, .cancel_source, dest_closed);
        } else {
            pipeShutdown(state, dest_closed);
        }
    }
    // The pipe loop.
    pipeStep(state);
    state.release();
    return result;
}

/// A pipe reaction that ended without a step (its realm ended first, or
/// its promise was collected unsettled): the reference it held goes.
fn pipeDropped(state: *PipeState) void {
    state.release();
}

/// The pipe waits for `promise`, its own reader's or writer's, which script
/// never has: its reaction is a part of the state, keeping a reference to it.
fn pipeWait(realm: Realm, state: *PipeState, comptime wait: PipeState.Wait, promise: *js.LazyPromise) void {
    const Steps = PipeWait(wait);
    const reaction = &@field(state.retain(), @tagName(wait));
    reaction.* = .init(realm.ctx, promise.internal.owner, &Steps.steps);
    promise.react(reaction);
}

/// End `pipeWait` for `promise`, if it still waits, and the reference it held:
/// the caller has one.
fn pipeStopWaiting(state: *PipeState, comptime wait: PipeState.Wait, promise: *js.LazyPromise) void {
    if (!promise.internal.stopWaiting(&@field(state, @tagName(wait)))) return;
    if (wait == .ready) state.waits_for_ready = false;
    state.release();
}

fn PipeWait(comptime wait: PipeState.Wait) type {
    return struct {
        const steps: PipeState.Reaction.Steps = .{ .fulfilled = fulfilled, .rejected = rejected, .dropped = dropped };

        fn of(reaction: *PipeState.Reaction) *PipeState {
            const state: *PipeState = @fieldParentPtr(@tagName(wait), reaction);
            if (wait == .ready) state.waits_for_ready = false;
            return state;
        }

        fn fulfilled(reaction: *PipeState.Reaction) void {
            const state = of(reaction);
            defer state.release();
            if (!state.whole()) return;
            switch (wait) {
                .source_closed => pipeSourceClosed(state),
                .dest_closed => {},
                // The writer is ready: the loop's next turn asks the desired
                // size again.
                .ready => pipeStep(state),
            }
        }

        fn rejected(reaction: *PipeState.Reaction, reason: runtime.JSValue) void {
            const state = of(reaction);
            defer state.release();
            if (!state.whole()) return;
            const e: Value = .{ .value = reason, .realm = reaction.realm };
            switch (wait) {
                .source_closed => pipeSourceErrored(state, e),
                .dest_closed => pipeDestErrored(state, e),
                .ready => {},
            }
        }

        fn dropped(reaction: *PipeState.Reaction) void {
            of(reaction).release();
        }
    };
}

/// "Errors must be propagated forward".
fn pipeSourceErrored(state: *PipeState, stored_error: Value) void {
    if (!state.prevent_abort) {
        pipeShutdownWithAction(state, .abort_dest, stored_error);
    } else {
        pipeShutdown(state, stored_error);
    }
}

/// "Errors must be propagated backward".
fn pipeDestErrored(state: *PipeState, stored_error: Value) void {
    if (!state.prevent_cancel) {
        pipeShutdownWithAction(state, .cancel_source, stored_error);
    } else {
        pipeShutdown(state, stored_error);
    }
}

/// "Closing must be propagated forward".
fn pipeSourceClosed(state: *PipeState) void {
    if (!state.prevent_close) {
        pipeShutdownWithAction(state, .close_dest, null);
    } else {
        pipeShutdown(state, null);
    }
}

/// The signal went away unaborted - its realm ended - and discarded the
/// algorithm unrun: the reference it held is ours to end, and there is
/// nothing left to remove it from.
fn pipeAbortDropped(ctx: *anyopaque) void {
    const state: *PipeState = @ptrCast(@alignCast(ctx));
    state.abort_registered = false;
    const kept = state.takeSignalHold();
    state.release();
    if (kept) |hold| hold.give();
}

fn pipeAbortAlgorithmErased(ctx: *anyopaque) void {
    const state: *PipeState = @ptrCast(@alignCast(ctx));
    // The signal runs it once: its reference is ours to end.
    state.abort_registered = false;
    const kept = state.takeSignalHold();
    if (state.whole()) pipeAbortAlgorithm(state);
    state.release();
    if (kept) |hold| hold.give();
}

/// Step 14.1: the abort algorithm.
fn pipeAbortAlgorithm(state: *PipeState) void {
    const realm = Realm.of(state.source) catch return;
    // 14.1.1 Let error be signal's abort reason.
    // The getter's result is a hold of ours; the Value takes its own.
    const reason: engine.Owned = .{ .value = interfaces.AbortSignal.get_reason(state.signal.?) catch runtime.JSValue.jsUndefined };
    defer reason.release();
    const err = realm.fromRuntime(reason.value) catch return;
    defer js.dispose(err);
    // 14.1.2-14.1.5: abort dest and/or cancel source, per the prevent flags.
    const action: PipeState.Action = if (!state.prevent_abort and !state.prevent_cancel)
        .abort_both
    else if (!state.prevent_abort)
        .abort_dest
    else if (!state.prevent_cancel)
        .cancel_source
    else
        .none;
    pipeShutdownWithAction(state, action, err);
}

/// One iteration of step 15's loop: "Backpressure must be enforced: while
/// WritableStreamDefaultWriterGetDesiredSize(writer) is <= 0 or is null, the
/// user agent must not read from reader." So the pipe waits for the writer's
/// ready promise only while the desired size is <= 0, and otherwise reads at
/// once - as Blink (PipeToEngine::HandleNextEvent, core/streams/
/// pipe_to_engine.cc) and Gecko (PipeToPump::Read, dom/streams/
/// ReadableStreamPipeTo.cpp) both do; step 15 leaves the timing to the
/// implementation ("in parallel but not really"). Waiting a microtask for an
/// already-resolved ready promise let a new source's start reaction run
/// first: its pull ran with no read pending, and the pipe's read then pulled
/// again - one pull too many, which streams/transferable/readable-stream.html
/// ('cancel should be propagated to the original', 'cancel should abort a
/// pending read()') counts: Chrome 158, Firefox 160 and Safari 27.2 pass both.
/// A null desired size (the destination errored, or an abort is queued) is
/// left to the writer's closed-promise reaction, as both engines leave it.
fn pipeStep(state: *PipeState) void {
    if (state.shutting_down) return;
    const writer = sw.writerOf(state.writer) orelse return;
    if (writer.stream == null) return;
    const desired = sw.writerGetDesiredSize(writer) orelse return;
    if (desired > 0) return pipeRead(state);
    const realm = Realm.of(state.source) catch return;
    if (state.waits_for_ready) return;
    state.waits_for_ready = true;
    pipeWait(realm, state, .ready, &writer.ready_promise);
}

/// Read one chunk from the source.
fn pipeRead(state: *PipeState) void {
    if (state.shutting_down) return;
    const realm = Realm.of(state.source) catch return;
    const reader = readerOf(state.reader) orelse return;
    if (reader.stream == null) return;
    defaultReaderRead(realm, reader, .{ .own = .{ .ctx = state.retain(), .vtable = &pipe_read_vtable } });
}

const pipe_read_vtable = ReadRequest.VTable{
    .chunk = pipeReadChunk,
    .close = pipeReadClose,
    .err = pipeReadError,
    .drop = pipeReadDrop,
};

fn pipeReadChunk(ctx: *anyopaque, realm: Realm, chunk: Value) void {
    const state: *PipeState = @ptrCast(@alignCast(ctx));
    defer state.release();
    // Step 15, "shutdown must stop activity": a pending read fulfilled
    // after shutdown does not start another write.
    if (state.shutting_down or !state.whole()) return;
    // Step 15's asynchronous activity: enqueue must return before author
    // write code runs. Blink's PipeToReadRequest::ChunkSteps likewise queues
    // the write and retains its chunk (core/streams/pipe_to_engine.cc).
    // All three browsers pass streams/piping/general-addition.any.js:
    // https://wpt.fyi/results/streams/piping/general-addition.any.html
    invariant.assert(!state.write_pending, @src());
    state.pending_chunk = js.clone(chunk) catch return;
    state.write_pending = true;
    // The realm microtask contract forbids a checkpoint inside the handoff,
    // including for a native producer with no JavaScript frame on the stack.
    // Exactly one run/drop owns this reference. On failure the engine took
    // nothing; release the same chunk and reference without running script.
    // Until then the pipe is held: the enqueue that gave the chunk may have
    // been the last to reach it.
    _ = state.retain();
    state.in_flight = js.Hold.take(state.writer) catch return pipeContinueDropped(state);
    engine.queueRealmMicrotask(realm.ctx, &pipe_continue_steps, state) catch {
        pipeContinueDropped(state);
    };
}

/// Take the hold of the chunk whose microtask runs: the caller gives it when
/// its steps are over, and a chunk they read has a hold of its own.
fn pipeLanded(state: *PipeState) ?js.Hold {
    const hold = state.in_flight;
    state.in_flight = null;
    return hold;
}

const pipe_continue_steps: engine.PromiseReactionSteps = .{
    .fulfilled = pipeContinue,
    .dropped = pipeContinueDropped,
};

fn pipeContinue(ctx: ?*anyopaque, _: runtime.JSValue) void {
    const state: *PipeState = @ptrCast(@alignCast(ctx.?));
    defer state.release();
    const landed = pipeLanded(state);
    defer if (landed) |hold| hold.give();
    const chunk = state.pending_chunk.?;
    state.pending_chunk = null;
    // Step 15, shutdown step 3: only the queued interval is pending here.
    // With no newer spec involved, follow Blink and WebKit: both clear their
    // pending-read flag before invoking the sink and install the last-write
    // promise afterward. A first write that synchronously aborts therefore
    // allows cancellation before that write settles (Q7, engine-source evidence).
    // Blink PipeToEngine::ReadRequestChunkStepsBody :365-377;
    // WebKit StreamPipeToState::doWrite :393-400, waitForPendingReadAndWrite :602-663.
    state.write_pending = false;
    if (!state.whole()) return js.dispose(chunk);
    defer {
        if (state.shutdown_waiting_for_chunk) {
            state.shutdown_waiting_for_chunk = false;
            pipeAfterWrites(state);
        } else {
            pipeStep(state);
        }
    }
    defer js.dispose(chunk);
    // Step 15 permits only already-read chunks during shutdown, and only
    // while the destination is writable (shutdown step 3).
    if (state.finalized or (state.shutting_down and !state.shutdown_waiting_for_chunk)) return;
    const realm = Realm.of(state.source) catch return;
    // Write the chunk; the write's outcome is observed through dest's state.
    const writer = sw.writerOf(state.writer) orelse return;
    if (writer.stream != null) {
        if (sw.pipeWrite(realm, writer, chunk)) |_| {
            state.wrote = true;
            state.write_count += 1;
        } else |_| {}
    }
}

fn pipeContinueDropped(ctx: ?*anyopaque) void {
    const state: *PipeState = @ptrCast(@alignCast(ctx.?));
    js.disposeOptional(&state.pending_chunk);
    state.write_pending = false;
    state.shutdown_waiting_for_chunk = false;
    const landed = pipeLanded(state);
    state.release();
    if (landed) |hold| hold.give();
}

fn pipeReadClose(ctx: *anyopaque, _: Realm) void {
    const state: *PipeState = @ptrCast(@alignCast(ctx));
    state.release();
}

fn pipeReadError(ctx: *anyopaque, _: Realm, _: Value) void {
    const state: *PipeState = @ptrCast(@alignCast(ctx));
    state.release();
}

fn pipeReadDrop(ctx: *anyopaque) void {
    const state: *PipeState = @ptrCast(@alignCast(ctx));
    state.release();
}

/// "Shutdown with an action".
fn pipeShutdownWithAction(state: *PipeState, action: PipeState.Action, original_error: ?Value) void {
    // Steps 1-2
    if (state.shutting_down) return;
    state.shutting_down = true;
    const kept = state.takeSignalHold();
    defer if (kept) |hold| hold.give();
    state.pending_action = action;
    if (original_error) |e| pipeKeepError(state, e);
    // Step 3: let queued writes finish first while dest is writable.
    pipeAfterWrites(state);
}

/// Keep the shutdown's error for the steps after the writes. One that could
/// not be kept (out of memory) is lost, as a failed hold of it always was: the
/// pipe then finalizes with none.
fn pipeKeepError(state: *PipeState, e: Value) void {
    if (!state.whole()) return;
    state.shutdown_error.set(state.allocator, e) catch {};
}

/// The shutdown's error, OWNED (dispose it), or null when it has none.
fn pipeError(state: *PipeState) ?Value {
    if (!state.shutdown_error.isSet() or !state.whole()) return null;
    return state.shutdown_error.getOrUndefined(.{ .ctx = state.source.ctx });
}

/// "Shutdown".
fn pipeShutdown(state: *PipeState, err: ?Value) void {
    if (state.shutting_down) return;
    state.shutting_down = true;
    const kept = state.takeSignalHold();
    defer if (kept) |hold| hold.give();
    state.pending_action = null;
    if (err) |e| pipeKeepError(state, e);
    pipeAfterWrites(state);
}

/// Step 3 of both shutdowns: wait for every read chunk to be written while
/// dest is writable and not closing, then continue.
fn pipeAfterWrites(state: *PipeState) void {
    const realm = Realm.of(state.source) catch return;
    const dest = sw.streamOf(state.dest).?;
    if (dest.state == .writable and !sw.closeQueuedOrInFlight(dest)) {
        // Step 3.1: an already-read chunk may still await its microtask.
        // Step 3.2 resumes once that promise is installed, not the prior
        // write's promise. WebKit's StreamPipeToState similarly waits for
        // a fulfilled read before its pending write and shutdown action.
        if (state.write_pending) {
            state.shutdown_waiting_for_chunk = true;
            return;
        }
        if (state.wrote) {
            // 3.2 "Wait until every chunk that has been read has been
            // written (i.e. the corresponding promises have settled)". The
            // pipe holds dest's writer, so no write request of dest that is
            // still pending comes after its own last one.
            state.waited_write_count = state.write_count;
            sw.reactToLastWrite(dest, pipeSettles(realm, state, &LastWrite.steps));
            return;
        }
    }
    pipeDoTheRest(state);
}

/// The pipe waits for something of its destination's to settle: `steps` are a
/// part of the state, keeping a reference to it, as `pipeWait`'s.
fn pipeSettles(realm: Realm, state: *PipeState, steps: *const PipeState.Reaction.Steps) *PipeState.Reaction {
    const reaction = &state.retain().settled;
    reaction.* = .init(realm.ctx, state.writer, steps);
    return reaction;
}

fn PipeSettled(comptime on_fulfilled: fn (*PipeState) void, comptime on_rejected: fn (*PipeState, Value) void) type {
    return struct {
        const steps: PipeState.Reaction.Steps = .{ .fulfilled = fulfilled, .rejected = rejected, .dropped = dropped };

        fn fulfilled(reaction: *PipeState.Reaction) void {
            const state: *PipeState = @fieldParentPtr("settled", reaction);
            defer state.release();
            if (state.whole()) on_fulfilled(state);
        }

        fn rejected(reaction: *PipeState.Reaction, reason: runtime.JSValue) void {
            const state: *PipeState = @fieldParentPtr("settled", reaction);
            const realm = reaction.realm;
            defer state.release();
            if (state.whole()) on_rejected(state, .{ .value = reason, .realm = realm });
        }

        fn dropped(reaction: *PipeState.Reaction) void {
            const state: *PipeState = @fieldParentPtr("settled", reaction);
            state.release();
        }
    };
}

const LastWrite = PipeSettled(pipeWritten, pipeWriteFailed);
const Close = PipeSettled(pipeClosed, pipeFinalizeWith);

fn pipeWriteFailed(state: *PipeState, _: Value) void {
    pipeWritten(state);
}

fn pipeClosed(state: *PipeState) void {
    const err = pipeError(state);
    defer if (err) |e| js.dispose(e);
    pipeFinalize(state, err);
}

fn pipeFinalizeWith(state: *PipeState, new_error: Value) void {
    pipeFinalize(state, new_error);
}

fn pipeWritten(state: *PipeState) void {
    // Another write may have started meanwhile; wait for that one too.
    if (state.write_count != state.waited_write_count) return pipeAfterWrites(state);
    pipeDoTheRest(state);
}

/// Steps 4-6 of "shutdown with an action", or step 4 of "shutdown".
fn pipeDoTheRest(state: *PipeState) void {
    const realm = Realm.of(state.source) catch return;
    const err = pipeError(state);
    defer if (err) |e| js.dispose(e);
    const action = state.pending_action orelse {
        pipeFinalize(state, err);
        return;
    };
    const p: ?Value = switch (action) {
        .abort_dest => blk: {
            const e = err orelse break :blk null;
            break :blk sw.abort(realm, state.dest, e) catch null;
        },
        .cancel_source => blk: {
            const e = err orelse break :blk null;
            break :blk cancel(realm, state.source, e) catch null;
        },
        .close_dest => return sw.pipeClose(realm, sw.writerOf(state.writer).?, pipeSettles(realm, state, &Close.steps)),
        .abort_both => pipeAbortBoth(realm, state, err),
        .none => realm.promiseResolvedWithUndefined() catch null,
    };
    const promise = p orelse {
        pipeFinalize(state, err);
        return;
    };
    defer js.dispose(promise);
    // Steps 5-6: finalize with the original error, or the action's error.
    realm.reactOn(promise, state.writer, PipeState, state.retain(), pipeActionFulfilled, pipeActionRejected, pipeDropped) catch {
        state.refs -= 1;
        pipeFinalize(state, err);
    };
}

/// "Getting a promise to wait for all" of the abort algorithm's actions.
fn pipeAbortBoth(realm: Realm, state: *PipeState, err: ?Value) ?Value {
    const e = err orelse (realm.undefinedValue() catch return null);
    defer if (err == null) js.dispose(e);
    const dest = sw.streamOf(state.dest).?;
    const source = streamSlots(state.source);
    const a = if (dest.state == .writable) sw.abort(realm, state.dest, e) catch null else realm.promiseResolvedWithUndefined() catch null;
    const b = if (source.state == .readable) cancel(realm, state.source, e) catch null else realm.promiseResolvedWithUndefined() catch null;
    return waitForAll(realm, state, &.{ a, b });
}

/// WebIDL "get a promise for waiting for all" of `promises` (each owned and
/// consumed), for the pipe's two actions. Owned result.
fn waitForAll(realm: Realm, state: *PipeState, promises: []const ?Value) ?Value {
    defer for (promises) |maybe| if (maybe) |p| js.dispose(p);
    const allocator = state.allocator;
    const all = allocator.create(WaitAll) catch return null;
    all.* = .{ .deferred = Deferred.init(realm) catch {
        allocator.destroy(all);
        return null;
    }, .allocator = allocator, .realm = realm, .remaining = 1, .pipe = state.retain() };
    for (promises) |maybe| {
        const p = maybe orelse continue;
        all.remaining += 1;
        realm.reactOn(p, state.writer, WaitAll, all, WaitAll.fulfilled, WaitAll.rejected, WaitAll.done) catch {
            all.remaining -= 1;
        };
    }
    // Handed out: the reactions only settle it (Deferred.takePromise), and it
    // is traced from the pipe's writer while they wait.
    const result = all.deferred.takePromise();
    state.actions = all;
    all.deferred.keepCapabilityTraced(state.writer);
    WaitAll.fulfilled(all, undefined);
    return result;
}

const WaitAll = struct {
    deferred: Deferred,
    allocator: std.mem.Allocator,
    realm: Realm,
    remaining: usize,
    rejected_once: bool = false,
    /// Whose actions these are: a reference of its own.
    pipe: *PipeState,

    fn done(self: *WaitAll) void {
        self.remaining -= 1;
        if (self.remaining > 0) return;
        const pipe = self.pipe;
        pipe.actions = null;
        self.deferred.deinit();
        self.allocator.destroy(self);
        pipe.release();
    }

    fn fulfilled(self: *WaitAll, _: Value) void {
        if (self.remaining == 1 and !self.rejected_once) self.deferred.resolveUndefined(self.realm);
        self.done();
    }

    fn rejected(self: *WaitAll, reason: Value) void {
        if (!self.rejected_once) {
            self.rejected_once = true;
            self.deferred.reject(self.realm, reason);
        }
        self.done();
    }
};

fn pipeActionFulfilled(state: *PipeState, _: Value) void {
    defer state.release();
    pipeClosed(state);
}

fn pipeActionRejected(state: *PipeState, new_error: Value) void {
    defer state.release();
    pipeFinalize(state, new_error);
}

/// "Finalize", optionally with an error.
fn pipeFinalize(state: *PipeState, err: ?Value) void {
    if (state.finalized) return;
    state.finalized = true;
    const realm = Realm.of(state.source) catch return;
    // Released, the reader and the writer have only each other, and what the
    // writer traces would go with a collection before steps 5-6: the promise is
    // held until they have settled it.
    if (state.promise) |*promise| promise.holdCapabilityStrongly();
    // (The pipe is over: a wait of its own has nothing left to do, and the
    // releases, which reject what it waits for, would only queue it.)
    // Step 1: Perform ! WritableStreamDefaultWriterRelease(writer).
    if (sw.writerOf(state.writer)) |w| {
        pipeStopWaiting(state, .ready, &w.ready_promise);
        pipeStopWaiting(state, .dest_closed, &w.closed_promise);
        if (w.stream != null) sw.writerRelease(state.writer);
    }
    // Steps 2-3: release the reader.
    if (readerOf(state.reader)) |r| {
        pipeStopWaiting(state, .source_closed, &r.closed_promise);
        if (r.stream != null) defaultReaderRelease(realm, state.reader);
    }
    // Step 4: If signal is not undefined, remove abortAlgorithm from signal.
    state.leaveSignal();
    // Steps 5-6
    if (state.promise) |promise| if (err) |e| promise.reject(realm, e) else promise.resolveUndefined(realm);
    // The error has done its work; and the two ends are each other's no longer.
    state.shutdown_error.clear(state.allocator);
    if (state.whole()) {
        sw.writerOf(state.writer).?.pipe = null;
        js.forgetBoth(state.source, js.slot.pipe_destination, state.dest, js.slot.pipe_source);
    }
}

// ============================================================================
// ReadableStreamDefaultTee (§ 4.9.1)
// ============================================================================

const DefaultTee = struct {
    allocator: std.mem.Allocator,
    stream: *runtime.Instance,
    reader: *runtime.Instance,
    clone_for_branch2: bool,
    reading: bool = false,
    read_again: bool = false,
    canceled1: bool = false,
    canceled2: bool = false,
    branch1: ?*runtime.Instance = null,
    branch2: ?*runtime.Instance = null,
    /// Handed over (Deferred.handOver): read while it is pending (`teeCancel`).
    cancel_promise: Deferred,
    /// reason1 and reason2, traced with cancelPromise from the branch that is
    /// not canceled yet (`TeeBranch.traceBranch`).
    reasons: [2]js.Kept = .{ .{}, .{} },
    /// The reaction to the reader's [[closedPromise]], which errors the
    /// branches when the source errors: a part of this state, which it keeps
    /// while it waits. It holds nothing else: what can error the source reaches
    /// the reader and both branches by edges (`teeBranches`), and a source
    /// nobody can reach goes with them.
    closed_wait: runtime.InternalPromise.Reaction = undefined,
    /// Holders of this state, each letting go once: each branch's source
    /// (until its algorithms are cleared - closed, errored or cancelled), the
    /// reaction to the reader's closed promise, a read in flight, a chunk's
    /// queued microtask, and `defaultTee` while it builds the branches. The
    /// last to let go frees it - mirroring PipeState.
    refs: usize = 1,

    fn retain(self: *DefaultTee) *DefaultTee {
        self.refs += 1;
        return self;
    }

    fn release(self: *DefaultTee) void {
        releaseTee(DefaultTee, self);
    }
};

/// Let go of a tee's state; the last holder frees it.
fn releaseTee(comptime T: type, state: *T) void {
    state.refs -= 1;
    if (state.refs > 0) return;
    for (&state.reasons) |*reason| reason.clear(state.allocator);
    state.cancel_promise.deinit();
    state.allocator.destroy(state);
}

/// A tee branch's source: pull and cancel route to the shared tee state.
const TeeBranch = struct {
    tee: *anyopaque,
    second: bool,
    byte: bool,

    fn start(_: ?*anyopaque, realm: Realm, _: *runtime.Instance) js.Error!js.Started {
        return .{ .normal = try realm.undefinedValue() };
    }

    fn pull(ctx: ?*anyopaque, realm: Realm, _: *runtime.Instance) js.Error!js.Promised {
        const self: *TeeBranch = @ptrCast(@alignCast(ctx.?));
        if (self.byte) {
            byteTeePull(realm, @ptrCast(@alignCast(self.tee)), self.second);
        } else {
            defaultTeePull(realm, @ptrCast(@alignCast(self.tee)));
        }
        return .resolved;
    }

    fn cancelBranch(ctx: ?*anyopaque, realm: Realm, _: *runtime.Instance, reason: Value) js.Error!Value {
        const self: *TeeBranch = @ptrCast(@alignCast(ctx.?));
        if (self.byte) return teeCancel(ByteTee, realm, @ptrCast(@alignCast(self.tee)), self.second, reason);
        return teeCancel(DefaultTee, realm, @ptrCast(@alignCast(self.tee)), self.second, reason);
    }

    fn deinitBranch(ctx: ?*anyopaque, allocator: std.mem.Allocator) void {
        const self: *TeeBranch = @ptrCast(@alignCast(ctx.?));
        const state = self.tee;
        const byte = self.byte;
        allocator.destroy(self);
        // This branch no longer reaches the tee's state.
        if (byte) releaseTee(ByteTee, @ptrCast(@alignCast(state))) else releaseTee(DefaultTee, @ptrCast(@alignCast(state)));
    }

    /// The branch's controller keeps the tee's source stream, which its pull
    /// reads (Blink: a branch's algorithms trace the TeeEngine, which traces
    /// the stream); the source keeps the branches back (`teeBranches`).
    fn attach(ctx: ?*anyopaque, controller: *runtime.Instance) error{OutOfMemory}!void {
        const self: *TeeBranch = @ptrCast(@alignCast(ctx.?));
        const source = if (self.byte) @as(*ByteTee, @ptrCast(@alignCast(self.tee))).stream else @as(*DefaultTee, @ptrCast(@alignCast(self.tee))).stream;
        try js.keepFrom(controller, source, js.slot.source);
    }

    /// While a branch has its algorithms it keeps the tee's cancelPromise,
    /// which either branch's cancel() may return, and the reason that the
    /// other was canceled with: pending until both are canceled, they are no
    /// roots for as long as one is read (Blink's TeeEngine traces
    /// cancel_promise_ and reason_[0..1], tee_engine.h). A strong hold of a
    /// reason kept, through a branch canceled while the other waits, the
    /// stream and - its document destroyed - its realm (lane leak2).
    fn traceBranch(ctx: ?*anyopaque, tracer: *engine.Tracer) void {
        const self: *TeeBranch = @ptrCast(@alignCast(ctx.?));
        if (self.byte) traceTee(@as(*ByteTee, @ptrCast(@alignCast(self.tee))), tracer) else traceTee(@as(*DefaultTee, @ptrCast(@alignCast(self.tee))), tracer);
    }

    fn traceTee(state: anytype, tracer: *engine.Tracer) void {
        state.cancel_promise.traceCapability(tracer);
        for (state.reasons) |reason| reason.trace(tracer);
    }

    const vtable = Source.VTable{ .start = start, .pull = pull, .cancel = cancelBranch, .deinit = deinitBranch, .attach = attach, .trace = traceBranch };
};

/// ReadableStreamTee(stream, cloneForBranch2).
/// Returns the two branches.
pub fn tee(realm: Realm, stream_instance: *runtime.Instance, clone_for_branch2: bool) ![2]*runtime.Instance {
    const stream = streamSlots(stream_instance);
    // Step 3: a byte stream tees as bytes.
    if (byteControllerOf(stream.controller.?) != null) return byteTee(realm, stream_instance);
    return defaultTee(realm, stream_instance, clone_for_branch2);
}

fn defaultTee(realm: Realm, stream_instance: *runtime.Instance, clone_for_branch2: bool) ![2]*runtime.Instance {
    const allocator = streamSlots(stream_instance).allocator;
    // Step 3: Let reader be ? AcquireReadableStreamDefaultReader(stream).
    const reader = try acquireReaderFor(stream_instance, .default);
    // Steps 4-12.
    var cancel_promise = try Deferred.init(realm);
    cancel_promise.handOver();
    const state = allocator.create(DefaultTee) catch |err| {
        cancel_promise.deinit();
        return err;
    };
    state.* = .{ .allocator = allocator, .stream = stream_instance, .reader = reader, .clone_for_branch2 = clone_for_branch2, .cancel_promise = cancel_promise };
    // Building the branches holds the state; each branch and the reaction
    // below hold their own from here.
    defer state.release();
    // Steps 16-18: the branches.
    state.branch1 = try createReadableStream(realm, stream_instance.ctx, try teeSource(allocator, state, false, false), 1, .one, null);
    state.branch2 = try createReadableStream(realm, stream_instance.ctx, try teeSource(allocator, state, true, false), 1, .one, null);
    try teeBranches(stream_instance, state.branch1.?, state.branch2.?);
    state.cancel_promise.keepCapabilityTraced(state.branch2.?);
    // Step 19: upon rejection of reader.[[closedPromise]], error both branches.
    state.retain().closed_wait = .init(realm.ctx, reader, &default_tee_closed_steps);
    readerSlots(reader).closed_promise.react(&state.closed_wait);
    // Step 20
    return .{ state.branch1.?, state.branch2.? };
}

/// The source stream keeps both branches (Blink's TeeEngine traces
/// branch_[0] and branch_[1]): the tee enqueues into them for as long as the
/// source lives, and an unread branch lives as long as its source, as in
/// Chrome. The branches keep the source back (`TeeBranch.attach`).
/// Fails when an edge could not be drawn (lane traceerr1): the tee fails.
fn teeBranches(source: *runtime.Instance, branch1: *runtime.Instance, branch2: *runtime.Instance) error{OutOfMemory}!void {
    engine.traceChildChecked(source, branch1, js.slot.tee_branch1) catch return error.OutOfMemory;
    engine.traceChildChecked(source, branch2, js.slot.tee_branch2) catch return error.OutOfMemory;
}

/// The branches are about to be closed or errored, which clears the algorithms
/// that trace the tee's cancelPromise (`TeeBranch.traceBranch`): it is held
/// until the same steps have settled it.
fn holdCancelPromise(state: anytype) void {
    state.cancel_promise.holdCapabilityStrongly();
}

/// A branch's source, holding the tee's state until the branch's algorithms
/// are cleared (`TeeBranch.deinitBranch`).
fn teeSource(allocator: std.mem.Allocator, state: anytype, second: bool, byte: bool) !Source {
    const branch = try allocator.create(TeeBranch);
    branch.* = .{ .tee = state.retain(), .second = second, .byte = byte };
    return .{ .ctx = branch, .vtable = &TeeBranch.vtable };
}

const default_tee_closed_steps: runtime.InternalPromise.Reaction.Steps = .{ .fulfilled = defaultTeeClosedEnded, .rejected = defaultTeeClosedRejected, .dropped = defaultTeeClosedEnded };

/// The reaction ends with nothing to do - the source closed, or it was dropped:
/// its reference goes.
fn defaultTeeClosedEnded(reaction: *runtime.InternalPromise.Reaction) void {
    const state: *DefaultTee = @fieldParentPtr("closed_wait", reaction);
    state.release();
}

fn defaultTeeClosedRejected(reaction: *runtime.InternalPromise.Reaction, reason: runtime.JSValue) void {
    defer defaultTeeClosedEnded(reaction);
    const state: *DefaultTee = @fieldParentPtr("closed_wait", reaction);
    const realm = Realm.of(state.stream) catch return;
    const r: Value = .{ .value = reason, .realm = reaction.realm };
    holdCancelPromise(state);
    // 19.1-19.3
    defaultControllerError(realm, streamSlots(state.branch1.?).controller.?, r);
    defaultControllerError(realm, streamSlots(state.branch2.?).controller.?, r);
    if (!state.canceled1 or !state.canceled2) state.cancel_promise.resolveUndefined(realm);
}

/// Step 13: pullAlgorithm.
fn defaultTeePull(realm: Realm, state: *DefaultTee) void {
    // 13.1 Already reading: read again afterwards.
    if (state.reading) {
        state.read_again = true;
        return;
    }
    // 13.2
    state.reading = true;
    // 13.3-13.4 - the read holds the state until one of its steps runs.
    const reader = readerOf(state.reader) orelse return;
    if (reader.stream == null) return;
    defaultReaderRead(realm, reader, .{ .own = .{ .ctx = state.retain(), .vtable = &default_tee_read_vtable } });
}

const default_tee_read_vtable = ReadRequest.VTable{
    .chunk = defaultTeeChunk,
    .close = defaultTeeClose,
    .err = defaultTeeError,
    .drop = defaultTeeDrop,
};

fn defaultTeeDrop(ctx: *anyopaque) void {
    const state: *DefaultTee = @ptrCast(@alignCast(ctx));
    state.release();
}

const TeeChunk = struct {
    state: *DefaultTee,
    chunk: Value,
    /// The source stream - and through its edges both branches - until the
    /// microtask has enqueued the chunk into them.
    hold: js.Hold,

    /// Its microtask never ran (js.queueMicrotask): the chunk, the task and
    /// its hold on the tee go.
    fn dropped(task: *TeeChunk) void {
        const state = task.state;
        const hold = task.hold;
        js.dispose(task.chunk);
        state.allocator.destroy(task);
        state.release();
        hold.give();
    }
};

fn defaultTeeChunk(ctx: *anyopaque, realm: Realm, chunk: Value) void {
    const state: *DefaultTee = @ptrCast(@alignCast(ctx));
    // 1. Queue a microtask for the rest. The read's hold on the state passes
    // to the microtask.
    // A chunk whose stream could not be held is dropped, as one with no
    // memory for its task (lane traceerr1).
    const hold = js.Hold.take(state.stream) catch return state.release();
    const task = state.allocator.create(TeeChunk) catch {
        hold.give();
        return state.release();
    };
    task.* = .{ .state = state, .chunk = js.clone(chunk) catch {
        state.allocator.destroy(task);
        hold.give();
        return state.release();
    }, .hold = hold };
    js.queueMicrotask(realm, TeeChunk, task, defaultTeeChunkMicrotask, TeeChunk.dropped);
}

fn defaultTeeChunkMicrotask(task: *TeeChunk) void {
    const state = task.state;
    const hold = task.hold;
    defer {
        js.dispose(task.chunk);
        state.allocator.destroy(task);
        state.release();
        hold.give();
    }
    if (!hold.alive()) return;
    const realm = Realm.of(state.stream) catch return;
    // 1.1 Set readAgain to false.
    state.read_again = false;
    // 1.2-1.3 Clone before either enqueue, so an abrupt completion errors
    // both branches before either receives the chunk. Chrome and Safari
    // implement this for Fetch bodies; Firefox still shares the chunk.
    // https://wpt.fyi/results/fetch/api/response/response-clone.any.html?sha=df642c4142
    // Blink's TeeEngine::ChunkStepsBody uses this same completion boundary.
    var clone = TeeClone{ .realm = realm.ctx, .chunk = task.chunk.value };
    defer if (clone.value) |value| value.release();
    if (!state.canceled2 and state.clone_for_branch2) {
        const failure = engine.completionOf(realm.ctx, TeeClone.steps, &clone) catch return;
        if (failure) |exception| {
            defer exception.release();
            const reason = Value{ .value = exception.value, .realm = realm.ctx };
            holdCancelPromise(state);
            defaultControllerError(realm, streamSlots(state.branch1.?).controller.?, reason);
            defaultControllerError(realm, streamSlots(state.branch2.?).controller.?, reason);
            const canceled = cancel(realm, state.stream, reason) catch return;
            defer js.dispose(canceled);
            state.cancel_promise.resolve(realm, canceled);
            return;
        }
    }
    // 1.4-1.5 Enqueue the chunk to each branch not canceled.
    if (!state.canceled1) {
        if (defaultControllerEnqueueCompletion(realm, streamSlots(state.branch1.?).controller.?, task.chunk) catch null) |e| js.dispose(e);
    }
    if (!state.canceled2) {
        const chunk2 = if (clone.value) |value| Value{ .value = value.value, .realm = realm.ctx } else task.chunk;
        if (defaultControllerEnqueueCompletion(realm, streamSlots(state.branch2.?).controller.?, chunk2) catch null) |e| js.dispose(e);
    }
    // 1.6-1.7
    state.reading = false;
    if (state.read_again) defaultTeePull(realm, state);
}

/// Streams StructuredClone: non-storage serialization and deserialization
/// in the current realm. An empty transfer list neither detaches buffers
/// nor transfers platform objects. The result belongs to the chunk step.
const TeeClone = struct {
    realm: runtime.Context,
    chunk: runtime.JSValue,
    value: ?engine.Owned = null,

    fn steps(data: ?*anyopaque) engine.Error!void {
        const self: *TeeClone = @ptrCast(@alignCast(data.?));
        var serialized = try engine.structuredSerializeWithTransfer(self.realm, self.chunk, &.{}, noTransfer, null, self.realm.allocator);
        defer serialized.deinit(self.realm.allocator);
        self.value = try engine.structuredDeserializeWithOptions(self.realm, serialized.serialized, .{ .array_buffers = serialized.array_buffers, .shared_memory = serialized.shared_memory, .attachments = serialized.attachments });
    }

    fn noTransfer(_: ?*anyopaque, _: *runtime.Instance) runtime.TransferableState {
        return .not_transferable;
    }
};

fn defaultTeeClose(ctx: *anyopaque, realm: Realm) void {
    const state: *DefaultTee = @ptrCast(@alignCast(ctx));
    defer state.release();
    holdCancelPromise(state);
    // Close steps 1-4
    state.reading = false;
    if (!state.canceled1) defaultControllerClose(realm, streamSlots(state.branch1.?).controller.?);
    if (!state.canceled2) defaultControllerClose(realm, streamSlots(state.branch2.?).controller.?);
    if (!state.canceled1 or !state.canceled2) state.cancel_promise.resolveUndefined(realm);
}

fn defaultTeeError(ctx: *anyopaque, _: Realm, _: Value) void {
    const state: *DefaultTee = @ptrCast(@alignCast(ctx));
    // Error steps 1: Set reading to false.
    state.reading = false;
    state.release();
}

/// Steps 14-15 (cancel1Algorithm / cancel2Algorithm), for both tee kinds.
fn teeCancel(comptime T: type, realm: Realm, state: *T, second: bool, reason: Value) js.Error!Value {
    // 4, first: cancelPromise, while its capability keeps it. A source that
    // has closed has resolved it with undefined, and a branch with a chunk
    // left may be canceled after that: what is returned then is not told from
    // it (`cancel` hands on a promise of its own).
    const result = if (state.cancel_promise.isPending())
        state.cancel_promise.pendingPromise() orelse return error.OutOfMemory
    else
        try realm.promiseResolvedWithUndefined();
    errdefer js.dispose(result);
    // 1-2: record this branch's cancelation.
    try state.reasons[@intFromBool(second)].set(state.allocator, reason);
    if (second) state.canceled2 = true else state.canceled1 = true;
    // 3: both canceled: cancel the stream with the composite reason.
    if (state.canceled1 and state.canceled2) {
        const reason1 = state.reasons[0].getOrUndefined(realm);
        defer js.dispose(reason1);
        const reason2 = state.reasons[1].getOrUndefined(realm);
        defer js.dispose(reason2);
        const composite = try js.arrayFrom(realm, &.{ reason1, reason2 });
        defer js.dispose(composite);
        const cancel_result = try cancel(realm, state.stream, composite);
        defer js.dispose(cancel_result);
        state.cancel_promise.resolve(realm, cancel_result);
    }
    return result;
}

// ============================================================================
// ReadableByteStreamTee (§ 4.9.1)
// ============================================================================

const ByteTee = struct {
    allocator: std.mem.Allocator,
    stream: *runtime.Instance,
    reader: *runtime.Instance,
    reading: bool = false,
    read_again_for_branch1: bool = false,
    read_again_for_branch2: bool = false,
    canceled1: bool = false,
    canceled2: bool = false,
    branch1: ?*runtime.Instance = null,
    branch2: ?*runtime.Instance = null,
    /// Handed over (Deferred.handOver): read while it is pending (`teeCancel`).
    cancel_promise: Deferred,
    /// reason1 and reason2, traced with cancelPromise from the branch that is
    /// not canceled yet (`TeeBranch.traceBranch`).
    reasons: [2]js.Kept = .{ .{}, .{} },
    /// Holders, as DefaultTee's - with a reaction per reader it has had
    /// (forwardReaderError), and BYOB reads in flight.
    refs: usize = 1,

    fn retain(self: *ByteTee) *ByteTee {
        self.refs += 1;
        return self;
    }

    fn release(self: *ByteTee) void {
        releaseTee(ByteTee, self);
    }
};

fn byteTee(realm: Realm, stream_instance: *runtime.Instance) ![2]*runtime.Instance {
    const allocator = streamSlots(stream_instance).allocator;
    // Step 3
    const reader = try acquireReaderFor(stream_instance, .default);
    // Steps 4-13.
    var cancel_promise = try Deferred.init(realm);
    cancel_promise.handOver();
    const state = allocator.create(ByteTee) catch |err| {
        cancel_promise.deinit();
        return err;
    };
    state.* = .{ .allocator = allocator, .stream = stream_instance, .reader = reader, .cancel_promise = cancel_promise };
    // Building the branches holds the state; each branch and each reaction
    // hold their own from here.
    defer state.release();
    // Steps 21-23
    state.branch1 = try createReadableByteStream(realm, stream_instance.ctx, try teeSource(allocator, state, false, true));
    state.branch2 = try createReadableByteStream(realm, stream_instance.ctx, try teeSource(allocator, state, true, true));
    try teeBranches(stream_instance, state.branch1.?, state.branch2.?);
    state.cancel_promise.keepCapabilityTraced(state.branch2.?);
    // Step 24: Perform forwardReaderError, given reader.
    byteTeeForwardReaderError(realm, state, reader);
    // Step 25
    return .{ state.branch1.?, state.branch2.? };
}

const ForwardError = struct {
    state: *ByteTee,
    /// Alive while the reaction's steps run, as their object: a freed reader's
    /// address reissued to the next one never passes step 14.1.1's identity
    /// test. While the reaction waits it holds nothing (`DefaultTee.closed_wait`);
    /// a reader the tee released and nobody kept ends it, unrun.
    this_reader: *runtime.Instance,
    /// The reaction, whose memory this record is.
    reaction: runtime.InternalPromise.Reaction,

    /// The record and its reference on the tee go.
    fn finish(ctx: *ForwardError) void {
        const state = ctx.state;
        state.allocator.destroy(ctx);
        state.release();
    }
};

/// Step 14: forwardReaderError(thisReader).
fn byteTeeForwardReaderError(realm: Realm, state: *ByteTee, this_reader: *runtime.Instance) void {
    const ctx = state.allocator.create(ForwardError) catch return;
    ctx.* = .{ .state = state.retain(), .this_reader = this_reader, .reaction = .init(realm.ctx, this_reader, &forward_error_steps) };
    readerSlots(this_reader).closed_promise.react(&ctx.reaction);
}

const forward_error_steps: runtime.InternalPromise.Reaction.Steps = .{ .fulfilled = forwardErrorEnded, .rejected = forwardErrorRejected, .dropped = forwardErrorEnded };

/// The reaction ends with nothing to forward - the reader's stream closed, or
/// it was dropped: its record goes.
fn forwardErrorEnded(reaction: *runtime.InternalPromise.Reaction) void {
    const ctx: *ForwardError = @fieldParentPtr("reaction", reaction);
    ctx.finish();
}

fn forwardErrorRejected(reaction: *runtime.InternalPromise.Reaction, reason: runtime.JSValue) void {
    const ctx: *ForwardError = @fieldParentPtr("reaction", reaction);
    const state = ctx.state;
    const r: Value = .{ .value = reason, .realm = reaction.realm };
    defer ctx.finish();
    // 14.1.1 If thisReader is not reader, return.
    if (ctx.this_reader != state.reader) return;
    // (The tee's own reader keeps its stream, and that both branches.)
    const realm = Realm.of(state.stream) catch return;
    holdCancelPromise(state);
    // 14.1.2-14.1.4
    byteControllerError(realm, streamSlots(state.branch1.?).controller.?, r);
    byteControllerError(realm, streamSlots(state.branch2.?).controller.?, r);
    if (!state.canceled1 or !state.canceled2) state.cancel_promise.resolveUndefined(realm);
}

/// Steps 17-18: pull1Algorithm / pull2Algorithm.
fn byteTeePull(realm: Realm, state: *ByteTee, second: bool) void {
    // 1: already reading: read again for this branch afterwards.
    if (state.reading) {
        if (second) state.read_again_for_branch2 = true else state.read_again_for_branch1 = true;
        return;
    }
    // 2
    state.reading = true;
    // 3-5: a BYOB request on this branch means a BYOB read into its view.
    const branch = if (second) state.branch2.? else state.branch1.?;
    const byob_request = byteGetByobRequest(streamSlots(branch).controller.?);
    if (byob_request) |req| {
        if (byobRequestOf(req)) |slots| {
            if (viewOf(slots)) |view| {
                defer js.dispose(view);
                return byteTeePullWithByobReader(realm, state, view, second);
            }
        }
    }
    byteTeePullWithDefaultReader(realm, state);
}

/// Step 15: pullWithDefaultReader.
fn byteTeePullWithDefaultReader(realm: Realm, state: *ByteTee) void {
    // 15.1: switch from a BYOB reader back to a default reader.
    if (readerOf(state.reader)) |r| {
        if (r.kind == .byob) {
            byobReaderRelease(realm, state.reader);
            state.reader = acquireReaderFor(state.stream, .default) catch return;
            byteTeeForwardReaderError(realm, state, state.reader);
        }
    }
    // 15.2-15.3 - the read holds the state until one of its steps runs.
    const reader = readerOf(state.reader) orelse return;
    if (reader.stream == null) return;
    defaultReaderRead(realm, reader, .{ .own = .{ .ctx = state.retain(), .vtable = &byte_tee_read_vtable } });
}

const byte_tee_read_vtable = ReadRequest.VTable{
    .chunk = byteTeeDefaultChunk,
    .close = byteTeeDefaultClose,
    .err = byteTeeError,
    .drop = byteTeeDrop,
};

fn byteTeeDrop(ctx: *anyopaque) void {
    const state: *ByteTee = @ptrCast(@alignCast(ctx));
    state.release();
}

const ByteTeeChunk = struct {
    state: *ByteTee,
    chunk: Value,
    /// The source stream - and through its edges both branches - until the
    /// microtask has run.
    hold: js.Hold,
    /// For a BYOB read: which branch it filled.
    for_branch2: bool = false,
    byob: bool = false,

    /// Its microtask never ran (js.queueMicrotask): the chunk, the task and
    /// its hold on the tee go.
    fn dropped(task: *ByteTeeChunk) void {
        const state = task.state;
        const hold = task.hold;
        js.dispose(task.chunk);
        state.allocator.destroy(task);
        state.release();
        hold.give();
    }
};

fn byteTeeDefaultChunk(ctx: *anyopaque, realm: Realm, chunk: Value) void {
    const state: *ByteTee = @ptrCast(@alignCast(ctx));
    // The read's hold on the state passes to the microtask. A chunk whose
    // stream could not be held is dropped (lane traceerr1).
    const hold = js.Hold.take(state.stream) catch return state.release();
    const task = state.allocator.create(ByteTeeChunk) catch {
        hold.give();
        return state.release();
    };
    task.* = .{ .state = state, .chunk = js.clone(chunk) catch {
        state.allocator.destroy(task);
        hold.give();
        return state.release();
    }, .hold = hold };
    js.queueMicrotask(realm, ByteTeeChunk, task, byteTeeDefaultChunkMicrotask, ByteTeeChunk.dropped);
}

/// CloneAsUint8Array(O). Owned.
fn cloneAsUint8Array(view: Value) ?Value {
    const info = js.describeView(view) orelse return null;
    const buffer = js.viewBuffer(view) catch return null;
    defer js.dispose(buffer);
    const clone_buffer = cloneArrayBuffer(.{ .ctx = view.realm }, buffer, info.byte_offset, info.byte_length) orelse return null;
    defer js.dispose(clone_buffer);
    return js.newView(.uint8, clone_buffer, 0, info.byte_length) catch null;
}

fn byteTeeDefaultChunkMicrotask(task: *ByteTeeChunk) void {
    const state = task.state;
    const hold = task.hold;
    defer {
        js.dispose(task.chunk);
        state.allocator.destroy(task);
        state.release();
        hold.give();
    }
    if (!hold.alive()) return;
    const realm = Realm.of(state.stream) catch return;
    // 1.1-1.2
    state.read_again_for_branch1 = false;
    state.read_again_for_branch2 = false;
    // 1.3-1.4: the second branch gets a copy unless one is canceled.
    var chunk2: Value = task.chunk;
    var chunk2_owned = false;
    if (!state.canceled1 and !state.canceled2) {
        if (cloneAsUint8Array(task.chunk)) |copy| {
            chunk2 = copy;
            chunk2_owned = true;
        }
    }
    defer if (chunk2_owned) js.dispose(chunk2);
    // 1.5-1.6
    if (!state.canceled1) byteControllerEnqueue(realm, streamSlots(state.branch1.?).controller.?, task.chunk) catch {};
    if (!state.canceled2) byteControllerEnqueue(realm, streamSlots(state.branch2.?).controller.?, chunk2) catch {};
    // 1.7-1.9
    state.reading = false;
    if (state.read_again_for_branch1) {
        byteTeePull(realm, state, false);
    } else if (state.read_again_for_branch2) {
        byteTeePull(realm, state, true);
    }
}

fn byteTeeDefaultClose(ctx: *anyopaque, realm: Realm) void {
    const state: *ByteTee = @ptrCast(@alignCast(ctx));
    defer state.release();
    holdCancelPromise(state);
    // Close steps 1-6
    state.reading = false;
    const c1 = streamSlots(state.branch1.?).controller.?;
    const c2 = streamSlots(state.branch2.?).controller.?;
    if (!state.canceled1) byteControllerClose(realm, c1) catch {};
    if (!state.canceled2) byteControllerClose(realm, c2) catch {};
    if (byteControllerOf(c1).?.pending_pull_intos.len() > 0) byteRespond(realm, c1, 0) catch {};
    if (byteControllerOf(c2).?.pending_pull_intos.len() > 0) byteRespond(realm, c2, 0) catch {};
    if (!state.canceled1 or !state.canceled2) state.cancel_promise.resolveUndefined(realm);
}

fn byteTeeError(ctx: *anyopaque, _: Realm, _: Value) void {
    const state: *ByteTee = @ptrCast(@alignCast(ctx));
    state.reading = false;
    state.release();
}

const ByobTeeRead = struct {
    state: *ByteTee,
    for_branch2: bool,
};

/// Step 16: pullWithBYOBReader(view, forBranch2). `view` is borrowed.
fn byteTeePullWithByobReader(realm: Realm, state: *ByteTee, view: Value, for_branch2: bool) void {
    // 16.1: switch to a BYOB reader.
    if (readerOf(state.reader)) |r| {
        if (r.kind == .default) {
            defaultReaderRelease(realm, state.reader);
            state.reader = acquireReaderFor(state.stream, .byob) catch return;
            byteTeeForwardReaderError(realm, state, state.reader);
        }
    }
    const reader = readerOf(state.reader) orelse return;
    if (reader.stream == null) return;
    // The read holds the state until one of its steps runs.
    const ctx = state.allocator.create(ByobTeeRead) catch return;
    ctx.* = .{ .state = state.retain(), .for_branch2 = for_branch2 };
    // 16.5 Perform ! ReadableStreamBYOBReaderRead(reader, view, 1, readIntoRequest).
    byobReaderRead(realm, reader, view, 1, .{ .own = .{ .ctx = ctx, .vtable = &byob_tee_read_vtable } });
}

const byob_tee_read_vtable = ReadIntoRequest.VTable{
    .chunk = byobTeeChunk,
    .close = byobTeeClose,
    .err = byobTeeError,
    .drop = byobTeeDrop,
};

fn byobTeeDrop(ctx: *anyopaque) void {
    const read: *ByobTeeRead = @ptrCast(@alignCast(ctx));
    const state = read.state;
    state.allocator.destroy(read);
    state.release();
}

fn byobTeeChunk(ctx: *anyopaque, realm: Realm, chunk: Value) void {
    const read: *ByobTeeRead = @ptrCast(@alignCast(ctx));
    const state = read.state;
    const for_branch2 = read.for_branch2;
    state.allocator.destroy(read);
    // The read's hold on the state passes to the microtask. A chunk whose
    // stream could not be held is dropped (lane traceerr1).
    const hold = js.Hold.take(state.stream) catch return state.release();
    const task = state.allocator.create(ByteTeeChunk) catch {
        hold.give();
        return state.release();
    };
    task.* = .{ .state = state, .chunk = js.clone(chunk) catch {
        state.allocator.destroy(task);
        hold.give();
        return state.release();
    }, .hold = hold, .for_branch2 = for_branch2, .byob = true };
    js.queueMicrotask(realm, ByteTeeChunk, task, byobTeeChunkMicrotask, ByteTeeChunk.dropped);
}

fn byobTeeChunkMicrotask(task: *ByteTeeChunk) void {
    const state = task.state;
    const hold = task.hold;
    defer {
        js.dispose(task.chunk);
        state.allocator.destroy(task);
        state.release();
        hold.give();
    }
    if (!hold.alive()) return;
    const realm = Realm.of(state.stream) catch return;
    // 1.1-1.2
    state.read_again_for_branch1 = false;
    state.read_again_for_branch2 = false;
    // 1.3-1.4
    const byob_branch = if (task.for_branch2) state.branch2.? else state.branch1.?;
    const other_branch = if (task.for_branch2) state.branch1.? else state.branch2.?;
    const byob_canceled = if (task.for_branch2) state.canceled2 else state.canceled1;
    const other_canceled = if (task.for_branch2) state.canceled1 else state.canceled2;
    const byob_controller = streamSlots(byob_branch).controller.?;
    const other_controller = streamSlots(other_branch).controller.?;
    if (!other_canceled) {
        // 1.5: clone for the other branch.
        const cloned = cloneAsUint8Array(task.chunk) orelse return;
        defer js.dispose(cloned);
        if (!byob_canceled) byteRespondWithNewView(realm, byob_controller, task.chunk) catch {};
        byteControllerEnqueue(realm, other_controller, cloned) catch {};
    } else if (!byob_canceled) {
        // 1.6
        byteRespondWithNewView(realm, byob_controller, task.chunk) catch {};
    }
    // 1.7-1.9
    state.reading = false;
    if (state.read_again_for_branch1) {
        byteTeePull(realm, state, false);
    } else if (state.read_again_for_branch2) {
        byteTeePull(realm, state, true);
    }
}

fn byobTeeClose(ctx: *anyopaque, realm: Realm, chunk: ?Value) void {
    const read: *ByobTeeRead = @ptrCast(@alignCast(ctx));
    const state = read.state;
    const for_branch2 = read.for_branch2;
    state.allocator.destroy(read);
    defer state.release();
    holdCancelPromise(state);
    // Close steps 1-7
    state.reading = false;
    const byob_branch = if (for_branch2) state.branch2.? else state.branch1.?;
    const other_branch = if (for_branch2) state.branch1.? else state.branch2.?;
    const byob_canceled = if (for_branch2) state.canceled2 else state.canceled1;
    const other_canceled = if (for_branch2) state.canceled1 else state.canceled2;
    const byob_controller = streamSlots(byob_branch).controller.?;
    const other_controller = streamSlots(other_branch).controller.?;
    if (!byob_canceled) byteControllerClose(realm, byob_controller) catch {};
    if (!other_canceled) byteControllerClose(realm, other_controller) catch {};
    if (chunk) |view| {
        if (!byob_canceled) byteRespondWithNewView(realm, byob_controller, view) catch {};
        if (!other_canceled and byteControllerOf(other_controller).?.pending_pull_intos.len() > 0) byteRespond(realm, other_controller, 0) catch {};
    }
    if (!byob_canceled or !other_canceled) state.cancel_promise.resolveUndefined(realm);
}

fn byobTeeError(ctx: *anyopaque, _: Realm, _: Value) void {
    const read: *ByobTeeRead = @ptrCast(@alignCast(ctx));
    const state = read.state;
    state.reading = false;
    state.allocator.destroy(read);
    state.release();
}

// ============================================================================
// Async iteration (§ 4.2.5) over WebIDL's asynchronous iterator objects: the
// engine keeps the object's ongoing promise and is finished (WebIDL 3.7.10),
// and calls these steps for "get the next iteration result" and the
// asynchronous iterator return.
// ============================================================================

pub const AsyncIterator = struct {
    allocator: std.mem.Allocator,
    realm: Realm,
    /// A part of the stream, which the iterator object keeps: script may hold
    /// nothing but the iterator. A link between the two
    /// (engine.createAsyncIterator's `keeps`; Blink: the IterationSource traces
    /// reader_), never a root: a loop that waits for a chunk nobody can enqueue
    /// goes with its stream (lane str652).
    reader: *runtime.Instance,
    /// The reader's slot when the iterator was made: its realm's end frees the
    /// stream whoever keeps its wrapper, and the next algorithm that reads the
    /// stream a reader that was released (`acquireReaderFor`).
    generation: u64,
    prevent_cancel: bool,

    /// The reader, until it is released.
    fn readerInUse(self: *const AsyncIterator) ?*Reader {
        if (runtime.SlabAllocator.generationOf(self.reader) != self.generation) return null;
        const reader = readerSlots(self.reader);
        return if (reader.stream == null) null else reader;
    }
};

const async_iterator_steps: engine.AsyncIteratorSteps = .{
    .next = iteratorNextSteps,
    .@"return" = iteratorReturnSteps,
    .finalize = iteratorFinalize,
};

/// The asynchronous iterator initialization steps, and the iterator object.
/// Returns an owned object.
pub fn values(realm: Realm, stream_instance: *runtime.Instance, prevent_cancel: bool) !Value {
    const allocator = streamSlots(stream_instance).allocator;
    // Steps 1-2: Let reader be ? AcquireReadableStreamDefaultReader(stream).
    const reader = try acquireReaderFor(stream_instance, .default);
    const it = try allocator.create(AsyncIterator);
    errdefer allocator.destroy(it);
    // Steps 3-4
    it.* = .{ .allocator = allocator, .realm = realm, .reader = reader, .generation = runtime.SlabAllocator.generationOf(reader), .prevent_cancel = prevent_cancel };
    // The iterator object keeps the stream, whose part the reader is.
    const object = engine.createAsyncIterator(realm.ctx, &async_iterator_steps, it, runtime.lifetime.rootOf(reader)) catch |err| return js.fromEngineError(err);
    return .{ .value = object.take(), .realm = realm.ctx };
}

/// The iterator object was collected, or its realm ended.
fn iteratorFinalize(data: ?*anyopaque) void {
    const it: *AsyncIterator = @ptrCast(@alignCast(data.?));
    it.allocator.destroy(it);
}

/// § 4.2.5 "get the next iteration result": a promise for `{ value, done }`.
fn iteratorNextSteps(data: ?*anyopaque) engine.Error!engine.Owned {
    const it: *AsyncIterator = @ptrCast(@alignCast(data.?));
    // The reader is the iterator's; its stream only while not released.
    const realm = it.realm;
    // Step 1: Let reader be iterator's reader.
    // Step 2 asserts the reader still has its stream; one released under the
    // iterator rejects instead.
    const reader = it.readerInUse() orelse {
        const refused = realm.promiseRejectedWithTypeError("The iterator's reader was released") catch return error.OperationFailed;
        return .{ .value = refused.value };
    };
    // Steps 3-5: a promise, and the reader's read with the request that
    // settles it (Asked). The request names the reader and not the iterator:
    // the iterator object can be collected while its read is pending.
    var next: Asked = .{ .of = .next };
    defaultReaderRead(realm, reader, .{ .asked = &next });
    // Step 6: Return promise.
    const promise = next.promise catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else error.OperationFailed;
    return .{ .value = promise.value };
}

/// § 4.2.5 the asynchronous iterator return steps, given `arg`: a promise.
/// WebIDL then fulfills with `{ value: arg, done: true }`.
fn iteratorReturnSteps(data: ?*anyopaque, arg: runtime.JSValue) engine.Error!engine.Owned {
    const it: *AsyncIterator = @ptrCast(@alignCast(data.?));
    const realm = it.realm;
    // Step 1: Let reader be iterator's reader.
    const reader_instance = it.reader;
    // Step 2 asserts the reader still has its stream; one already released
    // has nothing to cancel.
    const reader = it.readerInUse() orelse {
        const resolved = realm.promiseResolvedWithUndefined() catch return error.OperationFailed;
        return .{ .value = resolved.value };
    };
    // Step 4: If iterator's prevent cancel is false:
    if (!it.prevent_cancel) {
        const reason: Value = .{ .value = arg, .realm = realm.ctx };
        // 4.1 Let result be ! ReadableStreamReaderGenericCancel(reader, arg).
        const result = readerGenericCancel(realm, reader, reason) catch return error.OperationFailed;
        // 4.2 Perform ! ReadableStreamDefaultReaderRelease(reader).
        defaultReaderRelease(realm, reader_instance);
        // 4.3 Return result.
        return .{ .value = result.value };
    }
    // Step 5: Perform ! ReadableStreamDefaultReaderRelease(reader).
    defaultReaderRelease(realm, reader_instance);
    // Step 6: Return a promise resolved with undefined.
    const resolved = realm.promiseResolvedWithUndefined() catch return error.OperationFailed;
    return .{ .value = resolved.value };
}

// ============================================================================
// Engine-provided sources (CreateReadableStream for Zig callers)
// ============================================================================

/// A source whose start does nothing and whose pull and cancel resolve.
pub const noop_source = Source{ .ctx = null, .vtable = &noop_source_vtable };

const noop_source_vtable = Source.VTable{
    .start = struct {
        fn f(_: ?*anyopaque, realm: Realm, _: *runtime.Instance) js.Error!js.Started {
            return .{ .normal = try realm.undefinedValue() };
        }
    }.f,
    .pull = struct {
        fn f(_: ?*anyopaque, _: Realm, _: *runtime.Instance) js.Error!js.Promised {
            return .resolved;
        }
    }.f,
    .cancel = struct {
        fn f(_: ?*anyopaque, realm: Realm, _: *runtime.Instance, _: Value) js.Error!Value {
            return realm.promiseResolvedWithUndefined();
        }
    }.f,
    .deinit = struct {
        fn f(_: ?*anyopaque, _: std.mem.Allocator) void {}
    }.f,
};

test {
    _ = streams_queue;
}
