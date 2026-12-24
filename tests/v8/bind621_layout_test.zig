//! A binding call's words read in place (src/runtime/engines/v8/v8_layout.zig; lane bind621, GitHub #621).
//!
//! The bindings read the call's isolate, argument count, receiver, node argument and return slot in Zig, at the offsets
//! V8's own inline headers use, where each was a call into v8_wrapper.cpp. The offsets are checked against the headers
//! when v8_wrapper.cpp compiles; these tests check what the words MEAN: every reader is called with each kind of value
//! it can meet, and its answer compared with the C++ API's own - here in every build mode, and inside the readers in
//! every Debug one.
//!
//! The receivers that matter are the ones that are not a node's wrapper: a reader that took any object's third word for
//! a CppHeap pointer's handle would let a page's own number name somebody else's node.

const std = @import("std");
const testing = std.testing;
const test_process = @import("test_process.zig");
const runtime = @import("runtime");
const protocol = @import("engine");
const interfaces = @import("interfaces");
const v8 = @import("v8");
const ffi = v8.ffi;
const layout = v8.v8_layout;

const WindowHost = struct {
    fn createGlobalObject(r: runtime.Context, global_this: runtime.JSValue, host: ?*anyopaque) ?*runtime.Instance {
        _ = global_this;
        _ = host;
        return interfaces.Window.init(std.heap.c_allocator, r) catch null;
    }
};

fn ignoreReport(_: ?*anyopaque, info: *const protocol.ErrorInfo) void {
    std.debug.print("reported: {s}\n", .{info.message});
}

const no_hooks: protocol.HostHooks = .{};

/// Reads that did not agree with the C++ API's, in the natives below.
// process-wide: a test's count, set and read by one test at a time
var disagreements: usize = 0;

fn agree(same: bool) void {
    if (!same) disagreements += 1;
}

/// `this` is a node's own wrapper: compared with v8_wrapper.cpp's IsApiWrapper and Object::Unwrap.
fn receiverIsNode(info: *const ffi.FunctionCallbackInfo) callconv(.c) void {
    const isolate = layout.isolateOf(info);
    agree(isolate == ffi.FunctionCallbackInfo.v8_FunctionCallbackInfo_GetIsolate(info));
    agree(isolate == ffi.v8_Isolate_GetCurrent());
    agree(layout.argumentCount(info) == ffi.FunctionCallbackInfo.v8_FunctionCallbackInfo_Length(info));
    inline for (0..4) |slot| agree(layout.isolateData(isolate, slot) == ffi.v8_Isolate_GetData(isolate, slot));
    const slot = layout.receiverNodeSlot(isolate, info);
    agree(@as(?*anyopaque, @ptrCast(slot)) == ffi.FunctionCallbackInfo.v8_FunctionCallbackInfo_ThisNodeSlot(info));
    layout.returnBool(isolate, info, slot != null);
}

/// The first argument as a `Node?`: the node itself, null, or "other" as undefined.
fn echoNode(info: *const ffi.FunctionCallbackInfo) callconv(.c) void {
    const isolate = layout.isolateOf(info);
    switch (layout.nodeArgument(isolate, info, 0)) {
        .none => layout.returnNull(isolate, info),
        .other => layout.returnUndefined(isolate, info),
        .slot => |slot| agree(layout.returnNodeWrapper(info, slot)),
    }
}

/// What the wrapper of a platform object that is no node names: true for one whose cache's record says so.
fn receiverIsObject(info: *const ffi.FunctionCallbackInfo) callconv(.c) void {
    const isolate = layout.isolateOf(info);
    const link = layout.receiverPlatformLink(isolate, info);
    const instance: ?*const runtime.Instance = @ptrCast(link.instance());
    agree((instance != null) == (link.word != 0));
    if (instance) |object| {
        agree(@as(*const anyopaque, object) == ffi.FunctionCallbackInfo.v8_FunctionCallbackInfo_ThisInstance(info));
        agree(link.isRecord(v8.wrapper_cache_mod.mainRecordOf(object) orelse return agree(false)));
    }
    layout.returnBool(isolate, info, instance != null);
}

/// What `this` is the own wrapper of, compared with the C++ API's instance: 1 a node, 2 another platform object, 0 neither.
fn whatThis(info: *const ffi.FunctionCallbackInfo) callconv(.c) void {
    const isolate = layout.isolateOf(info);
    const wrapped = layout.receiverWrapped(isolate, info);
    const through_api = ffi.FunctionCallbackInfo.v8_FunctionCallbackInfo_ThisInstance(info);
    // The one object of the C++ read's that is no wrapper of either kind is a realm's global: the frame's says neither.
    const global = if (through_api) |instance| @as(*const runtime.Instance, @ptrCast(@alignCast(instance))).vtable == &interfaces.Window.vtable else false;
    agree(if (global) wrapped == .none else instanceOf(wrapped) == through_api);
    layout.returnInteger(info, kindOf(wrapped));
}

/// Argument 1 the way a parameter of each type reads it, compared with what v8_FunctionCallbackInfo_ReadArgument says of it:
/// `kindOf` it, plus 10 for undefined, 20 for null, 30 for a missing one, 40 for false, 50 for true, 60 for a Smi.
fn whatArgument(info: *const ffi.FunctionCallbackInfo) callconv(.c) void {
    const isolate = layout.isolateOf(info);
    var read: ffi.ArgumentRead = undefined;
    var buffer: [8]u8 = undefined;
    ffi.FunctionCallbackInfo.v8_FunctionCallbackInfo_ReadArgument(info, 1, &read, &buffer, buffer.len);
    const wrapped = layout.wrappedArgument(isolate, info, 1);
    if (wrapped != .none) agree(read.kind == .object and instanceOf(wrapped) == read.instance);
    var answer = kindOf(wrapped);
    switch (layout.nullishArgument(isolate, info, 1)) {
        .undefined => answer += 10,
        .null => answer += 20,
        .missing => answer += 30,
        .other => {},
    }
    if (layout.booleanArgument(isolate, info, 1)) |boolean| {
        agree(read.kind == .boolean and read.boolean == boolean);
        answer += if (boolean) 50 else 40;
    }
    if (layout.smiArgument(info, 1)) |integer| {
        agree(read.kind == .number and read.number == @as(f64, @floatFromInt(integer)));
        answer += 60;
    }
    layout.returnInteger(info, answer);
}

/// What the last call of `construct` was: a construct call, whether the object V8 made for it has the map of argument 0, and whether its
/// NewTarget is argument 1.
// process-wide: a test's, set and read by one test at a time
var constructed: struct { call: bool = false, same_map: bool = false, new_target: bool = false } = .{};

fn construct(info: *const ffi.FunctionCallbackInfo) callconv(.c) void {
    const object = layout.constructed(info);
    agree((object != null) == info.isConstructCall());
    constructed = .{ .call = object != null };
    const argument = info.get(0);
    defer ffi.v8_Value_Dispose(argument);
    if (object) |made| constructed.same_map = layout.sameMap(argument, made);
    const target = info.get(1);
    defer ffi.v8_Value_Dispose(target);
    if (object != null) constructed.new_target = layout.newTargetIs(info, target);
}

fn kindOf(wrapped: layout.Wrapped) i32 {
    return switch (wrapped) {
        .none => 0,
        .node => 1,
        .object => 2,
    };
}

fn instanceOf(wrapped: layout.Wrapped) ?*const anyopaque {
    return switch (wrapped) {
        .none => null,
        .node => |slot| v8.node_wrappers.instanceOfSlot(@ptrCast(slot orelse return null)),
        .object => |link| link.instance(),
    };
}

/// What each moved constant's comparison said.
// process-wide: a test's verdicts, set and read by one test at a time
var noticed: [moved_constants.len]bool = @splat(false);

/// The constants a reader can be given wrong and still read memory it owns. A wrong handle offset, or a wrong table,
/// names memory nobody mapped: the read itself is the fault.
const moved_constants = [_][]const u8{
    "argc_index",              "isolate_index",                "return_value_index",       "receiver_index",
    "first_argument_index",    "isolate_embedder_data_offset", "isolate_roots_offset",     "map_instance_type_offset",
    "node_anchor_slot_offset", "platform_anchor_link_offset",  "true_root_index",          "context_index",
    "string_length_offset",    "string_characters_offset",     "string_pair_first_offset", "string_pair_second_offset",
};

/// Called as `movedReads.call(node, {}, 1, text, pair)` and as `movedReads.call(object, {}, 1, text, pair)`, `object` a [SameObject]
/// child, `text` a flat String and `pair` one that V8 has not put together: each reader on a layout with one constant a word out of
/// place.
fn movedReads(info: *const ffi.FunctionCallbackInfo) callconv(.c) void {
    const isolate = layout.isolateOf(info);
    const frame: [*]usize = @ptrCast(@alignCast(@constCast(info)));
    inline for (moved_constants, 0..) |name, i| {
        const Moved = layout.MovedReads(.{ .constant = name, .noticed = &noticed[i] });
        _ = Moved.isolateOf(info);
        _ = Moved.argumentCount(info);
        inline for (0..4) |slot| _ = Moved.isolateData(isolate, slot);
        _ = Moved.receiverNodeSlot(isolate, info);
        _ = Moved.receiverPlatformLink(isolate, info);
        _ = Moved.signedReceiverNodeSlot(isolate, info);
        _ = Moved.signedReceiverPlatformLink(isolate, info);
        _ = Moved.heapObjectArgument(info, 0);
        _ = Moved.receiverWrapped(isolate, info);
        _ = Moved.receiverAddress(info);
        _ = Moved.contextAddress(info);
        _ = Moved.nullishArgument(isolate, info, 0);
        _ = Moved.booleanArgument(isolate, info, 0);
        _ = Moved.oneByteArgument(info, 2);
        if (comptime std.mem.startsWith(u8, name, "string_pair_")) {
            var room: [layout.most_pieces]layout.Tagged = undefined;
            _ = Moved.flatPieces(Moved.heapObjectArgument(info, 3).?, &room);
        }
        // A result written a word out of place would be somebody else's word: put it back.
        const kept = frame[0..11].*;
        Moved.returnBool(isolate, info, true);
        frame[0..11].* = kept;
    }
}

/// The integer at the first argument's index, returned as its own Zig type.
fn integerAt(info: *const ffi.FunctionCallbackInfo) callconv(.c) void {
    switch (layout.argumentCount(info)) {
        0 => layout.returnInteger(info, @as(u8, 255)),
        1 => layout.returnInteger(info, @as(u16, 65535)),
        2 => layout.returnInteger(info, @as(i16, -32768)),
        3 => layout.returnInteger(info, @as(i32, 1073741823)),
        4 => layout.returnInteger(info, @as(i32, -1073741824)),
        5 => layout.returnInteger(info, @as(i32, 1073741824)),
        6 => layout.returnInteger(info, @as(i32, -2147483648)),
        7 => layout.returnInteger(info, @as(u32, 4294967295)),
        8 => layout.returnInteger(info, @as(u32, 0)),
        else => layout.returnInteger(info, @as(u32, 3)),
    }
}

/// The realm the call runs in, by its frame's context (context_manager.callRealm), is the one V8 says is current -
/// whatever compiled the caller, and whether the caller has a context of its own.
fn inContext(info: *const ffi.FunctionCallbackInfo) callconv(.c) void {
    const isolate = layout.isolateOf(info);
    // Compares itself in a build with Debug modules.
    _ = layout.contextAddress(info);
    const realm: ?runtime.Context = if (v8.context_manager.callRealm(info)) |entry| &entry.runtime_ctx else null;
    agree(realm != null and realm == v8.context_manager.currentRealm(isolate));
}

const Install = struct {
    failed: ?anyerror = null,

    fn run(data: ?*anyopaque) void {
        const self: *Install = @ptrCast(@alignCast(data.?));
        inline for (.{ .{ "receiverIsNode", receiverIsNode }, .{ "echoNode", echoNode }, .{ "integerAt", integerAt }, .{ "receiverIsObject", receiverIsObject }, .{ "whatThis", whatThis }, .{ "whatArgument", whatArgument }, .{ "inContext", inContext }, .{ "construct", construct } } ++
            if (layout.compared) .{.{ "movedReads", movedReads }} else .{}) |native|
        {
            install(native[0], native[1]) catch |err| {
                self.failed = err;
            };
        }
    }

    fn install(name: []const u8, callback: ffi.FunctionCallback) !void {
        const isolate = ffi.v8_Isolate_GetCurrent() orelse return error.NoIsolate;
        const context = ffi.v8_Isolate_GetCurrentContext(isolate) orelse return error.NoContext;
        defer ffi.v8_Context_Dispose(context);
        const template = ffi.v8_FunctionTemplate_New(isolate, callback, null) orelse return error.TemplateFailed;
        defer ffi.v8_FunctionTemplate_Dispose(template);
        const function = ffi.v8_FunctionTemplate_GetFunction(template, context) orelse return error.FunctionFailed;
        defer ffi.v8_Function_Dispose(function);
        const global = ffi.v8_Context_Global(context) orelse return error.NoGlobal;
        defer ffi.v8_Object_Dispose(global);
        const key = ffi.v8_String_NewFromUtf8(isolate, name.ptr, @intCast(name.len)) orelse return error.StringFailed;
        defer ffi.v8_String_Dispose(key);
        if (!ffi.v8_Object_Set(global, context, @ptrCast(key), @ptrCast(function))) return error.SetFailed;
    }
};

const Page = struct {
    agent: *protocol.Agent,
    realm: runtime.Context,

    fn open() !Page {
        test_process.start();
        const agent = try protocol.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &no_hooks, .host = null, .allocator = std.heap.c_allocator });
        errdefer protocol.destroyAgent(agent);
        const realm = try protocol.createWindowRealm(&.{
            .agent_cluster_cross_origin_isolated = true,
            .agent = agent,
            .allocator = std.heap.c_allocator,
            .from_snapshot = false,
            .timer = null,
            .origin = "https://bind621.test",
            .global_this = .new_window_proxy,
            .create_global_object = WindowHost.createGlobalObject,
        });
        errdefer protocol.destroyWindowRealm(realm, .global_detached);
        var install: Install = .{};
        try protocol.runInRealm(realm, Install.run, &install);
        if (install.failed) |err| return err;
        disagreements = 0;
        return .{ .agent = agent, .realm = realm };
    }

    fn close(self: Page) void {
        protocol.destroyWindowRealm(self.realm, .global_detached);
        protocol.destroyAgent(self.agent);
    }

    /// Run `source`, which must answer "ok", with every read having agreed.
    fn expectOk(self: Page, source: []const u8) !void {
        const got = try protocol.evaluateClassicScriptToString(self.realm, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = ignoreReport });
        defer testing.allocator.free(got);
        try testing.expectEqualStrings("ok", got);
        try testing.expectEqual(@as(usize, 0), disagreements);
    }
};

const objects =
    \\const doc = new Document().implementation.createHTMLDocument("");
    \\const div = doc.createElement("div");
    \\const nodes = { div, text: doc.createTextNode("t"), doc, fragment: doc.createDocumentFragment(), attr: doc.createAttribute("a"),
    \\  // Interfaces with named or indexed properties: V8 gives an object with an interceptor a type of its own.
    \\  form: doc.createElement("form"), object: doc.createElement("object"), embed: doc.createElement("embed"), select: doc.createElement("select"),
    \\};
    \\const others = {
    \\  plain: {}, array: [1, 2, 3], fn: () => 1, date: new Date(0), regexp: /x/, map: new Map(),
    \\  url: new URL("https://bind621.test/"), event: new Event("x"), target: new EventTarget(),
    \\  collection: div.getElementsByTagName("b"), tokens: doc.createElement("output").htmlFor,
    \\  // A platform object with no instance, whose field has its element's wrapper: held_objects.zig reads its receiver.
    \\  style: div.style, computed: getComputedStyle(div), classes: div.classList, attributes: div.attributes, data: div.dataset,
    \\  children: div.children, childNodes: div.childNodes,
    \\  proxied: new Proxy(div, {}), proto: Node.prototype, heir: Object.create(div), global: globalThis,
    \\};
    \\// An ordinary object keeps its first in-object property in the word where an API object keeps the handle of its
    \\// CppHeap pointer. Each of these numbers is some live handle's bits: a Smi n is stored as 2n, a handle is index * 64.
    \\for (let i = 0; i < 400; i++) others["handle" + i] = { a: i * 32 };
    \\const wrong = [];
;

test "the receiver of a call is read as the C++ API reads it: a node's own wrapper, or not" {
    const page = try Page.open();
    defer page.close();
    try page.expectOk(objects ++
        \\for (const k in nodes) if (receiverIsNode.call(nodes[k], 1, 2) !== true) wrong.push(k);
        \\for (const k in others) if (receiverIsNode.call(others[k]) !== false) wrong.push(k);
        \\// A sloppy call's receiver is converted before V8 calls: the global, or a wrapper of the primitive.
        \\for (const r of [undefined, null, 1, "s", true, Symbol("y"), 10n]) if (receiverIsNode.call(r) !== false) wrong.push(String(r));
        \\wrong.length === 0 ? "ok" : wrong.join()
    );
}

test "the receiver of a call is read as the C++ API reads it: any other platform object's own wrapper, or not" {
    const page = try Page.open();
    defer page.close();
    try page.expectOk(objects ++
        \\const wrappers = ["url", "event", "target", "collection", "tokens"];
        \\for (const k of wrappers) if (receiverIsObject.call(others[k]) !== true) wrong.push(k);
        \\for (const k in others) if (!wrappers.includes(k) && receiverIsObject.call(others[k]) !== false) wrong.push(k);
        \\for (const k in nodes) if (receiverIsObject.call(nodes[k]) !== false) wrong.push(k);
        \\wrong.length === 0 ? "ok" : wrong.join()
    );
}

test "a receiver or an argument is a node's wrapper, another platform object's, or neither, from one look" {
    const page = try Page.open();
    defer page.close();
    try page.expectOk(objects ++
        \\const wrappers = ["url", "event", "target", "collection", "tokens"];
        \\const is = (what, k, got, want) => { if (got !== want) wrong.push(what + " " + k + ": " + got + " not " + want); };
        \\for (const k in nodes) { is("this", k, whatThis.call(nodes[k]), 1); is("argument", k, whatArgument(0, nodes[k]), 1); }
        \\for (const k in others) {
        \\  const want = wrappers.includes(k) ? 2 : 0;
        \\  is("this", k, whatThis.call(others[k]), want); is("argument", k, whatArgument(0, others[k]), want);
        \\}
        \\for (const [v, want] of [[undefined, 10], [null, 20], [false, 40], [true, 50], [0, 60], [-1, 60], [1073741823, 60], [-1073741824, 60], [1073741824, 0], [1.5, 0],
        \\  [NaN, 0], [-0, 0], ["", 0], ["s", 0], [Symbol("y"), 0], [10n, 0]]) is("argument", String(v), whatArgument(0, v), want);
        \\is("argument", "missing", whatArgument(0), 30);
        \\is("argument", "none at all", whatArgument(), 30);
        \\wrong.length === 0 ? "ok" : wrong.join()
    );
}

test "a call's realm is the current one, from a script, from a closure and from optimized code" {
    const page = try Page.open();
    defer page.close();
    try page.expectOk(
        \\inContext(); (() => inContext())(); [1, 2].forEach(inContext);
        \\// A function with a context of its own, called until the optimizing compiler has it: the frame has that context then.
        \\const hot = (() => { let n = 0; const bump = () => { n++; }; return (k) => { for (let i = 0; i < k; i++) { bump(); inContext(); } return n; }; })();
        \\const colder = () => inContext();
        \\for (let round = 0; round < 30; round++) { hot(1000); colder(); }
        \\hot(0) === 30000 ? "ok" : "calls " + hot(0)
    );
}

test "a constant a word out of place is noticed by the comparison with the C++ API, whichever read has it" {
    if (!layout.compared) return error.SkipZigTest;
    const page = try Page.open();
    defer page.close();
    noticed = @splat(false);
    // Of every kind of node: a type read from the wrong word of a map is part of a pointer, and is an API object's by
    // chance once in some sixty maps. Each kind of node has a map of its own.
    try page.expectOk(objects ++
        \\for (const k in nodes) movedReads.call(nodes[k], {}, 1, 'sixteen letters.', 'the kind of a node: ' + k);
        \\movedReads.call(others.tokens, {}, 1, 'sixteen letters.', 'the kind of an object: ' + others.tokens.length);
        \\"ok"
    );
    for (noticed, moved_constants) |was, name| {
        errdefer std.debug.print("not noticed: {s}\n", .{name});
        try testing.expect(was);
    }
}

test "a Node? argument is read as a node, null, or something the conversion answers" {
    const page = try Page.open();
    defer page.close();
    try page.expectOk(objects ++
        \\for (const k in nodes) if (echoNode(nodes[k]) !== nodes[k]) wrong.push(k);
        \\for (const k in others) if (echoNode(others[k]) !== undefined) wrong.push(k);
        \\if (echoNode(null) !== null) wrong.push("null");
        \\if (echoNode(undefined) !== null) wrong.push("undefined");
        \\// A missing argument is not a null one, and a primitive is neither.
        \\for (const v of [0, 1, -1, 1.5, "", "s", true, false, Symbol("y"), 10n]) if (echoNode(v) !== undefined) wrong.push(String(v));
        \\if (echoNode() !== undefined) wrong.push("missing");
        \\wrong.length === 0 ? "ok" : wrong.join()
    );
}

test "an integer result is the number, whether V8 keeps it as a Smi or not" {
    const page = try Page.open();
    defer page.close();
    try page.expectOk(
        \\const want = [255, 65535, -32768, 1073741823, -1073741824, 1073741824, -2147483648, 4294967295, 0, 3];
        \\const wrong = [];
        \\want.forEach((w, i) => { const got = integerAt(...Array(i).fill(0)); if (!Object.is(got, w)) wrong.push(i + ": " + got); });
        \\wrong.length === 0 ? "ok" : wrong.join()
    );
}

test "every reader answers the same from optimized code, where V8 builds the call's frame itself" {
    const page = try Page.open();
    defer page.close();
    try page.expectOk(objects ++
        \\const list = [div, nodes.doc, others.plain, others.handle5, others.url, nodes.text];
        \\const isNode = [true, true, false, false, false, true];
        \\function hot(n) {
        \\  let bad = 0;
        \\  for (let i = 0; i < n; i++) {
        \\    const o = list[i % 6];
        \\    if (receiverIsNode.call(o) !== isNode[i % 6]) bad++;
        \\    if (echoNode(o) !== (isNode[i % 6] ? o : undefined)) bad++;
        \\    if (integerAt() !== 255) bad++;
        \\  }
        \\  return bad;
        \\}
        \\hot(200) + hot(50000) === 0 ? "ok" : "bad"
    );
}

test "a construct call's NewTarget: the function that was constructed, a class that extends it, or what Reflect.construct was given" {
    const page = try Page.open();
    defer page.close();
    try page.expectOk("globalThis.D = class extends construct {}; globalThis.E = class extends D {}; globalThis.F = function () {}; globalThis.P = new Proxy(D, {}); 'ok'");
    for ([_]struct { source: []const u8, same: bool }{
        .{ .source = "new construct({}, construct); 'ok'", .same = true },
        .{ .source = "new construct({}, D); 'ok'", .same = false },
        .{ .source = "new construct({}); 'ok'", .same = false },
        .{ .source = "new D({}, D); 'ok'", .same = true },
        .{ .source = "new D({}, construct); 'ok'", .same = false },
        .{ .source = "new E({}, E); 'ok'", .same = true },
        .{ .source = "new E({}, D); 'ok'", .same = false },
        .{ .source = "Reflect.construct(construct, [{}, F], F); 'ok'", .same = true },
        .{ .source = "Reflect.construct(construct, [{}, construct], F); 'ok'", .same = false },
        .{ .source = "new P({}, P); 'ok'", .same = true },
        .{ .source = "new P({}, D); 'ok'", .same = false },
        .{ .source = "construct({}, construct); 'ok'", .same = false },
    }) |case| {
        try page.expectOk(case.source);
        errdefer std.debug.print("{s}\n", .{case.source});
        try testing.expectEqual(case.same, constructed.new_target);
    }
}

test "a construct call's object, and whether one constructor of one realm made two objects and nothing was done to either" {
    const page = try Page.open();
    defer page.close();
    const cases = [_]struct { source: []const u8, call: bool, same_map: bool }{
        .{ .source = "globalThis.one = new construct({}); 'ok'", .call = true, .same_map = false },
        .{ .source = "new construct(one); 'ok'", .call = true, .same_map = true },
        .{ .source = "new (class extends construct {})(one); 'ok'", .call = true, .same_map = false },
        .{ .source = "Reflect.construct(construct, [one], function F() {}); 'ok'", .call = true, .same_map = false },
        .{ .source = "Reflect.construct(construct, [one], construct); 'ok'", .call = true, .same_map = true },
        .{ .source = "construct(one); 'ok'", .call = false, .same_map = false },
        .{ .source = "construct.call(one, one); 'ok'", .call = false, .same_map = false },
        .{ .source = "one.own = 1; new construct(one); 'ok'", .call = true, .same_map = false },
    };
    for (cases) |case| {
        try page.expectOk(case.source);
        errdefer std.debug.print("{s}\n", .{case.source});
        try testing.expectEqual(case.call, constructed.call);
        try testing.expectEqual(case.same_map, constructed.same_map);
    }
}
