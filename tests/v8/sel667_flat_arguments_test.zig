//! A String argument's characters read where V8 keeps them (src/runtime/engines/v8/v8_layout_reads.zig
//! `oneByteArgument`, string_caches.zig; lane sel667 round 7, GitHub #595, #668).
//!
//! `document.getElementById('row-' + i)` passes a String no member saw before. Reading it through the C++ API took about
//! 500 instructions: a view that flattens, a copy, a test for ASCII. A flat String of one-byte characters - every name, id
//! and selector a page makes - is a length and the characters behind it, so it is read in place; every other kind of
//! String, and one with a character past U+007F, is the API's to read. The first test counts the API's reads; the others
//! pass each kind of String V8 has and compare what the member was given.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const engine = @import("engine");
const page_mod = @import("evt657_page.zig");
const Page = page_mod.Page;
const v8 = @import("v8");
const ffi = v8.ffi;

/// The adapter's read counters count in Debug alone.
const counts = builtin.mode == .debug;

fn collectYoung(info: *const ffi.FunctionCallbackInfo) callconv(.c) void {
    ffi.v8_test_Isolate_MinorGC(info.getIsolate(), 1);
}

const Install = struct {
    failed: ?anyerror = null,

    fn run(data: ?*anyopaque) void {
        const self: *Install = @ptrCast(@alignCast(data.?));
        install("collectYoung", collectYoung) catch |err| {
            self.failed = err;
        };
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

fn apiReads(page: *Page) !i64 {
    const Read = struct {
        value: i64 = -1,
        fn steps(data: ?*anyopaque) void {
            const read: *@This() = @ptrCast(@alignCast(data.?));
            const counters = engine.diagnosticCounters(testing.allocator) catch return;
            defer testing.allocator.free(counters);
            for (counters) |c| if (std.mem.eql(u8, c.name, "argument_api_reads")) {
                read.value = c.value;
            };
        }
    };
    var read: Read = .{};
    try engine.runInRealm(page.realm, Read.steps, &read);
    if (read.value < 0) return error.NoSuchCounter;
    return read.value;
}

/// `source` answers "ok", and its member calls asked the C++ API for `expected` arguments.
fn expectApiReads(page: *Page, expected: i64, source: []const u8) !void {
    const before = try apiReads(page);
    try page_mod.ok(page.realm, source);
    const got = try apiReads(page) - before;
    testing.expectEqual(expected, got) catch |err| {
        std.debug.print("script: {s}\n", .{source});
        return err;
    };
}

test "a flat String of ASCII is read with no call of the engine's API, however new it is" {
    if (!counts) return error.SkipZigTest;
    var page = try open();
    defer page.end();
    // Twelve characters or fewer are one flat String as soon as they are added; a longer sum is a pair of its halves.
    try page_mod.ok(page.realm, "globalThis.flat = (s) => String.fromCharCode(...Array.from(s, (c) => c.charCodeAt(0))); 'ok'");
    // A member with an algorithm: the generic callback's read.
    try expectApiReads(&page, 0, "for (let i = 0; i < 300; i++) el.setAttribute('n' + i, 'v' + i); el.getAttribute('n299') === 'v299' ? 'ok' : 'no'");
    // Members answered from the node alone.
    try expectApiReads(&page, 0, "{ let k = 0; for (let i = 0; i < 300; i++) k += el.hasAttribute('n' + i); k === 300 ? 'ok' : 'k ' + k }");
    try expectApiReads(&page, 0, "{ let k = 0; for (let i = 0; i < 300; i++) k += el.matches('[n' + i + ']'); k === 300 ? 'ok' : 'k ' + k }");
    // Longer than a short text's slot, up to what the generic callback has room for, and up to what a direct member keeps.
    try expectApiReads(&page, 0,
        \\{ const bad = [];
        \\  for (const n of [13, 16, 17, 31, 32, 33, 47, 48, 49, 64, 100, 127, 128]) {
        \\    const s = flat('x'.repeat(n - 1) + 'y');
        \\    el.setAttribute('v', s);
        \\    if (el.getAttribute('v') !== s) bad.push(n);
        \\  }
        \\  bad.length ? bad.join() : 'ok' }
    );
    try expectApiReads(&page, 0,
        \\{ const bad = [];
        \\  for (const n of [13, 31, 32, 33, 47, 48, 49, 64, 100, 127, 128, 129, 200, 255, 256]) {
        \\    if (!el.matches(flat(':not(.' + 'x'.repeat(n - 7) + ')'))) bad.push(n);
        \\  }
        \\  bad.length ? bad.join() : 'ok' }
    );
    // The empty string.
    try expectApiReads(&page, 0, "el.setAttribute('v', ''); el.getAttribute('v') === '' ? 'ok' : 'no'");
}

test "a String that is not flat, not one byte a character or not ASCII is read by the API" {
    if (!counts) return error.SkipZigTest;
    var page = try open();
    defer page.end();
    try page_mod.ok(page.realm, "globalThis.half = 'abcdefghijklmnop'; el.setAttribute('v', ''); 'ok'");
    // A concatenation of thirteen characters or more: read once by the API, which flattens it into another String.
    try expectApiReads(&page, 1, "el.title = half + half.slice(1, 15); 'ok'");
    // Latin-1 past ASCII: two bytes of UTF-8 a character.
    try expectApiReads(&page, 1, "el.title = 'caf\\u00e9'; el.title === 'caf\\u00e9' ? 'ok' : 'no'");
    try expectApiReads(&page, 1, "el.title = 'the last one is not ASCII \\u00ff'; el.title.length === 27 ? 'ok' : 'no'");
    try expectApiReads(&page, 1, "el.title = '\\u0080 the first one is not ASCII'; el.title.charCodeAt(0) === 128 ? 'ok' : 'no'");
    try expectApiReads(&page, 1, "el.title = 'in the middle of it: \\u00e9, not ASCII'; el.title.charCodeAt(21) === 233 ? 'ok' : 'no'");
    // Two bytes a character.
    try expectApiReads(&page, 1, "el.title = 'snow \\u2603'; el.title === 'snow \\u2603' ? 'ok' : 'no'");
}

test "every kind of String V8 keeps is the text the member is given" {
    var page = try open();
    defer page.end();
    try page_mod.ok(page.realm,
        \\const bad = [];
        \\// A String that was a property's key: V8 leaves a link to the one it keeps of that text.
        \\const keyed = (s) => { ({})[s]; return s; };
        \\const long = 'abcdefghijklmnopqrstuvwxyz0123456789'.repeat(4);
        \\const kinds = {
        \\  literal: 'a literal, which V8 internalized',
        \\  character: 'x',
        \\  made: String.fromCharCode(...Array.from({ length: 40 }, (_, i) => 65 + i)),
        \\  concatenated: long.slice(0, 20) + long.slice(5, 30),
        \\  'concatenated and a key': keyed(long.slice(0, 21) + long.slice(5, 31)),
        \\  sliced: long.slice(3, 60),
        \\  'sliced and a key': keyed(long.slice(3, 61)),
        \\  joined: ['a', 'b', 'c'.repeat(30)].join('-'),
        \\  number: String(12345.5),
        \\  json: JSON.parse('"' + 'text of JSON, twenty and more' + '"'),
        \\  latin1: 'caf\u00e9',
        \\  'two bytes': 'snow \u2603 and more',
        \\  'two bytes, all ASCII': ('\u2603' + long).slice(1, 40),
        \\  'a lone surrogate': 'a\ud800b',
        \\  nul: 'a\0b',
        \\};
        \\for (const n of Array.from({ length: 140 }, (_, i) => i)) kinds['length ' + n] = String.fromCharCode(...Array.from({ length: n }, (_, i) => 33 + (i * 7 + n) % 90));
        \\// One character past ASCII at each place of a text of each length: seen wherever it is.
        \\for (const n of [1, 2, 3, 4, 5, 7, 8, 9, 15, 16, 17, 31, 32, 33, 48, 63]) for (let at = 0; at < n; at++) {
        \\  kinds['past ASCII at ' + at + ' of ' + n] = String.fromCharCode(...Array.from({ length: n }, (_, i) => i === at ? 0xe9 : 97 + i % 26));
        \\}
        \\for (let round = 0; round < 3; round++) {
        \\  for (const k in kinds) {
        \\    const s = kinds[k];
        \\    el.setAttribute('v', s);
        \\    if (el.getAttribute('v') !== s) bad.push('round ' + round + ', ' + k + ': ' + JSON.stringify(el.getAttribute('v')));
        \\    el.id = s;
        \\    if (el.id !== s) bad.push('id, round ' + round + ', ' + k);
        \\    // A member answered from the node alone: a name no attribute has, but for the one it was given.
        \\    if (el.hasAttribute(s + '!')) bad.push('has, round ' + round + ', ' + k);
        \\  }
        \\  collectYoung();
        \\}
        \\bad.length ? bad.slice(0, 5).join('; ') : 'ok'
    );
}

test "a value that is no String is converted as before" {
    var page = try open();
    defer page.end();
    try page_mod.ok(page.realm,
        \\const bad = [];
        \\const values = [[1, '1'], [1.5, '1.5'], [-0, '0'], [null, 'null'], [undefined, 'undefined'], [true, 'true'], [10n, '10'], [{ toString: () => 'an object' }, 'an object'],
        \\  [[1, 2], '1,2'], [new String('wrapped'), 'wrapped'], [new Date(NaN), 'Invalid Date'], [new Proxy({}, { get: (t, k) => k === 'toString' ? () => 'proxied' : undefined }), 'proxied']];
        \\for (const [value, text] of values) {
        \\  el.setAttribute('v', value);
        \\  if (el.getAttribute('v') !== text) bad.push(text + ' was ' + el.getAttribute('v'));
        \\  el.setAttribute(text === '' ? 'v' : 'a', text);
        \\}
        \\let thrown = 0;
        \\for (const value of [Symbol('s'), { toString() { throw new Error('mine'); } }]) try { el.setAttribute('v', value); } catch (e) { thrown++; }
        \\if (thrown !== 2) bad.push('thrown ' + thrown);
        \\bad.length ? bad.slice(0, 5).join('; ') : 'ok'
    );
}
