const nest = (d) => {
  const top = el('div', 'outer');
  let e = top;
  for (let i = 0; i < d; i++) {
    const k = el(i % 2 ? 'div' : 'section', 'lvl' + i);
    e.append(k);
    e = k;
  }
  const b = el('button', 'btn', 'Go');
  b.type = 'button';
  e.append(b);
  return [top, b];
};
step('delegation', () => {
  const box = root().appendChild(el('ul'));
  for (let i = 0; i < 120; i++) {
    const li = el('li', 'row');
    li.dataset.id = i;
    li.append(el('span', 'name', words[i % 90]), el('button', 'btn', 'x'));
    box.append(li);
  }
  let n = 0;
  const on = (e) => {
    const b = e.target.closest('.btn');
    if (!b) return;
    n += +b.parentNode.dataset.id;
    if (e.shiftKey) n++;
    e.stopPropagation();
  };
  box.addEventListener('click', on);
  document.addEventListener('click', () => n--);
  for (let r = 0; r < 4; r++) {
    for (const li of box.children) {
      li.lastChild.click();
      li.firstChild.dispatchEvent(
        new MouseEvent('click', { bubbles: true, cancelable: true, clientX: 5, clientY: 9, shiftKey: r === 1 }),
      );
    }
  }
  box.removeEventListener('click', on);
  box.remove();
  return n;
});
step('paths', () => {
  const [top, b] = nest(9);
  root().append(top);
  let n = 0;
  const seen = [];
  for (let e = b; e !== document.body; e = e.parentNode) {
    e.addEventListener('ping', (x) => {
      n += x.eventPhase;
      if (x.currentTarget === top) seen.push(x.type);
    });
    if (n % 2) e.addEventListener('ping', () => n++, true);
  }
  for (let i = 0; i < 700; i++) b.dispatchEvent(new Event('ping', { bubbles: i % 3 !== 0, cancelable: true }));
  for (let i = 0; i < 200; i++) {
    const c = new CustomEvent('ping', { bubbles: true, composed: true, detail: { i } });
    b.dispatchEvent(c);
    n += c.detail.i;
    if (c.defaultPrevented) n--;
  }
  top.remove();
  return n + seen.length;
});
step('comes and goes', () => {
  const b = root().appendChild(el('button'));
  let n = 0;
  for (let i = 0; i < 500; i++) {
    const f = () => {
      n++;
    };
    b.addEventListener('tick', f);
    b.addEventListener('tick', f, { capture: true, passive: true });
    b.dispatchEvent(new Event('tick'));
    b.removeEventListener('tick', f);
    b.removeEventListener('tick', f, true);
    b.addEventListener('one', f, { once: true });
    b.dispatchEvent(new Event('one'));
    b.dispatchEvent(new Event('one'));
  }
  b.remove();
  if (n !== 1500) throw new Error('ran ' + n);
});
// A library listens on one element for everything that a page can send, on the way in and on the way out.
step('one element hears all', () => {
  const box = root().appendChild(el('div'));
  box.innerHTML = '<div class="row"><p>a <b>b</b></p><button class="btn" type="button"><span>c</span></button><input value="v"></div>'.repeat(12);
  const types =
    'abort auxclick beforeinput cancel canplay change click close compositionend compositionstart contextmenu copy cut dblclick drag dragend dragenter dragleave dragover dragstart drop durationchange emptied ended error focusin focusout gotpointercapture input invalid keydown keypress keyup lostpointercapture mousedown mousemove mouseout mouseover mouseup paste pause play pointercancel pointerdown pointermove pointerout pointerover pointerup reset resize scroll select submit toggle touchend touchmove touchstart volumechange waiting wheel'
      .split(' ');
  let n = 0;
  const hear = (e) => {
    if (e.target !== box) n += e.eventPhase;
  };
  for (const t of types) {
    box.addEventListener(t, hear, true);
    box.addEventListener(t, hear);
  }
  const spans = box.querySelectorAll('span'), fields = box.querySelectorAll('input');
  for (let i = 0; i < 260; i++) {
    const s = spans[i % 12];
    s.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, composed: true, button: 0 }));
    s.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, composed: true }));
    s.click();
    fields[i % 12].dispatchEvent(new InputEvent('input', { bubbles: true, data: 'v' }));
    s.dispatchEvent(new CustomEvent('of-the-page', { bubbles: true }));
  }
  for (const t of types) {
    box.removeEventListener(t, hear, true);
    box.removeEventListener(t, hear);
  }
  spans[0].click();
  box.remove();
  if (n !== 260 * 4 * (1 + 3)) throw new Error('heard ' + n);
});
step('handlers', (round) => {
  const b = root().appendChild(el('div'));
  b.innerHTML =
    '<a href="#x" onclick="window.hits = (window.hits || 0) + 1; return false">a</a><input value=1><button>b</button>';
  const [a, i, k] = b.children;
  let n = 0;
  i.oninput = (e) => {
    n += e.target.value.length;
  };
  k.onclick = function (e) {
    n++;
    e.preventDefault();
    this.blur();
  };
  for (let r = 0; r < 220; r++) {
    a.click();
    i.value = 'v' + r;
    i.dispatchEvent(new InputEvent('input', { bubbles: true, data: 'v', inputType: 'insertText' }));
    i.dispatchEvent(new Event('change', { bubbles: true }));
    i.focus();
    i.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', code: 'Enter', bubbles: true, cancelable: true }));
    i.dispatchEvent(new KeyboardEvent('keyup', { key: 'a', bubbles: true }));
    k.focus();
    k.click();
  }
  if (window.hits !== 220 * (round + 1)) throw new Error('hits ' + window.hits);
  b.remove();
  return n;
});
step('a pointer', () => {
  const box = root().appendChild(el('div'));
  for (let i = 0; i < 30; i++) box.append(el('div', 'cell', i));
  let n = 0;
  for (
    const t of ['pointerdown', 'pointerup', 'mousedown', 'mouseup', 'mouseover', 'mouseout', 'pointermove', 'wheel']
  ) {
    box.addEventListener(t, (e) => {
      n += e.target.textContent.length + (e.button || 0);
      if (e.type === 'wheel') n += e.deltaY;
    });
  }
  for (let r = 0; r < 12; r++) {
    for (const c of box.children) {
      const at = {
        bubbles: true,
        cancelable: true,
        composed: true,
        clientX: 3,
        clientY: 4,
        button: 0,
        buttons: 1,
        view: window,
      };
      c.dispatchEvent(new PointerEvent('pointerdown', { ...at, pointerId: 1, isPrimary: true }));
      c.dispatchEvent(new MouseEvent('mousedown', at));
      c.dispatchEvent(new PointerEvent('pointerup', { ...at, pointerId: 1 }));
      c.dispatchEvent(new MouseEvent('mouseup', at));
      c.dispatchEvent(new MouseEvent('mouseover', { ...at, relatedTarget: box }));
      if (r === 0) c.dispatchEvent(new WheelEvent('wheel', { ...at, deltaY: 3 }));
    }
  }
  box.remove();
  return n;
});
step('targets of their own', () => {
  class Store extends EventTarget {
    set(k, v) {
      this[k] = v;
      this.dispatchEvent(new CustomEvent('change', { detail: k }));
    }
  }
  const s = new Store();
  let n = 0;
  const off = new AbortController();
  for (let i = 0; i < 6; i++) {
    s.addEventListener('change', (e) => {
      n += e.detail.length;
    }, { signal: off.signal });
  }
  s.addEventListener('change', {
    handleEvent(e) {
      n += e.type.length;
    },
  });
  for (let i = 0; i < 900; i++) s.set('key' + (i % 9), i);
  off.abort();
  s.set('last', 1);
  for (let i = 0; i < 250; i++) {
    const c = new AbortController();
    c.signal.addEventListener('abort', () => n++);
    if (i % 2) c.abort(new Error('stop'));
    else c.abort();
    if (!c.signal.aborted) throw new Error('abort');
  }
  AbortSignal.any([AbortSignal.abort(), new AbortController().signal]);
  return n;
});
step('errors', () => {
  let n = 0;
  for (let i = 0; i < 400; i++) {
    try {
      if (i % 4 === 0) document.querySelector('[');
      else if (i % 4 === 1) document.body.insertBefore(document.body, document.head);
      else if (i % 4 === 2) document.createElement('<');
      else throw new DOMException('no', 'AbortError');
    } catch (e) {
      n += e.name.length + e.message.length + (e instanceof DOMException) + (e.code || 0);
    }
  }
  return n;
});
step('windows', async () => {
  let n = 0;
  const f = (e) => {
    if (e.data && e.data.k !== undefined) n += e.data.k;
  };
  addEventListener('message', f);
  for (let i = 0; i < 150; i++) postMessage({ k: i, list: [1, 2, i], text: words[i % 90] }, '*');
  await wait(5);
  await wait(20);
  removeEventListener('message', f);
  addEventListener('hashchange', () => n++);
  for (let i = 0; i < 6; i++) {
    location.hash = 'h' + i;
    await wait(1);
  }
  for (let i = 0; i < 40; i++) {
    dispatchEvent(new Event('resize'));
    dispatchEvent(new Event('scroll'));
    document.dispatchEvent(new Event('visibilitychange'));
  }
  return n;
});
