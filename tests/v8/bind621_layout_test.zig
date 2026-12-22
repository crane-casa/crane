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

/// What each moved constant's comparison said.
// process-wide: a test's verdicts, set and read by one test at a time
var noticed: [moved_constants.len]bool = @splat(false);

/// The constants a reader can be given wrong and still read memory it owns. A wrong handle offset, or a wrong table,
/// names memory nobody mapped: the read itself is the fault.
const moved_constants = [_][]const u8{
    "argc_index",              "isolate_index",                "return_value_index",           "receiver_index",
    "first_argument_index",    "isolate_embedder_data_offset", "isolate_roots_offset",         "map_instance_type_offset",
    "node_anchor_slot_offset", "platform_anchor_link_offset",  "platform_anchor_owner_offset", "true_root_index",
};

/// Called as `movedReads.call(node, {}, 1)` and as `movedReads.call(object, {}, 1)`, `object` a [SameObject] child: each
/// reader on a layout with one constant a word out of place.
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
        _ = Moved.heapObjectArgument(info, 0);
        // A result written a word out of place would be somebody else's word: put it back.
        const kept = frame[0..11].*;
        Moved.returnBool(isolate, info, true);
        if (comptime !std.mem.eql(u8, name, "receiver_index")) {
            const object = frame[9];
            _ = Moved.returnLinkedChild(isolate, info, @ptrCast(&@as(*const usize, &object)), isolate);
        }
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

const Install = struct {
    failed: ?anyerror = null,

    fn run(data: ?*anyopaque) void {
        const self: *Install = @ptrCast(@alignCast(data.?));
        inline for (.{ .{ "receiverIsNode", receiverIsNode }, .{ "echoNode", echoNode }, .{ "integerAt", integerAt }, .{ "receiverIsObject", receiverIsObject } } ++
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
    \\  collection: div.children, style: div.style, tokens: div.classList,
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
        \\// One of Crane's proxies is looked through by the generic read alone.
        \\const wrappers = ["url", "event", "target", "tokens"];
        \\for (const k of wrappers) if (receiverIsObject.call(others[k]) !== true) wrong.push(k);
        \\for (const k in others) if (!wrappers.includes(k) && k !== "collection" && k !== "style" && receiverIsObject.call(others[k]) !== false) wrong.push(k);
        \\for (const k in nodes) if (receiverIsObject.call(nodes[k]) !== false) wrong.push(k);
        \\wrong.length === 0 ? "ok" : wrong.join()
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
        \\for (const k in nodes) movedReads.call(nodes[k], {}, 1);
        \\movedReads.call(others.tokens, {}, 1);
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
