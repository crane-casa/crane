//! Lane bind621 (GitHub #621): a list of texts the binding hands script - `el.getAttributeNames()`, `params.getAll(name)` - is an Array
//! made over its Strings in one piece.
//!
//! Each element was a handle of its own and a property defined by itself, 1,800 instructions of the 5,400 of a call that answers with
//! one name, and the realm was entered twice. `getAttributeNames` is a direct member besides, which writes the names it has.
//!
//! - the Array is the one WebIDL 3.2.21 makes: new for each call, of the function's realm, its elements plain data properties;
//! - a list longer than the member has room for, a name with a prefix and a text with a lone surrogate are the generic callback's.
const std = @import("std");
const testing = std.testing;
const isolated_worlds = @import("browser").isolated_worlds;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const objects =
    \\globalThis.sixteen = document.createElement('p'); for (let i = 0; i < 16; i++) sixteen.setAttribute('a' + i, i);
    \\globalThis.seventeen = sixteen.cloneNode(); seventeen.setAttribute('last', '');
    \\globalThis.prefixed = document.createElement('p'); prefixed.setAttributeNS('urn:x', 'x:y', 'z');
    \\globalThis.accented = document.createElement('p'); accented.setAttribute('\u00e9t\u00e9-\u{1f600}', '');
    \\'ok'
;

test "getAttributeNames() is answered once from the element's own names" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    inline for (.{
        "if (el.getAttributeNames().join() === 'id,class') k++;",
        "if (span.getAttributeNames().length === 0) k++;",
        "if (sixteen.getAttributeNames().length === 16) k++;",
        "if (accented.getAttributeNames()[0] === '\\u00e9t\\u00e9-\\u{1f600}') k++;",
    }) |body| {
        errdefer std.debug.print("call: {s}\n", .{body});
        const direct = try fixture.counter("direct_member_calls");
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(direct + 100, try fixture.counter("direct_member_calls"));
        try testing.expectEqual(entries, try fixture.bindingEntries());
    }
    inline for (.{
        "if (seventeen.getAttributeNames()[16] === 'last') k++;",
        "if (prefixed.getAttributeNames()[0] === 'x:y') k++;",
    }) |body| {
        errdefer std.debug.print("call: {s}\n", .{body});
        const direct = try fixture.counter("direct_member_calls");
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(direct, try fixture.counter("direct_member_calls"));
    }
}

test "a list of texts is a new Array of the function's realm with every text as it is" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], same = (what, got, want) => { if (JSON.stringify(got) !== JSON.stringify(want)) bad.push(what + ': ' + JSON.stringify(got)); };
        \\  const names = el.getAttributeNames();
        \\  if (!Array.isArray(names) || Object.getPrototypeOf(names) !== Array.prototype || names === el.getAttributeNames()) bad.push('no new Array');
        \\  same('the property', Object.getOwnPropertyDescriptor(names, 0), { value: 'id', writable: true, enumerable: true, configurable: true });
        \\  names.push('more'); names[0] = 7; same('the next one', el.getAttributeNames(), ['id', 'class']);
        \\  same('sixteen', sixteen.getAttributeNames(), Array.from({ length: 16 }, (_, i) => 'a' + i));
        \\  same('seventeen', seventeen.getAttributeNames(), Array.from({ length: 16 }, (_, i) => 'a' + i).concat('last'));
        \\  same('a prefix', prefixed.getAttributeNames(), ['x:y']); same('accents', accented.getAttributeNames(), ['\u00e9t\u00e9-\u{1f600}']);
        \\  const order = document.createElement('p'); order.setAttribute('b', ''); order.setAttribute('A', ''); order.setAttribute('c', ''); order.removeAttribute('b'); order.setAttribute('b', '');
        \\  same('their order', order.getAttributeNames(), ['a', 'c', 'b']);
        \\  // A setter on Array.prototype hears nothing: the elements are defined, not set.
        \\  let heard = 0; Object.defineProperty(Array.prototype, 0, { set() { heard++; }, configurable: true });
        \\  const quiet = [el.getAttributeNames().length, new URLSearchParams('a=1&a=2').getAll('a').length]; delete Array.prototype[0];
        \\  if (heard !== 0 || quiet.join() !== '2,2') bad.push('a setter on Array.prototype');
        \\  // A function of another realm makes an Array of its own (Chrome 160 makes one of the element's realm).
        \\  const other = document.body.appendChild(document.createElement('iframe')).contentWindow;
        \\  if (!(other.Element.prototype.getAttributeNames.call(el) instanceof other.Array)) bad.push("another realm's");
        \\  // Lists of other members: an empty text, one that is not ASCII, a longer list.
        \\  const params = new URLSearchParams(); for (const v of ['', 'plain', '\u00e9', '\u{1f600}', ' ']) params.append('k', v);
        \\  same('getAll', params.getAll('k'), ['', 'plain', '\u00e9', '\u{1f600}', ' ']); same('none', params.getAll('x'), []);
        \\  for (let i = 0; i < 40; i++) params.append('long', 'v' + i); same('a long one', params.getAll('long'), Array.from({ length: 40 }, (_, i) => 'v' + i));
        \\  const form = new FormData(); form.append('f', 'one'); form.append('f', new Blob(['x']), 'name.txt'); const all = form.getAll('f');
        \\  if (all.length !== 2 || all[0] !== 'one' || !(all[1] instanceof File) || all[1].name !== 'name.txt') bad.push('a File in a list');
        \\  return bad.length === 0 ? 'ok' : bad.slice(0, 4).join('; ');
        \\})()
    );
}

test "an isolated world's list is an Array of its own" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    const world = try isolated_worlds.createIsolatedWorld(try fixture.realm(), fixture.page, "__bind621_lists__", false);
    try fixture.expectOk("Array.prototype.join = () => 'the page\\'s'; 'ok'");
    try Fixture.expectOkIn(world, "(() => { const a = document.getElementById('a'); for (let i = 0; i < 3; i++) if (a.getAttributeNames().join() !== 'id,class' || !(a.getAttributeNames() instanceof Array)) return a.getAttributeNames().join(); return 'ok'; })()");
}
