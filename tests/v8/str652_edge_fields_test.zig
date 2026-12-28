//! The edges every object of an interface has are fields of its wrapper (lane
//! str652, GitHub #652).
//!
//! A stream keeps its controller and its reader, and each keeps the stream: a
//! traced edge from one wrapper to the other (engine.traceEachOther). Each
//! was a private property. The first one a wrapper gets moves it off the map
//! its interface's template gives it, so V8 no longer counts it an unmodified
//! API object and the wrapper cache held it by a weak v8::Global instead of
//! its traced reference; and every one found its key by name. A stream's
//! template gives its wrappers a field for each now (engine.TracedSlot.field).
//!
//! An internal field was how a realm's global alone said it had one: the
//! global's instance is in field 0. Three questions counted fields - binding
//! an object to its instance and unbinding it, the instance an object
//! reaches, and whether an object is V8's copy of a navigated-away global -
//! and answered a stream's wrapper with what its field 0 holds. They ask V8
//! for the object's kind now: the last two tests put each question to a
//! stream's wrapper that has an edge there, bound and unbound.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const protocol = @import("engine");
const v8 = @import("v8");
const ffi = v8.ffi;
const rounds_lib = @import("handle_rounds.zig");

const WrapperCache = v8.wrapper_cache_mod.WrapperCache;
const Cell = v8.wrapper_cache_mod.Cell;

fn instanceOf(realm: runtime.Context, source: []const u8) !*runtime.Instance {
    const held = try protocol.evaluateClassicScript(realm, .{ .utf8 = source }, "", null, .{ .report = ignore, .host = null });
    defer held.release();
    return protocol.convertToPlatformObject(realm, held.value) orelse error.NotAPlatformObject;
}

fn ignore(_: ?*anyopaque, info: *const protocol.ErrorInfo) void {
    std.debug.print("reported: {s}\n", .{info.message});
}

/// The wrapper `source`'s platform object has in `realm`, BORROWED: the
/// cache's handle.
fn wrapperOf(realm: runtime.Context, source: []const u8) !*ffi.Object {
    const cache: *WrapperCache = @ptrCast(@alignCast(realm.getV8WrapperCacheStorage() orelse return error.NoCache));
    return cache.get(try instanceOf(realm, source)) orelse error.NoWrapper;
}

/// Whether `owner`'s field `field` holds the object `child` is - nothing, for
/// a null child. `realm` is entered by the caller's page.
fn expectField(realm: runtime.Context, owner: []const u8, field: c_int, child: ?[]const u8) !void {
    const isolate = ffi.v8_Isolate_GetCurrent().?;
    const held = ffi.v8_Object_TracedField(isolate, try wrapperOf(realm, owner), field);
    defer if (held) |h| ffi.v8_Global_Dispose(h);
    errdefer std.debug.print("{s}: field {d} is not {s}\n", .{ owner, field, child orelse "empty" });
    const wanted = child orelse return testing.expect(held == null);
    try testing.expect(held != null);
    try testing.expect(ffi.v8_Value_StrictEquals(held.?, @ptrCast(try wrapperOf(realm, wanted))));
}

/// What every wrapper that is no node's has behind the fields of its edges: the one for its record's name (engines/v8/young_objects.zig).
const name_field: c_int = @intFromBool(@import("v8").young_objects.enabled);

const Fields = struct {
    owner: []const u8,
    children: []const ?[]const u8,
    /// It keeps a value beside its edges - a BYOB request its view - which is
    /// a private property: its wrapper is off its template's map for that.
    keeps_value: bool = false,
};

test "a stream's edges are fields of its wrapper, which stays as its template made it" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652-fields.test");
    defer page.end();
    ffi.v8_Isolate_Enter(page.isolate());
    defer ffi.v8_Isolate_Exit(page.isolate());
    try rounds_lib.expectEval(page.realm,
        \\globalThis.rs = new ReadableStream({ start(c) { globalThis.rc = c; } });
        \\globalThis.reader = rs.getReader();
        \\globalThis.bytes = new ReadableStream({ type: 'bytes', start(c) { globalThis.bc = c; }, pull(c) { globalThis.request = c.byobRequest; return new Promise(() => {}); } });
        \\globalThis.byob = bytes.getReader({ mode: 'byob' });
        \\globalThis.ws = new WritableStream({ start(c) { globalThis.wc = c; } });
        \\globalThis.writer = ws.getWriter();
        \\globalThis.ts = new TransformStream({ start(c) { globalThis.tc = c; } });
        \\globalThis.sides = [ts.readable, ts.writable];
        \\globalThis.decoder = new TextDecoderStream();
        \\'ok'
    , "ok");
    for (0..4) |_| try protocol.performMicrotaskCheckpoint(page.agent);
    try rounds_lib.expectEval(page.realm, "byob.read(new Uint8Array(8)); 'ok'", "ok");
    try testing.expect(try readsRequest(page.realm));

    const expected = [_]Fields{
        .{ .owner = "rs", .children = &.{ "rc", "reader" } },
        .{ .owner = "rc", .children = &.{ "rs", null } },
        // (The second one of a reader's and a writer's is a pipe's, to each other.)
        .{ .owner = "reader", .children = &.{ "rs", null } },
        .{ .owner = "bytes", .children = &.{ "bc", "byob" } },
        .{ .owner = "bc", .children = &.{ "bytes", null, "request" } },
        .{ .owner = "byob", .children = &.{ "bytes", null } },
        .{ .owner = "request", .children = &.{"bc"}, .keeps_value = true },
        .{ .owner = "ws", .children = &.{ "wc", "writer" } },
        .{ .owner = "writer", .children = &.{ "ws", null } },
        .{ .owner = "ts", .children = &.{ "tc", "ts.readable", "ts.writable" } },
        .{ .owner = "tc", .children = &.{"ts"} },
    };
    var wrong = false;
    for (expected) |object| {
        const wrapper = try wrapperOf(page.realm, object.owner);
        const count = ffi.v8_Object_InternalFieldCount(wrapper);
        // A traced record's handle is its own address (Cell.handle), a weak
        // one's too: the record says which it is. One that has no anchor yet is
        // held by a weak handle whatever its wrapper is like.
        const cell: *Cell = @ptrCast(@alignCast(wrapper));
        if (count == @as(c_int, @intCast(object.children.len)) + name_field and (cell.bits.named or cell.bits.weak_handle == object.keeps_value)) continue;
        wrong = true;
        std.debug.print("{s}: {d} fields (expected {d}), held by {s}\n", .{ object.owner, count, object.children.len + @as(usize, @intCast(name_field)), if (cell.bits.weak_handle) "a weak handle" else "a traced reference" });
    }
    if (wrong) return error.NotFields;
    for (expected) |object| for (object.children, 0..) |child, field| try expectField(page.realm, object.owner, @intCast(field), child);
    // A text decoder keeps its transform, which script cannot reach; a
    // writable controller has a place for its abort controller.
    const isolate = page.isolate();
    try testing.expectEqual(@as(c_int, 3) + name_field, ffi.v8_Object_InternalFieldCount(try wrapperOf(page.realm, "wc")));
    const transform = ffi.v8_Object_TracedField(isolate, try wrapperOf(page.realm, "decoder"), 0) orelse return error.NoTransform;
    defer ffi.v8_Global_Dispose(transform);
    const its_controller = ffi.v8_Object_TracedField(isolate, @ptrCast(transform), 0) orelse return error.NoController;
    ffi.v8_Global_Dispose(its_controller);
    // A transform's sides keep it: their controllers' source.
    const controller = ffi.v8_Object_TracedField(isolate, try wrapperOf(page.realm, "ts.readable"), 0) orelse return error.NoController;
    defer ffi.v8_Global_Dispose(controller);
    const source = ffi.v8_Object_TracedField(isolate, @ptrCast(controller), 1) orelse return error.NoSource;
    defer ffi.v8_Global_Dispose(source);
    try testing.expect(ffi.v8_Value_StrictEquals(source, @ptrCast(try wrapperOf(page.realm, "ts"))));

    // An edge ended: both its fields are empty.
    try rounds_lib.expectEval(page.realm, "reader.releaseLock(); writer.releaseLock(); 'ok'", "ok");
    try expectField(page.realm, "rs", 1, null);
    try expectField(page.realm, "reader", 0, null);
    try expectField(page.realm, "ws", 1, null);
    try expectField(page.realm, "writer", 0, null);
    try expectField(page.realm, "rs", 0, "rc");
}

fn readsRequest(realm: runtime.Context) !bool {
    const answer = try rounds_lib.evalOwned(realm, "String(globalThis.request instanceof ReadableStreamBYOBRequest)");
    defer testing.allocator.free(answer);
    return std.mem.eql(u8, answer, "true");
}

test "a field keeps what it holds, and lets it go with its owner" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652-fields-kept.test");
    defer page.end();
    // Script holds one object of each graph; a full collection and a read of
    // the rest through it.
    try rounds_lib.expectEval(page.realm,
        \\globalThis.kept = [];
        \\globalThis.gone = [];
        \\for (let i = 0; i < 50; i++) {
        \\  let c;
        \\  const rs = new ReadableStream({ start(x) { c = x; }, pull(x) { x.enqueue('pulled ' + i); } }, { highWaterMark: 0 });
        \\  kept.push(rs.getReader());
        \\  gone.push(new WeakRef(new ReadableStream().getReader()), new WeakRef(new TransformStream()), new WeakRef(new WritableStream().getWriter()));
        \\}
        \\'ok'
    , "ok");
    for (0..4) |_| try protocol.performMicrotaskCheckpoint(page.agent);
    for (0..3) |_| protocol.notifyMemoryPressure(page.agent, .critical);
    try rounds_lib.expectEval(page.realm,
        \\globalThis.read = 0;
        \\kept.forEach((reader, i) => reader.read().then((r) => { if (r.value === 'pulled ' + i) read++; }));
        \\String(gone.filter((ref) => ref.deref()).length)
    , "0");
    for (0..4) |_| try protocol.performMicrotaskCheckpoint(page.agent);
    try rounds_lib.expectEval(page.realm, "String(read)", "50");
}

/// A wrapper of a stream's own template, which no cache holds.
fn unheldWrapper(page: *rounds_lib.Page) !*ffi.Object {
    const registered = v8.template_registry.getRegisteredForIsolate("ReadableStream", page.isolate()) orelse return error.NoTemplate;
    const context: *ffi.Context = @ptrCast(@alignCast(page.realm.engine_ctx.?));
    return ffi.v8_FunctionTemplate_NewWrapper(registered.template, context, registered.index) orelse error.NoObject;
}

const Asked = struct {
    page: *rounds_lib.Page,
    failed: ?anyerror = null,
    script_error: []const u8 = "",
};

/// The three questions, put to `wrapper` - bound to `instance`, or unbound for
/// null.
fn ask(page: *rounds_lib.Page, wrapper: *ffi.Object, instance: ?*runtime.Instance) !void {
    const isolate = page.isolate();
    // 1. The instance it reaches.
    try testing.expectEqual(@as(?*anyopaque, @ptrCast(instance)), ffi.v8_Object_Instance(wrapper));
    try testing.expectEqual(instance, protocol.convertToPlatformObject(page.realm, .{ .handle = .{ .ptr = @ptrCast(wrapper) } }));
    // 2. Whether it is a realm's global, or V8's copy of one.
    for ([_]v8.realm_global.Callback{ .native, .member }) |callback| {
        const realm = v8.realm_global.receiverRealm(isolate, wrapper, callback);
        defer if (realm) |context| ffi.v8_Context_Dispose(context);
        try testing.expect(realm == null);
    }
}

test "a stream's wrapper is bound and unbound past its fields, and is no realm's global" {
    var page: rounds_lib.Page = undefined;
    try page.start("https://str652-brand.test");
    defer page.end();
    try rounds_lib.expectEval(page.realm, "globalThis.edge = new ReadableStream({ start(c) { globalThis.controller = c; } }); 'ok'", "ok");
    var steps: Asked = .{ .page = &page };
    try protocol.runInRealm(page.realm, struct {
        fn run(data: ?*anyopaque) void {
            const self: *Asked = @ptrCast(@alignCast(data.?));
            brand(self.page) catch |err| {
                self.failed = err;
            };
        }
    }.run, &steps);
    if (steps.failed) |err| return err;
}

fn brand(page: *rounds_lib.Page) !void {
    const isolate = page.isolate();
    const instance = try instanceOf(page.realm, "edge");
    const wrapper = try unheldWrapper(page);
    defer ffi.v8_Object_Dispose(wrapper);
    const child: *ffi.Value = @ptrCast(try wrapperOf(page.realm, "controller"));
    try testing.expectEqual(@as(c_int, 2) + name_field, ffi.v8_Object_InternalFieldCount(wrapper));

    // Bound: its fields are its edges' still.
    try testing.expect(ffi.v8_PlatformObject_Bind(isolate, wrapper, @ptrCast(instance), false));
    try testing.expect(ffi.v8_Object_TracedField(isolate, wrapper, 0) == null);
    try ask(page, wrapper, instance);
    try testing.expect(ffi.v8_Object_SetTracedField(isolate, wrapper, 0, child));
    try ask(page, wrapper, instance);

    // Unbound: it reaches nothing, and what it keeps it keeps.
    ffi.v8_PlatformObject_Sever(wrapper);
    try ask(page, wrapper, null);
    const kept = ffi.v8_Object_TracedField(isolate, wrapper, 0) orelse return error.EdgeLost;
    defer ffi.v8_Global_Dispose(kept);
    try testing.expect(ffi.v8_Value_StrictEquals(kept, child));

    // Script's questions of it: no stream, and nothing to clone.
    const context: *ffi.Context = @ptrCast(@alignCast(page.realm.engine_ctx.?));
    const global = ffi.v8_Context_Global(context) orelse return error.NoGlobal;
    defer ffi.v8_Object_Dispose(global);
    const key = ffi.v8_String_NewFromUtf8(isolate, "severed", 7) orelse return error.NoString;
    defer ffi.v8_Value_Dispose(@ptrCast(key));
    try testing.expect(ffi.v8_Object_Set(global, context, @ptrCast(key), @ptrCast(wrapper)));
    try rounds_lib.expectEval(page.realm,
        \\const thrown = [];
        \\for (const f of [() => structuredClone(severed), () => severed.locked, () => new Response(severed)]) {
        \\  try { f(); thrown.push('nothing'); } catch (e) { thrown.push(e.name); }
        \\}
        \\thrown.join()
    , "DataCloneError,TypeError,nothing");
}
