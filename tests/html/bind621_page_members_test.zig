//! Lane bind621 (GitHub #621): what a page asks of its window, its document, its history, its clock and its navigator - `document.title`,
//! `document.activeElement`, `history.length`, `performance.now()`, `navigator.userAgent` - is answered from the object by the
//! binding itself, as a node's members are (bind621_state_members_test.zig).
//!
//! - each read is answered once, outside the DOM-algorithm bracket;
//! - the answers are the DOM's and HTML's, for the page's document, one with no browsing context and one that changed: rules in the
//!   page's own script, checked in Chrome 160 too.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const reads = [_][]const u8{
    "if (doc.URL === 'http://bind621.test/page.html') k++;",
    "if (doc.documentURI === 'http://bind621.test/page.html') k++;",
    "if (doc.compatMode === 'CSS1Compat') k++;",
    "if (doc.characterSet === 'UTF-8') k++;",
    "if (doc.charset === 'UTF-8') k++;",
    "if (doc.inputEncoding === 'UTF-8') k++;",
    "if (doc.contentType === 'text/html') k++;",
    "if (doc.referrer === '') k++;",
    "if (doc.readyState === state) k++;",
    "if (doc.title === 'direct members') k++;",
    "if (!doc.hidden) k++;",
    "if (doc.visibilityState === 'visible') k++;",
    "if (doc.hasFocus()) k++;",
    "if (doc.activeElement === body) k++;",
    "if (past.length === steps) k++;",
    "if (clock.now() > 0) k++;",
    "if (clock.timeOrigin > 1e12) k++;",
    "if (nav.userAgent.startsWith('Mozilla/5.0 (')) k++;",
    "if (nav.appVersion.startsWith('5.0 (')) k++;",
    "if (nav.platform !== '') k++;",
    "if (nav.appName === 'Netscape') k++;",
    "if (nav.appCodeName === 'Mozilla') k++;",
    "if (nav.product === 'Gecko') k++;",
    "if (nav.productSub === '20030107') k++;",
    "if (nav.vendor === 'Crane') k++;",
    "if (nav.vendorSub === '') k++;",
    "if (nav.onLine) k++;",
    "if (nav.cookieEnabled) k++;",
    "if (nav.maxTouchPoints === 0) k++;",
    "if (innerWidth === size[0]) k++;",
    "if (window.innerHeight === size[1]) k++;",
    "if (outerWidth === size[2]) k++;",
    "if (outerHeight === size[3]) k++;",
    "if (screenX === size[4]) k++;",
    "if (screenY === size[5]) k++;",
    "if (screenLeft === size[4]) k++;",
    "if (screenTop === size[5]) k++;",
    "if (scrollX === 0) k++;",
    "if (scrollY === 0) k++;",
    "if (pageXOffset === 0) k++;",
    "if (window.pageYOffset === 0) k++;",
    "if (devicePixelRatio === size[6]) k++;",
    "if (name === 'mine') k++;",
};

test "each read of a document's, a history's, a clock's and a navigator's own state is answered once, outside the DOM-algorithm bracket" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.body = document.body; globalThis.past = history; globalThis.steps = history.length; globalThis.clock = performance; globalThis.nav = navigator; globalThis.state = document.readyState; globalThis.size = [innerWidth, innerHeight, outerWidth, outerHeight, screenX, screenY, devicePixelRatio]; name = 'mine'; 'ok'");
    inline for (reads) |body| {
        errdefer std.debug.print("read: {s}\n", .{body});
        const direct = try fixture.counter("direct_member_calls");
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(direct + 100, try fixture.counter("direct_member_calls"));
        try testing.expectEqual(entries, try fixture.bindingEntries());
    }
}

test "a document's title is its first title element's text, stripped and collapsed" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], made = (html) => new DOMParser().parseFromString(html, 'text/html');
        \\  const same = (what, got, want) => { for (let i = 0; i < 2; i++) if (got() !== want) bad.push(what + ': ' + JSON.stringify(got())); };
        \\  same('the page', () => document.title, 'direct members');
        \\  for (const [text, title] of [['', ''], [' \t\n', ''], ['  a \n\t b  ', 'a b'], ['one', 'one'], ['a\u00a0b\u00a0 ', 'a\u00a0b\u00a0'], ['caf\u00e9  noir', 'caf\u00e9 noir'], ['x'.repeat(3000) + '  y', 'x'.repeat(3000) + ' y'], ['a\f\rb', 'a b']]) {
        \\    document.title = text; same('set to ' + JSON.stringify(text.slice(0, 20)), () => document.title, title);
        \\    if (document.querySelector('title').textContent !== text) bad.push('its text as it is');
        \\  }
        \\  const title = document.querySelector('title'); title.textContent = 'one'; title.append(' two', document.createElement('b'), document.createComment('no'), ' three'); title.querySelector('b').textContent = 'not this';
        \\  same('several texts', () => document.title, 'one two three'); title.firstChild.data = 'zero'; same('a changed one', () => document.title, 'zero two three');
        \\  const earlier = document.createElement('title'); earlier.textContent = 'earlier'; document.head.prepend(earlier); same('one before it', () => document.title, 'earlier');
        \\  earlier.remove(); same('and gone', () => document.title, 'zero two three'); title.remove(); same('none', () => document.title, '');
        \\  const late = document.createElement('title'); late.textContent = 'in the body'; document.body.append(late); same('in the body', () => document.title, 'in the body'); late.remove();
        \\  same('a parsed one', () => made('<title>a  b</title><title>c</title>').title, 'a b'); same('no title', () => made('<p>').title, '');
        \\  const svg = new DOMParser().parseFromString('<svg xmlns="http://www.w3.org/2000/svg"><g><title>deep</title></g><title> of the  root </title></svg>', 'image/svg+xml'); same("an svg document's", () => svg.title, 'of the root');
        \\  const xml = new DOMParser().parseFromString('<r><title>no</title><title xmlns="http://www.w3.org/1999/xhtml">yes</title></r>', 'text/xml'); same("an XML document's", () => xml.title, 'yes');
        \\  return bad.length === 0 ? 'ok' : [...new Set(bad)].slice(0, 5).join('; ');
        \\})()
    );
}

test "the active element is what has the focus, seen from the tree that is asked" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], active = (what, want) => { for (let i = 0; i < 2; i++) if (document.activeElement !== want) bad.push(what + ': ' + (document.activeElement && document.activeElement.outerHTML.slice(0, 40))); };
        \\  active('at first', document.body);
        \\  const input = document.body.appendChild(document.createElement('input')), other = document.body.appendChild(document.createElement('button'));
        \\  input.focus(); active('an input', input); other.focus(); active('a button', other); other.blur(); active('none', document.body);
        \\  input.focus(); input.remove(); active('one taken out', document.body);
        \\  const host = document.body.appendChild(document.createElement('div')), shadow = host.attachShadow({ mode: 'open' }), inside = shadow.appendChild(document.createElement('input'));
        \\  if (shadow.activeElement !== null) bad.push("a shadow tree's: none"); inside.focus(); active('in a shadow tree', host); if (shadow.activeElement !== inside) bad.push("a shadow tree's");
        \\  other.focus(); active('out again', other); if (shadow.activeElement !== null) bad.push("a shadow tree's: out again");
        \\  const loose = document.createElement('p').attachShadow({ mode: 'open' }); if (loose.activeElement !== null) bad.push('a loose shadow tree');
        \\  other.blur(); const body = document.body; body.remove(); /* Chrome 160 says null here. */ active('no body', document.documentElement); document.documentElement.append(body); active('a body again', body);
        \\  return bad.length === 0 ? 'ok' : bad.slice(0, 5).join('; ');
        \\})()
    );
}

test "a document says what it is, with a browsing context and without one" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], says = (what, d, want) => { for (let i = 0; i < 2; i++) for (const name in want) if (d[name] !== want[name]) bad.push(what + ' ' + name + ': ' + d[name]); };
        \\  const parsed = (text, type) => new DOMParser().parseFromString(text, type);
        \\  says('the page', document, { URL: location.href, documentURI: location.href, compatMode: 'CSS1Compat', contentType: 'text/html', hidden: false, visibilityState: 'visible' });
        \\  says('made', document.implementation.createHTMLDocument('t'), { URL: 'about:blank', documentURI: 'about:blank', compatMode: 'CSS1Compat', characterSet: 'UTF-8', charset: 'UTF-8', inputEncoding: 'UTF-8', contentType: 'text/html', referrer: '', title: 't', hidden: true, visibilityState: 'hidden' });
        \\  says('quirky', parsed('<p>', 'text/html'), { URL: document.URL, compatMode: 'BackCompat', contentType: 'text/html', readyState: 'complete', hidden: true });
        \\  says('no quirks', parsed('<!DOCTYPE html><p>', 'text/html'), { compatMode: 'CSS1Compat' });
        \\  says('XML', parsed('<r/>', 'text/xml'), { URL: document.URL, compatMode: 'CSS1Compat', contentType: 'text/xml', title: '', hidden: true });
        \\  says('XHTML', document.implementation.createDocument('http://www.w3.org/1999/xhtml', 'html', null), { contentType: 'application/xhtml+xml', URL: 'about:blank' });
        \\  if (document.implementation.createHTMLDocument().hasFocus()) bad.push('a made one has focus');
        \\  const frame = document.body.appendChild(document.createElement('iframe')), inner = frame.contentDocument;
        \\  says("a frame's", inner, { URL: 'about:blank', compatMode: 'BackCompat', readyState: 'complete', title: '', visibilityState: 'visible' }); frame.remove(); says('a frame that went', inner, { URL: 'about:blank', hidden: true });
        \\  const steps = history.length; history.pushState(null, '', '#a'); if (history.length !== steps + 1 || document.URL !== location.href || !document.URL.endsWith('#a')) bad.push('pushState');
        \\  history.replaceState(null, '', '#b'); if (history.length !== steps + 1 || !document.documentURI.endsWith('#b')) bad.push('replaceState');
        \\  // wall-clock: lower bound: the page's clock never runs back.
        \\  let last = performance.now(); for (let i = 0; i < 1000; i++) { const now = performance.now(); if (!(now >= last)) bad.push('the clock ran back'); last = now; }
        \\  // wall-clock: lower bound: the page's time origin is in the past.
        \\  if (!(performance.timeOrigin > 1e12 && performance.timeOrigin <= Date.now() + 1)) bad.push('the time origin');
        \\  return bad.length === 0 ? 'ok' : [...new Set(bad)].slice(0, 5).join('; ');
        \\})()
    );
}

test "a window's numbers and its name are its own, whoever asks and however they are read" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], names = ['innerWidth', 'innerHeight', 'outerWidth', 'outerHeight', 'screenX', 'screenY', 'screenLeft', 'screenTop', 'scrollX', 'scrollY', 'pageXOffset', 'pageYOffset', 'devicePixelRatio', 'name'];
        \\  const frame = document.createElement('iframe'); frame.name = 'inner'; document.body.append(frame); const other = frame.contentWindow;
        \\  window.name = 'outer';
        \\  for (const name of names) {
        \\    const mine = Object.getOwnPropertyDescriptor(window, name).get, its = Object.getOwnPropertyDescriptor(other, name).get;
        \\    if (window[name] !== mine.call(window) || window[name] !== mine.call(undefined) || window[name] !== (0, eval)(name)) bad.push(name + ' of the page');
        \\    if (other[name] !== its.call(other) || other[name] !== mine.call(other) || other[name] !== other.eval(name) || its.call(window) !== window[name]) bad.push(name + ' of a frame');
        \\    if (typeof window[name] !== (name === 'name' ? 'string' : 'number')) bad.push(name + "'s type");
        \\    for (const wrong of [{}, document, Object.create(window)]) if (throwsIn(TypeError, () => mine.call(wrong)) !== '') bad.push(name + ' of what is no window');
        \\  }
        \\  if (window.name !== 'outer' || other.name !== 'inner') bad.push('the names'); other.name = 'changed'; if (other.name !== 'changed' || window.name !== 'outer') bad.push('a changed name'); window.name = '';
        \\  // [Replaceable]: a page may have a variable of the name.
        \\  const get = Object.getOwnPropertyDescriptor(window, 'screenX'); screenX = 'mine'; if (screenX !== 'mine' || other.screenX === 'mine') bad.push('replaced'); Object.defineProperty(window, 'screenX', get); if (screenX !== screenLeft) bad.push('and back');
        \\  return bad.length === 0 ? 'ok' : [...new Set(bad)].slice(0, 5).join('; ');
        \\})()
    );
}
