// How far a box is scrolled whose contents lie on the other side of where it begins (CSS Overflow 3 3.3; GitHub #1711, #1716). tests/html/sel667_unreachable_test.zig, which a browser runs
// as it stands.
//
// Rows of a scroller of 100 by 100 px, or with another style, what is in it, and its scrollWidth and scrollHeight.
const turned = (style, inside) => `<div style="position: absolute; left: 40px; top: 40px; width: 20px; height: 20px; ${style}">${inside}</div>`;
const at = (style, inside = '') => `<div style="position: absolute; width: 10px; height: 10px; ${style}">${inside}</div>`;
const FAR = at('left: -200px; top: -90px');
globalThis.reachRows = [
  // What reached out at the left and above is at the right and below in a box that is turned, and nowhere else.
  ['', turned('transform: rotate(180deg)', FAR)],
  ['', turned('rotate: 180deg', FAR)],
  ['', turned('transform: scale(-1)', FAR)],
  ['', turned('transform: matrix(-1, 0, 0, 1, 0, 0)', FAR)],
  ['', turned('transform: scaleY(-1)', FAR)],
  ['', turned('transform: rotate(90deg)', FAR)],
  ['', turned('transform: rotate(-90deg)', FAR)],
  ['', turned('transform: rotateY(180deg)', FAR)],
  ['', turned('transform: skewX(-60deg)', at('left: 0; top: -90px'))],
  ['', turned('transform: translate(5px, 5px) scale(2)', FAR)],
  ['', turned('transform: translate(5px, 5px)', FAR)],
  // About a corner, and with a box of no size.
  ['', turned('transform: rotate(180deg); transform-origin: 0 0', FAR)],
  ['', turned('width: 0; height: 0; transform: rotate(180deg)', FAR)],
  ['', turned('width: 0; height: 0; transform: rotate(180deg)', at('left: 50px; top: 50px'))],
  // One turned box in another: back again, and twice as far.
  ['', turned('transform: rotate(180deg)', turned('left: 0; top: 0; transform: rotate(180deg)', FAR))],
  ['', turned('transform: rotate(180deg)', turned('left: 0; top: 0; transform: rotate(180deg)', at('left: 200px; top: 90px')))],
  ['', turned('transform: rotate(180deg)', turned('left: -30px; top: 0; transform: rotate(90deg)', FAR))],
  // What it does not let out is not there.
  ['', turned('transform: rotate(180deg); overflow: hidden', FAR)],
  ['', turned('transform: rotate(180deg); overflow: clip; overflow-clip-margin: 60px', FAR)],
  ['', turned('transform: rotate(180deg); overflow-x: clip', FAR)],
  ['', turned('transform: rotate(180deg); contain: paint', FAR)],
  // In the flow, on a line, as a float, moved, and held by the turned box from further in.
  ['', turned('transform: rotate(180deg)', '<div style="margin: -90px 0 0 -200px; width: 10px; height: 10px"></div>')],
  ['', turned('transform: rotate(180deg)', '<div style="float: left; margin: -90px 0 0 -200px; width: 10px; height: 10px"></div>')],
  ['', turned('transform: rotate(180deg)', '<span style="display: inline-block; margin-left: -200px; width: 10px; height: 10px"></span>')],
  ['', turned('transform: rotate(180deg)', '<div style="position: relative; left: -200px; width: 10px; height: 10px"></div>')],
  ['', turned('transform: rotate(180deg)', '<div><div>' + FAR + '</div></div>')],
  ['', turned('transform: rotate(180deg)', '<div>' + at('position: fixed; left: -200px; top: -90px') + '</div>')],
  ['', turned('transform: rotate(180deg)', '<div style="overflow: hidden; width: 10px">' + FAR + '</div>')],
  // On a line, and in a scroller that begins at its right.
  ['', '<span style="display: inline-block; width: 20px; height: 20px; transform: rotate(180deg)">' + '<div style="margin-left: -200px; width: 10px; height: 10px"></div></span>'],
  ['direction: rtl', turned('transform: rotate(180deg)', FAR)],
  ['direction: rtl', turned('transform: rotate(180deg)', at('left: 200px; top: 90px'))],
  ['display: flex; flex-direction: column-reverse', turned('transform: rotate(180deg)', FAR)],
];
globalThis.reach = () => {
  document.body.style.margin = 0;
  const out = [];
  for (const [style, inside] of reachRows) {
    document.body.innerHTML = `<div id="s" style="position: relative; width: 100px; height: 100px; overflow: auto; scrollbar-width: none; font-size: 10px; line-height: 10px; ${style}">${inside}</div>`;
    const s = document.body.firstChild;
    out.push(s.scrollWidth + ' ' + s.scrollHeight);
  }
  document.body.innerHTML = '';
  return out.join('\n');
};
// The same of a box that is turned, and turned back, after it was asked, and beside a scroller that begins at its right.
globalThis.reachThen = () => {
  document.body.innerHTML = `<div style="position: relative; width: 100px; height: 100px; overflow: auto; scrollbar-width: none">${turned('', FAR)}</div>`;
  const s = document.body.firstChild, box = s.firstChild, out = [], say = () => out.push(s.scrollWidth + ' ' + s.scrollHeight);
  say();
  box.style.transform = 'rotate(180deg)'; say();
  box.firstChild.style.left = '-300px'; say();
  const other = document.body.appendChild(document.createElement('div'));
  other.style.cssText = 'direction: rtl; overflow: auto; width: 50px'; say();
  box.firstChild.style.top = '-60px'; say();
  other.remove(); say();
  box.style.transform = 'rotate(90deg)'; say();
  box.style.transform = ''; say();
  document.body.innerHTML = '';
  return out.join(', ');
};
// Rows of a page: the style of its root element, that of its body, what is in it, and how much further it is scrolled than the window is large.
const PAST = 'top: 5000px; width: 50px; height: 20px; ';
globalThis.pageRows = [
  ['direction: rtl', '', at(PAST + 'right: -300px')],
  ['direction: ltr', '', at(PAST + 'left: -300px')],
  ['direction: rtl', '', at(PAST + 'right: -50px')],
  ['direction: rtl', '', at(PAST + 'right: -30px')],
  ['direction: rtl', '', at(PAST + 'left: -300px')],
  ['direction: rtl', '', at(PAST + 'right: -300px', at('left: -40px; top: 0'))],
  ['', 'direction: rtl', at(PAST + 'right: -300px')],
  ['direction: rtl; margin-right: 60px', '', at(PAST + 'right: -300px')],
  ['direction: rtl; margin-right: 60px', '', at(PAST + 'right: -55px')],
  ['direction: rtl', 'position: relative', at(PAST + 'right: -300px')],
  ['direction: rtl', '', '<div style="position: relative; right: -300px; width: 50px; height: 5020px"></div>'],
  ['direction: rtl', '', turned('left: auto; right: 0; transform: scaleX(-1)', at(PAST + 'left: 200px'))],
];
globalThis.page = () => {
  const root = document.documentElement, body = document.body, out = [];
  for (const [ofRoot, ofBody, inside] of pageRows) {
    root.style.cssText = 'scrollbar-width: none; ' + ofRoot;
    body.style.cssText = 'margin: 0; ' + ofBody;
    body.innerHTML = inside;
    out.push((root.scrollWidth - root.clientWidth) + ' ' + (root.scrollHeight > root.clientHeight ? root.scrollHeight : 'none'));
  }
  root.style.cssText = body.style.cssText = body.innerHTML = '';
  return out.join('\n');
};
