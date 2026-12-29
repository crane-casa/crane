//! The strings a page passes to DOM members and is given back, kept for the next call
//! (src/runtime/engines/v8/string_caches.zig; lane bind621, GitHub #621).
//!
//! Two tables an agent: a String argument's text by the String's ADDRESS, a result's String by its text. The first is
//! right only while no collection has begun, so it is emptied as each begins, a young one too ([ruling bind621-2] c):
//! "an address that names another String" makes young collections between calls and shows that the addresses did come
//! back. The rest pin what is kept, what is not, and that a page cannot tell.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const engine = @import("engine");
const runtime = @import("runtime");
const page_mod = @import("evt657_page.zig");
const Page = page_mod.Page;
const v8 = @import("v8");
const ffi = v8.ffi;

/// The adapter's hit counters count in Debug alone.
const counts = builtin.mode == .debug;

/// Natives of the test: a young collection, a full one, and an argument's address.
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
    try page_mod.ok(page.realm, "globalThis.el = document.createElement('div'); 'ok'");
    return page;
}

/// The adapter's diagnostics counter `name`.
fn counter(page: *Page, comptime name: []const u8) !i64 {
    const Read = struct {
        value: i64 = -1,
        fn steps(data: ?*anyopaque) void {
            const read: *@This() = @ptrCast(@alignCast(data.?));
            const counters = engine.diagnosticCounters(testing.allocator) catch return;
            defer testing.allocator.free(counters);
            for (counters) |c| if (std.mem.eql(u8, c.name, name)) {
                read.value = c.value;
            };
        }
    };
    var read: Read = .{};
    try engine.runInRealm(page.realm, Read.steps, &read);
    if (read.value < 0) return error.NoSuchCounter;
    return read.value;
}

fn expectHits(page: *Page, arguments: i64, results: i64, source: []const u8) !void {
    const a = try counter(page, "argument_string_hits");
    const r = try counter(page, "result_string_hits");
    try page_mod.ok(page.realm, source);
    const got = .{ try counter(page, "argument_string_hits") - a, try counter(page, "result_string_hits") - r };
    testing.expectEqual(.{ arguments, results }, got) catch |err| {
        std.debug.print("script: {s}\n", .{source});
        return err;
    };
}

test "the collector's side of the table is the Zig side's" {
    try testing.expectEqual(ffi.v8_ArgumentKeys_Size(), @sizeOf(ffi.ArgumentKeys));
}

test "a String passed twice is not read a third time, and a text answered twice has a String of its own" {
    if (!counts) return error.SkipZigTest;
    var page = try open();
    defer page.end();
    try page_mod.ok(page.realm, "el.setAttribute('data-one', 'the value'); 'ok'");
    // One name, a String of its own, passed a hundred times: read from V8 twice, since a String made for one call is never
    // passed again and gets its place in the table the second time (string_caches.zig `Arguments.once`), and 98 times from
    // there. Its value: made twice, kept the second time.
    try expectHits(&page, 98, 98, "{ const part = 'one', name = 'data-' + part; let k = 0; for (let i = 0; i < 100; i++) k += el.getAttribute(name).length; k === 900 ? 'ok' : 'k ' + k }");
    // A setter's value, the same String each time: a direct member's too, and kept the second. One of the generic callback's,
    // which a nonce is, is kept the first.
    try expectHits(&page, 98, 0, "{ const id = 'the-id'; for (let i = 0; i < 100; i++) el.id = id; 'ok' }");
    try expectHits(&page, 99, 0, "{ const nonce = 'abc-1'; for (let i = 0; i < 100; i++) el.nonce = nonce; 'ok' }");
    // A text of its own each time is never kept: nothing to hit, and nothing held.
    try expectHits(&page, 0, 0, "for (let i = 0; i < 50; i++) { el.className = 'only-once-' + i; el.className; } 'ok'");
}

/// Strings that the heap has put where they have one slot of the table (string_caches.zig `Arguments.slotOf`), of names that V8 keeps: they stay where
/// they are.
const sharing =
    \\globalThis.slotOf = (s) => { const a = addressOf(s); return ((a >>> 2) ^ (a >>> 10)) & 255; };
    \\// `many` of `make`'s with one slot, or with one pair of slots where `shift` is 1.
    \\globalThis.sharing = (make, many, shift = 0) => {
    \\  const all = {}, by = new Map(); for (let i = 0; i < 6000; i++) all[make(i)] = i;
    \\  for (const s of Object.keys(all)) { const slot = slotOf(s) >> shift; if (!by.has(slot)) by.set(slot, []); if (by.get(slot).push(s) === many) return by.get(slot); }
    \\  throw new Error('no ' + many + ' share a slot');
    \\};
    \\'ok'
;

test "two Strings that share a slot are read no oftener than two that do not" {
    if (!counts) return error.SkipZigTest;
    var page = try open();
    defer page.end();
    try page_mod.ok(page.realm, sharing);
    // (An element with no attribute is asked for none by its name.)
    try page_mod.ok(page.realm, "el.setAttribute('data-other', ''); 'ok'");
    // Passed in turn, a hundred times each: read twice, as any (the test above), and found every other time.
    try page_mod.ok(page.realm, "globalThis.two = sharing((i) => 'data-name-' + i, 2); slotOf(two[0]) === slotOf(two[1]) && two[0] !== two[1] ? 'ok' : 'no two'");
    try expectHits(&page, 196, 0, "for (let i = 0; i < 100; i++) { el.hasAttribute(two[0]); el.hasAttribute(two[1]); } 'ok'");
    // Selectors, longer than the table's own places have room for: read once.
    try page_mod.ok(page.realm, "globalThis.two = sharing((i) => '.item-of-a-list > .label-' + i + ':not(.done)', 2); two[0].length > 32 ? 'ok' : 'short'");
    try expectHits(&page, 198, 0, "for (let i = 0; i < 100; i++) { el.matches(two[0]); el.matches(two[1]); } 'ok'");
    // A generic callback's.
    try page_mod.ok(page.realm, "globalThis.two = sharing((i) => 'nonce-' + i, 2); 'ok'");
    try expectHits(&page, 198, 0, "for (let i = 0; i < 100; i++) { el.nonce = two[0]; el.nonce = two[1]; } 'ok'");
    // Names that a named interceptor is asked for, which V8 keeps.
    try page_mod.ok(page.realm, "globalThis.two = sharing((i) => 'key' + i, 2); globalThis.data = el.dataset; for (const name of two) data[name] = 'of ' + name; 'ok'");
    const read = try counter(&page, "property_name_reads");
    try page_mod.ok(page.realm, "for (let i = 0; i < 100; i++) if (data[two[0]] !== 'of ' + two[0] || data[two[1]] !== 'of ' + two[1]) throw new Error('the value of another'); 'ok'");
    try testing.expect(try counter(&page, "property_name_reads") - read <= 4);
    // One made for each call takes neither's place, whichever slots it has: two of 600 fall into the two's own pair, or more.
    try page_mod.ok(page.realm, "globalThis.two = sharing((i) => 'data-kept-' + i, 2); 'ok'");
    const hits = try counter(&page, "argument_string_hits");
    try page_mod.ok(page.realm, "for (let i = 0; i < 600; i++) { el.hasAttribute(two[0]); el.hasAttribute(two[1]); el.hasAttribute('data-made-' + i); } 'ok'");
    const found = try counter(&page, "argument_string_hits") - hits;
    errdefer std.debug.print("{d} of 1200 found\n", .{found});
    try testing.expect(found >= 1150);
}

test "a String that is found in its second place again and again gets the first (GitHub #2221)" {
    if (!counts) return error.SkipZigTest;
    var page = try open();
    defer page.end();
    try page_mod.ok(page.realm, sharing);
    try page_mod.ok(page.realm, "el.setAttribute('data-other', ''); globalThis.three = sharing((i) => 'data-turned-' + i, 3); globalThis.two = three.slice(0, 2); 'ok'");
    // Behind a collection, so no text of before has a place. The one gets the first of the two, and nobody passes it any more. The other gets the second.
    try page_mod.ok(page.realm, "collectYoung(); for (const s of two) { el.hasAttribute(s); el.hasAttribute(s); } 'ok'");
    const before = try counter(&page, "argument_strings_beside");
    try expectHits(&page, 1000, 0, "for (let i = 0; i < 1000; i++) el.hasAttribute(two[1]); 'ok'");
    const beside = try counter(&page, "argument_strings_beside") - before;
    errdefer std.debug.print("{d} of 1000 were found in the second place\n", .{beside});
    try testing.expect(beside > 0 and beside <= 32);
    // A third one takes the place of the one that came first, wherever that is by now.
    try page_mod.ok(page.realm, "el.hasAttribute(three[2]); el.hasAttribute(three[2]); 'ok'");
    try expectHits(&page, 2, 0, "el.hasAttribute(two[1]); el.hasAttribute(three[2]); 'ok'");
    // Two in turn: each is found, and one of the two in the second place, as before.
    const until = try counter(&page, "argument_strings_beside");
    try expectHits(&page, 2000, 0, "for (let i = 0; i < 1000; i++) { el.hasAttribute(two[1]); el.hasAttribute(three[2]); } 'ok'");
    const in_turn = try counter(&page, "argument_strings_beside") - until;
    errdefer std.debug.print("{d} of 2000 in turn were\n", .{in_turn});
    try testing.expect(in_turn >= 900 and in_turn <= 1100);
}

test "texts of Strings that change places are each its own, long ones too (GitHub #2221)" {
    var page = try open();
    defer page.end();
    try page_mod.ok(page.realm, sharing);
    try page_mod.ok(page.realm,
        \\const names = [], selectors = [], bad = [];
        \\for (const s of sharing((i) => i % 2 ? '.of-many-in-one-place-of-the-table.c' + i : 'data-n' + i, 8, 1)) (s[0] === '.' ? selectors : names).push(s);
        \\// More long ones than the table of these has places, each in slots of its own.
        \\const others = Array.from({ length: 40 }, (_, i) => Object.keys({ ['.of-many-in-one-place-of-the-table.d' + i]: 1 })[0]);
        \\for (const name of names) el.setAttribute(name, 'v' + name);
        \\const some = selectors.filter((s, i) => i % 2 === 0); el.className = 'of-many-in-one-place-of-the-table ' + some.map((s) => s.slice(s.lastIndexOf('.') + 1)).join(' ');
        \\let seed = 11; const next = (n) => { seed ^= seed << 13; seed ^= seed >>> 17; seed ^= seed << 5; return (seed >>> 0) % n; };
        \\const all = [...names, ...selectors], right = (s) => s[0] === '.' ? el.matches(s) === some.includes(s) : el.getAttribute(s) === 'v' + s;
        \\for (let i = 0; i < 400 && bad.length < 4; i++) {
        \\  // Two of them in turn, for so long that they change places, or not quite.
        \\  const one = all[next(all.length)], other = all[next(all.length)], often = next(80);
        \\  for (let k = 0; k < often; k++) if (!right(one) || !right(other)) { bad.push(one + ' or ' + other + ' has the text of another'); break; }
        \\  if (next(3) === 0) for (const s of others) if (el.matches(s)) bad.push(s + ' matches');
        \\  if (next(40) === 0) collectYoung();
        \\}
        \\names.length === 0 || selectors.length === 0 ? 'one kind alone' : bad.length === 0 ? 'ok' : bad.join('; ')
    );
}

test "Strings that are made for one call take no place from those that are kept" {
    if (!counts) return error.SkipZigTest;
    var page = try open();
    defer page.end();
    try page_mod.ok(page.realm, sharing);
    // 40 pairs of slots, with two Strings that a page has in each.
    try page_mod.ok(page.realm,
        \\{ const all = {}, by = new Map(); for (let i = 0; i < 6000; i++) all['data-full-' + i] = i;
        \\  for (const s of Object.keys(all)) { const pair = slotOf(s) >> 1; if (!by.has(pair)) by.set(pair, []); if (by.get(pair).length < 2) by.get(pair).push(s); }
        \\  globalThis.kept = [...by.values()].filter((two) => two.length === 2).slice(0, 40).flat(); el.setAttribute('data-other', '');
        \\  for (let round = 0; round < 2; round++) for (const s of kept) el.hasAttribute(s); }
        \\kept.length === 80 ? 'ok' : 'kept ' + kept.length
    );
    try expectHits(&page, 80, 0, "for (const s of kept) el.hasAttribute(s); 'ok'");
    // Some twenty for each pair.
    try page_mod.ok(page.realm, "for (let i = 0; i < 3000; i++) el.hasAttribute('data-made-' + i); 'ok'");
    try expectHits(&page, 80, 0, "for (const s of kept) el.hasAttribute(s); 'ok'");
}

test "whichever Strings share two slots, each is read as itself" {
    var page = try open();
    defer page.end();
    try page_mod.ok(page.realm, sharing);
    try page_mod.ok(page.realm,
        \\const names = sharing((i) => 'data-n' + i, 5, 1), selectors = sharing((i) => '.of-many-in-one-place-of-the-table.c' + i, 4, 1), bad = [];
        \\for (const name of names) el.setAttribute(name, 'v' + name);
        \\const some = selectors.filter((s, i) => i % 2 === 0); el.className = 'of-many-in-one-place-of-the-table ' + some.map((s) => s.slice(s.lastIndexOf('.') + 1)).join(' ');
        \\let seed = 7; const next = (n) => { seed ^= seed << 13; seed ^= seed >>> 17; seed ^= seed << 5; return (seed >>> 0) % n; };
        \\for (let i = 0; i < 3000 && bad.length < 4; i++) {
        \\  const name = names[next(names.length)], selector = selectors[next(selectors.length)];
        \\  if (el.getAttribute(name) !== 'v' + name) bad.push(name + ' is ' + el.getAttribute(name));
        \\  if (el.matches(selector) !== some.includes(selector)) bad.push(selector + ' has the answer of another');
        \\  if (next(5) === 0 && el.hasAttribute('data-made-' + i)) bad.push('one that is not there');
        \\  if (next(200) === 0) collectYoung();
        \\  if (next(900) === 0) collectAll();
        \\}
        \\bad.length === 0 ? 'ok' : bad.join('; ')
    );
}

test "what any member keeps is at most 32 bytes of UTF-8, and every text is itself, kept or not" {
    var page = try open();
    defer page.end();
    try page_mod.ok(page.realm,
        \\const bad = [];
        \\const texts = ['', 'a', 'ab', 'abc', 'abcd', 'abcdefg', 'abcdefgh', 'abcdefghijklmno', 'abcdefghijklmnop'];
        \\for (const n of [30, 31, 32, 33, 34, 63, 64, 65, 127, 128, 129, 300]) texts.push('x'.repeat(n), 'x'.repeat(n - 1) + 'y');
        \\// Two UTF-8 bytes a character (Latin-1), three, four, and lone surrogates, on both sides of 32 bytes.
        \\for (const c of ['\u00e9', '\u4e2d', '\u{1f600}', '\ud800', '\udc00']) for (const n of [1, 5, 8, 10, 11, 15, 16, 17, 33]) texts.push(c.repeat(n), 'a' + c.repeat(n));
        \\texts.push('nul\0in it', '\0', '\0\0');
        \\for (let round = 0; round < 4; round++) for (const text of texts) {
        \\  el.setAttribute('v', text);
        \\  if (el.getAttribute('v') !== text) bad.push('round ' + round + ', ' + text.length + ' characters: ' + JSON.stringify(text));
        \\  el.id = text;
        \\  if (el.id !== text) bad.push('id, round ' + round + ': ' + JSON.stringify(text));
        \\}
        \\bad.length ? bad.slice(0, 5).join('; ') : 'ok'
    );
    if (!counts) return;
    // 32 bytes hit; 33 do not, nor 17 characters that are 34 bytes. (A direct member, which the setter of `id` is,
    // keeps a longer one: sel667_long_arguments_test.zig.)
    try expectHits(&page, 2, 0, "{ const s = 'n'.repeat(32); el.nonce = s; el.nonce = s; el.nonce = s; 'ok' }");
    try expectHits(&page, 0, 0, "{ const s = 'n'.repeat(33); el.nonce = s; el.nonce = s; el.nonce = s; 'ok' }");
    try expectHits(&page, 0, 0, "{ const s = '\\u00e9'.repeat(17); el.nonce = s; el.nonce = s; 'ok' }");
}

test "an address that names another String after a young collection is not taken for the first" {
    var page = try open();
    defer page.end();
    // Each round makes 64 Strings, passes them and drops them, then collects the young generation: the next ones are
    // made where earlier ones were. `reused` counts the addresses that came back as another text while the table would
    // still have had the first one's, had the collection not emptied it.
    try page_mod.ok(page.realm,
        \\for (let i = 0; i < 64; i++) el.setAttribute('n' + i, 'v' + i);
        \\let wrong = 0, reused = 0;
        \\const named = new Map();
        \\for (let round = 0; round < 60; round++) {
        \\  for (let i = 0; i < 64; i++) {
        \\    const n = (i * 7 + round * 5) % 64;
        \\    const name = 'n' + n;
        \\    if (el.getAttribute(name) !== 'v' + n) wrong++;
        \\    const address = addressOf(name);
        \\    if (named.has(address) && named.get(address) !== n) reused++;
        \\    named.set(address, n);
        \\  }
        \\  collectYoung();
        \\}
        \\wrong ? wrong + ' wrong' : reused < 64 ? 'only ' + reused + ' addresses came back' : 'ok'
    );
    // And after a full collection, which moves what survives.
    try page_mod.ok(page.realm,
        \\{
        \\  const kept = []; let wrong = 0;
        \\  for (let i = 0; i < 64; i++) kept.push('n' + i);
        \\  for (let round = 0; round < 6; round++) {
        \\    for (let i = 0; i < 64; i++) if (el.getAttribute(kept[i]) !== 'v' + i) wrong++;
        \\    round % 2 ? collectAll() : collectYoung();
        \\    for (let i = 63; i >= 0; i--) if (el.getAttribute(kept[i]) !== 'v' + i) wrong++;
        \\    kept.reverse(); kept.forEach((name, i) => { if (el.getAttribute(name) !== 'v' + name.slice(1)) wrong++; }); kept.reverse();
        \\  }
        \\  wrong ? wrong + ' wrong' : 'ok'
        \\}
    );
}

test "a String made by concatenation is read once and found again, wherever the collector puts it" {
    var page = try open();
    defer page.end();
    try page_mod.ok(page.realm,
        \\{
        \\  let wrong = 0;
        \\  el.setAttribute('concatenated-attribute-name', 'yes');
        \\  for (let i = 0; i < 40; i++) {
        \\    // Longer than 12 characters: a tree of its two parts until something reads it.
        \\    const name = 'concatenated-' + (i % 2 ? 'attribute' : 'ATTRIBUTE') + '-name';
        \\    for (let k = 0; k < 4; k++) if (el.getAttribute(name) !== 'yes') wrong++;
        \\    if (i % 5 === 0) collectYoung();
        \\    if (el.getAttribute(name) !== 'yes') wrong++;
        \\    // Made a property key, V8 puts an internalized String in its place.
        \\    ({})[name];
        \\    if (el.getAttribute(name) !== 'yes') wrong++;
        \\  }
        \\  wrong ? wrong + ' wrong' : 'ok'
        \\}
    );
}

test "more texts than slots: each text is its own, whichever had the slot before" {
    var page = try open();
    defer page.end();
    try page_mod.ok(page.realm,
        \\{
        \\  let wrong = 0;
        \\  const all = Array.from({ length: 1500 }, (_, i) => document.createElement('i'));
        \\  all.forEach((e, i) => { e.id = 'text-' + i * 7919; });
        \\  for (let round = 0; round < 4; round++) {
        \\    all.forEach((e, i) => { if (e.id !== 'text-' + i * 7919) wrong++; });
        \\    if (round === 1) collectYoung();
        \\    if (round === 2) collectAll();
        \\  }
        \\  wrong ? wrong + ' wrong' : 'ok'
        \\}
    );
}

test "memory pressure lets the kept results go, and they are kept again" {
    if (!counts) return error.SkipZigTest;
    var page = try open();
    defer page.end();
    try page_mod.ok(page.realm, "el.id = 'kept-id'; el.id; el.id; 'ok'");
    try expectHits(&page, 0, 1, "el.id === 'kept-id' ? 'ok' : 'no'");
    engine.notifyMemoryPressure(page.agent, .critical);
    try expectHits(&page, 0, 0, "el.id === 'kept-id' ? 'ok' : 'no'");
    try expectHits(&page, 0, 1, "el.id; el.id === 'kept-id' ? 'ok' : 'no'");
}

test "a longer text that is asked for twice has a String of its own too, up to 256 bytes" {
    if (!counts) return error.SkipZigTest;
    var page = try open();
    defer page.end();
    // Made twice, kept the second time, as a short one is: a list of utility classes, the shortest and the longest that is kept, one of
    // two bytes a character.
    inline for (.{ "'card card--wide '.repeat(5)", "'x'.repeat(33)", "'x'.repeat(47) + 'y'", "'y'.repeat(256)", "'\\u00e9'.repeat(128)", "'a\\ud800'.repeat(20)" }) |text| {
        try expectHits(&page, 0, 98, "{ const text = " ++ text ++ "; el.className = text; let k = 0; for (let i = 0; i < 100; i++) if (el.className === text) k++; k === 100 ? 'ok' : 'k ' + k }");
    }
    try expectHits(&page, 0, 0, "{ const text = 'z'.repeat(257); el.className = text; let k = 0; for (let i = 0; i < 100; i++) if (el.className === text) k++; k === 100 ? 'ok' : 'k ' + k }");
    // An interceptor's answer, and a page's own address.
    try expectHits(&page, 0, 98, "{ const text = 'v'.repeat(70); el.dataset.long = text; let k = 0; for (let i = 0; i < 100; i++) if (el.dataset.long === text) k++; k === 100 ? 'ok' : 'k ' + k }");
    // A text of its own each time is never kept.
    try expectHits(&page, 0, 0, "for (let i = 0; i < 50; i++) { el.className = 'only-once-' + i + '-'.repeat(40); el.className; } 'ok'");
    // Memory pressure lets them go, and they are kept again.
    try page_mod.ok(page.realm, "el.id = 'k'.repeat(50); el.id; el.id; 'ok'");
    try expectHits(&page, 0, 1, "el.id === 'k'.repeat(50) ? 'ok' : 'no'");
    engine.notifyMemoryPressure(page.agent, .critical);
    try expectHits(&page, 0, 0, "el.id === 'k'.repeat(50) ? 'ok' : 'no'");
    try expectHits(&page, 0, 1, "el.id; el.id === 'k'.repeat(50) ? 'ok' : 'no'");
}

test "longer texts that differ in one byte are each its own, wherever the byte is" {
    var page = try open();
    defer page.end();
    try page_mod.ok(page.realm,
        \\{
        \\  const bad = [], els = [];
        \\  for (const length of [33, 48, 49, 100, 255, 256]) for (let at = 0; at < length; at += length < 60 ? 1 : 7) {
        \\    const text = 'x'.repeat(at) + 'O' + 'x'.repeat(length - at - 1), e = document.createElement('i');
        \\    e.id = text; els.push([e, text]);
        \\  }
        \\  // One after the other, each three times in a row, and one after the other again: every place changes hands.
        \\  for (let round = 0; round < 3; round++) {
        \\    for (const [e, text] of els) for (let k = 0; k < 3; k++) if (e.id !== text) bad.push(round + ': ' + text.length + ' at ' + text.indexOf('O') + ', got ' + e.id);
        \\    for (const [e, text] of els) if (e.id !== text) bad.push('again ' + round + ': ' + text.length + ' at ' + text.indexOf('O'));
        \\    if (round === 0) collectYoung(); else collectAll();
        \\  }
        \\  bad.length ? bad.slice(0, 5).join('; ') : 'ok'
        \\}
    );
}
