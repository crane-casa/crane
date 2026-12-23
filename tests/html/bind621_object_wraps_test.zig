//! Lane bind621 (GitHub #621): what a page asks a document or its window to make - a range, a text, a comment, a fragment, a media
//! query list - is made by a direct member, whose last step is the object's wrapper (engines/v8 direct_members.zig tryAnswerNew).
//!
//! - no such object is wrapped the long way once its realm has made one of its interface (engines/v8 plain_object_wrap.zig), in a
//!   page an automation tool has a world of its own in too;
//! - the object is the one the generic callback makes: its interface's prototype in the realm of what was asked, its class string,
//!   one object at every read, kept with what script gave it for as long as script can tell;
//! - a call that asks for anything more is the generic callback's.
const std = @import("std");
const testing = std.testing;
const isolated_worlds = @import("browser").isolated_worlds;
const Fixture = @import("bind621_page.zig").Fixture;
const counts = @import("bind621_page.zig").counts;
const loopOf = @import("bind621_page.zig").loopOf;

const makers = [_][]const u8{
    "doc.createRange()",
    "doc.createNodeIterator(el)",
    "doc.createTreeWalker(el)",
    "el.querySelectorAll('span')",
    "doc.createElement('p').childNodes",
    "doc.createElement('p').attributes",
    "doc.createElement('p').classList",
    "doc.createElement('p').dataset",
    "el.cloneNode(true).children",
    "matchMedia('(min-width: 1px)')",
    "el.getBoundingClientRect()",
    "new AbortController().signal",
    "new URL('http://a.test/?b=c').searchParams",
};

test "an object of an interface seen before gets its wrapper in one entry into V8" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    inline for (makers) |make| {
        errdefer std.debug.print("object: {s}\n", .{make});
        try fixture.expectOk(make ++ "; 'ok'");
        // The long way: a strong handle on an object made from the interface's template.
        const before = try fixture.counter("object_globals_from.ObjectTemplate_NewInstance");
        try fixture.expectOk("(() => { let k = 0; for (let i = 0; i < 50; i++) if (" ++ make ++ ") k++; return k === 50 ? 'ok' : 'k=' + k; })()");
        try testing.expectEqual(before, try fixture.counter("object_globals_from.ObjectTemplate_NewInstance"));
    }
}

test "such an object is its interface's, one at every read, and lives as long as script can tell" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    inline for (makers) |make| {
        errdefer std.debug.print("object: {s}\n", .{make});
        try fixture.expectOk("globalThis.made = () => " ++ make ++ "; globalThis.first = made(); globalThis.second = made(); 'ok'");
        try fixture.expectOk(
            \\(() => {
            \\  const type = first[Symbol.toStringTag], bad = [];
            \\  if (first === second) bad.push('one object');
            \\  if (Object.getPrototypeOf(second) !== Object.getPrototypeOf(first) || Object.getPrototypeOf(second) !== globalThis[type]?.prototype) bad.push('the prototype of ' + type);
            \\  if (String(second) !== String(first) && type !== 'DOMTokenList') bad.push('its string');
            \\  if (Object.getOwnPropertyNames(second).length !== Object.getOwnPropertyNames(first).length) bad.push('its own properties');
            \\  // By a Symbol: a string is a name of its own to a DOMStringMap.
            \\  globalThis.mine ??= Symbol('mine');
            \\  second[mine] = { kept: 1 };
            \\  return bad.length === 0 ? 'ok' : bad.join('; ');
            \\})()
        );
        try fixture.collect();
        try fixture.expectOk("second[mine].kept === 1 && !(mine in first) && !(mine in made()) ? 'ok' : 'lost'");
    }
    // One object at every read, whichever way it is reached.
    try fixture.expectOk(
        \\(() => {
        \\  for (let i = 0; i < 40; i++) {
        \\    const p = doc.createElement('p'), list = p.childNodes, controller = new AbortController();
        \\    if (list !== p.childNodes || p.attributes !== p.attributes || controller.signal !== controller.signal) return 'two objects in round ' + i;
        \\  }
        \\  return 'ok';
        \\})()
    );
}

test "a frame's objects are wrapped in the frame, and end with it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const frame = doc.body.appendChild(doc.createElement('iframe')), inner = frame.contentDocument, kept = [];
        \\  for (let i = 0; i < 20; i++) {
        \\    const range = inner.createRange(), list = inner.querySelectorAll('html');
        \\    if (!(range instanceof frame.contentWindow.Range) || range instanceof Range) return 'a range of the wrong realm';
        \\    if (!(list instanceof frame.contentWindow.NodeList)) return 'a list of the wrong realm';
        \\    kept.push(range, list);
        \\  }
        \\  globalThis.kept = kept; frame.remove();
        \\  for (let i = 0; i < 5; i++) { const range = inner.createRange(); if (range === kept[0]) return 'an old one'; }
        \\  return kept[0].startOffset === 0 && kept[1].length === 1 ? 'ok' : 'lost';
        \\})()
    );
    try fixture.collect();
    try fixture.expectOk("kept.length === 40 && kept[38].collapsed && kept[39].length === 1 ? 'ok' : 'lost'");
}

test "an object whose wrapper something waits for is given it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // The reason of a signal aborted before script ever saw the signal, and a timer's signal, which its task keeps.
    try fixture.expectOk(
        \\(() => {
        \\  AbortSignal.abort('first').reason; const seen = [];
        \\  for (let i = 0; i < 20; i++) { const reason = { i }, controller = new AbortController(); controller.abort(reason); seen.push(controller.signal.reason === reason && controller.signal.aborted); }
        \\  globalThis.any = AbortSignal.any([AbortSignal.timeout(1e6), new AbortController().signal]); any.mine = 'kept'; globalThis.any = undefined;
        \\  return seen.every(Boolean) ? 'ok' : 'a reason was lost';
        \\})()
    );
    try fixture.collect();
    try fixture.expectOk("AbortSignal.timeout(1e6).aborted === false ? 'ok' : 'aborted'");
}

test "a page with an isolated world wraps its own objects as fast, and one both worlds have lives while one of them has it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    const world = try isolated_worlds.createIsolatedWorld(try fixture.realm(), fixture.page, "__bind621_wraps__", false);
    try Fixture.expectOkIn(world, "globalThis.held = []; 'ok'");
    try fixture.expectOk("doc.createRange(); el.querySelectorAll('b'); 'ok'");
    if (counts) {
        const before = try fixture.counter("object_globals_from.ObjectTemplate_NewInstance");
        try fixture.expectOk("(() => { for (let i = 0; i < 50; i++) { doc.createRange(); el.querySelectorAll('b'); } return 'ok'; })()");
        try testing.expectEqual(before, try fixture.counter("object_globals_from.ObjectTemplate_NewInstance"));
    }
    // A list of a node no script of the page has: first the page sees it, then the world; and the other way about.
    try fixture.expectOk("doc.body.append(Object.assign(doc.createElement('p'), { id: 'first' }), Object.assign(doc.createElement('p'), { id: 'second' })); doc.getElementById('first').childNodes.mark = 'page first'; 'ok'");
    try Fixture.expectOkIn(world, "held.push(document.getElementById('first').childNodes, document.getElementById('second').childNodes); held[0].mark === undefined && held[1].mark === undefined ? 'ok' : 'one wrapper in two worlds'");
    try fixture.expectOk("doc.getElementById('second').childNodes.mark = 'world first'; 'ok'");
    try fixture.collect();
    try fixture.expectOk("doc.getElementById('first').childNodes.mark === 'page first' && doc.getElementById('second').childNodes.mark === 'world first' ? 'ok' : 'lost'");
    try Fixture.expectOkIn(world, "held[0] === document.getElementById('first').childNodes && held[1] === document.getElementById('second').childNodes ? 'ok' : 'the world lost its own'");
}

test "a document and its window make a range, a text, a comment, a fragment and a query list directly, in their own realm" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.frame = doc.body.appendChild(doc.createElement('iframe')); globalThis.W = frame.contentWindow; globalThis.other = frame.contentDocument;
        \\globalThis.create = (name) => Document.prototype[name]; globalThis.range = create('createRange'); globalThis.ask = window.matchMedia;
        \\for (const d of [doc, other]) { d.createRange(); d.createTextNode('t'); d.createComment('c'); d.createDocumentFragment(); } matchMedia('(min-width: 1px)'); 'ok'
    );
    if (counts) {
        inline for (.{
            "if (doc.createRange()) k++;",          "if (other.createRange()) k++;",           "if (range.call(doc)) k++;",
            "if (doc.createTextNode('a')) k++;",    "if (doc.createTextNode('')) k++;",        "if (other.createComment('b')) k++;",
            "if (doc.createComment('b')) k++;",     "if (doc.createDocumentFragment()) k++;",  "if (matchMedia('(min-width: 1px)')) k++;",
            "if (window.matchMedia('print')) k++;", "if (doc.createTextNode('\\u0416')) k++;",
        }) |body| {
            errdefer std.debug.print("call: {s}\n", .{body});
            const before = try fixture.counter("direct_member_calls");
            try fixture.expectOk(comptime loopOf(body));
            try testing.expectEqual(@as(i64, 100), try fixture.counter("direct_member_calls") - before);
        }
        // One more argument than it takes, one to convert, a text the binding does not keep, and an object of another realm than
        // the function's.
        inline for (.{
            "if (doc.createRange(1)) k++;",         "if (range.call(other)) k++;",       "if (doc.createTextNode(5)) k++;",
            "if (doc.createTextNode('a', 1)) k++;", "if (doc.createComment(null)) k++;", "if (doc.createTextNode('long '.repeat(60))) k++;",
            "if (matchMedia('print', 1)) k++;",     "if (ask.call(W, 'print')) k++;",
        }) |body| {
            errdefer std.debug.print("call: {s}\n", .{body});
            const before = try fixture.counter("direct_member_calls");
            try fixture.expectOk(comptime loopOf(body));
            try testing.expectEqual(before, try fixture.counter("direct_member_calls"));
        }
    }
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], is = (what, yes) => { if (!yes) bad.push(what); };
        \\  const throws = (type, make) => { try { make(); } catch (e) { return e instanceof type; } return false; };
        \\  for (let i = 0; i < 4; i++) {
        \\    const mine = doc.createRange(), theirs = range.call(other), direct = other.createRange();
        \\    is('a range of this realm', mine instanceof Range && Object.getPrototypeOf(mine) === Range.prototype && mine.startContainer === doc && mine.endOffset === 0 && mine.collapsed);
        \\    is('a range of the frame', theirs instanceof W.Range && direct instanceof W.Range && !(theirs instanceof Range) && theirs.startContainer === other && direct.endContainer === other);
        \\    is('ranges that live', (() => { const list = doc.createElement('ul'); list.innerHTML = '<li><li><li>'; mine.setStart(list, 1); mine.setEnd(list, 3); list.firstChild.remove(); return mine.startOffset === 0 && mine.endOffset === 2; })());
        \\    is('a list of this realm', matchMedia('print') instanceof MediaQueryList && ask.call(undefined, 'print') instanceof MediaQueryList && !(ask.call(W, 'print') instanceof MediaQueryList));
        \\    for (const [name, type, node] of [['createTextNode', Text, 3], ['createComment', Comment, 8], ['createDocumentFragment', DocumentFragment, 11]]) {
        \\      const text = name === 'createDocumentFragment' ? null : 'x' + i, made = doc[name](text), there = other[name](text);
        \\      is(name, made instanceof type && Object.getPrototypeOf(made) === type.prototype && made.nodeType === node && made.nodeValue === text && made.ownerDocument === doc && made.parentNode === null && !made.isConnected);
        \\      is(name + ' of the frame', !(there instanceof type) && there instanceof W[type.name] && there.ownerDocument === other && create(name).call(other, text) instanceof W[type.name]);
        \\      made.mark = i; const holder = doc.createElement('p'); if (node !== 11) { holder.append(made); is(name + ' in a tree', holder.firstChild === made && holder.firstChild.mark === i && holder.childNodes.length === 1); }
        \\      is(name + ' of a stranger', throws(TypeError, () => create(name).call({}, 'a')) && throws(TypeError, () => create(name).call(el, 'a')) && throws(TypeError, () => create(name)('a')));
        \\    }
        \\    is('strangers', throws(TypeError, () => range.call({})) && throws(TypeError, () => range()) && throws(TypeError, () => ask.call({}, 'print')) && throws(TypeError, () => matchMedia()) && throws(TypeError, () => doc.createTextNode()));
        \\    is('what script converts', matchMedia({ toString() { return 'print'; } }).media === 'print' && matchMedia(null).media === 'null' && doc.createTextNode(null).data === 'null' && doc.createComment({ toString() { return 'said'; } }).data === 'said' && doc.createTextNode('\u0416\u{1f600}').length === 3);
        \\    const long = 'long'.repeat(400); is('a long text', doc.createTextNode(long).data === long && matchMedia('(min-width: 1px) and (max-width: 200000px)').matches);
        \\  }
        \\  return bad.length === 0 ? 'ok' : bad.join('; ');
        \\})()
    );
    try fixture.expectOk("frame.remove(); (() => { const r = range.call(other), t = other.createTextNode('left'); return r.startContainer === other && t.data === 'left' && t.ownerDocument === other && doc.createRange() instanceof Range ? 'ok' : 'a frame that is gone'; })()");
    try fixture.collect();
    try fixture.expectOk("(() => { for (let i = 0; i < 20; i++) if (doc.createRange().startContainer !== doc || doc.createTextNode('n' + i).data !== 'n' + i || !matchMedia('(min-width: 1px)').matches) return 'after a collection'; return 'ok'; })()");
}
