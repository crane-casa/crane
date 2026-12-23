//! ins653 (GitHub #963): the markup that a component gives its shadow root by innerHTML is read by the short parse, as an
//! element's is (html.dom_parser listForInsertion), and comes to the root at one look (dom.mutation replaceAllDirectly).
//!
//! The text is read as the host's children are; that is all the host says. The nodes are the shadow root's: in its registry,
//! which may be another than the host's or none, and in its tree, whose names it finds. Whether it is empty is asked of the
//! root, and a host nearly always has children of its own.
//!
//! - The short parse is taken: every node but the one that is inserted is linked as a list's.
//! - What it does not take is read by the general parser and does what it does there: a slot, a style sheet, a custom element.
//! - A custom element is the host of most shadow roots, and its own markup is read as a div's: "in body", as that of every
//!   element whose name the parser treats as no other.
//! - 400 random texts, given to two hosts of each kind, one by innerHTML and one by setHTMLUnsafe(), which the general parser
//!   reads: the trees, the registries, the slots, the styles, the controls' forms - a host may be in one, and no control of its
//!   shadow tree is that one's - and what an observer and a slotchange listener hear are the same.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const native_read_page = @import("native_read_page.zig");

const Page = native_read_page.Page;

fn run(page: Page, source: []const u8) !void {
    const held = try page.browser.evaluateScript(source);
    held.release();
}

fn expectText(page: Page, expected: []const u8, source: []const u8) !void {
    const found = try page.browser.current_context.?.evaluateScriptToString(source, testing.allocator);
    defer testing.allocator.free(found);
    try testing.expectEqualStrings(expected, found);
}

/// How many nodes were linked as a list's while `source` ran.
fn linksOf(page: Page, source: []const u8) !u64 {
    var links: u64 = 0;
    const counting = dom.mutation.cloned_appends.overrideForTest(&links);
    defer counting.restore();
    try run(page, source);
    return links;
}

const page_start =
    \\globalThis.host = (options = {}, name = 'div') => { const h = document.createElement(name); h.innerHTML = '<i slot="a">1</i>light'; h.attachShadow({ mode: 'open', ...options }); return h; };
    \\globalThis.markup = '<p id="top" class="x">one <b>two</b></p>';
;

fn byTheShortParse(page: Page) !void {
    try run(page, page_start);
    inline for (.{ "div", "x-host" }) |name| {
        errdefer std.debug.print("the host is a {s}\n", .{name});
        try inTheRootOf(page, name);
        try run(page, "h.remove()");
    }
}

fn inTheRootOf(page: Page, comptime name: []const u8) !void {
    // One root of four nodes: the three under it are linked as a list's, and it is inserted.
    try run(page, "globalThis.h = host({}, '" ++ name ++ "'); globalThis.s = h.shadowRoot;");
    try testing.expectEqual(@as(u64, 3), try linksOf(page, "s.innerHTML = markup"));
    try expectText(page, "<p id=\"top\" class=\"x\">one <b>two</b></p>|true|true|false|2",
        \\[s.innerHTML, s.getElementById('top') === s.firstChild, s.firstChild.lastChild.getRootNode() === s, s.firstChild.isConnected, h.childNodes.length].join('|')
    );
    // In the place of what is there: several, by way of a fragment.
    try testing.expectEqual(@as(u64, 4), try linksOf(page, "globalThis.was = s.firstChild; s.innerHTML = 'five<i>six</i><u></u>'"));
    try expectText(page, "five<i>six</i><u></u>|3|true|true", "[s.innerHTML, s.childNodes.length, was.parentNode === null, s.getElementById('top') === null].join('|')");
    // Shown: its nodes come to the document with it, or after it.
    try run(page, "document.body.append(h);");
    try testing.expectEqual(@as(u64, 3), try linksOf(page, "s.innerHTML = markup"));
    try expectText(page, "true|true|true", "[s.firstChild.isConnected, s.firstChild.lastChild.firstChild.isConnected, document.getElementById('top') === null].join('|')");
    try testing.expectEqual(@as(u64, 0), try linksOf(page, "s.innerHTML = ''"));
    try expectText(page, "0", "s.childNodes.length");
}

test "a shadow root's markup is read by the short parse, whatever its host has" {
    try native_read_page.onPage(byTheShortParse);
}

fn ofACustomElement(page: Page) !void {
    try run(page, page_start ++ "customElements.define('x-own', class extends HTMLElement { constructor() { super(); this.attachShadow({ mode: 'open' }).innerHTML = markup; } });");
    try testing.expectEqual(@as(u64, 3), try linksOf(page, "globalThis.own = document.createElement('x-own')"));
    try expectText(page, "<p id=\"top\" class=\"x\">one <b>two</b></p>", "own.shadowRoot.innerHTML");
    inline for (.{ "div", "x-none", "x-own", "blink" }) |name| {
        errdefer std.debug.print("{s}\n", .{name});
        try run(page, "globalThis.e = document.createElement('" ++ name ++ "')");
        try testing.expect(try linksOf(page, "e.innerHTML = markup") >= 3);
        try expectText(page, "<p id=\"top\" class=\"x\">one <b>two</b></p>", "e.innerHTML");
    }
    // The markup is read as the local name says, whatever the prefix; and a name in capitals is no table's.
    try expectText(page, "same",
        \\(() => { const xhtml = 'http://www.w3.org/1999/xhtml', texts = ['<tr><td>a</td></tr>b', '<td>a</td>', '<li>a<li>b', '<option>a</option>c', '<p>a<div>b</p>c', 'a &lt; b', '<b><p>x</b>y</p>', '<svg><a></a></svg>', '<x-in><tr></tr></x-in>', '</p>x', '<a><a>y</a></a>', '<!-- c --> <i>'];
        \\for (const [name, like] of [['x-none', 'div'], ['nothing', 'div'], ['TABLE', 'div'], ['p:table', 'table'], ['p:tr', 'tr'], ['p:td', 'td'], ['p:div', 'div'], ['p:x-none', 'div'], ['p:select', 'select'], ['p:textarea', 'textarea'], ['p:script', 'script']])
        \\  for (const t of texts) { const a = document.createElementNS(xhtml, name), b = document.createElement(like); a.innerHTML = t; b.innerHTML = t; const [x, y] = [a, b].map((e) => new XMLSerializer().serializeToString(e).replace(/^<[^>]*>|<[^>]*>$/g, '')); if (x !== y) return name + ' ' + t + ': ' + x + ' and not ' + y; }
        \\return 'same'; })()
    );
}

test "a custom element's markup, and its shadow root's, is read by the short parse" {
    try native_read_page.onPage(ofACustomElement);
}

fn itsOwnRegistry(page: Page) !void {
    try run(page, page_start);
    // The document's, none, and one that the host has not.
    try expectText(page, "true true true",
        \\(() => { const scoped = new CustomElementRegistry(); scoped.define('x-in', class extends HTMLElement { constructor() { super(); this.from = 'scoped'; } });
        \\return [customElements, null, scoped].map((registry) => {
        \\  const h = host({ customElementRegistry: registry }), s = h.shadowRoot; document.body.append(h);
        \\  s.innerHTML = '<p>a<b></b></p><u></u>';
        \\  const plain = [...s.querySelectorAll('*')], first = plain.length === 3 && plain.every((e) => e.customElementRegistry === registry);
        \\  s.innerHTML = '<p><x-in></x-in></p>';
        \\  return first && s.querySelector('x-in').customElementRegistry === registry && (s.querySelector('x-in').from === 'scoped') === (registry === scoped) && h.customElementRegistry === customElements;
        \\}).join(' '); })()
    );
}

test "what a shadow root's markup makes is in the root's registry, not in its host's" {
    try native_read_page.onPage(itsOwnRegistry);
}

fn whatTheGeneralParserReads(page: Page) !void {
    try run(page, page_start);
    // A slot takes the host's children of its name, in no document and in one; and a style sheet is the shadow tree's.
    try expectText(page, "true true rgb(1, 2, 3) rgb(0, 0, 0)",
        \\(() => { const h = host(), s = h.shadowRoot; s.innerHTML = '<div><slot name="a"></slot></div><slot></slot>';
        \\const took = () => h.firstChild.assignedSlot === s.querySelector('slot[name=a]') && h.lastChild.assignedSlot === s.lastChild;
        \\const before = took(); document.body.append(h); s.innerHTML = '<p>x</p>'; const none = h.firstChild.assignedSlot === null; s.innerHTML = '<slot></slot><slot name="a"></slot>';
        \\const after = none && h.firstChild.assignedSlot === s.lastChild && h.lastChild.assignedSlot === s.firstChild;
        \\s.innerHTML = '<style>b { color: rgb(1, 2, 3) }</style><b>x</b>'; const styled = getComputedStyle(s.lastChild).color;
        \\s.innerHTML = '<b>x</b>'; return [before, after, styled, getComputedStyle(s.lastChild).color].join(' '); })()
    );
    // A template with a mode is an element in innerHTML's markup, as for an element's.
    try expectText(page, "TEMPLATE true 1", "(() => { const s = host().shadowRoot; s.innerHTML = '<div><template shadowrootmode=open><b></b></template></div>'; const d = s.firstChild; return [d.firstChild.nodeName, d.shadowRoot === null, d.firstChild.content.childNodes.length].join(' '); })()");
}

test "a slot, a style sheet and a template in a shadow root's markup do what the general parser has them do" {
    try native_read_page.onPage(whatTheGeneralParserReads);
}

const compare =
    \\globalThis.seed = 20261223; globalThis.rand = (n) => { seed = (seed * 1103515245 + 12345) & 0x7fffffff; return (seed >> 8) % n; };
    \\const tags = ['p', 'b', 'i', 'u', 'span', 'div', 'section', 'ul', 'li', 'h2', 'a', 'em', 'table', 'tr', 'td'], names = ['id="k"', 'class="x y"', 'slot="a"', 'data-n="1"', 'title="a &amp; b"'];
    \\const text = () => ['one', ' ', 'a &lt; b', 'two &eacute;', '\n', ''][rand(6)];
    \\const some = (depth) => { let out = ''; for (let k = rand(4); k >= 0; k--) {
    \\  const what = rand(12);
    \\  if (what < 3 || depth > 3) out += text();
    \\  else if (what === 3) out += '<slot' + ['', ' name="a"', ' name="b"'][rand(3)] + '>' + (rand(3) ? '' : 'none') + '</slot>';
    \\  else if (what === 4) out += '<br>';
    \\  else if (what === 5) out += ['<x-told></x-told>', '<input name="n">', '<button>b</button>'][rand(3)];
    \\  else if (what === 7 && !rand(4)) out += '<form>' + some(depth + 1) + '</form>';
    \\  else if (what === 6 && !rand(3)) out += '<style>b { color: rgb(' + rand(9) + ', 2, 3) }</style>';
    \\  else { const tag = tags[rand(tags.length)]; out += '<' + tag + (rand(3) ? '' : ' ' + names[rand(names.length)]) + '>' + some(depth + 1) + (rand(20) ? '</' + tag + '>' : ''); }
    \\} return out; };
    \\customElements.define('x-told', class extends HTMLElement { connectedCallback() { this.told = (this.told ?? '') + 'in'; } disconnectedCallback() { this.told += 'out'; } });
    \\const scoped = new CustomElementRegistry(); scoped.define('x-told', class extends HTMLElement { connectedCallback() { this.told = 'scoped'; } });
    \\const dump = (n, root) => n.nodeType === 3 ? JSON.stringify(n.data) : n.nodeName + '[' + [...(n.attributes ?? [])].map((a) => a.name + '=' + a.value) + (n.form === undefined ? '' : n.form ? n.form.childNodes.length + 'form' : 'formless') + ',' + [customElements, null, scoped].indexOf(n.customElementRegistry ?? null)
    \\  + (n.told ?? '') + (n.isConnected ? '+' : '') + (n.localName === 'slot' ? '<' + n.assignedNodes().map((a) => a.nodeName) : '') + (n.localName === 'b' && n.isConnected ? getComputedStyle(n).color : '') + ']' + [...n.childNodes].map((c) => dump(c, root)).join('');
    \\globalThis.both = async (rounds) => {
    \\  for (let k = 0; k < rounds; k++) {
    \\    const kind = ['div', 'section', 'p', 'span', 'h1', 'x-told', 'x-none', 'x-none'][rand(8)], registry = [customElements, null, scoped][rand(3)], shown = rand(2), inForm = rand(3) ? 1 : 0, texts = [some(0), some(0), some(0)];
    \\    const [a, b] = ['innerHTML', 'setHTMLUnsafe'].map((how) => {
    \\      const h = host({ customElementRegistry: registry }, kind), s = h.shadowRoot, heard = [], observer = rand(1) || new MutationObserver((all) => heard.push(...all.map((r) => r.addedNodes.length + ':' + r.removedNodes.length)));
    \\      if (k % 3 === 0) observer.observe(s, { childList: true, subtree: true });
    \\      s.addEventListener('slotchange', (e) => heard.push('slot ' + e.target.name));
    \\      const place = [document.createElement('form'), document.createElement('div')][inForm]; place.append(h); if (shown) document.body.append(place);
    \\      return { h, s, heard, observer, give: (t) => how === 'innerHTML' ? s.innerHTML = t : s.setHTMLUnsafe(t) };
    \\    });
    \\    for (const t of texts) {
    \\      a.give(t); b.give(t); await null; await null;
    \\      const [x, y] = [a, b].map((one) => [...one.s.childNodes].map((n) => dump(n, one.s)).join('') + '|' + [...one.h.childNodes].map((n) => n.assignedSlot?.name ?? 'none') + '|' + one.heard + '|' + (one.s.getElementById('k')?.nodeName ?? 'none'));
    \\      if (x !== y) return k + ': ' + t + '\n' + x + '\n' + y;
    \\    }
    \\    a.h.parentNode.remove(); b.h.parentNode.remove();
    \\  }
    \\  return 'same';
    \\};
;

fn randomMarkup(page: Page) !void {
    try run(page, page_start);
    try run(page, compare);
    try run(page, "globalThis.answer = ''; both(400).then((r) => answer = r, (e) => answer = 'threw ' + e);");
    const give_up = @import("give_up");
    const deadline = give_up.Deadline.default();
    while (true) {
        _ = try page.browser.runEventLoopBlocking(20);
        const found = try page.browser.current_context.?.evaluateScriptToString("answer", testing.allocator);
        defer testing.allocator.free(found);
        if (found.len == 0 and !deadline.expired()) continue;
        return testing.expectEqualStrings("same", found);
    }
}

test "400 random texts make the same shadow tree by the short parse as by the general parser" {
    try native_read_page.onPage(randomMarkup);
}
