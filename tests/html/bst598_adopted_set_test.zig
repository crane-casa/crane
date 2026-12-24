//! Lane bst598 (GitHub #678): what a set of `adoptedStyleSheets` takes of the page's value, and when.
//!
//! WebIDL 4.5.10.10, the setter of an attribute of an observable array type: "Let newValues be the result of converting V to an IDL
//! value of type sequence<T>", which is done before the list is touched and converts each item before the next is asked for (3.2.21).
//! Then the list is emptied and each value set, an owner's step that throws leaving the ones before it. The setter held a handle of
//! the engine's for each sheet from the one to the other, 23,000 instructions for four sheets (Chrome 160: 3,162), and converted an
//! item to a sheet only when all had been read.

const std = @import("std");
const testing = std.testing;
const Fixture = @import("bind621_page.zig").Fixture;

/// Four sheets, one of another document, and what the list has: the numbers of its sheets.
const setup =
    \\globalThis.s = [1, 2, 3, 4].map((i) => { const x = new CSSStyleSheet(); x.replaceSync('#a { order: ' + i + ' }'); return x; });
    \\globalThis.frame = document.body.appendChild(document.createElement('iframe')).contentWindow;
    \\globalThis.foreign = new frame.CSSStyleSheet();
    \\globalThis.log = [];
    \\globalThis.names = () => { let text = ''; const a = document.adoptedStyleSheets; for (let i = 0; i < a.length; i++) text += s.indexOf(a[i]); return text; };
    \\'ok'
;

test "bst598 adopted set: the sheets of an Array go into the list with no handle made for each" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(setup);
    // The first sets make what every set uses.
    try fixture.expectOk(
        \\globalThis.many = Array.from({ length: 4000 }, (_, i) => s[i & 3]);
        \\for (let i = 0; i < 4; i++) document.adoptedStyleSheets = i & 1 ? s.slice(0, 2) : s.slice(2);
        \\getComputedStyle(el).order === '2' ? 'ok' : getComputedStyle(el).order
    );
    const before = try fixture.counter("global_handle_capacity_bytes");
    try fixture.expectOk("document.adoptedStyleSheets = many; const a = document.adoptedStyleSheets; a.length === 4000 && a[0] === s[0] && a[3999] === s[3] ? 'ok' : 'no'");
    // V8's table of handles grows by a block of 256 and never shrinks: the most there were at one moment.
    try testing.expectEqual(before, try fixture.counter("global_handle_capacity_bytes"));
    try fixture.expectOk("getComputedStyle(el).order === '4' ? 'ok' : getComputedStyle(el).order");
}

/// What is set over the sheets 0 and 1; then what was thrown, the sheets there are, and what the page saw meanwhile.
const Case = struct { []const u8, []const u8 };

const cases = [_]Case{
    // Each item is converted before the iterator is asked for the next, and the list is as it was until all are.
    .{ "({ *[Symbol.iterator]() { log.push('a'); yield s[2]; log.push('b'); yield s[3]; log.push('c'); } })", "- 23 a,b,c" },
    .{ "({ *[Symbol.iterator]() { log.push('a'); yield s[2]; log.push('b'); yield {}; log.push('c'); yield s[3]; } })", "TypeError 01 a,b" },
    .{ "({ *[Symbol.iterator]() { log.push(names()); yield s[2]; log.push(names()); yield s[3]; log.push(names()); } })", "- 23 01,01,01" },
    .{ "({ *[Symbol.iterator]() { yield s[2]; throw new RangeError(); } })", "RangeError 01 " },
    .{ "({ *[Symbol.iterator]() { document.adoptedStyleSheets = [s[3]]; log.push(names()); yield s[2]; } })", "- 2 3" },
    // An Array's items are read in their turn as well: what a page put there runs, and nothing after an item that is no sheet does.
    .{ "[s[2], s[3]]", "- 23 " },
    .{ "[]", "-  " },
    .{ "Object.freeze([s[3], s[2], s[3]])", "- 323 " },
    .{ "Array(18).fill(s[2])", "- 222222222222222222 " },
    .{ "Array.from({ length: 18 }, () => s[3])", "- 333333333333333333 " },
    .{ "Object.defineProperty([s[2], s[2]], 1, { get() { log.push(names()); return s[3]; } })", "- 23 01" },
    .{ "Object.defineProperty([s[2], {}, s[3]], 2, { get() { log.push('got'); return s[3]; } })", "TypeError 01 " },
    .{ "Object.defineProperty([s[2], s[3]], 1, { get() { throw new RangeError(); } })", "RangeError 01 " },
    .{ "[s[2], , s[3]]", "TypeError 01 " },
    .{ "(Array.prototype[1] = s[0], [s[2], , s[3]])", "- 203 " },
    .{ "[s[2], 3]", "TypeError 01 " },
    .{ "[s[2], null]", "TypeError 01 " },
    .{ "[s[2], el]", "TypeError 01 " },
    .{ "[s[2], new Proxy(s[3], {})]", "TypeError 01 " },
    // An owner's step that throws leaves the sheets before it.
    .{ "[s[2], foreign, s[3]]", "NotAllowedError 2 " },
    .{ "[foreign, s[3]]", "NotAllowedError  " },
    .{ "new Set([s[3], foreign, s[2]])", "NotAllowedError 3 " },
    // Whatever iterates: another page's Array, one of a class of the page's, the list itself.
    .{ "new Set([s[3], s[2]])", "- 32 " },
    .{ "frame.Array.of(s[3], s[2])", "- 32 " },
    .{ "(class extends Array {}).of(s[3], s[2])", "- 32 " },
    .{ "document.adoptedStyleSheets", "- 01 " },
    .{ "new Proxy([s[2]], {})", "- 2 " },
    // What does not.
    .{ "null", "TypeError 01 " },
    .{ "undefined", "TypeError 01 " },
    .{ "7", "TypeError 01 " },
    .{ "s[2]", "TypeError 01 " },
    .{ "({ length: 1, 0: s[2] })", "TypeError 01 " },
    .{ "Object.setPrototypeOf([s[2]], null)", "TypeError 01 " },
};

test "bst598 adopted set: each item is converted in its turn, and only then does the list change" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(setup);
    var failed = false;
    // The last round after some Array was given an iterator: V8 says then of none that it iterates by default.
    for ([_][]const u8{ "'ok'", "const own = [s[2]]; own[Symbol.iterator] = function* () { yield s[3]; }; document.adoptedStyleSheets = own; names() === '3' ? 'ok' : names()" }) |first| {
        try fixture.expectOk(first);
        for (cases) |case| {
            var source: [1600]u8 = undefined;
            fixture.expectOk(try std.fmt.bufPrint(&source,
                \\{{
                \\  document.adoptedStyleSheets = [s[0], s[1]]; log.length = 0; let threw = '-';
                \\  try {{ document.adoptedStyleSheets = {s}; }} catch (e) {{ threw = e.name; }}
                \\  delete Array.prototype[1];
                \\  const got = threw + ' ' + names() + ' ' + log;
                \\  got === {f} ? 'ok' : got
                \\}}
            , .{ case[0], std.json.fmt(case[1], .{}) })) catch |err| {
                std.debug.print("{s}: {t}\n", .{ case[0], err });
                failed = true;
            };
        }
    }
    try testing.expect(!failed);
}
