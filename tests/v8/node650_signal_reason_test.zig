//! GitHub #928: where a signal has the reason that it was aborted with.
//!
//! It held it by a traced reference of its own, which V8 takes for a root in a young collection. So the exception that a page's
//! abort() made, for a request that the page had done with, lived through one with its stack, was copied, and went with the next: half
//! of the 12,000 cycles that `controller.abort()` had where the page has read the signal. Chrome 160 takes 7,200. And a page's read of
//! it made two handles and let go of them again. The signal's own wrapper has a place for it now, as a controller's had.
//!
//! What this file pins:
//! - the reason of a signal that script dropped goes in the young collection that the signal goes in, however the two came together;
//! - a page's read of it is answered in the call, from the wrapper;
//! - it stays as long as its signal does, whatever it is, and whether the signal was read before the abort, after it, or not at all;
//! - one that reaches its signal keeps nothing;
//! - an isolated world and native code read the same one.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const v8 = @import("v8");
const ffi = v8.ffi;
const page_mod = @import("evt657_page.zig");
const Page = page_mod.Page;
const ok = page_mod.ok;
const DeferredTeardown = runtime.gc.DeferredTeardown;

fn isolateOf(page: *const Page) *ffi.Isolate {
    return @ptrCast(@alignCast(page.agent));
}

/// The page's objects of the interface `name` that live.
fn live(page: *const Page, name: []const u8) usize {
    var count: usize = 0;
    var slots = page.browser.slab.iterateLive();
    while (slots.next()) |instance| if (std.mem.eql(u8, instance.vtable.name, name)) {
        count += 1;
    };
    return count;
}

/// One young collection, and what a call's end does with what it found.
fn collectYoung(page: *const Page) void {
    ffi.v8_test_Isolate_MinorGC(isolateOf(page), 1);
    _ = ffi.v8_Isolate_RunQueuedFinalizers(isolateOf(page));
}

fn collect(page: *const Page) void {
    for (0..2) |_| {
        ffi.v8_Isolate_RequestGarbageCollection(isolateOf(page));
        _ = ffi.v8_Isolate_RunQueuedFinalizers(isolateOf(page));
    }
}

/// What a page does with a request that it may cancel, and drops: each makes one exception.
const dropped = [_][]const u8{
    "const c = new AbortController(); c.abort()",
    "const c = new AbortController(); c.abort(); if (c.signal.reason.name !== 'AbortError') throw 0",
    "const c = new AbortController(), s = c.signal; c.abort(); if (!s.aborted) throw 0",
    "const c = new AbortController(), s = c.signal; c.abort(); if (s.reason.name !== 'AbortError') throw 0",
    "const c = new AbortController(), s = c.signal; c.abort(new DOMException('m', 'n')); if (s.reason.name !== 'n') throw 0",
};

test "node650: the reason that a dropped signal was aborted with goes in the young collection that the signal goes in" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    var failed = false;
    inline for (dropped) |each| {
        const script = "(() => { for (let i = 0; i < 1000; i++) { " ++ each ++ "; } })(); 'ok'";
        // What the realm keeps for them once is made.
        try ok(page.realm, script);
        collect(&page);
        const before = live(&page, "DOMException");
        try ok(page.realm, script);
        collectYoung(&page);
        const left = live(&page, "DOMException") -| before;
        // (The last few that a loop made may be named by a register still.)
        if (left > 16) {
            std.debug.print("{d} reasons of 1000 are left of: {s}\n", .{ left, each });
            failed = true;
        }
    }
    try testing.expect(!failed);
}

const signals =
    \\globalThis.shapes = {
    \\  'read before the abort': (...given) => { const c = new AbortController(), s = c.signal; c.abort(...given); return () => s; },
    \\  'read after the abort': (...given) => { const c = new AbortController(); c.abort(...given); const s = c.signal; return () => s; },
    \\  'read when it is asked for': (...given) => { const c = new AbortController(); c.abort(...given); return () => c.signal; },
    \\  'made aborted': (...given) => { const s = AbortSignal.abort(...given); return () => s; },
    \\  'that follows another': (...given) => { const c = new AbortController(), s = AbortSignal.any([c.signal]); c.abort(...given); return () => s; },
    \\  'that follows one nobody else has': (...given) => { const s = AbortSignal.any([AbortSignal.abort(...given)]); return () => s; },
    \\  'that somebody listens to': (...given) => { const c = new AbortController(), s = c.signal; s.onabort = () => {}; c.abort(...given); return () => s; },
    \\};
    \\globalThis.reasons = {
    \\  'an object': [(n) => ({ n }), (got, n) => got.n === n],
    \\  'a text': [(n) => 'why ' + n, (got, n) => got === 'why ' + n],
    \\  'a number': [(n) => n + 0.5, (got, n) => got === n + 0.5],
    \\  'an integer': [(n) => n, (got, n) => got === n],
    \\  'null': [() => null, (got) => got === null],
    \\  'a symbol': [(n) => Symbol('s' + n), (got, n) => got.description === 's' + n],
    \\  'a bigint': [(n) => BigInt(n) << 80n, (got, n) => got === BigInt(n) << 80n],
    \\  'an error': [(n) => new Error('e' + n), (got, n) => got instanceof Error && got.message === 'e' + n],
    \\  'none': [() => undefined, (got) => got instanceof DOMException && got.name === 'AbortError' && got.code === 20 && got.stack.includes('AbortError')],
    \\};
    \\globalThis.kept = [];
    \\globalThis.check = () => {
    \\  for (const [shape, reason, n, signal] of kept) {
    \\    const s = signal(), got = s.reason;
    \\    if (!s.aborted || !reasons[reason][1](got, n)) return `${shape}, ${reason}: ${String(got)}`;
    \\    if (s.reason !== got || signal() !== s) return `${shape}, ${reason}: not one`;
    \\    let threw; try { s.throwIfAborted(); } catch (e) { threw = [e]; }
    \\    if (threw?.[0] !== got) return `${shape}, ${reason}: threw ${threw}`;
    \\    if (AbortSignal.any([s]).reason !== got) return `${shape}, ${reason}: another has another`;
    \\  }
    \\  return 'ok';
    \\};
    \\(() => { let n = 1; for (const shape in shapes) for (const reason in reasons) { kept.push([shape, reason, n, shapes[shape](reasons[reason][0](n))]); n++; } })();
    \\check()
;

test "node650: a signal keeps its reason through collections, whatever it is and whenever the signal was read" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm, signals);
    for (0..3) |_| {
        collectYoung(&page);
        try ok(page.realm, "check()");
    }
    collect(&page);
    try ok(page.realm, "check()");
    // Some that nobody asked anything of before the collections.
    try ok(page.realm, "kept.length = 0; (() => { let n = 1; for (const shape in shapes) for (const reason in reasons) { kept.push([shape, reason, n, shapes[shape](reasons[reason][0](n))]); n++; } })(); 'ok'");
    collectYoung(&page);
    collect(&page);
    try ok(page.realm, "check()");
}

test "node650: a reason that reaches its signal keeps nothing" {
    var queue = DeferredTeardown.init(testing.allocator);
    defer queue.deinit();
    var page = try Page.makeWithQueue(.{}, &queue);
    defer page.end();
    try ok(page.realm, "new AbortController().signal.aborted ? 'aborted' : 'ok'");
    collect(&page);
    const before = live(&page, "AbortSignal");
    try ok(page.realm,
        \\(() => { for (let i = 0; i < 300; i++) {
        \\  const c = new AbortController(), reason = { c };
        \\  if (i % 3 !== 0) reason.s = c.signal;
        \\  c.abort(reason);
        \\  if (i % 3 === 1 && c.signal.reason !== reason) throw 0;
        \\  if (i % 3 === 0 && c.signal.reason.c !== c) throw 0;
        \\} })(); 'ok'
    );
    collect(&page);
    collect(&page);
    try testing.expect(live(&page, "AbortSignal") <= before + 8);
}

/// Members answered in the call itself: a Debug build counts them.
fn answeredInTheCall(page: *Page) !u64 {
    return (try page.record()).read_path_counts.direct_member_calls;
}

test "node650: a page's read of a signal's reason is answered in the call" {
    if (comptime builtin.mode != .debug) return error.SkipZigTest;
    var page = try Page.make();
    defer page.end();
    try ok(page.realm, "globalThis.reason = { n: 1 }; globalThis.of = (make) => { const s = make(); return [s, s.reason]; }; 'ok'");
    for ([_][]const u8{
        "() => { const c = new AbortController(); c.abort(reason); return c.signal; }",
        "() => { const c = new AbortController(), s = c.signal; c.abort(reason); return s; }",
        "() => { const c = new AbortController(), s = c.signal; c.abort('why'); return s; }",
        "() => { const c = new AbortController(), s = c.signal; c.abort(7); return s; }",
        "() => { const c = new AbortController(), s = c.signal; c.abort(); return s; }",
        "() => AbortSignal.abort(reason)",
        "() => new AbortController().signal",
    }) |make| {
        var source: [512]u8 = undefined;
        try ok(page.realm, try std.fmt.bufPrint(&source, "globalThis.pair = of({s}); 'ok'", .{make}));
        const before = try answeredInTheCall(&page);
        try ok(page.realm, "(() => { const [s, want] = pair; for (let i = 0; i < 100; i++) if (s.reason !== want) return 'another'; return 'ok'; })()");
        errdefer std.debug.print("of {s}\n", .{make});
        try testing.expect(try answeredInTheCall(&page) - before >= 100);
    }
}

test "node650: a page's read of a controller's signal is answered in the call, from the controller's wrapper, with the one signal" {
    // In a Browser that has had an isolated world the one edge is a property of the wrapper's, and the field may have the reason of an
    // abort() that came before the signal.
    for ([_]bool{ false, true }) |world_first| {
        errdefer std.debug.print("a world first: {}\n", .{world_first});
        var page = try Page.make();
        defer page.end();
        const made_first = if (world_first) try page.world(9) else null;
        // Each way that a signal comes to its controller: read first, aborted first, asked for by native code first, an heir's own.
        try ok(page.realm,
            \\globalThis.make = { read: () => new AbortController(), aborted: () => { const c = new AbortController(); c.abort('a'); return c; }, native: () => new AbortController(), heir: () => new TaskController() };
            \\globalThis.all = {}; for (const how in make) all[how] = make[how]();
            \\globalThis.native = all.native; globalThis.read = all.read;
            \\'ok'
        );
        _ = try interfaces.AbortController.get_signal(try page_mod.platformObject(page.realm, "native"));
        try ok(page.realm, "globalThis.first = {}; for (const how in all) { first[how] = all[how].signal; first[how].mine = how; } 'ok'");
        const check = "(() => { for (let i = 0; i < 100; i++) for (const how in all) { const s = all[how].signal; if (s !== first[how] || s.mine !== how || !(s instanceof AbortSignal)) return how; } return 'ok'; })()";
        const before = if (comptime builtin.mode == .debug) try answeredInTheCall(&page) else 0;
        try ok(page.realm, check);
        if (comptime builtin.mode == .debug) if (!world_first) try testing.expect(try answeredInTheCall(&page) - before >= 400);
        collectYoung(&page);
        try ok(page.realm, check);
        collect(&page);
        try ok(page.realm, check);
        try ok(page.realm, "for (const how in all) all[how].abort('b'); all.aborted.signal.reason === 'a' && all.read.signal.reason === 'b' && all.heir.signal.reason === 'b' ? 'ok' : 'another reason'");
        try ok(page.realm, check);
        // Another world's wrapper of the controller has nothing in its field.
        const world = made_first orelse try page.world(9);
        const global: engine.Owned = .{ .value = .fromHandle(@ptrCast(try page_mod.global(world, "globalThis"))) };
        defer global.release();
        try engine.setProperty(world, global.value, "given", .{ .instance = try page_mod.platformObject(page.realm, "read") });
        try page_mod.expect(world, "String(given.signal === given.signal) + given.signal.aborted + given.signal.mine", "truetrueundefined");
        try ok(page.realm, check);
    }
}

test "node650: native code and an isolated world read the reason that the page's signal has" {
    var page = try Page.make();
    defer page.end();
    try ok(page.realm,
        \\globalThis.controller = new AbortController(); globalThis.before = controller.signal; controller.abort('page');
        \\globalThis.unread = new AbortController(); unread.abort('unread');
        \\'ok'
    );
    collect(&page);
    const signal = try page_mod.platformObject(page.realm, "before");
    // Of a controller whose signal nobody has read: native code asks first.
    const unread = try interfaces.AbortController.get_signal(try page_mod.platformObject(page.realm, "unread"));
    const world = try page.world(7);
    for ([_]struct { *runtime.Instance, []const u8 }{ .{ signal, "page" }, .{ unread, "unread" } }) |case| {
        const reason: engine.Owned = .{ .value = try interfaces.AbortSignal.get_reason(case[0]) };
        defer reason.release();
        const text = try engine.convertToDOMString(page.realm, reason.value, testing.allocator);
        defer testing.allocator.free(text);
        try testing.expectEqualStrings(case[1], text);
        // The world's script reads it by a wrapper of its own.
        const global: engine.Owned = .{ .value = .fromHandle(@ptrCast(try page_mod.global(world, "globalThis"))) };
        defer global.release();
        try engine.setProperty(world, global.value, "given", .{ .instance = case[0] });
        try page_mod.expect(world, "String(given.aborted) + given.reason", if (case[0] == signal) "truepage" else "trueunread");
    }
    collect(&page);
    try ok(page.realm, "before.reason === 'page' && controller.signal === before && unread.signal.reason === 'unread' ? 'ok' : 'lost'");
    try page_mod.expect(world, "String(given.aborted) + given.reason", "trueunread");
}
