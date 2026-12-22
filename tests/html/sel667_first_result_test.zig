//! Lane sel667 round 6 (GitHub #689): a direct member - `querySelector(s)`, `firstChild`, `closest(s)` - whose answer is a
//! node script has not seen. The adapter gives the node its wrapper as the call's last step (engines/v8/direct_members.zig,
//! binding_plumbing.returnNewWrapper) by the conversion the generic callback's result goes through, so the member runs
//! once; it was run by the direct path and then again by the generic callback. These tests count that, and compare the
//! wrapper with the generic callback's: one object, in the node's own realm, upgraded or not as it stood.
//!
//! The generic callback is reached by an argument that is no String: `{ toString: () => s }`.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;

fn open() !Fixture {
    var fixture = try Fixture.start();
    errdefer fixture.stop();
    // `make(html)`: a new tree, none of whose nodes but its root has a wrapper.
    try fixture.expectOk(
        \\globalThis.make = (html) => { const root = doc.createElement('div'); root.innerHTML = html; return root; };
        \\globalThis.generic = (s) => ({ toString: () => s });
        \\'ok'
    );
    return fixture;
}

test "a member whose answer has no wrapper yet runs once" {
    if (!bind621_page.counts) return error.SkipZigTest;
    var fixture = try open();
    defer fixture.stop();
    try fixture.expectOk("globalThis.root = make('<p><i>x</i></p><b class=c><u></u></b><s></s>'); 'ok'");
    inline for (.{
        .{ "root.firstChild", "P" },
        .{ "root.lastChild", "S" },
        .{ "root.querySelector('i')", "I" },
        .{ "root.querySelector('.c > u')", "U" },
        // The one `u` has a wrapper now, and its parent has none.
        .{ "root.querySelector('u').closest('.c')", "B" },
    }, .{ 1, 1, 1, 1, 2 }) |member, calls| {
        const direct = try fixture.counter("direct_member_calls");
        const lean = try fixture.counter("lean_member_calls");
        try fixture.expectOk("globalThis.first = " ++ member[0] ++ "; 'ok'");
        errdefer std.debug.print("member: {s}\n", .{member[0]});
        try testing.expectEqual(@as(i64, calls), try fixture.counter("direct_member_calls") - direct);
        try testing.expectEqual(@as(i64, 0), try fixture.counter("lean_member_calls") - lean);
        // And it is the element, the same object from then on, by either way.
        try fixture.expectOk("first.nodeName === '" ++ member[1] ++ "' && first === " ++ member[0] ++ " && first === root.querySelector(generic(first.localName)) ? 'ok' : 'another object'");
    }
}

test "a first answer from another document's tree is made in that document's realm, as the generic callback's is" {
    var fixture = try open();
    defer fixture.stop();
    try fixture.expectOk(
        \\{
        \\  const frame = doc.createElement('iframe');
        \\  doc.body.append(frame);
        \\  const inner = frame.contentDocument, view = frame.contentWindow;
        \\  inner.body.innerHTML = '<i id=one></i><b id=two></b><p><u></u><s></s></p>';
        \\  const bad = [];
        \\  const own = (what, node, type) => {
        \\    if (Object.getPrototypeOf(node) !== view[type].prototype) bad.push(what + ' is not of its realm');
        \\    if (node instanceof window[type]) bad.push(what + ' is of the caller\'s');
        \\  };
        \\  // Both functions are this realm's: the direct path's answer, and the generic callback's.
        \\  const query = Document.prototype.querySelector;
        \\  own('direct', query.call(inner, '#one'), 'HTMLElement');
        \\  own('generic', query.call(inner, generic('#two')), 'HTMLElement');
        \\  if (query.call(inner, '#one') !== view.Document.prototype.querySelector.call(inner, generic('#one'))) bad.push('#one is two objects');
        \\  if (query.call(inner, '#two') !== inner.querySelector('#two')) bad.push('#two is two objects');
        \\  const get = Object.getOwnPropertyDescriptor(Node.prototype, 'firstChild').get;
        \\  const p = query.call(inner, 'p');
        \\  own('p', p, 'HTMLParagraphElement');
        \\  own('firstChild', get.call(p), 'HTMLElement');
        \\  // A document with no window: the realm that parsed it.
        \\  const parsed = new view.DOMParser().parseFromString('<i></i><b></b>', 'text/html');
        \\  own('parsed, direct', query.call(parsed, 'i'), 'HTMLElement');
        \\  own('parsed, generic', query.call(parsed, generic('b')), 'HTMLElement');
        \\  // A tree this document adopted: its unseen nodes come with it.
        \\  const moved = inner.createElement('div');
        \\  moved.innerHTML = '<i></i><b></b>';
        \\  doc.adoptNode(moved);
        \\  const direct = query.call(doc, 'none') ?? moved.querySelector('i'), other = moved.querySelector(generic('b'));
        \\  if (Object.getPrototypeOf(direct) !== Object.getPrototypeOf(other)) bad.push('adopted nodes differ');
        \\  frame.remove();
        \\  bad.length ? bad.join('; ') : 'ok'
        \\}
    );
}

test "a first answer that is a custom element not upgraded yet is that element, and is upgraded when it was going to be" {
    var fixture = try open();
    defer fixture.stop();
    // Parsed out of the document, so defining the name upgrades none of them (HTML 4.13.3: a connected element's).
    try fixture.expectOk(
        \\globalThis.log = [];
        \\globalThis.root = make('<x-first></x-first><x-second></x-second><x-third></x-third>');
        \\const define = (name) => customElements.define(name, class extends HTMLElement {
        \\  constructor() { super(); log.push('constructor ' + this.localName); }
        \\  connectedCallback() { log.push('connected ' + this.localName); }
        \\});
        \\define('x-first'); define('x-second'); define('x-third');
        \\const bad = [];
        \\const first = root.querySelector('x-first'), second = root.querySelector(generic('x-second'));
        \\for (const e of [first, second]) {
        \\  if (Object.getPrototypeOf(e) !== HTMLElement.prototype) bad.push(e.localName + ' is not a plain HTMLElement');
        \\  if (e.matches(':defined')) bad.push(e.localName + ' is defined');
        \\}
        \\if (log.length) bad.push('ran: ' + log);
        \\doc.body.append(root);
        \\const want = ['x-first', 'x-second', 'x-third'].flatMap((n) => ['constructor ' + n, 'connected ' + n]).join();
        \\if (log.join() !== want) bad.push('after the insertion: ' + log);
        \\if (first !== root.querySelector('x-first') || second !== root.querySelector('x-second')) bad.push('another object');
        \\for (const e of [first, second, root.querySelector('x-third')]) if (!(e instanceof customElements.get(e.localName))) bad.push(e.localName + ' was not upgraded');
        \\bad.length ? bad.join('; ') : 'ok'
    );
    // Connected, and defined while no wrapper stands: upgraded by the definition, before any read.
    try fixture.expectOk(
        \\{
        \\  log.length = 0;
        \\  const holder = make('<x-late></x-late>');
        \\  doc.body.append(holder);
        \\  customElements.define('x-late', class extends HTMLElement { constructor() { super(); log.push('late'); } });
        \\  const late = holder.querySelector('x-late');
        \\  log.join() === 'late' && late instanceof customElements.get('x-late') && late === holder.querySelector(generic('x-late')) ? 'ok' : 'late: ' + log
        \\}
    );
}

test "a call that throws between two queries leaves nothing of either behind" {
    var fixture = try open();
    defer fixture.stop();
    try fixture.expectOk(
        \\{
        \\  const root = make('<input type=checkbox class=a><input type=checkbox class=b>'), bad = [];
        \\  const s = ':checked', throwing = { toString() { throw new RangeError('no text'); } };
        \\  if (root.querySelector(s) !== null) bad.push('none is checked');
        \\  root.querySelector('.a').checked = true;
        \\  // The answer has a wrapper; then the call that throws; then the state changes, and no node does.
        \\  if (root.querySelector(s)?.className !== 'a') bad.push('a is');
        \\  try { root.querySelector(throwing); bad.push('no throw'); } catch (e) { if (!(e instanceof RangeError)) bad.push('threw ' + e); }
        \\  try { root.querySelector('['); bad.push('no SyntaxError'); } catch (e) { if (e.name !== 'SyntaxError') bad.push('threw ' + e); }
        \\  root.firstChild.checked = false;
        \\  if (root.querySelector(generic(s)) !== null) bad.push('none is again');
        \\  root.lastChild.checked = true;
        \\  if (root.querySelector(generic(s))?.className !== 'b' || root.querySelector(s)?.className !== 'b') bad.push('b is');
        \\  // The same with an answer that had no wrapper before the throw.
        \\  const other = make('<option class=c></option><option class=d></option>');
        \\  const seen = other.querySelector('option');
        \\  try { other.querySelector(throwing); } catch {}
        \\  seen.remove();
        \\  if (other.querySelector(generic('option'))?.className !== 'd') bad.push('d is first');
        \\  bad.length ? bad.join('; ') : 'ok'
        \\}
    );
}

test "ten thousand first answers, with collections between them, leak nothing and are each their own node" {
    var fixture = try open();
    defer fixture.stop();
    // The page's allocator is the leak-checking one: `stop` fails on a node or a record left behind.
    for (0..20) |round| {
        try fixture.expectOk(
            \\{
            \\  let wrong = 0;
            \\  for (let i = 0; i < 100; i++) {
            \\    const root = make('<p class=a><i class=b></i></p><p class=c>x</p><s></s>');
            \\    if (root.querySelector('.b').className !== 'b') wrong++;
            \\    if (root.firstChild.className !== 'a') wrong++;
            \\    if (root.querySelector('p.c').firstChild.data !== 'x') wrong++;
            \\    if (root.lastChild.previousSibling.className !== 'c') wrong++;
            \\    // One of them outlives its tree's root.
            \\    if (i % 10 === 0) (globalThis.outlive ??= []).push(root.querySelector('s'));
            \\  }
            \\  for (const node of outlive) if (node.localName !== 's' || node.parentNode.childNodes.length !== 3) wrong++;
            \\  wrong ? wrong + ' wrong' : 'ok'
            \\}
        );
        if (round % 4 == 3) {
            try fixture.collect();
            try fixture.expectOk("outlive.length = 0; 'ok'");
        }
    }
    try fixture.collect();
}
