// A page as large as real ones are: about six thousand elements, with what a build tool, a component library and a tag
// manager leave on them.
rounds = 2;
const thread = (i) =>
  `<article class="thread css-${(i * 7919 % 46656).toString(36)}${
    i % 4 ? '' : ' is-pinned'
  }" id="t-${i}" data-testid="thread-${i}" data-author="${
    words[i % 40]
  }" itemscope><header class="thread__head"><img class="avatar avatar--small" src="data:," alt=""><h3 class="thread__title"><a href="/t/${i}/${
    words[i % 90]
  }" rel="ugc">${sentence(i, 5)}</a></h3><time datetime="2026-12-${10 + i % 20}">${
    1 + i % 23
  } hours ago</time></header><div class="thread__body"><p>${sentence(i + 5, 20)}</p>${
    i % 3 ? '' : `<p>${sentence(i + 8, 12)}</p>`
  }</div><footer class="thread__foot"><button type="button" class="btn btn--ghost icon-up" aria-label="Vote up" aria-pressed="false"><svg width="16" height="16"><path d="M8 2l6 8H2z"/></svg><span>${
    i * 13 % 400
  }</span></button><a class="btn btn--ghost icon-reply" href="#t-${i}" role="button">Reply</a><!--v-if--></footer></article>`;

const page = () => {
  const box = root().appendChild(el('div', 'page'));
  box.innerHTML = `<aside class="rail"><ul>${
    words.slice(0, 40).map((w, i) => `<li><a class="rail__link" href="/c/${w}" data-count="${i}">${w}</a></li>`).join(
      '',
    )
  }</ul></aside><section class="feed" role="feed">${
    Array.from({ length: 330 }, (_, i) => thread(i)).join('\n')
  }</section>`;
  return box;
};

// What a framework does with markup that a server made: each node is met for the first time, looked at, and taken over.
step('take over', () => {
  let n = 0;
  for (let round = 0; round < 3; round++) {
    const box = page();
    const walker = document.createTreeWalker(
      box,
      NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT | NodeFilter.SHOW_COMMENT,
    );
    for (let node = walker.nextNode(); node; node = walker.nextNode()) {
      if (node.nodeType === Node.COMMENT_NODE) {
        if (node.data === 'v-if') n++;
        continue;
      }
      if (node.nodeType === Node.TEXT_NODE) {
        if (node.nodeValue !== '\n') n += node.nodeValue.length;
        continue;
      }
      node.__key = n;
      const name = node.localName;
      if (name === 'article') {
        n += node.dataset.testid.length + node.classList.length + node.children.length;
        if (node.classList.contains('is-pinned')) node.classList.add('was-pinned');
      } else if (name === 'button') {
        node.onclick = (e) => {
          const button = e.currentTarget;
          button.setAttribute('aria-pressed', button.getAttribute('aria-pressed') === 'true' ? 'false' : 'true');
          button.lastElementChild.firstChild.data = +button.lastElementChild.textContent + 1;
        };
        node.addEventListener('pointerenter', () => n++, { passive: true });
      } else if (name === 'a') n += node.getAttribute('href').length + (node.rel === 'ugc' ? 1 : 0);
      else if (name === 'img') node.loading = 'lazy';
      else n += node.childNodes.length + node.attributes.length + node.style.length;
    }
    for (const b of box.querySelectorAll('button')) b.click();
    if (box.querySelector('[aria-pressed="false"]')) throw new Error('a button was not taken over');
    box.remove();
  }
  return n;
});

// What scripts, extensions and test tools look for in it, one thing at a time.
step('look for one thing', () => {
  const box = page();
  let n = 0;
  for (let i = 0; i < 330; i += 3) {
    const at = document.querySelector(`[data-testid="thread-${i}"]`);
    if (!at || at.id !== 't-' + i) throw new Error('thread ' + i);
    if (at === document.getElementById('t-' + i)) n++;
    n += at.querySelector('.thread__title a').textContent.length;
    n += at.querySelector('[aria-label="Vote up"]').closest('article').dataset.author.length;
    if (document.querySelector(`a[href="/c/${words[i % 40]}"]`)) n++;
    if (document.querySelector(`article[data-author="${words[i % 40]}"] time[datetime]`)) n++;
    if (at.matches('.thread:not(.is-pinned)')) n++;
    if (at.nextElementSibling) n += at.nextElementSibling.matches('.thread + .thread');
  }
  if (document.querySelector('#nobody, .nobody, [data-testid="nobody"]')) throw new Error('nobody is there');
  box.remove();
  return n;
});

// What a library asks of the whole page at once.
step('look for many', () => {
  const box = page();
  let n = 0;
  const all = [
    'article',
    '.thread',
    '.thread.is-pinned',
    '.thread__foot > .btn',
    'a[href^="/t/"]',
    'a[href*="time"]',
    '[class*="icon-"]',
    '[class^="btn"]',
    '[role="button"]',
    '[data-testid]',
    '[itemscope]',
    'h3 a',
    'p:first-child',
    'p:last-child',
    'p:only-child',
    'p:nth-of-type(2)',
    'article:nth-child(3n + 1)',
    'li:nth-child(even) a',
    'header ~ footer',
    'time + *',
    'img:not([alt])',
    '.feed article:not(.is-pinned) .btn',
    '.thread:has(p + p)',
    'button, [role="button"], a[href]',
    ':is(h1, h2, h3) > a',
    'svg path',
    'section [aria-pressed="false"]',
    '.rail__link[data-count="7"]',
    'article p, article time',
  ];
  for (let round = 0; round < 4; round++) {
    for (const selector of all) for (const e of box.querySelectorAll(selector)) n += e.tagName.length;
    n += box.getElementsByClassName('btn--ghost').length + box.getElementsByTagName('p').length;
    box.querySelector('.feed').append(box.querySelector('.thread'));
  }
  box.remove();
  return n;
});

// What a click changes in a page of that size, and what the page then reads of itself.
step('change a little and read', () => {
  const box = page();
  const feed = box.querySelector('.feed');
  let n = 0;
  for (let i = 0; i < 60; i++) {
    const at = feed.children[i * 5 % 330];
    at.classList.toggle('open');
    n += at.offsetHeight + getComputedStyle(at).display.length;
    document.body.classList.toggle('dark');
    n += getComputedStyle(at.querySelector('p')).color.length;
    const said = at.querySelector('p').cloneNode(true);
    said.className = 'said';
    said.textContent = sentence(i, 9);
    at.querySelector('.thread__body').append(said);
    n += at.getBoundingClientRect().height;
    if (i % 3 === 0) feed.prepend(at);
    if (i % 4 === 0) feed.insertAdjacentHTML('beforeend', thread(1000 + i));
    for (const a of ['data-seen', 'title', 'hidden']) at.toggleAttribute(a);
    at.style.setProperty('--at', i);
  }
  document.body.classList.remove('dark');
  box.remove();
  return n;
});
