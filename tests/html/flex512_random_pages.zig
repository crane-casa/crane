//! Pages of random elements with random rules, changed at random, and what is to be read of them after each change: `start(seed)` makes one, `change()` changes
//! it once or twice, and `read(true)` says every style and every box, `read(false)` a height of the page. The same seed is the same page with the same changes in
//! every document, whatever is kept of its styles: so two of them say the same, and who is wrong is the one that keeps more.
//!
//! Every other page has transitions, some of them of pseudo-elements, which begin with the size of a container, while the page is laid out.
//!
//! A helper, not a test file: flex512_restyle_memo_test.zig and flex512_random_styles_test.zig.

pub const script =
    \\globalThis.start = (seed) => {
    \\  let s = seed;
    \\  const r = (n) => { s = (Math.imul(s, 1103515245) + 12345) >>> 0; return (s >>> 8) % n; };
    \\  const pick = (list) => list[r(list.length)];
    \\  const classes = ['a', 'b', 'c', 'd', 'e'];
    \\  const tags = ['div', 'p', 'span', 'h3', 'a', 'ul', 'li', 'section', 'b', 'details', 'summary', 'button', 'input', 'x-box', 'em'];
    \\  const simple = () => pick(['.a', '.b', '.c', '.d', '.e', 'div', 'span', 'li', 'h3', 'a', '*', '[title]', '[title="x"]', ':first-child', ':nth-child(2n)', ':not(.b)', ':empty', ':has(.c)', ':hover', ':is(.a, .d)', '[data-k]', ':root', ':focus', ':disabled', ':lang(de)', '[dir=rtl]', 'details[open]', ':checked', ':focus-within', ':only-child', ':host']);
    \\  const compound = () => simple() + (r(3) ? '' : pick(['.a', '.b', ':last-child', '[title]', ':not(:first-child)']));
    \\  const selector = () => { let out = compound(); for (let i = r(3); i > 0; i--) out += pick([' ', ' ', ' > ', ' + ', ' ~ ']) + compound(); return out + (r(4) ? '' : pick(['::before', '::after', '::marker'])); };
    \\  const colors = ['red', 'rgb(0, 120, 0)', 'blue', 'inherit', 'currentcolor'];
    \\  // (Each says the same whenever it is read: it runs for longer than anybody waits, and goes in steps.)
    \\  const moves = r(2);
    \\  const transition = () => !moves ? 'order: 1' : 'transition: ' + pick(['all', 'color', 'opacity', 'color, margin-left', 'font-size', 'background-color, border-color']) + ' 1e6s ' + pick(['step-end', 'step-start', 'steps(3, jump-start)']);
    \\  const declaration = () => pick([
    \\    () => 'color: ' + pick(colors), () => 'background-color: ' + pick(colors), () => 'margin-left: ' + r(9) + 'px', () => 'font-size: ' + pick(['12px', '2em', '120%', 'larger', '1rem']),
    \\    () => 'display: ' + pick(['block', 'inline', 'none', 'inline-block', 'list-item', 'flex']), () => 'content: ' + pick(['"x"', 'none', 'attr(title)', 'counter(k)']), () => '--v: ' + r(4) + 'px', () => 'padding-left: var(--v, 1px)',
    \\    () => 'width: ' + pick(['auto', '50%', '10vw', '5em', '3ch']), () => 'border: ' + r(3) + 'px solid', () => 'opacity: 0.' + r(9), () => 'transform: translateX(' + r(5) + 'px)', () => 'border-inherit: 0', () => 'border-color: inherit',
    \\    () => 'counter-increment: k', () => 'line-height: ' + pick(['1', '20px', 'normal']), () => 'direction: ' + pick(['ltr', 'rtl']), () => 'visibility: ' + pick(['visible', 'hidden']), () => !moves ? 'order: 2' : 'transition: margin-left ' + pick(['0s', '9s']), () => 'width: calc(1px * sibling-index())', () => transition(), () => transition(), () => transition(),
    \\  ])();
    \\  let sheet = '';
    \\  for (let i = 12 + r(14); i > 0; i--) { const rule = selector() + ' { ' + declaration() + '; ' + declaration() + ' }\n'; sheet += r(9) ? rule : pick(['@media (min-width: 300px)', '@container (min-width: 50px)', '@scope (.a)', '@layer one', '@starting-style']) + ' { ' + rule + '}\n'; }
    \\  if (moves) {
    \\    sheet += pick(['.a', '.e', 'section', 'div']) + ' { container-type: inline-size }\n';
    \\    for (let i = 3 + r(5); i > 0; i--) {
    \\      const rule = pick(['.a', '.b', '.c', '.d', 'p', 'li', 'span', 'section > *', 'body > * > *', '[title]']) + pick(['::before', '::after']) + ' { content: ' + pick(['"x"', '"yy"', 'attr(title)']) + '; ' + declaration() + '; ' + declaration() + '; ' + transition() + ' }\n';
    \\      sheet += r(2) ? rule : '@container (min-width: ' + pick([200, 400]) + 'px) { ' + rule + '}\n';
    \\    }
    \\  }
    \\  document.head.innerHTML = '<style></style>';
    \\  document.querySelector('style').textContent = sheet;
    \\  const dress = (e) => { if (r(2)) e.className = pick(classes) + (r(3) ? '' : ' ' + pick(classes)); if (!r(6)) e.title = pick(['x', 'y']); if (!r(9)) e.dataset.k = r(3); if (!r(12)) e.style.cssText = declaration(); if (e.localName === 'a' && r(3)) e.href = '#' + r(3); if (!r(14)) e.lang = pick(['de', 'en']); if (!r(14)) e.dir = pick(['rtl', 'ltr']);
    \\    if (e.localName === 'x-box' && !e.shadowRoot) e.attachShadow({ mode: 'open' }).innerHTML = '<style>:host(.a) .in { color: rgb(3, 3, 3) } .b { padding-left: 2px } .in::before { content: "s" } ::slotted(.c) { margin-left: 4px }</style><div class="in b">y<slot></slot></div>'; return e; };
    \\  const row = () => { const e = dress(document.createElement(pick(tags))); for (let i = r(4); i > 0; i--) e.append(r(3) ? dress(document.createElement(pick(tags))) : 'text'); return e; };
    \\  const copy = (e) => { const c = e.cloneNode(true); if (c.localName === 'x-box') return row(); for (const x of c.querySelectorAll('x-box')) x.replaceWith(row()); return c; };
    \\  document.body.textContent = '';
    \\  const lists = [];
    \\  for (let i = 0; i < 4; i++) { const list = dress(document.createElement(pick(['div', 'ul', 'section']))); const one = row(); for (let k = 3 + r(9); k > 0; k--) list.append(r(5) ? copy(one) : row()); (r(3) || !lists.length ? document.body : pick(lists)).append(list); lists.push(list); }
    \\  const any = () => { const all = document.body.querySelectorAll('*'); return r(2) || !all.length ? pick([document.body, document.documentElement, ...lists]) : all[r(all.length)]; };
    \\  globalThis.change = () => {
    \\    for (let i = 1 + r(2); i > 0; i--) {
    \\      const e = any();
    \\      switch (r(21)) {
    \\        default: e.classList.toggle(pick(classes)); break;
    \\        case 6: (r(2) ? e : pick(lists)).style.width = pick([100, 300, 600]) + 'px'; break;
    \\        case 7: if (e.title) e.removeAttribute('title'); else e.title = pick(['x', 'y']); break;
    \\        case 8: if (e.parentNode && e.parentNode !== document && e !== document.body) e.after(row()); break;
    \\        case 9: if (e !== document.body && e !== document.documentElement && e.parentNode) e.remove(); break;
    \\        case 10: e.style.cssText = r(3) ? declaration() : ''; break;
    \\        case 12: if ('open' in e) e.open = !e.open; else e.lang = pick(['de', 'en', '']); break;
    \\        case 13: e.animate({ color: ['rgb(9, 9, 9)', 'rgb(9, 9, 9)'] }, 1e9); break;
    \\        // (Of what nothing inherits, of what everything below has, and of what else a child reads.)
    \\        case 18: e.animate(pick([{ opacity: [0.1, 0.9] }, { transform: ['none', 'translateX(9px)'] }, { visibility: ['hidden', 'visible'] }, { display: ['none', 'flex'] }, { '--v': ['1px', '3px'] }, { fontSize: ['10px', '20px'] }, { marginLeft: ['1px', '9px'], opacity: [0, 1] }]), { duration: 1e9, easing: 'steps(4)' }).currentTime = 1e8 * r(10); break;
    \\        case 19: case 20: for (const a of document.getAnimations()) if (!a.transitionProperty && r(2)) a.currentTime = 1e8 * r(10); break;
    \\        case 14: for (const a of document.getAnimations()) if (r(3)) a.cancel(); else a.finish(); break;
    \\        case 15: e.focus(); break;
    \\        case 16: if ('disabled' in e) e.disabled = !e.disabled; else e.dir = pick(['rtl', 'ltr', '']); break;
    \\        case 17: { const box = document.querySelector('x-box'); if (box) box.shadowRoot.querySelector('.in').classList.toggle(pick(classes)); break; }
    \\        case 11: document.head.firstChild.sheet.insertRule(selector() + ' { ' + declaration() + ' }', 0); break;
    \\      }
    \\    }
    \\  };
    \\  globalThis.read = (all) => {
    \\    if (!all) return document.body.clientHeight;
    \\    let out = '';
    \\    for (const e of document.querySelectorAll('html, body, body *')) {
    \\      const c = getComputedStyle(e), b = e.getBoundingClientRect();
    \\      out += e.localName + '.' + e.className + ' ' + [c.color, c.backgroundColor, c.marginLeft, c.fontSize, c.display, c.width, c.paddingLeft, c.borderTopColor, c.opacity, c.transform, c.getPropertyValue('--v'), c.lineHeight, c.visibility, b.x, b.y, b.width, b.height];
    \\      for (const p of ['::before', '::after', '::marker']) { const q = getComputedStyle(e, p); out += ' ' + [q.color, q.content, q.fontSize, q.display, q.opacity, q.marginLeft, q.backgroundColor]; }
    \\      out += '\n';
    \\    }
    \\    const elements = [...document.querySelectorAll('*')];
    \\    return out + document.getAnimations().map((a) => (a.transitionProperty ?? 'animation') + ' of ' + elements.indexOf(a.effect.target) + ' ' + a.effect.target.localName + '.' + a.effect.target.className + (a.effect.pseudoElement ?? '')).sort().join('\n');
    \\  };
    \\};
;
