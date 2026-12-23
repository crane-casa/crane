//! Lane bind621 (GitHub #829, #621): a URL that a page reads off an element, and the text that `toString()` gives, answered from what the
//! element and the document say, in one entry and with no binding entry (engines/v8 direct_members.zig).
//!
//! `script.src`, `link.href` and `form.action` of a reference that goes up a directory were parsed for each read, 4,600 to 5,600 instructions
//! where Chrome 160 takes 2,700 to 3,500; and `url.toString()`, which `new URL(path, url)` and every `${url}` call, went through the
//! generic callback although `url.href` did not.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const objects =
    \\document.head.append(Object.assign(document.createElement('base'), { href: 'https://example.test/a/b/c.html?q#top' }));
    \\const make = (name, given) => Object.assign(document.createElement(name), given);
    \\globalThis.script = make('script', { src: '../x.js?v=1' }); globalThis.link = make('link', { href: '../../css/x.css' }); globalThis.img = make('img', { longDesc: './x/y.html' });
    \\globalThis.form = make('form', { action: '../send?to=1' }); globalThis.anchor = make('a', { href: '../../../../x#y', className: 'a b' });
    \\globalThis.list = anchor.classList; globalThis.url = new URL('https://example.test/a/b'); 'ok'
;

const direct = [_][]const u8{
    "if (script.src === 'https://example.test/a/x.js?v=1') k++;",
    "if (link.href === 'https://example.test/css/x.css') k++;",
    "if (img.longDesc === 'https://example.test/a/b/x/y.html') k++;",
    "if (form.action === 'https://example.test/a/send?to=1') k++;",
    "if (anchor.href === 'https://example.test/x#y') k++;",
    "if (url.toString() === 'https://example.test/a/b') k++;",
    "if (`${url}` === 'https://example.test/a/b') k++;",
    "if (anchor.toString() === 'https://example.test/x#y') k++;",
    "if ('' + list === 'a b') k++;",
};

test "a URL that goes up from the document's directory, a form's action and a stringifier's toString() are answered with no bracket" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    inline for (direct) |body| {
        errdefer std.debug.print("read: {s}\n", .{body});
        const before = try fixture.counter("direct_member_calls");
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(100, try fixture.counter("direct_member_calls") - before);
        try testing.expectEqual(0, try fixture.bindingEntries() - entries);
    }
}

test "what an action, a URL attribute and toString() say is what the standard has, whatever they are written as" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], is = (what, got, want) => { if (got !== want) bad.push(what + ': ' + got + ', not ' + want); };
        \\  const page = document.URL, given = {
        \\    '': 'https://example.test/a/b/c.html?q', '.': 'https://example.test/a/b/', '..': 'https://example.test/a/', '../': 'https://example.test/a/', './': 'https://example.test/a/b/', '../..': 'https://example.test/',
        \\    '../../../..': 'https://example.test/', '../x y': 'https://example.test/a/x%20y', '..//x': 'https://example.test/a//x', '../x:y': 'https://example.test/a/x:y', './x:y': 'https://example.test/a/b/x:y', 'x:y': 'x:y', '../%2e%2e/x': 'https://example.test/x',
        \\    '../x/../y': 'https://example.test/a/y', '..\\x': 'https://example.test/a/x', '../?r#s': 'https://example.test/a/?r#s', './#s': 'https://example.test/a/b/#s', ' ../x ': 'https://example.test/a/x', '../\u00e9': 'https://example.test/a/%C3%A9', '...': 'https://example.test/a/b/...',
        \\    '../.x': 'https://example.test/a/.x', '../...': 'https://example.test/a/...', '//other.test/../x': 'https://other.test/x', 'https://other.test:443/x': 'https://other.test/x', 'https://other.test:99999/x': 'https://other.test:99999/x',
        \\  };
        \\  for (const [text, want] of Object.entries(given)) {
        \\    form.setAttribute('action', text); is('action ' + text, form.action, text === '' ? page : want);
        \\    script.setAttribute('src', text); is('src ' + text, script.src, want); link.setAttribute('href', text); is('link ' + text, link.href, want);
        \\    anchor.setAttribute('href', text); is('href ' + text, anchor.href, want); is('toString ' + text, anchor.toString(), want); is('text ' + text, `${anchor}`, want);
        \\  }
        \\  form.removeAttribute('action'); is('no action', form.action, page); script.removeAttribute('src'); is('no src', script.src, ''); anchor.removeAttribute('href'); is('no href', anchor.toString(), '');
        \\  // A control of the name is the form's property, not its attribute's getter.
        \\  const input = document.createElement('input'); input.name = 'action'; form.append(input); is('named', form.action, input); input.remove(); is('named no more', form.action, page);
        \\  const nothing = (what, f) => { try { f(); bad.push(what + ' threw nothing'); } catch (e) { if (!(e instanceof TypeError)) bad.push(what + ': ' + e); } };
        \\  const { toString } = URL.prototype, action = Object.getOwnPropertyDescriptor(HTMLFormElement.prototype, 'action').get;
        \\  nothing('no receiver', () => toString.call(undefined)); nothing('another object', () => toString.call({})); nothing('the prototype', () => toString.call(URL.prototype)); nothing('a link', () => toString.call(anchor)); nothing('an element', () => action.call(anchor));
        \\  is('called', toString.call(url), 'https://example.test/a/b'); is('length', toString.length, 0); is('name', toString.name, 'toString'); url.pathname = '/c'; is('after a change', `${url}`, 'https://example.test/c');
        \\  class Mine extends URL { toString() { return 'mine ' + super.toString(); } } is('subclass', `${new Mine('https://example.test/')}`, 'mine https://example.test/'); is('as a base', new URL('/x', new URL('https://example.test/a')).href, 'https://example.test/x');
        \\  return bad.length ? bad.slice(0, 12).join('\n') : 'ok';
        \\})()
    );
}
