//! Lane node650 (GitHub #650): a CustomEvent keeps its detail itself.
//!
//! The detail was an edge on the event's wrapper: a private property, set
//! once the wrapper existed, and until then an entry of the realm's wrapper
//! cache with a copy of the slot's name and a handle - for every CustomEvent,
//! the ones with no detail included, whose value is null. Every browser keeps
//! it as one field of the event: Blink CustomEvent::detail_, a
//! TraceWrapperV8Reference (core/dom/events/custom_event.h; an empty one
//! reads null), WebKit m_detail, a JSValueInWrappedObject (dom/CustomEvent.h),
//! Gecko mDetail, a JS::Value traced with the event (dom/events/
//! CustomEvent.h). Crane's is engine.TracedValueHold: a primitive is the
//! value itself, anything else a traced hold the event's wrapper keeps.
//!
//! Pinned here: nothing is left on the wrapper and a primitive takes no hold;
//! a hold lives as long as its event, wrapped or not, and no longer; a cycle
//! through the detail is collected; a replaced detail is let go; and an event
//! only an isolated world still holds keeps its detail for that world.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const webidl = @import("webidl");
const v8 = @import("v8");
const ffi = v8.ffi;
const fixture = @import("evt657_page.zig");

/// The agent's live traced holds (its hold slab's cells in use).
fn liveHolds() u64 {
    var live: u64 = 0;
    ffi.v8_test_TracedHolds_Stats(ffi.v8_Isolate_GetCurrent().?, &live, null, null);
    return live;
}

/// Whether `globalThis[name]`'s wrapper has a value on the slot `detail` was.
fn wrapperHasDetail(page: *fixture.Page, name: []const u8) !bool {
    const wrapper = try fixture.global(page.realm, name);
    defer ffi.v8_Global_Dispose(wrapper);
    const context = page.realm.getEngineContextAs(ffi.Context) orelse return error.NoContext;
    ffi.v8_Context_Enter(context);
    defer ffi.v8_Context_Exit(context);
    const key = "crane:traced:detail";
    const kept = ffi.v8_Object_GetPrivateRef(@ptrCast(wrapper), key.ptr, key.len) orelse return false;
    ffi.v8_Global_Dispose(kept);
    return true;
}

fn collect(page: *fixture.Page) !void {
    try fixture.ok(page.realm, "TestUtils.gc(); TestUtils.gc(); 'ok'");
    while (ffi.v8_Platform_PumpMessageLoop(ffi.v8_Isolate_GetCurrent().?)) {}
}

test "node650: a held primitive is the value, in two words" {
    if (@sizeOf(usize) != 8) return error.SkipZigTest;
    // The kinds a hold keeps by value are undefined, null, a boolean and a
    // number: it held a whole JSValue for them, whose largest form is a
    // string's, 40 bytes in every event, message and controller that has one.
    try testing.expectEqual(@as(usize, 16), @sizeOf(engine.TracedValueHold));
    // A CustomEvent is an Event and its detail.
    try testing.expectEqual(@sizeOf(interfaces.Event.State) + 16, @sizeOf(interfaces.CustomEvent.State));
}

test "node650: a CustomEvent's detail is no property of its wrapper, and only a detail with an engine value takes a hold" {
    var page = try fixture.Page.make();
    defer page.end();
    const Case = struct { init: []const u8, read: []const u8, holds: u64 };
    const cases = [_]Case{
        .{ .init = "", .read = "object:null", .holds = 0 },
        .{ .init = ", {}", .read = "object:null", .holds = 0 },
        .{ .init = ", { detail: undefined }", .read = "object:null", .holds = 0 },
        .{ .init = ", { detail: null }", .read = "object:null", .holds = 0 },
        .{ .init = ", { detail: 7.5 }", .read = "number:7.5", .holds = 0 },
        .{ .init = ", { detail: -0 }", .read = "number:0", .holds = 0 },
        .{ .init = ", { detail: false }", .read = "boolean:false", .holds = 0 },
        .{ .init = ", { detail: 'text' }", .read = "string:text", .holds = 1 },
        .{ .init = ", { detail: 'a\\uD800b' }", .read = "string:a\u{FFFD}b", .holds = 1 },
        .{ .init = ", { detail: 12n }", .read = "bigint:12", .holds = 1 },
        .{ .init = ", { detail: Symbol.iterator }", .read = "symbol:Symbol(Symbol.iterator)", .holds = 1 },
        .{ .init = ", { detail: [1, 2] }", .read = "object:1,2", .holds = 1 },
        .{ .init = ", { detail: document.body }", .read = "object:[object HTMLBodyElement]", .holds = 1 },
    };
    // What the first event makes once is made before the counts.
    try fixture.ok(page.realm, "globalThis.first = new CustomEvent('x', { detail: {} }); globalThis.show = (v) => typeof v + ':' + String(v).toWellFormed(); 'ok'");
    for (cases) |case| {
        const before = liveHolds();
        var make: [160]u8 = undefined;
        try fixture.ok(page.realm, try std.fmt.bufPrint(&make, "globalThis.e = new CustomEvent('x'{s}); 'ok'", .{case.init}));
        errdefer std.debug.print("new CustomEvent('x'{s})\n", .{case.init});
        try testing.expect(!try wrapperHasDetail(&page, "e"));
        try testing.expectEqual(before + case.holds, liveHolds());
        try fixture.expect(page.realm, "show(e.detail)", case.read);
        // Its own value each time, and the read keeps nothing.
        try fixture.expect(page.realm, "String(Object.is(e.detail, e.detail))", "true");
        try testing.expectEqual(before + case.holds, liveHolds());
        try fixture.ok(page.realm, "delete globalThis.e; 'ok'");
        try collect(&page);
        try testing.expectEqual(before, liveHolds());
    }
    try fixture.expect(page.realm, "String(Object.is(new CustomEvent('x', { detail: -0 }).detail, -0))", "true");
}

test "node650: a detail lives as long as its event, and a cycle through it is collected" {
    var page = try fixture.Page.make();
    defer page.end();
    const before = liveHolds();
    try fixture.ok(page.realm,
        \\globalThis.kept = new CustomEvent('k', { detail: { n: 5 } });
        \\(() => {
        \\  const d = {};
        \\  const e = new CustomEvent('c', { detail: d });
        \\  d.event = e;
        \\  globalThis.detailRef = new WeakRef(d);
        \\  globalThis.eventRef = new WeakRef(e);
        \\})();
        \\'ok'
    );
    try testing.expectEqual(before + 2, liveHolds());
    try collect(&page);
    try fixture.expect(page.realm, "[kept.detail.n, String(detailRef.deref()), String(eventRef.deref())].join(' ')", "5 undefined undefined");
    try testing.expectEqual(before + 1, liveHolds());
    // Young collections keep it too: the hold is a root there.
    ffi.v8_test_Isolate_MinorGC(ffi.v8_Isolate_GetCurrent().?, 3);
    try fixture.expect(page.realm, "String(kept.detail.n)", "5");
}

test "node650: initCustomEvent lets the detail it replaces go" {
    var page = try fixture.Page.make();
    defer page.end();
    const before = liveHolds();
    try fixture.ok(page.realm,
        \\globalThis.e = document.createEvent('CustomEvent');
        \\if (e.detail !== null) throw new Error('createEvent');
        \\(() => { const d = { a: 1 }; globalThis.ref = new WeakRef(d); e.initCustomEvent('a', false, false, d); })();
        \\'ok'
    );
    try testing.expectEqual(before + 1, liveHolds());
    try collect(&page);
    try fixture.expect(page.realm, "String(e.detail.a)", "1");
    try fixture.ok(page.realm, "e.initCustomEvent('b', false, false, { b: 2 }); 'ok'");
    try testing.expectEqual(before + 1, liveHolds());
    try collect(&page);
    try fixture.expect(page.realm, "[String(ref.deref()), e.detail.b].join(' ')", "undefined 2");
    try fixture.ok(page.realm, "e.initCustomEvent('c'); 'ok'");
    try testing.expectEqual(before, liveHolds());
    try fixture.expect(page.realm, "String(e.detail)", "null");
}

test "node650: an event native code made keeps its detail through a full collection before script has it, and leaves nothing when it is freed unwrapped" {
    var page = try fixture.Page.make();
    defer page.end();
    const Bool = webidl.Opt(bool);
    const Value = webidl.Opt(runtime.JSValue);
    const before = liveHolds();
    {
        const event = try interfaces.CustomEvent.init(testing.allocator, page.realm);
        defer runtime.Instance.deinit(event);
        try fixture.ok(page.realm, "globalThis.d = { n: 9 }; 'ok'");
        {
            const detail = try fixture.global(page.realm, "d");
            defer ffi.v8_Global_Dispose(detail);
            try interfaces.CustomEvent.call_initCustomEvent(event, runtime.DOMString.initInterned("x"), Bool.notPassed(), Bool.notPassed(), Value.passed(runtime.JSValue.fromHandle(@ptrCast(detail))));
        }
        try fixture.ok(page.realm, "delete globalThis.d; 'ok'");
        try testing.expect(!engine.hasWrapper(event));
        try testing.expectEqual(before + 1, liveHolds());
        try collect(&page);
        const read = try interfaces.CustomEvent.get_detail(event);
        const owned: engine.Owned = .{ .value = read };
        defer owned.release();
        try fixture.setGlobal(page.realm, "back", @ptrCast(read.handle.ptr));
        try fixture.expect(page.realm, "String(back.n)", "9");
        try testing.expect(!engine.hasWrapper(event));
    }
    try testing.expectEqual(before, liveHolds());
}

test "node650: an event only an isolated world still holds keeps its detail for it" {
    var page = try fixture.Page.make();
    defer page.end();
    const world = try page.world(1);
    try fixture.ok(world, "document.body.addEventListener('hand', (event) => { globalThis.kept = event; }); 'ok'");
    try fixture.ok(page.realm, "document.body.dispatchEvent(new CustomEvent('hand', { detail: { a: 1 } })); 'ok'");
    try collect(&page);
    try fixture.expect(world, "[typeof kept.detail, kept.detail && kept.detail.a].join(' ')", "object 1");
}
