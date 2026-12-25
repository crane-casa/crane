// What lies wholly before the place where a scroll container begins can be scrolled to by nobody, and counts for nothing in how far the container scrolls
// the other way (CSS Overflow 3 3.3: "border boxes ... positioned not wholly in the unreachable scrollable overflow region"; GitHub #513). A row is the style
// of a box of 100 by 100 px that scrolls, what is in it, and its scrollWidth and scrollHeight; one with `page` is of a page of 300 by 200 px, and its html
// element's. (tests/html/sel667_before_test.zig.)
//
// Chrome 160 has all of these, and Firefox 162 but for the rows with an F: it counts such a box as any other, unless it clips what is in it.
const at = (css, inner = '') => `<div style="width: 100px; height: 100px; ${css}">${inner}</div>`, A = 'position: absolute; ';
globalThis.beforeRows = [
  ['F', '', at(A + 'left: 300px; top: -300px'), '100 100'],
  ['F', '', at(A + 'left: -300px; top: 300px'), '100 100'],
  ['', '', at(A + 'left: 300px; top: -50px'), '400 100'],
  ['F', '', at(A + 'left: 300px; top: -100px'), '100 100'],
  ['', '', at(A + 'left: 300px; top: -99px'), '400 100'],
  ['F', '', at(A + 'left: -100px; top: 300px'), '100 100'],
  ['F', '', at('transform: translate(300px, -300px)'), '100 100'],
  ['F', '', at('transform: translate(-300px, 300px)'), '100 100'],
  ['F', '', at('position: relative; left: 300px; top: -300px'), '100 100'],
  ['F', '', at('position: relative; left: -300px; top: 300px'), '100 100'],
  ['', '', at('margin-top: -100px; width: 300px'), '300 100'],
  ['', '', at('margin-top: -90px; width: 300px'), '300 100'],
  ['', '', at('float: left; margin: -300px 0 0 300px'), '400 100'],
  ['', '', at('margin-left: -300px; height: 500px'), '100 500'],
  ['', 'white-space: nowrap; font: 10px/20px Ahem', '<span style="position: relative; top: -60px">XXXXXXXXXXXXXXXXXXXX</span>', '200 100'],
  ['', 'white-space: nowrap; font: 10px/20px Ahem', '<i style="display: inline-block; margin-top: -60px; width: 300px; height: 20px; vertical-align: top"></i>', '300 100'],
  // By what is in it too, whatever is around that one.
  ['F', '', at('width: 50px; height: 50px', at(A + 'left: 300px; top: -300px')), '100 100'],
  ['', '', at('position: relative; width: 50px; height: 50px', at(A + 'left: 300px; top: -300px')), '400 100'],
  ['F', '', at(A + 'left: 0; top: -300px; width: 50px; height: 50px', at(A + 'left: 300px; top: 0')), '100 100'],
  ['', '', at(A + 'left: 0; top: -300px; width: 50px; height: 50px', at(A + 'left: 300px; top: 300px')), '400 100'],
  ['', '', at(A + 'left: 0; top: -300px; width: 50px; height: 50px; overflow: hidden', at(A + 'left: 300px; top: 300px')), '100 100'],
  ['F', '', at(A + 'left: 0; top: -300px', at('width: 500px; height: 100px')), '100 100'],
  // From the edge of its padding.
  ['F', 'padding: 10px', at(A + 'left: 300px; top: -10px; height: 10px'), '120 120'],
  ['', 'padding: 10px', at(A + 'left: 300px; top: -5px; height: 10px'), '400 120'],
  ['F', 'border: 5px solid', at(A + 'left: 300px; top: -5px; height: 5px'), '100 100'],
  ['', 'padding: 10px', at('margin: -20px 0 0; width: 300px; height: 10px'), '320 120'],
  // One that is scrolled to the left or up begins at the other side.
  ['F', 'direction: rtl', at(A + 'right: 300px; top: -300px'), '100 100'],
  ['F', 'direction: rtl', at(A + 'right: -300px; top: 300px'), '100 100'],
  ['', 'direction: rtl', at(A + 'right: 300px; top: 300px'), '400 400'],
  ['F', 'direction: rtl', at(A + 'right: -100px; top: 300px'), '100 100'],
  ['', 'display: flex; flex-direction: column-reverse', at(A + 'left: 300px; top: -300px'), '400 400'],
  ['F', 'display: flex; flex-direction: column-reverse', at(A + 'left: 300px; top: 300px'), '100 100'],
  ['F', 'display: flex; flex-direction: row-reverse', at(A + 'left: -300px; top: -300px'), '100 100'],
  // Of a page.
  ['F', 'page', at(A + 'top: -999px; width: 900px'), '300 200'],
  ['F', 'page', at(A + 'left: -999px; height: 900px'), '300 200'],
  ['', 'page', at(A + 'top: -50px; width: 900px'), '900 200'],
  ['', 'page', at('position: relative; top: -300px; width: 900px'), '900 200'],
  ['', 'page', at('transform: translateY(-300px); width: 900px'), '900 200'],
  ['F', 'page', at('width: 50px; height: 50px', at(A + 'top: -999px; width: 900px')), '300 200'],
  ['F', 'page', '<style>html { direction: rtl }</style>' + at(A + 'top: -999px; left: -900px'), '300 200'],
  ['', 'page', '<style>html { direction: rtl }</style>' + at(A + 'top: 10px; left: -900px'), '1200 200'],
];
const beforeOf = ([, css, content]) => {
  if (css !== 'page') {
    const box = document.createElement('div'); box.style.cssText = `position: relative; width: 100px; height: 100px; overflow: scroll; scrollbar-width: none; ${css}`; box.innerHTML = content; document.body.append(box);
    const found = `${box.scrollWidth} ${box.scrollHeight}`; box.remove(); return found;
  }
  const frame = document.createElement('iframe'); frame.style.cssText = 'border: 0; width: 300px; height: 200px'; document.body.append(frame);
  const there = frame.contentDocument; there.open(); there.write('<!doctype html><style>body { margin: 0 } html { scrollbar-width: none }</style>' + content); there.close();
  const found = `${there.documentElement.scrollWidth} ${there.documentElement.scrollHeight}`; frame.remove(); return found;
};
globalThis.before = (rows = beforeRows) => rows.map((row) => [beforeOf(row), row]).filter(([found, row]) => found !== row[3]).map(([found, row]) => `{${row[1]}} ${row[2]}: ${found} for ${row[3]}`).join('\n') || 'ok';
