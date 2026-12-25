step('changes', async () => {
  const box = root().appendChild(el('div'));
  let n = 0;
  const mo = new MutationObserver((list) => {
    for (const m of list) {
      n += m.addedNodes.length + m.removedNodes.length;
      if (m.type === 'attributes') n += (m.oldValue || '').length + m.attributeName.length;
      if (m.type === 'characterData') n += m.target.data.length;
    }
  });
  mo.observe(box, {
    childList: true,
    subtree: true,
    attributes: true,
    attributeOldValue: true,
    characterData: true,
    characterDataOldValue: true,
  });
  for (let r = 0; r < 60; r++) {
    for (let i = 0; i < 12; i++) {
      const c = el('p', 'x', words[i]);
      box.append(c);
      c.className = 'y';
      c.dataset.r = r;
      c.firstChild.data = 'changed';
    }
    if (r % 2) box.firstChild.remove();
    await null;
  }
  n += mo.takeRecords().length;
  mo.disconnect();
  const only = new MutationObserver((l) => {
    n += l.length;
  });
  only.observe(box, { attributes: true, attributeFilter: ['class'] });
  for (const c of box.children) {
    c.className = 'z';
    c.title = 't';
  }
  await null;
  only.disconnect();
  box.remove();
  if (!n) throw new Error('nothing seen');
});
step('a lazy list', async () => {
  const box = root().appendChild(el('div'));
  let n = 0;
  const io = new IntersectionObserver((list) => {
    for (const e of list) {
      if (e.isIntersecting) {
        n++;
        e.target.dataset.seen = 1;
        io.unobserve(e.target);
      }
    }
  }, { rootMargin: '200px', threshold: [0, .5] });
  for (let i = 0; i < 80; i++) {
    const c = el('div', 'order', i);
    box.append(c);
    io.observe(c);
  }
  await frame();
  await frame();
  await wait(20);
  io.disconnect();
  box.remove();
  return n;
});
step('sizes', async () => {
  const box = root().appendChild(el('div'));
  let n = 0;
  const ro = new ResizeObserver((list) => {
    for (const e of list) n += e.contentRect.width + (e.borderBoxSize ? e.borderBoxSize[0].inlineSize : 0);
  });
  for (let i = 0; i < 40; i++) {
    const c = el('div', 'card', i);
    box.append(c);
    ro.observe(c);
  }
  await frame();
  for (const c of box.children) c.style.width = '120px';
  await frame();
  await frame();
  ro.disconnect();
  box.remove();
  return n;
});
step('what took long', async () => {
  if (!window.PerformanceObserver) return;
  let n = 0;
  const po = new PerformanceObserver((l) => {
    n += l.getEntries().length;
  });
  po.observe({ entryTypes: ['mark', 'measure'] });
  for (let i = 0; i < 40; i++) performance.mark('k' + i);
  await wait(5);
  po.disconnect();
  return n;
});
