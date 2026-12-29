// How large a grid is that size containment sizes as if nothing were in it (CSS Contain 2 3.2, CSS Grid 2 7.1; GitHub #1488): as the tracks are that it has all the same.
// tests/html/sel667_empty_grid_test.zig, which a browser runs as it stands.
//
// Rows of the style of a grid container in a flex container of 500 by 300 px, whose three items are 77 by 33 px each, and how wide and how high it is with `contain: size`, and with
// `contain: inline-size`, where its rows go by the items.
const tracks = (list, more = '') => `grid-template-columns: ${list}; grid-template-rows: ${list}; ${more}`;
const AREAS = 'grid-template-areas: "a b" "c d"; ';
globalThis.gridRows = [
  tracks('50px 1fr'), tracks('50px 50px'), tracks('10% 50px'), tracks('minmax(20px, 1fr) minmax(30px, 2fr)'), tracks('minmax(20px, .2fr) minmax(30px, .3fr)'), tracks('minmax(auto, 50px)'),
  tracks('minmax(20px, auto)'), tracks('fit-content(50px)'), tracks('minmax(20px, 60px)'), tracks('repeat(3, 20px)'), tracks('repeat(auto-fill, 50px)'), tracks('repeat(auto-fit, 50px)'),
  tracks('20px repeat(auto-fill, 50px 10px)'), tracks('auto'), tracks('[a] 40px [b] 20px'),
  tracks('20px 1fr 20px', 'gap: 10%'), tracks('20px 40px', 'gap: 10px'), tracks('repeat(auto-fill, 50px)', 'gap: 10%'), tracks('repeat(auto-fit, 50px)', 'gap: 10%'),
  tracks('repeat(auto-fill, 50px)', 'max-width: 170px; max-height: 170px'), tracks('repeat(auto-fill, 50px)', 'min-width: 170px; min-height: 170px'),
  tracks('repeat(auto-fit, 50px)', 'min-width: 170px; min-height: 170px'), tracks('repeat(auto-fill, 50px)', 'padding: 5px; border: 1px solid'), tracks('20px 1fr 20px', 'width: 200px'),
  tracks('repeat(auto-fill, 50px)', 'height: 200px'), tracks('repeat(auto-fill, 50px)', 'contain-intrinsic-size: 12px 13px'),
  AREAS, AREAS + 'grid-auto-columns: 15px; grid-auto-rows: 16px', AREAS + 'gap: 3px', AREAS + 'grid-auto-columns: 15px; grid-auto-rows: 16px; grid-template-columns: 9px; grid-template-rows: 8px 1fr; gap: 3px',
  'grid-template: 20px 30px / minmax(20px, 60px) 5px; width: min-content', 'grid-template: 20px 30px / minmax(20px, 60px) 5px; width: max-content',
  tracks('minmax(20px, 60px) 5px', 'width: fit-content; height: fit-content'), tracks('minmax(20px, 60px) 5px', 'height: min-content'),
  'grid-template: 20px 30px / 20px 30px; justify-content: space-between; align-content: end; min-width: 100px; min-height: 90px',
];
const size = (e) => e.offsetWidth + 'x' + e.offsetHeight;
const ITEMS = '<p style="margin: 0; width: 77px; height: 33px"></p>'.repeat(3);
globalThis.emptyGrids = () => {
  const out = [];
  for (const row of gridRows) {
    const own = [];
    for (const contain of ['size', 'inline-size']) {
      document.body.innerHTML = `<div style="display: flex; align-items: start; width: 500px; height: 300px"><div>${ITEMS}</div></div>`;
      const grid = document.body.firstChild.firstChild;
      grid.style.cssText = `display: grid; contain: ${contain}; ${row}`;
      own.push(size(grid));
    }
    out.push(own.join(' '));
  }
  document.body.innerHTML = '';
  return out.join('\n');
};
// The same grid in other places: what it is in, its own style, and whether the box is that large.
const GRID = 'display: grid; contain: size; grid-template: 40px 1fr / 50px 1fr; gap: 4px; ';
globalThis.places = () => {
  const out = [];
  for (const [around, style] of [['', 'float: left'], ['', 'display: inline-grid'], ['', 'position: absolute'], ['', ''], ['', 'float: left; writing-mode: vertical-rl'],
    ['', 'float: left; writing-mode: vertical-rl; contain: inline-size'], ['display: grid; grid-template-columns: auto auto; justify-content: start', ''],
    ['display: flex; flex-direction: column; align-items: start', ''], ['display: table-cell', ''], ['width: min-content', ''], ['', 'float: left; overflow: auto; scrollbar-width: none']]) {
    document.body.innerHTML = `<div style="width: 500px"><div style="${around}"><div style="${GRID + style}">${ITEMS}</div></div></div>`;
    const around_it = document.body.firstChild.firstChild;
    out.push(size(around_it.firstChild) + (around ? ' in ' + size(around_it) : ''));
  }
  const grid = document.body.firstChild.firstChild.firstChild;
  out.push(grid.scrollWidth + 'x' + grid.scrollHeight);
  const then = [];
  for (const [name, value] of [['gridTemplateRows', '50px 60px'], ['contain', 'none'], ['contain', 'size'], ['gridTemplateRows', 'none'], ['gridAutoRows', '7px'], ['gridTemplateAreas', '"a" "b"']]) {
    grid.style[name] = value;
    then.push(grid.offsetHeight);
  }
  document.body.innerHTML = '';
  return out.join('\n') + '\n' + then.join(' ');
};
