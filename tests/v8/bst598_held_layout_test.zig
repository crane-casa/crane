//! The words of a held object read in place (src/runtime/engines/v8/v8_layout_reads.zig `heldOf`; GitHub #598, #764).
//!
//! A held object keeps the wrapper of the platform object it is of in its first internal field - its only one, or the first of
//! two when that object keeps it (`element.style`) - and has no anchor, so what tells it from every other object is where the
//! binding looks: its map's type, a CppHeap pointer that was never set, its size, and a node's own wrapper in the field. The
//! second field of a kept one has the number of its kind, an interface with one of the element's attributes (GitHub #945). In a
//! build with Debug modules each read is compared with the C++ API's (v8_Debug_HeldSlot); here the answers are checked as
//! script sees them, in every build, over each kind of receiver a style member can be called on - the objects of the binding
//! that an interceptor gives the same type included.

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

/// The wrapper of the node `this`, a held object, is of; undefined for any other receiver.
fn heldOf(info: *const ffi.FunctionCallbackInfo) callconv(.c) void {
    const isolate = layout.isolateOf(info);
    const held = layout.receiverHeld(isolate, info) orelse return layout.returnUndefined(isolate, info);
    _ = layout.returnNodeWrapper(info, held.slot);
}

/// The number of the kind of held object that `this` is, 0 for one that its node does not keep; -1 for any other receiver.
fn kindOf(info: *const ffi.FunctionCallbackInfo) callconv(.c) void {
    const held = layout.receiverHeld(layout.isolateOf(info), info) orelse return layout.returnInteger(info, @as(i32, -1));
    layout.returnInteger(info, @as(i32, held.kind));
}

/// What each moved constant's comparison said.
// process-wide: a test's verdicts, set and read by one test at a time
var noticed: [moved_constants.len]bool = @splat(false);

/// The constants of the read that can be a word out of place and still name memory of the heap.
const moved_constants = [_][]const u8{ "map_object_words_offset", "internal_fields_offset", "internal_field_size" };

/// The held read on a layout with each of `moved_constants` a word out of place.
fn movedHeldReads(info: *const ffi.FunctionCallbackInfo) callconv(.c) void {
    const isolate = layout.isolateOf(info);
    inline for (moved_constants, 0..) |name, i| _ = layout.MovedReads(.{ .constant = name, .noticed = &noticed[i] }).receiverHeld(isolate, info);
}

const Install = struct {
    failed: ?anyerror = null,

    fn run(data: ?*anyopaque) void {
        const self: *Install = @ptrCast(@alignCast(data.?));
        inline for (.{ .{ "heldOf", heldOf }, .{ "kindOf", kindOf } } ++ if (layout.compared) .{.{ "movedHeldReads", movedHeldReads }} else .{}) |native| {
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
            .origin = "https://bst598.test",
            .global_this = .new_window_proxy,
            .create_global_object = WindowHost.createGlobalObject,
        });
        errdefer protocol.destroyWindowRealm(realm, .global_detached);
        var install: Install = .{};
        try protocol.runInRealm(realm, Install.run, &install);
        if (install.failed) |err| return err;
        return .{ .agent = agent, .realm = realm };
    }

    fn close(self: Page) void {
        protocol.destroyWindowRealm(self.realm, .global_detached);
        protocol.destroyAgent(self.agent);
    }

    fn expectOk(self: Page, source: []const u8) !void {
        const got = try protocol.evaluateClassicScriptToString(self.realm, .{ .utf8 = source }, "", null, testing.allocator, .{ .report = ignoreReport });
        defer testing.allocator.free(got);
        try testing.expectEqualStrings("ok", got);
    }
};

const objects =
    \\const doc = new Document().implementation.createHTMLDocument("");
    \\const div = doc.createElement("div"), form = doc.createElement("form"), svg = doc.createElementNS("http://www.w3.org/2000/svg", "g");
    \\const computed = { div: getComputedStyle(div), form: getComputedStyle(form), svg: getComputedStyle(svg) };
    \\const kept = { style: form.style, classes: form.classList, relations: form.relList, parts: form.part, attributes: form.attributes, data: form.dataset,
    \\  children: form.children, childNodes: form.childNodes };
    \\const held = { ...computed, ...kept, svgStyle: svg.style };
    \\const of = { div, form, svg, svgStyle: svg };
    \\for (const k in kept) of[k] = form;
    \\const others = {
    \\  plain: {}, array: [1, 2, 3], fn: () => 1, date: new Date(0), map: new Map(), url: new URL("https://bst598.test/"), event: new Event("x"),
    \\  // Interceptors, as a held object has: V8 gives each the same type.
    \\  collection: div.getElementsByTagName("b"), found: div.querySelectorAll("b"), tokens: doc.createElement("output").htmlFor, form, select: doc.createElement("select"), doc,
    \\  before: getComputedStyle(div, "::before"), none: getComputedStyle(div, "::nope"),
    \\  proxied: new Proxy(held.div, {}), heir: Object.create(held.div), proto: CSSStyleProperties.prototype, base: CSSStyleDeclaration.prototype,
    \\  named: Object.getPrototypeOf(Window.prototype), global: globalThis, location: globalThis.location,
    \\};
    \\// An ordinary object keeps its first properties where an API object keeps its CppHeap pointer and its fields: a zero
    \\// is a pointer never set, and an element may follow it.
    \\for (let i = 0; i < 8; i++) { const o = {}; for (let j = 0; j < i; j++) o["p" + j] = j % 2 ? div : 0; others["object" + i] = o; }
    \\const wrong = [];
;

test "a held object is of the node whose wrapper its field holds; every other receiver is none" {
    const page = try Page.open();
    defer page.close();
    try page.expectOk(objects ++
        \\for (const k in held) if (heldOf.call(held[k]) !== of[k] || (kindOf.call(held[k]) === 0) !== k in computed) wrong.push(k + " of kind " + kindOf.call(held[k]));
        \\// Each attribute's are of a kind of their own, whichever element they are of.
        \\if (new Set(Object.values(kept).map((o) => kindOf.call(o))).size !== 8 || kindOf.call(held.svgStyle) !== kindOf.call(kept.style)) wrong.push("the kinds");
        \\for (const k in others) if (heldOf.call(others[k]) !== undefined || kindOf.call(others[k]) !== -1) wrong.push(k);
        \\for (const r of [undefined, null, 1, "s", true, Symbol("y"), 10n]) if (heldOf.call(r) !== undefined) wrong.push(String(r));
        \\// Its own properties move its map on, and leave its size.
        \\held.div.mine = 1; Object.setPrototypeOf(held.form, null); Object.freeze(held.svg.mine = {}); held.svgStyle.mine = 1; held.classes.mine = 1;
        \\for (const k in held) if (heldOf.call(held[k]) !== of[k]) wrong.push(k + " changed");
        \\wrong.length === 0 ? "ok" : wrong.join()
    );
}

test "a held object is read the same from optimized code" {
    const page = try Page.open();
    defer page.close();
    try page.expectOk(objects ++
        \\const list = [held.div, others.plain, held.form, others.tokens, others.before, others.object3];
        \\const want = [div, undefined, form, undefined, undefined, undefined];
        \\function hot(n) { let bad = 0; for (let i = 0; i < n; i++) if (heldOf.call(list[i % 6]) !== want[i % 6]) bad++; return bad; }
        \\hot(200) + hot(50000) === 0 ? "ok" : "bad"
    );
}

test "a constant of the held read a word out of place is noticed by the comparison with the C++ API" {
    if (!layout.compared) return error.SkipZigTest;
    const page = try Page.open();
    defer page.close();
    noticed = @splat(false);
    try page.expectOk(objects ++
        \\for (const k in held) movedHeldReads.call(held[k]);
        \\"ok"
    );
    for (noticed, moved_constants) |was, name| {
        errdefer std.debug.print("not noticed: {s}\n", .{name});
        try testing.expect(was);
    }
}
