//! GitHub #850: a Text with no characters in it is nothing to :empty. "Only element nodes and content nodes (such as DOM text
//! nodes, CDATA nodes, and entity references) whose data has a non-zero length must be considered as affecting emptiness"
//! (Selectors 3, 6.6.5.5), and Chrome, Safari and Firefox all count a text by its data.
//!
//! So the data of a text can make its parent :empty, or not, with no child that comes or goes, and every way a page has to
//! write a text reaches the styles that read :empty: the element's own, its later siblings' (`p:empty + q`), and those of
//! the elements a :has() with it was asked of. A text that has data before and after changes none of them.
const std = @import("std");
const runtime = @import("runtime");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

/// `page(content)` makes `p` with those children, and what reads its emptiness around it; `check(what, empty)` notes in
/// `faults` whatever does not say that `p` is `empty`, a style that was read before a change among them.
const start =
    \\document.head.innerHTML = `<style>
    \\  p:empty { margin-top: 1px }
    \\  p:empty + q { margin-top: 2px }
    \\  p:empty ~ u { margin-top: 3px }
    \\  p:not(:empty) { margin-top: 4px }
    \\  section:has(p:empty) { margin-top: 5px }
    \\  h6:has(+ p:empty) { margin-top: 6px }
    \\  div:has(> section :not(:empty)) { margin-top: 7px }
    \\</style>`;
    \\const make = (name, ...children) => { const e = document.createElement(name); e.append(...children); return e; };
    \\const top_of = (e) => getComputedStyle(e).marginTop;
    \\globalThis.faults = [];
    \\globalThis.page = (...content) => {
    \\  globalThis.p = make('p', ...content); globalThis.q = make('q'); globalThis.u = make('u');
    \\  globalThis.h6 = make('h6'); globalThis.section = make('section', h6, p, q, make('b'), u);
    \\  globalThis.div = make('div', section, make('i', 'beside'));
    \\  document.body.replaceChildren(div);
    \\};
    \\globalThis.check = (what, empty) => {
    \\  const said = {
    \\    'matches()': p.matches(':empty'),
    \\    'querySelector()': document.querySelector('p:empty') === p,
    \\    'querySelectorAll()': document.querySelectorAll('section > :empty').length === 5,
    \\    'closest()': p.closest(':empty') === p,
    \\    'p:empty': top_of(p) === '1px',
    \\    'p:not(:empty)': top_of(p) !== '4px',
    \\    'p:empty + q': top_of(q) === '2px',
    \\    'p:empty ~ u': top_of(u) === '3px',
    \\    'section:has(p:empty)': top_of(section) === '5px',
    \\    'h6:has(+ p:empty)': top_of(h6) === '6px',
    \\    'div:has(> section :not(:empty))': top_of(div) !== '7px',
    \\  };
    \\  const wrong = Object.keys(said).filter((one) => said[one] !== empty);
    \\  if (wrong.length) faults.push(what + (empty ? ' leaves p empty' : ' fills p') + ', and not by ' + wrong.join(', '));
    \\};
    \\globalThis.end = () => { const all = faults; faults = []; if (all.length) throw new Error(all.length + ' faults: ' + all.join('; ')); };
;

fn emptyTextIsNoContent() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(start);
    try page.run(
        \\const comment = () => document.createComment('c'), pi = () => document.createProcessingInstruction('a', 'b'), text = (data) => document.createTextNode(data);
        \\for (const [what, empty, ...content] of [
        \\  ['no child', true], ['a comment', true, comment()], ['an empty text', true, text('')], ['three of them', true, text(''), text(''), text('')],
        \\  ['an empty text between comments', true, comment(), text(''), pi(), comment()],
        \\  ['white space', false, text(' ')], ['a new line', false, text('\n')], ['a word after an empty text', false, text(''), text('a')],
        \\  ['a word before one', false, text('a'), text('')], ['an element after one', false, text(''), make('b')],
        \\  ['a lone half of a pair', false, text('\ud800')],
        \\]) { page(...content); check(what, empty); }
        \\// append() and prepend() make a Text of any string.
        \\page(); check('nothing', true); p.append(''); check("append('')", true); p.prepend(''); check("prepend('')", true); p.append('a'); check("append('a')", false);
        \\p.lastChild.remove(); check('the only text with data removed from two empty ones', true);
        \\p.append(make('b')); check('an element beside two empty texts', false); p.lastChild.remove(); check('it removed', true);
        \\p.firstChild.remove(); check('one empty text removed', true); p.normalize(); check('normalize()', true);
        \\// A CDATA section, in a document that has them.
        \\const xml = new DOMParser().parseFromString('<r><p/><p><![CDATA[a]]></p><p/></r>', 'text/xml');
        \\xml.documentElement.firstChild.append(xml.createCDATASection('')); xml.documentElement.lastChild.append(xml.createCDATASection(' '));
        \\const found = Array.from(xml.documentElement.children, (e) => e.matches(':empty')).join();
        \\if (found !== 'true,false,false') faults.push('of three with a CDATA section, :empty are ' + found);
        \\end();
    );
}

test ":empty counts a text or a CDATA section by its data, and no comment" {
    try helpers.onFreshThread(emptyTextIsNoContent);
}

/// Every way to write the text of `p`, from styles that were read. With `held`, script holds the Text all along; without, the
/// ways that do not name it find one that nobody holds.
const writers =
    \\globalThis.write = (from, to, held) => {
    \\  const range = (t) => { const r = document.createRange(); r.selectNodeContents(t); return r; };
    \\  const ways = {
    \\    'data': (t) => { t.data = to; },
    \\    'nodeValue': (t) => { t.nodeValue = to; },
    \\    'nodeValue = null': to === '' && ((t) => { t.nodeValue = null; }),
    \\    'textContent of the text': (t) => { t.textContent = to; },
    \\    'replaceData': (t) => { t.replaceData(0, t.length, to); },
    \\    'appendData': (t) => { if (!to.startsWith(from)) t.data = ''; t.appendData(to.startsWith(from) ? to.slice(from.length) : to); },
    \\    'insertData': from === '' && ((t) => { t.insertData(0, to); }),
    \\    'deleteData': to === '' && ((t) => { t.deleteData(0, t.length); }),
    \\    'deleteContents()': to === '' && ((t) => { range(t).deleteContents(); }),
    \\    'extractContents()': to === '' && ((t) => { range(t).extractContents(); }),
    \\    'splitText(0) and its second half removed': to === '' && ((t) => { t.splitText(0).remove(); }),
    \\    'an observed text': (t) => { new MutationObserver(() => {}).observe(p, { characterData: true, childList: true, subtree: true }); t.data = to; },
    \\    'a text with a range in it': (t) => { globalThis.kept_range = range(t); t.data = to; },
    \\    'textContent': () => { p.textContent = to; },
    \\    'innerText': () => { p.innerText = to; },
    \\    'innerHTML': () => { p.innerHTML = to; },
    \\    'replaceChildren()': () => { p.replaceChildren(to); },
    \\    'replaceWith()': (t) => { t.replaceWith(to); },
    \\    'replaceChild()': (t) => { p.replaceChild(document.createTextNode(to), t); },
    \\  };
    \\  for (const [way, act] of Object.entries(ways)) if (act) {
    \\    page(from); check('a text ' + JSON.stringify(from), from === '');
    \\    globalThis.t = held ? p.firstChild : null;
    \\    act(act.length ? p.firstChild : null);
    \\    const now = p.textContent;
    \\    if (now !== to) faults.push(way + ' made ' + JSON.stringify(now));
    \\    check(way + ' from ' + JSON.stringify(from) + ' to ' + JSON.stringify(to) + (held ? ', a text script holds' : ''), to === '');
    \\  }
    \\};
;

fn textLosesItsData() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(start ++ writers);
    try page.run("for (const held of [true, false]) for (const from of ['a', 'words of more than eight bytes', ' ']) write(from, '', held); end();");
}

test "a text whose data goes makes its parent :empty: its style, a later sibling's and a :has()'s, by every writer" {
    try helpers.onFreshThread(textLosesItsData);
}

fn textGetsItsData() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(start ++ writers);
    try page.run("for (const held of [true, false]) for (const to of ['a', 'words of more than eight bytes', ' ']) write('', to, held); end();");
    // And from data to other data, by the same writers.
    try page.run("for (const held of [true, false]) for (const to of ['ab', 'words of more than eight bytes', ' ']) write('a', to, held); end();");
}

test "a text that gets its first data ends its parent's :empty: its style, a later sibling's and a :has()'s, by every writer" {
    try helpers.onFreshThread(textGetsItsData);
}

fn parserFillsAText() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // "Insert a character": into the Text that is just before the place, whose data script took.
    try page.run(
        \\const d = document.body.appendChild(document.createElement('iframe')).contentDocument;
        \\d.open(); d.write('<!doctype html><style>p:empty { margin-top: 1px } section:has(p:empty) { margin-top: 5px }</style><section><p>x');
        \\const p = d.querySelector('p'), said = [], say = () => said.push([p, p.parentNode].map((e) => d.defaultView.getComputedStyle(e).marginTop).join(' '));
        \\say(); p.firstChild.data = ''; say(); d.write('y'); say();
        \\if (p.childNodes.length !== 1 || p.textContent !== 'y') throw new Error('the parser made ' + p.innerHTML);
        \\p.firstChild.data = ''; d.write('z</p>'); say(); d.close();
        \\if (said.join() !== '16px 0px,1px 5px,16px 0px,16px 0px') throw new Error(said.join());
    );
}

test "the parser's characters end the :empty of a text that script emptied" {
    try helpers.onFreshThread(parserFillsAText);
}

fn documentOf(page: helpers.Page) *runtime.Instance {
    return page.browser.current_context.?.document_instance.?;
}

/// How many styles (elements and pseudo-elements) `source` resolved.
fn resolutionsDuring(page: helpers.Page, source: []const u8) !u64 {
    const realm = documentOf(page).ctx;
    const before = dom.animations.effect_stack.nextStyleSerial(realm);
    if (before == 0) return error.NoStyleSerialCounter;
    try page.run(source);
    return dom.animations.effect_stack.nextStyleSerial(realm) - before - 1;
}

fn onlyWhatReadsItIsResolved() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>p:empty { margin-top: 1px } p:empty + q { margin-top: 2px } li { transition: opacity 1s }</style>';
        \\document.body.innerHTML = '<ul>' + '<li><b>one</b> <i>two</i></li>'.repeat(300) + '</ul><section><p id=p>x</p><q id=q></q><q></q></section>';
        \\globalThis.p = document.getElementById('p'); globalThis.q = document.getElementById('q'); globalThis.t = p.firstChild; globalThis.far = document.querySelector('b').firstChild;
        \\globalThis.frame = () => { document.querySelector('ul').clientHeight; };
        \\globalThis.is = (top, beside) => { const now = getComputedStyle(p).marginTop + ' ' + getComputedStyle(q).marginTop; if (now !== top + ' ' + beside) throw new Error(now); };
        \\frame(); is('16px', '0px');
    );
    const Step = struct { []const u8, u64, u64 };
    for ([_]Step{
        // Data for other data, in a paragraph that :empty reads and in an element that it does not.
        .{ "t.data = 'y'; frame();", 0, 0 },
        .{ "t.data = 'words of more than eight bytes'; p.textContent = 'z'; frame();", 0, 0 },
        .{ "far.data = ''; frame(); far.data = 'one'; frame();", 0, 0 },
        // The paragraph's own text goes and comes back: the paragraph, and the element after it with its two quotation marks.
        .{ "t = p.firstChild; t.data = ''; frame();", 1, 4 },
        .{ "is('1px', '2px'); t.data = 'back'; frame();", 1, 4 },
        // It goes and is back before anything is read.
        .{ "is('16px', '0px'); t.data = ''; t.data = 'again'; frame();", 0, 4 },
        // Beside data of another text's nothing turns on it.
        .{ "is('16px', '0px'); p.append('more'); frame(); t.data = ''; frame(); t.data = 'again'; frame();", 0, 0 },
        .{ "p.lastChild.remove(); p.append('', ''); frame();", 0, 0 },
        .{ "t.remove(); frame();", 1, 4 },
        .{ "is('1px', '2px'); p.append(''); p.firstChild.remove(); frame();", 0, 0 },
        .{ "is('1px', '2px'); p.append(t); frame();", 1, 4 },
    }) |step| {
        const count = try resolutionsDuring(page, step[0]);
        if (count < step[1] or count > step[2]) std.debug.print("{s} resolved {d} styles, not {d} to {d}\n", .{ step[0], count, step[1], step[2] });
        try std.testing.expect(count >= step[1] and count <= step[2]);
    }
    try page.run("is('16px', '0px');");
}

test "a text's data resolves the styles that read :empty when it comes or goes, and none when it is other data" {
    try helpers.onFreshThread(onlyWhatReadsItIsResolved);
}

fn manyChangesAtRandom() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(start);
    try page.run(
        \\let seed = 850;
        \\const rand = (n) => (seed = (Math.imul(seed, 1103515245) + 12345) >>> 0, (seed >>> 8) % n), pick = (list) => list[rand(list.length)];
        \\document.body.innerHTML = ('<div><section><h6></h6>' + '<p></p><q></q>'.repeat(3) + '<u></u></section></div>').repeat(3);
        \\const paragraphs = Array.from(document.querySelectorAll('p')), all = Array.from(document.body.querySelectorAll('*')), held = [];
        \\const datas = ['', '', 'a', ' ', 'more than eight bytes of it'];
        \\const own = getComputedStyle(document.body.appendChild(document.createElement('h6'))).marginTop;
        \\// What the selectors mean, asked of the tree by script.
        \\const blank = (e) => !Array.from(e.childNodes).some((n) => n.nodeType === 1 || n.nodeType === 3 && n.data !== '');
        \\const wanted = {
        \\  p: (e) => blank(e) ? '1px' : '4px',
        \\  q: (e) => blank(e.previousElementSibling) ? '2px' : '0px',
        \\  u: (e) => Array.from(e.parentNode.children).some((n) => n.localName === 'p' && blank(n)) ? '3px' : '0px',
        \\  section: (e) => Array.from(e.children).some((n) => n.localName === 'p' && blank(n)) ? '5px' : '0px',
        \\  h6: (e) => blank(e.nextElementSibling) ? '6px' : own,
        \\  div: (e) => Array.from(e.firstChild.children).some((n) => !blank(n)) ? '7px' : '0px',
        \\};
        \\let flips = 0;
        \\for (let step = 0; step < 1500 && faults.length < 6; step++) {
        \\  const p = pick(paragraphs), before = blank(p), child = p.childNodes.length ? p.childNodes[rand(p.childNodes.length)] : null, data = pick(datas);
        \\  const acts = [
        \\    () => { if (child && child.data !== undefined) child.data = data; }, () => { if (child && child.data !== undefined) child.nodeValue = data; },
        \\    () => { if (child && child.appendData) child.appendData(data); }, () => { if (child && child.deleteData) child.deleteData(0, rand(3)); },
        \\    () => { p.textContent = data; }, () => { p.append(data); }, () => { p.prepend(document.createComment(data)); }, () => { if (child) child.remove(); },
        \\    () => { p.normalize(); }, () => { if (rand(4) === 0) p.append(document.createElement('b')); }, () => { if (held.length) p.replaceChildren(held.shift()); }, () => { if (child) held.push(child); },
        \\  ];
        \\  const at = rand(acts.length); acts[at]();
        \\  if (blank(p) !== before) flips++;
        \\  if (p.matches(':empty') !== blank(p)) faults.push('step ' + step + ', ' + acts[at] + ': matches() says ' + !blank(p));
        \\  // Some changes stand unread, and some are read by one element.
        \\  const readers = pick([[], [pick(all)], all]);
        \\  for (const e of readers) {
        \\    const now = top_of(e), want = wanted[e.localName](e);
        \\    if (now !== want) faults.push('step ' + step + ', ' + acts[at] + ': ' + e.localName + ' has ' + now + ', not ' + want);
        \\  }
        \\}
        \\if (flips < 150) faults.push('only ' + flips + ' changes of an emptiness');
        \\end();
    );
}

test "after any run of changes to the texts, comments and elements of nine paragraphs, each style that reads :empty says what the tree does" {
    try helpers.onFreshThread(manyChangesAtRandom);
}
