const shop = (n) =>
  `<div class="layout" data-page="shop"><aside id="filters"><form name="filters"><fieldset><legend>Size</legend>${
    ['S', 'M', 'L', 'XL'].map((s, i) =>
      `<label><input type="checkbox" name="size" value="${s}"${i % 2 ? ' checked' : ''}> <span>${s}</span></label>`
    ).join('')
  }</fieldset><select name="sort" aria-label="Sort"><option value="new" selected>New</option><option value="price">Price</option></select><input type="search" name="q" placeholder="Search products" aria-label="Search"></form></aside><section class="results" aria-live="polite"><h2 id="count">${n} results</h2><ul class="grid products">${
    Array.from({ length: n }, (_, i) =>
      `<li class="product${i % 5 ? '' : ' sale'}${i % 7 ? '' : ' sold-out'}" data-id="${i}" data-kind="${
        words[i % 12]
      }"><a class="link" href="/shop/${i}-${words[i % 90]}"><img alt="${
        words[i % 90]
      }" loading="lazy" src="data:,"><h3 class="title">${sentence(i, 3)}</h3></a><p class="price"><del>${
        i + 10
      }</del> <ins>${i + 5}</ins></p><button type="button" class="btn add" aria-label="Add ${
        words[i % 90]
      } to the cart"${i % 7 ? '' : ' disabled'} data-testid="add-${i}">Add</button></li>`).join('')
  }</ul><nav class="pages" aria-label="Pages">${
    Array.from({ length: 9 }, (_, i) => `<a href="?page=${i + 1}"${i === 2 ? ' aria-current="page"' : ''}>${i + 1}</a>`)
      .join('')
  }</nav></section></div>`;
const one = [
  '#count',
  '.product',
  'ul.products',
  '[data-id="17"]',
  '.product.sale',
  '.product .price ins',
  '.pages a[aria-current]',
  'form input[type=search]',
  '.product:not(.sale)',
  '.results > h2',
  'li:first-child',
  '.product:last-child .btn',
  'a[href^="/shop/"]',
  '#filters input:checked',
  'option[selected]',
  '.nothing',
  '#nothing',
  'section .grid > li + li',
  '.product:nth-child(3) .title',
  'button[data-testid="add-12"]',
];
const many = [
  '.product',
  'li',
  '.btn:not([disabled])',
  '.product.sale .title',
  'a[href]',
  '[data-kind="time"]',
  'input, select, button',
  '.product:nth-child(odd)',
  '.grid > .product > a',
  'h2, h3',
  '.price ins',
  '[aria-label]',
  '.product:is(.sale, .sold-out)',
  '.product:has(del)',
  'img[alt]',
  '.pages a:not([aria-current])',
  '*',
  'form *',
  '.product:nth-of-type(4n+1) .btn',
  'li[class*="sale"]',
  'a[href$="time"]',
  '.product:where(.sale) h3',
  'button:enabled',
  'li:not(:first-child):not(:last-child)',
  '.product ~ .sold-out',
  'ul li a h3',
];
for (const size of [12, 90, 260]) {
  step('selectors over ' + size, () => {
    const box = root().appendChild(el('div'));
    box.innerHTML = shop(size);
    let n = 0;
    const rounds = size > 200 ? 6 : 24;
    for (let r = 0; r < rounds; r++) {
      for (const s of one) if (document.querySelector(s)) n++;
      for (const s of many) n += document.querySelectorAll(s).length;
      for (const p of box.querySelectorAll('.product')) {
        if (p.querySelector('.price ins')) n++;
        n += p.querySelectorAll('a, button').length;
      }
      box.querySelector('.product').classList.toggle('sale');
      box.querySelector('.products').append(box.querySelector('.product'));
    }
    for (const e of box.querySelectorAll('ins, .title, .btn')) {
      if (e.matches('.btn')) n++;
      if (e.matches('.product .price > ins')) n++;
      if (e.closest('.product')) n++;
      if (e.closest('[data-page]')) n++;
      if (e.closest('.missing')) n--;
    }
    for (let i = 0; i < 400; i++) {
      if (document.getElementById('count')) n++;
      if (document.getElementById('no-' + i)) n--;
    }
    for (let i = 0; i < 40; i++) {
      n += document.getElementsByClassName('product').length + box.getElementsByTagName('li').length +
        document.getElementsByName('size').length + box.getElementsByClassName('product sale').length;
      const live = box.getElementsByTagName('a');
      for (let k = 0; k < live.length; k += 9) n += live[k].href.length;
      box.querySelector('nav').append(el('a'));
    }
    box.remove();
    return n;
  });
}
step('dynamic selectors', () => {
  const box = root().appendChild(el('div'));
  box.innerHTML = shop(60);
  let n = 0;
  for (let i = 0; i < 260; i++) {
    if (box.querySelector(`[data-id="${i % 60}"]`)) n++;
    if (box.querySelector(`.product[data-kind="${words[i % 12]}"] > .link[href*="${i % 9}"]`)) n++;
    n += box.querySelectorAll(`li:nth-child(${1 + i % 50}) .title`).length;
    if (box.querySelector(`#row-${i}, .row-${i}`)) n--;
  }
  box.remove();
  return n;
});
step('by path', () => {
  const box = root().appendChild(el('div'));
  box.innerHTML = shop(80);
  let n = 0;
  const all = [
    '//li[@data-id]',
    '//ul/li[3]/a',
    "//button[contains(@aria-label, 'Add')]",
    "//*[contains(concat(' ', normalize-space(@class), ' '), ' sale ')]",
    '//h3/text()',
    "//a[starts-with(@href, '/shop/1')]",
    '//li[last()]',
    "//*[@id='count']",
    "//label[span='M']/input",
    '//section//ins[. > 40]',
  ];
  for (let r = 0; r < 8; r++) {
    for (const x of all) {
      const q = document.evaluate(x, box, null, XPathResult.ORDERED_NODE_SNAPSHOT_TYPE, null);
      n += q.snapshotLength;
      for (let i = 0; i < q.snapshotLength; i++) if (q.snapshotItem(i)) n++;
      if (document.evaluate(x, document, null, XPathResult.FIRST_ORDERED_NODE_TYPE, null).singleNodeValue) n++;
    }
  }
  n += document.evaluate('count(//li)', document, null, XPathResult.NUMBER_TYPE, null).numberValue;
  box.remove();
  return n;
});
step('as an agent looks', () => {
  const box = root().appendChild(el('div'));
  box.innerHTML = shop(70);
  const name = (e) =>
    (e.getAttribute('aria-label') || (e.labels && e.labels[0] && e.labels[0].textContent) || e.getAttribute('alt') ||
      e.placeholder || e.innerText || e.textContent || '').trim();
  let n = 0;
  for (let r = 0; r < 4; r++) {
    const seen = [
      ...box.querySelectorAll(
        'a[href], button, input, select, textarea, [role], [tabindex], summary, [contenteditable]',
      ),
    ].filter((e) => {
      const s = getComputedStyle(e);
      return s.display !== 'none' && s.visibility !== 'hidden' && !e.disabled;
    });
    for (const e of seen) n += name(e).length + e.tagName.length + (e.getAttribute('role') || '').length;
    const at = [...box.querySelectorAll('button')].find((b) => name(b) === 'Add ' + words[r * 9 + 1] + ' to the cart');
    if (at) n++;
    if ([...box.querySelectorAll('*')].find((e) => !e.children.length && e.textContent === '5')) n++;
  }
  box.remove();
  return n;
});
