//! Lane bind621: a node keeps the objects its attributes answer with - an element's classList, dataset and
//! style, a document's implementation, a select's options - and outlives the realm such a child was wrapped in.
//!
//! A child's wrapper is made in the child's relevant realm, or, once that realm has ended, in the realm that reads it
//! first (conversions.instanceToV8InWorld), and the cache of the realm it was wrapped in frees the child as the realm
//! ends. A node lives past any realm's end while its tree or a reference holds it, and it kept naming the child.
//! So a read through a live realm found a freed object: once the element's own realm had ended after a read of its own,
//! and once the realm that had read first had ended.
//!
//! What script sees: a node of an ended realm answers its attributes, with one object for every realm that reads it
//! and a new one once the realm that object was wrapped in is gone. And so does such an object, for its own children.
//!
//! Real V8, a real agent and Window realms of it, as tests/v8/sop673_same_object_keys_test.zig.

const std = @import("std");
const test_process = @import("test_process.zig");
const testing = std.testing;
const runtime = @import("runtime");
const protocol = @import("engine");
const interfaces = @import("interfaces");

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

const no_hooks: protocol.HostHooks = .{};

fn windowRealm(agent: *protocol.Agent) !runtime.Context {
    return protocol.createWindowRealm(&.{
        .agent_cluster_cross_origin_isolated = true,
        .agent = agent,
        .allocator = std.heap.c_allocator,
        .from_snapshot = false,
        .timer = null,
        .origin = "https://bind621.test",
        .create_global_object = WindowHost.createGlobalObject,
    });
}

/// Run `source` in `realm`; it must complete with `expected`.
fn expectIn(realm: runtime.Context, source: []const u8, expected: []const u8) !void {
    var reports: Reports = .{};
    const got = protocol.evaluateClassicScriptToString(realm, .{ .utf8 = source }, "", null, testing.allocator, reports.reporter()) catch |err| {
        std.debug.print("evaluating failed ({s}, {d} reported): {s}\n", .{ @errorName(err), reports.count, source });
        return err;
    };
    defer testing.allocator.free(got);
    try testing.expectEqual(@as(usize, 0), reports.count);
    try testing.expectEqualStrings(expected, got);
}

fn expectOk(realm: runtime.Context, source: []const u8) !void {
    try expectIn(realm, source, "ok");
}

/// Give `to`'s global a property `name` whose value is `source` evaluated in
/// `from` (as tests/v8/cross_realm_wrapper_test.zig does).
fn share(from: runtime.Context, source: []const u8, to: runtime.Context, name: []const u8) !void {
    var reports: Reports = .{};
    const value = try protocol.evaluateClassicScript(from, .{ .utf8 = source }, "", null, reports.reporter());
    defer value.release();
    const global = try protocol.evaluateClassicScript(to, .{ .utf8 = "globalThis" }, "", null, reports.reporter());
    defer global.release();
    try testing.expectEqual(@as(usize, 0), reports.count);
    try protocol.defineOwnProperty(to, global.value, name, value.value, .{ .writable = true, .enumerable = false, .configurable = true });
}

/// An agent and one realm of it that lives for the test: the realm the
/// collections run in, while the realms under test come and go.
const Page = struct {
    agent: *protocol.Agent,
    realm: runtime.Context,

    fn open() !Page {
        test_process.start();
        const agent = try protocol.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &no_hooks, .host = null, .allocator = std.heap.c_allocator });
        errdefer protocol.destroyAgent(agent);
        return .{ .agent = agent, .realm = try windowRealm(agent) };
    }

    fn close(self: Page) void {
        protocol.destroyWindowRealm(self.realm, .global_detached);
        protocol.destroyAgent(self.agent);
    }

    fn collect(self: Page) !void {
        const Collect = struct {
            fn steps(data: ?*anyopaque) void {
                protocol.requestGarbageCollection(@ptrCast(@alignCast(data.?)));
            }
        };
        for (0..3) |_| {
            try protocol.performMicrotaskCheckpoint(self.agent);
            try protocol.runInRealm(self.realm, Collect.steps, self.agent);
        }
    }
};

/// A realm of a page's agent that the test ends before its page's.
const Frame = struct {
    realm: runtime.Context,
    ended: bool = false,

    fn open(page: Page) !Frame {
        return .{ .realm = try windowRealm(page.agent) };
    }

    fn end(self: *Frame) void {
        if (self.ended) return;
        self.ended = true;
        protocol.destroyWindowRealm(self.realm, .global_detached);
    }
};

/// One attribute that answers with an object its node keeps: the document `make` gives the node in, the interface whose
/// getter reads it, and an expression of `v`, its value, that uses the object, with what that comes to.
const Attribute = struct {
    make: []const u8 = "el = doc.createElement('div'); el.setAttribute('class', 'a b'); el.setAttribute('data-x', '1'); " ++
        "el.setAttribute('style', 'color: red'); el.setAttribute('part', 'p'); el.appendChild(doc.createElement('p'));",
    interface: []const u8,
    name: []const u8,
    use: []const u8,
    value: []const u8,

    /// The attribute read through the running realm's own getter.
    fn read(comptime self: Attribute) []const u8 {
        return "Object.getOwnPropertyDescriptor(" ++ self.interface ++ ".prototype, '" ++ self.name ++ "').get.call(el)";
    }

    /// The child is the same object at each read, of the reading realm's or another's, and answers.
    fn answers(comptime self: Attribute) []const u8 {
        return "(() => { const v = " ++ self.read() ++ "; return [v === " ++ self.read() ++ ", " ++ self.use ++ "].join(); })()";
    }

    fn expect(comptime self: Attribute, realm: runtime.Context) !void {
        try expectIn(realm, comptime self.answers(), "true," ++ self.value);
    }

    fn open(comptime self: Attribute, page: Page, realms: []const *Frame) !void {
        const own = realms[0].realm;
        try expectOk(own, "globalThis.el = null; { const doc = new Document().implementation.createHTMLDocument(''); " ++ self.make ++ " } 'ok'");
        for (realms[1..]) |frame| try share(own, "el", frame.realm, "el");
        try share(own, "el", page.realm, "el");
    }

    /// The node's own realm read the child, and ended; another realm reads.
    fn ownRealmRead(comptime self: Attribute) !void {
        const page = try Page.open();
        defer page.close();
        var own = try Frame.open(page);
        defer own.end();
        try self.open(page, &.{&own});
        try self.expect(own.realm);
        own.end();
        try self.expect(page.realm);
        try page.collect();
        try self.expect(page.realm);
    }

    /// The node's realm ended unread; a second realm read the child, and ended; a third reads - which had read it too, or
    /// not.
    fn anotherRealmRead(comptime self: Attribute, both: bool) !void {
        const page = try Page.open();
        defer page.close();
        var own = try Frame.open(page);
        defer own.end();
        var first = try Frame.open(page);
        defer first.end();
        try self.open(page, &.{ &own, &first });
        own.end();
        try self.expect(first.realm);
        if (both) try self.expect(page.realm);
        first.end();
        try self.expect(page.realm);
        try page.collect();
        try self.expect(page.realm);
    }

    fn everyOrder(comptime self: Attribute) !void {
        try self.ownRealmRead();
        try self.anotherRealmRead(false);
        try self.anotherRealmRead(true);
    }
};

const leaf = struct {
    const link = "el = doc.createElement('link'); el.setAttribute('rel', 'a b');";
    const rect = "el = doc.createElementNS('http://www.w3.org/2000/svg', 'rect'); el.setAttribute('width', '5');";
};

test "classList past the end of the realm it was wrapped in" {
    try (Attribute{ .interface = "Element", .name = "classList", .use = "v.length", .value = "2" }).everyOrder();
}

test "part past the end of the realm it was wrapped in" {
    try (Attribute{ .interface = "Element", .name = "part", .use = "v.length", .value = "1" }).everyOrder();
}

test "dataset past the end of the realm it was wrapped in" {
    try (Attribute{ .interface = "HTMLElement", .name = "dataset", .use = "v.x", .value = "1" }).everyOrder();
}

test "style past the end of the realm it was wrapped in" {
    try (Attribute{ .interface = "HTMLElement", .name = "style", .use = "v.length", .value = "1" }).everyOrder();
}

test "attributes past the end of the realm it was wrapped in" {
    try (Attribute{ .interface = "Element", .name = "attributes", .use = "v.length", .value = "4" }).everyOrder();
}

test "children past the end of the realm it was wrapped in" {
    try (Attribute{ .interface = "Element", .name = "children", .use = "v.length", .value = "1" }).everyOrder();
}

test "childNodes past the end of the realm it was wrapped in" {
    try (Attribute{ .interface = "Node", .name = "childNodes", .use = "v.length", .value = "1" }).everyOrder();
}

test "a link's relList, in its own State, past the end of the realm it was wrapped in" {
    try (Attribute{ .make = leaf.link, .interface = "HTMLLinkElement", .name = "relList", .use = "v.length", .value = "2" }).everyOrder();
}

test "an SVG shape's animated length past the end of the realm it was wrapped in" {
    try (Attribute{ .make = leaf.rect, .interface = "SVGRectElement", .name = "width", .use = "v.baseVal.value", .value = "5" }).everyOrder();
}

test "a document's implementation past the end of the realm it was wrapped in" {
    try (Attribute{ .make = "el = doc;", .interface = "Document", .name = "implementation", .use = "v.hasFeature()", .value = "true" }).everyOrder();
}

test "a document's styleSheets past the end of the realm it was wrapped in" {
    try (Attribute{ .make = "el = doc;", .interface = "Document", .name = "styleSheets", .use = "v.length", .value = "0" }).everyOrder();
}

test "a document's forms past the end of the realm it was wrapped in" {
    try (Attribute{ .make = "el = doc;", .interface = "Document", .name = "forms", .use = "v.length", .value = "0" }).everyOrder();
}

test "an input's validity, which its impl keeps, past the end of the realm it was wrapped in" {
    try (Attribute{ .make = "el = doc.createElement('input');", .interface = "HTMLInputElement", .name = "validity", .use = "v.valid", .value = "true" }).everyOrder();
}

test "a select's options, which its impl keeps, past the end of the realm it was wrapped in" {
    try (Attribute{ .make = "el = doc.createElement('select'); el.appendChild(doc.createElement('option'));", .interface = "HTMLSelectElement", .name = "options", .use = "v.length", .value = "1" }).everyOrder();
}

test "a media element's text tracks, which its impl keeps, past the end of the realm it was wrapped in" {
    try (Attribute{ .make = "el = doc.createElement('video');", .interface = "HTMLMediaElement", .name = "textTracks", .use = "v.length", .value = "0" }).everyOrder();
}

test "a dead realm's shadow root's styleSheets, which its impl keeps, past the end of the realm it was wrapped in" {
    try (Attribute{ .make = "el = doc.createElement('div').attachShadow({ mode: 'open' });", .interface = "ShadowRoot", .name = "styleSheets", .use = "v.length", .value = "0" }).everyOrder();
}

test "an SVG shape's animated length keeps its baseVal past the end of the realm that one was wrapped in" {
    // The owner need be no node: an object made for a node of an ended realm is wrapped by the realm that reads it first,
    // and its own child by the realm that reads that one first - another, whose end took the child from under its owner.
    const page = try Page.open();
    defer page.close();
    var own = try Frame.open(page);
    defer own.end();
    var first = try Frame.open(page);
    defer first.end();
    try expectOk(own.realm, "globalThis.el = null; { const doc = new Document().implementation.createHTMLDocument(''); " ++ leaf.rect ++ " } 'ok'");
    try share(own.realm, "el", page.realm, "el");
    own.end();
    const get = "Object.getOwnPropertyDescriptor(";
    try expectOk(page.realm, "globalThis.width = " ++ get ++ "SVGRectElement.prototype, 'width').get.call(el); 'ok'");
    try share(page.realm, "width", first.realm, "width");
    try expectIn(first.realm, get ++ "SVGAnimatedLength.prototype, 'baseVal').get.call(width).value", "5");
    first.end();
    try expectIn(page.realm, "[width.baseVal === width.baseVal, width.baseVal.value].join()", "true,5");
    try page.collect();
    try expectIn(page.realm, "[width.baseVal === width.baseVal, width.baseVal.value].join()", "true,5");
}
