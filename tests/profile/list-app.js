const orders = (n, from = 0) =>
  Array.from(
    { length: n },
    (_, i) => ({
      id: from + i,
      who: words[(from + i * 7) % words.length] + ' ' + words[(from + i * 3) % words.length],
      sum: ((from + i) * 37 % 5000) / 100,
      paid: (from + i) % 3 === 0,
    }),
  );
// Rows made of a template, as the libraries without a virtual tree do.
step('template rows', () => {
  const list = root().appendChild(el('ul', 'orders')),
    t = document.getElementById('row').content.firstElementChild,
    byId = new Map();
  const fill = (li, o) => {
    li.dataset.id = o.id;
    li.className = o.paid ? 'order paid' : 'order';
    const [box, no, who, sum] = li.children;
    box.checked = o.paid;
    no.textContent = '#' + o.id;
    who.textContent = o.who;
    who.href = '#order-' + o.id;
    sum.textContent = o.sum.toFixed(2);
  };
  const show = (data) => {
    let at = list.firstElementChild;
    const seen = new Set();
    for (const o of data) {
      seen.add(o.id);
      let li = byId.get(o.id);
      if (!li) {
        li = t.cloneNode(true);
        fill(li, o);
        byId.set(o.id, li);
      }
      if (li === at) at = at.nextElementSibling;
      else list.insertBefore(li, at);
    }
    for (const [id, li] of byId) {
      if (!seen.has(id)) {
        li.remove();
        byId.delete(id);
      }
    }
  };
  let data = orders(150);
  show(data);
  for (let round = 0; round < 12; round++) {
    data = data.filter((o, i) => i % 11 !== round % 11);
    show(data);
    data = data.concat(orders(14, 1000 + round * 20));
    show(data);
    for (let i = round; i < data.length; i += 5) {
      data[i].sum += 1;
      data[i].paid = !data[i].paid;
      fill(byId.get(data[i].id), data[i]);
    }
    data = data.slice().sort((a, b) => round % 2 ? a.sum - b.sum : a.who < b.who ? -1 : 1);
    show(data);
  }
  list.replaceChildren();
  list.remove();
});
// Rows made by hand, as a component's render does, and patched in place.
step('elements by hand', () => {
  const h = (tag, props, ...kids) => {
    const e = document.createElement(tag);
    for (const k in props) {
      const v = props[k];
      if (k === 'class') e.className = v;
      else if (k.startsWith('on')) e.addEventListener(k.slice(2), v);
      else if (k === 'style') Object.assign(e.style, v);
      else if (typeof v === 'boolean') e.toggleAttribute(k, v);
      else e.setAttribute(k, v);
    }
    for (const c of kids) e.append(c);
    return e;
  };
  const box = root().appendChild(el('section', 'cards'));
  let clicks = 0;
  for (let round = 0; round < 6; round++) {
    const part = document.createDocumentFragment();
    for (const o of orders(60, round * 60)) {
      part.appendChild(
        h(
          'article',
          { class: 'card' + (o.paid ? ' paid' : ''), id: 'c' + o.id, 'data-sum': o.sum, role: 'listitem', tabindex: 0 },
          h('h3', { class: 'name' }, o.who),
          h('p', { class: 'sum', title: 'Sum' }, o.sum.toFixed(2) + ' EUR'),
          h('button', {
            type: 'button',
            class: 'btn',
            disabled: o.paid,
            onclick: () => clicks++,
          }, 'Pay'),
          h(
            'ul',
            { class: 'tags' },
            h('li', { class: 'tag' }, words[o.id % 90]),
            h('li', { class: 'tag' }, words[o.id % 77]),
          ),
        ),
      );
    }
    box.appendChild(part);
    for (const c of box.children) {
      const b = c.querySelector('.btn');
      if (!b.disabled) b.click();
      c.classList.toggle('on', clicks % 2 === 0);
      c.firstElementChild.firstChild.data += '!';
    }
    if (box.children.length > 200) { for (let i = 0; i < 60; i++) box.removeChild(box.lastElementChild); }
  }
  box.innerHTML = '';
  box.remove();
});
step('move and swap', () => {
  const ul = root().appendChild(el('ul'));
  for (let i = 0; i < 80; i++) ul.append(el('li', 'i' + (i % 4), 'Item ' + i));
  for (let r = 0; r < 60; r++) {
    const k = ul.children, a = k[(r * 7) % 80], b = k[(r * 13 + 5) % 80];
    if (a !== b) {
      const mark = document.createComment('');
      b.replaceWith(mark);
      a.replaceWith(b);
      mark.replaceWith(a);
    }
    if (ul.children.length !== 80) ul.append(el('li', 'i0', 'again'));
    ul.prepend(ul.lastElementChild);
    ul.firstElementChild.after(ul.lastElementChild);
  }
  const copy = ul.cloneNode(true);
  ul.replaceWith(copy);
  copy.textContent = '';
  copy.remove();
});
