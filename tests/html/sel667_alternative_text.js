// Where the text stands that takes the place of a picture that did not load, or that has no source (HTML 15.4.2; GitHub #1505): x, y, width and height of the picture's box in
// a block of 300 px with 16 px Arial, then of the word behind it, and how high the block is. These are Chrome 160's answers. Firefox 162 has the text at the same places, in another
// font, without the sign of 16 by 16 px that Chrome puts before it; on a line it has it as part of the line, not as a box in it, and it shows nothing for an empty `src`.
// Safari 27.3 has a box of its own for a text on a line, another size, and `width` and `height` count there. The word behind it is as high as its font says, 17.9 px, as in Safari; Chrome has 17 px
// and Firefox 19 (GitHub #1664). (tests/html/sel667_alternative_text_test.zig; a browser runs it as it stands.)
globalThis.alternativeRows = () => {
  const P = (attributes, style = '') => `<img src="data:image/png,x" ${attributes} style="${style}"><span>after</span>`;
  return {
    'on a line': [P('alt="Two words"'), '0 0 92.5 18 | 92.5 0.1 32 17.9 | 18'],
    'its size counts for nothing there': [P('alt="Two words" width=100 height=50'), '0 0 92.5 18 | 92.5 0.1 32 17.9 | 18'],
    'nor by its style': [P('alt="Two words"', 'width: 100px; height: 50px'), '0 0 92.5 18 | 92.5 0.1 32 17.9 | 18'],
    'without a text its size counts': [P('width=100 height=50'), '0 0 100 50 | 100 35.5 32 17.9 | 53.5'],
    'with an empty one too': [P('alt="" width=100 height=50'), '0 0 100 50 | 100 35.5 32 17.9 | 53.5'],
    'an empty one alone': [P('alt=""'), '0 14.5 0 0 | 0 0.1 32 17.9 | 18'],
    'no text at all': [P(''), '0 0 16 16 | 16 1.5 32 17.9 | 19.5'],
    'white space alone': [P('alt=" "'), '0 0 16 16 | 16 1.5 32 17.9 | 19.5'],
    'as an inline-block': [P('alt="Two words"', 'display: inline-block'), '0 0 92.5 18 | 92.5 0.1 32 17.9 | 18'],
    'as an inline-block with a size': [P('alt="Two words"', 'display: inline-block; width: 100px; height: 50px'), '0 0 100 50 | 100 0.1 32 17.9 | 50'],
    'as a block': [P('alt="Two words"', 'display: block; width: 100px; height: 50px'), '0 0 100 50 | 0 50.1 32 17.9 | 68'],
    'as a block of two lines': [P('alt="Two words that go on over more than a line of this narrow block"', 'display: block'), '0 0 300 36 | 0 36.1 32 17.9 | 54'],
    'on two lines': [P('alt="Two words that go on over more than a line of this narrow block"'), '0 0 300 36 | 0 36.1 32 17.9 | 54'],
    'as a float': [P('alt="Two words"', 'float: right'), '207.5 0 92.5 18 | 0 0.1 32 17.9 | 18'],
    'positioned': [P('alt="Two words"', 'position: absolute'), '0 0 92.5 18 | 0 0.1 32 17.9 | 18'],
    'in larger letters': [P('alt="Two words"', 'font-size: 30px'), '0 0 159.4 34 | 159.4 12.9 32 17.9 | 34'],
    'on a higher line': [P('alt="Two words"', 'line-height: 40px'), '0 0 92.5 40 | 92.5 11.1 32 17.9 | 40'],
    'with paddings and a border': [P('alt="Two words"', 'padding: 5px; margin: 3px; border: 2px solid'), '3 3 106.5 32 | 112.5 10.1 32 17.9 | 38'],
    'as wide as its place': [P('alt="Two words"', 'display: block; width: 100%; height: auto'), '0 0 300 18 | 0 18.1 32 17.9 | 36'],
    'no source': ['<img alt="Two words"><span>after</span>', '0 0 92.5 18 | 92.5 0.1 32 17.9 | 18'],
    'an empty source': ['<img src="" alt="Two words"><span>after</span>', '0 0 92.5 18 | 92.5 0.1 32 17.9 | 18'],
    'neither source nor text': ['<img><span>after</span>', '0 14.5 0 0 | 0 0.1 32 17.9 | 18'],
    'a link with nothing else in it': ['<a href="#"><img src="data:image/png,x" alt="Two words"></a><span>after</span>', '0 0 92.5 18 | 92.5 0.1 32 17.9 | 18'],
    'from right to left': [`<div dir=rtl>${P('alt="Two words"')}</div>`, '207.5 0 92.5 18 | 175.5 0.1 32 17.9 | 18'],
    'an item of a flex container': [`<div style="display: flex">${P('alt="Two words" width=100 height=50')}</div>`, '0 0 100 50 | 100 0 32 50 | 50'],
    'an item with no size': [`<div style="display: flex">${P('alt="Two words"')}</div>`, '0 0 92.5 18 | 92.5 0 32 18 | 18'],
    'in quirks mode': [P('alt="Two words"'), '0 0 92.5 18 | 92.5 0.1 32 17.9 | 18', 'quirks'],
    'its size in quirks mode': [P('alt="Two words" width=100 height=50'), '0 0 100 50 | 100 35.5 32 17.9 | 53.5', 'quirks'],
    'an image button': ['<input type=image src="data:image/png,x" alt="Two words"><span>after</span>', '0 2.4 79.7 16 | 79.7 0.1 32 17.9 | 18.4'],
    'an image button with no text': ['<input type=image src="data:image/png,x"><span>after</span>', '0 2.4 57.5 16 | 57.5 0.1 32 17.9 | 18.4'],
    'an image button with a size': ['<input type=image src="data:image/png,x" alt="Two words" width=100 height=50><span>after</span>', '0 2.4 100 50 | 100 0.1 32 17.9 | 52.4'],
    'an image button with its text in the middle': ['<input type=image src="data:image/png,x" alt="Two words" width=100 height=50 style="align-content: center"><span>after</span>', '0 0 100 50 | 100 14.6 32 17.9 | 50'],
    'an image button with its text at the end': ['<input type=image src="data:image/png,x" alt="Two words" width=100 height=50 style="align-content: end; overflow: hidden"><span>after</span>', '0 0 100 50 | 100 31.6 32 17.9 | 50'],
  };
};
globalThis.alternativeText = async () => {
  const n = (v) => Math.round(v * 10) / 10, wrong = [];
  const frame = document.createElement('iframe');
  frame.style.cssText = 'width: 600px; height: 400px'; document.body.append(frame);
  frame.contentDocument.open(); frame.contentDocument.write('<body>'); frame.contentDocument.close();
  for (const [name, [html, want, mode]] of Object.entries(alternativeRows())) {
    const where = mode ? frame.contentDocument : document;
    const block = where.createElement('div');
    block.style.cssText = 'position: relative; width: 300px; font: 16px Arial'; block.innerHTML = html; where.body.append(block);
    const picture = block.querySelector('img, input'), word = block.querySelector('span');
    if (picture.getAttribute('src')) await new Promise((r) => { picture.onerror = r; });
    const at = block.getBoundingClientRect();
    const say = (e) => { const r = e.getBoundingClientRect(); return [r.left - at.left, r.top - at.top, r.width, r.height].map(n).join(' '); };
    const got = `${say(picture)} | ${say(word)} | ${n(at.height)}`;
    if (got !== want) wrong.push(`${name}: ${got}, not ${want}`);
    block.remove();
  }
  frame.remove(); return wrong.join('\n') || 'ok';
};
// How large the sign is that stands for a picture that did not come and has no `alt`, where its `width` and `height` or its style give it a ratio: that one counts, not the sign's own,
// so that a page does not move by a picture that is missing. Chrome 160 and Firefox 162 agree in every row; `box`: what the picture stands in, a block of 420 px or a flex container of it.
globalThis.signRows = () => {
  const boxes = { block: '', row: 'display: flex', start: 'display: flex; align-items: flex-start', column: 'display: flex; flex-direction: column', 'column start': 'display: flex; flex-direction: column; align-items: flex-start' };
  const rows = [];
  for (const [box, style] of Object.entries(boxes)) for (const [w, h] of [[160, 90], [90, 160]]) {
    const attributes = `width=${w} height=${h}`, r = w / h, row = (own, ...want) => rows.push([`${box}, ${attributes}, ${own}`, style, attributes, own, want]);
    row('', w, h);
    row('width: 100px; height: auto', 100, 100 / r);
    row('display: block; width: 100%; height: auto', 420, 420 / r);
    row('display: block; max-width: 50%; height: auto', w, h);
    row('display: block; max-width: 10%; height: auto', 42, 42 / r);
    row('display: inline-block; width: 100px; height: auto', 100, 100 / r);
    row('position: absolute; width: 100px; height: auto', 100, 100 / r);
    row('float: left; width: 100px; height: auto', 100, 100 / r);
    row('display: block; width: 100px; height: auto; max-height: 20px', 100, 20);
    row('display: block; width: 100px; height: auto; min-height: 80px', 100, Math.max(80, 100 / r));
    row('display: block; width: 100px; height: auto; padding: 5px', 110, 100 / r + 10);
    row('display: block; width: 100px; height: auto; aspect-ratio: 3 / 1', 100, 100 / 3);
    row('display: block; width: 100px; height: auto; aspect-ratio: auto 3 / 1', 100, 100 / 3);
    if (box !== 'column') row('width: auto; height: 45px', 45 * r, 45);
  }
  rows.push(['the ratio of the style alone', '', '', 'display: block; width: 100px; aspect-ratio: auto 2 / 1', [100, 50]]);
  return rows;
};
globalThis.signs = async () => {
  const wrong = [], all = signRows(), place = document.createElement('div');
  place.innerHTML = all.map(([, style, attributes, own]) => `<div style="width: 420px; ${style}"><img src="data:image/png,x" ${attributes} style="${own}"></div>`).join('');
  const pictures = [...place.querySelectorAll('img')], there = Promise.all(pictures.map((picture) => new Promise((r) => { picture.onerror = r; })));
  document.body.append(place); await there;
  all.forEach(([name, , , , want], i) => {
    const r = pictures[i].getBoundingClientRect(), got = [r.width, r.height];
    if (got.some((v, k) => Math.abs(v - want[k]) > 0.05)) wrong.push(`${name}: ${got.map((v) => Math.round(v * 100) / 100)}, not ${want.map((v) => Math.round(v * 100) / 100)}`);
  });
  place.remove(); return wrong.length ? `${wrong.length} of ${all.length}:\n${wrong.join('\n')}` : 'ok';
};
// What a picture is as large as while its source or its text changes: at once, and when the picture has come or not. Chrome 160 says the same but in two places: a text that
// comes to a picture without a source, and one that goes, count when the picture is inserted again. Firefox 162 and the standard have them at once.
globalThis.alternativeSteps = async () => {
  const picture = 'data:image/svg+xml,<svg xmlns="http://www.w3.org/2000/svg" width="40" height="30"/>', none = 'data:image/png,x', wrong = [];
  const block = document.createElement('div'), image = document.createElement('img');
  block.style.cssText = 'width: 300px; font: 16px Arial'; block.append(image); document.body.append(block);
  const say = (what, want) => { const r = image.getBoundingClientRect(), got = `${Math.round(r.width * 10) / 10}x${r.height}`; if (got !== want) wrong.push(`${what}: ${got}, not ${want}`); };
  const ends = () => new Promise((r) => { image.onload = image.onerror = r; });
  say('neither source nor text', '0x0');
  image.alt = 'Two words'; say('a text and no source', '92.5x18');
  image.src = none; say('on its way', '0x0');
  await ends(); say('it did not come', '92.5x18');
  image.alt = 'Two words and more'; say('another text', '164.5x18');
  image.src = picture; say('another one on its way', '0x0');
  await ends(); say('it is there', '40x30');
  image.src = `${none}y`; say('the old one stays while the next is on its way', '40x30');
  await ends(); say('which did not come', '164.5x18');
  image.src = picture; await ends(); say('it is there again', '40x30');
  image.removeAttribute('src'); say('no source any more', '164.5x18');
  image.removeAttribute('alt'); say('and no text', '0x0');
  image.src = none; await ends(); say('a source that gives none, and no text', '16x16');
  // Far below what is seen, it is asked for when the page comes near.
  const space = document.createElement('div'), lazy = document.createElement('img');
  space.style.height = '9000px'; lazy.loading = 'lazy'; lazy.alt = 'Two words'; block.append(space, lazy); lazy.src = 'http://nothing.test/x.png';
  await new Promise((r) => setTimeout(r, 0));
  const r = lazy.getBoundingClientRect(); if (r.width !== 0) wrong.push(`a lazy one that is not asked for yet: ${r.width}`);
  block.remove(); return wrong.join('\n') || 'ok';
};
