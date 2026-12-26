//! node650 (GitHub #650): a realm's wrappers of an interface are copies of
//! one prepared object the realm keeps (v8_wrapper.cpp preparedObject).
//!
//! Every wrapper was InstanceTemplate()->NewInstance(), which itself copies an
//! instance V8 caches in the context, behind an execution scope and two
//! look-ups. Blink copies its own (V8PerContextData::wrapper_boilerplates_).
//!
//! What a copy may not bring along is what these tests hold: a wrapper made
//! after a page changed another one is as WebIDL makes it, each realm's has
//! its own prototype, a realm that ended is not kept by its prepared objects,
//! and no script and no debugger is ever handed one.

const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const runtime = @import("runtime");
const v8 = @import("v8");
const ffi = v8.ffi;
const page_mod = @import("evt657_page.zig");
const Page = page_mod.Page;

fn prepared(page: *const Page) u64 {
    return ffi.v8_Debug_PreparedObjects(@ptrCast(@alignCast(page.agent)));
}

test "node650: a realm prepares one object for an interface, however many it wraps" {
    var page = try Page.make();
    defer page.end();
    const before = prepared(&page);
    try page_mod.ok(page.realm, "for (let i = 0; i < 100; i++) document.createElement('meter'); 'ok'");
    try testing.expectEqual(before + 1, prepared(&page));
    // An interface of another element is another one.
    try page_mod.ok(page.realm, "for (let i = 0; i < 100; i++) { document.createElement('progress'); document.createElement('meter'); } 'ok'");
    try testing.expectEqual(before + 2, prepared(&page));
}

test "node650: nothing done to one wrapper is on the next" {
    var page = try Page.make();
    defer page.end();
    try page_mod.ok(page.realm,
        \\(() => {
        \\  const plain = () => {
        \\    const el = document.createElement('meter');
        \\    const got = [Reflect.ownKeys(el).length, Object.isExtensible(el),
        \\      Object.getPrototypeOf(el) === HTMLMeterElement.prototype, el.localName, el.own, el[0], el[Symbol.for('s')]].join();
        \\    return got === '0,true,true,meter,,,' ? null : got;
        \\  };
        \\  const steps = {
        \\    first: () => {},
        \\    'own properties': () => { const el = document.createElement('meter'); for (let i = 0; i < 40; i++) el['own' + i] = i; el.own = 1; },
        \\    'an element': () => { document.createElement('meter')[0] = 'zero'; },
        \\    'a symbol': () => { document.createElement('meter')[Symbol.for('s')] = 1; },
        \\    'a key of a WeakMap': () => { globalThis.map = new WeakMap(); map.set(document.createElement('meter'), 1); },
        \\    'an accessor': () => { Object.defineProperty(document.createElement('meter'), 'own', { get() { return 1; } }); },
        \\    'another prototype': () => { Object.setPrototypeOf(document.createElement('meter'), { own: 1 }); },
        \\    frozen: () => { Object.freeze(document.createElement('meter')); },
        \\    'a class of its own': () => { Object.setPrototypeOf(document.createElement('meter'), class extends HTMLMeterElement {}.prototype); },
        \\  };
        \\  for (const [what, step] of Object.entries(steps)) {
        \\    step();
        \\    const got = plain();
        \\    if (got) return what + ': ' + got;
        \\  }
        \\  // Two wrappers are two objects, each its own node's.
        \\  const a = document.createElement('meter'), b = document.createElement('meter');
        \\  a.id = 'a'; b.id = 'b';
        \\  if (a === b || a.id !== 'a' || b.id !== 'b') return 'shared';
        \\  // What a page puts on the prototype is on every one, before and after.
        \\  HTMLMeterElement.prototype.mine = 7;
        \\  if (a.mine !== 7 || document.createElement('meter').mine !== 7) return 'the prototype';
        \\  return 'ok';
        \\})()
    );
}

test "node650: an own property the interface gives each instance is on every copy" {
    var page = try Page.make();
    defer page.end();
    // An Event the platform makes, not a constructor: Document.createEvent.
    try page_mod.ok(page.realm,
        \\(() => {
        \\  let first;
        \\  for (let i = 0; i < 3; i++) {
        \\    const e = document.createEvent('Event');
        \\    const own = Object.getOwnPropertyDescriptor(e, 'isTrusted');
        \\    if (!own || own.configurable || !own.enumerable || typeof own.get !== 'function') return 'no isTrusted at ' + i;
        \\    if (first && own.get !== first) return 'another getter at ' + i;
        \\    first = own.get;
        \\    if (e.isTrusted !== false || Reflect.ownKeys(e).join() !== 'isTrusted') return 'own keys at ' + i;
        \\    e.extra = i;
        \\  }
        \\  return 'ok';
        \\})()
    );
}

test "node650: each realm of an isolate copies its own object" {
    var page = try Page.make();
    defer page.end();
    try page_mod.ok(page.realm, "document.createElement('div'); 'ok'");
    const frame = try page.frameRealm();
    const theirs = try page_mod.global(frame, "globalThis");
    defer ffi.v8_Global_Dispose(theirs);
    try page_mod.setGlobal(page.realm, "frame", theirs);
    const before = prepared(&page);
    try page_mod.ok(page.realm,
        \\(() => {
        \\  // Made by the frame's realm, not by its script.
        \\  for (let i = 0; i < 2; i++) {
        \\    const mine = new AbortController().signal, its = new frame.AbortController().signal;
        \\    if (Object.getPrototypeOf(mine) !== AbortSignal.prototype) return 'the page has another prototype';
        \\    if (Object.getPrototypeOf(its) !== frame.AbortSignal.prototype) return 'the frame has another prototype';
        \\    if (its instanceof AbortSignal) return 'the frame made one of the page';
        \\  }
        \\  return 'ok';
        \\})()
    );
    // Each realm's own: a signal's, which native code makes, and a controller's, which its constructor's next object is
    // told by.
    try testing.expectEqual(before + 4, prepared(&page));
}

test "node650: a realm prepares objects of more interfaces than one of its rooms has fields" {
    var page = try Page.make();
    defer page.end();
    // What a realm keeps is in rooms of 40 fields, each with the next one behind it (v8_wrapper.cpp `keepInRealm`): here are more
    // interfaces than two rooms have fields for.
    const rounds =
        \\(() => {
        \\  const html = 'a area audio base blockquote br button canvas caption col data datalist del details dialog div dl embed fieldset font form ' +
        \\    'frameset h1 hr iframe img input label legend li link map menu meta meter object ol optgroup option output p param picture pre ' +
        \\    'progress script select slot source span style table tbody td template textarea time title tr track ul video';
        \\  const svg = 'svg g rect circle ellipse line path polygon polyline text tspan textPath image use defs symbol linearGradient ' +
        \\    'radialGradient stop clipPath mask pattern marker a desc title style script switch foreignObject view';
        \\  const made = [...html.split(' ').map(n => document.createElement(n)),
        \\    ...svg.split(' ').map(n => document.createElementNS('http://www.w3.org/2000/svg', n))];
        \\  for (const e of made) {
        \\    const its = globalThis[e.constructor.name];
        \\    if (its !== e.constructor || Object.getPrototypeOf(e) !== its.prototype) return e.localName + ' is a ' + e.constructor.name;
        \\  }
        \\  return new Set(made.map(e => e.constructor)).size > 80 ? 'ok' : 'too few interfaces';
        \\})()
    ;
    const before = prepared(&page);
    try page_mod.ok(page.realm, rounds);
    const after = prepared(&page);
    try testing.expect(after - before > 80);
    // Each is found again, in whichever room it is.
    try page_mod.ok(page.realm, rounds);
    try page_mod.ok(page.realm, rounds);
    try testing.expectEqual(after, prepared(&page));
}

test "node650: a realm that ended is not kept by its prepared objects" {
    var page = try Page.make();
    defer page.end();
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(page.agent));
    // The realm's own Object, held weakly by the page.
    const gone = try page.realmWith(.{});
    {
        errdefer engine.destroyWindowRealm(gone, .global_detached);
        try page_mod.ok(gone, "new AbortController().signal; new Headers([['a', '1']]); 'ok'");
        const theirs = try page_mod.global(gone, "Object");
        defer ffi.v8_Global_Dispose(theirs);
        try page_mod.setGlobal(page.realm, "theirs", theirs);
        try page_mod.ok(page.realm, "globalThis.ref = new WeakRef(theirs); delete globalThis.theirs; 'ok'");
    }
    engine.destroyWindowRealm(gone, .global_detached);
    for (0..3) |_| ffi.v8_Isolate_RequestGarbageCollection(isolate);
    try page_mod.expect(page.realm, "String(ref.deref())", "undefined");
}

const has_inspector = engine.capabilities.inspector_protocol != .unsupported;

/// The last message a session's channel received.
const Channel = struct {
    last: []u8 = &.{},

    fn send(host: ?*anyopaque, message: []const u8) void {
        const self: *Channel = @ptrCast(@alignCast(host.?));
        const copy = testing.allocator.dupe(u8, message) catch return;
        testing.allocator.free(self.last);
        self.last = copy;
    }
};

/// `prototype`'s objects are the two that `steps` keeps.
fn queryAnswersThePagesOwn(comptime prototype: []const u8, comptime steps: []const u8) !void {
    var page = try Page.make();
    defer page.end();
    try page_mod.ok(page.realm, steps ++ " 'ok'");
    var channel: Channel = .{};
    defer testing.allocator.free(channel.last);
    const session = try engine.inspectorConnect(page.agent, 1, .{ .context = &channel, .send = Channel.send });
    defer engine.inspectorDisconnect(session);
    const id = try engine.inspectorContextCreated(&.{ .realm = page.realm, .group = 1, .origin = "https://evt657.test", .aux_data = "{\"isDefault\":true}", .is_default = true });

    var buffer: [512]u8 = undefined;
    engine.inspectorDispatch(session, try std.fmt.bufPrint(&buffer, "{{\"id\":1,\"method\":\"Runtime.evaluate\",\"params\":{{\"expression\":\"" ++ prototype ++ "\",\"contextId\":{d}}}}}", .{id}));
    const marker = "\"objectId\":\"";
    const start = (std.mem.indexOf(u8, channel.last, marker) orelse return error.NoObjectId) + marker.len;
    const end = std.mem.indexOfScalarPos(u8, channel.last, start, '"') orelse return error.NoObjectId;
    engine.inspectorDispatch(session, try std.fmt.bufPrint(&buffer, "{{\"id\":2,\"method\":\"Runtime.queryObjects\",\"params\":{{\"prototypeObjectId\":\"{s}\"}}}}", .{channel.last[start..end]}));
    // The two the page made; not the realm's prepared object, nor the
    // instance V8 caches for the template.
    if (std.mem.indexOf(u8, channel.last, "\"description\":\"Array(2)\"") == null) {
        std.debug.print("received: {s}\n", .{channel.last});
        return error.TestUnexpectedResult;
    }
}

test "node650: a debugger's query for an interface's objects answers the page's alone" {
    if (!has_inspector) return error.SkipZigTest;
    try queryAnswersThePagesOwn("HTMLMeterElement.prototype", "globalThis.kept = [document.createElement('meter'), document.createElement('meter')];");
    // An interface whose objects have no state (stateless_objects.zig): nothing but the object says that it is the page's.
    try queryAnswersThePagesOwn("XMLSerializer.prototype", "new XMLSerializer(); for (let i = 0; i < 50; i++) globalThis.kept = [new XMLSerializer(), new XMLSerializer()];");
    // One whose objects' state is numbers of their own (number_objects.zig).
    try queryAnswersThePagesOwn("DOMPoint.prototype", "new DOMPoint(); for (let i = 0; i < 50; i++) globalThis.kept = [new DOMPoint(i), new DOMPoint(i, 0.5)];");
}
