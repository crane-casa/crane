const cards = (n) => {
  const box = el('div', 'cards');
  for (let i = 0; i < n; i++) {
    const c = el('article', 'card' + (i % 3 ? '' : ' paid'));
    c.append(el('h2', 'name', sentence(i, 3)), el('p', '', sentence(i, 14)));
    const t = el('ul', 'tags');
    t.append(el('li', 'tag', words[i % 90]), el('li', 'tag', words[i % 80]));
    c.append(t);
    box.append(c);
  }
  return box;
};
step('toggle and read', () => {
  const box = root().appendChild(cards(120));
  let n = 0;
  for (let r = 0; r < 20; r++) {
    const c = box.children[(r * 7) % 120];
    c.classList.toggle('on');
    n += getComputedStyle(c.firstChild).fontWeight.length;
    c.classList.toggle('hidden');
    if (getComputedStyle(c).display === 'none') n++;
    document.documentElement.classList.toggle('dark');
    n += getComputedStyle(document.body).color.length + getComputedStyle(c).getPropertyValue('--accent').length;
    box.append(c);
    n += c.offsetHeight;
  }
  document.documentElement.classList.remove('dark');
  box.remove();
  return n;
});
step('read many', () => {
  const box = root().appendChild(cards(60));
  let n = 0;
  for (const e of box.querySelectorAll('*')) {
    const s = getComputedStyle(e);
    n += s.display.length + s.color.length + s.fontSize.length + s.marginTop.length + s.position.length +
      s.opacity.length + s.getPropertyValue('padding-left').length + s.visibility.length;
    if (s.backgroundColor !== 'rgba(0, 0, 0, 0)') n++;
  }
  const s = getComputedStyle(box.firstChild);
  for (let i = 0; i < s.length; i++) n += s.getPropertyValue(s[i]).length;
  box.remove();
  return n;
});
step('write inline', () => {
  const box = root().appendChild(cards(40));
  let n = 0;
  for (let r = 0; r < 14; r++) {
    for (const c of box.children) {
      const s = c.style;
      s.transform = `translate(${r}px, ${r * 2}px) scale(${1 + r / 10})`;
      s.opacity = r / 14;
      s.left = r + 'px';
      s.width = (r * 5 % 100) + '%';
      s.color = r % 2 ? 'red' : '#0a0b0c';
      s.setProperty('--x', r);
      s.setProperty('margin', '1px 2px 3px', r % 5 ? '' : 'important');
      s.display = r % 4 ? '' : 'flex';
      s.removeProperty('left');
      n += s.cssText.length + s.length;
      if (s.getPropertyPriority('margin')) n++;
      if (r % 6 === 0) c.setAttribute('style', 'color: blue; border: 1px solid; padding: 2px 4px');
      s.backgroundColor = 'rgb(1, 2, 3)';
    }
  }
  box.remove();
  return n;
});
step('sheets', () => {
  const st = el('style');
  document.head.append(st);
  const sh = st.sheet;
  for (let i = 0; i < 120; i++) {
    sh.insertRule(
      `.g${i} > .h:not(.k):hover, .g${i}.on::before { color: hsl(${i} 50% 40%); margin: ${i}px auto; transition: opacity .2s ease-in; }`,
      sh.cssRules.length,
    );
  }
  sh.insertRule('@media (min-width: 100px) { .m { display: grid; grid-template: auto / 1fr 2fr; } }', 0);
  sh.insertRule('@supports (display: grid) { .s { gap: 1em; } }', 0);
  let n = 0;
  for (const r of sh.cssRules) n += r.cssText.length + (r.selectorText || '').length;
  for (let i = 3; i < 60; i++) {
    const r = sh.cssRules[i];
    r.style.color = 'green';
    r.selectorText = '.z' + i;
    n += r.style.getPropertyValue('color').length;
  }
  while (sh.cssRules.length > 20) sh.deleteRule(sh.cssRules.length - 1);
  st.textContent =
    '.a { b: c } .d, .e > .f { width: calc(100% - 2 * var(--gap)); } @font-face { font-family: X; src: url(x.woff2); }';
  n += st.sheet.cssRules.length;
  const own = new CSSStyleSheet();
  own.replaceSync('.card { outline: 0 } .own { color: red }');
  document.adoptedStyleSheets = [own];
  const box = root().appendChild(cards(8));
  n += getComputedStyle(box.firstChild).outlineWidth.length;
  document.adoptedStyleSheets = [];
  box.remove();
  st.remove();
  return n;
});
step('ask', () => {
  let n = 0;
  for (let i = 0; i < 300; i++) {
    if (CSS.supports('display', i % 2 ? 'grid' : 'gridd')) n++;
    if (CSS.supports('(color: red) and (width: 1px)')) n++;
    n += CSS.escape('a:b' + i + ' #').length;
    if (matchMedia(`(min-width: ${i * 5}px)`).matches) n++;
  }
  const m = matchMedia('(prefers-color-scheme: dark)');
  m.addEventListener('change', () => n++);
  return n;
});
step('text as shown', () => {
  const box = root().appendChild(cards(70));
  let n = 0;
  for (let r = 0; r < 5; r++) {
    box.children[r].classList.toggle('hidden');
    n += box.innerText.length;
    for (const c of box.children) n += c.innerText.length;
    // Who looks for a text looks at each part again and again, and nothing has changed since.
    for (let i = 0; i < 4; i++) {
      n += box.innerText.length;
      for (const c of box.children) if (c.innerText.includes('nowhere')) n = NaN;
    }
  }
  if (isNaN(n)) throw new Error('found what is nowhere');
  box.firstChild.innerText = 'one\ntwo';
  if (!box.firstChild.querySelector('br')) throw new Error('br');
  box.remove();
  return n;
});
step('animate', async () => {
  const box = root().appendChild(cards(30));
  for (const c of box.children) c.classList.add('in', 'fade');
  await frame();
  for (const c of box.children) {
    c.classList.add('off');
    c.animate([{ opacity: 0 }, { opacity: 1, transform: 'rotate(10deg)' }], {
      duration: 30,
      easing: 'ease-in',
      fill: 'both',
    });
  }
  let n = 0;
  for (let i = 0; i < 5; i++) {
    await frame();
    for (const c of box.children) n += getComputedStyle(c).opacity.length;
  }
  await Promise.all(box.getAnimations({ subtree: true }).map((a) => a.finished.catch(() => 0)));
  box.remove();
  return n;
});
step('theme', () => {
  const box = root().appendChild(cards(200));
  let n = 0;
  for (let r = 0; r < 10; r++) {
    document.documentElement.style.setProperty('--gap', r + 'px');
    document.documentElement.classList.toggle('dark', r % 2 === 0);
    for (let i = 0; i < 200; i += 20) n += getComputedStyle(box.children[i]).borderTopColor.length;
    const c = cards(1).firstChild;
    box.prepend(c);
    n += c.getBoundingClientRect().height;
  }
  box.remove();
  return n;
});
