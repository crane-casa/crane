//! Lane evt657 (GitHub #657): a value an instance keeps on a traced edge from
//! its wrapper - ErrorEvent's error, and every other engine.TracedSlot - is
//! read straight off the owner's wrapper when the owner's agent is the
//! thread's: its private key the agent's own, made once per slot (one
//! v8::Private per slot kind for the agent's life), no realm entered and no
//! holder handle made, the read in the wrapper's own realm as before. That
//! was 4,476 instructions an `e.detail` read, linux-2, main 081f928ea: the
//! key formatted and looked up in V8's registry of private symbols on every
//! read, the realm entered, the wrapper's handle copied.
//!
//! What the read answers is unchanged wherever it is read: the tests pin, at
//! main before the change, what an isolated world and a same-origin frame's
//! realm read (the [ruling evt657-1] condition), and that a read with nothing
//! stored is still null. The direct read only skips work, so the first test
//! counts that it engaged (ReadPathCounts.traced_value_direct_reads, Debug
//! builds') and the last that a Window's value - which hangs from its
//! realm's retained store, not its wrapper - is read the old way.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const v8 = @import("v8");
const ffi = v8.ffi;
const fixture = @import("evt657_page.zig");

fn directReads(page: *fixture.Page) !u64 {
    return (try page.record()).read_path_counts.traced_value_direct_reads;
}

test "evt657: a value on a wrapper's slot read from its own realm takes the direct read, and is the object stored" {
    var page = try fixture.Page.make();
    defer page.end();
    const before = if (builtin.mode == .debug) try directReads(&page) else 0;
    // ErrorEvent's error is on its wrapper's slot (CustomEvent's detail was,
    // until lane node650 kept it in the event).
    try fixture.expect(page.realm,
        \\const d = { n: 5 };
        \\const e = new ErrorEvent('x', { error: d });
        \\let sum = 0;
        \\for (let i = 0; i < 10; i++) sum += e.error.n;
        \\const none = new ErrorEvent('y');
        \\const prim = new ErrorEvent('z', { error: 'text' });
        \\[sum, e.error === d, String(none.error), prim.error, typeof e.error].join(' ')
    , "50 true undefined text object");
    if (builtin.mode == .debug) try testing.expect(try directReads(&page) >= before + 10);
}

test "evt657: a CustomEvent's detail read from its own realm is the object stored, and no read of its wrapper" {
    var page = try fixture.Page.make();
    defer page.end();
    const before = if (builtin.mode == .debug) try directReads(&page) else 0;
    try fixture.expect(page.realm,
        \\const d = { n: 5 };
        \\const e = new CustomEvent('x', { detail: d });
        \\let sum = 0;
        \\for (let i = 0; i < 10; i++) sum += e.detail.n;
        \\const none = new CustomEvent('y');
        \\const prim = new CustomEvent('z', { detail: 'text' });
        \\[sum, e.detail === d, String(none.detail), prim.detail, typeof e.detail].join(' ')
    , "50 true null text object");
    if (builtin.mode == .debug) try testing.expectEqual(before, try directReads(&page));
}

test "evt657: a detail read in an isolated world answers as before - a clone, the world's wrapper, or null" {
    var page = try fixture.Page.make();
    defer page.end();
    const world = try page.world(1);
    try fixture.ok(world,
        \\globalThis.seen = [];
        \\document.body.addEventListener('detail', (event) => {
        \\  const d = event.detail;
        \\  const again = event.detail;
        \\  if (d === null) { seen.push('null'); return; }
        \\  if (typeof d !== 'object') { seen.push(typeof d + ':' + String(d)); return; }
        \\  if (d instanceof Node) { seen.push('node:' + String(d === document.body) + ':' + String(d === again)); return; }
        \\  seen.push('object:' + String(Object.getPrototypeOf(d) === Object.prototype) + ':' + String(d.a) + ':' + String(d === again));
        \\});
        \\'ok'
    );
    try fixture.ok(page.realm,
        \\const fire = (detail) => document.body.dispatchEvent(new CustomEvent('detail', { detail }));
        \\fire({ a: 1 });
        \\fire(document.body);
        \\fire(() => 1);
        \\fire(7);
        \\fire(null);
        \\'ok'
    );
    try fixture.expect(world, "seen.join(' ')", "object:true:1:false node:true:true null number:7 null");
}

test "evt657: a detail read from a same-origin frame's realm is the page's own object" {
    var page = try fixture.Page.make();
    defer page.end();
    const frame = try page.frameRealm();
    try fixture.ok(page.realm, "globalThis.pageDetail = { a: 1 }; globalThis.pageEvent = new CustomEvent('x', { detail: pageDetail }); 'ok'");
    const event = try fixture.global(page.realm, "pageEvent");
    defer ffi.v8_Global_Dispose(event);
    const detail = try fixture.global(page.realm, "pageDetail");
    defer ffi.v8_Global_Dispose(detail);
    try fixture.setGlobal(frame, "parentEvent", event);
    try fixture.setGlobal(frame, "parentDetail", detail);
    // Through the page's getter (the event's own prototype) and through the
    // frame's CustomEvent.prototype getter: the page's object both ways, not
    // a copy in the frame's realm.
    try fixture.expect(frame,
        \\const own = Object.getOwnPropertyDescriptor(CustomEvent.prototype, 'detail').get;
        \\const viaFrame = own.call(parentEvent);
        \\[parentEvent.detail === parentDetail, viaFrame === parentDetail, Object.getPrototypeOf(viaFrame) === Object.prototype, viaFrame.a].join(' ')
    , "true true false 1");
}

test "evt657: a Window's traced value hangs from its realm's retained store and is read the old way" {
    var page = try fixture.Page.make();
    defer page.end();
    const record = page.realm.getRealm() orelse return error.NoWindow;
    const window: *runtime.Instance = @ptrCast(@alignCast(record.global_object orelse return error.NoWindow));
    try fixture.ok(page.realm, "globalThis.kept = { a: 2 }; 'ok'");
    const value = try fixture.global(page.realm, "kept");
    defer ffi.v8_Global_Dispose(value);
    const slot: engine.TracedSlot = .{ .name = "evt657:window" };
    try engine.traceValueChecked(window, runtime.JSValue.fromHandle(@ptrCast(value)), slot);
    defer engine.forgetTracedChild(window, slot);
    const before = if (builtin.mode == .debug) try directReads(&page) else 0;
    const read = engine.tracedValue(window, slot) orelse return error.NoValue;
    defer read.release();
    if (builtin.mode == .debug) try testing.expectEqual(before, try directReads(&page));
    try testing.expect(engine.sameValue(page.realm, read.value, runtime.JSValue.fromHandle(@ptrCast(value))));
}

test "evt657: a slot name made in a buffer reads its own value, never the key of the name its bytes held before" {
    var page = try fixture.Page.make();
    defer page.end();
    try fixture.ok(page.realm, "globalThis.owner = new EventTarget(); globalThis.first = { n: 1 }; globalThis.second = { n: 2 }; 'ok'");
    const owner_handle = try fixture.global(page.realm, "owner");
    defer ffi.v8_Global_Dispose(owner_handle);
    const owner = engine.convertToPlatformObject(page.realm, runtime.JSValue.fromHandle(@ptrCast(owner_handle))) orelse return error.NotAPlatformObject;
    const first = try fixture.global(page.realm, "first");
    defer ffi.v8_Global_Dispose(first);
    const second = try fixture.global(page.realm, "second");
    defer ffi.v8_Global_Dispose(second);
    // One buffer, two names of one length at its address in turn.
    var name: [10]u8 = "evt657:aa_".*;
    const slot: engine.TracedSlot = .{ .name = &name };
    try engine.traceValueChecked(owner, runtime.JSValue.fromHandle(@ptrCast(first)), slot);
    {
        const read = engine.tracedValue(owner, slot) orelse return error.NoValue;
        defer read.release();
        try testing.expect(engine.sameValue(page.realm, read.value, runtime.JSValue.fromHandle(@ptrCast(first))));
    }
    engine.forgetTracedChild(owner, slot);
    name = "evt657:bb_".*;
    try engine.traceValueChecked(owner, runtime.JSValue.fromHandle(@ptrCast(second)), slot);
    defer engine.forgetTracedChild(owner, slot);
    const read = engine.tracedValue(owner, slot) orelse return error.NoValue;
    defer read.release();
    try testing.expect(engine.sameValue(page.realm, read.value, runtime.JSValue.fromHandle(@ptrCast(second))));
    try fixture.ok(page.realm, "delete globalThis.owner; 'ok'");
}

/// How many private symbols V8's API registry holds - the table
/// Private::ForApi registers each name in for the isolate's life - from a
/// heap snapshot (v8_Debug_ApiPrivateSymbolCount, lane wld693); -1 when V8's
/// snapshot does not name the table.
fn apiPrivateSymbols(page: *fixture.Page) !i64 {
    const Count = struct {
        agent: *engine.Agent,
        count: i64 = -1,

        fn steps(data: ?*anyopaque) void {
            const out: *@This() = @ptrCast(@alignCast(data.?));
            out.count = ffi.v8_Debug_ApiPrivateSymbolCount(@ptrCast(@alignCast(out.agent)));
        }
    };
    var count: Count = .{ .agent = page.agent };
    try engine.runInRealm(page.realm, Count.steps, &count);
    return count.count;
}

// GitHub #693: a v8::Private::ForApi name stays in the isolate's registry for
// the isolate's life, so a key must be made from a fixed name, once. The
// direct read's key is Private::ForApi("crane:traced:<slot name>") - the
// slot's fixed name, the same the old path looked up on every read - made
// once per slot for the agent (TracedKeys). 1,000 reads, in the page's realm,
// in a same-origin frame's realm and of the page's events from the frame,
// must add no name to the registry.
test "evt657: 1,000 slot reads in two realms add no name to V8's private-symbol registry" {
    var page = try fixture.Page.make();
    defer page.end();
    const frame = try page.frameRealm();
    const reader =
        \\globalThis.makeEvent = (n) => new ErrorEvent('x', { error: { n } });
        \\globalThis.readDetails = (make, count) => { let sum = 0; for (let i = 0; i < count; i++) sum += make(1).error.n; return String(sum); };
        \\'ok'
    ;
    try fixture.ok(page.realm, reader);
    try fixture.ok(frame, reader);
    const page_make = try fixture.global(page.realm, "makeEvent");
    defer ffi.v8_Global_Dispose(page_make);
    try fixture.setGlobal(frame, "parentMakeEvent", page_make);
    // The first read in each makes what it makes once: the slot's key.
    try fixture.expect(page.realm, "readDetails(makeEvent, 1)", "1");
    try fixture.expect(frame, "readDetails(makeEvent, 1) + readDetails(parentMakeEvent, 1)", "11");
    const before = try apiPrivateSymbols(&page);
    const direct_before = if (builtin.mode == .debug) try directReads(&page) else 0;
    try fixture.expect(page.realm, "readDetails(makeEvent, 400)", "400");
    try fixture.expect(frame, "readDetails(makeEvent, 400)", "400");
    try fixture.expect(frame, "readDetails(parentMakeEvent, 200)", "200");
    const after = try apiPrivateSymbols(&page);
    std.debug.print("V8's API private symbols: {d} before, {d} after 1,000 slot reads\n", .{ before, after });
    // The count is V8's own: its heap snapshot names the registry.
    try testing.expect(before >= 0);
    try testing.expectEqual(before, after);
    if (builtin.mode == .debug) try testing.expect(try directReads(&page) >= direct_before + 1000);
}
