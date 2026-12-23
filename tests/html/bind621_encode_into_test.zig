//! Lane bind621 (GitHub #906): `encoder.encode(text)` of a text of any length and `encoder.encodeInto(text, array)` are answered by the engine
//! from the String itself. The glue of a Rust or a Go program gives each string to its program by encodeInto(), a view of the program's
//! memory at a time: 12,981 instructions for twenty characters, where Chrome 160 takes 1,789; encode() of 1,000 characters took 9,931, and
//! Chrome 5,054.
//!
//! - such a call is answered once, outside the DOM-algorithm bracket;
//! - what is written, and what is said of it, is what the standard's steps have, for every text and every size of an array;
//! - what is no String, and an array the member may not write, are refused as before.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const objects =
    \\globalThis.encoder = new TextEncoder(); globalThis.memory = new Uint8Array(new WebAssembly.Memory({ initial: 1 }).buffer);
    \\globalThis.room = new Uint8Array(4096); globalThis.few = new Uint8Array(4);
    \\// Encoding 8.3.2, "encodeInto(source, destination)": a code point at a time, while there is room for the whole of it.
    \\globalThis.steps = (text, size) => {
    \\  let read = 0; const bytes = [];
    \\  for (const character of text) {
    \\    let n = character.codePointAt(0); if (n >= 0xd800 && n <= 0xdfff) n = 0xfffd;
    \\    const result = n < 0x80 ? [n] : n < 0x800 ? [0xc0 | n >> 6, 0x80 | n & 63] : n < 0x10000 ? [0xe0 | n >> 12, 0x80 | n >> 6 & 63, 0x80 | n & 63] : [0xf0 | n >> 18, 0x80 | n >> 12 & 63, 0x80 | n >> 6 & 63, 0x80 | n & 63];
    \\    if (size - bytes.length < result.length) break;
    \\    read += n > 0xffff ? 2 : 1; bytes.push(...result);
    \\  }
    \\  return { read, bytes };
    \\};
    \\'ok'
;

test "encode() of any text and encodeInto() are answered once, outside the DOM-algorithm bracket" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    inline for (.{
        "if (encoder.encode('x'.repeat(1000)).length === 1000) k++;",
        "if (encoder.encode('\\u4e2d'.repeat(500)).length === 1500) k++;",
        "if (encoder.encode('a\\ud800').length === 4) k++;",
        "if (encoder.encodeInto('hello world', room).written === 11) k++;",
        "if (encoder.encodeInto('hello world', few).read === 4) k++;",
        "if (encoder.encodeInto('\\u4e2d\\u6587', memory.subarray(100)).written === 6) k++;",
        "if (encoder.encodeInto('', room).read === 0) k++;",
    }) |body| {
        errdefer std.debug.print("call: {s}\n", .{body});
        const direct = try fixture.counter("direct_member_calls");
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(direct + 100, try fixture.counter("direct_member_calls"));
        try testing.expectEqual(entries, try fixture.bindingEntries());
    }
}

test "what encodeInto() writes and says is what the standard's steps have, for generated texts and every size of an array" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    try fixture.expectOk(
        \\(() => {
        \\  let seed = 906; const next = (n) => { seed ^= seed << 13; seed ^= seed >>> 17; seed ^= seed << 5; return (seed >>> 0) % n; };
        \\  const alphabets = [['a', 'b', ' ', '\0', '~', '\x7f'], ['a', '\u00e9', '\u00ff', '\x80'], ['a', '\u07ff', '\u0800', '\u4e2d', '\ud7ff', '\uffff'], ['a', '\u{1f600}', '\u{10ffff}', '\u{10000}'], ['a', '\ud800', '\udfff', '\u4e2d', '\u{1f600}']];
        \\  const bad = [];
        \\  for (let round = 0; round < 4000 && bad.length < 5; round++) {
        \\    const alphabet = alphabets[next(alphabets.length)], length = next(10) === 0 ? next(400) : next(24);
        \\    let text = ''; for (let i = 0; i < length; i++) text += alphabet[next(alphabet.length)];
        \\    const most = steps(text, Infinity).bytes.length, size = next(3) === 0 ? most : next(most + 6), at = next(9);
        \\    // An array of its own, small or large; a part of one; a part of a program's memory.
        \\    const array = [() => new Uint8Array(size), () => new Uint8Array(new ArrayBuffer(size + at + 3), at, size), () => memory.subarray(64 + at, 64 + at + size)][next(3)]();
        \\    array.fill(0xee); const after = array.byteOffset + size < array.buffer.byteLength ? new Uint8Array(array.buffer, array.byteOffset + size, 1).fill(0xdd) : null;
        \\    const want = steps(text, size), got = encoder.encodeInto(text, array), said = got.read + ' ' + got.written, bytes = [...want.bytes, ...Array(size - want.bytes.length).fill(0xee)].join();
        \\    if (said !== want.read + ' ' + want.bytes.length || Array.from(array).join() !== bytes || (after && after[0] !== 0xdd)) bad.push(JSON.stringify(text) + ' into ' + size + ': ' + said + ' ' + Array.from(array).join() + ', not ' + want.read + ' ' + want.bytes.length + ' ' + bytes);
        \\    // And encode() of the same text.
        \\    const whole = encoder.encode(text); if (Array.from(whole).join() !== steps(text, Infinity).bytes.join() || whole.buffer.byteLength !== whole.length || whole.byteOffset !== 0) bad.push('encode ' + JSON.stringify(text) + ': ' + Array.from(whole).join());
        \\  }
        \\  return bad.length ? bad.join('\n').slice(0, 2000) : 'ok';
        \\})()
    );
}

test "encodeInto() answers an object of its own, and refuses what it may not write, as before" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], is = (what, got, want) => { if (got !== want) bad.push(what + ': ' + String(got) + ', not ' + String(want)); };
        \\  const result = encoder.encodeInto('ab', room), other = encoder.encodeInto('ab', room);
        \\  is('names', Object.getOwnPropertyNames(result).join(), 'read,written'); is('a plain object', Object.getPrototypeOf(result), Object.prototype); is('another each time', result === other, false);
        \\  for (const name of ['read', 'written']) is(name, JSON.stringify(Object.getOwnPropertyDescriptor(result, name)), '{"value":2,"writable":true,"enumerable":true,"configurable":true}');
        \\  // A setter that the page puts on the prototype hears nothing: each member is defined, not set.
        \\  let heard = 0; Object.defineProperty(Object.prototype, 'read', { configurable: true, set() { heard++; } }); encoder.encodeInto('ab', room); delete Object.prototype.read; is('a setter', heard, 0);
        \\  // An object of the function's realm.
        \\  const theirs = document.body.appendChild(document.createElement('iframe')).contentWindow;
        \\  is('their function', Object.getPrototypeOf(theirs.TextEncoder.prototype.encodeInto.call(encoder, 'x', room)), theirs.Object.prototype); is('ours', Object.getPrototypeOf(encoder.encodeInto.call(new theirs.TextEncoder(), 'x', new theirs.Uint8Array(2))), Object.prototype);
        \\  // What is no String is converted first, and may change the array meanwhile.
        \\  const said = (value, array) => { const { read, written } = encoder.encodeInto(value, array); return read + ' ' + written; };
        \\  is('a number', said(12, room), '2 2'); is('null', said(null, room), '4 4'); is('undefined', said(undefined, room), '9 9'); is('an object', said({ toString: () => 'x\u00e9' }, room), '2 3');
        \\  const gone = new Uint8Array(8), taker = { toString() { structuredClone(gone, { transfer: [gone.buffer] }); return 'text'; } }; is('taken meanwhile', said(taker, gone), '0 0'); is('gone', said('text', gone), '0 0');
        \\  is('empty', said('text', new Uint8Array(0)), '0 0'); is('nothing into one', said('', room), '0 0');
        \\  for (const wrong of [new Int8Array(4), new Uint8ClampedArray(4), new DataView(new ArrayBuffer(4)), new ArrayBuffer(4), [1], {}, null, undefined, 'text']) is('no Uint8Array', throwsIn(TypeError, () => encoder.encodeInto('x', wrong)), '');
        \\  is('one argument', throwsIn(TypeError, () => encoder.encodeInto('x')), ''); is('no encoder', throwsIn(TypeError, () => TextEncoder.prototype.encodeInto.call({}, 'x', room)), ''); is('a symbol', throwsIn(TypeError, () => encoder.encodeInto(Symbol(), room)), '');
        \\  is('resizable', throwsIn(TypeError, () => encoder.encodeInto('x', new Uint8Array(new ArrayBuffer(2, { maxByteLength: 8 })))), '');
        \\  if (globalThis.SharedArrayBuffer) { const shared = new Uint8Array(new SharedArrayBuffer(3)); is('shared', said('abcd', shared), '3 3'); is('shared bytes', Array.from(shared).join(), '97,98,99'); }
        \\  return bad.length ? bad.slice(0, 8).join('\n') : 'ok';
        \\})()
    );
}

test "one character that is not ASCII is found wherever it stands in a text" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // The engine looks at a text sixty-four characters at a time, then eight, then one.
    try fixture.expectOk(
        \\(() => {
        \\  const encoder = new TextEncoder(), bad = [];
        \\  for (const length of [1, 7, 8, 9, 63, 64, 65, 71, 72, 73, 127, 128, 129, 137, 200]) for (let at = 0; at < length; at++) {
        \\    const text = 'a'.repeat(at) + '\u00e9' + 'b'.repeat(length - at - 1), bytes = encoder.encode(text), into = new Uint8Array(length + 1), done = encoder.encodeInto(text, into);
        \\    for (const got of [bytes, into]) {
        \\      const right = got.length === length + 1 && got[at] === 0xc3 && got[at + 1] === 0xa9 && got.subarray(0, at).every((b) => b === 97) && got.subarray(at + 2).every((b) => b === 98);
        \\      if (!right) bad.push(length + ' at ' + at);
        \\    }
        \\    if (done.read !== length || done.written !== length + 1) bad.push('said of ' + length + ' at ' + at);
        \\  }
        \\  return bad.length ? bad.length + ': ' + bad.slice(0, 5).join() : 'ok';
        \\})()
    );
}
