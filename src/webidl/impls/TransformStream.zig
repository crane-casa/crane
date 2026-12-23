//! TransformStream Implementation
//!
//! WHATWG Streams Standard § 6.2: https://streams.spec.whatwg.org/#ts-class
//!
//! The IDL surface only; the slots and algorithms are in `streams_transform.zig`.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const engine = @import("engine");
const callbacks = @import("callbacks");
const js = @import("dom").streams_js;
const sw = @import("dom").streams_writable;
const st = @import("dom").streams_transform;

pub const State = interfaces.TransformStream.State;
pub const InternalState = st.Stream;

pub fn init(
    allocator: std.mem.Allocator,
    comptime StateType: type,
    vtable: *const runtime.VTable,
    ctx: runtime.Context,
) !*runtime.Instance {
    return runtime.Instance.init(allocator, StateType, vtable, ctx);
}

pub fn deinit(instance: *runtime.Instance) void {
    const slots = st.stream_slots.get(instance) orelse return;
    st.stream_slots.remove(instance);
    slots.deinit();
}

/// `new TransformStream(transformer, writableStrategy, readableStrategy)` - § 6.2.4.
pub fn call_constructor(ctx: runtime.Context, transformer: webidl.Opt(runtime.JSValue), writableStrategy: webidl.Opt(dictionaries.QueuingStrategy), readableStrategy: webidl.Opt(dictionaries.QueuingStrategy)) !*runtime.Instance {
    const writable_strategy = if (writableStrategy.was_passed) writableStrategy.value else dictionaries.QueuingStrategy{};
    const readable_strategy = if (readableStrategy.was_passed) readableStrategy.value else dictionaries.QueuingStrategy{};
    const realm = try js.Realm.ofContext(ctx);

    // Step 1: If transformer is missing, set it to null.
    const transformer_object = try js.objectArgument(realm, transformer);

    // Steps 2-4: convert; readableType or writableType is a RangeError. The
    // object and the strategies' `size` are BORROWED for the call, as every
    // converted value is; the controllers keep them from their setup on.
    var dict = try st.convertTransformer(realm, ctx.allocator, transformer_object);
    // `start` stays this call's, for steps 12-13; the algorithms are gone from
    // it once the controller has them.
    defer dict.release();

    // Steps 5-8: the two strategies.
    const readable_hwm = try sw.extractHighWaterMark(readable_strategy, 0);
    const readable_size = sw.extractSizeAlgorithm(readable_strategy);
    const writable_hwm = try sw.extractHighWaterMark(writable_strategy, 1);
    const writable_size = sw.extractSizeAlgorithm(writable_strategy);

    // Step 9: Let startPromise be a new promise: the stream's own, which
    // script never reaches (st.Stream.start_promise).

    // Step 10: Perform ! InitializeTransformStream(this, startPromise, ...).
    const instance = try st.newStream(ctx);
    // Until the object of the call is its wrapper, the construction is the
    // stream's only owner. From then on it is its wrapper's, and goes with
    // everything it reaches when script lets go - a controller start() kept
    // still works on it meanwhile (Instance.releaseIfUnwrapped).
    const instance_generation = runtime.SlabAllocator.generationOf(instance);
    errdefer instance.releaseIfUnwrapped(instance_generation);
    _ = try engine.bindConstructed(instance);
    try st.initialize(realm, instance, writable_hwm, writable_size, readable_hwm, readable_size);

    // Step 11: Perform ? SetUpTransformStreamDefaultControllerFromTransformer(this, transformer, transformerDict).
    const controller = try st.newController(ctx, instance, dict.transformer.algorithms());
    // The same for the controller: whole when its setup did not wrap it.
    const controller_generation = runtime.SlabAllocator.generationOf(controller);
    errdefer controller.releaseIfUnwrapped(controller_generation);
    try st.setUpController(realm, instance, controller);

    // Step 12: If transformerDict["start"] exists, then resolve startPromise
    // with the result of invoking transformerDict["start"] with argument list
    // « this.[[controller]] » and callback this value transformer - the
    // constructor's own values; the algorithms are the controller's now.
    // Step 13: Otherwise, resolve startPromise with undefined.
    if (dict.start.get(realm)) |start| {
        switch (try realm.invokeAny(callbacks.call.TransformerStartCallback, start, transformer_object, .{ .controller = controller })) {
            .normal => |v| {
                defer js.dispose(v);
                try st.resolveStartPromise(realm, instance, v);
            },
            .thrown => |e| {
                defer js.dispose(e);
                return realm.throwValue(e);
            },
        }
    } else {
        try st.resolveStartPromise(realm, instance, try realm.undefinedValue());
    }
    return instance;
}

/// `readable` - § 6.2.4: Return this.[[readable]].
pub fn get_readable(instance: *runtime.Instance) anyerror!*runtime.Instance {
    const stream = st.streamOf(instance) orelse return error.TypeError;
    return stream.readable orelse error.InvalidStateError;
}

/// `writable` - § 6.2.4: Return this.[[writable]].
pub fn get_writable(instance: *runtime.Instance) anyerror!*runtime.Instance {
    const stream = st.streamOf(instance) orelse return error.TypeError;
    return stream.writable orelse error.InvalidStateError;
}
