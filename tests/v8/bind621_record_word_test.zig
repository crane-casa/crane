//! An object that is no node names its main-world wrapper itself (lane bind621, GitHub #663).
//!
//! The word before its State (runtime.Instance.engineWord) is the wrapper cache's record: one load where a table keyed
//! by the object's address was probed, 400 instructions of `controller.signal`. Every guarantee of the table holds: one
//! wrapper an object in a world, whichever realm asks; the same object after a collection when script kept it, and a new
//! one when nothing did; an isolated world's wrapper is its own and never the word's; and an object's storage never goes
//! back while its word names a record.

const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const runtime = @import("runtime");
const page_mod = @import("evt657_page.zig");
const Page = page_mod.Page;
const v8 = @import("v8");
const ffi = v8.ffi;
const WrapperCache = v8.WrapperCache;
const mainRecordOf = v8.wrapper_cache_mod.mainRecordOf;

fn cacheOf(realm: runtime.Context) !*WrapperCache {
    return @ptrCast(@alignCast(realm.getV8WrapperCacheStorage() orelse return error.NoCache));
}

fn collect(page: *Page, young: bool) void {
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(page.agent));
    if (young) ffi.v8_test_Isolate_MinorGC(isolate, 1) else {
        ffi.v8_Isolate_RequestGarbageCollectionOwing(isolate);
        ffi.v8_Isolate_RequestGarbageCollectionOwing(isolate);
    }
}

test "an object's word names its record while it has a wrapper, whichever realm asks" {
    var page = try Page.make();
    defer page.end();
    try page_mod.ok(page.realm, "globalThis.controller = new AbortController(); globalThis.signal = controller.signal; 'ok'");
    const signal = try page_mod.platformObject(page.realm, "signal");
    const cache = try cacheOf(page.realm);
    const record = mainRecordOf(signal) orelse return error.NoRecord;
    try testing.expectEqual(signal, record.instance);
    try testing.expectEqual(record.handle(), cache.get(signal).?);

    // A same-origin frame's realm: its cache answers with the same record, and no second wrapper is made.
    const frame = try page.frameRealm();
    const entries = cache.size();
    {
        const handle = try page_mod.global(page.realm, "controller");
        defer ffi.v8_Global_Dispose(handle);
        try page_mod.setGlobal(frame, "theirs", handle);
        const theirs = try page_mod.global(page.realm, "signal");
        defer ffi.v8_Global_Dispose(theirs);
        try page_mod.setGlobal(frame, "signal", theirs);
    }
    try page_mod.ok(frame, "const get = Object.getOwnPropertyDescriptor(AbortController.prototype, 'signal').get; theirs.signal === signal && get.call(theirs) === signal ? 'ok' : 'another object'");
    try testing.expectEqual(record, mainRecordOf(signal).?);
    try testing.expectEqual(entries, cache.size());
    try testing.expectEqual(record.handle(), (try cacheOf(frame)).get(signal).?);
    // Neither realm keeps a table.
    try testing.expectEqual(@as(u32, 0), cache.world_records.map.capacity());
    try testing.expectEqual(@as(u32, 0), (try cacheOf(frame)).world_records.map.capacity());
    try page_mod.ok(frame, "delete globalThis.theirs; delete globalThis.signal; 'ok'");
}

test "script's object is the same one after every collection, and its word is empty once nothing holds the wrapper" {
    var page = try Page.make();
    defer page.end();
    try page_mod.ok(page.realm, "globalThis.params = new URLSearchParams('a=1'); params.mark = 1; globalThis.url = new URL('https://a.test/?b=2'); url.searchParams.mark = 2; 'ok'");
    const params = try page_mod.platformObject(page.realm, "params");
    const url = try page_mod.platformObject(page.realm, "url");
    for (0..4) |round| {
        collect(&page, round % 2 == 0);
        try testing.expect(mainRecordOf(params) != null and mainRecordOf(url) != null);
        try page_mod.ok(page.realm, "params.mark === 1 && url.searchParams.mark === 2 && url.searchParams === url.searchParams ? 'ok' : 'another object'");
    }

    // An object a document keeps (its implementation) whose wrapper nothing holds: the wrapper goes, the object stays,
    // its word is empty, and the next read makes a wrapper the word names.
    try page_mod.ok(page.realm, "globalThis.fonts = document.implementation; 'ok'");
    const kept = try page_mod.platformObject(page.realm, "fonts");
    const generation = runtime.SlabAllocator.generationOf(kept);
    try testing.expect(mainRecordOf(kept) != null);
    try page_mod.ok(page.realm, "delete globalThis.fonts; 'ok'");
    collect(&page, false);
    if (runtime.SlabAllocator.generationOf(kept) == generation) {
        if (mainRecordOf(kept)) |record| try testing.expect(!record.bits.collected);
        try page_mod.ok(page.realm, "document.implementation === document.implementation ? 'ok' : 'two objects'");
    }
}

test "an isolated world's wrapper is in its own table, and the object's word stays the main world's" {
    var page = try Page.make();
    defer page.end();
    try page_mod.ok(page.realm, "document.implementation.mark = 'main'; globalThis.held = document.implementation; 'ok'");
    const object = try page_mod.platformObject(page.realm, "held");
    const record = mainRecordOf(object).?;
    const world = try page.world(7);
    const cache = try cacheOf(world);
    try testing.expect(cache.world);
    try page_mod.ok(world, "globalThis.held = document.implementation; held.mark === undefined && held === document.implementation ? 'ok' : 'the main world\\'s object'");
    try testing.expectEqual(record, mainRecordOf(object).?);
    const theirs = cache.get(object) orelse return error.NoWorldWrapper;
    try testing.expect(theirs != record.handle());
    try testing.expect(cache.world_records.map.count() != 0);

    // An object the world's script makes: the world's alone until the main world is given one.
    try page_mod.ok(world, "globalThis.made = new URLSearchParams('w=1'); 'ok'");
    const made = try page_mod.platformObject(world, "made");
    try testing.expectEqual(@as(?*v8.wrapper_cache_mod.Cell, null), mainRecordOf(made));
    try testing.expect(cache.get(made) != null);
    for (0..3) |round| {
        collect(&page, round == 0);
        try page_mod.ok(world, "made.get('w') === '1' && held === document.implementation ? 'ok' : 'lost'");
        try page_mod.ok(page.realm, "held.mark === 'main' ? 'ok' : 'lost'");
    }
}

test "a page that makes and drops objects of every shape gives each its storage back with an empty word" {
    // SlabAllocator.freeWithState asserts it, in every build: this is the traffic that would find a path that does not.
    var page = try Page.make();
    defer page.end();
    try page_mod.ok(page.realm,
        \\{
        \\  const shapes = [
        \\    () => new AbortController().signal, () => new Event('x'), () => new URL('https://a.test/?q=1').searchParams,
        \\    () => new Headers({ a: 'b' }), () => new Blob(['a']), () => new TextDecoder(), () => new DOMParser(),
        \\    () => new ReadableStream().getReader(), () => new MessageChannel().port1, () => document.createElement('div').classList,
        \\    () => document.createElement('div').children, () => document.createElement('div').dataset, () => document.createElement('div').style,
        \\    () => document.createElement('a').relList, () => document.createElement('div').part, () => document.createElement('div').attributes,
        \\    () => new Response('x').headers, () => document.createRange(), () => new MutationObserver(() => {}),
        \\    () => document.createTreeWalker(document), () => new FormData(),
        \\  ];
        \\  for (let round = 0; round < 40; round++) for (const make of shapes) { const o = make(); if (round % 7 === 0) o.mark = round; }
        \\  'ok'
        \\}
    );
    collect(&page, true);
    collect(&page, false);
    try page_mod.ok(page.realm, "new AbortController().signal.aborted === false ? 'ok' : 'no'");
}
