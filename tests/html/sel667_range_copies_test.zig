//! What a range holds is copied by a direct member where nobody is told of a copy (GitHub #1063): `cloneContents()` makes the fragment and
//! what is in it in one pass over the range, a text that the range begins or ends in with its part of the data. `splitText()` makes the
//! new text, links it and shortens the old one the same way, `toString()` joins the texts in the call's own frame, and
//! `commonAncestorContainer` is a read.
//!
//! The first test counts that each is answered at once; the second gives random ranges, in every kind of tree, to the member and to the
//! standard's steps written out in script; the third names what stays the generic callback's, with what it gives; the last two are
//! splitText()'s, with ranges, an observer and a text that nothing holds a place for.
const std = @import("std");
const dom = @import("dom");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;

const page =
    \\document.body.innerHTML = '<p>one <b>two</b> <i class=k>three</i></p><!--four--><ul><li>five</li><li></li><li>s\u{1F600}ix<u></u>se\u{1F601}\u{1F602}ven</li></ul><section>x<div><em>deep<s>er</s></em>y</div>z</section>';
    \\globalThis.p = document.body.firstChild; globalThis.ul = document.querySelector('ul'); globalThis.section = document.body.lastChild;
    \\globalThis.loose = document.createElement('div'); loose.innerHTML = 'a<s>b</s>c<!--d\u{1F603}-->';
    \\globalThis.piece = document.createDocumentFragment(); piece.append('d', document.createElement('q'), 'ef');
    \\globalThis.other = document.implementation.createHTMLDocument('x'); other.body.innerHTML = '<p>there <b>is</b> more</p>';
    \\globalThis.shade = loose.attachShadow({ mode: 'open' }); shade.innerHTML = '<slot></slot>e<b>f</b><i>gh</i>';
    \\customElements.define('x-told', class extends HTMLElement { constructor() { super(); globalThis.told = (globalThis.told ?? 0) + 1; } });
    \\globalThis.steep = document.createElement('div'); steep.innerHTML = 'k<x-told>l</x-told>m<template>n<b>o</b></template>p<input value=q>r<img alt=s>t<p style="color: red">u</p>v';
    \\globalThis.below = (n) => [n, ...[...n.childNodes].flatMap(below)];
    \\globalThis.trees = [document.body, loose, piece, shade, other.body, steep, document].map(below);
    \\globalThis.length = (n) => n.nodeType === 10 || n.nodeType === 2 ? 0 : n instanceof CharacterData ? n.length : n.childNodes.length;
    \\globalThis.index = (n) => [...n.parentNode.childNodes].indexOf(n);
    \\globalThis.placeOf = (n, offset) => { const place = [offset - 0.5]; for (; n.parentNode; n = n.parentNode) place.unshift(index(n)); return place; };
    \\globalThis.order = ([n, i], [m, j]) => { const a = placeOf(n, i), b = placeOf(m, j); for (let k = 0; k < a.length; k++) if (a[k] !== b[k]) return a[k] < b[k] ? -1 : 1; return 0; };
    \\globalThis.written = (n) => { const box = document.createElement('div'); box.append(n.cloneNode(true)); return box.innerHTML; };
    \\globalThis.wholes = () => trees.map(([top]) => top.innerHTML ?? top.documentElement?.outerHTML ?? written(top));
    \\// DOM 5.5, "clone the contents of a live range", step by step.
    \\globalThis.steps = (sn, so, en, eo) => {
    \\  const fragment = (sn.ownerDocument ?? sn).createDocumentFragment();
    \\  if (sn === en && so === eo) return fragment;
    \\  const part = (n, from, count) => { const clone = n.cloneNode(); clone.data = n.substringData(from, count); fragment.append(clone); };
    \\  if (sn === en && sn instanceof CharacterData) { part(sn, so, eo - so); return fragment; }
    \\  let common = sn; while (!common.contains(en)) common = common.parentNode;
    \\  const children = [...common.childNodes], partly = (n) => n.contains(sn) !== n.contains(en);
    \\  const first = sn.contains(en) ? undefined : children.find(partly), last = en.contains(sn) ? undefined : children.findLast(partly);
    \\  const contained = children.filter((n) => order([n, 0], [sn, so]) > 0 && order([n, length(n)], [en, eo]) < 0);
    \\  if (contained.some((n) => n.nodeType === 10)) throw new DOMException('', 'HierarchyRequestError');
    \\  const within = (n, ...points) => { const clone = n.cloneNode(); fragment.append(clone); clone.append(steps(...points)); };
    \\  if (first instanceof CharacterData) part(sn, so, length(sn) - so); else if (first) within(first, sn, so, first, length(first));
    \\  for (const n of contained) fragment.append(n.cloneNode(true));
    \\  if (last instanceof CharacterData) part(en, 0, eo); else if (last) within(last, last, 0, en, eo);
    \\  return fragment;
    \\};
    \\// "The stringification behavior": the texts, each with the part of it that is in the range.
    \\globalThis.said = (tree, sn, so, en, eo) => {
    \\  if (sn === en && sn.nodeType === 3) return sn.data.slice(so, eo);
    \\  const within = tree.filter((n) => n.nodeType === 3 && order([n, 0], [sn, so]) > 0 && order([n, length(n)], [en, eo]) < 0);
    \\  return (sn.nodeType === 3 ? sn.data.slice(so) : '') + within.map((n) => n.data).join('') + (en.nodeType === 3 ? en.data.slice(0, eo) : '');
    \\};
    \\globalThis.r = document.createRange(); globalThis.set = (sn, so, en, eo) => { r.setStart(sn, so); r.setEnd(en, eo); };
    \\'ok'
;

/// How many of 100 calls of `call` a direct member answered.
fn atOnce(fixture: *Fixture, comptime call: []const u8) !i64 {
    // The first of an interface's objects in a realm is made the long way.
    try fixture.expectOk("(() => { for (let i = 0; i < 3; i++) { " ++ call ++ "; } return 'ok'; })()");
    const before = try fixture.counter("direct_member_calls");
    try fixture.expectOk("(() => { for (let i = 0; i < 100; i++) { " ++ call ++ "; } return 'ok'; })()");
    return try fixture.counter("direct_member_calls") - before;
}

const Case = struct { set: []const u8, html: []const u8 };

/// Ranges none of whose copies is one that a step is for.
const plain = [_]Case{
    .{ .set = "set(p.firstChild, 1, p.childNodes[2], 1)", .html = "ne <b>two</b> " },
    .{ .set = "set(p.firstChild, 0, p.firstChild, 3)", .html = "one" },
    .{ .set = "set(p.firstChild, 2, p.firstChild, 2)", .html = "" },
    .{ .set = "r.selectNode(p)", .html = "<p>one <b>two</b> <i class=\"k\">three</i></p>" },
    .{ .set = "r.selectNodeContents(p)", .html = "one <b>two</b> <i class=\"k\">three</i>" },
    .{ .set = "set(p, 1, p, 2)", .html = "<b>two</b>" },
    // The two points at different depths, each way, and one in what the other's node holds.
    .{ .set = "set(p.childNodes[1].firstChild, 1, document.body, 2)", .html = "<p><b>wo</b> <i class=\"k\">three</i></p><!--four-->" },
    .{ .set = "set(document.body, 1, ul.firstChild.firstChild, 2)", .html = "<!--four--><ul><li>fi</li></ul>" },
    .{ .set = "set(p.lastChild.firstChild, 3, section.querySelector('s').firstChild, 1)", .html = "<p><i class=\"k\">ee</i></p><!--four--><ul><li>five</li><li></li><li>s\\u{1F600}ix<u></u>se\\u{1F601}\\u{1F602}ven</li></ul><section>x<div><em>deep<s>e</s></em></div></section>" },
    .{ .set = "set(section, 0, section.querySelector('s').firstChild, 1)", .html = "x<div><em>deep<s>e</s></em></div>" },
    .{ .set = "set(section.querySelector('s').firstChild, 1, section, 3)", .html = "<div><em><s>r</s></em>y</div>z" },
    // An element that the range begins behind the last child of, and one that it ends before the first of.
    .{ .set = "set(p, 4, ul, 0)", .html = "<p></p><!--four--><ul></ul>" },
    .{ .set = "set(ul.childNodes[1], 0, ul.childNodes[2], 1)", .html = "<li></li><li>s\\u{1F600}ix</li>" },
    // A comment's part, and a text's between two pairs of surrogates.
    .{ .set = "set(document.body.childNodes[1], 1, ul, 1)", .html = "<!--our--><ul><li>five</li></ul>" },
    .{ .set = "set(ul.lastChild.firstChild, 3, ul.lastChild.lastChild, 4)", .html = "ix<u></u>se\\u{1F601}" },
    // Trees that no document holds, and a shadow tree.
    .{ .set = "set(loose.firstChild, 0, loose.childNodes[2], 1)", .html = "a<s>b</s>c" },
    .{ .set = "set(piece, 0, piece.lastChild, 1)", .html = "d<q></q>e" },
    .{ .set = "set(shade, 1, shade.lastChild.firstChild, 1)", .html = "e<b>f</b><i>g</i>" },
};

test "what a range holds is copied by a direct member, once a call" {
    if (!bind621_page.counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    var failed = false;
    inline for (plain) |case| {
        try fixture.expectOk(case.set ++ "; 'ok'");
        const calls = try atOnce(&fixture, "globalThis.made = r.cloneContents()");
        if (calls < 90) {
            std.debug.print("{d} of 100 copies were direct: {s}\n", .{ calls, case.set });
            failed = true;
        }
        fixture.expectOk("written(made) === \"" ++ comptime escaped(case.html) ++ "\" && made.ownerDocument === (r.startContainer.ownerDocument) && !made.parentNode && made.isEqualNode(steps(r.startContainer, r.startOffset, r.endContainer, r.endOffset)) ? 'ok' : written(made)") catch {
            std.debug.print("  of: {s}\n", .{case.set});
            failed = true;
        };
    }
    try std.testing.expect(!failed);
}

fn escaped(comptime html: []const u8) []const u8 {
    comptime {
        var out: []const u8 = "";
        for (html) |byte| out = out ++ if (byte == '"') "\\\"" else &[_]u8{byte};
        return out;
    }
}

test "random ranges are copied as the standard's steps copy them, in every tree" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    var buffer: [2048]u8 = undefined;
    for (0..4) |round| {
        try fixture.expectOk(try std.fmt.bufPrint(&buffer,
            \\(() => {{
            \\  let seed = {d}; const next = (n) => (seed = (seed * 1103515245 + 12345) % 2147483648) % n;
            \\  const was = wholes();
            \\  for (let i = 0; i < 250; i++) {{
            \\    const which = next(trees.length), tree = trees[which], a = tree[next(tree.length)], b = tree[next(tree.length)];
            \\    if (a.nodeType === 10 || b.nodeType === 10) continue;
            \\    const points = [[a, next(length(a) + 1)], [b, next(length(b) + 1)]]; if (order(...points) > 0) points.reverse();
            \\    const [[sn, so], [en, eo]] = points, range = which === 4 ? other.createRange() : r;
            \\    range.setStart(sn, so); range.setEnd(en, eo);
            \\    let got = '', wanted = '', copy, literal;
            \\    try {{ literal = steps(sn, so, en, eo); wanted = written(literal); }} catch (e) {{ wanted = e.name; }}
            \\    try {{ copy = range.cloneContents(); got = written(copy); }} catch (e) {{ got = e.name; }}
            \\    const say = (what) => which + ': ' + tree.indexOf(sn) + ',' + so + ' to ' + tree.indexOf(en) + ',' + eo + ': ' + what;
            \\    if (got !== wanted) return say(got + ', not ' + wanted);
            \\    if (String(range) !== said(tree, sn, so, en, eo)) return say('says ' + String(range) + ', not ' + said(tree, sn, so, en, eo));
            \\    if (!copy) continue;
            \\    if (!copy.isEqualNode(literal) || !literal.isEqualNode(copy)) return say('not equal');
            \\    if (below(copy).some((n) => n.ownerDocument !== (sn.ownerDocument ?? sn) || tree.includes(n) || n.isConnected)) return say('a copy of another document, or no copy');
            \\    if (range.startContainer !== sn || range.startOffset !== so || range.endContainer !== en || range.endOffset !== eo) return say('the range moved');
            \\  }}
            \\  return wholes().every((html, i) => html === was[i]) ? 'ok' : 'a source changed';
            \\}})()
        , .{std.testing.random_seed % 1_000_000 + round * 7919 + 1}));
        try fixture.collect();
    }
}

const Generic = struct { what: []const u8, call: []const u8, is: []const u8 };

const generic = [_]Generic{
    .{ .what = "a doctype cannot be copied into a fragment", .call = "r.selectNodeContents(document); made = null; try { r.cloneContents(); } catch (e) { made = e; }", .is = "made.name === 'HierarchyRequestError'" },
    .{ .what = "a custom element, whose copy is told", .call = "set(steep, 0, steep, 2); globalThis.told = 0; made = r.cloneContents()", .is = "told === 1 && made.lastChild.localName === 'x-told'" },
    .{ .what = "a template, with its contents", .call = "set(steep, 3, steep, 4); made = r.cloneContents()", .is = "made.firstChild.content.lastChild.localName === 'b' && made.firstChild.content !== steep.childNodes[3].content" },
    .{ .what = "a control, an image and a style attribute", .call = "set(steep, 5, steep, 10); made = r.cloneContents()", .is = "made.firstChild.value === 'q' && made.childNodes[2].alt === 's' && made.lastChild.style.color === 'red'" },
    .{ .what = "a text that is cut within a pair of surrogates", .call = "set(ul.lastChild.firstChild, 2, ul.lastChild, 1); made = r.cloneContents()", .is = "made.textContent === '\\uDE00ix'" },
    .{ .what = "a text that ends within one", .call = "set(ul.lastChild, 2, ul.lastChild.lastChild, 5); made = r.cloneContents()", .is = "made.textContent === 'se\\u{1F601}\\uD83D'" },
    .{ .what = "a shadow host whose shadow tree may be copied", .call = "globalThis.host = document.createElement('div'); host.setHTMLUnsafe('<p><template shadowrootmode=open shadowrootclonable><u></u></template>w</p>'); set(host, 0, host.firstChild.firstChild, 1); made = r.cloneContents()", .is = "made.firstChild.shadowRoot.innerHTML === '<u></u>' && made.textContent === 'w'" },
    .{ .what = "a long list", .call = "globalThis.long = document.createElement('div'); long.innerHTML = '<b>1</b>'.repeat(200); r.selectNodeContents(long); made = r.cloneContents()", .is = "made.childNodes.length === 200 && made.textContent === '1'.repeat(200)" },
    .{ .what = "a range that begins far down", .call = "globalThis.deep = document.createElement('div'); let at = deep; for (let i = 0; i < 60; i++) at = at.appendChild(document.createElement(i % 2 ? 'b' : 'i')); at.append('bottom'); deep.append('after'); set(at.firstChild, 3, deep.lastChild, 2); made = r.cloneContents()", .is = "made.textContent === 'tomaf' && made.querySelectorAll('*').length === 60" },
    .{ .what = "a range of one document in another", .call = "const there = other.body.firstChild; r.setStart(there.firstChild, 2); r.setEnd(there, 2); made = r.cloneContents()", .is = "written(made) === 'ere <b>is</b>' && made.ownerDocument === other" },
};

test "a range with a node that a clone has a step for, one that throws and one that cuts a pair of surrogates give what they gave" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    var failed = false;
    inline for (generic) |case| {
        fixture.expectOk("(() => { let made; " ++ case.call ++ "; return " ++ case.is ++ " ? 'ok' : 'no'; })()") catch {
            std.debug.print("  of: {s}\n", .{case.what});
            failed = true;
        };
    }
    try std.testing.expect(!failed);
}

/// Ranges with nodes that a clone has a step for, and how many copies stand in the tree of each: the fragment's are linked by the one
/// pass, those below a node that is cloned with its steps by that clone.
const mixed = [_]struct { set: []const u8, html: []const u8, links: u64 }{
    .{ .set = "set(steep, 4, steep, 8)", .html = "p<input value=\"q\">r<img alt=\"s\">", .links = 4 },
    .{ .set = "set(steep, 0, steep, 3)", .html = "k<x-told>l</x-told>m", .links = 4 },
    .{ .set = "set(steep.firstChild, 0, steep.lastChild, 1)", .html = "k<x-told>l</x-told>m<template>n<b>o</b></template>p<input value=\"q\">r<img alt=\"s\">t<p style=\"color: red\">u</p>v", .links = 16 },
    // Under a copy of an ancestor that began before the range, and before one that the range ends in.
    .{ .set = "set(form.firstChild.firstChild, 1, form.lastChild.firstChild, 1)", .html = "<label>b<input name=\"c\"></label><p><img></p><select><option>d</option></select><p>e</p>", .links = 10 },
};

test "a control, an image or a custom element in a range is cloned with its steps, and the rest of the range is copied as before" {
    if (!bind621_page.counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk("globalThis.form = document.createElement('div'); form.innerHTML = '<label>ab<input name=c></label><p><img></p><select><option>d</option></select><p>ef</p>'; 'ok'");
    var failed = false;
    inline for (mixed) |case| {
        try fixture.expectOk(case.set ++ "; globalThis.made = r.cloneContents(); 'ok'");
        var links: u64 = 0;
        {
            const counting = dom.mutation.cloned_appends.overrideForTest(&links);
            defer counting.restore();
            try fixture.expectOk(case.set ++ "; globalThis.made = r.cloneContents(); 'ok'");
        }
        if (links != case.links) {
            std.debug.print("{d} copies were linked by a clone, not {d}: {s}\n", .{ links, case.links, case.set });
            failed = true;
        }
        fixture.expectOk("written(made) === \"" ++ comptime escaped(case.html) ++ "\" && made.isEqualNode(steps(r.startContainer, r.startOffset, r.endContainer, r.endOffset)) ? 'ok' : written(made)") catch {
            std.debug.print("  of: {s}\n", .{case.set});
            failed = true;
        };
    }
    try std.testing.expect(!failed);
    // A step that acts: the copy of a control has its own value, that of an option its select, and the custom element's is made anew.
    try fixture.expectOk("(() => { steep.childNodes[5].value = 'typed'; steep.childNodes[5].checked = true; set(steep, 1, steep, 6); globalThis.told = 0; const made = r.cloneContents(); return told === 1 && made.lastChild.value === 'typed' && made.firstChild !== steep.childNodes[1] ? 'ok' : told + made.lastChild.value; })()");
}

test "a text is split by a direct member, and what a range says and where its points meet are one's answers" {
    if (!bind621_page.counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    var failed = false;
    inline for (.{
        // Each call splits the text that the call before it made.
        .{ "t = t.splitText(1)", "globalThis.line = document.createElement('p'); globalThis.t = new Text('x'.repeat(300)); line.append(t, document.createElement('b'));", "t.length === 197 && line.childNodes.length === 105 && t.nextSibling === line.lastChild && line.firstChild.data === 'x' && line.textContent.length === 300" },
        .{ "t = t.splitText(1)", "globalThis.t = new Text('x'.repeat(300));", "t.length === 197 && !t.parentNode && t.ownerDocument === document" },
        .{ "globalThis.common = r.commonAncestorContainer", "set(p.firstChild, 1, ul.firstChild.firstChild, 2);", "common === document.body" },
        .{ "globalThis.common = r.commonAncestorContainer", "set(p.firstChild, 1, p.firstChild, 2);", "common === p.firstChild" },
        .{ "globalThis.text = r.toString()", "set(p.firstChild, 1, p.lastChild.firstChild, 2);", "text === 'ne two th'" },
        .{ "globalThis.text = r.toString()", "set(p.firstChild, 1, p.firstChild, 2);", "text === 'n'" },
        .{ "globalThis.text = r.toString()", "r.selectNode(p);", "text === 'one two three'" },
    }) |case| {
        try fixture.expectOk(case[1] ++ " 'ok'");
        const calls = try atOnce(&fixture, case[0]);
        if (calls < 90) {
            std.debug.print("{d} of 100 calls were direct: {s} after {s}\n", .{ calls, case[0], case[1] });
            failed = true;
        }
        try fixture.expectOk(case[2] ++ " ? 'ok' : 'no'");
    }
    try std.testing.expect(!failed);
}

test "texts that are split at random, with ranges in them and beside them, stand as the standard's steps leave them" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    var buffer: [4096]u8 = undefined;
    for (0..3) |round| {
        try fixture.expectOk(try std.fmt.bufPrint(&buffer,
            \\(() => {{
            \\  let seed = {d}; const next = (n) => (seed = (seed * 1103515245 + 12345) % 2147483648) % n;
            \\  const line = document.createElement('p'), alone = new Text('all alone \u{{1F604}}');
            \\  for (let i = 0; i < 400; i++) {{
            \\    if (i % 20 === 0) {{ line.replaceChildren('first text', document.createElement('b'), 'a \u{{1F600}} pair', document.createElement('i'), 'last'); if (i % 40 === 0) document.body.prepend(line); else line.remove(); }}
            \\    const texts = [...line.childNodes].filter((n) => n.nodeType === 3), text = next(9) ? texts[next(texts.length)] : alone, parent = text.parentNode;
            \\    // No range is near most of them.
            \\    const ranges = Array.from({{ length: next(3) }}, () => {{ const range = new Range(), n = next(2) ? text : parent ?? text; range.setStart(n, next(length(n) + 1)); const m = next(2) ? text : parent ?? text; if (order([m, 0], [n, 0]) >= 0) range.setEnd(m, length(m)); return range; }});
            \\    const offset = next(text.length + 2), data = text.data, before = parent && [...parent.childNodes], at = parent && index(text);
            \\    // "Split a Text node": the points behind the split go with the new node.
            \\    const wanted = ranges.map((range) => [[range.startContainer, range.startOffset], [range.endContainer, range.endOffset]].map(([n, o]) => [n, o, n === text && o > offset ? (parent ? 'new' : 'cut') : n === parent && o > at ? 'next' : 'same']));
            \\    let made; try {{ made = text.splitText(offset); }} catch (e) {{ if (e.name === 'IndexSizeError' && offset > data.length && text.data === data) continue; return i + ' threw ' + e; }}
            \\    if (offset > data.length) return i + ' did not throw';
            \\    if (text.data !== data.slice(0, offset) || made.data !== data.slice(offset) || made.ownerDocument !== document || made.parentNode !== parent) return i + ': ' + text.data + '|' + made.data;
            \\    if (parent) {{ before.splice(at + 1, 0, made); if (before.length !== parent.childNodes.length || before.some((n, k) => parent.childNodes[k] !== n)) return i + ' stands elsewhere'; }}
            \\    for (const [k, range] of ranges.entries()) {{
            \\      const is = [[range.startContainer, range.startOffset], [range.endContainer, range.endOffset]];
            \\      for (const [j, [n, o, how]] of wanted[k].entries()) {{
            \\        const [m, u] = how === 'new' ? [made, o - offset] : how === 'cut' ? [n, offset] : how === 'next' ? [n, o + 1] : [n, o];
            \\        if (is[j][0] !== m || is[j][1] !== u) return i + ' point ' + j + ' of range ' + k + ' is at ' + is[j][1] + ', not ' + how + ' ' + u;
            \\      }}
            \\    }}
            \\  }}
            \\  return 'ok';
            \\}})()
        , .{std.testing.random_seed % 1_000_000 + round * 7919 + 1}));
        try fixture.collect();
    }
}

test "an observer hears of a split as it did, and a text's part that nothing holds is freed" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk(
        \\(() => {
        \\  const line = document.createElement('p'), heard = new MutationObserver(() => {}); line.append('hello', document.createElement('b')); document.body.append(line);
        \\  heard.observe(line, { childList: true, characterData: true, subtree: true, characterDataOldValue: true });
        \\  const text = line.firstChild, made = text.splitText(1), records = heard.takeRecords();
        \\  if (records.length !== 2) return records.length + ' records';
        \\  const [came, cut] = records;
        \\  if (came.type !== 'childList' || came.addedNodes[0] !== made || came.previousSibling !== text || came.nextSibling !== line.lastChild) return 'came';
        \\  if (cut.type !== 'characterData' || cut.target !== text || cut.oldValue !== 'hello') return 'cut';
        \\  heard.disconnect(); line.remove();
        \\  return 'ok';
        \\})()
    );
    // The new text of one that has no parent is nobody's but script's.
    try fixture.expectOk("for (let i = 0; i < 200; i++) { new Text('in two').splitText(2); set(p.firstChild, 1, p.lastChild.firstChild, 2); r.cloneContents(); } 'ok'");
    const runtime = @import("runtime");
    for (0..4) |_| try fixture.collect();
    const scope = runtime.BrowserScope.ofInstance(fixture.browser.current_context.?.document_instance.?);
    const nodes = dom.instance_bridge.entryCount(scope);
    try fixture.expectOk("for (let i = 0; i < 400; i++) { new Text('in two').splitText(2); set(p.firstChild, 1, p.lastChild.firstChild, 2); r.cloneContents(); } 'ok'");
    for (0..4) |_| try fixture.collect();
    try std.testing.expectEqual(nodes, dom.instance_bridge.entryCount(scope));
}
