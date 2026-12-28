// What is in a foreignObject of an inline svg (SVG 2 12.1; GitHub #1117): a row is a drawing, and points of it; the answer says of each element with an id
// where it is, how large, and of an HTML element its offsets and offsetParent, and then which of the elements with an id, and the svg, are at each point.
// (tests/html/sel667_foreign_objects_test.zig, which a browser runs as it stands.)
//
// Chrome 160 has all of these but for the rows with a C, and Firefox 162 but for those with an F: borders and padding of the foreignObject itself, where a
// nested svg is, and one that has no width or no height, which is not rendered though what is in it has boxes.
const D = (inside, css = '') => `<div id=d style="height: 20px; ${css}">${inside}</div>`;
globalThis.foreignRows = [
  // Where it is.
  ['', `<svg id=s width=200 height=100><foreignObject id=f x=10 y=20 width=100 height=50>${D('')}</foreignObject></svg>`, [[15, 25], [15, 60], [5, 5], [109, 25], [111, 25], [15, 69], [15, 71]],
    'f 10 20 100 50, d 10 20 100 20 (0 0 100 20 f); d>f>s f>s s d>f>s s f>s s'],
  ['', `<svg id=s width=200 height=100 viewBox="0 0 100 50"><foreignObject id=f x=10 y=20 width=50 height=20>${D('', 'width: 30px; height: 10px')}</foreignObject></svg>`, [[25, 45], [75, 45], [85, 45], [25, 65]],
    'f 20 40 100 40, d 20 40 60 20 (0 0 30 10 f); d>f>s d>f>s f>s f>s'],
  ['', `<svg id=s width=200 height=100 viewBox="0 0 50 50"><foreignObject id=f x=10 y=10 width=30 height=30>${D('', 'height: 10px')}</foreignObject></svg>`, [[75, 25], [65, 25], [75, 45]],
    'f 70 20 60 60, d 70 20 60 20 (0 0 30 10 f); d>f>s s f>s'],
  ['', `<svg id=s width=200 height=100 viewBox="0 0 50 50" preserveAspectRatio="none"><foreignObject id=f x=10 y=10 width=30 height=30>${D('', 'height: 10px')}</foreignObject></svg>`, [[45, 25], [35, 25]],
    'f 40 20 120 60, d 40 20 120 20 (0 0 30 10 f); d>f>s s'],
  ['', `<svg id=s width=200 height=100><g transform="translate(20 10)"><foreignObject id=f x=10 y=20 width=100 height=50>${D('')}</foreignObject></g></svg>`, [[35, 35], [25, 35]],
    'f 30 30 100 50, d 30 30 100 20 (0 0 100 20 f); d>f>s s'],
  ['', `<svg id=s width=200 height=100><g transform="scale(2)"><foreignObject id=f x=10 y=10 width=50 height=20 transform="translate(5 0)">${D('', 'height: 10px')}</foreignObject></g></svg>`, [[35, 25], [25, 25], [35, 45]],
    'f 30 20 100 40, d 30 20 100 20 (0 0 50 10 f); d>f>s s f>s'],
  ['', `<svg id=s width=200 height=100><g transform="rotate(90 50 50)"><foreignObject id=f x=10 y=20 width=60 height=40>${D('')}</foreignObject></g></svg>`, [[75, 15], [55, 15], [45, 15], [30, 15]],
    'f 40 10 40 60, d 60 10 20 60 (0 0 60 20 f); d>f>s f>s f>s s'],
  ['', `<svg id=s width=200 height=100><foreignObject id=f x=10 y=20 width=100 height=50 style="transform: translate(10px, 5px)">${D('')}</foreignObject></svg>`, [[25, 30], [15, 25]],
    'f 20 25 100 50, d 20 25 100 20 (0 0 100 20 f); d>f>s s'],
  ['F', `<svg id=s width=200 height=100><svg id=n x=20 y=10 width=100 height=50 viewBox="0 0 50 25"><foreignObject id=f x=5 y=5 width=30 height=15>${D('', 'height: 10px')}</foreignObject></svg></svg>`, [[35, 25], [25, 15]],
    'n 30 20 60 30, f 30 20 60 30, d 30 20 60 20 (0 0 30 10 f); d>f>s s'],
  ['', `<svg id=s width=200 height=100 style="border: 5px solid; padding: 3px"><foreignObject id=f x=10 y=20 width=100 height=50>${D('')}</foreignObject></svg>`, [[20, 30], [15, 25]],
    'f 18 28 100 50, d 18 28 100 20 (0 0 100 20 f); d>f>s s'],
  // Its own size.
  ['', `<svg id=s width=200 height=100><foreignObject id=f width=50% height=50%>${D('', 'width: 50%; height: 50%')}</foreignObject></svg>`, [[25, 10], [75, 10], [25, 40], [125, 10]],
    'f 0 0 100 50, d 0 0 50 25 (0 0 50 25 f); d>f>s f>s f>s s'],
  ['', `<svg id=s width=200 height=100><foreignObject id=f style="x: 10px; y: 20px; width: 80px; height: 40px">${D('')}</foreignObject></svg>`, [[15, 25]],
    'f 10 20 80 40, d 10 20 80 20 (0 0 80 20 f); d>f>s'],
  ['C', `<svg id=s width=200 height=100><foreignObject id=f x=10 y=20>${D('')}</foreignObject></svg>`, [[15, 25]],
    'f 0 0 0 0, d 10 20 0 20 (0 0 0 20 f); s'],
  ['C', `<svg id=s width=200 height=100><foreignObject id=f x=10 y=20 width=100>${D('')}</foreignObject></svg>`, [[15, 25]],
    'f 0 0 0 0, d 10 20 100 20 (0 0 100 20 f); s'],
  ['C', `<svg id=s width=200 height=100><foreignObject id=f x=10 y=20 width=0 height=50>${D('')}</foreignObject></svg>`, [[15, 25]],
    'f 0 0 0 0, d 10 20 0 20 (0 0 0 20 f); s'],
  ['F', `<svg id=s width=200 height=100><foreignObject id=f x=10 y=20 width=100 height=50 style="border: 5px solid; padding: 3px; margin: 7px">${D('')}</foreignObject></svg>`, [[15, 25], [25, 35]],
    'f 10 20 100 50, d 18 28 84 20 (3 3 84 20 f); f>s d>f>s'],
  // What is in it.
  ['', `<svg id=s width=200 height=100><foreignObject id=f x=10 y=20 width=100 height=50><p id=p style="margin: 10px 5px; height: 15px"></p>${D('')}</foreignObject></svg>`, [[20, 32], [20, 60]],
    'f 10 20 100 50, p 15 30 90 15 (5 10 90 15 f), d 10 55 100 20 (0 35 100 20 f); p>f>s d>f>s'],
  ['', `<svg id=s width=200 height=100><foreignObject id=f x=10 y=20 width=100 height=50>${D('<i id=i style="position: absolute; left: 5px; top: 6px; width: 10px; height: 10px"></i>')}</foreignObject></svg>`, [[17, 28], [30, 28]],
    'f 10 20 100 50, d 10 20 100 20 (0 0 100 20 f), i 15 26 10 10 (5 6 10 10 f); i>d>f>s d>f>s'],
  ['', `<svg id=s width=200 height=100><foreignObject id=f x=10 y=20 width=100 height=50>${D('<i id=i style="position: absolute; right: 5px; bottom: 6px; width: 10px; height: 10px"></i>', 'position: relative')}</foreignObject></svg>`, [[100, 28]],
    'f 10 20 100 50, d 10 20 100 20 (0 0 100 20 f), i 95 24 10 10 (85 4 10 10 d); i>d>f>s'],
  ['', `<svg id=s width=200 height=100><foreignObject id=f x=10 y=20 width=100 height=50><i id=i style="position: fixed; right: 5px; bottom: 6px; width: 10px; height: 10px"></i></foreignObject></svg>`, [[100, 58]],
    'f 10 20 100 50, i 95 54 10 10 (85 34 10 10 f); i>f>s'],
  ['', `<svg id=s width=200 height=100><foreignObject id=f x=10 y=20 width=100 height=50>${D('', 'width: 150px; height: 70px')}</foreignObject></svg>`, [[105, 65], [115, 65], [105, 75]],
    'f 10 20 100 50, d 10 20 150 70 (0 0 150 70 f); d>f>s s s'],
  ['', `<svg id=s width=200 height=100><foreignObject id=f x=10 y=20 width=100 height=50 overflow=visible>${D('', 'width: 150px; height: 70px')}</foreignObject></svg>`, [[105, 65], [115, 65], [105, 75]],
    'f 10 20 100 50, d 10 20 150 70 (0 0 150 70 f); d>f>s d>s d>s'],
  ['', `<svg id=s width=200 height=100><foreignObject id=f x=150 y=20 width=100 height=50>${D('')}</foreignObject></svg>`, [[195, 25], [205, 25]],
    'f 150 20 100 50, d 150 20 100 20 (0 0 100 20 f); d>f>s -'],
  ['', `<svg id=s width=200 height=100><foreignObject id=f x=10 y=20 width=100 height=50><svg id=n width=50 height=30><rect id=r x=5 y=5 width=10 height=10 /></svg></foreignObject></svg>`, [[20, 30], [12, 22]],
    'f 10 20 100 50, n 10 20 50 30, r 15 25 10 10; r>n>f>s n>f>s'],
  ['', `<svg id=s width=200 height=100><foreignObject id=f x=10 y=20 width=100 height=50><svg id=n width=50 height=30><foreignObject id=g x=5 y=5 width=20 height=20>${D('')}</foreignObject></svg></foreignObject></svg>`, [[20, 30]],
    'f 10 20 100 50, n 10 20 50 30, g 15 25 20 20, d 15 25 20 20 (0 0 20 20 g); d>g>n>f>s'],
  ['', `<svg id=s width=200 height=100><foreignObject id=f x=10 y=20 width=100 height=50>${D('', 'transform: translate(10px, 5px); width: 20px')}</foreignObject></svg>`, [[25, 30], [15, 25]],
    'f 10 20 100 50, d 20 25 20 20 (0 0 20 20 f); d>f>s f>s'],
  ['', `<svg id=s width=200 height=100><foreignObject id=f x=10 y=20 width=100 height=50><div id=d style="width: 50px; height: 30px; overflow: auto; scrollbar-width: none"><p id=p style="margin: 0; height: 100px"></p></div></foreignObject></svg>`, [[15, 25]],
    'f 10 20 100 50, d 10 20 50 30 (0 0 50 30 f), p 10 20 50 100 (0 0 50 100 f); p>d>f>s'],
  ['', `<svg id=s width=200 height=100><foreignObject id=f x=10 y=20 width=100 height=50><div id=d style="display: flex; height: 100%"><i id=i style="flex: 1"></i><b id=b style="flex: 2"></b></div></foreignObject></svg>`, [[15, 25], [60, 25]],
    'f 10 20 100 50, d 10 20 100 50 (0 0 100 50 f), i 10 20 33.33 50 (0 0 33 50 f), b 43.33 20 66.67 50 (33 0 67 50 f); i>d>f>s b>d>f>s'],
  ['', `<div style="container-type: inline-size; width: 160px"><svg id=s width=200 height=100><g style="container-type: inline-size"><foreignObject id=f width=100 height=50 style="container-type: inline-size">${D('', 'width: 50cqw')}</foreignObject></g></svg></div>`, [[5, 5], [85, 5]],
    'f 0 0 100 50, d 0 0 80 20 (0 0 80 20 f); d>f>s f>s'],
  ['', `<svg id=s width=200 height=100 style="container-type: inline-size"><foreignObject id=f width=100 height=50>${D('', 'width: 40cqw')}</foreignObject></svg>`, [[5, 5]],
    'f 0 0 100 50, d 0 0 80 20 (0 0 80 20 f); d>f>s'],
  // What is above what.
  ['', `<svg id=s width=200 height=100><rect id=r width=200 height=100 /><foreignObject id=f x=10 y=20 width=100 height=50>${D('')}</foreignObject></svg>`, [[15, 25], [15, 60]],
    'r 0 0 200 100, f 10 20 100 50, d 10 20 100 20 (0 0 100 20 f); d>f>r>s f>r>s'],
  ['', `<svg id=s width=200 height=100><foreignObject id=f x=10 y=20 width=100 height=50>${D('')}</foreignObject><rect id=r width=200 height=100 /></svg>`, [[15, 25], [15, 60]],
    'f 10 20 100 50, d 10 20 100 20 (0 0 100 20 f), r 0 0 200 100; r>d>f>s r>f>s'],
  ['', `<svg id=s width=200 height=100><foreignObject id=f x=10 y=20 width=100 height=50>${D('')}</foreignObject><foreignObject id=g x=10 y=30 width=100 height=50><p id=p style="margin: 0; height: 10px"></p></foreignObject></svg>`, [[15, 25], [15, 35], [15, 45]],
    'f 10 20 100 50, d 10 20 100 20 (0 0 100 20 f), g 10 30 100 50, p 10 30 100 10 (0 0 100 10 g); d>f>s p>g>d>f>s g>f>s'],
  ['', `<svg id=s width=200 height=100><foreignObject id=f x=10 y=20 width=100 height=50>${D('', 'position: relative; z-index: 5')}</foreignObject></svg><div id=e style="position: absolute; left: 0; top: 0; width: 50px; height: 50px; z-index: 1"></div>`, [[15, 25]],
    'f 10 20 100 50, d 10 20 100 20 (0 0 100 20 f), e 0 0 50 50 (0 0 50 50 div); e>d>f>s'],
  // What is not shown.
  ['', `<svg id=s width=200 height=100><g style="display: none"><foreignObject id=f x=10 y=20 width=100 height=50>${D('')}</foreignObject></g></svg>`, [[15, 25]],
    'f 0 0 0 0, d 0 0 0 0 (0 0 0 0 null); s'],
  ['', `<svg id=s width=200 height=100><foreignObject id=f x=10 y=20 width=100 height=50 style="display: none">${D('')}</foreignObject></svg>`, [[15, 25]],
    'f 0 0 0 0, d 0 0 0 0 (0 0 0 0 null); s'],
  ['', `<svg id=s width=200 height=100><foreignObject id=f x=10 y=20 width=100 height=50 style="visibility: hidden">${D('')}</foreignObject></svg>`, [[15, 25]],
    'f 10 20 100 50, d 10 20 100 20 (0 0 100 20 f); s'],
  ['', `<svg id=s width=200 height=100><foreignObject id=f x=10 y=20 width=100 height=50 style="pointer-events: none">${D('')}</foreignObject></svg>`, [[15, 25]],
    'f 10 20 100 50, d 10 20 100 20 (0 0 100 20 f); s'],
  ['F', `<svg id=s width=200 height=100><defs><foreignObject id=f x=10 y=20 width=100 height=50>${D('')}</foreignObject></defs></svg>`, [[15, 25]],
    'f 0 0 0 0, d 0 0 0 0 (0 0 0 0 null); s'],
  ['F', `<svg id=s width=200 height=100><symbol id=y><foreignObject id=f x=10 y=20 width=100 height=50>${D('')}</foreignObject></symbol><use href="#y"/></svg>`, [[15, 25]],
    'f 0 0 0 0, d 0 0 0 0 (0 0 0 0 null); s'],
  ['', `<svg id=s width=200 height=100><switch><foreignObject id=f x=10 y=20 width=100 height=50>${D('')}</foreignObject><rect id=r width=200 height=100 /></switch></svg>`, [[15, 25]],
    'f 10 20 100 50, d 10 20 100 20 (0 0 100 20 f), r 0 0 0 0; d>f>s'],
  ['', `<svg id=s width=200 height=100><a id=a><foreignObject id=f x=10 y=20 width=100 height=50>${D('')}</foreignObject></a></svg>`, [[15, 25]],
    'f 10 20 100 50, d 10 20 100 20 (0 0 100 20 f); d>f>s'],
  ['', `<svg id=s width=200 height=100><foreignObject id=f x=10 y=20 width=100 height=50 style="display: contents">${D('')}</foreignObject></svg>`, [[15, 25]],
    'f 0 0 0 0, d 0 0 0 0 (0 0 0 0 null); s'],
  ['', `<svg id=s width=200 height=100 style="content-visibility: hidden"><foreignObject id=f x=10 y=20 width=100 height=50>${D('')}</foreignObject></svg>`, [[15, 25]],
    'f 10 20 100 50, d 10 20 100 20 (0 0 100 20 f); s'],
  ['', `<svg id=s width=200 height=100 style="content-visibility: hidden"><rect id=r width=50 height=50 /></svg>`, [[15, 25]],
    'r 0 0 50 50; s'],
  ['', `<svg id=s width=200 height=100><g style="content-visibility: hidden"><foreignObject id=f x=10 y=20 width=100 height=50 style="content-visibility: hidden">${D('')}</foreignObject></g></svg>`, [[15, 25]],
    'f 10 20 100 50, d 10 20 100 20 (0 0 100 20 f); d>f>s'],
  ['', `<svg id=s width=200 height=100><foreignObject id=f x=10 y=20 width=100 height=50 style="display: inline">${D('')}</foreignObject></svg>`, [[15, 25]],
    'f 10 20 100 50, d 10 20 100 20 (0 0 100 20 f); d>f>s'],
];
const foreignAt = (markup, points) => {
  const at = document.createElement('div'); at.style.cssText = 'position: relative; width: 300px; height: 120px'; at.innerHTML = markup; document.body.prepend(at); document.body.style.margin = 0;
  const svg = at.querySelector('svg'); svg.style.display = 'block'; const root = at.getBoundingClientRect(); const name = (e) => (e ? e.id || e.localName : 'null'); const n = (v) => Math.round(v * 100) / 100;
  const said = [...at.querySelectorAll('[id]')].filter((e) => !['s', 'y', 'a'].includes(e.id)).map((e) => {
    const r = e.getBoundingClientRect(); return `${e.id} ${n(r.x - root.x)} ${n(r.y - root.y)} ${n(r.width)} ${n(r.height)}` + ('offsetLeft' in e ? ` (${e.offsetLeft} ${e.offsetTop} ${e.offsetWidth} ${e.offsetHeight} ${name(e.offsetParent)})` : ''); });
  const hits = points.map(([x, y]) => document.elementsFromPoint(root.x + x, root.y + y).map(name).filter((e) => !['body', 'html', 'div', 'pre'].includes(e)).join('>') || '-');
  at.remove(); return `${said.join(', ')}; ${hits.join(' ')}`;
};
globalThis.foreignObjects = (rows = foreignRows) => {
  const off = [];
  for (const [, markup, points, expected] of rows) { const said = foreignAt(markup, points); if (said !== expected) off.push(`${markup}: ${said} for ${expected}`); }
  return off.length ? off.join('\n') : 'ok';
};
// What is in a foreignObject follows every change of the drawing around it: where its `d` is after each step, how large in its own px, and what is at the middle of that.
globalThis.foreignSteps = () => {
  const at = document.createElement('div'); at.style.cssText = 'position: relative; width: 500px; height: 220px'; document.body.style.margin = 0; document.body.prepend(at);
  at.innerHTML = '<style>.far g { transform: translate(40px, 0) } .big svg { font-size: 12px }</style><svg width=200 height=100 style="display: block"><g><foreignObject x=10 y=20 width=100 height=50><p style="margin: 0; height: 5px"></p><b style="display: block; height: 20px"></b></foreignObject></g></svg><svg width=100 height=100 style="position: absolute; left: 300px; top: 0"></svg>';
  const [svg, other] = at.querySelectorAll('svg'), g = at.querySelector('g'), f = at.querySelector('foreignObject'), b = at.querySelector('b'), p = at.querySelector('p'), root = at.getBoundingClientRect(), said = [];
  const n = (v) => Math.round(v * 100) / 100;
  const then = (name, change) => {
    if (change) change(); const r = b.getBoundingClientRect(), x = r.x - root.x, y = r.y - root.y, hit = document.elementFromPoint(r.x + r.width / 2, r.y + r.height / 2);
    said.push(`${name}: ${n(x)} ${n(y)} ${n(r.width)} ${n(r.height)} (${b.offsetWidth} ${b.offsetHeight}) ${hit === b ? 'hit' : 'no'}`);
  };
  then('first'); then('x', () => f.setAttribute('x', 30)); then('width', () => f.setAttribute('width', 50)); then('in it', () => { p.style.height = '10px'; });
  then('g', () => g.setAttribute('transform', 'translate(5 5) scale(2)')); then('viewBox', () => svg.setAttribute('viewBox', '0 0 400 200')); then('svg', () => { svg.style.width = '400px'; svg.style.height = '200px'; });
  then('hidden', () => { g.style.display = 'none'; }); then('shown', () => { g.style.display = ''; });
  then('css', () => { g.style.transform = 'translate(10px, 0)'; }); then('no css', () => { g.style.transform = ''; }); then('rule', () => { at.className = 'far'; }); then('no rule', () => { at.className = ''; });
  then('percent', () => f.setAttribute('width', '25%')); then('css width', () => { f.style.width = '60px'; }); then('text before', () => f.prepend('x ')); then('text gone', () => f.firstChild.remove());
  then('one more', () => { const more = f.cloneNode(true); more.setAttribute('y', 40); g.append(more); }); then('it is gone', () => g.lastChild.remove());
  then('elsewhere', () => other.append(f)); then('in defs', () => { const defs = document.createElementNS('http://www.w3.org/2000/svg', 'defs'); other.append(defs); defs.append(f); }); then('back', () => g.append(f));
  then('in a frame of its own', () => { const inner = document.createElementNS('http://www.w3.org/2000/svg', 'svg'); inner.setAttribute('x', 20); svg.append(inner); inner.append(g); }); then('no box', () => { svg.style.display = 'none'; }); then('a box', () => { svg.style.display = 'block'; });
  const moving = g.animate([{ transform: 'translate(0, 0)' }, { transform: 'translate(100px, 0)' }], 1000); moving.pause(); moving.currentTime = 500; then('animated'); moving.currentTime = 750; then('later'); moving.cancel(); then('over');
  then('letters', () => { b.style.height = '2em'; g.style.fontSize = '15px'; }); then('smaller ones', () => { g.style.fontSize = '10px'; }); then('of the svg', () => { g.style.fontSize = ''; at.className = 'big'; }); then('in px', () => { b.style.height = '20px'; at.className = ''; });
  then('scrolled', () => { at.style.height = '50px'; at.style.overflow = 'auto'; at.scrollTop = 10; });
  at.remove(); return said.join('\n');
};
// Elements come to a drawing between two reads, one or many, before it ever had a foreignObject and after: how wide what is in the newest one is.
globalThis.foreignLate = () => {
  const NS = 'http://www.w3.org/2000/svg', at = document.createElement('div'); document.body.prepend(at); at.innerHTML = '<svg width=200 height=100><g></g></svg>';
  const g = at.querySelector('g'), said = [], shapes = (n) => { for (let i = 0; i < n; i++) g.append(document.createElementNS(NS, 'path')); };
  const one = (into) => {
    const f = document.createElementNS(NS, 'foreignObject'), b = document.createElement('b'); f.setAttribute('width', 50); f.setAttribute('height', 20);
    b.style.cssText = 'display: block; height: 10px'; f.append(b); into.append(f); return b;
  };
  const read = (b) => said.push(b.getBoundingClientRect().width);
  at.offsetWidth; shapes(3); at.offsetWidth; shapes(3);
  const apart = document.createElementNS(NS, 'g'), first = one(apart); at.offsetWidth; g.append(apart); read(first);
  shapes(3); read(first); read(one(g)); shapes(1); shapes(1); read(first); read(one(g)); g.lastChild.remove(); g.lastChild.remove(); read(first); read(one(g));
  at.remove(); return said.join(' ');
};
// Whether what is in an element is seen, by checkVisibility(), and how wide it is there, where it has `content-visibility: hidden`: an svg element skips its
// contents, and nothing in a drawing does, nor an inline box, a table or an element with no box of its own.
globalThis.foreignSeen = () => {
  const at = document.createElement('div'); document.body.prepend(at); const H = 'style="content-visibility: hidden"', said = [];
  for (const [name, html] of [['svg', `<svg ${H}><foreignObject width=50 height=20><b>x</b></foreignObject></svg>`], ['g', `<svg><g ${H}><foreignObject width=50 height=20><b>x</b></foreignObject></g></svg>`],
    ['foreignObject', `<svg><foreignObject width=50 height=20 ${H}><b>x</b></foreignObject></svg>`], ['div', `<div ${H}><b>x</b></div>`], ['span', `<span ${H}><b>x</b></span>`], ['table', `<div style="display: table; content-visibility: hidden"><b>x</b></div>`], ['contents', `<div style="display: contents; content-visibility: hidden"><b>x</b></div>`], ['flex', `<div style="display: flex; content-visibility: hidden"><b>x</b></div>`]]) {
    at.innerHTML = html; const b = at.querySelector('b'); b.style.cssText = 'display: inline-block; width: 10px; height: 10px'; const wide = at.firstChild.getClientRects().length ? at.firstChild.getBoundingClientRect().width : 0;
    said.push(`${name} ${b.checkVisibility()}${['span', 'table'].includes(name) ? ' ' + wide : ''}`);
  }
  at.remove(); return said.join(', ');
};

/** How wide a box is by the text of its ::after, which has `content-visibility: hidden`, for one display after the other. */
function pseudosSeen() {
  document.body.innerHTML = "<style>p { float: left; margin: 0; font: 20px/20px monospace } p::after { content: 'aaaa'; content-visibility: hidden; display: var(--d) }</style><p></p>";
  const box = document.querySelector("p");
  return ["inline", "block", "inline-block", "table", "flex", "table-cell", "inline"].map((display) => {
    box.style.setProperty("--d", display);
    return `${display} ${box.getBoundingClientRect().width.toFixed(0)}`;
  }).join(", ");
}
