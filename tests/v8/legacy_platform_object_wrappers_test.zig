//! A legacy platform object's wrapper is an ordinary API object: it costs no more of V8's heap than any other
//! wrapper, and nothing of the binding stands between it and script.
//!
//! An HTMLCollection, an HTMLFormControlsCollection, an HTMLOptionsCollection, a NamedNodeMap, a Storage, a
//! CSSStyleDeclaration and the plugin arrays were Proxies over their platform object, for the order of
//! [[OwnPropertyKeys]] (WebIDL 3.9.6) and for [[Set]] (3.9.2), until lane bind621 (GitHub #741): each had a second
//! object, and at first a handler with ten functions of its own (3,860 B a wrapper: lane wrap1 b2, 2026-11-13).
//! The interceptors of their instance templates answer both now (interface.zig indexedPropertyEnumerator,
//! listed_names.zig; bind621_collection_keys_test.zig holds the order, legacy_platform_object_methods_test.zig the
//! internal methods), as Blink's do.
//!
//! The collections are V8's own. The file shares tests/v8's process and makes its own agent per test.

const std = @import("std");
const test_process = @import("test_process.zig");
const testing = std.testing;
const runtime = @import("runtime");
const protocol = @import("engine");
const interfaces = @import("interfaces");
const ffi = @import("v8").ffi;

const WindowHost = struct {
    fn createGlobalObject(r: runtime.Context, global_this: runtime.JSValue, host: ?*anyopaque) ?*runtime.Instance {
        _ = global_this;
        _ = host;
        return interfaces.Window.init(std.heap.c_allocator, r) catch null;
    }
};

const Reports = struct {
    count: usize = 0,

    fn report(host: ?*anyopaque, info: *const protocol.ErrorInfo) void {
        const self: *Reports = @ptrCast(@alignCast(host.?));
        self.count += 1;
        std.debug.print("reported: {s}\n", .{info.message});
    }

    fn reporter(self: *Reports) protocol.Reporter {
        return .{ .report = report, .host = self };
    }
};

fn windowRealm(agent: *protocol.Agent) !runtime.Context {
    return protocol.createWindowRealm(&.{
        .agent_cluster_cross_origin_isolated = true,
        .agent = agent,
        .allocator = std.heap.c_allocator,
        .from_snapshot = false,
        .timer = null,
        .origin = "https://wrap1.test",
        .global_this = .new_window_proxy,
        .create_global_object = WindowHost.createGlobalObject,
    });
}

fn evalOwned(realm: runtime.Context, source: []const u8) !protocol.Owned {
    var reports: Reports = .{};
    const got = try protocol.evaluateClassicScript(realm, .{ .utf8 = source }, "", null, reports.reporter());
    try testing.expectEqual(@as(usize, 0), reports.count);
    return got;
}

fn expectOk(realm: runtime.Context, source: []const u8) !void {
    var reports: Reports = .{};
    const got = try protocol.evaluateClassicScriptToString(realm, .{ .utf8 = source }, "", null, testing.allocator, reports.reporter());
    defer testing.allocator.free(got);
    try testing.expectEqual(@as(usize, 0), reports.count);
    if (!std.mem.eql(u8, got, "ok")) std.debug.print("failed cases: {s}\n", .{got});
    try testing.expectEqualStrings("ok", got);
}

/// V8's used heap bytes after two requested full collections.
fn heapUsed(agent: *protocol.Agent) usize {
    // The adapter's Agent is the isolate (protocol.zig isolateOf).
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(agent));
    const entered = ffi.v8_Isolate_GetCurrent() != isolate;
    if (entered) ffi.v8_Isolate_Enter(isolate);
    defer if (entered) ffi.v8_Isolate_Exit(isolate);
    ffi.v8_Isolate_RequestGarbageCollection(isolate);
    ffi.v8_Isolate_RequestGarbageCollection(isolate);
    var used: usize = 0;
    ffi.v8_Isolate_GetHeapUsage(isolate, &used, null, null);
    return used;
}

const setup =
    \\globalThis.doc = new Document().implementation.createHTMLDocument("");
    \\globalThis.failures = [];
    \\globalThis.check = (name, got, want) => { if (got !== want) failures.push(name + ": " + String(got)); };
    \\globalThis.element = () => { const e = doc.createElement("div"); e.setAttribute("data-k", "v"); e.appendChild(doc.createElement("p")); return e; };
    \\globalThis.form = () => { const f = doc.createElement("form"); f.appendChild(doc.createElement("input")).name = "q"; return f; };
    \\globalThis.select = () => { const s = doc.createElement("select"); s.appendChild(doc.createElement("option")); return s; };
    \\"made"
;

test "a kept legacy platform object costs its wrapper alone" {
    // Each row keeps an element's object, and so the element (the object's edge to it): two wrappers and their
    // edges - under 300 B of V8's heap. With a proxy and a handler of its own it was 3,900.
    test_process.start();
    const agent = try protocol.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &test_process.no_hooks, .host = null, .allocator = std.heap.c_allocator });
    defer protocol.destroyAgent(agent);
    const realm = try windowRealm(agent);
    defer protocol.destroyWindowRealm(realm, .global_detached);
    (try evalOwned(realm, setup)).release();
    const n = 2000;

    const kinds = [_]struct { name: []const u8, make: []const u8 }{
        .{ .name = "NamedNodeMap (el.attributes)", .make = "element().attributes" },
        .{ .name = "HTMLCollection (el.children)", .make = "element().children" },
        .{ .name = "HTMLFormControlsCollection (form.elements)", .make = "form().elements" },
        .{ .name = "HTMLOptionsCollection (select.options)", .make = "select().options" },
        .{ .name = "DOMStringMap (el.dataset)", .make = "element().dataset" },
    };
    var wrong: usize = 0;
    for (kinds) |kind| {
        var source: [200]u8 = undefined;
        // The array at its full length first, and the kind's shapes made once, so the difference is the objects'.
        (try evalOwned(realm, try std.fmt.bufPrint(&source, "globalThis.keep = new Array({d}); void {s}; 0", .{ n, kind.make }))).release();
        const before = heapUsed(agent);
        (try evalOwned(realm, try std.fmt.bufPrint(&source, "for (let i = 0; i < {d}; i++) keep[i] = {s}; keep.length", .{ n, kind.make }))).release();
        const after = heapUsed(agent);
        const per = @as(f64, @floatFromInt(after -| before)) / @as(f64, n);
        std.debug.print("{s}: {d:.1} B of V8 heap per kept object ({d} -> {d})\n", .{ kind.name, per, before, after });
        if (per > 300.0 or per < 40.0) wrong += 1;
        (try evalOwned(realm, "globalThis.keep = null; 0")).release();
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "no legacy platform object is a Proxy" {
    test_process.start();
    const agent = try protocol.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &test_process.no_hooks, .host = null, .allocator = std.heap.c_allocator });
    defer protocol.destroyAgent(agent);
    const realm = try windowRealm(agent);
    defer protocol.destroyWindowRealm(realm, .global_detached);
    (try evalOwned(realm, setup)).release();
    for ([_][]const u8{ "element().children", "element().attributes", "form().elements", "select().options", "element().style" }) |source| {
        const got = try evalOwned(realm, source);
        defer got.release();
        testing.expect(!ffi.v8_Value_IsProxy(@ptrCast(@alignCast(got.value.handle.ptr)))) catch |err| {
            std.debug.print("{s} is a Proxy\n", .{source});
            return err;
        };
    }
}

test "a property of Object.prototype named like a proxy trap is no trap of a legacy platform object" {
    // A Proxy finds its traps with GetMethod(handler, name), which reads the handler's prototype chain: when these
    // objects were Proxies, a page's Object.prototype.get was the [[Get]] trap of every one in the realm.
    test_process.start();
    const agent = try protocol.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &test_process.no_hooks, .host = null, .allocator = std.heap.c_allocator });
    defer protocol.destroyAgent(agent);
    const realm = try windowRealm(agent);
    defer protocol.destroyWindowRealm(realm, .global_detached);
    (try evalOwned(realm, setup)).release();
    try expectOk(realm,
        \\const e = element();
        \\let called = 0;
        \\Object.defineProperty(Object.prototype, "get", { value() { called++; return "hijacked"; }, configurable: true, writable: true });
        \\try {
        \\  check("HTMLCollection length", e.children.length, 1);
        \\  check("HTMLCollection[0]", e.children[0], e.firstChild);
        \\  check("HTMLCollection item()", e.children.item(0), e.firstChild);
        \\  check("NamedNodeMap length", e.attributes.length, 1);
        \\  check("NamedNodeMap[0]", e.attributes[0], e.getAttributeNode("data-k"));
        \\  check("NamedNodeMap named getter", e.attributes["data-k"], e.getAttributeNode("data-k"));
        \\} catch (error) {
        \\  failures.push("threw " + error);
        \\} finally {
        \\  delete Object.prototype.get;
        \\}
        \\check("Object.prototype.get called as a trap", called, 0);
        \\failures.join("; ") || "ok"
    );
}

test "every internal method answers for its own object, and nothing of the binding is a frame script can see" {
    test_process.start();
    const agent = try protocol.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &test_process.no_hooks, .host = null, .allocator = std.heap.c_allocator });
    defer protocol.destroyAgent(agent);
    const realm = try windowRealm(agent);
    defer protocol.destroyWindowRealm(realm, .global_detached);
    (try evalOwned(realm, setup)).release();
    try expectOk(realm,
        \\const a = element(), b = element();
        \\b.setAttribute("data-other", "w");
        \\// has / getOwnPropertyDescriptor / ownKeys: each object's own.
        \\check("'data-k' in a.attributes", "data-k" in a.attributes, true);
        \\check("'data-other' in a.attributes", "data-other" in a.attributes, false);
        \\check("'data-other' in b.attributes", "data-other" in b.attributes, true);
        \\check("1 in a.attributes", 1 in a.attributes, false);
        \\check("1 in b.attributes", 1 in b.attributes, true);
        \\check("a.attributes keys", Object.getOwnPropertyNames(a.attributes).join(), "0,data-k");
        \\check("b.attributes keys", Object.getOwnPropertyNames(b.attributes).join(), "0,1,data-k,data-other");
        \\const described = Object.getOwnPropertyDescriptor(b.attributes, "data-other");
        \\check("b.attributes' named property's value", described && described.value, b.getAttributeNode("data-other"));
        \\check("a.attributes has no such property", Object.getOwnPropertyDescriptor(a.attributes, "data-other"), undefined);
        \\check("a.children keys", Object.getOwnPropertyNames(a.children).join(), "0");
        \\// set: an expando of one is not the other's.
        \\a.children.expando = 5;
        \\check("an expando on a.children", a.children.expando, 5);
        \\check("is not on b.children", b.children.expando, undefined);
        \\check("a.children keys with it", Object.getOwnPropertyNames(a.children).join(), "0,expando");
        \\// deleteProperty.
        \\check("delete a.children.expando", delete a.children.expando, true);
        \\check("deleted", "expando" in a.children, false);
        \\// defineProperty.
        \\Object.defineProperty(b.children, "defined", { value: 7, configurable: true });
        \\check("defineProperty on b.children", b.children.defined, 7);
        \\check("is not on a.children", "defined" in a.children, false);
        \\// getPrototypeOf / setPrototypeOf / isExtensible.
        \\check("getPrototypeOf", Object.getPrototypeOf(a.children), HTMLCollection.prototype);
        \\check("isExtensible", Object.isExtensible(a.attributes), true);
        \\const other = Object.create(HTMLCollection.prototype);
        \\check("setPrototypeOf", Reflect.setPrototypeOf(b.children, other), true);
        \\check("changed b.children's prototype", Object.getPrototypeOf(b.children), other);
        \\check("and not a.children's", Object.getPrototypeOf(a.children), HTMLCollection.prototype);
        \\
        \\// A setter an assignment reaches on the prototype sees only script's functions, in
        \\// its structured stack trace and as its caller.
        \\let frames = null, caller = "unread";
        \\Object.defineProperty(HTMLCollection.prototype, "probe", {
        \\  set: function (v) {
        \\    const old = Error.prepareStackTrace;
        \\    Error.prepareStackTrace = (error, sites) => sites.map(site => site.getFunction());
        \\    try { frames = new Error().stack; } finally { Error.prepareStackTrace = old; }
        \\    caller = arguments.callee.caller;
        \\  },
        \\  configurable: true,
        \\});
        \\function assign() { a.children.probe = 1; }
        \\try { assign(); } finally { delete HTMLCollection.prototype.probe; }
        \\const native = f => typeof f === "function" && /^function [^{]*\{\s*\[native code\]\s*\}$/.test(Function.prototype.toString.call(f));
        \\check("the setter ran", Array.isArray(frames), true);
        \\check("native functions in the stack trace", (frames || []).filter(native).length, 0);
        \\check("the setter's caller is no native function", native(caller), false);
        \\failures.join("; ") || "ok"
    );
}
