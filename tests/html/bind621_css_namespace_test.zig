//! Lane bind621 (GitHub #971): `CSS.escape(text)` and `CSS.supports(property, value)` are answered of their texts alone, where the binding
//! reads them (codegen direct_members.zig `of_namespaces`). A script that builds selectors escapes every ID and class it is given, and one
//! that asks what it may use asks again for each component. The generic callback made a realm of the call, copied each text into an arena,
//! and the parse had an arena of its own.
//!
//! - both are direct members, of a page, a frame and an isolated world;
//! - they say what the standard's steps and the generic callback say, over texts drawn at random and values of every kind;
//! - what the short way cannot answer - another overload, a value whose conversion runs script, a text with a character above U+00FF, a
//!   declaration that needs more room than the call's frame has - is the generic callback's.
const std = @import("std");
const testing = std.testing;
const isolated_worlds = @import("browser").isolated_worlds;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

test "CSS.escape() and CSS.supports() of texts are answered with no realm and no copy of them" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.frame = document.body.appendChild(document.createElement('iframe')).contentWindow; 'ok'");
    const world = try isolated_worlds.createIsolatedWorld(try fixture.realm(), fixture.page, "__bind621_css__", false);
    for ([_][]const u8{
        loopOf("if (CSS.escape('a.b') === 'a\\\\.b') k++;"),
        loopOf("if (CSS.escape('item-' + i) === 'item-' + i) k++;"),
        loopOf("if (CSS.supports('display', 'grid') && !CSS.supports('display', 'gird')) k++;"),
        loopOf("if (CSS.supports('--x', 'any thing')) k++;"),
        loopOf("if (CSS.supports('(display: grid)') && !CSS.supports('display: gird')) k++;"),
    }) |loop| {
        for ([_]@TypeOf(world){ try fixture.realm(), world }) |realm| {
            const before = try fixture.counter("direct_member_calls");
            try Fixture.expectOkIn(realm, loop);
            errdefer std.debug.print("{s}\n", .{loop});
            try testing.expect(try fixture.counter("direct_member_calls") - before >= 100);
        }
    }
    const before = try fixture.counter("direct_member_calls");
    try fixture.expectOk(loopOf("if (frame.CSS.escape('0') === '\\\\30 ' && frame.CSS.supports('color', 'red')) k++;"));
    try testing.expect(try fixture.counter("direct_member_calls") - before >= 200);
}

test "they say what the standard's steps and the generic callback say" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // CSSOM 2.1, "serialize an identifier", step by step; an object's text is the generic callback's to convert.
    try fixture.expectOk(
        \\(() => {
        \\  const wrong = [];
        \\  const serialize = (ident) => {
        \\    const all = [...ident];
        \\    return all.map((c, i) => {
        \\      const code = c.codePointAt(0), digit = c >= '0' && c <= '9';
        \\      if (code === 0) return '\uFFFD';
        \\      if ((code >= 1 && code <= 0x1f) || code === 0x7f) return '\\' + code.toString(16) + ' ';
        \\      if (i === 0 && digit) return '\\' + code.toString(16) + ' ';
        \\      if (i === 1 && digit && all[0] === '-') return '\\' + code.toString(16) + ' ';
        \\      if (i === 0 && all.length === 1 && c === '-') return '\\-';
        \\      if (code >= 0x80 || c === '-' || c === '_' || digit || (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z')) return c;
        \\      return '\\' + c;
        \\    }).join('');
        \\  };
        \\  let seed = 77;
        \\  const next = (n) => { seed ^= seed << 13; seed ^= seed >>> 17; seed ^= seed << 5; return (seed >>> 0) % n; };
        \\  const texts = ['', '-', '--', '0', '-0', '--0', 'a', 'a b', '\0', 'a\0', '\u00e9', '\u0100', '\ud83d\ude00', '\udc00', 'x'.repeat(200), '.'.repeat(200), '1'.repeat(5000)];
        \\  for (let i = 0; i < 4000; i++) {
        \\    let text = '';
        \\    const most = i % 5 === 0 ? 0x250 : i % 2 ? 0x80 : 0x100;
        \\    for (let k = next(12); k > 0; k--) text += String.fromCharCode(next(most));
        \\    texts.push(text, i % 3 ? '-' + text : text + '-');
        \\  }
        \\  for (const text of texts) {
        \\    const expected = serialize(text), said = CSS.escape(text), generic = CSS.escape({ toString() { return text; } });
        \\    if (said !== expected || generic !== expected) wrong.push(JSON.stringify([text, said, generic, expected]));
        \\  }
        \\  return wrong.length ? wrong.length + ' wrong: ' + wrong.slice(0, 5).join() : 'ok';
        \\})()
    );
    try fixture.expectOk(
        \\(() => {
        \\  const wrong = [];
        \\  const names = ['display', 'DISPLAY', 'color', 'background', 'font', 'transform', '--x', '--', '', 'nothing', 'displ\u0131y', 'grid-template-areas', 'width', 'transition'];
        \\  const values = ['grid', 'Block', 'gird', '', ' red ', 'rgb(1 2 3 / 50%)', '#abc', 'url(x), linear-gradient(red, blue 50%)', 'italic 12px/1.5 a, "b c", serif', 'translate(1px, 2px) rotate(3deg)',
        \\    'var(--y, 1px)', ')', '{ a: b }', '"a b" "c d"', '1px', 'calc(1px + 2em)', 'opacity 1s ease-in 2s, all 0s', 'grid !important', '\\67 rid', 'inherit', '\u00e9', '"' + 'x'.repeat(3000) + '"',
        \\    Array(400).fill('opacity 1s').join(), 'a, '.repeat(300) + 'serif'];
        \\  for (const name of names) for (const value of values) {
        \\    const said = CSS.supports(name, value), generic = CSS.supports({ toString() { return name; } }, { toString() { return value; } });
        \\    if (said !== generic || typeof said !== 'boolean') wrong.push(JSON.stringify([name, value.slice(0, 40), said, generic]));
        \\  }
        \\  if (!CSS.supports('(display: grid)') || CSS.supports('(display: gird)') || !CSS.supports('display: grid')) wrong.push('the other overload');
        \\  for (const condition of ['', 'grid', 'display', 'display:', ':grid', '(display:grid', 'display:grid)', '((display: grid))', '(display: grid) and (color: red)', 'not (display: gird)',
        \\    'selector(a > b)', 'selector(a:nope)', '(--x: 1)', '( COLOR : red !important )', 'width: calc(1px + 2em)', '(width: 1px;)', '(width: 1px; color: red)', '\u00e9: 1', '(content: "\u2014")',
        \\    '(display /* c */: grid)', '(displ\\61y: grid)', 'font-family: "' + 'x'.repeat(3000) + '"', ' ( color : red ) ']) {
        \\    const said = CSS.supports(condition), generic = CSS.supports({ toString() { return condition; } });
        \\    if (said !== generic || typeof said !== 'boolean') wrong.push(JSON.stringify([condition.slice(0, 60), said, generic]));
        \\  }
        \\  for (const call of [() => CSS.escape(), () => CSS.supports()]) { try { call(); wrong.push('' + call); } catch (e) { if (!(e instanceof TypeError)) wrong.push('' + e); } }
        \\  if (CSS.escape('a b', 1) !== 'a\\ b' || CSS.escape(12) !== '\\31 2' || CSS.escape(null) !== 'null') wrong.push('more arguments, and other values');
        \\  try { CSS.escape(Symbol()); wrong.push('a symbol'); } catch (e) { if (!(e instanceof TypeError)) wrong.push('' + e); }
        \\  return wrong.length ? wrong.length + ' wrong: ' + wrong.slice(0, 5).join() : 'ok';
        \\})()
    );
}
