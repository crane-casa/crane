//! A selector longer than 32 bytes, kept for the next call as a shorter string argument is
//! (src/runtime/engines/v8/string_caches.zig, `LongTexts`; lane sel667 round 6, GitHub #689).
//!
//! `matches()` in a loop over a list's items passes one String each time. Its text is found by the String's ADDRESS, right
//! only while no collection has begun, so these tests make collections between calls and show that the addresses did come
//! back as other texts. The short texts' table has the same tests in bind621_string_caches_test.zig.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const engine = @import("engine");
const page_mod = @import("evt657_page.zig");
const Page = page_mod.Page;
const v8 = @import("v8");
const ffi = v8.ffi;

/// The adapter's hit counters count in Debug alone.
const counts = builtin.mode == .debug;

fn collectYoung(info: *const ffi.FunctionCallbackInfo) callconv(.c) void {
    ffi.v8_test_Isolate_MinorGC(info.getIsolate(), 1);
}

fn collectAll(info: *const ffi.FunctionCallbackInfo) callconv(.c) void {
    ffi.v8_Isolate_RequestGarbageCollectionOwing(info.getIsolate());
}

fn addressOf(info: *const ffi.FunctionCallbackInfo) callconv(.c) void {
    const address = v8.v8_layout.heapObjectArgument(info, 0) orelse return;
    v8.v8_layout.returnInteger(info, @as(u32, @truncate(address)));
}

const Install = struct {
    failed: ?anyerror = null,

    fn run(data: ?*anyopaque) void {
        const self: *Install = @ptrCast(@alignCast(data.?));
        inline for (.{ .{ "collectYoung", collectYoung }, .{ "collectAll", collectAll }, .{ "addressOf", addressOf } }) |native| {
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

fn open() !Page {
    var page = try Page.make();
    errdefer page.end();
    var install: Install = .{};
    try engine.runInRealm(page.realm, Install.run, &install);
    if (install.failed) |err| return err;
    // `selectorOf(n, length)`: a selector `length` characters long that matches the elements of class `n<n>` alone.
    try page_mod.ok(page.realm,
        \\globalThis.el = document.createElement('div');
        \\globalThis.selectorOf = (n, length) => { const start = '.n' + n + ':not(.', end = ')'; return start + 'x'.repeat(length - start.length - end.length) + end; };
        \\'ok'
    );
    return page;
}

fn hits(page: *Page) !i64 {
    const Read = struct {
        value: i64 = -1,
        fn steps(data: ?*anyopaque) void {
            const read: *@This() = @ptrCast(@alignCast(data.?));
            const counters = engine.diagnosticCounters(testing.allocator) catch return;
            defer testing.allocator.free(counters);
            for (counters) |c| if (std.mem.eql(u8, c.name, "argument_string_hits")) {
                read.value = c.value;
            };
        }
    };
    var read: Read = .{};
    try engine.runInRealm(page.realm, Read.steps, &read);
    if (read.value < 0) return error.NoSuchCounter;
    return read.value;
}

fn expectHits(page: *Page, expected: i64, source: []const u8) !void {
    const before = try hits(page);
    try page_mod.ok(page.realm, source);
    const got = try hits(page) - before;
    testing.expectEqual(expected, got) catch |err| {
        std.debug.print("script: {s}\n", .{source});
        return err;
    };
}

test "a long selector passed again is not read again" {
    if (!counts) return error.SkipZigTest;
    var page = try open();
    defer page.end();
    try page_mod.ok(page.realm, "el.className = 'n1'; 'ok'");
    // The selector is made before the first count: making it passes nothing to a member.
    try page_mod.ok(page.realm, "globalThis.long = selectorOf(1, 80); 'ok'");
    try expectHits(&page, 99, "{ let k = 0; for (let i = 0; i < 100; i++) k += el.matches(long); k === 100 ? 'ok' : 'k ' + k }");
    try expectHits(&page, 100, "{ let k = 0; for (let i = 0; i < 100; i++) k += el.closest(long) === el; k === 100 ? 'ok' : 'k ' + k }");
    // Several in turn, as a page's loops ask them: twenty whose addresses have a slot each (string_caches.zig `slotOf`).
    try page_mod.ok(page.realm,
        \\globalThis.all = [];
        \\{
        \\  const used = new Set();
        \\  while (all.length < 20) {
        \\    const s = selectorOf(all.length, 40 + all.length * 3), address = addressOf(s), slot = (address >>> 2 ^ address >>> 10) & 255;
        \\    if (!used.has(slot)) { used.add(slot); all.push(s); }
        \\  }
        \\}
        \\'ok'
    );
    try expectHits(&page, 9 * 20, "{ let k = 0; for (let round = 0; round < 10; round++) for (const s of all) k += el.matches(s); k === 10 ? 'ok' : 'k ' + k }");
}

test "a long text is kept to 256 bytes, and every text is itself" {
    var page = try open();
    defer page.end();
    try page_mod.ok(page.realm,
        \\const bad = [];
        \\const lengths = [31, 32, 33, 34, 63, 64, 65, 127, 128, 129, 200, 255, 256, 257, 300];
        \\for (const c of ['x', '\u00e9', '\u4e2d', '\u{1f600}']) for (const n of lengths) {
        \\  const own = 'n' + c.repeat(n), other = 'n' + c.repeat(n - 1) + 'z';
        \\  el.className = own;
        \\  for (let round = 0; round < 3; round++) {
        \\    if (!el.matches('.' + own) || el.matches('.' + other)) bad.push(n + ' of ' + c);
        \\    // The same String passed to a member that reads it in full: a text longer than a binding's buffer too.
        \\    const s = '.' + own;
        \\    if (!el.matches(s)) bad.push('kept, ' + n + ' of ' + c);
        \\    el.setAttribute('v', s);
        \\    if (el.getAttribute('v') !== s) bad.push('an attribute, ' + n + ' of ' + c);
        \\    if (el.querySelectorAll(s).length) bad.push('querySelectorAll, ' + n + ' of ' + c);
        \\  }
        \\}
        \\bad.length ? bad.slice(0, 5).join('; ') : 'ok'
    );
    if (!counts) return;
    try expectHits(&page, 2, "{ const s = selectorOf(1, 33); el.matches(s); el.matches(s); el.matches(s); 'ok' }");
    try expectHits(&page, 2, "{ const s = selectorOf(1, 256); el.matches(s); el.matches(s); el.matches(s); 'ok' }");
    try expectHits(&page, 0, "{ const s = selectorOf(1, 257); el.matches(s); el.matches(s); el.matches(s); 'ok' }");
    // 17 characters that are 34 bytes.
    try expectHits(&page, 2, "{ const s = '\\u00e9'.repeat(17); el.hasAttribute(s); el.hasAttribute(s); el.hasAttribute(s); 'ok' }");
    // 129 that are 258.
    try expectHits(&page, 0, "{ const s = '\\u00e9'.repeat(129); el.hasAttribute(s); el.hasAttribute(s); 'ok' }");
}

test "an address that names another long String after a collection is not taken for the first" {
    var page = try open();
    defer page.end();
    // Each round makes 24 selectors of one length, asks them, drops them and collects the young generation: the next ones
    // are made where earlier ones were. `reused` counts the addresses that came back as another text.
    try page_mod.ok(page.realm,
        \\const elements = Array.from({ length: 24 }, (_, i) => { const e = document.createElement('i'); e.className = 'n' + i; return e; });
        \\let wrong = 0, reused = 0;
        \\const named = new Map();
        \\for (let round = 0; round < 60; round++) {
        \\  for (let i = 0; i < 24; i++) {
        \\    const n = (i * 7 + round * 5) % 24;
        \\    const s = selectorOf(n, 64);
        \\    if (!elements[n].matches(s) || elements[(n + 1) % 24].matches(s)) wrong++;
        \\    if (elements[n].closest(s) !== elements[n]) wrong++;
        \\    const address = addressOf(s);
        \\    if (named.has(address) && named.get(address) !== n) reused++;
        \\    named.set(address, n);
        \\  }
        \\  collectYoung();
        \\}
        \\wrong ? wrong + ' wrong' : reused < 24 ? 'only ' + reused + ' addresses came back' : 'ok'
    );
    // Short and long texts in each other's places. The young generation's two halves take turns, so a round is made where
    // the round before last was: the lengths change places every second round.
    try page_mod.ok(page.realm,
        \\{
        \\  let wrong = 0, reused = 0;
        \\  const named = new Map();
        \\  for (let round = 0; round < 60; round++) {
        \\    for (let i = 0; i < 24; i++) {
        \\      const n = (i * 5 + round) % 24, long = (i + (round >> 1)) % 2;
        \\      const s = long ? selectorOf(n, 40) : selectorOf(n, 24);
        \\      if (!elements[n].matches(s) || elements[(n + 1) % 24].matches(s)) wrong++;
        \\      const address = addressOf(s);
        \\      if (named.has(address) && named.get(address) !== long) reused++;
        \\      named.set(address, long);
        \\    }
        \\    collectYoung();
        \\  }
        \\  wrong ? wrong + ' wrong' : reused < 24 ? 'only ' + reused + ' addresses came back' : 'ok'
        \\}
    );
    // After a full collection, which moves what survives.
    try page_mod.ok(page.realm,
        \\{
        \\  const kept = elements.map((_, i) => selectorOf(i, 100)); let wrong = 0;
        \\  for (let round = 0; round < 6; round++) {
        \\    elements.forEach((e, i) => { if (!e.matches(kept[i])) wrong++; });
        \\    round % 2 ? collectAll() : collectYoung();
        \\    elements.forEach((e, i) => { if (!e.matches(kept[i]) || e.matches(kept[(i + 1) % 24])) wrong++; });
        \\  }
        \\  wrong ? wrong + ' wrong' : 'ok'
        \\}
    );
}

test "more long selectors than places: each is its own, whichever had the place before" {
    var page = try open();
    defer page.end();
    try page_mod.ok(page.realm,
        \\{
        \\  let wrong = 0;
        \\  const elements = Array.from({ length: 200 }, (_, i) => { const e = document.createElement('i'); e.className = 'n' + i; return e; });
        \\  const all = elements.map((_, i) => selectorOf(i, 40 + i));
        \\  for (let round = 0; round < 5; round++) {
        \\    all.forEach((s, i) => { if (!elements[i].matches(s) || elements[(i + 1) % 200].matches(s)) wrong++; });
        \\    // The first one again after each: its place is another's by the thirty-third.
        \\    all.forEach((s, i) => { if (!elements[0].matches(all[0]) || !elements[i].matches(s)) wrong++; });
        \\    if (round === 1) collectYoung();
        \\    if (round === 2) collectAll();
        \\  }
        \\  wrong ? wrong + ' wrong' : 'ok'
        \\}
    );
}

test "the table of long texts is made by the first one a direct member is passed" {
    var page = try open();
    defer page.end();
    // A setter that is a direct member's too would be passed one: an Attr's value is not.
    try page_mod.ok(page.realm, "for (const [name, value] of [['id', 'x'.repeat(100)], ['data-n', 'y'.repeat(200)]]) { const a = document.createAttribute(name); a.value = value; el.setAttributeNode(a); } el.matches('#' + 'x'.repeat(10)); el.getAttribute('data-n').length === 200 ? 'ok' : 'no'");
    try testing.expect(!try hasLongTexts(&page));
    try page_mod.ok(page.realm, "el.matches('#' + 'x'.repeat(100)) ? 'ok' : 'no'");
    try testing.expect(try hasLongTexts(&page));
}

fn hasLongTexts(page: *Page) !bool {
    const Read = struct {
        value: ?bool = null,
        fn steps(data: ?*anyopaque) void {
            const read: *@This() = @ptrCast(@alignCast(data.?));
            const storage = v8.getTemplateStorage(ffi.v8_Isolate_GetCurrent() orelse return) orelse return;
            read.value = (storage.strings orelse return).arguments.long != null;
        }
    };
    var read: Read = .{};
    try engine.runInRealm(page.realm, Read.steps, &read);
    return read.value orelse error.NoStringCaches;
}

test "a long text that is no selector throws each time" {
    var page = try open();
    defer page.end();
    try page_mod.ok(page.realm,
        \\{
        \\  const s = '.' + 'x'.repeat(60) + '[';
        \\  let thrown = 0;
        \\  for (let i = 0; i < 5; i++) try { el.matches(s); } catch (e) { if (e instanceof DOMException && e.name === 'SyntaxError') thrown++; }
        \\  thrown === 5 ? 'ok' : 'thrown ' + thrown
        \\}
    );
}
