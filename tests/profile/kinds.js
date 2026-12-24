// A forum's thread, and every kind of selector asked of it in every way that a script has: from the document, from an element, from a fragment and from a
// shadow tree, for one, for all, of the element itself and of what is around it.
rounds = 40;
let replies = 0;
const reply = (depth, k) =>
  `<li class="reply depth-${depth}${k % 4 ? '' : ' new'}${k % 9 ? '' : ' pinned'}" id="r${++replies}" data-score="${
    k * 3
  }" lang="${k % 5 ? 'en' : 'en-GB'}"><header class="head"><a class="author" rel="author" href="/u/${
    words[(k * 7) % 90]
  }">${words[(k * 7) % 90]}</a> <time datetime="2026-12-0${1 + k % 9}">Dec ${1 + k % 9}</time></header><div class="body"><p>${
    sentence(k, 9)
  } <a href="https://forum.test/t/${k}" title="Topic ${k}">${words[k % 90]}</a></p>${
    k % 3 ? '' : `<blockquote><p>${sentence(k + 1, 6)}</p></blockquote>`
  }</div><menu class="actions"><li><button type="button" class="vote up" aria-pressed="${
    k % 2 === 0
  }" title="Vote up">+</button></li><li><button type="button" class="vote down"${
    k % 6 ? '' : ' disabled'
  } title="Vote down">-</button></li><li><a class="btn more" href="#r${replies}">Reply</a></li></menu>${
    depth < 3 && k % 2 === 0
      ? `<ol class="replies">${Array.from({ length: 3 }, (_, i) => reply(depth + 1, k + i + 1)).join('')}</ol>`
      : ''
  }</li>`;
const thread = (n, k) =>
  `<section class="thread${k ? '' : ' open'}" data-topic="${words[k]}" aria-label="${sentence(k, 3)}"><header><h2 class="title">${
    sentence(k + 5, 4)
  }</h2><span class="count">${n}</span></header><ol class="replies">${
    Array.from({ length: n }, (_, i) => reply(1, i + k)).join('')
  }</ol><form class="answer" name="answer${k}"><textarea name="text" placeholder="Your answer" required></textarea><label><input type="checkbox" name="mail" checked> Mail me</label><label><input type="radio" name="how" value="a"> a</label><input type="text" name="tag" value="x" readonly><button class="btn send" type="submit">Send</button></form><p class="end"></p></section>`;
// What scripts ask most of the time.
const usual = [
  'li',
  'button',
  'a',
  '.reply',
  '.vote',
  '.body',
  'li.reply',
  'button.vote',
  'a.author',
  'a.btn',
  'section.thread',
  '.vote.up',
  '.reply.new',
  'button.vote.down',
  'li.reply.new',
  '#r3',
  'li#r12',
  '[data-score]',
  '[data-score="6"]',
  'section[data-topic="time"]',
  'button[title="Vote up"]',
  '.reply[data-score="9"]',
  'a[href]',
  '[aria-pressed="true"]',
  '.thread .vote',
  '.thread .reply .author',
  '.replies > .reply',
  'li.reply > .body p',
  'ol.replies li a',
  '.head a.author',
  '.thread > header .title',
  '#r3 .vote.up',
  '#r3 > .body > p',
  'section.thread button.vote',
  'h2, h3, h4',
  '.up, .down',
  'button, a[href], input, textarea',
  '.none-such',
  'li.none-such',
  '.thread .none-such',
];
// What some do.
const others = [
  '*',
  'a[href^="/u/"]',
  'a[href^="https:"]',
  '[href$="7"]',
  '[title*="up"]',
  '[class~="new"]',
  '[lang|="en"]',
  '[rel=author]',
  '[type="submit" i]',
  '[class*="depth-2"]',
  ':first-child',
  ':last-child',
  'li:first-child',
  'li:last-child',
  'li:only-child',
  'li:nth-child(2)',
  'li:nth-child(2n+1)',
  'li:nth-child(even) .author',
  'li:nth-last-child(2)',
  'li:nth-child(-n+3)',
  'p:nth-of-type(2)',
  'p:first-of-type',
  'button:last-of-type',
  'p:empty',
  'p.end:empty',
  '.body > :first-child',
  '.actions :last-child',
  '.depth-1 > .replies > :nth-child(2)',
  '.head > :not(time)',
  '.thread :disabled',
  ':root',
  'input:checked',
  'button:disabled',
  'button:enabled',
  'textarea:required',
  'input:read-only',
  'a:link',
  'textarea:placeholder-shown',
  '.reply:not(.new)',
  '.reply:not(.new, .pinned)',
  'li:not([data-score])',
  ':is(h2, h3).title',
  '.vote:is(.up, .down)',
  ':where(.thread, .page) .title',
  '.reply:has(> .replies)',
  '.reply:has(blockquote) .author',
  'section:has(.pinned)',
  'header + ol',
  'header ~ form',
  '.reply + .reply',
  '.reply.pinned ~ .reply',
  '.head > a + time',
  '.reply .reply .reply .body',
  '.reply .reply > .actions .vote.up',
  'section.thread ol li ol li p a',
  '.thread[data-topic] .reply.new .up',
  'form.answer input[name="mail"]',
  '.answer label > input',
  '#r1, #r2, #r3, #r4',
  'li.new, li.pinned > .body',
  '.depth-1 > .replies > .depth-2:nth-child(2) .author',
];
let box;
const ask = (at, list, times) => {
  let n = 0;
  for (let r = 0; r < times; r++) {
    for (const s of list) {
      if (at.querySelector(s)) n++;
      n += at.querySelectorAll(s).length;
    }
  }
  return n;
};
step('a page of threads', (round) => {
  if (box) box.remove();
  replies = 0;
  box = root().appendChild(el('div', 'page'));
  box.innerHTML = [12, 5, 5, 3].map((n, k) => thread(n + round % 2, k)).join('');
});
step('all of the document', () => ask(document, usual, 6) + ask(document, others, 2));
step('below an element', () => {
  let n = 0;
  for (const s of box.children) n += ask(s, usual, 3) + ask(s, others, 1);
  for (const r of box.querySelectorAll('.depth-1.new')) n += ask(r, usual, 2) + ask(r, others, 1);
  n += box.querySelectorAll(':scope > .thread > header').length;
  if (box.firstChild.querySelector(':scope > ol > li').className.indexOf('reply')) throw new Error('scope');
  return n;
});
// Delegation asks an element what it is, and what it is in.
step('what it is, what it is in', () => {
  const inside = box.querySelectorAll('button, .author, blockquote p, input'), all = box.getElementsByTagName('*');
  let n = 0, is = 0;
  for (let r = 0; r < 3; r++) {
    for (const s of usual) {
      for (let i = r; i < inside.length; i += 4) {
        if (inside[i].closest(s)) n++;
        if (inside[i].matches(s)) is++;
      }
      for (let i = r; i < all.length; i += 9) if (all[i].matches(s)) is++;
    }
  }
  for (const s of others) {
    for (let i = 0; i < inside.length; i += 5) {
      if (inside[i].closest(s)) n++;
      if (inside[i].matches(s)) is++;
    }
  }
  if (!n || !is) throw new Error('nothing');
  return n + is;
});
step('apart from the document', () => {
  const f = document.createDocumentFragment();
  f.append(box.firstChild.cloneNode(true));
  const host = el('div'), shadow = host.attachShadow({ mode: 'open' });
  shadow.innerHTML = thread(4, 2);
  root().append(host);
  const n = ask(f, usual, 2) + ask(shadow, usual, 3) + ask(shadow, others, 1);
  host.remove();
  if (f.querySelector('#r1 .vote.up').closest('section') !== f.firstChild) throw new Error('fragment');
  return n;
});
// Lists read again in each turn of a loop, and by what they are made of.
step('lists', () => {
  let n = 0;
  for (let r = 0; r < 8; r++) {
    const list = box.querySelectorAll('.reply'), names = box.getElementsByClassName('author'), at = list[0].parentNode;
    for (let i = 0; i < list.length; i++) n += list[i].id.length;
    for (let i = 0; i < names.length; i++) n += names[i].text.length;
    for (let i = 0; i < at.childNodes.length; i++) n += at.childNodes[i].childNodes.length;
    for (let i = 0; i < list.length; i++) {
      for (let k = 0; k < list[i].children.length; k++) if (list[i].children[k].className === 'body') n++;
    }
    list.forEach((e) => (n += e.childElementCount));
    n += [...list].filter((e) => e.classList.contains('new')).length + Array.from(names, (e) => e.rel).length;
  }
  return n;
});
// Ids, classes and attributes that a page changes between two questions.
step('ask, change, ask again', () => {
  let n = 0;
  const list = [...box.querySelectorAll('.reply')];
  for (let i = 0; i < 300; i++) {
    const e = list[i % list.length];
    e.classList.toggle('new');
    if (box.querySelector('.reply.new')) n++;
    const id = e.id;
    e.id = 'moved';
    if (document.getElementById('moved') === e && document.querySelector('#moved .up')) n++;
    e.id = id;
    e.dataset.score = i;
    if (document.querySelector(`[data-score="${i}"]`)) n++;
    if (i % 10 === 0) e.parentNode.append(e);
    if (box.querySelector('.replies > .reply:last-child')) n++;
  }
  if (n !== 1200) throw new Error('found ' + n);
  return n;
});
