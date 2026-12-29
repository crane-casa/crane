//! Encoding §§7.5–7.6, installed as native Streams §9.3 algorithms.
const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const encoding = @import("encoding");
const engine = @import("engine");
const js = @import("dom").streams_js;
const st = @import("dom").streams_transform;
const Interface = interfaces.TextDecoderStream;
const Codec = encoding.streams.Decoder;
pub const State = Interface.State;
pub const ImplError = error{ TypeError, RangeError, InvalidState, OutOfMemory };

pub const InternalState = struct {
    /// In the object's own State (runtime.OwnState).
    pub const embedded_in_state = true;
    pub const traced_fields = st.Coder.traced_fields;
    coder: st.Coder = .{},
    enc: *const encoding.Encoding = encoding.UTF_8,
    fatal: bool = false,
    ignore_bom: bool = false,

    /// runtime.VTable.ends_plainly: the codec is the transform's.
    pub fn endsPlainly(state: anytype) bool {
        comptime runtime.endKnowsFields(InternalState, &.{ "coder", "enc", "fatal", "ignore_bom" });
        const self: *const InternalState = &state._embedded;
        return self.coder.isPlain();
    }

    pub fn letGo(state: anytype) void {
        const self: *InternalState = &state._embedded;
        self.coder.letGo();
    }

    /// VTable.trace_held_nodes (runtime.lifetime.heldNodesOf): what the transform keeps.
    pub fn traceHeldNodes(instance: *runtime.Instance, tracer: *engine.Tracer) void {
        const self = Own.get(instance) orelse return;
        self.coder.trace(tracer);
    }
};

const Own = runtime.OwnState(State, InternalState);

pub fn installHooks() void {
    st.installGenericTransform(&transformOf);
    @import("dom").text_stream.installDecoderStreamProps(&decoderProps);
}

fn transformOf(instance: *runtime.Instance) ?*runtime.Instance {
    return (Own.get(instance) orelse return null).coder.transform;
}

fn decoderProps(instance: *runtime.Instance) ?@import("dom").text_stream.DecoderProps {
    const internal = Own.get(instance) orelse return null;
    return .{
        .whatwg_name = internal.enc.whatwg_name,
        .fatal = internal.fatal,
        .ignore_bom = internal.ignore_bom,
    };
}

pub fn init(allocator: std.mem.Allocator, comptime StateType: type, vtable: *const runtime.VTable, ctx: runtime.Context) !*runtime.Instance {
    const instance = try runtime.Instance.init(allocator, StateType, vtable, ctx);
    errdefer runtime.Instance.deinit(instance);
    (try Own.create(instance)).* = .{};
    return instance;
}

pub fn deinit(instance: *runtime.Instance) void {
    // (The codec is the transform's controller's.)
    const internal = Own.get(instance) orelse return;
    internal.coder.deinit();
    Own.remove(instance);
}

pub fn call_constructor(instance: *runtime.Instance, label: webidl.Opt(runtime.DOMString), options: webidl.Opt(dictionaries.TextDecoderOptions)) !void {
    // The generated constructor made `instance` and frees it whole when a
    // step fails (lane ctor1).
    const ctx = instance.ctx;
    const label_str = if (label.wasPassed()) label.getValue().asSlice() else "utf-8";
    const enc = encoding.getEncoding(label_str) orelse return error.RangeError;
    if (std.mem.eql(u8, enc.whatwg_name, "replacement")) return error.RangeError;
    const opts = if (options.wasPassed()) options.getValue() else dictionaries.TextDecoderOptions{};
    const fatal = opts.fatal orelse false;
    const ignore_bom = opts.ignoreBOM orelse false;
    const internal = Own.get(instance).?;
    internal.enc = enc;
    internal.fatal = fatal;
    internal.ignore_bom = ignore_bom;
    const realm = try js.Realm.ofContext(ctx);
    const codec = try ctx.allocator.create(Codec);
    codec.* = Codec.init(ctx.allocator, enc, fatal, ignore_bom);
    // `begin` takes ownership at the call, including on failure.
    try internal.coder.begin(realm, instance, .{ .ctx = codec, .vtable = &transformer });
}

fn transform(raw: ?*anyopaque, realm: js.Realm, controller: *runtime.Instance, chunk: js.Value) js.Error!js.Promised {
    const codec: *Codec = @ptrCast(@alignCast(raw.?));
    const Convert = struct {
        realm: runtime.Context,
        chunk: runtime.JSValue,
        allocator: std.mem.Allocator,
        bytes: ?[]u8 = null,
        fn run(data: ?*anyopaque) engine.Error!void {
            const self: *@This() = @ptrCast(@alignCast(data.?));
            self.bytes = (try engine.getCopyOfAllowSharedBufferSourceBytes(self.realm, self.chunk, self.allocator)) orelse return error.TypeError;
        }
    };
    // A small chunk is copied to the stack.
    var room: [1024]u8 = undefined;
    var first: std.heap.BufferFirstAllocator = .init(&room, realm.ctx.allocator);
    var conversion: Convert = .{ .realm = realm.ctx, .chunk = chunk.value, .allocator = first.allocator() };
    // WebIDL conversion can run script; preserve its exact thrown value.
    if (engine.completionOf(realm.ctx, Convert.run, &conversion) catch |err| return js.fromEngineError(err)) |thrown| {
        defer thrown.release();
        return .{ .promise = try realm.promiseRejectedWith(.{ .realm = realm.ctx, .value = thrown.value }) };
    }
    defer conversion.allocator.free(conversion.bytes.?);
    return push(codec, realm, controller, conversion.bytes.?, false);
}

fn flush(raw: ?*anyopaque, realm: js.Realm, controller: *runtime.Instance) js.Error!js.Promised {
    const codec: *Codec = @ptrCast(@alignCast(raw.?));
    return push(codec, realm, controller, &.{}, true);
}

fn push(codec: *Codec, realm: js.Realm, controller: *runtime.Instance, input: []const u8, final: bool) js.Error!js.Promised {
    // (The transform may end in the enqueue below, and the codec with it.)
    const allocator = codec.allocator;
    var made: []u8 = &.{};
    defer allocator.free(made);
    const bytes: []const u8 = codec.pushWhole(input, final) orelse made: {
        made = codec.push(input, final) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            return .{ .promise = try realm.promiseRejectedWithTypeError("Invalid encoded data") };
        };
        break :made made;
    };
    if (bytes.len != 0) {
        const value = try realm.string(bytes);
        defer js.dispose(value);
        if (try st.controllerEnqueueCompletion(realm, controller, value)) |thrown| {
            defer js.dispose(thrown);
            return .{ .promise = try realm.promiseRejectedWith(thrown) };
        }
    }
    return .resolved;
}

fn cancel(_: ?*anyopaque, _: js.Realm, _: *runtime.Instance, _: js.Value) js.Error!js.Promised {
    return .resolved;
}

fn destroyCodec(raw: ?*anyopaque, _: std.mem.Allocator) void {
    const codec: *Codec = @ptrCast(@alignCast(raw.?));
    codec.allocator.destroy(codec);
}

const transformer: st.Transformer.VTable = .{
    .transform = transform,
    .flush = flush,
    .cancel = cancel,
    .deinit = destroyCodec,
};
