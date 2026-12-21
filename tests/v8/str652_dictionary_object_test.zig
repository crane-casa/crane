//! engine.createDictionaryObject on V8 (lane str652, GitHub #652): WebIDL
//! 3.2.17, an IDL dictionary value to an ECMAScript object -
//! OrdinaryObjectCreate(%Object.prototype%), then CreateDataPropertyOrThrow
//! for each present member, in order.
//!
//! It made the object member by member through the API: a handle for the
//! object and for each key and value, and a CreateDataProperty each with
//! its map transition - 9,300 instructions for every ReadableStream read's
//! { done, value } (two-point, Linux). Now a member list of up to eight
//! plain names is made in one call from a v8::DictionaryTemplate the
//! isolate keeps per name list; any other list takes the generic path. What
//! must not change, pinned here for both paths: own data properties,
//! writable, enumerable and configurable, in the given order, on the
//! realm's own Object.prototype; no setter of Object.prototype runs; a
//! member not given is absent and one given as undefined is present.

const std = @import("std");
const test_process = @import("test_process.zig");
const runtime = @import("runtime");
const v8 = @import("v8");
const ffi = v8.ffi;
const protocol = @import("engine");
const interfaces = @import("interfaces");

const window_agent_hooks: protocol.HostHooks = .{};

var test_isolate: ?*ffi.Isolate = null;
var test_agent: test_process.TestAgent = .{ .reset = reset };

fn reset() void {
    test_isolate = null;
}

fn agent() !*ffi.Isolate {
    const i = try test_agent.open(.{ .hooks = &window_agent_hooks });
    if (test_isolate == null) {
        _ = try v8.context_manager.getOrCreate(test_agent.context.?, std.heap.page_allocator);
        test_isolate = i;
    }
    return test_isolate.?;
}

const WindowHost = struct {
    fn createGlobalObject(r: runtime.Context, _: runtime.JSValue, _: ?*anyopaque) ?*runtime.Instance {
        return interfaces.Window.init(std.heap.c_allocator, r) catch null;
    }
};

fn windowRealm() !runtime.Context {
    const isolate = try agent();
    return protocol.createWindowRealm(&.{
        .agent_cluster_cross_origin_isolated = true,
        .agent = @ptrCast(isolate),
        .allocator = std.heap.c_allocator,
        .from_snapshot = false,
        .timer = null,
        .origin = "https://example.test",
        .global_this = .new_window_proxy,
        .parent = null,
        .create_global_object = WindowHost.createGlobalObject,
        .host = null,
    });
}

const Ignored = struct {
    fn report(_: ?*anyopaque, _: *const protocol.ErrorInfo) void {}
    const reporter: protocol.Reporter = .{ .report = report, .host = null };
};

fn evalOwned(r: runtime.Context, source: []const u8) !protocol.Owned {
    return protocol.evaluateClassicScript(r, .{ .utf8 = source }, "", null, Ignored.reporter);
}

fn run(r: runtime.Context, source: []const u8) !void {
    try protocol.runClassicScript(r, .{ .utf8 = source }, "", null, Ignored.reporter);
}

fn expectEval(r: runtime.Context, source: []const u8, expected: []const u8) !void {
    const got = try protocol.evaluateClassicScriptToString(r, .{ .utf8 = source }, "", null, std.testing.allocator, Ignored.reporter);
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualStrings(expected, got);
}

/// `members`' object, made by createDictionaryObject and kept as `name` on
/// `realm`'s global object.
fn make(realm: runtime.Context, name: []const u8, members: []const protocol.DictionaryMember) !void {
    const object = try protocol.createDictionaryObject(realm, members);
    defer object.release();
    const global = try evalOwned(realm, "globalThis");
    defer global.release();
    try protocol.setProperty(realm, global.value, name, object.value);
}

/// `o`'s own properties: name, then w/e/c for writable, enumerable and
/// configurable, then String(value) - and whether its prototype is the
/// realm's Object.prototype.
const describe =
    \\((o) => Object.getOwnPropertyNames(o).map(k => { const d = Object.getOwnPropertyDescriptor(o, k);
    \\  return k + ':' + (d.writable ? 'w' : '') + (d.enumerable ? 'e' : '') + (d.configurable ? 'c' : '') + '=' + String(d.value); }).join(' ')
    \\  + (Object.getPrototypeOf(o) === Object.prototype ? ' proto' : ' other-proto'))
;

fn expectShape(realm: runtime.Context, name: []const u8, expected: []const u8) !void {
    var buf: [512]u8 = undefined;
    const source = try std.fmt.bufPrint(&buf, "{s}({s})", .{ describe, name });
    try expectEval(realm, source, expected);
}

test "a read result's dictionary is made from the isolate's cached template, once per object" {
    defer test_agent.close();
    const isolate = try agent();
    const w = try windowRealm();
    defer protocol.destroyWindowRealm(w, .global_detached);
    const chunk = try evalOwned(w, "({ chunk: 1 })");
    defer chunk.release();
    const before = ffi.v8_Debug_DictionaryTemplateObjects(isolate);
    for (0..3) |_| {
        try make(w, "r", &.{ .{ .name = "done", .value = .{ .boolean = false } }, .{ .name = "value", .value = chunk.value } });
    }
    try std.testing.expectEqual(@as(u64, 3), ffi.v8_Debug_DictionaryTemplateObjects(isolate) - before);
    try expectShape(w, "r", "done:wec=false value:wec=[object Object] proto");
    try expectEval(w, "String(r.value.chunk)", "1");
}

test "members are own data properties in the given order, on the realm's own Object.prototype, both orders and every value kind" {
    defer test_agent.close();
    const w = try windowRealm();
    defer protocol.destroyWindowRealm(w, .global_detached);
    const object = try evalOwned(w, "({})");
    defer object.release();
    try make(w, "a", &.{ .{ .name = "value", .value = .{ .number = 2.5 } }, .{ .name = "done", .value = .{ .boolean = true } } });
    try expectShape(w, "a", "value:wec=2.5 done:wec=true proto");
    try make(w, "b", &.{ .{ .name = "done", .value = .{ .boolean = true } }, .{ .name = "value", .value = .{ .number = 3 } } });
    try expectShape(w, "b", "done:wec=true value:wec=3 proto");
    try make(w, "c", &.{ .{ .name = "n", .value = .null }, .{ .name = "u", .value = .undefined }, .{ .name = "o", .value = object.value }, .{ .name = "s", .value = runtime.JSValue.fromStringRef("text") } });
    try expectShape(w, "c", "n:wec=null u:wec=undefined o:wec=[object Object] s:wec=text proto");
    // The value made last is the same object, not a copy.
    try run(w, "globalThis.sameObject = c.o;");
    try make(w, "d", &.{.{ .name = "o", .value = object.value }});
    try expectEval(w, "String(d.o === sameObject)", "true");
}

test "a member given as undefined is present; a member not given is absent" {
    defer test_agent.close();
    const w = try windowRealm();
    defer protocol.destroyWindowRealm(w, .global_detached);
    try make(w, "x", &.{ .{ .name = "done", .value = .{ .boolean = true } }, .{ .name = "value", .value = .undefined } });
    try expectEval(w, "String(Object.hasOwn(x, 'value')) + ' ' + String(x.value)", "true undefined");
    try make(w, "y", &.{.{ .name = "done", .value = .{ .boolean = true } }});
    try expectEval(w, "String(Object.hasOwn(y, 'value')) + ' ' + String('value' in y)", "false false");
    try expectShape(w, "y", "done:wec=true proto");
}

test "no setter of Object.prototype runs, on either path" {
    defer test_agent.close();
    const w = try windowRealm();
    defer protocol.destroyWindowRealm(w, .global_detached);
    // Each descriptor has no prototype: one that inherited Object.prototype's
    // new `value` accessor would be both a data and an accessor descriptor.
    try run(w,
        \\globalThis.hits = 0;
        \\for (const k of ['done', 'value', 'a0', 'a1', 'a2', 'a3', 'a4', 'a5', 'a6', 'a7', 'a8'])
        \\  Object.defineProperty(Object.prototype, k, { __proto__: null, set(v) { hits++; }, get() { return 'inherited'; }, configurable: true });
    );
    try make(w, "r", &.{ .{ .name = "done", .value = .{ .boolean = false } }, .{ .name = "value", .value = .{ .number = 1 } } });
    try expectShape(w, "r", "done:wec=false value:wec=1 proto");
    // Nine members: the generic path.
    var members: [9]protocol.DictionaryMember = undefined;
    const names = [_][]const u8{ "a0", "a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8" };
    for (&members, names, 0..) |*m, n, i| m.* = .{ .name = n, .value = .{ .number = @floatFromInt(i) } };
    try make(w, "g", &members);
    try expectShape(w, "g", "a0:wec=0 a1:wec=1 a2:wec=2 a3:wec=3 a4:wec=4 a5:wec=5 a6:wec=6 a7:wec=7 a8:wec=8 proto");
    try expectEval(w, "String(hits)", "0");
}

test "lists the template path does not take keep the generic path's answer: a repeated name, an index-like name" {
    defer test_agent.close();
    const isolate = try agent();
    const w = try windowRealm();
    defer protocol.destroyWindowRealm(w, .global_detached);
    const before = ffi.v8_Debug_DictionaryTemplateObjects(isolate);
    // CreateDataPropertyOrThrow twice: the later value, in the first place.
    try make(w, "dup", &.{ .{ .name = "k", .value = .{ .number = 1 } }, .{ .name = "j", .value = .{ .number = 2 } }, .{ .name = "k", .value = .{ .number = 3 } } });
    try expectShape(w, "dup", "k:wec=3 j:wec=2 proto");
    try make(w, "idx", &.{ .{ .name = "0", .value = .{ .number = 7 } }, .{ .name = "z", .value = .{ .number = 8 } } });
    try expectShape(w, "idx", "0:wec=7 z:wec=8 proto");
    try make(w, "none", &.{});
    try expectShape(w, "none", " proto");
    try std.testing.expectEqual(@as(u64, 0), ffi.v8_Debug_DictionaryTemplateObjects(isolate) - before);
}

test "each realm's object has that realm's Object.prototype" {
    defer test_agent.close();
    const a = try windowRealm();
    defer protocol.destroyWindowRealm(a, .global_detached);
    const b = try windowRealm();
    defer protocol.destroyWindowRealm(b, .global_detached);
    try make(a, "r", &.{ .{ .name = "done", .value = .{ .boolean = true } }, .{ .name = "value", .value = .undefined } });
    try make(b, "r", &.{ .{ .name = "done", .value = .{ .boolean = true } }, .{ .name = "value", .value = .undefined } });
    try expectShape(a, "r", "done:wec=true value:wec=undefined proto");
    try expectShape(b, "r", "done:wec=true value:wec=undefined proto");
}

test "more name lists than the isolate caches still make the right objects" {
    defer test_agent.close();
    const w = try windowRealm();
    defer protocol.destroyWindowRealm(w, .global_detached);
    var name_buf: [100][8]u8 = undefined;
    for (0..100) |i| {
        const name = try std.fmt.bufPrint(&name_buf[i], "m{d}", .{i});
        try make(w, "many", &.{ .{ .name = name, .value = .{ .number = @floatFromInt(i) } }, .{ .name = "tail", .value = .{ .boolean = true } } });
        var expected_buf: [64]u8 = undefined;
        const expected = try std.fmt.bufPrint(&expected_buf, "{s}:wec={d} tail:wec=true proto", .{ name, i });
        try expectShape(w, "many", expected);
    }
}
