//! Lane bind621 (GitHub #621): a URL an attribute reflects - `a.href`, `img.src`, `script.src`, `link.href` - is answered from the
//! attribute's text and the document's base URL by the binding itself where both are written as the URL serializer writes them
//! (dom.plain_urls), as nearly every URL of a page is.
//!
//! An `img.src` was 16,300 instructions: the text parsed against the base and the record serialized again, to give the text back.
//!
//! - such a read is answered once, outside the DOM-algorithm bracket, and any other text is the generic callback's;
//! - either way the answer is the parser's: rules in the page's own script, checked in Chrome 160 too, and a Debug build compares each
//!   direct answer with the parser's.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const objects =
    \\globalThis.of = (name, attribute, value) => { const e = document.createElement(name); if (value !== undefined) e.setAttribute(attribute, value); return e; };
    \\globalThis.whole = of('a', 'href', 'https://example.test/a/b?c=d#e'); globalThis.rooted = of('a', 'href', '/a/b?c'); globalThis.near = of('a', 'href', 'b/c.html'); globalThis.part = of('a', 'href', '#part'); globalThis.asked = of('a', 'href', '?q=1');
    \\globalThis.bare = of('a', 'href'); globalThis.image = of('img', 'src', '/pic.png'); globalThis.bareImage = of('img', 'src'); globalThis.sheet = of('link', 'href', 'style.css'); globalThis.framed = of('iframe', 'src', 'https://example.test/');
    \\globalThis.code = of('script', 'src', '/app.js'); globalThis.region = of('area', 'href', '/map'); globalThis.odd = of('a', 'href', 'HTTP://Example.TEST/x y'); globalThis.up = of('img', 'src', '../up.png'); 'ok'
;

test "a URL that is written as the serializer writes it is answered once, outside the DOM-algorithm bracket" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    inline for (.{
        "if (whole.href === 'https://example.test/a/b?c=d#e') k++;",
        "if (rooted.href === 'http://bind621.test/a/b?c') k++;",
        "if (near.href === 'http://bind621.test/b/c.html') k++;",
        "if (part.href === 'http://bind621.test/page.html#part') k++;",
        "if (asked.href === 'http://bind621.test/page.html?q=1') k++;",
        "if (bare.href === '') k++;",
        "if (image.src === 'http://bind621.test/pic.png') k++;",
        "if (bareImage.src === '') k++;",
        "if (sheet.href === 'http://bind621.test/style.css') k++;",
        "if (framed.src === 'https://example.test/') k++;",
        "if (code.src === 'http://bind621.test/app.js') k++;",
        "if (region.href === 'http://bind621.test/map') k++;",
        "if (up.src === 'http://bind621.test/up.png') k++;",
    }) |body| {
        errdefer std.debug.print("read: {s}\n", .{body});
        const direct = try fixture.counter("direct_member_calls");
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(direct + 100, try fixture.counter("direct_member_calls"));
        try testing.expectEqual(entries, try fixture.bindingEntries());
    }
    inline for (.{"if (odd.href === 'http://example.test/x%20y') k++;"}) |body| {
        errdefer std.debug.print("read: {s}\n", .{body});
        const direct = try fixture.counter("direct_member_calls");
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(direct, try fixture.counter("direct_member_calls"));
    }
}

test "a reflected URL is its attribute's value parsed against the document's base URL" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(objects);
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], values = ['', ' ', 'a', './a', '../a', '/a/../b', '/a/./b', 'a/b/', '?', '#', '?a#b', '#a b', '?a b', '//other.test', '//other.test/x', 'http:a', 'https://u:p@h.test:444/p', 'http://h.test:80/', 'https://h.test:443/', 'HTTPS://H.test/A', 'http://1.2.3.4/', 'http://0x7f.1/', 'http://[::1]/',
        \\    'http://h.test', 'http://h.test?q', 'http://h.test#f', 'http://', 'http://h test/', 'http://h.test/%zz', 'http://h.test/\u00e9?\u00e9#\u00e9', 'http://\u00e9.test/', 'http://h.test/a|b', 'http://h.test/a"b', "http://h.test/?a'b", 'http://h.test/{a}', 'http://h.test/a\\b', '\\a', 'a\\b', 'mailto:a@b', 'data:text/plain,a b', 'javascript:void 0', 'blob:x', 'about:blank', 'ftp://h.test/x',
        \\    'a:b', '1:2', ' /lead', '/trail ', '/ta\tb', '/li\nne', '/a%20b', '/a%2e%2e/b', '/%2e', '/a;b=c', '/a,b', '/~u', '/a:b', '/@v', '/a/b/../../../c', '..', '.', './', '/..', 'http://h.test/..', 'http://h.test/.', 'https://h.test/a?b?c#d#e', 'https://h.test/?', 'https://h.test/#', 'https://h.test:/', 'https://h.test:99999/', 'https://h.test./', 'x'.repeat(2000), 'https://' + 'a'.repeat(70) + '.test/'];
        \\  const wants = (value) => { try { return new URL(value, document.baseURI).href; } catch (error) { return value; } };
        \\  const elements = [['a', 'href', 'href'], ['area', 'href', 'href'], ['img', 'src', 'src'], ['link', 'href', 'href'], ['script', 'src', 'src'], ['iframe', 'src', 'src'], ['input', 'src', 'src'], ['source', 'src', 'src'], ['embed', 'src', 'src'], ['video', 'poster', 'poster'], ['object', 'data', 'data'], ['track', 'src', 'src'], ['audio', 'src', 'src'], ['blockquote', 'cite', 'cite']];
        \\  const check = (what) => { for (const [name, attribute, member] of elements) { const e = document.createElement(name); if (e[member] !== '') bad.push(what + ' ' + name + ' without: ' + e[member]);
        \\    for (const value of values) { e.setAttribute(attribute, value); const got = e[member], again = e[member], want = value === '' && name !== 'a' && name !== 'area' ? '' : wants(value); if (got !== again || (got !== want && !(value === '' && got === wants('')))) bad.push(what + ' ' + name + ' ' + JSON.stringify(value.slice(0, 40)) + ': ' + got.slice(0, 60)); } } };
        \\  check('the page');
        \\  const base = document.createElement('base'); document.head.prepend(base);
        \\  for (const href of ['https://base.test/dir/file?q#f', 'https://base.test', '/only/a/path/', 'https://base.test/a%20b/c', 'https://base.test:8443/x/y']) { base.setAttribute('href', href); check('base ' + href); }
        \\  base.setAttribute('href', 'data:,x'); check('a base that is none'); base.remove(); check('no base again');
        \\  history.replaceState(null, '', '#frag'); check('a page with a fragment'); history.replaceState(null, '', '?query'); check('a page with a query');
        \\  return bad.length === 0 ? 'ok' : bad.length + ': ' + bad.slice(0, 6).join('; ');
        \\})()
    );
}
