//! Lane bind621 (GitHub #906): `decoder.decode(bytes)` of a view of UTF-8 and `encoder.encode(text)` of a short text are answered by the
//! binding from the bytes and the text themselves. Every string that crosses between a page and a WebAssembly program goes through these
//! two: 3,352 and 7,076 instructions for eleven characters, where Chrome 160 takes 1,430 and 1,643.
//!
//! - such a call is answered once, outside the DOM-algorithm bracket;
//! - each answer is the standard's, whatever the view, its buffer, the decoder's state and the text are;
//! - an array belongs to the realm of the function that made it, and to nobody else.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const objects =
    \\globalThis.encoder = new TextEncoder(); globalThis.decoder = new TextDecoder(); globalThis.memory = new WebAssembly.Memory({ initial: 1 });
    \\globalThis.heap = new Uint8Array(memory.buffer); heap.set(encoder.encode('hello world, h\u00e9llo w\u00f6rld'), 100);
    \\globalThis.small = encoder.encode('hello world'); globalThis.onHeap = new Uint8Array([104, 105]); 'ok'
;

test "decode() of a view of UTF-8 and encode() of a short text are answered once, outside the DOM-algorithm bracket" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    inline for (.{
        "if (decoder.decode(small) === 'hello world') k++;",
        "if (decoder.decode(onHeap) === 'hi') k++;",
        "if (decoder.decode(small.buffer) === 'hello world') k++;",
        "if (decoder.decode(new DataView(small.buffer, 6)) === 'world') k++;",
        "if (encoder.encode('hello world').length === 11) k++;",
        "if (encoder.encode('h\\u00e9').length === 3) k++;",
    }) |body| {
        errdefer std.debug.print("call: {s}\n", .{body});
        const direct = try fixture.counter("direct_member_calls");
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(direct + 100, try fixture.counter("direct_member_calls"));
        try testing.expectEqual(entries, try fixture.bindingEntries());
    }
    // The glue of a WebAssembly program: a slice of its memory for each string, and two calls of the binding.
    const direct = try fixture.counter("direct_member_calls");
    try fixture.expectOk(comptime loopOf("if (decoder.decode(heap.subarray(100, 111)) === 'hello world' && decoder.decode(heap.subarray(113, 126)) === 'h\\u00e9llo w\\u00f6rld') k++;"));
    try testing.expectEqual(direct + 200, try fixture.counter("direct_member_calls"));
}

test "a decoder's answer is the standard's, whatever it is given and whatever it was given before" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], is = (what, got, want) => { if (got !== want) bad.push(what + ': ' + JSON.stringify(got) + ', not ' + JSON.stringify(want)); };
        \\  const of = (...bytes) => new Uint8Array(bytes);
        \\  for (let round = 0; round < 3; round++) {
        \\    is('nothing', decoder.decode(), ''); is('undefined', decoder.decode(undefined), ''); is('empty', decoder.decode(of()), ''); is('empty buffer', decoder.decode(new ArrayBuffer(0)), '');
        \\    is('ASCII', decoder.decode(of(97, 0, 98)), 'a\0b'); is('two, three and four bytes', decoder.decode(of(0xc3, 0xa9, 0xe4, 0xb8, 0xad, 0xf0, 0x9f, 0x98, 0x80)), '\u00e9\u4e2d\u{1f600}');
        \\    // Ill-formed: a lone byte, one cut short, a surrogate, one too long.
        \\    is('lone', decoder.decode(of(97, 0xff, 98)), 'a\ufffdb'); is('cut', decoder.decode(of(0xe4, 0xb8)), '\ufffd'); is('surrogate', decoder.decode(of(0xed, 0xa0, 0x80)), '\ufffd\ufffd\ufffd'); is('overlong', decoder.decode(of(0xc0, 0x80)), '\ufffd\ufffd');
        \\    // A byte order mark: dropped once, kept by one that ignores it, and no mark anywhere else.
        \\    is('mark', decoder.decode(of(0xef, 0xbb, 0xbf, 97)), 'a'); is('two marks', decoder.decode(of(0xef, 0xbb, 0xbf, 0xef, 0xbb, 0xbf)), '\ufeff'); is('mark within', decoder.decode(of(97, 0xef, 0xbb, 0xbf)), 'a\ufeff');
        \\    is('mark kept', new TextDecoder('utf-8', { ignoreBOM: true }).decode(of(0xef, 0xbb, 0xbf, 97)), '\ufeffa');
        \\    // A stream: what is left over belongs to the next call, and the end of a stream begins the next one anew.
        \\    is('first part', decoder.decode(of(97, 0xe4, 0xb8), { stream: true }), 'a'); is('second part', decoder.decode(of(0xad, 98), { stream: true }), '\u4e2d' + 'b'); is('last part', decoder.decode(of(99)), 'c');
        \\    is('mark in two', decoder.decode(of(0xef), { stream: true }) + decoder.decode(of(0xbb, 0xbf, 97)), 'a'); is('left over', decoder.decode(of(0xe4), { stream: true }) + decoder.decode(of(97)), '\ufffda'); is('after a stream', decoder.decode(of(97)), 'a');
        \\    is('options without a stream', decoder.decode(of(97), {}), 'a'); is('options undefined', decoder.decode(of(97), undefined), 'a');
        \\  }
        \\  const fatal = new TextDecoder('utf-8', { fatal: true });
        \\  is('fatal', fatal.decode(of(0xc3, 0xa9)), '\u00e9'); is('fatal, ill-formed', throwsIn(TypeError, () => fatal.decode(of(0xff))), ''); is('fatal again', fatal.decode(of(97)), 'a');
        \\  // Another encoding has its own bytes.
        \\  is('windows-1252', new TextDecoder('windows-1252').decode(of(0xe9)), '\u00e9'); is('utf-16le', new TextDecoder('utf-16le').decode(of(97, 0)), 'a');
        \\  // Views: a part of a buffer, wider elements, a small and a large one, one over a WebAssembly memory.
        \\  const bytes = encoder.encode('0123456789'.repeat(20)), words = new Uint16Array([0x6261, 0x6463]);
        \\  for (const [from, to] of [[0, 0], [0, 1], [3, 7], [0, 63], [0, 64], [0, 65], [100, 200]]) is('part ' + from + '-' + to, decoder.decode(bytes.subarray(from, to)), '0123456789'.repeat(20).slice(from, to));
        \\  is('words', decoder.decode(words), 'abcd'); is('memory', decoder.decode(heap.subarray(113, 126)), 'h\u00e9llo w\u00f6rld');
        \\  for (const size of [1, 32, 33, 63, 64, 65, 255, 256, 257, 5000, 100000]) { const text = 'x'.repeat(size - 1) + 'y'; is(size + ' bytes', decoder.decode(new Uint8Array(size).map((_, i) => i === size - 1 ? 121 : 120)), text); is(size + ' bytes again', decoder.decode(encoder.encode(text)), text); }
        \\  // A buffer that is gone, one that script can resize, one that is shared, and what is no buffer.
        \\  const gone = of(97, 98); structuredClone(gone, { transfer: [gone.buffer] }); is('gone', decoder.decode(gone), ''); is('gone buffer', decoder.decode(gone.buffer), '');
        \\  const same = (what, f) => { let got; try { got = f(); } catch (e) { got = e.name; } return got; };
        \\  const resizable = new ArrayBuffer(2, { maxByteLength: 8 }); new Uint8Array(resizable).fill(97); const over = new Uint8Array(resizable);
        \\  is('resizable, two ways', same('direct', () => decoder.decode(over)), same('generic', () => decoder.decode(over, {})));
        \\  if (globalThis.SharedArrayBuffer) { const shared = new Uint8Array(new SharedArrayBuffer(2)).fill(98); is('shared', decoder.decode(shared), 'bb'); is('shared buffer', decoder.decode(shared.buffer), 'bb'); }
        \\  for (const wrong of [1, 'text', {}, [97], Symbol.iterator]) is('no buffer', throwsIn(TypeError, () => decoder.decode(wrong)), '');
        \\  is('no decoder', throwsIn(TypeError, () => TextDecoder.prototype.decode.call({}, of(97))), '');
        \\  return bad.length ? bad.slice(0, 8).join('\n') : 'ok';
        \\})()
    );
}

test "an encoder's answer is the text's UTF-8 in an array of its own" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], is = (what, got, want) => { if (got !== want) bad.push(what + ': ' + got + ', not ' + want); };
        \\  // By the standard's own table of how a code point is written.
        \\  const bytesOf = (text) => { const out = []; for (const c of text) { let n = c.codePointAt(0); if (n >= 0xd800 && n <= 0xdfff) n = 0xfffd; if (n < 0x80) out.push(n); else if (n < 0x800) out.push(0xc0 | n >> 6, 0x80 | n & 63); else if (n < 0x10000) out.push(0xe0 | n >> 12, 0x80 | n >> 6 & 63, 0x80 | n & 63); else out.push(0xf0 | n >> 18, 0x80 | n >> 12 & 63, 0x80 | n >> 6 & 63, 0x80 | n & 63); } return out.join(); };
        \\  const texts = ['', 'a', 'hello world', 'nul\0', '\u00e9', '\u4e2d', '\u{1f600}', '\ud800', 'a\udfffb', '\ude00\ud83d', '\uD7FF', '\uD55C\uAD6D', '\uFEFFx'];
        \\  for (const n of [31, 32, 33, 63, 64, 65, 127, 128, 129, 255, 256, 257, 3000]) texts.push('x'.repeat(n), '\u00e9'.repeat(n));
        \\  for (let round = 0; round < 4; round++) for (const text of texts) { const got = encoder.encode(text); is(text.length + ' characters', Array.from(got).join(), bytesOf(text)); if (got.byteOffset !== 0 || got.buffer.byteLength !== got.length || got.constructor !== Uint8Array) bad.push('no array of its own'); }
        \\  is('no argument', encoder.encode().length, 0); is('undefined', encoder.encode(undefined).length, 0); is('null', decoder.decode(encoder.encode(null)), 'null'); is('a number', decoder.decode(encoder.encode(12)), '12'); is('an object', decoder.decode(encoder.encode({ toString: () => 'said' })), 'said');
        \\  const one = encoder.encode('same'), two = encoder.encode('same'); one[0] = 0; is('two arrays', two[0], 115); is('and a third', encoder.encode('same')[0], 115);
        \\  // An array is of the realm of the function, whoever is asked.
        \\  const of = document.body.appendChild(document.createElement('iframe')).contentWindow, theirs = of.TextEncoder.prototype.encode;
        \\  is('their function', theirs.call(encoder, 'x') instanceof of.Uint8Array, true); is('ours', encoder.encode.call(new of.TextEncoder(), 'x') instanceof Uint8Array, true);
        \\  is('no encoder', throwsIn(TypeError, () => TextEncoder.prototype.encode.call({}, 'x')), ''); is('a symbol', throwsIn(TypeError, () => encoder.encode(Symbol())), '');
        \\  return bad.length ? bad.slice(0, 8).join('\n') : 'ok';
        \\})()
    );
}

test "the array of a short text is on the engine's own heap, as script's own short arrays are" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    // What it is made by is the realm's own, whatever the page does with the names.
    for ([_][]const u8{ "'ok'", "globalThis.own = Uint8Array; globalThis.Uint8Array = class extends own { constructor(...given) { super(...given); this.mine = true; } }; own.prototype.constructor = Uint8Array; Object.setPrototypeOf(own, null); 'ok'" }) |before| {
        try fixture.expectOk(before);
        for ([_]struct { []const u8, i64 }{ .{ "''", 100 }, .{ "'hello world'", 100 }, .{ "'x'.repeat(64)", 100 }, .{ "'\\u00e9'.repeat(32)", 100 }, .{ "'x'.repeat(65)", 0 }, .{ "'x'.repeat(1000)", 0 } }) |row| {
            const made = try fixture.counter("arrays_on_engine_heap");
            const loop = try std.mem.concat(testing.allocator, u8, &.{ "(() => { const text = ", row[0], "; for (let i = 0; i < 100; i++) if (encoder.encode(text).mine) return 'the page made it'; return 'ok'; })()" });
            defer testing.allocator.free(loop);
            try fixture.expectOk(loop);
            errdefer std.debug.print("encode({s}) after {s}\n", .{ row[0], before });
            try testing.expectEqual(row[1], try fixture.counter("arrays_on_engine_heap") - made);
        }
    }
}

test "a short text's array is one as any other, whatever is done with it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], is = (what, got, want) => { if (got !== want) bad.push(what + ': ' + got + ', not ' + want); };
        \\  for (const text of ['', 'a', 'hello world', '\u4e2d\u6587', 'x'.repeat(63), 'x'.repeat(64), 'x'.repeat(65)]) {
        \\    const size = new Blob([text]).size, make = () => encoder.encode(text), plain = new Uint8Array(size);
        \\    for (const name of ['length', 'byteLength', 'byteOffset', 'BYTES_PER_ELEMENT']) is(size + ' ' + name, make()[name], plain[name]);
        \\    const one = make(), buffer = one.buffer; is(size + ' its buffer', one.buffer, buffer); is(size + ' its length', buffer.byteLength, size); is(size + ' resizable', buffer.resizable, false); is(size + ' says the same', decoder.decode(one), text);
        \\    if (size) { new Uint8Array(buffer)[0] = 65; is(size + ' written through the buffer', one[0], 65); one[0] = 66; is(size + ' and the other way', new DataView(buffer).getUint8(0), 66); }
        \\    const moved = structuredClone(make(), {}); is(size + ' cloned', decoder.decode(moved), text);
        \\    const given = make(), there = structuredClone(given, { transfer: [given.buffer] }); is(size + ' transferred', decoder.decode(there), text); is(size + ' and gone', given.length, 0);
        \\    const memory = new WebAssembly.Memory({ initial: 1 }), heap = new Uint8Array(memory.buffer); heap.set(make(), 8); is(size + ' set', decoder.decode(heap.subarray(8, 8 + size)), text);
        \\    is(size + ' sliced', decoder.decode(make().slice()), text); is(size + ' subarray', decoder.decode(make().subarray(0)), text); is(size + ' its class', Object.prototype.toString.call(make()), '[object Uint8Array]'); is(size + ' its prototype', Object.getPrototypeOf(make()), Uint8Array.prototype);
        \\    is(size + ' its keys', Object.keys(make()).length, size); is(size + ' extensible', Object.isExtensible(make()), true);
        \\  }
        \\  // Where there is no stack for a call it throws as before, or answers.
        \\  let deep = 0; const down = () => { deep++; const got = encoder.encode('hello'); if (got.length !== 5) bad.push('deep'); down(); }; try { down(); } catch (e) { is('at the end of the stack', e instanceof RangeError, true); }
        \\  is('after it', decoder.decode(encoder.encode('hello')), 'hello');
        \\  return bad.length ? bad.slice(0, 8).join('\n') : 'ok';
        \\})()
    );
}

test "what decode() and encode() answer outlives the collections between the calls" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    // Many small views and arrays, dropped as they are made: V8 collects in the middle of the calls.
    try fixture.expectOk(
        \\(() => {
        \\  let wrong = 0; const kept = [];
        \\  for (let i = 0; i < 60000; i++) {
        \\    const text = 'text number ' + i, bytes = encoder.encode(text);
        \\    if (decoder.decode(bytes) !== text || decoder.decode(new Uint8Array(bytes)) !== text) wrong++;
        \\    if (i % 1000 === 0) kept.push([text, bytes]);
        \\  }
        \\  for (const [text, bytes] of kept) if (decoder.decode(bytes) !== text) wrong++;
        \\  return wrong ? wrong + ' wrong' : 'ok';
        \\})()
    );
}
