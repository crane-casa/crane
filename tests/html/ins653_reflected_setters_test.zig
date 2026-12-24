//! ins653 (GitHub #963): `a.rel`, `a.download`, `area.alt`, `script.type` and their likes are written by the generated interface's reflection (HTML 2.6.1
//! "set the content attribute"), as every [Reflect] attribute that no impl has a setter of its own for: the direct path's, where nobody is told of the change.
//! Each had a setter by hand that did the same thing the generic way: `a.rel = 'noopener'` took 2,319 instructions, `a.target = '_blank'` 722.
//!
//! - Each of them is a direct write, and leaves the attribute that `setAttribute` leaves.
//! - Whoever is told of a change is told of these: a customized built-in element's class, before the next statement runs, and an observer.
//! - What an `a` and an `area` have beside them stays theirs: `text`, `referrerPolicy`, `relList` and the members of their URL.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const loopOf = bind621_page.loopOf;

/// The tag, the member and its content attribute, and whether that is a boolean.
const reflected = [_]struct { []const u8, []const u8, []const u8, bool }{
    .{ "a", "rel", "rel", false },                  .{ "a", "download", "download", false },    .{ "a", "ping", "ping", false },
    .{ "a", "coords", "coords", false },            .{ "a", "charset", "charset", false },      .{ "a", "rev", "rev", false },
    .{ "a", "shape", "shape", false },              .{ "area", "alt", "alt", false },           .{ "area", "coords", "coords", false },
    .{ "area", "shape", "shape", false },           .{ "area", "download", "download", false }, .{ "area", "ping", "ping", false },
    .{ "area", "rel", "rel", false },               .{ "area", "noHref", "nohref", true },      .{ "script", "type", "type", false },
    .{ "script", "integrity", "integrity", false }, .{ "script", "charset", "charset", false }, .{ "script", "event", "event", false },
    .{ "script", "htmlFor", "for", false },         .{ "script", "defer", "defer", true },      .{ "script", "noModule", "nomodule", true },
};

test "each of them is a direct write" {
    if (!bind621_page.counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    var failed = false;
    inline for (reflected) |one| {
        try fixture.expectOk("globalThis.e = doc.createElement('" ++ one[0] ++ "'); 'ok'");
        const before = try fixture.counter("direct_writes");
        try fixture.expectOk(comptime loopOf(if (one[3])
            "e." ++ one[1] ++ " = !(i & 1); if (e." ++ one[1] ++ " === !(i & 1) && e.hasAttribute('" ++ one[2] ++ "') === !(i & 1)) k++;"
        else
            "e." ++ one[1] ++ " = 'v' + i; if (e." ++ one[1] ++ " === 'v' + i && e.getAttribute('" ++ one[2] ++ "') === 'v' + i) k++;"));
        const made = try fixture.counter("direct_writes") - before;
        if (made != 100) {
            std.debug.print("{d} direct writes for 100: {s}.{s}\n", .{ made, one[0], one[1] });
            failed = true;
        }
    }
    try testing.expect(!failed);
}

const members = blk: {
    var text: []const u8 = "globalThis.members = [";
    for (reflected ++ .{.{ "a", "name", "name", false }}) |one| text = text ++ "['" ++ one[0] ++ "', '" ++ one[1] ++ "', '" ++ one[2] ++ "', " ++ (if (one[3]) "true" else "false") ++ "], ";
    break :blk text ++ "]; 'ok'";
};

test "a class and an observer are told of each, the class before the next statement" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(members);
    try fixture.expectOk(
        \\(() => {
        \\  const wrong = [], made = {};
        \\  for (const [tag, base] of [['a', HTMLAnchorElement], ['area', HTMLAreaElement], ['script', HTMLScriptElement]]) {
        \\    const name = 'told-' + tag, told = [];
        \\    customElements.define(name, class extends base { static observedAttributes = members.filter((m) => m[0] === tag).map((m) => m[2]); attributeChangedCallback(...given) { told.push(given.slice(0, 3).join()); } }, { extends: tag });
        \\    made[tag] = { e: document.createElement(tag, { is: name }), plain: document.createElement(tag), told };
        \\  }
        \\  for (const [tag, member, attribute, flag] of members) for (const e of [made[tag].e, made[tag].plain]) {
        \\    const { told } = made[tag], watch = new MutationObserver(() => {}); watch.observe(e, { attributes: true, attributeOldValue: true });
        \\    told.length = 0;
        \\    const heard = [];
        \\    for (const value of flag ? [true, true, false] : ['one', 'two', '']) { e[member] = value; heard.push(told.splice(0).join('&')); }
        \\    const records = watch.takeRecords().map((r) => [r.type, r.attributeName, r.attributeNamespace, r.oldValue, r.target === e].join()).join(' ');
        \\    const wanted = flag ? [`${attribute},,`, `${attribute},,`, `${attribute},,`] : [`${attribute},,one`, `${attribute},one,two`, `${attribute},two,`];
        \\    const recorded = (flag ? [null, '', ''] : [null, 'one', 'two']).map((old) => ['attributes', attribute, null, old, true].join()).join(' ');
        \\    if (e === made[tag].e && heard.join(' ') !== wanted.join(' ')) wrong.push(`${tag}.${member}: the class heard [${heard.join(' ')}], not [${wanted.join(' ')}]`);
        \\    if (records !== recorded) wrong.push(`${tag}.${member}: recorded [${records}], not [${recorded}]`);
        \\    if (e.hasAttribute(attribute) === flag) wrong.push(`${tag}.${member}: left ${e.outerHTML}`);
        \\  }
        \\  return wrong.length ? wrong.slice(0, 8).join('\n') : 'ok';
        \\})()
    );
}

test "what an a and an area have of their own stays theirs" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const wrong = [], is = (what, got, wanted) => { if (got !== wanted) wrong.push(`${what}: [${got}], not [${wanted}]`); };
        \\  const a = document.createElement('a'); a.innerHTML = '<b>x</b>y';
        \\  is('text', a.text, 'xy'); a.text = 'only <text>'; is('text written', [a.text, a.childNodes.length, a.innerHTML].join(), 'only <text>,1,only &lt;text&gt;'); is('no attribute', a.hasAttribute('text'), false);
        \\  for (const tag of ['a', 'area']) {
        \\    const e = document.createElement(tag), url = () => [e.href, e.origin, e.protocol, e.username, e.password, e.host, e.hostname, e.port, e.pathname, e.search, e.hash].join(' ');
        \\    is(tag + ' with none', [e.href, e.protocol, e.host, e.pathname].join(), ',:,,');
        \\    e.href = 'https://me:pw@example.com:81/a/b?c=d#e'; is(tag, url(), 'https://me:pw@example.com:81/a/b?c=d#e https://example.com:81 https: me pw example.com:81 example.com 81 /a/b ?c=d #e'); is(tag + ' as text', String(e), e.href);
        \\    Object.assign(e, { protocol: 'http:', username: 'you', password: '', host: 'other.test:90', pathname: '/x y', search: '?q', hash: 'z' });
        \\    is(tag + ' written', url(), 'http://you@other.test:90/x%20y?q#z http://other.test:90 http: you  other.test:90 other.test 90 /x%20y ?q #z'); is(tag + ' its attribute', e.getAttribute('href'), e.href);
        \\    e.hostname = 'third.test'; e.port = '7'; is(tag + ' its host', e.host, 'third.test:7');
        \\    e.rel = 'a b'; is(tag + ' relList', [e.relList.length, e.relList.contains('b'), e.relList.value].join(), '2,true,a b'); e.relList.add('c'); is(tag + ' rel', e.rel, 'a b c'); e.relList = 'd'; is(tag + ' rel by its list', e.rel + e.getAttribute('rel'), 'dd');
        \\    e.referrerPolicy = 'ORIGIN'; is(tag + ' referrerPolicy', e.referrerPolicy + e.getAttribute('referrerpolicy'), 'originORIGIN'); e.referrerPolicy = 'nonsense'; is(tag + ' no referrerPolicy', e.referrerPolicy, '');
        \\    e.ping = '\ud800'; is(tag + ' a lone surrogate', e.ping + e.getAttribute('ping'), '\ufffd\ufffd'); e.download = null; is(tag + ' null', e.download, 'null');
        \\    for (const member of ['origin', 'relList']) is(`${tag} ${member} has ${member === 'origin' ? 'no' : 'a'} setter`, typeof Object.getOwnPropertyDescriptor(e.constructor.prototype, member).set, member === 'origin' ? 'undefined' : 'function');
        \\  }
        \\  return wrong.length ? wrong.join('\n') : 'ok';
        \\})()
    );
}
