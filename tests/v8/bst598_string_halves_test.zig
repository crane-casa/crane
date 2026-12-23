//! A text that a script puts together of others - `'row ' + i`, `translate(${x}px, ${y}px)` -
//! is read where V8 keeps its pieces (GitHub #918; string_caches.zig `copyPieces`). V8 makes
//! a pair of every concatenation from 13 characters on, and puts it together when somebody
//! reads it flat: another String at each call.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const engine = @import("engine");
const page_mod = @import("evt657_page.zig");
const Page = page_mod.Page;

/// The adapter's counters count in Debug alone.
const counts = builtin.mode == .debug;

/// `flat` makes a String of its own characters, which no concatenation or slice is.
const prelude =
    \\globalThis.el = document.createElement('div');
    \\globalThis.flat = (text) => String.fromCharCode(...Array.from(text, (c) => c.charCodeAt(0)));
    \\globalThis.textOf = (length) => Array.from({ length }, (_, i) => 'abcdefghijklmnopqrstuvwxyz0123456789-_ '[(i * 7 + length) % 39]).join('');
    \\// Each kind of member that takes a text: a direct one, with a name before it, one that makes a node, the generic one.
    \\globalThis.takers = [(s) => { el.id = s; return el.id; }, (s) => { el.setAttribute('data-x', s); return el.getAttribute('data-x'); },
    \\  (s) => { el.className = s; return el.className; }, (s) => { el.textContent = s; return el.textContent; }, (s) => { el.nonce = s; return el.nonce; }];
    \\'ok'
;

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

test "bst598 halves: a text put together of two is the same at every place it is cut, and V8 puts none together" {
    var page = try Page.make();
    defer page.end();
    try page_mod.ok(page.realm, prelude);
    // The agent's first text makes the table.
    try page_mod.ok(page.realm, "el.id = 'first'; el.id = 'first'; 'ok'");
    const before = if (counts) try apiReads(&page) else 0;
    try page_mod.ok(page.realm,
        \\{
        \\  const wrong = [];
        \\  for (const length of [13, 15, 16, 17, 24, 31, 32, 33, 40, 100, 255, 256]) {
        \\    const text = textOf(length);
        \\    for (let cut = 1; cut < length; cut += length > 40 ? 13 : 1) for (const [i, take] of takers.entries()) {
        \\      // The generic one has room for 128 characters, however they lie: any longer text is V8's to write.
        \\      if (length > 128 && i === 4) continue;
        \\      const got = take(flat(text.slice(0, cut)) + flat(text.slice(cut)));
        \\      if (got !== text) wrong.push([length, cut, i, got]);
        \\    }
        \\  }
        \\  wrong.length === 0 ? 'ok' : JSON.stringify(wrong.slice(0, 3))
        \\}
    );
    if (counts) try testing.expectEqual(before, try apiReads(&page));
}

test "bst598 halves: a text of two to nine pieces is the same whichever end it was begun at, and one of eight from the left is put together by nobody" {
    var page = try Page.make();
    defer page.end();
    try page_mod.ok(page.realm, prelude);
    try page_mod.ok(page.realm,
        \\el.id = 'first'; el.id = 'first';
        \\// `count` places to cut `length` characters at, another set for each seed.
        \\globalThis.places = (length, count, seed) => {
        \\  const at = new Set(); let state = (seed * 48271 + length * 7 + count) % 2147483647 || 1;
        \\  while (at.size < count) { state = state * 48271 % 2147483647; at.add(1 + state % (length - 1)); }
        \\  return [...at].sort((a, b) => a - b);
        \\};
        \\globalThis.pieces = (text, count, seed) => { const at = [0, ...places(text.length, count - 1, seed), text.length]; return at.slice(1).map((end, i) => flat(text.slice(at[i], end))); };
        \\globalThis.begun = {
        \\  left: (parts) => parts.reduce((a, b) => a + b), right: (parts) => parts.reduceRight((b, a) => a + b),
        \\  middle: (parts) => { const m = parts.length >> 1; return parts.slice(0, m).reduce((a, b) => a + b, '') + parts.slice(m).reduce((a, b) => a + b); },
        \\  pairs: (parts) => { while (parts.length > 1) { const next = []; for (let i = 0; i < parts.length; i += 2) next.push(parts[i] + (parts[i + 1] ?? '')); parts = next; } return parts[0]; },
        \\};
        \\globalThis.wrongOf = (kind, counts, lengths) => {
        \\  const wrong = [];
        \\  for (const length of lengths) for (const count of counts) for (let seed = 0; seed < 3; seed++) {
        \\    const text = textOf(length);
        \\    for (const [i, take] of takers.entries()) { if (length > 128 && i === 4) continue; const got = take(begun[kind](pieces(text, count, seed))); if (got !== text) wrong.push([kind, length, count, seed, i, got]); }
        \\  }
        \\  return wrong.length === 0 ? 'ok' : JSON.stringify(wrong.slice(0, 3));
        \\};
        \\'ok'
    );
    const before = if (counts) try apiReads(&page) else 0;
    try page_mod.ok(page.realm, "wrongOf('left', [2, 3, 4, 5, 6, 7, 8], [16, 24, 31, 32, 33, 60, 128, 200, 256])");
    if (counts) try testing.expectEqual(before, try apiReads(&page));
    // A ninth piece, and a second half that is a pair, are V8's to put together.
    try page_mod.ok(page.realm, "wrongOf('left', [9], [24, 32, 60, 200])");
    for ([_][]const u8{ "right", "middle", "pairs" }) |kind| {
        var room: [80]u8 = undefined;
        try page_mod.ok(page.realm, try std.fmt.bufPrint(&room, "wrongOf('{s}', [2, 3, 4, 7, 9], [16, 32, 60, 200])", .{kind}));
    }
}

test "bst598 halves: a text of any other shape is the same text" {
    var page = try Page.make();
    defer page.end();
    try page_mod.ok(page.realm, prelude);
    try page_mod.ok(page.realm,
        \\{
        \\  const wrong = [], a = flat('the first half of '), b = flat('a text of two halves'), c = flat(' and a third one');
        \\  const accent = flat('\u00e9t\u00e9 comme hiver '), wide = flat('\u4e00\u4e8c three four five ');
        \\  const internal = a + b, names = {}; names[internal] = 1;
        \\  const long = textOf(600);
        \\  const shapes = {
        \\    'a pair of pairs': () => (a + b) + (b + c), 'a pair and a half': () => (a + b) + c, 'a half and a pair': () => c + (a + b),
        \\    'a piece of one': () => (a + b).slice(3, 30), 'two pieces': () => long.slice(1, 20) + long.slice(30, 50),
        \\    'an accent before': () => accent + b, 'an accent behind': () => b + accent, 'two bytes a character before': () => wide + b, 'and behind': () => b + wide,
        \\    'a name': () => internal, 'a name in a pair': () => internal + c, 'a long one': () => flat(long.slice(0, 200)) + flat(long.slice(200)),
        \\    'empty behind': () => a + '', 'a number behind': () => a + 12345, 'read flat before': () => { const s = a + b; s.charCodeAt(20); return s; },
        \\  };
        \\  for (const [name, make] of Object.entries(shapes)) {
        \\    const want = Array.from(make()).join('');
        \\    for (const [i, take] of takers.entries()) {
        \\      // One String for the same call twice and three times, and for two members.
        \\      const one = make();
        \\      for (const got of [take(make()), take(one), take(one), takers[(i + 1) % takers.length](one), take(one)]) if (got !== want) wrong.push([name, i, got]);
        \\    }
        \\  }
        \\  wrong.length === 0 ? 'ok' : JSON.stringify(wrong.slice(0, 3))
        \\}
    );
}

test "bst598 halves: a text of pieces is right after collections took and moved the Strings before it, and when its own pieces have grown old" {
    var page = try Page.make();
    defer page.end();
    try page_mod.ok(page.realm, prelude);
    try page_mod.ok(page.realm,
        \\{
        \\  const row = (i) => 'the row of number ' + i, moved = (i) => 'translate(' + (i % 97) + 'px, ' + (i % 7) + 'px)';
        \\  let wrong = 0, kept = [];
        \\  for (let i = 0; i < 60000; i++) {
        \\    const s = row(i), t = moved(i);
        \\    if (i % 64 === 0) kept.push([i, s, t]);
        \\    el.id = s; el.title = t;
        \\    if (el.id !== row(i) || el.title !== moved(i)) wrong++;
        \\  }
        \\  // Made long ago, and read by nobody since: each piece where the last collection put it.
        \\  for (let round = 0; round < 3; round++) {
        \\    globalThis.TestUtils?.gc();
        \\    for (const [i, s, t] of kept) { if (i % 3 === round) { el.id = t; el.title = s; if (el.id !== moved(i) || el.title !== row(i)) wrong++; } }
        \\  }
        \\  wrong === 0 ? 'ok' : String(wrong)
        \\}
    );
}
