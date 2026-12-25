const grow = (depth, wide, k = 0) => {
  const e = el(['div', 'section', 'ul', 'p', 'span'][depth % 5], 'd' + depth, undefined);
  e.id = 'n' + depth + '-' + k;
  if (depth === 0) {
    e.append(words[k % 90], document.createComment('c'), el('b', 'leaf', words[(k * 3) % 90]));
    return e;
  }
  for (let i = 0; i < wide; i++) {
    e.append(grow(depth - 1, wide, k * wide + i));
    if (i % 2) e.append('\n  ');
  }
  return e;
};
let tree;
step('grow', () => {
  tree = root().appendChild(grow(5, 4));
});
step('recursion', () => {
  const seen = { 1: 0, 3: 0, 8: 0 };
  let text = 0, attrs = 0;
  const visit = (n) => {
    seen[n.nodeType]++;
    if (n.nodeType === 3) text += n.data.length;
    else if (n.nodeType === 1) {
      for (const a of n.attributes) attrs += a.value.length;
      if (n.hasAttribute('id') && n.localName !== 'b') attrs++;
    }
    for (let c = n.firstChild; c; c = c.nextSibling) visit(c);
  };
  for (let i = 0; i < 4; i++) visit(tree);
  if (!seen[8]) throw new Error('no comment');
});
// The loops of older code read a list again in each of their turns, and a style or a class list for each thing they do with it.
step('by number', () => {
  const box = root().appendChild(el('div'));
  box.innerHTML = `<div class="item b" title="t" data-id="7" data-kind="old">a <b>b</b> c<i>d</i></div>`.repeat(60) +
    `<table>${'<tr><td>1<td>2<td>3'.repeat(20)}</table><form><select>${'<option>x'.repeat(30)}</select>${
      '<input name=q>'.repeat(10)
    }</form>`;
  let n = 0;
  for (let i = 0; i < box.children.length; i++) {
    const c = box.children[i];
    for (let k = 0; k < c.childNodes.length; k++) {
      if (c.childNodes[k].nodeType === 1) n += c.childNodes[k].childNodes.length;
    }
    for (let k = 0; k < c.attributes.length; k++) n += c.attributes[k].name.length;
    if (i >= 60) continue;
    c.style.position = 'absolute';
    c.style.left = i + 'px';
    c.style.top = c.style.left;
    if (c.classList.contains('b')) c.classList.remove('b');
    else c.classList.add('b');
    c.classList.add('seen');
    if (c.dataset.id) n += c.dataset.kind.length + +c.dataset.id;
  }
  const table = box.getElementsByTagName('table')[0],
    form = box.getElementsByTagName('form')[0],
    list = form.elements[0];
  for (let i = 0; i < table.rows.length; i++) {
    for (let k = 0; k < table.rows[i].cells.length; k++) n += +table.rows[i].cells[k].innerHTML;
  }
  for (let i = 0; i < list.options.length; i++) if (list.options[i].selected) n += list.options[i].text.length;
  for (let i = 0; i < form.elements.length; i++) if (form.elements[i].name) n += form.elements[i].name.length;
  if (n !== 2461) throw new Error('counted ' + n);
  box.remove();
  return n;
});
step('children', () => {
  let n = 0;
  const count = (e) => {
    n++;
    for (const c of e.children) count(c);
  };
  for (let i = 0; i < 3; i++) count(tree);
  const up = (e) => {
    let d = 0;
    while (e.parentElement) {
      e = e.parentElement;
      d++;
    }
    return d;
  };
  for (const b of tree.getElementsByTagName('b')) n += up(b);
  for (const s of tree.querySelectorAll('span')) {
    n += s.childNodes.length + s.childElementCount;
    if (s.previousElementSibling) n++;
    if (s.nextElementSibling) n++;
    if (s.lastElementChild === s.firstElementChild) n++;
  }
  return n;
});
step('walkers', () => {
  let n = 0;
  for (let i = 0; i < 6; i++) {
    const w = document.createTreeWalker(tree, NodeFilter.SHOW_TEXT);
    while (w.nextNode()) n += w.currentNode.data.length;
    const e = document.createTreeWalker(
      tree,
      NodeFilter.SHOW_ELEMENT,
      (x) => x.className === 'leaf' ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_SKIP,
    );
    while (e.nextNode()) n++;
    const it = document.createNodeIterator(tree, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_COMMENT);
    while (it.nextNode()) n++;
  }
  return n;
});
step('relations', () => {
  const all = [...tree.querySelectorAll('*')];
  let n = 0;
  for (let i = 0; i < 1500; i++) {
    const a = all[(i * 37) % all.length], b = all[(i * 101) % all.length];
    if (tree.contains(a)) n++;
    n += a.compareDocumentPosition(b) & 4 ? 1 : 0;
    if (a.closest('section')) n++;
    if (a.isSameNode(b)) n++;
    n += a.getRootNode() === document;
    n += a.isConnected;
    n += a.ownerDocument === document;
    if (i % 40 === 0) n += a.isEqualNode(b);
    if (a.parentNode && a.parentNode.nodeName === 'UL') n++;
  }
  return n;
});
step('attributes', () => {
  const all = [...tree.querySelectorAll('.d1')];
  let n = 0;
  for (const e of all) {
    e.setAttribute('data-long-name', 'v');
    e.setAttribute('aria-hidden', 'false');
    e.title = 't' + n;
    e.lang = 'en';
    e.dir = 'ltr';
    e.hidden = n % 2 === 0;
    e.tabIndex = n % 3;
    e.dataset.other = n;
    n += e.getAttributeNames().length + e.dataset.longName.length;
    delete e.dataset.other;
    e.removeAttribute('title');
    if (e.getAttribute('title') !== null) throw new Error('title');
    e.toggleAttribute('inert');
    const a = document.createAttribute('x');
    a.value = '1';
    e.setAttributeNode(a);
    n += e.attributes.length + e.getAttributeNode('x').value.length;
    e.classList.add('a', 'b');
    e.classList.replace('a', 'c');
    e.classList.remove('b');
    if (e.classList.contains('c')) n++;
    n += e.classList.length;
    e.id = e.id + 'x';
  }
  return n;
});
step('text nodes', () => {
  const p = root().appendChild(el('p'));
  for (let i = 0; i < 300; i++) p.append(words[i % 90] + ' ');
  p.normalize();
  const t = p.firstChild;
  for (let i = 0; i < 80; i++) {
    t.insertData(5, 'ab');
    t.deleteData(0, 1);
    t.replaceData(3, 2, 'xyz');
    t.appendData(' end');
  }
  const r = t.splitText(20);
  if (p.childNodes.length !== 2) throw new Error('split');
  r.textContent = r.wholeText.slice(0, 30);
  p.remove();
});
step('ranges', () => {
  const s = getSelection();
  for (let i = 0; i < 120; i++) {
    const b = tree.querySelectorAll('b')[i];
    const r = document.createRange();
    r.selectNodeContents(b);
    r.setStart(b.firstChild, 0);
    r.setEnd(b.firstChild, 1);
    s.removeAllRanges();
    s.addRange(r);
    if (r.toString().length !== 1 || s.rangeCount !== 1) throw new Error('selection');
    s.toString();
    r.setStartBefore(b);
    r.setEndAfter(b);
    if (i % 10 === 0) {
      const f = r.cloneContents();
      if (f.childNodes.length !== 1) throw new Error('clone');
    }
    r.collapse(true);
    if (i % 15 === 0) {
      const m = el('mark');
      r.insertNode(m);
      m.remove();
    }
  }
  s.removeAllRanges();
});
step('copies', () => {
  for (let i = 0; i < 5; i++) {
    const c = tree.cloneNode(true);
    if (!c.isEqualNode(tree)) throw new Error('equal');
    root().append(c);
    c.remove();
  }
  tree.remove();
});
