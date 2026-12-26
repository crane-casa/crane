// GitHub #1532: a frame that is moved, removed or replaced, and a handler of its document that changes the tree in that moment (bst598_moved_frames_test.zig).
// `table()` has a line for each way and each act: the way | the act | what the call threw | whether the handler ran | the trees there are after it.
// `astray()`: a tree with two frames is removed, and the handler of the first gives it to another place while the second still has its page: the way | what the
// handler's call threw | how often the second's handler ran in it, and what it did | the trees there are after it.
(() => {
  const ways = {
    'insertBefore': (s) => s.to.insertBefore(s.a, s.ref), 'appendChild': (s) => s.to.appendChild(s.a), 'replaceChild': (s) => s.to.replaceChild(s.a, s.ref),
    'append': (s) => s.to.append(s.a), 'append several': (s) => s.to.append(s.a, s.b, 'text'), 'prepend': (s) => s.to.prepend(s.a), 'before': (s) => s.ref.before(s.a), 'after': (s) => s.ref.after(s.a), 'replaceWith': (s) => s.ref.replaceWith(s.a),
    'replaceWith, the frame': (s) => s.a.replaceWith(s.x), 'replaceChild, the frame': (s) => s.from.replaceChild(s.x, s.a), 'replaceChildren': (s) => s.to.replaceChildren(s.a, s.b), 'replaceChildren, the frames': (s) => s.from.replaceChildren(s.x),
    'insertAdjacentElement': (s) => s.ref.insertAdjacentElement('beforebegin', s.a), 'moveBefore': (s) => s.to.moveBefore(s.a, s.ref), 'adoptNode': (s) => { document.implementation.createHTMLDocument('').adoptNode(s.a); },
    'range': (s) => { const r = document.createRange(); r.setStartBefore(s.ref); r.insertNode(s.a); }, 'surround': (s) => { const r = document.createRange(); r.selectNode(s.a); r.surroundContents(s.x); }, 'innerHTML': (s) => { s.from.innerHTML = '<i>new</i>'; }, 'removeChild': (s) => s.from.removeChild(s.a), 'remove a tree': (s) => s.from.remove(),
  };
  const acts = {
    'removes the reference': (s) => s.ref.remove(), 'moves the reference': (s) => s.other.append(s.ref), 'removes the parent': (s) => s.to.remove(), 'moves the parent into the frame': (s) => s.a.append(s.to), 'moves the parent': (s) => s.other.append(s.to), 'places the frame elsewhere': (s) => s.other.append(s.a), 'places it before the reference': (s) => s.to.insertBefore(s.a, s.ref),
    'puts one before the reference': (s) => s.to.insertBefore(s.y, s.ref), 'removes the other frame': (s) => s.b.remove(), 'moves the other frame': (s) => s.other.append(s.b), 'empties the parent': (s) => { s.to.textContent = ''; }, 'removes where it was': (s) => s.from.remove(), 'puts one where it was': (s) => s.from.prepend(s.y),
    'opens the document anew': () => { document.open(); document.write('<p>anew'); document.close(); },
  };
  const show = (n) => n.nodeType === 3 ? JSON.stringify(n.data) : (n.id.replace(/\d+$/, '') || n.localName) + (n.childNodes.length ? '(' + [...n.childNodes].map(show).join(' ') + ')' : '');
  let k = 0;
  const one = (way, act) => {
    k++; const s = {}; const root = document.createElement('main'); document.body.append(root);
    root.innerHTML = '<div id=from><iframe id=a></iframe><iframe id=b></iframe></div><div id=to><p id=before></p><p id=ref></p><p id=last></p></div><div id=other></div>';
    for (const e of root.querySelectorAll('[id]')) { s[e.id] = e; e.id += k; } s.x = document.createElement('b'); s.x.id = 'x' + k; s.y = document.createElement('u'); s.y.id = 'y' + k; const ran = [];
    if (act) { let once = false; const f = () => { if (once) return; once = true; try { acts[act](s); ran.push('ran'); } catch (e) { ran.push(e.name); } }; s.a.contentWindow.addEventListener('pagehide', f); s.a.contentWindow.addEventListener('unload', f); }
    let said; try { ways[way](s); said = 'ok'; } catch (e) { said = e.name; }
    const at = [root, ...['a', 'b', 'ref', 'to', 'x', 'y'].map((n) => s[n]).filter((n) => { let r = n; while (r.parentNode) r = r.parentNode; return r !== document; })].filter((n) => n === root || !n.parentNode);
    const line = [way, act || '-', said, ran.join() || '-', at.map(show).join(' + ')].join(' | '); root.remove(); return line;
  };
  globalThis.table = () => { const lines = []; for (const way in ways) { lines.push(one(way, null)); for (const act in acts) lines.push(one(way, act)); } return lines.join('\n'); };

  const places = {
    'in another document': (s) => { s.elsewhere.adoptNode(s.tree); return s.tree; }, 'in the body of another': (s) => { s.elsewhere.body.append(s.tree); return s.tree; }, 'in none': (s) => s.tree,
    'in a fragment': (s) => { const f = document.createDocumentFragment(); for (const n of [s.p, s.tree, s.q]) f.append(n); return f; }, 'in the fragment of another': (s) => { const f = s.elsewhere.createDocumentFragment(); for (const n of [s.p, s.tree, s.q]) f.append(n); return f; },
  };
  const moves = {
    'moves it': (s, at) => s.to.insertBefore(at === s.tree ? s.b : at, s.ref), 'replaces one with it': (s, at) => s.to.replaceChild(at === s.tree ? s.b : at, s.ref), 'replaces it': (s) => s.b.replaceWith(s.x), 'replaces all with it': (s, at) => s.to.replaceChildren(at === s.tree ? s.b : at),
    'replaces all around it': (s) => s.tree.replaceChildren(s.x), 'empties around it': (s) => { s.tree.textContent = ''; }, 'puts several elsewhere': (s) => s.to.append(s.x, s.b, s.y), 'removes it': (s) => s.b.remove(), 'adopts it': (s) => document.adoptNode(s.b), 'moves all to the end': (s, at) => s.other.append(at),
  };
  const answers = {
    'places it elsewhere': (s) => s.other.append(s.b), 'places its tree elsewhere': (s) => s.other.append(s.tree), 'removes the reference': (s) => s.ref.remove(), 'moves the parent into it': (s) => s.b.append(s.to), 'moves the parent into its tree': (s) => s.tree.append(s.to),
    'takes the ones beside it': (s) => { s.p.remove(); s.other.append(s.q); }, 'takes the new one': (s) => s.other.append(s.x), 'puts a tree into the parent': (s) => s.to.prepend(s.y),
  };
  globalThis.astray = () => {
    const lines = []; let run = 0;
    for (const place in places) for (const move in moves) for (const answer in answers) {
      const s = { elsewhere: document.implementation.createHTMLDocument('') }; run++;
      for (const n of ['tree', 'to', 'ref', 'last', 'other', 'p', 'q', 'x', 'y']) { s[n] = document.createElement('div'); s[n].id = n + run; } for (const n of ['a', 'b']) { s[n] = document.createElement('iframe'); s[n].id = n + run; }
      s.tree.append(s.a, s.b); s.to.append(s.ref, s.last); const root = document.createElement('main'); root.append(s.tree, s.to, s.other); document.body.append(root);
      let said = '-', ran = [], once = false;
      const heard = () => { if (once) return; once = true; try { answers[answer](s); ran.push('ran'); } catch (e) { ran.push(e.name); } };
      s.a.contentWindow.addEventListener('pagehide', () => { try { moves[move](s, places[place](s)); said = 'ok'; } catch (e) { said = e.name; } said += ran.length ? '' : ', unheard'; });
      s.b.contentWindow.addEventListener('pagehide', heard); s.b.contentWindow.addEventListener('unload', heard);
      s.tree.remove();
      const tops = new Set(); for (const n of ['tree', 'to', 'ref', 'last', 'other', 'a', 'b', 'p', 'q', 'x', 'y']) { let up = s[n], far = 0; while (up.parentNode && up.parentNode !== document.body) { up = up.parentNode; if (++far > 100) throw new Error([place, move, answer].join(', ') + ': a node is above itself'); } tops.add(up); }
      const seen = new Set(); const walk = (n) => { if (seen.has(n)) throw new Error([place, move, answer].join(', ') + ': a node is there twice'); seen.add(n); let before = null; for (let c = n.firstChild; c; c = c.nextSibling) { if (c.parentNode !== n || c.previousSibling !== before) throw new Error([place, move, answer].join(', ') + ': the links are not those of a tree'); walk(c); before = c; } if (n.lastChild !== before) throw new Error([place, move, answer].join(', ') + ': the last child is another'); };
      for (const top of tops) walk(top);
      lines.push([place, move, answer, said, ran.join() || '-', [...tops].map((n) => n.nodeType === 9 ? 'document(' + [...n.body.childNodes].map(show).join(' ') + ')' : n.nodeType === 11 ? 'fragment(' + [...n.childNodes].map(show).join(' ') + ')' : show(n)).sort().join(' + ')].join(' | '));
      root.remove();
    }
    return lines.join('\n');
  };

  // Trees of elements, texts and frames in one another, changed at random, by script and by the handlers of each frame that leaves. After each change the
  // links have to be those of one tree, and every node is somewhere once.
  globalThis.wander = (seed, steps) => {
    let r = seed >>> 0; const any = (n) => { r = (Math.imul(r, 1103515245) + 12345) >>> 0; return (r >>> 8) % n; };
    const nodes = []; const host = document.createElement('section'); document.body.append(host);
    for (let i = 0; i < 26; i++) { const n = i % 4 === 3 ? document.createElement('iframe') : i % 9 === 8 ? document.createTextNode('t' + i) : document.createElement('div'); if (n.nodeType === 1) n.id = 'n' + i; nodes.push(n); (i % 5 ? nodes[any(i)].nodeType === 1 ? nodes[any(i)] : host : host); }
    let near = [];
    const some = () => near.length && any(4) ? near[any(near.length)] : nodes[any(nodes.length)];
    const parent = () => { for (;;) { const n = any(6) ? some() : host; if (n.nodeType === 1) return n; } }, pick = some;
    const child = (p) => { const l = p.childNodes; return l.length ? l[any(l.length)] : null; };
    let deep = 0, heard = 0, thrown = 0;
    const change = () => {
      const p = parent(), n = pick(), k = any(17);
      try {
        if (k < 3) p.insertBefore(n, child(p)); else if (k === 3) p.append(n, pick()); else if (k === 4) { const c = child(p); if (c) p.replaceChild(n, c); } else if (k === 5) n.remove();
        else if (k === 6) n.replaceWith(pick()); else if (k === 7) n.before(pick()); else if (k === 8) n.after(pick(), pick()); else if (k === 9) p.replaceChildren(n, pick()); else if (k === 10) { const f = document.createDocumentFragment(); f.append(n, pick()); p.insertBefore(f, child(p)); }
        else if (k === 11) { const c = document.createRange(); c.selectNodeContents(p); c.deleteContents(); } else if (k === 12) { const c = document.createRange(); c.selectNodeContents(p); p.append(c.extractContents()); } else if (k === 13) p.textContent = '';
        else if (k === 14) { const d = document.implementation.createHTMLDocument(''); d.adoptNode(n); if (any(2)) d.body.append(n); } else if (k === 15) { const c = document.createRange(); c.selectNode(n); c.surroundContents(document.createElement('div')); } else p.moveBefore(n, child(p));
      } catch (e) { if (!(e instanceof DOMException)) throw e; thrown++; }
    };
    const listen = () => { for (const f of nodes) if (f.localName === 'iframe' && f.contentWindow && !f.contentWindow.listens) { f.contentWindow.listens = true; const h = () => {
      if (deep > 3) return; deep++; heard++;
      // Half of them give the tree that is being removed another place first, with the frames in it that are still to hear of it; then most of what they do is about its nodes.
      let top = f; while (top.parentNode) top = top.parentNode; const inTop = nodes.filter((n) => n !== top && top.contains(n));
      try {
        if (any(2)) { const k = any(4), other = document.implementation.createHTMLDocument(''); if (k === 0) other.adoptNode(top); else if (k === 1) other.body.append(top); else if (k === 2) { const g = document.createDocumentFragment(); g.append(pick(), top); if (any(2)) parent().insertBefore(g, null); } else other.createDocumentFragment().append(top); }
      } catch (e) { if (!(e instanceof DOMException)) throw e; thrown++; }
      try { near = any(3) ? inTop : []; for (let i = any(3); i >= 0; i--) change(); listen(); } finally { near = []; deep--; }
    }; f.contentWindow.addEventListener('pagehide', h); f.contentWindow.addEventListener('unload', h); } };
    const check = (step) => {
      const roots = new Set([document]); for (const n of [host, ...nodes]) { let up = n, far = 0; while (up.parentNode) { up = up.parentNode; if (++far > 100) throw new Error('step ' + step + ': a node is above itself'); } roots.add(up); }
      const seen = new Map();
      const walk = (p) => { let before = null; for (let n = p.firstChild; n; n = n.nextSibling) { if (n.parentNode !== p) throw new Error('step ' + step + ': a child has another parent'); if (n.previousSibling !== before) throw new Error('step ' + step + ': a link back leads elsewhere'); if (seen.has(n)) throw new Error('step ' + step + ': a node is there twice'); seen.set(n, p); walk(n); before = n; } if (p.lastChild !== before) throw new Error('step ' + step + ': the last child is another'); };
      for (const n of roots) walk(n);
      for (const n of nodes) { if (n.parentNode && seen.get(n) !== n.parentNode) throw new Error('step ' + step + ': a node is not among its parent\'s children'); let up = n; while (up.parentNode) up = up.parentNode; if (n.isConnected !== (up.nodeType === 9)) throw new Error('step ' + step + ': isConnected'); if (n.parentNode && n.ownerDocument !== (n.parentNode.ownerDocument ?? n.parentNode)) throw new Error('step ' + step + ': a node of another document than its parent'); }
    };
    for (let step = 0; step < steps; step++) { listen(); change(); check(step); if (!host.isConnected) document.body.append(host); }
    host.remove(); check(steps); return 'whole, ' + (heard ? 'heard' : 'not heard') + ', ' + (thrown ? 'thrown' : 'not thrown');
  };
})();
