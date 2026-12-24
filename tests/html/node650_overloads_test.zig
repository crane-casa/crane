//! An overloaded operation whose overload one argument's type tells: `form.append('name', 'value')`, `window.postMessage(message, '*')`,
//! `element.scroll(0, 100)` (Web IDL 3.6, the overload resolution algorithm; GitHub #1014's list, "a form of one field").
//!
//! The binding ran the whole algorithm for each call: the sets, the types that each overload has at each argument, and a dozen questions of the
//! value, each of the engine: 1,000 of the 2,500 instructions of `form.append('a', 'b')`. The overloads are known when Crane is compiled, and
//! of a value that is no Object the algorithm asks nothing but its type, so what it says for each type is a table (webidl.overload_resolution
//! `plansOf`, whose own test compares the two).
//!
//! What this file pins:
//! - the table answers where the argument is a String, a small integer, null, undefined or not there;
//! - each value goes to the overload that it went to, with what each conversion runs and throws, in the order it had.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");

const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

test "node650: the overload of a call with a String, a number, null or nothing is told at once" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.form = new FormData(); globalThis.xhr = new XMLHttpRequest(); globalThis.box = document.body.appendChild(document.createElement('div')); 'ok'");
    var wrong: usize = 0;
    inline for (.{
        "form.set('a', 'b' + i); if (form.get('a') === 'b' + i) k++;",
        "form.set('a', i); if (form.get('a') === String(i)) k++;",
        "form.set('a', null); if (form.get('a') === 'null') k++;",
        "form.set('a', undefined); if (form.get('a') === 'undefined') k++;",
        "xhr.open('GET', '/x' + i); if (xhr.readyState === 1) k++;",
        "box.scroll(); box.scroll(0, i); k++;",
    }) |body| {
        const before = try fixture.counter("overloads_told_at_once");
        try fixture.expectOk(comptime loopOf(body));
        const told = try fixture.counter("overloads_told_at_once") - before;
        if (told < 100) {
            std.debug.print("{s}: {d} of 100\n", .{ body, told });
            wrong += 1;
        }
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "node650: each value goes to the overload that Web IDL has for it, by the same steps" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], is = (what, got, want) => { if (got !== want) bad.push(`${what}: ${got} for ${want}`); };
        \\  const blob = new Blob(['x']), file = new File(['y'], 'y.txt');
        \\  const said = (...given) => { const form = new FormData(); try { form.append(...given); } catch (e) { return e.constructor.name; } const value = form.get(String(given[0])); return typeof value === 'string' ? `text ${value}` : `file ${value.name}`; };
        \\  for (let round = 0; round < 2; round++) {
        \\    is('a text', said('a', 'b'), 'text b'); is('an empty text', said('a', ''), 'text '); is('a number', said('a', 5), 'text 5'); is('a fraction', said('a', 0.5), 'text 0.5'); is('a large number', said('a', 2 ** 40), 'text 1099511627776');
        \\    is('null', said('a', null), 'text null'); is('undefined', said('a', undefined), 'text undefined'); is('true', said('a', true), 'text true'); is('a BigInt', said('a', 10n), 'text 10'); is('a symbol', said('a', Symbol('s')), 'TypeError');
        \\    is('an object', said('a', { toString: () => 'made' }), 'text made'); is('an array', said('a', ['x', 'y']), 'text x,y'); is('a function', said('a', () => 1), 'text () => 1'); is('a String object', said('a', new String('s')), 'text s'); is('a node', said('a', document.body), 'text [object HTMLBodyElement]');
        \\    is('a blob', said('a', blob), 'file blob'); is('a file', said('a', file), 'file y.txt'); is('a blob and a name', said('a', blob, 'z.txt'), 'file z.txt'); is('a blob and a number', said('a', blob, 7), 'file 7'); is('a blob and undefined', said('a', blob, undefined), 'file blob');
        \\    is('a text and a name', said('a', 'b', 'c'), 'TypeError'); is('a text and undefined', said('a', 'b', undefined), 'TypeError'); is('one argument', said('a'), 'TypeError'); is('none', said(), 'TypeError'); is('four', said('a', blob, 'n', 'more'), 'file n');
        \\  }
        \\  // What is converted before the overload is told, and what throws first.
        \\  const seen = [], log = (what, value) => ({ toString: () => { seen.push(what); return value; } }), form = new FormData();
        \\  form.append(log('name', 'n'), log('value', 'v')); is('the order', seen.join(), 'name,value'); is('...', form.get('n'), 'v');
        \\  seen.length = 0; try { form.append(log('name', 'n'), Symbol('s')); } catch (e) { is('a symbol after a name', `${e.constructor.name} ${seen}`, 'TypeError name'); }
        \\  seen.length = 0; try { form.append({ toString() { seen.push('name'); throw new RangeError('mine'); } }, 'b', 'c'); } catch (e) { is('a name that throws, and no overload', `${e.constructor.name} ${seen}`, 'RangeError name'); }
        \\  // Others: by how many there are, by a dictionary, by a sequence.
        \\  const xhr = new XMLHttpRequest(); xhr.open('GET', '/a'); is('open', xhr.readyState, 1); xhr.open('GET', '/a', true, null, undefined); is('open with more', xhr.readyState, 1);
        \\  let got; try { xhr.open('GET'); } catch (e) { got = e.constructor.name; } is('open with less', got, 'TypeError');
        \\  got = undefined; try { postMessage('x', 'not a url'); } catch (e) { got = e.name; } is('a message to a text', got, 'SyntaxError'); got = 'none'; try { postMessage('x', null); postMessage('x', undefined); postMessage('x'); postMessage('x', '/'); postMessage('x', { targetOrigin: '*' }); } catch (e) { got = e.name; } is('messages', got, 'none');
        \\  return bad.slice(0, 12).join('\n') || 'ok';
        \\})()
    );
}
