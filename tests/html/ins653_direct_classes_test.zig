//! Lane ins653 (GitHub #653, #856): `classList.add` and `remove` with one String to eight, `toggle` and `replace`, of an element
//! whose class nobody is told of, are answered by the binding's direct path (engines/v8 direct_members.zig; the list is
//! codegen's): the tokens are compared by their numbers, and the new value goes the way `className` does.
//!
//! The first test counts that the direct path engaged, once a call and outside the DOM-algorithm bracket, the second that
//! it did not where the standard throws, an argument needs a conversion, the list is another attribute's or somebody is to
//! be told. The last compares: thousands of changes on two documents, one of which never takes the direct path.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

/// Statements with one or more direct writes, how many, and what the page reads of them.
const Direct = struct { []const u8, i64 };

const direct_changes = [_]Direct{
    .{ "list.add('on'); if (el.className === 'x on' && list.length === 2 && list.contains('on')) k++; list.remove('on'); if (el.className !== 'x' || list.length !== 1) k--;", 2 },
    // To an element that has no class, and from one that has one alone: the attribute stays, empty.
    .{ "const n = made[i]; n.classList.add('on'); if (n.getAttribute('class') === 'on') k++; n.classList.remove('on'); if (n.getAttribute('class') !== '') k--;", 2 },
    // "If get an attribute ... returns null and set's token set is empty, then return."
    .{ "const n = doc.createElement('i'); n.classList.remove('on'); if (!n.hasAttribute('class')) k++;", 1 },
    // One that is there, and one that is not: the set is written again, in order and with one space.
    .{ "el.className = '  b  a\\tb '; list.add('a'); if (el.className === 'b a') k++;", 2 },
    .{ "el.className = '  b  a\\tb '; list.remove('c'); if (el.className === 'b a') k++;", 2 },
    .{ "el.className = 'a b c'; list.remove('b'); if (el.className === 'a c') k++; list.add('b'); if (el.className !== 'a c b') k--;", 3 },
    // Its answer, and its force: one that the set satisfies changes nothing, not even spaces.
    .{ "el.className = 'x'; const a = list.toggle('on'), there = el.className, b = list.toggle('on'); if (a === true && there === 'x on' && b === false && el.className === 'x') k++;", 3 },
    .{ "el.className = 'x'; if (list.toggle('on', true) === true && el.className === 'x on' && list.toggle('on', false) === false && el.className === 'x' && list.toggle('x', undefined) === false && el.className === '') k++;", 4 },
    .{ "el.className = ' x  y '; if (list.toggle('x', true) === true && list.toggle('z', false) === false && el.className === ' x  y ') k++;", 3 },
    // A token is its bytes: its case, and letters of more than one byte.
    .{ "el.className = 'A'; list.add('a'); if (el.className === 'A a' && list.contains('A')) k++; list.remove('A'); if (el.className !== 'a') k--;", 3 },
    .{ "el.className = '\\u00e9'; list.add('\\u00e9t\\u00e9'); if (el.className === '\\u00e9 \\u00e9t\\u00e9') k++;", 2 },
    .{ "el.className = 'x'; list.add('a-token-of-more-than-thirty-two-bytes-' + i); if (list.length === 2 && list.item(1).endsWith('-' + i)) k++;", 2 },
    .{ "el.className = 'c'.repeat(240); list.add('d'.repeat(240)); if (el.className.length === 481) k++; list.toggle('d'.repeat(240)); if (el.className.length !== 240) k--;", 3 },
    // What reads the classes: a collection, a query, a style.
    .{ "el.className = 'x'; list.add('listed'); const there = listed.length === 1 && listed[0] === el && doc.querySelector('.listed') === el; list.remove('listed'); if (there && listed.length === 0 && !doc.querySelector('.listed')) k++;", 3 },
    .{ "el.className = 'x'; list.add('wide'); const there = getComputedStyle(el).marginLeft + getComputedStyle(span).marginTop; list.toggle('wide'); if (there === '3px4px' && getComputedStyle(el).marginLeft + getComputedStyle(span).marginTop === '0px0px') k++;", 3 },
    // Several at once: one write, each token once, in the order they are given.
    .{ "el.className = 'x'; list.add('on', 'off', 'x', 'on'); if (el.className === 'x on off') k++; list.remove('on', 'gone', 'x'); if (el.className !== 'off') k--;", 3 },
    .{ "el.className = ''; list.add('a' + i, 'b' + i, 'c', 'd', 'e', 'f', 'g', 'h'); if (list.length === 8 && list[0] === 'a' + i && list[7] === 'h') k++; list.remove('c', 'd', 'e', 'f', 'g', 'h', 'a' + i, 'b' + i); if (el.getAttribute('class') !== '') k--;", 3 },
    .{ "el.className = 'x'; list.add(i, true); if (el.className === 'x ' + i + ' true') k++; list.remove(true, i); if (el.className !== 'x') k--;", 3 },
    .{ "const n = doc.createElement('i'); n.classList.remove('on', 'off'); if (!n.hasAttribute('class')) k++;", 1 },
    // One in the place of another: the first of the two is the new one from then on, and the other goes.
    .{ "el.className = 'a b c'; if (list.replace('a', 'z') === true && el.className === 'z b c' && list.replace('b', 'c') === true && el.className === 'z c' && list.replace('c', 'z') === true && el.className === 'z') k++;", 4 },
    .{ "el.className = ' a  b '; if (list.replace('q', 'z') === false && el.className === ' a  b ' && list.replace('a', 'a') === true && el.className === 'a b') k++;", 3 },
    // An element that is no HTML element.
    .{ "const v = 'v' + (i & 1); circle.classList.add(v); if (circle.getAttribute('class') === v) k++; circle.classList.remove(v);", 2 },
    // More arguments than the member takes.
    .{ "el.className = 'x'; if (list.toggle('on', true, 1) === true) k++;", 2 },
};

const page_start =
    \\globalThis.list = el.classList;
    \\globalThis.made = Array.from({ length: 100 }, () => doc.createElement('i'));
    \\globalThis.listed = doc.getElementsByClassName('listed');
    \\globalThis.circle = doc.body.appendChild(doc.createElementNS('http://www.w3.org/2000/svg', 'circle'));
    \\doc.head.appendChild(doc.createElement('style')).textContent = 'div { display: block } .wide { margin-left: 3px } .wide span { margin-top: 4px }';
    \\[circle, ...made].forEach((e) => e.classList);
    \\'ok'
;

test "a class that nobody is told of is added, removed and toggled by the direct path, once a call, outside the DOM-algorithm bracket" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    var failed = false;
    inline for (direct_changes) |case| failed = !try isDirect(&fixture, case) or failed;
    try testing.expect(!failed);
    try fixture.expectOk("el.className = 'x'; 'ok'");
    const entries = try fixture.bindingEntries();
    try fixture.expectOk(comptime loopOf("list.add('on'); list.remove('on'); if (list.toggle('on') && !list.toggle('on', false)) k++;"));
    try testing.expectEqual(entries, try fixture.bindingEntries());
}

fn isDirect(fixture: *Fixture, comptime case: Direct) !bool {
    const before = try fixture.counter("direct_writes");
    fixture.expectOk(comptime loopOf(case[0])) catch return false;
    const made = try fixture.counter("direct_writes") - before;
    if (made != case[1] * 100) std.debug.print("{d} direct writes, not {d}: {s}\n", .{ made, case[1] * 100, case[0] });
    return made == case[1] * 100;
}

/// A change the generic callback must make or refuse.
const Generic = struct {
    what: []const u8,
    setup: []const u8 = "",
    /// Run 100 times: it adds to `k` when what it should have done was done, and is no direct write ...
    change: []const u8,
    /// ... but for this many a time.
    direct: i64 = 0,
};

const generic_changes = [_]Generic{
    .{ .what = "a text that is no token", .change = "let threw = ''; for (const t of ['', 'a b', '\\t']) for (const f of ['add', 'remove', 'toggle']) try { list[f](t); } catch (e) { threw += e.name[0]; } if (threw === 'SSSIIIIII' && el.className === 'x') k++;" },
    .{ .what = "a list of none, and of nine", .change = "list.add(); list.remove(); const nine = [...'abcdefghi']; list.add(...nine); const there = el.className === 'x ' + nine.join(' '); list.remove(...nine); if (there && el.className === 'x') k++;" },
    .{ .what = "a text that is no token among others", .change = "let threw = ''; for (const f of ['add', 'remove']) for (const t of ['', 'a b']) try { list[f]('on', t, 'x'); } catch (e) { threw += e.name[0]; } for (const [t, u] of [['', 'a b'], ['a b', ''], ['x', 'a b'], ['a b', 'x']]) try { list.replace(t, u); } catch (e) { threw += e.name[0]; } if (threw === 'SISISSII' && el.className === 'x') k++;" },
    .{ .what = "an argument that is no String", .change = "list.add(i, null); const there = el.className === 'x ' + i + ' null'; list.remove(null); list.toggle({ toString: () => i }); list.add({ toString: () => 'made' }); if (there && el.className === 'x made') k++; list.remove(new String('made'));" },
    .{ .what = "no argument", .change = "try { list.toggle(); } catch (e) { if (e instanceof TypeError) k++; }" },
    .{ .what = "a force that is no boolean", .change = "const a = list.toggle('on', 1), there = el.className, b = list.toggle('on', null); if (a === true && there === 'x on' && b === false && el.className === 'x') k++;" },
    .{ .what = "a receiver that is no list", .change = "try { DOMTokenList.prototype.add.call(el, 'on'); } catch (e) { if (e instanceof TypeError) k++; }" },
    .{ .what = "another attribute's list", .setup = "globalThis.link = doc.createElement('a'); globalThis.output = doc.createElement('output');", .change = "link.relList.add('noopener'); output.htmlFor.add('b'); el.part.toggle('tab'); if (link.rel === 'noopener' && output.getAttribute('for') === 'b' && el.getAttribute('part') === 'tab') k++; link.relList.remove('noopener'); output.htmlFor.remove('b'); el.part.toggle('tab');" },
    .{ .what = "a value of more than 512 bytes", .change = "const long = made[i]; long.className = 'c'.repeat(250); long.classList.add('d'.repeat(250)); long.classList.add('e'.repeat(12)); if (long.className.length === 514) k++;", .direct = 2 },
};

/// Each in a page of its own: the document keeps the fact.
const generic_documents = [_]Generic{
    .{
        .what = "an observer of attributes",
        .setup = "globalThis.watch = new MutationObserver(() => {}); watch.observe(el, { attributes: true, attributeOldValue: true });",
        .change = "list.add('on'); list.add('on'); list.toggle('on'); list.toggle('on', false); const r = watch.takeRecords(); if (r.length === 3 && r.map((m) => m.oldValue).join() === 'x,x on,x on') k++;",
        // Each is told by a record in the observer's queue; the last asks for nothing.
        .direct = 4,
    },
    .{
        .what = "a custom element that hears of its class",
        .setup = "globalThis.heard = []; customElements.define('x-c', class extends HTMLElement { static observedAttributes = ['class']; attributeChangedCallback(n, a, b) { heard.push(n, a, b); } }); globalThis.custom = doc.createElement('x-c');",
        .change = "heard.length = 0; custom.classList.add('on'); custom.classList.remove('on'); custom.removeAttribute('class'); if (heard.join() === 'class,,on,class,on,,class,,') k++;",
        // Each is told to the element alone, at the write's exit.
        .direct = 3,
    },
    .{
        .what = "the class attribute's node, which script has",
        .setup = "globalThis.node = el.getAttributeNode('class');",
        .change = "list.add('on'); const there = node.value === 'x on'; list.remove('on'); if (there && node.value === 'x') k++;",
    },
};

test "a class that somebody is told of, an argument to convert and a text that is no token are the generic callback's" {
    if (!counts) return error.SkipZigTest;
    var failed = false;
    {
        var fixture = try Fixture.start();
        defer fixture.stop();
        try fixture.expectOk(page_start);
        inline for (generic_changes) |case| {
            if (case.setup.len != 0) try fixture.expectOk(comptime case.setup ++ " 'ok'");
            failed = !try isGeneric(&fixture, case) or failed;
        }
    }
    inline for (generic_documents) |case| {
        var fixture = try Fixture.start();
        defer fixture.stop();
        try fixture.expectOk(page_start);
        try fixture.expectOk(comptime case.setup ++ " 'ok'");
        failed = !try isGeneric(&fixture, case) or failed;
    }
    try testing.expect(!failed);
}

fn isGeneric(fixture: *Fixture, comptime case: Generic) !bool {
    const before = try fixture.counter("direct_writes");
    fixture.expectOk(comptime loopOf(case.change)) catch |err| {
        std.debug.print("{s}: {s}\n", .{ case.what, @errorName(err) });
        return false;
    };
    const made = try fixture.counter("direct_writes") - before;
    if (made != case.direct * 100) std.debug.print("{s}: {d} direct writes\n", .{ case.what, made });
    return made == case.direct * 100;
}

const two_documents =
    \\globalThis.docs = [0, 1].map(() => {
    \\  const d = document.body.appendChild(document.createElement('iframe')).contentDocument;
    \\  d.head.appendChild(d.createElement('style')).textContent = '.a { margin-left: 1px } .b.c { margin-left: 2px } .a > .d { padding-left: 3px } p:has(> .e) { padding-right: 4px } .b + p { margin-top: 5px }';
    \\  for (let i = 0; i < 8; i++) { const p = d.body.appendChild(d.createElement('p')); p.appendChild(d.createElement('b')); if (i % 3) p.className = ' a  b'; }
    \\  return d;
    \\});
    \\globalThis.all = docs.map((d) => [...d.body.querySelectorAll('*')]);
    \\globalThis.live = docs.map((d) => ['a', 'b c', 'd'].map((c) => d.getElementsByClassName(c)));
    \\globalThis.seeds = [20261222, 20261222]; globalThis.answers = [[], []];
    \\globalThis.change = (at, steps) => {
    \\  const pick = (n) => { seeds[at] = (Math.imul(seeds[at], 1103515245) + 12345) & 0x7fffffff; return (seeds[at] >> 8) % n; };
    \\  const tokens = ['a', 'b', 'c', 'd', 'e', 'A', '\u00e9', 'f'.repeat(40), 'a b', ''];
    \\  for (let i = 0; i < steps; i++) {
    \\    const list = all[at][pick(all[at].length)].classList, t = tokens[pick(tokens.length)], what = pick(13), more = Array.from({ length: pick(4) }, () => tokens[pick(8)]);
    \\    try { answers[at].push(what < 3 ? list.add(t) : what < 5 ? list.remove(t) : what < 7 ? list.toggle(t) : what < 8 ? list.toggle(t, pick(2) === 1) : what < 9 ? (list.value = ' ' + t + '  a ' + t) : what < 11 ? list.replace(t, tokens[pick(tokens.length)]) : what < 12 ? list.add(...more, t) : list.remove(t, ...more)); } catch (e) { answers[at].push(e.name); }
    \\  }
    \\};
    \\globalThis.read = (at) => {
    \\  const d = docs[at], place = (e) => all[at].indexOf(e), out = [d.body.innerHTML, answers[at].join()];
    \\  for (const e of all[at]) { const s = d.defaultView.getComputedStyle(e); out.push([e.className, e.classList.length, [...e.classList].join('|'), s.marginLeft, s.marginTop, s.paddingLeft, s.paddingRight].join()); }
    \\  for (const s of ['.a', '.b.c', '.a > .d', 'p:has(> .e)', '[class=""]', '.\\e9']) out.push([...d.querySelectorAll(s)].map(place).join());
    \\  for (const c of live[at]) out.push([...c].map(place).join());
    \\  answers[at].length = 0;
    \\  return out;
    \\};
    \\'ok'
;

test "what a page can read after thousands of changes of its classes is what the generic path leaves" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(two_documents);
    const before = if (counts) try fixture.counter("direct_writes") else 0;
    for (0..40) |round| {
        try fixture.expectOk("change(0, 100); 'ok'");
        {
            const generic = dom.node_steps.overrideDirectForTest(false);
            defer generic.restore();
            try fixture.expectOk("change(1, 100); 'ok'");
        }
        try fixture.expectOk("(() => { const [a, b] = [read(0), read(1)], at = a.findIndex((x, i) => x !== b[i]); return at < 0 ? 'ok' : at + ': ' + a[at] + ' for ' + b[at]; })()");
        if (round % 20 == 19) try fixture.collect();
    }
    if (counts) try testing.expect(try fixture.counter("direct_writes") - before > 2000);
}
