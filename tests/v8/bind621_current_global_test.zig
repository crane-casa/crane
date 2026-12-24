//! A Window member called on the current realm's own global finds its realm without asking V8 again (lane bind621, GitHub
//! #621; context_manager.currentGlobal).
//!
//! `clearTimeout(id)`, `window.innerWidth`: the receiver is the WindowProxy of the realm the function runs in, nearly always
//! the same as in the call before. The adapter remembers the two addresses - the receiver's and the context's - and the
//! realm they gave. Addresses name something else after a collection, a young one too, and a WindowProxy belongs to another
//! realm after a navigation; each is a time the pair must be asked for again, and what a missed one would do is act on
//! another Window. So every pair of three realms' functions and receivers is called, in every order, across all of them.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const engine = @import("engine");
const page_mod = @import("evt657_page.zig");
const Page = page_mod.Page;
const ffi = @import("v8").ffi;

/// The adapter's counters count in Debug alone.
const counts = builtin.mode == .debug;

fn collect(page: *Page, young: bool) void {
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(page.agent));
    if (young) ffi.v8_test_Isolate_MinorGC(isolate, 1) else ffi.v8_Isolate_RequestGarbageCollectionOwing(isolate);
}

fn reads(page: *Page) !u64 {
    return @field((try page.record()).read_path_counts, "current_global_api_reads");
}

/// Window members a bare realm has: a getter, called with the global and with no receiver, and an operation with no steps.
const loop = "(() => { const c = innerWidth; for (let i = 0; i < 50; i++) { captureEvents(); if (innerWidth !== c || window.innerWidth !== c) return 'wrong'; } return 'ok'; })()";

test "the current realm's own global is asked of V8 once between two collections, young or full" {
    if (!counts) return error.SkipZigTest;
    var page = try Page.make();
    defer page.end();
    try page_mod.ok(page.realm, loop);
    for ([_]bool{ true, false, true, false }) |young| {
        errdefer std.debug.print("after a {s} collection\n", .{if (young) "young" else "full"});
        collect(&page, young);
        const before = try reads(&page);
        try page_mod.ok(page.realm, loop);
        try testing.expectEqual(before + 1, try reads(&page));
        try page_mod.ok(page.realm, loop);
        try testing.expectEqual(before + 1, try reads(&page));
    }
}

/// `w0`, `w1` and `w2` of each realm: the three realms' WindowProxies; `own<k>` of the k-th: its own `navigator` getter, whose answer
/// is another object for each Window, one with no document too.
fn introduce(realms: []const @import("runtime").Context) !void {
    for (realms, 0..) |realm, i| {
        for (realms, 0..) |other, j| {
            const proxy = try page_mod.global(other, "globalThis");
            defer ffi.v8_Global_Dispose(proxy);
            var name: [8]u8 = undefined;
            try page_mod.setGlobal(realm, try std.fmt.bufPrint(&name, "w{d}", .{j}), proxy);
        }
        var source: [160]u8 = undefined;
        try page_mod.ok(realm, try std.fmt.bufPrint(&source, "globalThis.own{d} = Object.getOwnPropertyDescriptor(window, 'navigator').get; globalThis.tag = {d}; 'ok'", .{ i, i }));
    }
}

test "each realm's function acts on the Window it is called on, in every order and across collections" {
    var page = try Page.make();
    defer page.end();
    const frame = try page.frameRealm();
    const other = try page.childRealm();
    try introduce(&.{ page.realm, frame, other });
    const script =
        \\(() => {
        \\  const all = [w0, w1, w2], getters = [w0.own0, w1.own1, w2.own2];
        \\  const wanted = all.map((w) => w.navigator);
        \\  if (new Set(wanted).size !== 3) return 'the windows are told apart by nothing';
        \\  let seed = SEED;
        \\  const random = (n) => (seed = (seed * 1103515245 + 12345) & 0x7fffffff) % n;
        \\  for (let i = 0; i < 400; i++) {
        \\    const at = random(3), by = random(3);
        \\    if (getters[by].call(all[at]) !== wanted[at]) return 'getter ' + by + ' of window ' + at;
        \\    if (random(3) === 0 && all[at].tag !== at) return 'window ' + at;
        \\    if (random(4) === 0) all[by].captureEvents.call(all[at]);
        \\    if (random(5) === 0 && getters[by].call(undefined) !== wanted[by]) return 'getter ' + by + ' of nothing';
        \\  }
        \\  return 'ok';
        \\})()
    ;
    for (0..12) |round| {
        var source: [script.len + 8]u8 = undefined;
        var seed: [4]u8 = undefined;
        _ = try std.fmt.bufPrint(&seed, "{d:0>4}", .{round * 7 + 1});
        const size = std.mem.replacementSize(u8, script, "SEED", &seed);
        _ = std.mem.replace(u8, script, "SEED", &seed, &source);
        try page_mod.ok(if (round % 2 == 0) page.realm else frame, source[0..size]);
        if (round % 3 != 2) collect(&page, round % 2 == 1);
    }
}

test "a WindowProxy that a navigation gave to the next realm is that realm's from its first call" {
    var page = try Page.make();
    defer page.end();
    try page_mod.ok(page.realm, loop);
    try page_mod.ok(page.realm, "globalThis.before = 'the first page'; globalThis.oldGlobal = () => this; 'ok'");
    const old = try page_mod.global(page.realm, "captureEvents");
    defer ffi.v8_Global_Dispose(old);
    const next = try page.replace();
    try page_mod.expect(next, "String(globalThis.before)", "undefined");
    try page_mod.ok(next, loop);
    // The first page's function, called on the proxy that is the next page's now.
    try page_mod.setGlobal(next, "oldCapture", old);
    try page_mod.ok(next, "for (let i = 0; i < 20; i++) { oldCapture.call(window); captureEvents(); } innerWidth === window.innerWidth ? 'ok' : 'wrong'");
    collect(&page, true);
    try page_mod.ok(next, "oldCapture.call(window); captureEvents(); 'ok'");
}
