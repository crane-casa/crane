// What getComputedStyle() says of the tracks of a grid container: a row is the style of a grid in a box 400px wide, what is in it, and the resolved
// values of its grid-template-columns and grid-template-rows (CSS Grid 2 7.2.6). B is an item of 30 by 10 px. (tests/html/flex512_grid_tracks_test.zig.
// Firefox 162's answers; Chrome 160's are the same, in 64ths of a pixel.)
const B = '<b></b>';
globalThis.trackRows = [
  ['grid-template-columns: 1fr 1fr 1fr', B.repeat(4), '133.333px 133.333px 133.333px', '10px 10px'],
  ['grid-template-columns: repeat(auto-fill, minmax(90px, 1fr)); gap: 10px', B.repeat(5), '92.5px 92.5px 92.5px 92.5px', '10px 10px'],
  ['grid-template-columns: repeat(auto-fit, 100px)', B.repeat(2), '100px 100px 0px 0px', '10px'],
  ['grid-template-columns: repeat(auto-fit, minmax(90px, 1fr)); gap: 10px', B.repeat(2), '195px 195px 0px 0px', '10px'],
  ['', B.repeat(2), '400px', '10px 10px'],
  ['grid-auto-flow: column', B.repeat(3), '133.333px 133.333px 133.333px', '10px'],
  ['grid-template-columns: [full-start] 10px [main-start] 1fr [main-end] 10px [full-end]', B, '[full-start] 10px [main-start] 380px [main-end] 10px [full-end]', '10px'],
  ['grid-template-columns: repeat(2, [a] 20px [b])', B, '[a] 20px [b a] 20px [b]', '10px'],
  ['grid-template-columns: [x] repeat(2, [a] 20px [b]) [y z]', B, '[x a] 20px [b a] 20px [b y z]', '10px'],
  ['grid-template-areas: "a b" "a c"', B, '215px 185px', '10px 0px'],
  ['grid-template-areas: "a b"; grid-template-columns: 50px', B, '50px 350px', '10px'],
  ['grid-template-columns: 50px [a]', '<b style="grid-column: auto / 1"></b>', '350px 50px [a]', '10px'],
  ['grid-template-columns: 50px [a]', '<b style="grid-column: 3"></b>', '50px [a] 160px 190px', '10px'],
  ['', '', 'none', 'none'],
  ['grid-template-columns: 1fr 2fr', '', '133.333px 266.667px', 'none'],
  ['grid-template-columns: 1fr 2fr; grid-template-rows: 20px', '', '133.333px 266.667px', '20px'],
  ['display: inline-grid; grid-template-columns: auto auto; column-gap: 4px', B.repeat(3), '30px 30px', '10px 10px'],
  ['grid-template-columns: 20% calc(10% + 5px)', B, '80px 45px', '10px'],
  ['grid-template-columns: 1fr 1fr; box-sizing: border-box; padding: 10px; border: 5px solid', B, '185px 185px', '10px'],
  ['grid-template-rows: 0fr', '<b style="min-height: 0; overflow: hidden; height: auto">x</b>', '400px', '0px'],
  ['grid-template-rows: 1fr', '<b style="min-height: 0; overflow: hidden; height: auto">x</b>', '400px', '10px'],
  ['grid-template-columns: fit-content(50px) auto min-content', B.repeat(3), '30px 340px 30px', '10px'],
  ['grid-template-columns: [a] 1em repeat(auto-fit, [c] 2em [b] 3em) 4em [d]; width: 120px', B, '[a] 10px [c] 0px [b] 0px 40px [d]', '10px'],
  ['grid-template-columns: auto auto; justify-content: space-between', B.repeat(2), '30px 30px', '10px'],
  ['grid-template-columns: 10px 20px; direction: rtl', B.repeat(2), '10px 20px', '10px'],
  ['grid-template-rows: 10px 1fr; height: 100px; row-gap: 10px', B.repeat(3), '400px', '10px 60px 10px'],
  ['grid-template-rows: repeat(auto-fill, 20px); height: 70px; grid-auto-flow: column', B.repeat(4), '200px 200px', '20px 20px 20px'],
  ['display: block; grid-template-columns: repeat(2, 1fr)', B, 'repeat(2, 1fr)', 'none'],
  ['display: none; grid-template-columns: repeat(2, 1fr)', B, 'repeat(2, 1fr)', 'none'],
  ['display: flex; grid-template-columns: [a] 10px', B, '[a] 10px', 'none'],
  ['grid-template-columns: minmax(0, 1fr) minmax(100px, 2fr)', B, '133.333px 266.667px', '10px'],
  ['grid-template-columns: none; grid-auto-columns: 40px', '<b style="grid-column: 3"></b>', '40px 40px 40px', '10px'],
  ['grid-template-columns: repeat(3, 33.3px)', B, '33.3px 33.3px 33.3px', '10px'],
];
globalThis.tracks = (rows = trackRows) => {
  const off = [], box = document.createElement('div'); document.body.append(box); box.className = 'tracks';
  document.head.insertAdjacentHTML('beforeend', '<style>.tracks { width: 400px; font: 10px/1 monospace } .tracks b { display: block; width: 30px; height: 10px }</style>');
  const same = (a, b) => { const p = a.split(' '), q = b.split(' '); return p.length === q.length && p.every((s, i) => s === q[i] || (s.endsWith('px') && Math.abs(parseFloat(s) - parseFloat(q[i])) <= 0.03)); };
  for (const [style, content, columns, down] of rows) {
    box.innerHTML = '<div></div>'; const grid = box.firstChild; grid.style.cssText = 'display: grid; ' + style; grid.innerHTML = content;
    const s = getComputedStyle(grid), found = [s.gridTemplateColumns, s.gridTemplateRows];
    if (!same(found[0], columns) || !same(found[1], down)) off.push(`{${style}} ${content}: ${found.join(' | ')} for ${columns} | ${down}`);
  }
  box.remove(); return off.length ? off.join('\n') : 'ok';
};
// How pages count the columns that there are, after each change of the grid's own width, its items or its template.
globalThis.counted = () => {
  const grid = document.createElement('div'); document.body.append(grid); grid.style.cssText = 'display: grid; grid-template-columns: repeat(auto-fill, minmax(100px, 1fr)); width: 350px';
  const count = () => getComputedStyle(grid).gridTemplateColumns.split(' ').length, found = [count()];
  grid.style.width = '520px'; found.push(count());
  grid.append(document.createElement('p')); grid.firstChild.style.gridColumn = '7'; found.push(count());
  grid.style.gridTemplateColumns = '1fr 1fr'; found.push(count());
  grid.firstChild.remove(); found.push(count());
  // The shorthand says what the longhands were computed to, and so what a page may set again.
  found.push(getComputedStyle(grid).gridTemplate);
  grid.style.display = 'flex'; found.push(getComputedStyle(grid).gridTemplateColumns);
  grid.remove(); return found.join(' | ');
};
