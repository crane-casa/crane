// Where a scroll container that snaps comes to rest (CSS Scroll Snap 1; GitHub #1656). Each row is a page, steps that read as they go, and what the steps
// have read, joined by spaces. Asked of Chrome 160 and Safari 27.3 (its WebKit); where one of the two has another answer the row says so.
globalThis.snapRows = (() => {
  const none = 'scrollbar-width:none;';
  const cards = (style, each) => `<div id=s style="${none}display:flex;gap:16px;padding:0 8px;width:416px;height:100px;overflow-x:auto;box-sizing:border-box;${style}">` +
    Array.from({ length: 6 }, (_, i) => `<div id=c${i} style="flex:0 0 265px;height:80px;scroll-snap-align:start;${(each || {})[i] || ''}"></div>`).join('') + '</div>';
  const column = (style) => `<div id=s style="${none}padding:10px 0;height:200px;width:100px;overflow-y:auto;${style}">` +
    Array.from({ length: 12 }, (_, i) => `<div id=c${i} style="height:60px;margin-bottom:10px;scroll-snap-align:start"></div>`).join('') + '</div>';
  const field = (style, areas) => `<div id=s style="${none}position:relative;width:200px;height:200px;overflow:auto;${style}"><div style="position:absolute;width:2000px;height:2000px"></div>` +
    areas.map(([id, x, y, w, h, more, inside]) => `<div id=${id} style="position:absolute;left:${x}px;top:${y}px;width:${w}px;height:${h}px;scroll-snap-align:start;${more || ''}">${inside || ''}</div>`).join('') + '</div>';
  const at = () => `${Math.round(s.scrollLeft)},${Math.round(s.scrollTop)}`;
  const left = (x) => (s.scrollLeft = x, Math.round(s.scrollLeft));
  return [
    ['a row as the page opens', cards('scroll-snap-type:x mandatory'), () => at(), '8,0'],
    ['a row with padding for its first card', cards('scroll-snap-type:x mandatory;scroll-padding-left:8px'), () => [at(), ...[8, 100, 200, 300, 500].map(left)].join(' '), '0,0 0 0 281 281 562'],
    // (How near is near is the browser's: a third of the row as in Chrome. Safari has three tenths, and stays at 140 and 280.)
    ['proximity', cards('scroll-snap-type:x proximity'), () => [at(), ...[60, 140, 148, 160, 280, 420, 440].map(left)].join(' '), '8,0 8 8 148 289 289 289 570'],
    ['no type, and another axis', cards('scroll-snap-type:y mandatory'), () => [at(), left(100)].join(' '), '0,0 100'],
    ['a column', column('scroll-snap-type:y mandatory'), () => [at(), (s.scrollTo({ top: 72 }), at())].join(' '), '0,10 0,80'],
    ['a column with padding', column('scroll-snap-type:block mandatory;scroll-padding-top:10px'), () => [at(), (s.scrollTo({ top: 72 }), at())].join(' '), '0,0 0,70'],
    ['by, in a direction', cards('scroll-snap-type:x mandatory;scroll-padding-left:8px'), () => [300, 10, -10, -300, 500].map((x) => (s.scrollBy(x, 0), s.scrollLeft)).join(' '), '281 562 281 0 562'],
    ['by, with no more behind', cards('scroll-snap-type:x mandatory;scroll-padding-left:8px'), () => (left(9999), [s.scrollLeft, (s.scrollBy(50, 0), s.scrollLeft)].join(' ')), '1270 1270'],
    ['a card that stops', cards('scroll-snap-type:x mandatory;scroll-padding-left:8px', { 1: 'scroll-snap-stop:always' }), () => [(s.scrollBy(900, 0), s.scrollLeft), (s.scrollTo(900, 0), s.scrollLeft)].join(' '), '281 843'],
    ['center and end', cards('scroll-snap-type:inline mandatory', { 1: 'scroll-snap-align:center', 2: 'scroll-snap-align:none end' }), () => [at(), left(200), left(400), left(9999)].join(' '), '8,0 214 419 1270'],
    ['the margin of a card', cards('scroll-snap-type:x mandatory', { 1: 'scroll-margin-left:40px' }), () => left(200), '249'],
    ['a snapped card moves', cards('scroll-snap-type:x mandatory;scroll-padding-left:8px'), () => (left(500), c0.style.flexBasis = '100px', [at(), (c2.remove(), at())].join(' ')), '397,0 397,0'],
    ['a card is snapped to when it comes', field('scroll-snap-type:both mandatory', []), () => [at(), (s.insertAdjacentHTML('beforeend', '<div style="position:absolute;left:300px;top:200px;width:50px;height:50px;scroll-snap-align:start"></div>'), at())].join(' '), '0,0 300,200'],
    ['a transformed area', field('scroll-snap-type:both mandatory', [['a', 100, 100, 50, 50]]), () => [at(), (a.style.transform = 'translate(20px, 30px)', at()), (a.style.transform = 'translate(20px, 60px)', at())].join(' '), '100,100 120,130 120,160'],
    ['a type that comes and goes', field('', [['a', 100, 100, 50, 50]]), () => [at(), (s.style.scrollSnapType = 'y mandatory', at()), (s.style.scrollSnapType = 'both mandatory', at()), (s.style.scrollSnapType = '', s.scrollTo(7, 8), at())].join(' '), '0,0 0,100 100,100 7,8'],
    // (At 560 the first area ends in the middle. Its end is nearer than the next one: Chrome. Safari goes on to 700.)
    ['an area that is larger than the box', field('scroll-snap-type:y mandatory', [['a', 0, 0, 100, 700], ['b', 0, 700, 100, 700]]), () => [300, 480, 560, 640, 900].map((y) => (s.scrollTo(0, y), s.scrollTop)).join(' '), '300 480 500 700 900'],
    // (Chrome has 450 for 470, where the first small one has just gone; Safari as here, and 5.2.2: the next position is less than the box away.)
    ['an area in a large one', field('scroll-snap-type:y mandatory', [['a', 0, 0, 100, 1500], ['b', 0, 400, 100, 50], ['c', 0, 500, 100, 50]]), () => [200, 440, 470, 900].map((y) => (s.scrollTo(0, y), s.scrollTop)).join(' '), '200 400 500 900'],
    ['an area out of view on the other axis', field('scroll-snap-type:both mandatory', [['a', 0, 0, 50, 50], ['b', 600, 300, 50, 50]]), () => [(s.scrollTo(0, 280), at()), (s.scrollTo(500, 290), at())].join(' '), '0,0 600,300'],
    ['a scroll container in it has its own', `<div id=s style="${none}width:100px;height:100px;overflow:auto;scroll-snap-type:block mandatory"><div style="height:100px"></div><div id=in style="${none}height:100px;overflow:auto"><div style="height:300px"><div style="height:100px;scroll-snap-align:center"></div></div></div><div style="height:100px;scroll-snap-align:center"></div><div style="height:100px"></div></div>`, () => at(), '0,200'],
    ['right to left', cards('scroll-snap-type:x mandatory;direction:rtl'), () => [at(), left(-300)].join(' '), '-8,0 -289'],
    ['an area that is far away on both axes', field('scroll-snap-type:both mandatory', [['a', 1000, 1000, 50, 50]]), () => at(), '1000,1000'],
    // (Safari goes to 1000. Nothing of the area is in view there: 5.2.1.)
    ['four corners', field('scroll-snap-type:both mandatory', [['a', 0, 0, 200, 200], ['b', 1000, 0, 200, 200], ['c', 0, 1000, 200, 200], ['d', 1000, 1000, 200, 200]]), () => [[800, 0], [0, 800], [800, 800], [200, 900]].map(([x, y]) => (s.scrollTo(x, y), at())).join(' '), '1000,0 0,1000 1000,1000 0,1000'],
    // (Chrome and Safari have what touches the edge in view: 100,100 100,100 30,120 30,100 100,120 in Chrome. As here: WPT css/css-scroll-snap/snap-to-combination-of-two-elements-2.html.)
    ['two that snap on each axis, and what is at the edge alone is not in view', field('scroll-snap-type:both mandatory', [['a', 100, 100, 150, 150], ['b', 210, 300, 20, 20, 'scroll-snap-align:end']]), () => [at(), ...[[60, 70], [32, 115], [31, 104], [150, 150]].map(([x, y]) => (s.scrollTo(x, y), at()))].join(' '), '30,120 100,100 30,120 30,120 100,120'],
    ['an area that is out of view on the axis that does not snap', field('scroll-snap-type:y mandatory', [['a', 1000, 1000, 50, 50]]), () => [at(), (s.scrollTo(900, 50), at())].join(' '), '0,0 900,1000'],
    ['the end of a log', `<style>#s::after{display:block;content:"";scroll-snap-align:end}</style><div id=s style="${none}height:100px;width:100px;overflow:auto;scroll-snap-type:y proximity"><div id=t style="height:120px"></div></div>`, () => [at(), (t.style.height = '300px', at()), (s.scrollTo(0, 20), at()), (t.style.height = '400px', at())].join(' '), '0,20 0,200 0,20 0,20'],
    ['the focus, and a margin that is no part of what is in view', `<div id=s style="${none}width:500px;height:500px;overflow:auto"><div style="width:450px;height:450px"></div><div id=a tabindex=0 style="width:100px;height:100px;scroll-margin:100px;margin-left:510px"></div><div style="width:2000px;height:2000px"></div></div>`, () => (a.focus(), `${s.scrollTop},${s.scrollLeft}`), '150,310'],
    ['into view', field('scroll-snap-type:y mandatory', [['a', 0, 0, 100, 60], ['b', 0, 600, 100, 60, 'scroll-snap-align:center'], ['c', 0, 1200, 100, 60]]), () => [b, c].map((e) => (e.scrollIntoView(), s.scrollTop)).join(' '), '530 1200'],
    // (Safari begins at 0.)
    ['the page', `<style>html{scroll-snap-type:y mandatory;${none}}body{margin:0}</style><div id=s style="height:300px"></div><div id=a style="height:100px;scroll-snap-align:start"></div><div style="height:3000px"></div><div id=b style="height:10px;scroll-snap-align:start"></div><div style="height:3000px"></div>`, () => [scrollY, (scrollTo(0, 2900), scrollY), (scrollBy(0, -20), scrollY)].join(' '), '300 3400 300'],
    // (Safari has no `pair` yet.)
    ['pair', field('scroll-snap-type:pair mandatory', [['a', 0, 0, 50, 50], ['b', 0, 300, 50, 50, 'scroll-snap-align:start none'], ['c', 300, 300, 50, 50]]), () => [at(), (s.scrollTo(0, 200), at())].join(' '), '0,0 0,0'],
  ];
})();

globalThis.snapAnswers = () => {
  const out = [];
  for (const [name, html, steps, expected] of globalThis.snapRows) {
    document.body.innerHTML = html;
    let said;
    try { said = String(steps()); } catch (e) { said = String(e); }
    if (said !== expected) out.push(`${name}: ${said}, not ${expected}`);
    document.body.innerHTML = '';
    document.documentElement.scrollTop;
  }
  return out.join(' | ') || 'ok';
};
