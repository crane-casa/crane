//! Lane ins653 (GitHub #758, #653): what a page has of a template's contents once it took a copy of them, with
//! `importNode(content, true)`, or with `content.cloneNode(true)` and an insertion that adopts it. The copies of plain elements
//! and texts are made from their sources, in whichever document they are for (src/dom/node_copy.zig), and every other one by
//! "create an element"; this test holds the two ways, and a tree the parser made in the page, to one result.
//!
//! A template with one of each: plain elements, a style attribute, custom elements by their name and by `is`, a comment, a
//! template of its own, a slot, SVG, a control, two scripts, a declarative shadow root that may be cloned.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;

const pattern =
    \\globalThis.heard = [];
    \\const told = (Base) => class extends Base { constructor() { super(); heard.push('new ' + (this.id || this.localName)); } connectedCallback() { heard.push('in ' + (this.id || this.localName)); } };
    \\customElements.define('x-t', told(HTMLElement)); customElements.define('x-p', told(HTMLParagraphElement), { extends: 'p' });
    \\const written = '<section style="margin-left: 3px" class="a b" title="t"><x-t id="one"><b>in</b></x-t><p is="x-p" id="two">text<!--note--></p>'
    \\  + '<template><i>deep</i></template><slot name="s"></slot><svg viewBox="0 0 1 1"><path d="M0 0"></path></svg><input value="v"><x-later id="three"></x-later>'
    \\  + '<script>heard.push("never")<\/script></section>tail';
    \\globalThis.pattern = doc.createElement('template'); pattern.innerHTML = written;
    \\const asWritten = pattern.innerHTML === written;
    \\// The parser marked its script as started, and every copy of it is. One that script made runs in each copy that is inserted.
    \\pattern.content.append(Object.assign(pattern.content.ownerDocument.createElement('script'), { textContent: 'heard.push("ran")' }));
    \\globalThis.markup = pattern.innerHTML;
    \\globalThis.html = (f) => { const box = doc.createElement('template'); box.content.append(f.cloneNode(true)); return box.innerHTML; };
    \\globalThis.nodes = (root) => { const w = doc.createTreeWalker(root), out = []; while (w.nextNode()) out.push(w.currentNode); return out; };
    \\asWritten && heard.length === 0 ? 'ok' : pattern.innerHTML + heard
;

/// Each node of `f` is the page's, and every element's registry too; the text of it is the template's.
const whole =
    \\globalThis.check = (f, what) => {
    \\  const all = nodes(f), of = nodes(pattern.content);
    \\  if (all.length !== of.length || of.length !== 18) return what + ': ' + all.length + ' nodes for ' + of.length;
    \\  for (let i = 0; i < all.length; i++) {
    \\    const n = all[i], s = of[i];
    \\    if (n === s || n.nodeType !== s.nodeType || n.nodeName !== s.nodeName || n.nodeValue !== s.nodeValue) return what + ': ' + n.nodeName + ' for ' + s.nodeName;
    \\    if (n.ownerDocument !== doc) return what + ': the document of ' + n.nodeName;
    \\    if (n.nodeType === 1 && n.customElementRegistry !== customElements) return what + ': the registry of ' + n.nodeName;
    \\    if (n.nodeType === 1 && [...n.attributes].map((a) => a.name + '=' + a.value).join() !== [...s.attributes].map((a) => a.name + '=' + a.value).join()) return what + ': the attributes of ' + n.nodeName;
    \\  }
    \\  const section = f.firstChild, inner = section.querySelector('template');
    \\  if (section.style.marginLeft !== '3px' || !section.classList.contains('b')) return what + ': the style or the classes';
    \\  if (inner.content.firstChild.textContent !== 'deep' || inner.content.ownerDocument !== pattern.content.ownerDocument) return what + ': the template inside';
    \\  if (section.querySelector('input').value !== 'v' || !(section.querySelector('path') instanceof SVGElement)) return what + ': the control or the drawing';
    \\  return '';
    \\};
    \\'ok'
;

test "a template's contents imported, and cloned and inserted, are the page's own, with the callbacks of its custom elements in tree order" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(pattern);
    try fixture.expectOk(whole);
    // importNode: the copies have the page's registry at once, and are upgraded before it returns.
    try fixture.expectOk(
        \\globalThis.f = doc.importNode(pattern.content, true);
        \\check(f, 'imported') || (heard.join() === 'new one,new two' ? 'ok' : heard.join())
    );
    try fixture.expectOk("heard.length = 0; el.append(f); heard.join() === 'ran,in one,in two' ? 'ok' : heard.join()");
    // cloneNode: the copies are the inert document's, and nobody's; the insertion adopts and upgrades them.
    try fixture.expectOk(
        \\heard.length = 0; globalThis.g = pattern.content.cloneNode(true);
        \\const loose = nodes(g).every((n) => n.ownerDocument === pattern.content.ownerDocument && (n.nodeType !== 1 || n.customElementRegistry === null));
        \\globalThis.kept = { firstChild: g.firstChild };
        \\loose && heard.length === 0 ? 'ok' : 'heard ' + heard
    );
    try fixture.expectOk(
        \\el.replaceChildren(g);
        \\const said = heard.join(), section = el.firstChild;
        \\const f = doc.createDocumentFragment(); f.append(...el.childNodes);
        \\check(f, 'cloned') || (said === 'ran,new one,in one,new two,in two' && section === kept.firstChild ? 'ok' : said)
    );
    // The template is as it was, and gives the next copy.
    try fixture.expectOk("pattern.innerHTML === markup && html(doc.importNode(pattern.content, true)) === markup && html(pattern.content.cloneNode(true)) === markup ? 'ok' : pattern.innerHTML");
}

test "a copy for another document keeps nothing of the first: its attributes, its text and its registry are its own" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.t = doc.createElement('template'); t.innerHTML = '<p class=one title=t><b>a text that is longer than a word</b></p>';
        \\globalThis.copies = [doc.importNode(t.content, true), t.content.cloneNode(true), doc.importNode(t.content.firstChild, true), t.content.firstChild.cloneNode(true)];
        \\for (const c of copies) { const p = c.localName ? c : c.firstChild; p.className = 'two'; p.removeAttribute('title'); p.setAttribute('data-x', '1'); p.firstChild.firstChild.data = 'other'; }
        \\t.innerHTML === '<p class="one" title="t"><b>a text that is longer than a word</b></p>' && copies.every((c) => (c.localName ? c : c.firstChild).outerHTML === '<p class="two" data-x="1"><b>other</b></p>') ? 'ok' : t.innerHTML
    );
    // A node alone, a shallow copy, and one out of the page into a document with no registry and back.
    try fixture.expectOk(
        \\const away = doc.implementation.createHTMLDocument(''), p = t.content.firstChild;
        \\const shallow = doc.importNode(p), out = away.importNode(el, true), back = doc.importNode(out, true);
        \\!shallow.firstChild && shallow.title === 't' && shallow.ownerDocument === doc && shallow.customElementRegistry === customElements
        \\  && out.ownerDocument === away && out.lastChild.customElementRegistry === null && out.outerHTML === el.outerHTML
        \\  && back.ownerDocument === doc && back.lastChild.customElementRegistry === customElements && back.outerHTML === el.outerHTML ? 'ok' : out.outerHTML
    );
    // A scoped registry is the fallback of a node that has none, and no one else's.
    try fixture.expectOk(
        \\const scoped = new CustomElementRegistry(); let made = 0;
        \\scoped.define('x-s', class extends HTMLElement { constructor() { super(); made++; } });
        \\t.innerHTML = '<p><x-s></x-s></p>';
        \\const given = doc.importNode(t.content, { customElementRegistry: scoped }), own = doc.importNode(el, { customElementRegistry: scoped });
        \\given.firstChild.customElementRegistry === scoped && given.firstChild.firstChild.customElementRegistry === scoped && made === 1
        \\  && own.customElementRegistry === customElements && own.lastChild.customElementRegistry === customElements ? 'ok' : String(made)
    );
}

test "the declarative shadow root of a template's host is copied with it, where it may be cloned" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\const t = doc.createElement('template');
        \\t.setHTMLUnsafe('<div id=h><template shadowrootmode=open shadowrootclonable><p>in <slot></slot></p></template><b>light</b></div>');
        \\const host = t.content.firstChild;
        \\globalThis.copies = [doc.importNode(t.content, true).firstChild, t.content.cloneNode(true).firstChild];
        \\el.append(copies[1]);
        \\host.shadowRoot && copies.every((c) => c.shadowRoot && c.shadowRoot !== host.shadowRoot && c.shadowRoot.innerHTML === '<p>in <slot></slot></p>'
        \\  && c.shadowRoot.ownerDocument === doc && c.shadowRoot.firstChild.ownerDocument === doc && c.firstChild.textContent === 'light') ? 'ok' : 'a shadow root is missing'
    );
}
