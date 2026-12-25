// Small answers about style, scrolling and clips (GitHub #1405), each as Chrome 160 and Firefox 162 give it unless it says otherwise.
// (tests/html/sel667_small_answers_test.zig, which a browser runs as it stands.)
const smallAt = (html) => { const at = document.createElement('div'); document.body.prepend(at); at.innerHTML = html; return at; };
// What the browser's own style sheet says of some elements: `display`, `overflow`, `overflow-clip-margin`, `cursor`, `white-space`.
globalThis.smallStyles = () => {
  const tags = { textarea: '<textarea></textarea>', img: '<img>', canvas: '<canvas></canvas>', video: '<video></video>', audio: '<audio controls></audio>', select: '<select></select>', option: '<select><option></option></select>', label: '<label></label>', 'in a label': '<label><b></b></label>', 'a field in a label': '<label><input></label>', file: '<input type=file>', marquee: '<marquee></marquee>' };
  return Object.entries(tags).map(([name, html]) => { const at = smallAt(html); let e = at.firstChild; if (name === 'option' || name.includes('label') && e.firstChild) e = e.firstChild; const c = getComputedStyle(e); const said = `${name}: ${c.display} ${c.overflow} ${c.overflowClipMargin} ${c.cursor} ${c.whiteSpace}`; at.remove(); return said; }).join('\n');
};
// Where scrollIntoView() takes a scroller 100 px wide and high to, for a box as wide as that, a narrower and a wider one, from `scrollLeft` and 0. The box is 200 px down.
globalThis.smallScrolls = () => {
  const said = [];
  for (const [name, size, x, from] of [['as wide', 100, 200, 0], ['as wide, a part in view', 100, 50, 0], ['as wide, before', 100, 50, 300], ['as wide, in view', 100, 50, 50], ['narrower', 90, 200, 0], ['wider', 110, 200, 0], ['wider, around it', 300, 0, 50]]) {
    const at = smallAt(`<div style="position: relative; width: 100px; height: 100px; overflow: hidden"><div style="width: 1000px; height: 1000px"></div><p style="position: absolute; margin: 0; left: ${x}px; top: 200px; width: ${size}px; height: ${size}px"></p></div>`);
    const o = at.firstChild, p = o.lastChild, line = [];
    for (const how of [undefined, { block: 'nearest', inline: 'nearest' }, { block: 'end', inline: 'end' }]) { o.scrollLeft = from; o.scrollTop = 0; p.scrollIntoView(how); line.push(`${o.scrollLeft} ${o.scrollTop}`); }
    // (Chrome and Safari have it, Firefox has not.)
    if (p.scrollIntoViewIfNeeded) for (const center of [undefined, true, false]) { o.scrollLeft = from; o.scrollTop = 0; p.scrollIntoViewIfNeeded(center); line.push(`${o.scrollLeft} ${o.scrollTop}`); }
    said.push(`${name}: ${line.join(', ')}`); at.remove();
  }
  return said.join('\n');
};
// `innerText` of what is skipped, and in what is not there.
globalThis.smallTexts = () => {
  const at = smallAt('<div id=a style="content-visibility: hidden">x<p id=b>y <i id=c>z</i></p></div><div id=d style="display: none">z<p id=e>w</p></div><p id=f>before <span style="content-visibility: hidden; display: inline-block">in</span> after</p>');
  const said = ['a', 'b', 'c', 'd', 'e', 'f'].map((i) => { const e = at.querySelector('#' + i); return `${i} ${JSON.stringify(e.innerText)} ${JSON.stringify(e.outerText)} ${JSON.stringify(e.textContent.length)}`; }).join(', ');
  at.remove(); return said;
};
// A box of 10lh beside ten lines, where the line's height is the font's.
globalThis.smallLines = () => ['font: 20px serif', 'font: 16px monospace', 'font: 13.3333px Arial', 'font: 40px sans-serif', 'font: 20px/1.5 serif', 'font: 20px/30px serif', 'font: 0px serif'].map((css) => {
  const at = smallAt(`<div style="${css}; width: 10lh"><i style="display: block; width: 1lh"></i>X<br>X<br>X<br>X<br>X<br>X<br>X<br>X<br>X<br>X</div>`), e = at.firstChild, off = e.offsetWidth - e.offsetHeight, one = e.offsetWidth - 10 * e.firstChild.offsetWidth;
  at.remove(); return `${css}: ${off} ${Math.abs(one) <= 5 ? 'one' : one}`;
}).join('\n');
// On the root: its own line's height for a width, and the initial font's for the font's size and the line's height themselves.
globalThis.smallRootLines = () => {
  const root = document.documentElement, p = document.createElement('p'); p.style.cssText = 'position: absolute; margin: 0'; p.textContent = 'x'; document.body.append(p);
  const high = () => parseFloat(getComputedStyle(p).height), size = () => parseFloat(getComputedStyle(root).fontSize), said = [];
  root.style.cssText = 'font-size: initial; line-height: initial'; const first = high();
  for (const unit of ['1lh', '1rlh', '2lh', '2rlh']) {
    root.style.cssText = `font-size: 142px; line-height: ${unit}`; said.push(`${unit} ${high() - parseFloat(unit) * first}`);
    root.style.cssText = `font-size: ${unit}; line-height: 142px`; said.push(size() - parseFloat(unit) * first);
  }
  root.style.cssText = 'font: 30px serif'; p.style.width = '10rlh'; const ten = p.offsetWidth, one = high(); p.style.fontSize = '10px'; said.push(`rlh ${ten - 10 * one}, ${p.offsetWidth - ten}`);
  root.style.cssText = ''; p.remove(); return said.join(', ');
};
// The screen of a window whose frame has gone.
globalThis.smallScreen = () => { const f = document.createElement('iframe'); document.body.append(f); const w = f.contentWindow, s = w.screen, before = s.width > 0 && s.availHeight > 0; f.remove(); return `${before}; ${['width', 'height', 'availWidth', 'availHeight', 'availTop', 'availLeft', 'colorDepth', 'pixelDepth'].map((k) => `${k} ${s[k]}`).join(', ')}; ${w.screen === s}`; };
// The used `transform-origin`, `transform` and `perspective-origin` of what is in a drawing, by the reference box of each `transform-box`. (Firefox 162's; Chrome 160 has no reference box for
// a perspective there, and says 0px 0px.)
globalThis.smallTransforms = () => {
  const said = [];
  for (const box of ['view-box', 'fill-box', 'stroke-box', 'content-box', 'border-box']) for (const [name, html] of [
    ['rect', '<svg width=300 height=150><rect id=t x=10 y=20 width=100 height=60 stroke=black stroke-width=10 /></svg>'],
    ['viewBox', '<svg width=300 height=150 viewBox="0 0 50 50"><rect id=t x=10 y=20 width=20 height=10 stroke=black stroke-width=2 /></svg>'],
    ['inner svg', '<svg width=300 height=150><svg width=80 height=40><rect id=t x=10 y=20 width=20 height=10 /></svg></svg>'],
    ['g', '<svg width=300 height=150><g id=t><rect x=10 y=20 width=100 height=60 /></g></svg>'],
    ['empty g', '<svg width=300 height=150><g id=t></g></svg>'],
    ['in defs', '<svg width=300 height=150><defs><rect id=t width=20 height=10 /></defs></svg>'],
    ['foreignObject', '<svg width=300 height=150><foreignObject id=t x=5 y=6 width=40 height=20 style="padding: 5px"></foreignObject></svg>'],
  ]) {
    const at = smallAt(html), t = at.querySelector('#t'), c = getComputedStyle(t); t.style.transformBox = box; const own = c.transformOrigin; t.style.transform = 'translate(50%, 50%) rotate(0deg)'; const m = c.transform; t.style.transformOrigin = '50% 25%'; t.style.perspectiveOrigin = '50% 25%';
    said.push(`${box} ${name}: ${own}; ${m.replace('matrix(1, 0, 0, 1, ', '(')}; ${c.transformOrigin}; ${c.perspectiveOrigin}`); at.remove();
  }
  return said.join('\n');
};
// The points of a box 200 px wide and high, 25 px apart, that a clipPath leaves whose own clip is another one, in units of the box or of the page.
globalThis.smallClips = () => [['objectBoundingBox', 'objectBoundingBox'], ['userSpaceOnUse', 'objectBoundingBox'], ['objectBoundingBox', 'userSpaceOnUse'], ['userSpaceOnUse', 'userSpaceOnUse']].map(([outer, inner]) => {
  const unit = (kind, box, page) => (kind === 'objectBoundingBox' ? box : page);
  const at = smallAt(`<div style="position: absolute; left: 0; top: 0; width: 200px; height: 200px; clip-path: url(#smallOuter)"></div><svg height=0><clipPath id=smallInner clipPathUnits=${inner}><circle ${unit(inner, 'cx=0.25 cy=0.25 r=0.25', 'cx=50 cy=50 r=50')} /></clipPath><clipPath id=smallOuter clipPathUnits=${outer} clip-path="url(#smallInner)"><rect ${unit(outer, 'width=0.5 height=0.5', 'width=100 height=100')} /></clipPath></svg>`);
  let rows = ''; for (let y = 12; y < 200; y += 25) { for (let x = 12; x < 200; x += 25) rows += document.elementFromPoint(x, y) === at.firstChild ? '#' : '.'; rows += '/'; } at.remove(); return `${outer} ${inner}: ${rows}`;
}).join('\n');
