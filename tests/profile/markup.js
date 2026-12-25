const esc = (s) => s.replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' })[c]);
const card = (i) =>
  `<article class="card${i % 4 ? '' : ' paid'}" id="a${i}" data-k="${i}"><h2><a href="/p/${i}?q=${
    encodeURIComponent(words[i % 90])
  }">${esc(sentence(i, 4))}</a></h2><p>${esc(sentence(i + 3, 18))} <em>${words[i % 50]}</em> &amp; <strong>${
    words[i % 40]
  }</strong><br>${esc(sentence(i + 9, 9))}</p><ul class=tags><li>${words[i % 30]}<li>${
    words[i % 20]
  }</ul><img src="data:," alt="${words[i % 60]}" width=32 height=32></article>`;
const grid = (rows, cols) =>
  `<table><thead><tr>${
    Array.from({ length: cols }, (_, c) => `<th scope=col>${words[c]}</th>`).join('')
  }</tr></thead><tbody>${
    Array.from({ length: rows }, (_, r) =>
      `<tr class="r${r % 3}">${
        Array.from({ length: cols }, (_, c) =>
          `<td title='${r}:${c}'>${(r * c) % 97}</td>`).join('')
      }</tr>`).join('')
  }</tbody></table>`;
step('cards', () => {
  const box = root().appendChild(el('div'));
  for (let r = 0; r < 14; r++) {
    box.innerHTML = Array.from({ length: 24 }, (_, i) => card(r * 24 + i)).join('\n');
    if (r % 3 === 0) box.insertAdjacentHTML('beforeend', card(r));
    box.firstElementChild.insertAdjacentHTML('afterend', '<hr>');
  }
  const text = box.innerHTML;
  box.innerHTML = '';
  box.innerHTML = text;
  box.remove();
});
step('small pieces', () => {
  const box = root().appendChild(el('div'));
  for (let i = 0; i < 700; i++) {
    const p = el('p');
    p.innerHTML = `Hello <b>${words[i % 90]}</b>, you have <span class="n">${i}</span> new messages`;
    box.append(p);
    if (i % 5 === 0) p.firstElementChild.outerHTML = '<i>nobody</i>';
  }
  box.remove();
});
step('tables', () => {
  const box = root().appendChild(el('div'));
  for (let r = 0; r < 5; r++) box.innerHTML = grid(40, 8);
  let s = 0;
  for (const row of box.querySelector('table').rows) for (const c of row.cells) s += c.textContent.length;
  box.remove();
  return s;
});
step('documents', () => {
  const p = new DOMParser();
  for (let r = 0; r < 8; r++) {
    const d = p.parseFromString(
      `<!DOCTYPE html><html lang=en><head><title>${words[r]}</title><meta name=description content="${
        sentence(r, 9)
      }"><style>p{color:red}</style></head><body>${
        Array.from({ length: 12 }, (_, i) => card(i)).join('')
      }<script>var x = "<\/b>";<\/script></body></html>`,
      'text/html',
    );
    if (d.title !== words[r]) throw new Error(d.title);
    const n = document.importNode(d.body.firstElementChild, true);
    root().append(n);
    n.remove();
  }
  const x = p.parseFromString(
    '<feed xmlns="http://www.w3.org/2005/Atom"><entry><title>One</title><id>1</id></entry><entry><title>Two</title><id>2</id></entry></feed>',
    'application/xml',
  );
  if (x.getElementsByTagName('entry').length !== 2) throw new Error('xml');
});
step('back to text', () => {
  const box = root().appendChild(el('div'));
  box.innerHTML = Array.from({ length: 40 }, (_, i) => card(i)).join('') + grid(20, 6);
  let n = 0;
  for (let r = 0; r < 12; r++) {
    n += box.innerHTML.length + box.outerHTML.length + box.textContent.length;
    box.firstElementChild.setAttribute('data-r', r + '"<&');
  }
  const s = new XMLSerializer();
  for (const c of box.children) n += s.serializeToString(c).length;
  box.remove();
  return n;
});
step('fragments of a template', () => {
  const t = document.createElement('template');
  for (let r = 0; r < 60; r++) {
    t.innerHTML = `<div class="row"><label for=f${r}>${words[r]}</label><input id=f${r} name=${
      words[r]
    } value="${r}" type=${
      r % 2 ? 'text' : 'number'
    } required><select><option value=1>One<option value=2 selected>Two</select><!-- a comment --></div>`;
    const f = t.content.cloneNode(true);
    root().appendChild(f);
  }
  root().textContent = '';
});
step('sanitize', () => {
  const box = document.implementation.createHTMLDocument('').body;
  for (let r = 0; r < 20; r++) {
    box.innerHTML = card(r) + '<script>1<\/script><a href="javascript:1" onclick="x()">x</a><iframe></iframe>';
    for (const e of [...box.querySelectorAll('*')]) {
      if (/^(script|iframe)$/i.test(e.tagName)) {
        e.remove();
        continue;
      }
      for (const a of [...e.attributes]) {
        if (a.name.startsWith('on') || (a.name === 'href' && a.value.startsWith('javascript:'))) {
          e.removeAttribute(a.name);
        }
      }
    }
    root().innerHTML = box.innerHTML;
  }
  root().textContent = '';
});
