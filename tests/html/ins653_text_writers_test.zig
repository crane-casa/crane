//! Lane ins653 (GitHub #653): a page that shows a number again and again writes a text, and all that may hear of one is asked
//! at each write: the elements above it whose style or value reads their text, the document's live ranges, the steps of its
//! parent. A text that stays has new data, and one that script holds goes and another takes its place, which is two changes
//! of the tree for one new text.
//!
//! The first three tests count (dom.work_counts, test builds only). The elements above are looked at once for a new text,
//! whichever way it came. A range is read only by a change of a node that some range ever started or ended in. And the steps
//! of the parent that tell nobody run once, after the last change; a title's own hear of each change, as they do from the
//! generic members, since a DevTools client is told by them.
//!
//! The last test compares: what a page reads of the texts, the styles that read them and the ranges after each write is what
//! the generic members leave.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const loopOf = bind621_page.loopOf;
const Counts = dom.work_counts.Counts;

/// Statements with one change of a text, or two of the tree, and what 100 runs of them count.
const Case = struct { []const u8, u64 };

/// `line` has one Text nobody holds, `kept` one that script holds, and `words` is a Text beside them.
const page_start =
    \\doc.head.appendChild(doc.createElement('style')).textContent = 'bdi { color: rgb(1, 0, 0) } p:empty { margin-top: 1px } u { background-image: url(data:,) }';
    \\const box = globalThis.box = el.parentNode.appendChild(doc.createElement('section'));
    \\box.innerHTML = '<p>line</p><p>kept</p><p>words</p><p>away</p><ul><li>one</li><li>two</li></ul>';
    \\[globalThis.line, globalThis.kept, globalThis.beside, globalThis.away, globalThis.list] = box.children;
    \\globalThis.words = beside.firstChild; globalThis.old = kept.firstChild;
    \\globalThis.first = list.firstChild; globalThis.second = list.lastChild; globalThis.third = doc.createElement('li');
    \\globalThis.titled = doc.querySelector('title'); globalThis.made = Array.from({ length: 100 }, () => doc.createElement('b'));
    \\getComputedStyle(line).marginTop === '16px' ? 'ok' : 'styled at first'
;

fn expectCounts(fixture: *Fixture, comptime what: []const u8, comptime cases: []const Case) !void {
    // A Debug build's audit asks for itself what the writers left out.
    const no_audit = dom.node_steps.overrideAuditForTest(false);
    defer no_audit.restore();
    var failed = false;
    inline for (cases) |case| {
        var made: Counts = .{};
        {
            const counting = dom.work_counts.overrideForTest(&made);
            defer counting.restore();
            try fixture.expectOk(comptime loopOf(case[0]));
        }
        const count = @field(made, what);
        if (count != case[1] * 100) {
            std.debug.print("{s}: {d} in 100 changes, not {d}: {s}\n", .{ what, count, case[1] * 100, case[0] });
            failed = true;
        }
    }
    try testing.expect(!failed);
}

test "the elements above a text are looked at once for a new text, also where script holds the one that goes" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    try expectCounts(&fixture, "text_readers", &.{
        .{ "words.data = 'w' + i; if (beside.textContent === 'w' + i) k++;", 1 },
        .{ "words.nodeValue = 'v' + i; if (beside.textContent === 'v' + i) k++;", 1 },
        .{ "line.textContent = 'a line of more than eight bytes, ' + i; k++;", 1 },
        .{ "kept.textContent = 'k' + i; if (!old.parentNode && kept.firstChild !== old) k++; old = kept.firstChild;", 1 },
    });
}

test "a change of nodes that no range ever started or ended in reads none of the document's ranges" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    try fixture.expectOk("globalThis.ranges = [away, away.firstChild, box].map((node) => { const range = doc.createRange(); range.selectNodeContents(node); return range; }); 'ok'");
    const cases = [_]Case{
        .{ "words.data = 'w' + i; k++;", 0 },
        .{ "line.textContent = 't' + i; k++;", 0 },
        .{ "kept.textContent = 'k' + i; if (!old.parentNode) k++; old = kept.firstChild;", 0 },
        .{ "list.insertBefore(third, second); if (first.nextSibling === third) k++; list.removeChild(third);", 0 },
        .{ "list.insertBefore(third, first); if (list.firstChild === third) k++; list.appendChild(third);", 0 },
        // With a text under them, alone and in a DocumentFragment.
        .{ "list.removeChild(second); if (!second.parentNode) k++; list.insertBefore(second, first);", 0 },
        .{ "const f = doc.createDocumentFragment(); f.append(second); f.append(made[i]); list.insertBefore(f, first); if (list.firstChild === second) k++; made[i].remove();", 0 },
    };
    try expectCounts(&fixture, "ranges", &cases);
    // Under a parent that some range starts or ends in, all three are read, and their offsets move.
    try expectCounts(&fixture, "ranges", &.{
        .{ "const n = made[i], [, , range] = ranges; box.insertBefore(n, line); const grown = range.startOffset === 0 && range.endOffset === 6; n.remove(); if (grown && range.endOffset === 5) k++;", 6 },
    });
    // Where a range was once, and is no more, it may be again.
    try fixture.expectOk("ranges[0].selectNodeContents(kept); ranges[0].selectNodeContents(away); 'ok'");
    try expectCounts(&fixture, "ranges", cases[0..2]);
    try expectCounts(&fixture, "ranges", &.{.{ cases[2][0], 3 }});
}

test "the parent's steps that tell nobody run once for a text or a child in the place of another, a title's own for each change" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    // The page has style resources: a child that comes or goes makes the selection of the used ones stale.
    const document = fixture.browser.current_context.?.document_instance.?;
    const style_engine = dom.style.hooks.engineOf(document) orelse return error.NoStyleEngine;
    const state = style_engine.resourceState() orelse return error.NoResourceState;
    try expectCounts(&fixture, "children_steps", &.{
        .{ "line.textContent = 't' + i; k++;", 1 },
        .{ "kept.textContent = 'k' + i; if (!old.parentNode) k++; old = kept.firstChild;", 1 },
        .{ "const [here, other] = first.parentNode ? [first, third] : [third, first]; here.replaceWith(other); if (list.firstChild === other && !here.parentNode) k++;", 1 },
        .{ "const [here, other] = first.parentNode ? [first, third] : [third, first]; if (list.replaceChild(other, here) === here && list.firstChild === other) k++;", 1 },
        .{ "list.insertBefore(list.lastChild, list.firstChild); if (list.children.length === 2) k++;", 1 },
        // Each parent has its own.
        .{ "kept.append(second); if (second.parentNode === kept) k++; list.append(second);", 4 },
        // `doc.title` reads the text that stays; script holds the title's own Text here.
        .{ "const was = titled.firstChild; titled.textContent = 'title ' + i; if (doc.title === 'title ' + i && titled.firstChild !== was) k++;", 2 },
    });
    state.pending = false;
    try fixture.expectOk("old = kept.firstChild; kept.textContent = 'again'; old.parentNode ? 'still there' : 'ok'");
    try testing.expect(state.pending);
}

/// `texts(d)`: writes each way a page has, in the document `d`, and all it reads after each.
const compared =
    \\globalThis.texts = (d) => {
    \\  const view = d.defaultView, out = [], add = (name) => d.body.appendChild(d.createElement(name));
    \\  d.head.appendChild(d.createElement('style')).textContent = ':dir(rtl) { margin-left: 3px } :dir(ltr) { margin-left: 4px } p:empty { margin-top: 1px } section:has(p:empty) { margin-top: 2px } textarea:placeholder-shown { margin-top: 5px } b { color: rgb(1, 0, 0) }';
    \\  const read = (e) => { const style = view.getComputedStyle(e); return e.localName + ' ' + style.direction + ' ' + style.marginLeft + ' ' + style.marginTop; };
    \\  // Lengths up to and over what a node keeps in itself, of one to four bytes a character, and halves of a pair.
    \\  const strings = ['', 'a', 'ab', 'abc', 'abcd', 'abcde', 'abcdef', 'abcdefg', 'abcdefgh', 'abcdefghi', '\u00e9', '\u00e9b', 'a\u00e9', '\u00e9\u00e9\u00e9\u00e9', '\u20acuro', '\u05d0\u05d1', '\u05d0bc', 'a\u{1f600}b', '\u{10ffff}\u{10000}', '\ud800', 'ab\udc00', '\ud83d', '\n    ', '\n         ', 'x'.repeat(40)];
    \\  const alone = add('p'), text = alone.appendChild(d.createTextNode('first')), comment = alone.appendChild(d.createComment('c'));
    \\  for (const from of strings) for (const to of strings) for (const node of [text, comment]) {
    \\    node.data = from; const one = node.data === from && node.length === from.length; node.nodeValue = to;
    \\    out.push(one + ' ' + escape(node.data) + ' ' + node.length + ' ' + escape(alone.textContent) + ' ' + escape(node.length ? node.substringData(1, 2) : 'none'));
    \\  }
    \\  // Every element that reads the text under it, above a paragraph, one that reads none, and none.
    \\  const section = add('section'), auto = add('div'), bdi = add('bdi'), fixed = add('div'), area = add('textarea'), select = add('select'), host = add('div'), use = add('div');
    \\  auto.dir = 'auto'; fixed.dir = 'ltr'; area.placeholder = 'none'; use.innerHTML = '<svg><text id=shown>s</text><use href=#shown /></svg>';
    \\  host.attachShadow({ mode: 'open' }).innerHTML = '<slot dir=auto></slot>';
    \\  const places = [section, auto, bdi, fixed, host].map((e) => e.appendChild(d.createElement('p')));
    \\  places.push(area, select.appendChild(d.createElement('option')), use.firstChild.firstChild);
    \\  const readers = [section, auto, bdi, fixed, area, select, host, use, ...places];
    \\  const report = (what) => out.push(what + ': ' + readers.map(read).join(', ') + '; ' + area.value + ', ' + area.matches(':placeholder-shown') + ', ' + select.value + ', ' + view.getComputedStyle(host.shadowRoot.firstChild).direction);
    \\  report('empty');
    \\  for (const [at, place] of places.entries()) for (const string of ['one', '\u05d0\u05d1\u05d2\u05d3 a long one', '', '\u05d0', 'last']) {
    \\    place.textContent = string; report(at + ' unheld ' + escape(string));
    \\    const before = place.firstChild; // Held from here on.
    \\    place.textContent = string + '!'; report(at + ' held ' + escape(string) + (before && (before.parentNode || before.data !== string) ? ' and changed' : ''));
    \\    place.firstChild.data = string; report(at + ' data ' + escape(string));
    \\  }
    \\  // A range in the text, in its parent, around it and beside it.
    \\  const ranges = [0, 1, 2, 3].map(() => d.createRange()), p = add('p');
    \\  for (const write of [(s) => { p.textContent = s; }, (s) => { p.firstChild.data = s; }, (s) => { p.replaceChildren(d.createTextNode(s)); }]) for (const held of [false, true]) {
    \\    p.innerHTML = 'some words'; const before = held ? p.firstChild : null;
    \\    ranges[0].setStart(p.firstChild, 2); ranges[0].setEnd(p.firstChild, 6); ranges[1].selectNodeContents(p); ranges[2].selectNode(p); ranges[3].selectNodeContents(text);
    \\    write('other'); write('b');
    \\    out.push(ranges.map((range) => range.startContainer.nodeName + ' ' + range.startOffset + ' to ' + range.endContainer.nodeName + ' ' + range.endOffset + (range.startContainer.isConnected ? '' : ' gone')).join(', ') + (before ? ' ' + before.data : ''));
    \\  }
    \\  return out;
    \\};
    \\globalThis.two = [1, 2].map(() => document.body.appendChild(document.createElement('iframe')).contentDocument);
    \\'ok'
;

test "what a page reads after each write of a text is what the generic members leave" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(compared);
    const before = if (bind621_page.counts) try fixture.counter("direct_writes") else 0;
    try fixture.expectOk("globalThis.direct = texts(two[0]); 'ok'");
    if (bind621_page.counts) try testing.expect(try fixture.counter("direct_writes") - before >= 2000);
    {
        const generic = dom.node_steps.overrideDirectForTest(false);
        defer generic.restore();
        try fixture.expectOk("globalThis.stepped = texts(two[1]); 'ok'");
    }
    try fixture.expectOk("direct.length > 1300 && direct.length === stepped.length && direct.every((d, at) => d === stepped[at]) ? 'ok' : direct.length + ' and ' + stepped.length + ': ' + direct.map((d, at) => [d, stepped[at]]).filter(([d, s]) => d !== s).slice(0, 4).join(' / ')");
    // And it reads something: a direction that a text gave, and a value.
    try fixture.expectOk("direct.some((d) => d.includes('div rtl 3px')) && direct.some((d) => d.includes('bdi rtl 3px')) && direct.some((d) => d.includes(', true, ')) && direct.some((d) => d.includes(', false, ')) ? 'ok' : direct[1300]");
}
