const rows = (n) => {
  const box = el('div', 'rows');
  for (let i = 0; i < n; i++) {
    const r = el('div', 'order');
    for (let k = 0; k < 4; k++) r.append(el('span', 'cell', words[(i * k) % 90]));
    box.append(r);
  }
  return box;
};
step('read after write', () => {
  const box = root().appendChild(rows(300));
  let n = 0;
  for (let i = 0; i < 100; i++) {
    const r = box.children[i * 3 % 300];
    r.style.height = 20 + i % 7 + 'px';
    n += r.offsetHeight;
    const q = r.getBoundingClientRect();
    n += q.top + q.width + q.bottom;
    r.firstChild.textContent = sentence(i, 5);
    n += r.clientHeight + r.scrollHeight;
    if (i % 10 === 0) box.append(rows(1).firstChild);
  }
  box.remove();
  return n;
});
step('read all', () => {
  const box = root().appendChild(rows(400));
  let n = 0;
  for (let r = 0; r < 6; r++) {
    for (const c of box.children) {
      n += c.offsetTop + c.offsetLeft + c.offsetWidth;
      const q = c.getBoundingClientRect();
      n += q.left + q.height;
      if (c.offsetParent === document.body) n++;
    }
  }
  for (const c of box.children) n += c.getClientRects().length;
  box.remove();
  return n;
});
step('a window on a list', async () => {
  const box = root().appendChild(el('div', 'view'));
  box.style.cssText = 'height: 200px; overflow: auto; position: relative';
  const pad = box.appendChild(el('div'));
  pad.style.height = '20000px';
  let n = 0;
  for (let i = 0; i < 40; i++) {
    box.scrollTop = i * 150;
    n += box.scrollTop + box.clientHeight + box.scrollHeight;
    const from = Math.floor(box.scrollTop / 20);
    const part = document.createDocumentFragment();
    for (let k = from; k < from + 15; k++) {
      const r = el('div', 'line', 'Line ' + k);
      r.style.cssText = `position:absolute;top:${k * 20}px;height:20px`;
      part.append(r);
    }
    pad.replaceChildren(part);
    if (i % 10 === 0) await frame();
  }
  box.scrollTo({ top: 0 });
  scrollBy(0, 10);
  box.lastElementChild.scrollIntoView();
  n += scrollY + innerHeight + innerWidth + devicePixelRatio;
  box.remove();
  return n;
});
step('boxes to draw in', () => {
  let n = 0;
  const m = new DOMMatrix();
  for (let i = 0; i < 300; i++) {
    const r = new DOMRect(i, i, 10, 20);
    n += r.right + r.bottom;
    m.translateSelf(1, 2).rotateSelf(3);
    n += m.a;
    const p = new DOMPoint(1, 2).matrixTransform(m);
    n += p.x;
  }
  if (document.elementFromPoint(1, 1)) n++;
  return n;
});
