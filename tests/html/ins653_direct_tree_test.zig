//! Lane ins653 (GitHub #653): a node that comes to an element, or goes from it, with a few nodes under it at most, where
//! nobody is told - no observer, no custom element, no step of a node's kind - is inserted or removed by the binding's
//! direct path (engines/v8 direct_members.zig; the list is codegen's): `appendChild`, `insertBefore`, `removeChild`,
//! `replaceChild` and `remove`, and with one node for an argument `append`, `prepend`, `before`, `after`, `replaceWith` and
//! `replaceChildren`.
//!
//! The direct path only leaves work out, so the first test counts that it engaged, once a call and outside the
//! DOM-algorithm bracket, and the next two that it did not where somebody is to be told or the standard throws: there the
//! generic callback runs from its first step, and what it does is seen by the page. Every question the direct path asks
//! (src/dom/mutation.zig insertDirectly, removeDirectly) has a case of its own there. The last test compares: thousands of
//! mixed changes on two documents, one of which never takes the direct path, and then everything a page can read of the two.
const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const runtime = @import("runtime");
const dom = @import("dom");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

/// Statements with one or more changes, how many, and what the page reads of them.
const Direct = struct { []const u8, i64 };

const direct_changes = [_]Direct{
    // An element, a Text and a Comment come last, and go by `remove`.
    .{ "const n = doc.createElement('i'); if (el.appendChild(n) === n && n.parentNode === el && el.lastChild === n && n.isConnected) k++; n.remove(); if (n.parentNode || n.isConnected || el.childNodes.length !== 3) k--;", 2 },
    .{ "const n = doc.createTextNode('new'); if (el.appendChild(n) === n && el.textContent === 'onetwothreenew') k++; n.remove(); if (el.textContent !== 'onetwothree') k--;", 2 },
    .{ "const n = doc.createComment('c'); if (el.appendChild(n) === n && el.lastChild === n) k++; n.remove(); if (el.lastChild === n) k--;", 2 },
    // Before a child, first and in the middle; before null and undefined; out by `removeChild`.
    .{ "const n = doc.createElement('i'); if (el.insertBefore(n, span) === n && el.firstChild === n && n.nextSibling === span && span.previousSibling === n) k++; if (el.removeChild(n) !== n || el.firstChild !== span || span.previousSibling) k--;", 2 },
    .{ "const n = doc.createElement('i'), at = span.nextSibling; if (el.insertBefore(n, at) === n && span.nextSibling === n && at.previousSibling === n && el.childNodes[1] === n) k++; if (el.removeChild(n) !== n || span.nextSibling !== at || at.previousSibling !== span) k--;", 2 },
    .{ "const n = doc.createElement('i'); if (el.insertBefore(n, null) === n && el.lastChild === n) k++; el.removeChild(n);", 2 },
    .{ "const n = doc.createElement('i'); if (el.insertBefore(n, undefined) === n && el.lastChild === n) k++; el.removeChild(n);", 2 },
    // The same node again and again.
    .{ "if (el.appendChild(again) === again && el.lastChild === again) k++; el.removeChild(again);", 2 },
    // A parent in no document, a DocumentFragment, a parent that has no child yet.
    .{ "const n = doc.createElement('b'); if (inner.appendChild(n) === n && inner.firstChild === n && !n.isConnected) k++; inner.removeChild(n);", 2 },
    .{ "const n = doc.createTextNode('t'); if (loose.insertBefore(n, inner) === n && loose.firstChild === n) k++; loose.removeChild(n);", 2 },
    .{ "const p = doc.createElement('p'), n = doc.createTextNode('t'); p.appendChild(n); if (p.textContent === 't' && n.parentNode === p) k++;", 1 },
    // An element with attributes: its ID and its class are its document's while it is there.
    .{ "const n = copies[i]; n.id = 'in-' + i; el.appendChild(n); const there = doc.getElementById('in-' + i) === n && listed.length === 1 && listed[0] === n && doc.querySelector('.listed') === n; n.remove(); if (there && !doc.getElementById('in-' + i) && listed.length === 0) k++;", 3 },
    // `remove` of a node that has no parent does nothing.
    .{ "const n = doc.createElement('i'); n.remove(); if (n.parentNode === null) k++;", 1 },
    // A custom element that comes where it is not connected is told of nothing. One that goes may be a form's control.
    .{ "heard.length = 0; const n = customs[i]; inner.appendChild(n); if (n.parentNode === inner && heard.length === 0) k++; n.remove(); if (heard.length) k--;", 1 },
    // More arguments than the member takes.
    .{ "const n = doc.createElement('i'); if (el.appendChild(n, 1, {}) === n) k++; el.removeChild(n, 1);", 2 },
};

/// The members that take any number of nodes and texts, with one node, and replaceChild.
const direct_forms = [_]Direct{
    .{ "const n = doc.createElement('i'); if (el.append(n) === undefined && el.lastChild === n && n.isConnected) k++; n.remove(); if (el.childNodes.length !== 3) k--;", 2 },
    .{ "const n = doc.createTextNode('t'); if (el.prepend(n) === undefined && el.firstChild === n && n.nextSibling === span && span.previousSibling === n) k++; n.remove();", 2 },
    .{ "const p = doc.createElement('p'), n = doc.createComment('c'); p.prepend(n); if (p.firstChild === n && p.lastChild === n) k++;", 1 },
    .{ "const n = doc.createElement('i'); inner.append(n); if (inner.firstChild === n && !n.isConnected) k++; n.remove();", 2 },
    .{ "const n = doc.createElement('i'); if (span.before(n) === undefined && el.firstChild === n && n.nextSibling === span) k++; n.remove();", 2 },
    .{ "const n = doc.createElement('i'), at = span.nextSibling; at.before(n); if (span.nextSibling === n && at.previousSibling === n) k++; n.remove();", 2 },
    .{ "const n = doc.createElement('i'), at = span.nextSibling; if (span.after(n) === undefined && span.nextSibling === n && n.nextSibling === at) k++; n.remove();", 2 },
    .{ "const n = doc.createElement('i'); el.lastChild.after(n); if (el.lastChild === n) k++; n.remove();", 2 },
    // A node with no parent has nothing to be put beside, or replaced within.
    .{ "const a = doc.createElement('i'), b = doc.createElement('b'); a.before(b); a.after(b); a.replaceWith(b); if (!b.parentNode && !a.parentNode) k++;", 3 },
    // First, last and alone.
    .{ "const a = doc.createElement('i'), b = doc.createElement('b'); el.prepend(a); if (a.replaceWith(b) === undefined && el.firstChild === b && b.nextSibling === span && span.previousSibling === b && !a.parentNode && !a.isConnected && b.isConnected) k++; b.remove();", 3 },
    .{ "const a = doc.createElement('i'), b = doc.createTextNode('b'); el.append(a); a.replaceWith(b); if (el.lastChild === b && !a.parentNode && el.childNodes.length === 4) k++; b.remove();", 3 },
    .{ "const a = doc.createElement('i'), b = doc.createElement('b'); el.prepend(a); if (el.replaceChild(b, a) === a && el.firstChild === b && b.nextSibling === span && !a.isConnected) k++; el.removeChild(b);", 3 },
    .{ "const p = doc.createElement('p'), a = doc.createElement('i'), b = doc.createElement('b'); p.append(a); if (p.replaceChild(b, a) === a && p.firstChild === b && p.lastChild === b && !a.parentNode) k++;", 2 },
    // IDs and classes are the tree's while they are there.
    .{ "const a = copies[i], b = copies[(i + 1) % 100]; a.id = 'one-' + i; b.id = 'two-' + i; el.append(a); a.replaceWith(b); if (doc.getElementById('two-' + i) === b && !doc.getElementById('one-' + i) && listed.length === 1 && listed[0] === b) k++; b.remove();", 5 },
    // A node that has a parent goes from there first: a list put in another order, a node given to another parent.
    .{ "const last = el.lastChild; if (el.insertBefore(last, el.firstChild) === last && el.firstChild === last && last.nextSibling === span && el.childNodes.length === 3) k++; el.appendChild(last); if (el.lastChild !== last || el.firstChild !== span) k--;", 2 },
    .{ "const n = doc.createElement('i'); el.prepend(n); span.before(n); n.after(n); el.insertBefore(n, n); n.replaceWith(n); if (el.firstChild === n && n.nextSibling === span && el.childNodes.length === 4) k++; n.remove();", 6 },
    .{ "const text = el.textContent; el.appendChild(el.lastChild); if (el.childNodes.length === 3 && el.textContent === text) k++;", 1 },
    .{ "inner.append(again); el.append(again); const there = again.isConnected && !inner.firstChild; inner.append(again); if (there && !again.isConnected && inner.firstChild === again && el.childNodes.length === 3) k++; again.remove();", 4 },
    .{ "const a = copies[i]; a.id = 'moved'; el.append(a); const one = doc.getElementById('moved') === a; el.prepend(a); if (one && doc.getElementById('moved') === a && listed.length === 1) k++; inner.append(a); if (doc.getElementById('moved') || listed.length) k--; a.remove();", 5 },
    // The children of a DocumentFragment, which keeps none.
    .{ "const f = doc.createDocumentFragment(); f.append(doc.createElement('i')); f.append(doc.createTextNode('t')); if (el.appendChild(f) === f && !f.firstChild && el.childNodes.length === 5 && el.lastChild.data === 't' && el.lastChild.isConnected && el.lastChild.previousSibling.localName === 'i') k++; el.lastChild.remove(); el.lastChild.remove();", 5 },
    .{ "const f = doc.createDocumentFragment(); if (el.appendChild(f) === f && el.childNodes.length === 3) k++;", 1 },
    .{ "const f = doc.createDocumentFragment(); f.append(model.cloneNode(true)); f.append(model.cloneNode(true)); f.firstChild.id = 'one'; f.lastChild.id = 'two'; span.before(f); const [a, b] = el.children; if (a.id === 'one' && b.nextSibling === span && doc.getElementById('two') === b && b.firstChild.firstChild.isConnected) k++; a.remove(); b.remove(); if (doc.getElementById('one') || el.firstChild !== span) k--;", 7 },
    .{ "const f = doc.createDocumentFragment(), p = doc.createElement('p'); f.append(doc.createElement('i')); p.append(f); if (p.firstChild.localName === 'i' && !f.firstChild) k++;", 2 },
    // All of one child, or none.
    .{ "const p = doc.createElement('p'), a = doc.createElement('i'), b = doc.createTextNode('b'); p.replaceChildren(a); const one = p.firstChild === a; p.replaceChildren(b); if (one && p.firstChild === b && p.lastChild === b && !a.parentNode) k++; p.replaceChildren(); if (p.firstChild || b.parentNode) k--; p.replaceChildren();", 4 },
    .{ "const p = doc.createElement('p'); el.append(p); p.replaceChildren(again); const there = again.isConnected; p.replaceChildren(again); if (there && again.parentNode === p && p.childNodes.length === 1) k++; p.replaceChildren(); p.remove(); if (again.isConnected) k--;", 5 },
    .{ "const p = doc.createElement('p'), f = doc.createDocumentFragment(); f.append(doc.createElement('i')); f.append(doc.createTextNode('t')); el.append(p); p.replaceChildren(f); if (p.childNodes.length === 2 && p.lastChild.data === 't' && p.firstChild.isConnected && !f.firstChild) k++; p.remove();", 5 },
};

/// A few nodes at once. `model` is a list item, a link in it with a text, and a text: four nodes.
const direct_trees = [_]Direct{
    .{ "const n = model.cloneNode(true), a = n.firstChild; if (el.appendChild(n) === n && el.lastChild === n && a.isConnected && a.firstChild.isConnected && a.parentNode === n) k++; n.remove(); if (a.isConnected || a.firstChild.isConnected || n.lastChild.isConnected || a.parentNode !== n) k--;", 2 },
    .{ "const n = model.cloneNode(true), text = el.textContent; if (el.insertBefore(n, span) === n && el.firstChild === n && el.textContent === 'Item text' + text) k++; el.removeChild(n);", 2 },
    .{ "const n = model.cloneNode(true); inner.append(n); if (!n.firstChild.isConnected && inner.textContent === 'Item text') k++; n.remove();", 2 },
    .{ "const f = doc.createDocumentFragment(), n = model.cloneNode(true); f.append(n); if (f.firstChild === n && f.querySelector('a') === n.firstChild) k++; f.removeChild(n);", 2 },
    .{ "const p = doc.createElement('p'), n = model.cloneNode(true); p.append(n); el.append(p); if (n.firstChild.firstChild.isConnected) k++; p.remove();", 3 },
    // The IDs, classes and names under it.
    .{ "const n = model.cloneNode(true), a = n.firstChild; a.id = 'deep-' + i; a.className = 'listed'; el.appendChild(n); const there = doc.getElementById('deep-' + i) === a && listed.length === 1 && listed[0] === a; n.remove(); if (there && !doc.getElementById('deep-' + i) && listed.length === 0) k++;", 4 },
    // One tree for another.
    .{ "const m = model.cloneNode(true), n = model.cloneNode(true); el.prepend(m); m.replaceWith(n); if (el.firstChild === n && n.lastChild.isConnected && !m.lastChild.isConnected) k++; el.replaceChild(m, n); if (el.firstChild !== m || n.firstChild.isConnected || !m.firstChild.isConnected) k--; m.remove();", 4 },
    // As many as are read, all in a row or each in the one before; and as many as are asked before the rest are counted.
    .{ "const n = doc.createElement('p'); n.innerHTML = '<b></b>'.repeat(63); el.appendChild(n); if (n.lastChild.isConnected) k++; n.remove(); if (n.lastChild.isConnected) k--;", 2 },
    .{ "const n = doc.createElement('p'); n.innerHTML = '<b></b>'.repeat(7) + '<i></i>'.repeat(i % 3); el.appendChild(n); if (n.lastChild.isConnected) k++; n.remove(); if (n.lastChild.isConnected) k--;", 2 },
    .{ "const n = doc.createElement('p'); n.innerHTML = '<b>'.repeat(63); el.appendChild(n); const last = n.querySelector('b:empty'); if (last.isConnected) k++; n.remove(); if (last.isConnected) k--;", 2 },
};

/// Nodes of another document, which are adopted as they come. A copy of a template's contents is in the template's document,
/// an inert one, until then; a copy `importNode` made is the page's from the start.
const direct_foreign = [_]Direct{
    .{ "const f = pattern.content.cloneNode(true), li = f.firstChild, last = f.lastChild, away = li.ownerDocument !== doc && last.ownerDocument !== doc; if (el.append(f) === undefined && el.lastChild === last && li.nextSibling === last && li.isConnected && li.ownerDocument === doc && li.firstChild.firstChild.ownerDocument === doc && last.ownerDocument === doc && f.ownerDocument !== doc && !f.firstChild && listed.length === 1 && listed[0] === li && away) k++; last.remove(); li.remove();", 3 },
    .{ "const n = pattern.content.firstChild.cloneNode(true), a = n.firstChild, none = n.customElementRegistry === null && a.customElementRegistry === null; if (el.appendChild(n) === n && n.ownerDocument === doc && a.ownerDocument === doc && a.firstChild.ownerDocument === doc && none && n.customElementRegistry === customElements && a.customElementRegistry === customElements) k++; n.remove();", 2 },
    .{ "const n = pattern.content.firstChild.cloneNode(true), m = pattern.content.lastChild.cloneNode(true); span.before(n); n.replaceWith(m); if (el.firstChild === m && m.ownerDocument === doc && n.ownerDocument === doc && !n.parentNode && !n.firstChild.isConnected) k++; m.remove();", 3 },
    .{ "const f = doc.importNode(pattern.content, true), li = f.firstChild; if (f.ownerDocument === doc && li.ownerDocument === doc && li.firstChild.firstChild.ownerDocument === doc && li.customElementRegistry === customElements && li.firstChild.customElementRegistry === customElements) k++; el.insertBefore(f, span); if (el.firstChild !== li || listed.length !== 1) k--; el.firstChild.remove(); el.firstChild.remove();", 3 },
    .{ "const n = foreign.createElement('i'), t = foreign.createTextNode('t'); n.append(t); inner.append(n); if (n.ownerDocument === doc && t.ownerDocument === doc && inner.firstChild === n && n.firstChild === t) k++; inner.replaceChildren();", 3 },
    .{ "const p = doc.createElement('p'), f = pattern.content.cloneNode(true); f.lastChild.remove(); p.replaceChildren(f); if (p.firstChild.ownerDocument === doc && p.firstChild === p.lastChild && !p.isConnected && !f.firstChild) k++;", 2 },
};

/// What a document has somewhere else is no reason to tell anybody here: a range, an observer - of another subtree, of an
/// ancestor's own children or attributes alone - a shadow tree, a use element and what it shows.
const elsewhere =
    \\globalThis.heard ??= [];
    \\const beside = doc.body.appendChild(doc.createElement('section'));
    \\beside.innerHTML = '<p>range</p><p>observed</p><p>host</p>';
    \\globalThis.away = beside.firstChild; globalThis.range = doc.createRange(); range.selectNodeContents(away);
    \\globalThis.watch = new MutationObserver((records) => heard.push(records.length)); watch.observe(beside.children[1], { childList: true, subtree: true, attributes: true, characterData: true });
    \\watch.observe(doc.documentElement, { attributes: true, attributeFilter: ['class'] }); watch.observe(doc.body, { childList: true });
    \\beside.insertAdjacentHTML('beforeend', '<svg><g id=drawing><circle /></g><use href=#drawing /></svg>');
    \\globalThis.shadow = beside.children[2].attachShadow({ mode: 'open' }); shadow.innerHTML = '<div><b></b></div><slot></slot>';
    \\globalThis.shadowed = shadow.firstChild; globalThis.hosting = shadow.host; globalThis.slot = shadow.lastChild;
    \\'ok'
;

const direct_beside = [_]Direct{
    .{ "const n = doc.createElement('i'); if (el.insertBefore(n, span) === n && el.firstChild === n) k++; n.remove(); if (el.firstChild !== span) k--;", 2 },
    .{ "const n = doc.createTextNode('t'); el.appendChild(n); if (el.lastChild === n) k++; el.removeChild(n);", 2 },
    // Under the parent a range starts and ends in, whose offsets count its children.
    .{ "const n = doc.createElement('i'); range.setStart(el, 1); range.setEnd(el, 3); el.insertBefore(n, span); const grown = range.startOffset === 2 && range.endOffset === 4 && range.startContainer === el; n.remove(); if (grown && range.startOffset === 1 && range.endOffset === 3) k++; range.selectNodeContents(away);", 2 },
    .{ "const f = doc.createDocumentFragment(); f.append(doc.createElement('i')); f.append(doc.createElement('b')); range.setStart(el, 1); range.setEnd(el, 3); el.insertBefore(f, span); const grown = range.startOffset === 3 && range.endOffset === 5; el.firstChild.remove(); el.firstChild.remove(); if (grown && range.startOffset === 1 && range.endOffset === 3) k++; range.selectNodeContents(away);", 5 },
    // In a shadow tree, under a parent that is no slot.
    .{ "const n = doc.createElement('i'); shadowed.insertBefore(n, shadowed.firstChild); if (n.getRootNode() === shadow && shadowed.firstChild === n && n.isConnected) k++; n.remove();", 2 },
    // A shadow host's child, which a slot has; a slot's own, which it shows; and a slot that takes the one another had.
    .{ "const n = doc.createElement('i'); hosting.appendChild(n); if (n.assignedSlot === slot && slot.assignedNodes().at(-1) === n) k++; n.remove(); if (n.assignedSlot || slot.assignedNodes().length !== 1) k--;", 2 },
    .{ "const n = doc.createElement('i'); slot.appendChild(n); if (slot.firstChild === n && n.isConnected) k++; slot.removeChild(n);", 2 },
    .{ "const n = doc.createElement('slot'); shadowed.appendChild(n); if (slot.assignedNodes().length === 0 && n.assignedNodes().length === 1) k++; n.remove(); if (slot.assignedNodes().length !== 1 || n.assignedNodes().length) k--;", 2 },
    .{ "const n = model.cloneNode(true); n.firstChild.id = 'in-shadow'; shadowed.append(n); const there = shadow.getElementById('in-shadow') === n.firstChild && !doc.getElementById('in-shadow'); n.remove(); if (there && !shadow.getElementById('in-shadow')) k++;", 3 },
    // A slot that comes to a tree that is no shadow tree is an element.
    .{ "const n = doc.createElement('p'); n.innerHTML = '<slot></slot>'; el.append(n); if (n.firstChild.isConnected) k++; n.remove();", 2 },
    .{ "const m = model.cloneNode(true), n = model.cloneNode(true); range.setStart(el, 1); range.setEnd(el, 3); el.prepend(m); const grown = range.startOffset === 2 && range.endOffset === 4; m.replaceWith(n); if (grown && range.startOffset === 2 && range.endOffset === 4 && el.firstChild === n) k++; n.remove(); if (range.startOffset !== 1 || range.endOffset !== 3) k--; range.selectNodeContents(away);", 3 },
};

/// What a page has seen that somebody works in: a focused element and a popover (whose removal has to end that), and styles
/// that were read. None is a matter of an element that is none of them.
const worked_in =
    \\const popover = el.parentNode.appendChild(doc.createElement('div')); popover.popover = 'manual'; popover.showPopover();
    \\const field = el.parentNode.appendChild(doc.createElement('p')); field.tabIndex = 0; field.focus();
    \\doc.activeElement === field && getComputedStyle(el).display === 'block' && getComputedStyle(span).display === 'inline' ? 'ok' : 'no focus or no style'
;

/// Steps that change what the engine keeps for itself and tell nobody: the direct path runs them.
const direct_worked = [_]Direct{
    // Its style was read while it was there, and is gone with it.
    .{ "el.appendChild(again); const there = getComputedStyle(again).display; again.remove(); if (there === 'inline' && getComputedStyle(again).display === '') k++;", 2 },
    // A style attribute, which may bring a resource as its element comes.
    .{ "const n = doc.createElement('i'); n.setAttribute('style', i & 1 ? 'margin-left: 3px' : 'background-image: url(data:,)'); el.appendChild(n); if (getComputedStyle(n).marginLeft === (i & 1 ? '3px' : '0px')) k++; el.removeChild(n);", 2 },
    // The same of an element under the one that comes and goes.
    .{ "const n = doc.createElement('p'); n.innerHTML = i & 1 ? '<i style=\"margin-left: 3px\"></i>' : '<i style=\"background-image: url(data:,)\"></i>'; el.appendChild(n); if (getComputedStyle(n.firstChild).marginLeft === (i & 1 ? '3px' : '0px')) k++; n.remove(); if (getComputedStyle(n.firstChild).marginLeft !== '') k--;", 2 },
    .{ "const n = doc.createElement('p'); n.innerHTML = '<i style=\"transition: margin-left 100s; margin-left: 0px\"></i>'; el.appendChild(n); const e = n.firstChild; getComputedStyle(e).marginLeft; e.style.marginLeft = '9px'; getComputedStyle(e).marginLeft; const ran = e.getAnimations().length; n.remove(); if (ran === 1 && e.getAnimations().length === 0) k++;", 2 },
    // A transition that runs is canceled when its element goes.
    .{ "const n = doc.createElement('i'); n.setAttribute('style', 'transition: margin-left 100s; margin-left: 0px'); el.appendChild(n); getComputedStyle(n).marginLeft; n.style.marginLeft = '9px'; getComputedStyle(n).marginLeft; const ran = n.getAnimations().length; n.remove(); if (ran === 1 && n.getAnimations().length === 0) k++;", 2 },
};

/// "String replace all" with a text that is not empty, in a parent with no child or one Text.
const direct_texts = [_]Direct{
    // Script holds the Text that was there: it keeps its data, and a new one takes its place.
    .{ "const old = span.firstChild, data = old.data; span.textContent = 't' + i; if (span.firstChild !== old && old.parentNode === null && old.data === data && !old.isConnected && span.childNodes.length === 1 && span.textContent === 't' + i) k++;", 1 },
    // Nothing holds it.
    .{ "unheld.textContent = 't' + i; if (unheld.textContent === 't' + i && unheld.childNodes.length === 1) k++;", 1 },
    .{ "unheld.textContent = 'a text of more than thirty-two bytes, number ' + i; if (unheld.textContent.endsWith(', number ' + i)) k++;", 1 },
    .{ "unheld.textContent = '\\u00e9t\\u00e9 ' + i; if (unheld.textContent === '\\u00e9t\\u00e9 ' + i) k++;", 1 },
    // No child yet, connected and not, and a DocumentFragment.
    .{ "const p = doc.createElement('p'); p.textContent = 'x'; if (p.firstChild.data === 'x' && p.firstChild.parentNode === p && !p.firstChild.isConnected) k++;", 1 },
    .{ "copies[i].textContent = ''; el.appendChild(copies[i]); copies[i].textContent = 'x'; if (copies[i].firstChild.isConnected && el.textContent.endsWith('x')) k++; el.removeChild(copies[i]);", 3 },
    .{ "const f = doc.createDocumentFragment(); f.textContent = 'x' + i; if (f.firstChild.data === 'x' + i) k++;", 1 },
    // The page's title, whose element's step reads the text and tells a DevTools client's targets of it.
    .{ "doc.title = 'title ' + i; if (doc.title === 'title ' + i && titled.childNodes.length === 1) k++;", 1 },
    .{ "titled.textContent = 'other ' + i; if (doc.title === 'other ' + i) k++;", 1 },
};

const page_start =
    \\globalThis.again = doc.createElement('u');
    \\globalThis.titled = doc.querySelector('title');
    \\globalThis.unheld = el.parentNode.insertBefore(doc.createElement('p'), el); unheld.innerHTML = 'first';
    \\globalThis.copies = Array.from({ length: 100 }, () => Object.assign(doc.createElement('p'), { className: 'listed' }));
    \\globalThis.listed = doc.getElementsByClassName('listed');
    \\globalThis.heard = [];
    \\customElements.define('x-c', class extends HTMLElement { connectedCallback() { heard.push('in'); } disconnectedCallback() { heard.push('out'); } });
    \\globalThis.customs = Array.from({ length: 100 }, () => doc.createElement('x-c'));
    \\globalThis.model = doc.createElement('li'); model.innerHTML = '<a href=#x>Item</a> text';
    \\globalThis.pattern = doc.createElement('template'); pattern.innerHTML = '<li class=listed><a href=#x>Item</a> text</li><i>last</i>';
    \\globalThis.foreign = doc.implementation.createHTMLDocument('');
    \\'ok'
;

fn expectDirect(fixture: *Fixture, comptime cases: []const Direct) !void {
    var failed = false;
    inline for (cases) |case| expectDirectCase(fixture, comptime loopOf(case[0]), case[1] * 100) catch {
        std.debug.print("  of: {s}\n", .{case[0]});
        failed = true;
    };
    try testing.expect(!failed);
}

fn expectDirectCase(fixture: *Fixture, source: []const u8, changes: i64) !void {
    const before = try fixture.counter("direct_writes");
    try fixture.expectOk(source);
    const made = try fixture.counter("direct_writes") - before;
    if (made == changes) return;
    std.debug.print("{d} direct changes, not {d}\n", .{ made, changes });
    return error.NotDirect;
}

test "a node that nobody is told of comes and goes by the direct path, once a call" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page_start);
    try expectDirect(&fixture, &direct_changes);
    try expectDirect(&fixture, &direct_forms);
    try expectDirect(&fixture, &direct_trees);
    try expectDirect(&fixture, &direct_foreign);
    try expectDirect(&fixture, &direct_texts);
    try fixture.expectOk(elsewhere);
    try expectDirect(&fixture, &direct_beside);
    try expectDirect(&fixture, &direct_forms);
    try expectDirect(&fixture, &direct_trees);
    try expectDirect(&fixture, &direct_foreign);
    try expectDirect(&fixture, &direct_texts);
    try fixture.expectOk(worked_in);
    try expectDirect(&fixture, &direct_beside);
    try fixture.expectOk("span.textContent = 'one'; el.textContent === 'onetwothree' ? 'ok' : el.textContent");
    try expectDirect(&fixture, direct_changes[0..8]);
    try expectDirect(&fixture, &direct_forms);
    try expectDirect(&fixture, &direct_trees);
    try expectDirect(&fixture, &direct_foreign);
    try expectDirect(&fixture, &direct_worked);
    // The observer's own node was left alone, and the range is where it was.
    try fixture.expectOk("watch.takeRecords().length === 0 && range.startContainer === range.endContainer && range.endOffset === 1 ? 'ok' : 'told'");
}

test "what a node's old document has seen goes along with the first that is adopted, by the generic member" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\const from = doc.implementation.createHTMLDocument('');
        \\globalThis.given = [0, 1].map(() => { const n = from.createElement('p'); n.setAttribute('headingoffset', '1'); n.append(from.createElement('h1')); return n; });
        \\given[0].firstChild.matches(':heading(2)') && doc.body.querySelector(':heading') === null ? 'ok' : 'no offset'
    );
    const before = try fixture.counter("direct_writes");
    try fixture.expectOk("el.appendChild(given[0]); given[0].firstChild.matches(':heading(2)') ? 'ok' : 'the offset was lost'");
    try testing.expectEqual(before, try fixture.counter("direct_writes"));
    try fixture.expectOk("el.appendChild(given[1]); given[1].firstChild.matches(':heading(2)') ? 'ok' : 'the offset was lost'");
    try testing.expectEqual(before + 1, try fixture.counter("direct_writes"));
}

test "a direct insertion and a direct removal are no call in the DOM-algorithm bracket" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.n = doc.createElement('i'); globalThis.t = doc.createTextNode('t'); n.append(doc.createElement('b')); 'ok'");
    const entries = try fixture.bindingEntries();
    try fixture.expectOk(comptime loopOf("el.appendChild(n); el.insertBefore(t, n); el.removeChild(n); t.replaceWith(n); n.before(t); t.remove(); el.replaceChild(t, n); t.remove(); if (el.lastChild !== t) k++;"));
    try testing.expectEqual(entries, try fixture.bindingEntries());
}

test "a direct change in a page that has style resources asks for them again at the next rendering turn" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("doc.head.appendChild(doc.createElement('style')).textContent = 'u { background-image: url(data:,) }'; globalThis.n = doc.createElement('i'); 'ok'");
    const document = fixture.browser.current_context.?.document_instance.?;
    const style_engine = dom.style.hooks.engineOf(document) orelse return error.NoStyleEngine;
    const state = style_engine.resourceState() orelse return error.NoResourceState;
    inline for (.{ "el.appendChild(n)", "el.removeChild(n)", "el.insertBefore(n, span)", "n.remove()" }) |change| {
        // No rendering turn comes in between: only the change sets it again.
        state.pending = false;
        const before = try fixture.counter("direct_writes");
        try fixture.expectOk(change ++ "; 'ok'");
        errdefer std.debug.print("{s}\n", .{change});
        try testing.expectEqual(before + 1, try fixture.counter("direct_writes"));
        try testing.expect(state.pending);
    }
}

/// A change the generic callback must make or refuse, and what the page sees of it.
const Generic = struct {
    /// The question that says so.
    what: []const u8,
    /// Run once before it.
    setup: []const u8 = "",
    /// Run 100 times. It adds to `k` when what it should have done was done, and is no direct change...
    change: []const u8,
    /// ... but for this many a time, which the question is not for.
    direct: i64 = 0,
};

/// In one page: nothing of these stays with the document.
const generic_changes = [_]Generic{
    // What the standard throws for.
    .{ .what = "the parent itself", .change = "try { el.appendChild(el); } catch (e) { if (e.name === 'HierarchyRequestError') k++; }" },
    .{ .what = "an ancestor", .change = "try { span.appendChild(el); } catch (e) { if (e.name === 'HierarchyRequestError') k++; }" },
    .{ .what = "a template in its own contents", .setup = "globalThis.template = doc.createElement('template'); template.content.append(doc.createElement('b'));", .change = "try { template.content.firstChild.appendChild(template); } catch (e) { if (e.name === 'HierarchyRequestError') k++; }" },
    .{ .what = "a parent that can have no child", .change = "try { text.appendChild(made[i]); } catch (e) { if (e.name === 'HierarchyRequestError') k++; }" },
    .{ .what = "a second element of the document", .change = "try { doc.appendChild(made[i]); } catch (e) { if (e.name === 'HierarchyRequestError') k++; }" },
    .{ .what = "a doctype", .setup = "globalThis.type = doc.implementation.createDocumentType('x', '', '');", .change = "try { el.appendChild(type); } catch (e) { if (e.name === 'HierarchyRequestError') k++; }" },
    .{ .what = "a reference that is no child of the parent", .change = "try { el.insertBefore(made[i], inner); } catch (e) { if (e.name === 'NotFoundError' && !made[i].parentNode) k++; }" },
    .{ .what = "a node that is no child of the parent", .change = "try { el.removeChild(inner); } catch (e) { if (e.name === 'NotFoundError' && inner.parentNode === loose) k++; }" },
    // The arguments.
    .{ .what = "no argument", .change = "try { el.appendChild(); } catch (e) { if (e instanceof TypeError) k++; }" },
    .{ .what = "null", .change = "try { el.appendChild(null); } catch (e) { if (e instanceof TypeError) k++; }" },
    .{ .what = "no reference, not even null", .change = "try { el.insertBefore(made[i]); } catch (e) { if (e instanceof TypeError && !made[i].parentNode) k++; }" },
    .{ .what = "a reference that is no node", .change = "try { el.insertBefore(made[i], {}); } catch (e) { if (e instanceof TypeError && !made[i].parentNode) k++; }" },
    .{ .what = "a node behind a proxy", .change = "try { el.appendChild(new Proxy(made[i], {})); } catch (e) { if (e instanceof TypeError) k++; }" },
    .{ .what = "a receiver that is no node", .change = "try { Node.prototype.appendChild.call({}, made[i]); } catch (e) { if (e instanceof TypeError && !made[i].parentNode) k++; }" },
    // The node.
    .{ .what = "a node with more under it than are read", .setup = "globalThis.many = doc.createElement('p'); many.innerHTML = '<b></b>'.repeat(64);", .change = "el.appendChild(many); const there = many.lastChild.isConnected; many.remove(); if (there && !many.lastChild.isConnected && el.childNodes.length === 3) k++;" },
    .{ .what = "a node whose child is the parent, both in no document", .change = "const n = doc.createElement('p'), m = doc.createElement('p'); n.innerHTML = '<b></b>'; let threw = 0; for (const f of [() => n.firstChild.appendChild(n), () => n.firstChild.append(n), () => n.firstChild.replaceChildren(n)]) try { f(); } catch (e) { if (e.name === 'HierarchyRequestError') threw++; } if (threw === 3 && !n.parentNode && !n.firstChild.firstChild) k++;" },
    .{ .what = "a shadow host under it", .change = "const n = doc.createElement('p'); n.innerHTML = '<span></span>'; const inside = n.firstChild.attachShadow({ mode: 'open' }).appendChild(doc.createElement('u')); el.appendChild(n); const there = inside.isConnected; n.remove(); if (there && !inside.isConnected) k++;", .direct = 1 },
    .{ .what = "a template under it", .change = "const n = doc.createElement('p'); n.innerHTML = '<template><u></u></template>'; el.appendChild(n); const there = n.firstChild.isConnected && !n.firstChild.content.firstChild.isConnected; n.remove(); if (there) k++;" },
    .{ .what = "an image under it", .change = "const n = doc.createElement('p'); n.innerHTML = '<img name=under>'; el.appendChild(n); const there = doc.under === n.firstChild; n.remove(); if (there && doc.under === undefined) k++;" },
    .{ .what = "an image at the end of as many as are read", .change = "const n = doc.createElement('p'); n.innerHTML = '<b></b>'.repeat(62) + '<img name=last>'; el.appendChild(n); const there = doc.last === n.lastChild; n.remove(); if (there && doc.last === undefined) k++;" },
    .{ .what = "a script under it", .change = "const n = doc.createElement('p'), s = n.appendChild(doc.createElement('script')); s.textContent = 'globalThis.under = ' + i; el.appendChild(n); if (globalThis.under === i) k++; n.replaceWith('', '');" },
    // The members that take a list, with another.
    .{ .what = "a list of none, two, a text, null and a number", .change = "const n = made[i], m = made[(i + 1) % 100]; el.append(); el.append(n, m); const two = el.lastChild === m && m.previousSibling === n; n.remove(); m.remove(); el.append('a text'); const text = el.lastChild.data === 'a text'; el.append(null); const isNull = el.lastChild.data === 'null'; el.prepend(7); if (two && text && isNull && el.firstChild.data === '7') k++; el.replaceChildren(...first);", .direct = 2 },
    .{ .what = "a text beside a node, and in its place", .change = "span.before('a', 'b'); span.after('c'); const beside = el.childNodes[1].data === 'b' && span.nextSibling.data === 'c'; const n = made[i]; el.append(n); n.replaceWith('d'); if (beside && el.lastChild.data === 'd') k++; el.replaceChildren(...first);", .direct = 1 },
    .{ .what = "all of more than one child", .change = "const n = made[i]; el.replaceChildren(n); if (el.childNodes.length === 1 && el.firstChild === n && !span.parentNode) k++; el.replaceChildren(...first);" },
    .{ .what = "a DocumentFragment in the place of a child", .change = "const p = doc.createElement('p'), f = doc.createDocumentFragment(); p.append(made[i]); f.append('t'); p.replaceChildren(f); if (p.childNodes.length === 1 && p.firstChild.data === 't' && !made[i].parentNode && !f.firstChild) k++;", .direct = 1 },
    .{ .what = "a child that is none, and a node behind a proxy", .change = "let threw = 0; try { el.replaceChild(made[i], inner); } catch (e) { if (e.name === 'NotFoundError') threw++; } try { el.replaceChild(made[i], null); } catch (e) { if (e instanceof TypeError) threw++; } try { el.replaceChild(null, span); } catch (e) { if (e instanceof TypeError) threw++; } if (threw === 3 && !made[i].parentNode && span.parentNode === el) k++; el.append(new Proxy(made[i], {})); el.replaceChildren(...first);" },
    .{ .what = "a DocumentFragment with more in it than is read", .change = "const f = doc.createDocumentFragment(); f.append(...'x'.repeat(65)); if (el.appendChild(f) === f && el.childNodes.length === 68 && f.childNodes.length === 0) k++; el.replaceChildren(...first);" },
    .{ .what = "a DocumentFragment the parent is in", .setup = "globalThis.around = doc.createDocumentFragment(); around.append(doc.createElement('p'));", .change = "try { around.firstChild.appendChild(around); } catch (e) { if (e.name === 'HierarchyRequestError' && around.childNodes.length === 1) k++; }" },
    .{ .what = "the contents of a template that come out", .setup = "globalThis.pattern = doc.createElement('template');", .change = "pattern.innerHTML = '<b></b><i></i>'; el.append(pattern.content); if (el.childNodes.length === 5 && !pattern.content.firstChild && el.lastChild.ownerDocument === doc) k++; el.replaceChildren(...first);" },
    .{ .what = "a node with a parent in another document", .setup = "globalThis.foreign = doc.implementation.createHTMLDocument('');", .change = "const n = foreign.createElement('i'); foreign.body.append(n); el.appendChild(n); if (n.ownerDocument === doc && n.parentNode === el && !foreign.body.firstChild) k++; n.remove();", .direct = 2 },
    .{ .what = "a node of another document that takes more along than its document's word", .change = "const n = foreign.createElement('p'), a = foreign.createAttribute('title'); n.setAttributeNode(a); el.appendChild(n); if (a.ownerDocument === doc && n.title === '') k++; n.remove(); const m = foreign.createElement('p'); m.innerHTML = '<template><b></b></template>'; el.append(m); if (m.firstChild.content.ownerDocument === doc.createElement('template').content.ownerDocument) k++; m.remove(); k--;", .direct = 1 },
    .{ .what = "a copy of a template's contents with an image in it, whose kind has adopting steps", .setup = "globalThis.imaged = doc.createElement('template'); imaged.innerHTML = '<b></b><img>';", .change = "const f = imaged.content.cloneNode(true); el.append(f); if (el.lastChild.ownerDocument === doc && el.lastChild.localName === 'img') k++; el.replaceChildren(...first);" },
    .{ .what = "a node whose document has a live range", .setup = "globalThis.ranged = doc.implementation.createHTMLDocument(''); globalThis.within = ranged.createRange();", .change = "const n = ranged.createElement('p'); n.append(ranged.createElement('b')); within.setStart(n, 1); el.appendChild(n); if (within.startContainer === n && within.startOffset === 1 && n.firstChild.ownerDocument === doc) k++; within.setStart(ranged, 0); n.remove();", .direct = 2 },
    .{ .what = "an image, whose kind has steps", .change = "const n = doc.createElement('img'); n.name = 'pic'; el.appendChild(n); if (doc.pic === n) k++; el.replaceChildren(...first);" },
    .{ .what = "a form, a named property of the document", .change = "const n = doc.createElement('form'); n.name = 'sheet'; el.appendChild(n); const there = doc.sheet === n; el.replaceChildren(...first); if (there && doc.sheet === undefined) k++;" },
    .{
        .what = "a candidate for the focus",
        .change = "const n = doc.createElement('i'); n.setAttribute('autofocus', ''); n.setAttribute('style', 'top: 0'); el.appendChild(n); if (n.isConnected) k++; n.remove();",
        // The first attribute is written directly, and the element goes so.
        .direct = 2,
    },
    .{
        .what = "an input, whose form owner is its ancestor's",
        .setup = "globalThis.form = doc.body.appendChild(doc.createElement('form'));",
        .change = "const n = doc.createElement('input'); form.appendChild(n); const there = n.form === form && form.elements.length === 1; n.remove(); if (there && n.form === null) k++;",
        // One that goes has no step of its own: its form is looked for when it is asked for.
        .direct = 1,
    },
    // The parent.
    .{ .what = "an option that comes to a select", .setup = "globalThis.select = doc.createElement('select');", .change = "const n = doc.createElement('option'); n.value = 'v' + i; select.appendChild(n); const there = select.value === 'v' + i; n.remove(); if (there && select.value === '') k++;" },
    .{ .what = "a style element's text", .setup = "globalThis.style = doc.head.appendChild(doc.createElement('style'));", .change = "const n = doc.createTextNode('#a { margin-left: ' + i + 'px }'); style.appendChild(n); const there = getComputedStyle(el).marginLeft === i + 'px'; n.remove(); if (there && getComputedStyle(el).marginLeft === '0px') k++;" },
    .{ .what = "a script element's text", .change = "const s = el.parentNode.appendChild(doc.createElement('script')); globalThis.ran = -1; s.appendChild(doc.createTextNode('ran = ' + i)); if (ran === i) k++; s.replaceWith();" },
    .{ .what = "a textarea's text", .setup = "globalThis.area = doc.createElement('textarea');", .change = "const n = doc.createTextNode('t' + i); area.appendChild(n); const there = area.value === 't' + i; n.remove(); if (there && area.value === '') k++;" },
    // A text the generic setter writes, or its parent's step is for.
    .{ .what = "a text for more than one child", .change = "el.textContent = 't' + i; if (el.childNodes.length === 1 && el.textContent === 't' + i && !span.parentNode) k++; el.replaceChildren(...first);" },
    .{ .what = "a text for an element child", .setup = "globalThis.boxed = doc.createElement('p');", .change = "boxed.replaceChildren(doc.createElement('b')); boxed.textContent = 't'; if (boxed.firstChild.data === 't') k++;", .direct = 1 },
    .{ .what = "the empty string", .setup = "globalThis.emptied = doc.createElement('p');", .change = "emptied.textContent = ''; if (!emptied.firstChild) k++;" },
    .{ .what = "null", .change = "emptied.textContent = null; if (!emptied.firstChild) k++;" },
    .{ .what = "a number", .change = "emptied.textContent = i; if (emptied.firstChild.data === String(i)) k++;" },
    .{ .what = "a text whose conversion runs script", .change = "let ran = 0; emptied.textContent = { toString() { ran++; return 'made'; } }; if (ran === 1 && emptied.firstChild.data === 'made') k++;" },
    .{ .what = "a style element's, a script's and a textarea's", .setup = "globalThis.kinds = ['style', 'script', 'textarea'].map((n) => doc.createElement(n));", .change = "for (const n of kinds) n.textContent = 't' + i; if (kinds.every((n) => n.textContent === 't' + i)) k++;" },
    .{ .what = "a shadow host's and a slot's", .setup = "globalThis.hosts = [doc.createElement('p'), doc.createElement('slot')]; hosts[0].attachShadow({ mode: 'open' }).innerHTML = '<slot></slot>';", .change = "for (const n of hosts) n.textContent = 't' + i; if (hosts.every((n) => n.textContent === 't' + i) && hosts[0].firstChild.assignedSlot === hosts[0].shadowRoot.firstChild && hosts[0].shadowRoot.firstChild.assignedNodes()[0] === hosts[0].firstChild) k++;" },
    .{ .what = "the title of a document that has none, and an empty one", .setup = "globalThis.untitled = doc.implementation.createHTMLDocument();", .change = "untitled.title = 'first'; const there = untitled.title === 'first' && untitled.querySelectorAll('title').length === 1; untitled.title = ''; if (there && untitled.title === '' && !untitled.querySelector('title').firstChild) k++; untitled.querySelector('title').replaceWith();" },
    .{ .what = "the title of an SVG document", .setup = "globalThis.drawing = new DOMParser().parseFromString('<svg xmlns=\"http://www.w3.org/2000/svg\"><title>one</title></svg>', 'image/svg+xml');", .change = "drawing.title = 't' + i; if (drawing.title === 't' + i) k++;" },
    .{ .what = "a title that is no String", .change = "doc.title = i; if (doc.title === String(i)) k++;" },
    .{ .what = "the contents of a template", .setup = "globalThis.kept = doc.createElement('template').content; globalThis.ours = kept.ownerDocument;", .change = "const n = ours.createElement('i'); kept.appendChild(n); if (kept.lastChild === n) k++; kept.removeChild(n);" },
};

/// Each in a page of its own: the document keeps the fact.
const generic_documents = [_]Generic{
    .{
        .what = "an observer above the parent",
        .setup = "globalThis.watch = new MutationObserver(() => {}); watch.observe(doc.body, { childList: true, subtree: true });",
        .change = "const n = made[i]; el.insertBefore(n, span); n.remove(); const r = watch.takeRecords(); if (r.length === 2 && r[0].addedNodes[0] === n && r[0].nextSibling === span && r[1].removedNodes[0] === n && r[1].target === el) k++;",
    },
    .{
        .what = "an observer of the parent a node leaves, and of a DocumentFragment that is emptied",
        .setup = "globalThis.watch = new MutationObserver(() => {}); watch.observe(inner, { childList: true }); globalThis.f = doc.createDocumentFragment(); watch.observe(f, { childList: true });",
        .change = "const n = made[i]; inner.append(n); el.append(n); f.append(n); el.append(f); const r = watch.takeRecords(); if (r.length === 4 && r[1].target === inner && r[1].removedNodes[0] === n && r[3].target === f && r[3].removedNodes[0] === n && n.parentNode === el) k++; n.remove();",
        .direct = 1,
    },
    .{
        // "Remove" step 15: the observer follows the node that leaves its subtree, until its records are taken.
        .what = "an observer of attributes below the parent's parent, which follows a node that goes",
        .setup = "globalThis.watch = new MutationObserver(() => {}); watch.observe(doc.body, { attributes: true, subtree: true });",
        .change = "const n = made[i]; el.insertBefore(n, span); n.remove(); n.setAttribute('data-x', 'gone'); const r = watch.takeRecords(); if (r.length === 1 && r[0].target === n && r[0].type === 'attributes') k++;",
        // It wants no record of an insertion.
        .direct = 1,
    },
    .{
        .what = "a custom element that is connected",
        .setup = "globalThis.heard = []; customElements.define('x-c', class extends HTMLElement { connectedCallback() { heard.push('in'); } disconnectedCallback() { heard.push('out'); } });",
        .change = "heard.length = 0; const n = doc.createElement('x-c'); el.appendChild(n); el.removeChild(n); if (heard.join() === 'in,out') k++;",
    },
    .{
        .what = "a custom element under a node that comes and goes",
        .setup = "globalThis.heard = []; customElements.define('x-c', class extends HTMLElement { connectedCallback() { heard.push('in'); } disconnectedCallback() { heard.push('out'); } });",
        .change = "heard.length = 0; const n = doc.createElement('p'); n.innerHTML = '<b></b><x-c></x-c>'; el.appendChild(n); n.remove(); el.append(n); n.replaceWith(made[i]); made[i].remove(); if (heard.join() === 'in,out,in,out') k++;",
        // What takes its place goes.
        .direct = 1,
    },
    .{
        .what = "a slot of a shadow tree under a node that goes",
        .setup = "globalThis.root = doc.body.appendChild(doc.createElement('section')).attachShadow({ mode: 'open' }); root.innerHTML = '<div></div>'; root.host.append('light');",
        .change = "const n = doc.createElement('p'); n.innerHTML = '<slot></slot>'; root.firstChild.appendChild(n); const there = root.host.firstChild.assignedSlot === n.firstChild; n.remove(); if (there && root.host.firstChild.assignedSlot === null) k++;",
        // It comes directly (ins653_direct_shadow_root_test.zig).
        .direct = 1,
    },
    .{
        .what = "a range that starts under the node that goes",
        .setup = "globalThis.range = doc.createRange(); globalThis.tree = doc.createElement('p'); tree.innerHTML = '<b>text</b>';",
        .change = "el.insertBefore(tree, span); range.setStart(tree.firstChild.firstChild, 2); range.setEnd(el, 2); tree.remove(); if (range.startContainer === el && range.startOffset === 0 && range.endOffset === 1) k++;",
        // The insertion only counts.
        .direct = 1,
    },
    .{
        .what = "a range that starts in a DocumentFragment that is emptied, or under a child of it",
        .setup = "globalThis.range = doc.createRange(); globalThis.f = doc.createDocumentFragment();",
        .change = "const n = made[i]; f.append(n); range.setStart(f, 0); range.setEnd(f, 1); el.append(f); const there = range.startContainer === f && range.endOffset === 0 && n.parentNode === el; n.remove(); f.append(n); range.setStart(n, 0); el.append(f); if (there && range.startContainer === f && range.startOffset === 0 && n.parentNode === el) k++; n.remove();",
        // The node comes to the fragment and goes from the element by itself.
        .direct = 4,
    },
    .{
        .what = "the focused element under the node that goes",
        .setup = "globalThis.tree = doc.createElement('p'); tree.innerHTML = '<b tabindex=0></b>';",
        .change = "el.appendChild(tree); tree.firstChild.focus(); const had = doc.activeElement === tree.firstChild; tree.remove(); if (had && doc.activeElement === doc.body) k++;",
        .direct = 1,
    },
    .{
        .what = "an element that waits for its definition",
        .setup = "globalThis.heard = 0;",
        .change = "const n = doc.createElement('x-w' + i); customElements.define('x-w' + i, class extends HTMLElement { constructor() { super(); heard++; } }); el.appendChild(n); if (heard === i + 1) k++; el.replaceChildren(...first);",
    },
    .{
        .what = "a child of a shadow host whose slots assign() fills, and such a slot",
        .setup = "globalThis.root = doc.body.appendChild(doc.createElement('section')).attachShadow({ mode: 'open', slotAssignment: 'manual' }); root.innerHTML = '<slot></slot>'; globalThis.slot = root.firstChild; globalThis.given = doc.createElement('i'); slot.assign(given);",
        .change = "root.host.appendChild(given); const there = given.assignedSlot === slot && slot.assignedNodes()[0] === given; given.remove(); const gone = !given.assignedSlot && !slot.assignedNodes().length; slot.remove(); root.appendChild(slot); if (there && gone && slot.parentNode === root) k++;",
    },
    .{
        .what = "a range that starts in the node that goes",
        .setup = "globalThis.range = doc.createRange(); globalThis.leaf = doc.createElement('i');",
        .change = "range.setStart(el, 1); range.setEnd(el, 3); el.insertBefore(leaf, span); const grown = range.startOffset === 2 && range.endOffset === 4; range.setStart(leaf, 0); leaf.remove(); if (grown && range.startContainer === el && range.startOffset === 0 && range.endOffset === 3) k++;",
        // The insertion only counts.
        .direct = 1,
    },
    .{
        .what = "a text where an observer is above",
        .setup = "globalThis.watch = new MutationObserver(() => {}); watch.observe(doc.body, { childList: true, subtree: true });",
        .change = "const old = span.firstChild; span.textContent = 't' + i; const [r] = watch.takeRecords(); if (r.target === span && r.removedNodes[0] === old && r.addedNodes[0] === span.firstChild) k++;",
    },
    .{
        .what = "a text where a range is",
        .setup = "globalThis.range = doc.createRange();",
        .change = "range.setStart(span, 1); span.textContent = 't' + i; const there = range.startContainer === span && range.startOffset === 0; range.setStart(span.firstChild, 1); span.textContent = 'u' + i; if (there && range.startContainer === span && range.startOffset === 0) k++;",
    },
    .{
        .what = "the Selection's range, whose selectionchange is due",
        .setup = "globalThis.leaf = doc.createElement('i'); globalThis.selection = getSelection(); selection.setBaseAndExtent(el, 1, el, 3);",
        .change = "el.insertBefore(leaf, span); const grown = selection.anchorOffset === 2 && selection.focusOffset === 4; leaf.remove(); if (grown && selection.anchorOffset === 1 && selection.focusOffset === 3) k++;",
    },
    .{
        .what = "an iterator whose reference goes",
        .setup = "globalThis.leaf = doc.createElement('i');",
        .change = "el.insertBefore(leaf, null); const it = doc.createNodeIterator(el); while (it.nextNode() !== leaf); leaf.remove(); if (it.referenceNode !== leaf && el.contains(it.referenceNode)) k++;",
        // An insertion moves no iterator.
        .direct = 1,
    },
    .{
        .what = "the focused element that goes",
        .setup = "globalThis.leaf = doc.createElement('p'); leaf.tabIndex = 0;",
        .change = "el.appendChild(leaf); leaf.focus(); const had = doc.activeElement === leaf; leaf.remove(); if (had && doc.activeElement === doc.body) k++;",
        // Nobody is told that it comes.
        .direct = 1,
    },
    .{
        .what = "a popover that goes while it shows",
        .setup = "globalThis.leaf = doc.createElement('p'); leaf.popover = 'manual';",
        .change = "el.appendChild(leaf); leaf.showPopover(); const had = leaf.matches(':popover-open'); leaf.remove(); if (had && !leaf.matches(':popover-open')) k++;",
        .direct = 1,
    },
    .{
        .what = "a form owner the document keeps",
        .setup = "globalThis.owners = []; customElements.define('x-f', class extends HTMLElement { static formAssociated = true; formAssociatedCallback(f) { owners.push(f ? f.id : null); } }); doc.body.insertAdjacentHTML('beforeend', '<x-f form=owner></x-f>');",
        .change = "owners.length = 0; const f = doc.createElement('form'); f.id = 'owner'; el.appendChild(f); f.remove(); if (owners.join() === 'owner,') k++;",
    },
};

/// Whether the changes of `case` did what they should have, and only its own were direct: said, when not.
fn isGeneric(fixture: *Fixture, comptime case: Generic) !bool {
    const before = try fixture.counter("direct_writes");
    fixture.expectOk(comptime loopOf(case.change)) catch |err| {
        std.debug.print("{s}: {s}\n", .{ case.what, @errorName(err) });
        return false;
    };
    const made = try fixture.counter("direct_writes") - before;
    if (made != case.direct * 100) std.debug.print("{s}: {d} direct changes\n", .{ case.what, made });
    return made == case.direct * 100;
}

const generic_start = "globalThis.made = Array.from({ length: 100 }, () => doc.createElement('i')); globalThis.first = [...el.childNodes]; 'ok'";

test "a change that somebody is told of, or that throws, is the generic callback's" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(generic_start);
    var failed = false;
    inline for (generic_changes) |case| {
        if (case.setup.len != 0) try fixture.expectOk(comptime case.setup ++ " 'ok'");
        failed = !try isGeneric(&fixture, case) or failed;
    }
    try testing.expect(!failed);
}

test "a document in which somebody is told of a change gives it to the generic callback" {
    if (!counts) return error.SkipZigTest;
    var failed = false;
    inline for (generic_documents) |case| {
        var fixture = try Fixture.start();
        defer fixture.stop();
        try fixture.expectOk(generic_start);
        if (case.setup.len != 0) try fixture.expectOk(comptime case.setup ++ " 'ok'");
        failed = !try isGeneric(&fixture, case) or failed;
    }
    try testing.expect(!failed);
}

/// A DevTools agent of the page's Browser, and what its probes heard: of each node its name, its parent's then, and
/// whether it was in the document.
const Agent = struct {
    heard: std.ArrayListUnmanaged(u8) = .empty,
    sink: *dom.inspector_probes.Sink = undefined,
    before: dom.inspector_probes.Sink = undefined,

    fn begin(self: *Agent, fixture: *Fixture) !void {
        const document = fixture.browser.current_context.?.document_instance.?;
        self.sink = try runtime.BrowserScope.ofInstance(document).table(.inspector_probes, dom.inspector_probes.Sink);
        self.before = self.sink.*;
        self.sink.set(self, &vtable);
        dom.inspector_probes.agentEnabled();
    }

    fn end(self: *Agent) void {
        dom.inspector_probes.agentDisabled();
        self.sink.* = self.before;
        self.heard.deinit(testing.allocator);
    }

    fn note(context: *anyopaque, sign: u8, node: *runtime.Instance) void {
        const self: *Agent = @ptrCast(@alignCast(context));
        const base = dom.instance_bridge.getNodeBase(node).?;
        const parent = if (base.parent_node) |p| dom.element_data.ofElement(p).name.local_name else "none";
        self.heard.print(testing.allocator, "{c}{s} {s}{s} ", .{ sign, if (base.node_type == dom.NodeBase.ELEMENT_NODE) dom.element_data.ofElement(base).name.local_name else "text", parent, if (base.is_connected) "" else " out" }) catch @panic("heard");
    }
    fn inserted(context: *anyopaque, node: *runtime.Instance) void {
        note(context, '+', node);
    }
    fn removed(context: *anyopaque, node: *runtime.Instance) void {
        note(context, '-', node);
    }

    fn made(_: *anyopaque, _: *runtime.Instance) void {}

    /// The statements below call no other probe.
    const vtable: dom.inspector_probes.VTable = blk: {
        var v: dom.inspector_probes.VTable = undefined;
        v.did_insert_dom_node = inserted;
        v.will_remove_dom_node = removed;
        v.node_created = made;
        break :blk v;
    };
};

test "DevTools hears of a direct insertion after it and of a direct removal before it; a tree only the removed node held is torn down by the generic call" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.n = doc.createElement('i'); globalThis.t = doc.createTextNode('t'); globalThis.away = doc.createElement('p'); 'ok'");
    var before = try fixture.counter("direct_writes");
    {
        var agent: Agent = .{};
        try agent.begin(&fixture);
        defer agent.end();
        try fixture.expectOk("el.appendChild(n); el.insertBefore(t, n); n.remove(); el.removeChild(t); away.appendChild(n); n.remove(); n.parentNode ? 'still there' : 'ok'");
        try testing.expectEqualStrings("+i div +text div -i div -text div +i p out -i p out ", agent.heard.items);
    }
    try testing.expectEqual(before + 6, try fixture.counter("direct_writes"));
    // `n` is all that script ever had of its tree.
    try fixture.expectOk("(() => { const box = doc.createElement('div'); box.innerHTML = '<section><p><i></i></p></section>'; globalThis.n = box.querySelector('i'); box.textContent = ''; })(); n.isConnected ? 'connected' : 'ok'");
    before = try fixture.counter("direct_writes");
    try fixture.expectOk("n.remove(); n.parentNode ? 'still there' : 'ok'");
    try testing.expectEqual(before, try fixture.counter("direct_writes"));
}

test "DevTools hears of the Text that goes and of the Text that comes, by a direct setter too, and of two nodes always" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.line = el.appendChild(doc.createElement('p')); 'ok'");
    const before = try fixture.counter("direct_writes");
    var agent: Agent = .{};
    try agent.begin(&fixture);
    defer agent.end();
    // The first comes to an element that is empty, the second in the place of one that script holds: both directly.
    try fixture.expectOk("line.textContent = 'a'; globalThis.first = line.firstChild; line.textContent = 'b'; first.parentNode ? 'still there' : 'ok'");
    try testing.expectEqual(before + 2, try fixture.counter("direct_writes"));
    try testing.expectEqualStrings("+text p -text p +text p ", agent.heard.items);
    // Nobody holds the second. Without an agent it would take the string; to a client the third is another node.
    agent.heard.clearRetainingCapacity();
    try fixture.expectOk("line.textContent = 'c'; line.textContent === 'c' && line.childNodes.length === 1 ? 'ok' : line.textContent");
    try testing.expectEqualStrings("-text p +text p ", agent.heard.items);
}

/// Two documents, the same changes in the same order: the second one's are made with the direct path closed. Then
/// everything that hangs from the tree is read of the two.
const two_documents =
    \\globalThis.bad = [];
    \\globalThis.docs = []; globalThis.all = []; globalThis.live = []; globalThis.ranges = []; globalThis.seeds = [20261222, 20261222];
    \\const css = 'p:first-child { color: rgb(1, 0, 0) } b:last-child { margin-left: 1px } i:nth-child(2) { margin-left: 2px } p + b { padding-left: 3px } div:empty { padding-top: 4px } p:has(> i) { padding-right: 6px } #r1 ~ i { margin-top: 5px }';
    \\for (let at = 0; at < 2; at++) {
    \\  const d = document.body.appendChild(document.createElement('iframe')).contentDocument;
    \\  d.head.appendChild(d.createElement('style')).textContent = css;
    \\  for (let i = 0; i < 10; i++) { const p = d.body.appendChild(d.createElement(i % 3 ? 'p' : 'div')); if (i % 2) p.appendChild(d.createElement('b')); }
    \\  d.pattern = d.createElement('template'); d.pattern.innerHTML = '<p class=k><b>x</b><i></i></p><i id=r3></i>';
    \\  const nodes = [...d.body.querySelectorAll('*')];
    \\  for (let i = 0; i < 30; i++) { const n = i % 5 === 4 ? d.createTextNode('t' + i) : i % 5 === 3 ? d.createComment('c' + i) : d.createElement(['i', 'b', 'p'][i % 3]); if (n.nodeType === 1 && i % 2) n.id = 'r' + (i % 7); if (n.nodeType === 1 && i % 4 === 0) n.className = 'k'; nodes.push(n); }
    \\  docs.push(d); all.push(nodes);
    \\  live.push([d.getElementsByTagName('i'), d.getElementsByClassName('k'), d.body.children, ...nodes.slice(0, 5).map((e) => e.childNodes)]);
    \\}
    \\globalThis.place = (at, n) => n ? all[at].indexOf(n) : -1;
    \\globalThis.change = (at, steps) => {
    \\  const pick = (n) => { seeds[at] = (Math.imul(seeds[at], 1103515245) + 12345) & 0x7fffffff; return (seeds[at] >> 8) % n; };
    \\  const nodes = all[at], d = docs[at];
    \\  for (let i = 0; i < steps; i++) {
    \\    const what = pick(32), n = nodes[pick(nodes.length)], into = nodes[pick(nodes.length)], where = pick(3), holds = into.nodeType === 1;
    \\    try {
    \\      if (what < 5) into.appendChild(n);
    \\      else if (what < 9) into.insertBefore(n, where ? into.firstChild : into.childNodes[1] ?? null);
    \\      else if (what < 13) n.remove();
    \\      else if (what < 16) { if (into.firstChild) into.removeChild(where ? into.firstChild : into.lastChild); }
    \\      else if (what < 17) d.body.appendChild(n);
    \\      else if (what < 18) d.body.insertBefore(n, d.body.childNodes[where] ?? null);
    \\      else if (what < 19 && ranges[at] && into.isConnected) ranges[at].setStart(into, pick((into.childNodes.length || 0) + 1));
    \\      else if (what === 20) { if (holds) where ? into.append(n) : into.prepend(n); }
    \\      else if (what === 21) into.before(n);
    \\      else if (what === 22) into.after(n);
    \\      else if (what < 25) { if (into.parentNode) into.replaceWith(n); }
    \\      else if (what === 25) { if (holds && into.childNodes.length < 2) into.replaceChildren(n); }
    \\      else if (what === 26) { if (holds && into.childNodes.length < 2) into.replaceChildren(); }
    \\      else if (what === 27) { if (into.firstChild) into.replaceChild(n, where ? into.firstChild : into.lastChild); }
    \\      else if (what > 29) { const c = where ? d.importNode(d.pattern.content, true) : d.pattern.content.cloneNode(true), old = nodes.length - 1 - pick(20); nodes[old].remove(); nodes[old] = where === 2 ? c.lastChild : c.firstChild; if (holds) into.append(c); }
    \\      else if (what > 27) { const f = d.createDocumentFragment(); f.append(n); if (where) f.append(nodes[pick(nodes.length)]); if (holds) into.insertBefore(f, where === 1 ? into.firstChild : null); }
    \\      else if (n.nodeType !== 1) { const v = 'd' + pick(99); if (where) n.data = v; else n.nodeValue = v; }
    \\      else if (where && into.nodeType === 1 && into.childNodes.length < 2 && into.parentNode) into.textContent = 'w' + pick(9);
    \\      else if (n.nodeType === 1) n.id = 'r' + pick(7);
    \\    } catch (e) { if (e.name !== 'HierarchyRequestError') bad.push(at + ' ' + i + ': ' + e); }
    \\  }
    \\};
    \\globalThis.read = (at) => {
    \\  const d = docs[at], view = d.defaultView, out = [d.body.innerHTML];
    \\  for (const n of all[at]) out.push([place(at, n.parentNode), place(at, n.previousSibling), place(at, n.nextSibling), n.isConnected, n.childNodes.length, n.nodeValue].join());
    \\  for (let i = 0; i < 7; i++) out.push(place(at, d.getElementById('r' + i)), place(at, d.querySelector('#r' + i)));
    \\  for (const s of ['i', '.k', 'p > b', 'p:first-child', 'b:last-child', ':empty', 'p:has(> i)', '#r1 ~ i']) out.push([...d.querySelectorAll(s)].map((n) => place(at, n)).join());
    \\  for (const c of live[at]) out.push([...c].map((n) => place(at, n)).join());
    \\  for (const e of all[at]) { if (e.nodeType !== 1 || !e.isConnected) continue; const s = view.getComputedStyle(e); out.push([s.color, s.marginLeft, s.marginTop, s.paddingLeft, s.paddingRight, s.paddingTop].join()); }
    \\  if (ranges[at]) out.push([place(at, ranges[at].startContainer), ranges[at].startOffset, place(at, ranges[at].endContainer), ranges[at].endOffset].join());
    \\  return out;
    \\};
    \\globalThis.compare = (when) => {
    \\  const [a, b] = [read(0), read(1)];
    \\  a.forEach((x, i) => { if (x !== b[i]) bad.push(when + ' [' + i + ']: ' + x + ' for ' + b[i]); });
    \\  return bad.length ? bad.slice(0, 6).join('\n') : 'ok';
    \\};
    \\'ok'
;

test "what a page can read after thousands of mixed changes is what the generic path leaves" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(two_documents);
    const before = if (counts) try fixture.counter("direct_writes") else 0;
    for (0..60) |round| {
        // Two thirds of the way a range comes to each, which the changes move.
        if (round == 40) try fixture.expectOk("docs.forEach((d, at) => { ranges[at] = d.createRange(); ranges[at].selectNodeContents(d.body); }); 'ok'");
        try fixture.expectOk("change(0, 100); 'ok'");
        const direct = if (counts) try fixture.counter("direct_writes") else 0;
        {
            const generic = dom.node_steps.overrideDirectForTest(false);
            defer generic.restore();
            try fixture.expectOk("change(1, 100); 'ok'");
        }
        if (counts) try testing.expectEqual(direct, try fixture.counter("direct_writes"));
        try fixture.expectOk("compare('after a round')");
        if (round % 20 == 19) try fixture.collect();
    }
    if (counts) try testing.expect(try fixture.counter("direct_writes") - before > 1000);
}

test "a node that moves within its parent, or takes a sibling's place, leaves a range's offsets where the generic member leaves them" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // Each of four children with each other, with itself and with none, for a range with its boundaries at each two offsets of
    // the parent. "Insert" counts the new place (step 5) while the node still has its old one, and only then takes it from there
    // (step 7.1), so a boundary right before the node stays where the two together leave it. "Replace" takes the child out first
    // (step 11), the node itself where that is the child.
    try fixture.expectOk(
        \\globalThis.offsets = (d) => {
        \\  const box = d.body.appendChild(d.createElement('div')), kids = ['a', 'b', 'i', 'p'].map((name) => d.createElement(name)), range = d.createRange(), out = [];
        \\  const changes = {
        \\    insertBefore: (n, at) => box.insertBefore(n, at), before: (n, at) => at ? at.before(n) : box.prepend(n), after: (n, at) => at ? at.after(n) : box.append(n),
        \\    replaceWith: (n, at) => at ? at.replaceWith(n) : box.appendChild(n), replaceChild: (n, at) => at ? box.replaceChild(n, at) : n.remove(),
        \\  };
        \\  for (const [name, change] of Object.entries(changes)) for (let i = 0; i < 4; i++) for (let c = 0; c <= 4; c++) for (let start = 0; start <= 4; start++) for (let end = start; end <= 4; end++) {
        \\    box.replaceChildren(...kids);
        \\    range.setStart(box, start); range.setEnd(box, end);
        \\    change(kids[i], kids[c] ?? null);
        \\    out.push(name + ' of ' + i + ' and ' + c + ', ' + start + ' to ' + end + ': ' + range.startOffset + ' to ' + range.endOffset);
        \\  }
        \\  return out;
        \\};
        \\globalThis.two = [1, 2].map(() => document.body.appendChild(document.createElement('iframe')).contentDocument);
        \\'ok'
    );
    const before = if (counts) try fixture.counter("direct_writes") else 0;
    try fixture.expectOk("globalThis.direct = offsets(two[0]); 'ok'");
    // A sibling in another's place is no direct change; the node itself in its own is one.
    if (counts) try testing.expect(try fixture.counter("direct_writes") - before >= 1000);
    {
        const generic = dom.node_steps.overrideDirectForTest(false);
        defer generic.restore();
        try fixture.expectOk("globalThis.stepped = offsets(two[1]); 'ok'");
    }
    try fixture.expectOk("direct.length === 1500 && direct.every((d, at) => d === stepped[at]) ? 'ok' : direct.filter((d, at) => d !== stepped[at]).slice(0, 6).join('; ')");
}

test "a node that goes, and one that comes, moves the offsets of one range or of two as the generic member does" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // The question reads each range's boundary points, and the change of one range alone is made of what it read; with a second
    // range that has a boundary there, or one that has none, the ranges are walked again.
    try fixture.expectOk(
        \\globalThis.apart = (d) => {
        \\  const box = d.body.appendChild(d.createElement('div')), kids = ['a', 'b', 'i', 'p'].map((name) => d.createElement(name)), ranges = [d.createRange(), d.createRange()], out = [];
        \\  const offsets = () => ranges.map((range) => range.startOffset + ' to ' + range.endOffset).join(' and ');
        \\  for (let i = 0; i < 4; i++) for (let start = 0; start <= 4; start++) for (let end = start; end <= 4; end++) for (let other = 0; other <= 5; other++) for (const last of [false, true]) {
        \\    box.replaceChildren(...kids);
        \\    ranges[0].setStart(box, start); ranges[0].setEnd(box, end);
        \\    if (other < 5) ranges[1].setStart(box, other), ranges[1].setEnd(box, 4); else ranges[1].selectNode(box);
        \\    kids[i].remove();
        \\    const gone = offsets();
        \\    box.insertBefore(kids[i], last ? null : kids[(i + 1) % 4]);
        \\    out.push(i + ', ' + start + ' to ' + end + ' and ' + other + ': ' + gone + ', then ' + offsets());
        \\  }
        \\  return out;
        \\};
        \\globalThis.two = [1, 2].map(() => document.body.appendChild(document.createElement('iframe')).contentDocument);
        \\'ok'
    );
    const before = if (counts) try fixture.counter("direct_writes") else 0;
    try fixture.expectOk("globalThis.direct = apart(two[0]); 'ok'");
    if (counts) try testing.expect(try fixture.counter("direct_writes") - before >= 1440);
    {
        const generic = dom.node_steps.overrideDirectForTest(false);
        defer generic.restore();
        try fixture.expectOk("globalThis.stepped = apart(two[1]); 'ok'");
    }
    try fixture.expectOk("direct.length === 720 && direct.every((d, at) => d === stepped[at]) ? 'ok' : direct.filter((d, at) => d !== stepped[at]).slice(0, 6).join('; ')");
}
