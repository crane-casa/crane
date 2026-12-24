step('workers', async () => {
  const src =
    `onmessage = async (e) => { if (e.data === 'end') return close(); const { id, list } = e.data; let s = 0; for (const x of list) s += x; const t = new TextDecoder().decode(new TextEncoder().encode('w' + id)); setTimeout(() => postMessage({ id, s, t }), 0); };`;
  const u = URL.createObjectURL(new Blob([src], { type: 'text/javascript' }));
  let n = 0;
  for (let k = 0; k < 5; k++) {
    const w = new Worker(u);
    for (let i = 0; i < 20; i++) {
      await new Promise((r) => {
        w.onmessage = (e) => {
          n += e.data.s + e.data.t.length;
          r();
        };
        w.postMessage({ id: i, list: [1, 2, i] });
      });
    }
    const b = new ArrayBuffer(4096);
    w.postMessage({ id: 1, list: [b.byteLength] }, [b]);
    w.postMessage('end');
    if (k % 2) w.terminate();
  }
  URL.revokeObjectURL(u);
  return n;
});
step('a channel for all', async () => {
  const a = new BroadcastChannel('c'), b = new BroadcastChannel('c');
  let n = 0;
  for (let i = 0; i < 30; i++) {
    await new Promise((r) => {
      b.onmessage = (e) => {
        n += e.data.i;
        r();
      };
      a.postMessage({ i });
    });
  }
  a.close();
  b.close();
  return n;
});
step('frames', async () => {
  let n = 0;
  const load = (set) =>
    new Promise((r) => {
      const f = el('iframe');
      f.onload = () => r(f);
      set(f);
      root().append(f);
    });
  for (let i = 0; i < 6; i++) {
    const f = await load((f) => {
      f.srcdoc = `<!doctype html><link rel=stylesheet href="_page.css"><h1>${words[i]}</h1><ul>${
        '<li>x</li>'.repeat(40)
      }</ul><script>onmessage = (e) => parent.postMessage({ back: e.data }, '*')<\/script>`;
    });
    n += f.contentDocument.querySelectorAll('li').length + getComputedStyle(f.contentDocument.body, null).margin.length;
    await new Promise((r) => {
      addEventListener('message', (e) => {
        n += e.data.back;
        r();
      }, { once: true });
      f.contentWindow.postMessage(i, '*');
    });
    const moved = document.adoptNode(f.contentDocument.querySelector('h1'));
    root().append(moved);
    moved.remove();
    f.remove();
  }
  const f = await load((f) => {
    f.src = 'about:blank';
  });
  f.contentDocument.body.innerHTML = '<p>x';
  f.remove();
  return n;
});
step('drawings', () => {
  const box = root().appendChild(el('div'));
  const NS = 'http://www.w3.org/2000/svg';
  for (let r = 0; r < 6; r++) {
    const s = document.createElementNS(NS, 'svg');
    s.setAttribute('viewBox', '0 0 100 100');
    const g = s.appendChild(document.createElementNS(NS, 'g'));
    for (let i = 0; i < 80; i++) {
      const e = document.createElementNS(NS, ['rect', 'circle', 'path', 'line', 'text'][i % 5]);
      e.setAttribute('x', i);
      e.setAttribute('y', i * 2);
      e.setAttribute('d', `M${i} ${i} L 10 10 Z`);
      e.setAttribute('class', 'bar b' + i % 3);
      e.setAttribute('fill', '#abc');
      e.setAttributeNS('http://www.w3.org/1999/xlink', 'xlink:href', '#a');
      if (i % 5 === 4) e.textContent = i;
      g.append(e);
    }
    box.append(s);
  }
  box.insertAdjacentHTML(
    'beforeend',
    '<svg width="24" height="24"><path d="M0 0h24v24H0z" fill="none"/><use href="#i"/></svg>'.repeat(60),
  );
  let n = box.querySelectorAll('svg path').length;
  // A set of icons, each used in many places, which changes with what is around it.
  const icons = box.appendChild(el('div'));
  icons.innerHTML = `<svg hidden><symbol id="i" viewBox="0 0 24 24"><path d="M4 4h16"/></symbol><symbol id="k"><circle r="4"/></symbol></svg>${
    '<button class="btn"><svg class="icon" width="24" height="24" aria-hidden="true"><use href="#i"/></svg><b>x</b></button>'.repeat(40)
  }`;
  for (let r = 0; r < 6; r++) {
    for (const b of icons.querySelectorAll('.btn')) {
      b.classList.toggle('on');
      b.setAttribute('aria-pressed', r % 2 === 0);
      b.lastChild.dataset.k = r;
      if (r === 3) b.querySelector('use').setAttribute('href', '#k');
      n += getComputedStyle(b).display.length;
    }
  }
  if (icons.querySelectorAll('.on').length || n < 200) throw new Error('icons ' + n);
  for (const e of box.querySelectorAll('rect')) n += e.getAttribute('class').length;
  box.remove();
  return n;
});
step('where the page has been', async (round) => {
  // A browser takes no more than 200 of these from a page in ten seconds.
  if (round > 3) return;
  let n = 0;
  for (let i = 0; i < 30; i++) {
    history.pushState({ i }, '', '?p=' + i);
    n += location.search.length + history.length + history.state.i;
    if (i % 3 === 0) history.replaceState({ i, r: 1 }, '', '?r=' + i);
  }
  await new Promise((r) => {
    addEventListener('popstate', (e) => {
      n += e.state ? e.state.i : 0;
      r();
    }, { once: true });
    history.back();
  });
  for (let i = 0; i < 40; i++) {
    n += location.href.length + location.pathname.length + document.URL.length + document.referrer.length +
      navigator.userAgent.length + navigator.language.length + screen.width + document.title.length +
      document.readyState.length + (document.visibilityState === 'visible');
  }
  document.title = 'x';
  return n;
});
step('modules', async () => {
  const u = URL.createObjectURL(
    new Blob(['export const a = 1; export default (x) => x + a;'], { type: 'text/javascript' }),
  );
  const m = await import(u);
  if (m.default(1) !== 2) throw new Error('module');
  for (let i = 0; i < 12; i++) {
    const s = el('script');
    s.textContent = `window.v${i} = ${i} * 2;`;
    document.head.append(s);
    if (window['v' + i] !== i * 2) throw new Error('script');
    s.remove();
  }
  await new Promise((r, no) => {
    const s = el('script');
    s.type = 'module';
    s.textContent = `import x from "${u}"; window.fromModule = x(4);`;
    s.onerror = no;
    document.head.append(s);
    setTimeout(r, 30);
  });
  if (window.fromModule !== 5) throw new Error('import ' + window.fromModule);
});
step('console', () => {
  for (let i = 0; i < 40; i++) {
    console.log('line', i, { a: 1, b: [1, 2] }, [1, 'x'], null);
    if (i % 10 === 0) console.warn('careful %d of %s', i, 'many');
  }
  console.table([{ a: 1 }, { a: 2 }]);
});
