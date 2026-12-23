// A walk of random steps over components - shadow hosts, their shadow trees, slots, custom elements - that are made, moved
// between their light and shadow trees, two documents and each other, cloned, renamed, assigned, listened to, observed and
// dropped. After each step it says what script sees of a random node that it kept, and after each round the whole of every tree
// that one of them is in. The same seed says the same, in any page and any browser, whatever a collector does meanwhile.
//
//   walk.begin(seed, { collects, chrome, placed })   the walk of a seed. `collects`: TestUtils.gc() at random steps. `chrome`:
//                                            without what Chrome 160 does otherwise than the standard (below), 'parts' or
//                                            'documents'. `placed`: each component begins in the document
//   walk.round(60)                           that many steps, and what they saw, as lines of text
//   walk.end()                               everything is let go
//
// Used by ins653_lives_test.zig, and in a browser by component_walk.html.
globalThis.walk = (() => {
  const inert = document.implementation.createHTMLDocument('');
  const place = document.body.appendChild(document.createElement('section')), slots = document.getElementsByTagName('slot');
  const pattern = document.createElement('template');
  pattern.innerHTML = '<header id="top"><slot name="title">none</slot></header><main><slot></slot></main>';
  const sheet = new CSSStyleSheet();
  const styles = '<style>:host { color: rgb(1, 1, 1) } ::slotted(*) { color: rgb(2, 2, 2) } slot { color: rgb(3, 3, 3) } h2 { color: rgb(4, 4, 4) }</style>';
  // What script holds from one step to the next, and nothing beside.
  const kept = [], ranges = [], observers = [];
  let tell = () => {}, round = () => '';

  customElements.define('x-part', class extends HTMLElement {
    constructor() { super(); this.attachShadow({ mode: 'open' }).innerHTML = '<b>part</b><slot></slot>'; }
    connectedCallback() { tell('in', this); }
    disconnectedCallback() { tell('out', this); }
    adoptedCallback() { tell('adopted', this); }
  });

  const begin = (seed, { collects = false, chrome = '', placed = false } = {}) => {
    let state = seed, made = 0;
    const heard = [];
    const draw = (n) => { state = (Math.imul(state, 1103515245) + 12345) >>> 0; return (state >>> 16) % n; };
    const any = (list) => list[draw(list.length)], node = () => any(kept);
    const keep = (n) => { if (kept.length < 24) kept.push(n); else kept[draw(24)] = n; };
    const size = (n) => n.querySelectorAll ? n.querySelectorAll('*').length : 0;

    // What script sees of a node, by the names the walk gave it and never by its identity.
    const name = (n) => !n ? '-' : n.nodeType === 1 ? n.localName + (n.getAttribute('n') ?? '') + (n.id && '#' + n.id) + (n.slot && '/' + n.slot)
      : n.nodeType === 3 ? "'" + n.data + "'" : n.nodeType === 11 ? (n.host ? 'shadow of ' + name(n.host) : 'fragment') : n.nodeName;
    const look = (n) => {
      const root = n.getRootNode(), saw = [name(n), n.parentNode ? name(n.parentNode) + ':' + [...n.parentNode.childNodes].indexOf(n) : 'alone', name(root), name(n.getRootNode({ composed: true })), n.isConnected, n.childNodes.length, n.ownerDocument === inert];
      if (n.assignedSlot !== undefined) saw.push('in ' + name(n.assignedSlot));
      if (n.localName === 'slot') saw.push(n.assignedNodes().map(name).join('+'), n.assignedNodes({ flatten: true }).map(name).join('+'));
      if (n.shadowRoot) saw.push(n.shadowRoot.host === n, n.shadowRoot.childNodes.length, n.shadowRoot.adoptedStyleSheets.length);
      if (root.getElementById) saw.push(name(root.getElementById('top')), name(root.getElementById('id3')));
      if (seed % 2 && n.nodeType === 1) saw.push(getComputedStyle(n).color);
      return saw.join(' ');
    };
    const text = (n) => n.nodeType === 3 ? name(n) : '<' + name(n) + (n.shadowRoot ? '{' + [...n.shadowRoot.childNodes].map(text).join('') + '}' : '') + [...n.childNodes].map(text).join('') + '>';
    const top = (n) => { const root = n.getRootNode({ composed: true }); return root.nodeType === 9 ? place : root; };

    // WHAT CHROME 160 DOES OTHERWISE THAN THE STANDARD, which a walk that is compared with it leaves out:
    // - DOM "convert nodes into a node" puts several nodes into a fragment first; Chrome does not, so a range in one of them
    //   ends up elsewhere, and a refused insertion has not moved them;
    // - an insertion is checked before a fragment's children leave it (a shadow root is a fragment); in Chrome they have left it,
    //   and one that is put into itself is not refused at all;
    // - "replace" takes the child out (step 11) before a fragment's children leave their place ("insert" step 4), and in Chrome
    //   they go first: custom elements hear of it;
    // - "insert" counts the offsets of the parent's ranges (step 5) before it adopts the node, which takes it out of its old place
    //   (step 7.1): where a node moves within its parent, a boundary in it or in the parent may come out one off;
    // - "adopt" gives an element and a shadow root the registry of their new document, which is none in one without a window: no
    //   custom element is upgraded there;
    // - assign() of a slot that is in no shadow tree changes nothing, as such a slot finds no slottables; Chrome tells a slotchange;
    // - an empty name, or an empty slot attribute, where there was none changes nothing ("attribute change steps" of a slot and of
    //   a slottable, steps 1.2 to 1.4), and no name changes a slot of a tree whose assignment is manual; Chrome tells a slotchange;
    // - a slot that assign() gave nodes which are no children of its host has none; Chrome tells a slotchange when it goes.
    const under = (b, a) => { for (; a; a = a.parentNode ?? a.host) if (a === b) return true; return false; };
    const ranged = (b, parent) => b.parentNode === parent && ranges.some((r) => [r.startContainer, r.endContainer].some((at) => at === parent || b.contains(at)));
    const alike = (b, a, parent) => !chrome || !under(b, a) && !ranged(b, parent);
    const call = (n, attribute, to) => { if (!chrome || (to || n.getAttribute?.(attribute)) && n.getRootNode().slotAssignment !== 'manual') n[attribute] = to; };
    const tags = ['div', 'section', 'p', 'span', 'article', ...(chrome === 'documents' ? [] : ['x-part'])], tag = chrome === 'documents' ? 'p' : 'x-part';

    const element = () => { const n = document.createElement(any(tags)); if (draw(2)) n.setAttribute('n', made++); return n; };
    const fill = [
      (to) => to.append(pattern.content.cloneNode(true)),
      (to) => { to.innerHTML = '<p>a<slot></slot></p><slot name=title></slot><slot name=title><b>fallback</b></slot>'; },
      (to) => { const s = document.createElement('slot'); if (draw(2)) s.name = 'title'; to.append(s, 'text' + made++); },
      (to) => { const inner = host(); to.append(element(), inner); if (draw(2)) inner.append(document.createElement('slot')); },
      (to) => { to.innerHTML = styles + '<slot name=title></slot><slot></slot>'; },
      () => {},
    ];
    const host = () => {
      const n = element(), s = n.shadowRoot ?? n.attachShadow({ mode: draw(6) ? 'open' : 'closed', clonable: draw(2) === 1, slotAssignment: draw(5) ? 'named' : 'manual', delegatesFocus: draw(4) === 0 });
      any(fill)(s);
      if (draw(2)) { const title = document.createElement('h2'); title.slot = 'title'; title.textContent = 'Title ' + made++; n.append(title); }
      if (draw(2)) n.append(element(), 'text' + made++);
      if (draw(12) === 0) s.adoptedStyleSheets = [sheet];
      if (draw(4) === 0) keep(s);
      if (draw(3) === 0) s.addEventListener('slotchange', hear);
      if (placed) place.append(n);
      return n;
    };
    // From a node that is kept to one beside it, which is kept in its place.
    const go = () => {
      const at = draw(kept.length), n = kept[at];
      const to = any([n.parentNode, n.firstChild, n.lastChild, n.nextSibling, n.previousSibling, n.host, n.shadowRoot, n.assignedSlot, n.assignedNodes?.()[0], n.getRootNode(), n.getRootNode({ composed: true })]);
      if (to && !to.contains(place)) kept[at] = to;
    };
    tell = (what, n) => heard.push(what + ' ' + name(n));
    const hear = (e) => { if (!chrome || !e.target.given) heard.push(e.type + ' ' + name(e.target)); };
    const told = (records) => heard.push(...records.map((r) => r.type + ' ' + name(r.target) + ' ' + r.addedNodes.length + ' ' + r.removedNodes.length));

    const does = [
      () => keep(host()), () => keep(host()), () => keep(host()), go, go, go, go,
      () => { const a = node(), b = node(); if (alike(b, a, a)) a.append(b); },
      () => { const a = node(), b = node(); if (alike(b, a, a)) a.insertBefore(b, a.firstChild); },
      () => { const a = node(), b = node(); if (!chrome) a.replaceWith(b, 'text' + made++); else if (b.nodeType !== 11 && alike(b, a, a.parentNode)) a.replaceWith(b); },
      () => { const a = node(), b = node(); if (alike(b, a, a)) a.moveBefore(b, null); },
      () => { const b = node(); if (alike(b, place, place)) place.append(b); },
      () => { const b = node(); if (!chrome) place.prepend(b, 'text' + made++); else if (alike(b, place, place)) place.prepend(b); },
      () => { const b = node(); if (alike(b, place, place)) place.moveBefore(b, place.firstChild); },
      () => { any(chrome === 'parts' ? [document] : [inert, document]).adoptNode(node()); },
      () => { place.replaceChildren(); },
      () => { const b = node(); if (!chrome || b.nodeType !== 11 && alike(b, place, place)) place.replaceChildren(b); },
      () => { const n = host(); keep(n); place.append(n); },
      () => { node().remove(); },
      () => { node().replaceChildren(); },
      () => { const a = node(), b = node(); if (!chrome) a.replaceChildren(...draw(3) ? [b] : [b, 'text' + made++]); else if (b.nodeType !== 11 && alike(b, a, a)) a.replaceChildren(b); },
      () => { node().textContent = draw(2) ? 'text' + made++ : ''; },
      () => { node().id = any(['top', 'id3', '']); },
      () => { call(node(), 'slot', any(['title', '', 'other'])); },
      () => { call(node(), 'name', any(['title', '', 'other'])); },
      () => { const n = node(); if (size(n) < 60) keep(n.cloneNode(true)); },
      () => { const n = node(); if (size(n) < 60) keep(document.importNode(n, true)); },
      () => { node().innerHTML = '<i>x</i><slot id=id3></slot>'; },
      () => { node().innerHTML = '<' + tag + '>light</' + tag + '>'; },
      () => { node().setHTMLUnsafe('<div><template shadowrootmode=open shadowrootclonable><slot></slot></template><p>in</p></div>'); },
      () => { const all = kept.filter((n) => n.localName === 'slot' && (!chrome || n.getRootNode().host)); if (all.length) { const s = any(all); s.given = true; s.assign(...[node(), node()].filter((n) => n.nodeType !== 11)); } },
      () => { node().normalize(); },
      () => { node().addEventListener('slotchange', hear); },
      () => { const range = document.createRange(); range.selectNodeContents(node()); ranges[draw(3)] = range; },
      () => { ranges.pop(); },
      () => { const observer = new MutationObserver(told); observer.observe(node(), { childList: true, subtree: true, attributes: true }); observers.push(observer); if (observers.length > 2) observers.shift().disconnect(); },
      () => { kept.splice(draw(kept.length), 1); }, () => { kept.splice(draw(kept.length), 2); }, () => { kept.splice(draw(kept.length), 4); },
    ];
    round = (count) => {
      // What the microtasks of the last one told.
      const lines = heard.splice(0);
      for (let i = 0; i < count; i++) {
        while (kept.length < 4) keep(host());
        const what = draw(does.length);
        let threw = '';
        try { does[what](); } catch (e) { threw = e.name; }
        if (draw(20) === 0 && collects) TestUtils.gc();
        if (kept.length) lines.push(what + ' ' + threw + ' ' + look(node()));
      }
      lines.push(...ranges.filter((r) => r).map((r) => name(r.startContainer) + ' ' + r.startOffset + ' ' + name(r.endContainer) + ' ' + r.endOffset));
      lines.push(...new Set(kept.map(top).map(text)), slots.length + ' slots');
      return lines.join('\n');
    };
  };
  const end = () => {
    kept.length = ranges.length = 0;
    for (const observer of observers.splice(0)) observer.disconnect();
    place.replaceChildren();
    tell = () => {};
    round = () => '';
  };
  // A round's text as one number.
  const sum = (text) => { let h = 0; for (let i = 0; i < text.length; i++) h = (Math.imul(h, 31) + text.charCodeAt(i)) >>> 0; return h; };
  return { begin, round: (count) => round(count), end, sum };
})();
