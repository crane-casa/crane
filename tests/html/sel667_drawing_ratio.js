// How large a drawing is whose file says one of its two sizes, or none, where the style says a ratio, a zoom, or part of it (CSS 2 10.3.2 and 10.6.2, CSS Images 3 5.1,
// SVG 2 8.8; GitHub #1450): "an object may have" a natural width, a natural height and a natural ratio, any of them or none.
// (tests/html/sel667_drawing_ratio_test.zig, which a browser runs as it stands.)
//
// Chrome 160, Firefox 162 and Safari 27.3 have all of these, but that a zoom leaves the default size of 300 by 150 px as it is in Firefox.
const DRAWINGS = {
  'high with a ratio': 'height="50" viewBox="0 0 200 100"', both: 'height="50" width="80"', high: 'height="50"', none: '', ratio: 'viewBox="0 0 200 100"',
};
// [the element, its drawing, [its style, how large it is in each place]]
globalThis.drawingRatios = [
  ['img', 'high with a ratio', [
    ['aspect-ratio: 3', 'block 150x50, float 150x50, flex 150x50, flex stretch 270x90, column 150x50, grid 150x50, grid stretch 150x50, inline 150x50, abs 150x50'],
    ['aspect-ratio: auto 3', 'block 100x50, float 100x50'],
    ['aspect-ratio: 3; max-width: 60px', 'block 60x20, float 60x20'],
    ['aspect-ratio: 3; max-height: 20px', 'block 60x20, float 60x20'],
    ['aspect-ratio: 3; min-width: 400px', 'block 400x133.3, float 400x133.3'],
    ['aspect-ratio: 3; min-height: 80px', 'block 240x80, float 240x80'],
    ['aspect-ratio: 3; padding: 0 10px; box-sizing: border-box', 'block 150x50, float 150x50'],
    ['aspect-ratio: 3; padding: 0 10px', 'block 170x50, float 170x50'],
    ['zoom: 2', 'block 200x100, float 200x100'],
    ['zoom: 2; aspect-ratio: 3', 'block 300x100, float 300x100'],
    ['aspect-ratio: 3; height: 30px', 'block 90x30, float 90x30'],
    ['aspect-ratio: 3; width: 30px', 'block 30x10, float 30x10'],
    ['contain: size', 'block 0x0, float 0x0'],
    ['aspect-ratio: 3; contain: size', 'block 0x0, float 0x0'],
    ['aspect-ratio: 3; max-width: 100%', 'block 150x50'],
    ['aspect-ratio: 3; height: min-content', 'block 150x50, float 150x50'],
    ['object-view-box: inset(10%)', 'block 100x50, float 100x50'],
    ['', 'block 100x50, float 100x50, flex 100x50, flex stretch 180x90, column 100x50, grid 100x50, grid stretch 100x50, inline 100x50, abs 100x50'],
  ]],
  ['img', 'both', [
    ['aspect-ratio: auto 3', 'block 80x50, float 80x50'],
    ['aspect-ratio: 3; max-width: 60px', 'block 60x20, float 60x20'],
    ['aspect-ratio: 3; max-height: 20px', 'block 60x20, float 60x20'],
    ['aspect-ratio: 3; min-width: 400px', 'block 400x133.3, float 400x133.3'],
    ['aspect-ratio: 3; min-height: 80px', 'block 240x80, float 240x80'],
    ['zoom: 2', 'block 160x100, float 160x100'],
    ['aspect-ratio: 3; height: 30px', 'block 90x30, float 90x30'],
    ['aspect-ratio: 3; width: 30px', 'block 30x10, float 30x10'],
    ['contain: size', 'block 0x0, float 0x0'],
    ['aspect-ratio: 3; contain: size', 'block 0x0, float 0x0'],
    ['aspect-ratio: 3; max-width: 100%', 'float 80x26.7'],
    ['aspect-ratio: 3; width: min-content', 'block 80x26.7, float 80x26.7'],
    ['aspect-ratio: 3; width: max-content', 'block 80x26.7, float 80x26.7'],
    ['aspect-ratio: 3; width: fit-content', 'block 80x26.7, float 80x26.7'],
    ['', 'block 80x50, float 80x50, flex 80x50, flex stretch 144x90, column 80x50, grid 80x50, grid stretch 80x50, inline 80x50, abs 80x50'],
    ['aspect-ratio: 3', 'flex 80x26.7, flex stretch 270x90'],
  ]],
  ['img', 'high', [
    ['aspect-ratio: 3', 'block 150x50, float 150x50, flex 150x50, flex stretch 270x90, column 150x50, grid 150x50, grid stretch 150x50, inline 150x50, abs 150x50'],
    ['aspect-ratio: auto 3', 'block 150x50, float 150x50'],
    ['aspect-ratio: 3; max-width: 60px', 'block 60x20, float 60x20'],
    ['aspect-ratio: 3; max-height: 20px', 'block 60x20, float 60x20'],
    ['aspect-ratio: 3; min-width: 400px', 'block 400x133.3, float 400x133.3'],
    ['aspect-ratio: 3; min-height: 80px', 'block 240x80, float 240x80'],
    ['aspect-ratio: 3; padding: 0 10px; box-sizing: border-box', 'block 150x50, float 150x50'],
    ['aspect-ratio: 3; padding: 0 10px', 'block 170x50, float 170x50'],
    ['zoom: 2', 'block 600x100, float 600x100'],
    ['zoom: 2; aspect-ratio: 3', 'block 300x100, float 300x100'],
    ['aspect-ratio: 3; height: 30px', 'block 90x30, float 90x30'],
    ['aspect-ratio: 3; width: 30px', 'block 30x10, float 30x10'],
    ['contain: size', 'block 0x0, float 0x0'],
    ['aspect-ratio: 3; contain: size', 'block 0x0, float 0x0'],
    ['aspect-ratio: 3; max-width: 100%', 'block 150x50'],
    ['aspect-ratio: 3; height: min-content', 'block 150x50, float 150x50'],
    ['object-view-box: inset(10%)', 'block 300x50, float 300x50'],
    ['', 'block 300x50, float 300x50, flex 300x50, flex stretch 300x90, column 300x50, grid 300x50, grid stretch 300x50, inline 300x50, abs 300x50'],
  ]],
  ['img', 'none', [
    ['aspect-ratio: 3', 'block 500x166.7, float 0x0, flex 500x166.7, flex stretch 270x90, column 500x166.7, grid 500x166.7, grid stretch 500x166.7, inline 500x166.7, abs 500x166.7'],
    ['aspect-ratio: auto 3', 'block 500x166.7, float 0x0'],
    ['aspect-ratio: 3; max-width: 60px', 'block 60x20, float 0x0'],
    ['aspect-ratio: 3; max-height: 20px', 'block 60x20, float 0x0'],
    ['aspect-ratio: 3; min-width: 400px', 'block 500x166.7, float 400x133.3'],
    ['aspect-ratio: 3; min-height: 80px', 'block 500x166.7, float 240x80'],
    ['aspect-ratio: 3; padding: 0 10px; box-sizing: border-box', 'block 500x166.7, float 20x6.7'],
    ['aspect-ratio: 3; padding: 0 10px', 'block 500x160, float 20x0'],
    ['zoom: 2', 'block 600x300, float 600x300'],
    ['zoom: 2; aspect-ratio: 3', 'block 500x166.7, float 0x0'],
    ['aspect-ratio: 3; height: 30px', 'block 90x30, float 90x30'],
    ['aspect-ratio: 3; width: 30px', 'block 30x10, float 30x10'],
    ['contain: size', 'block 0x0, float 0x0'],
    ['aspect-ratio: 3; contain: size', 'block 0x0, float 0x0'],
    ['aspect-ratio: 3; max-width: 100%', 'block 500x166.7, float 0x0'],
    ['aspect-ratio: 3; height: min-content', 'block 500x166.7, float 0x0'],
    ['object-view-box: inset(10%)', 'block 300x150, float 300x150'],
    ['', 'block 300x150, float 300x150, flex 300x150, flex stretch 300x90, column 300x150, grid 300x150, grid stretch 300x150, inline 300x150, abs 300x150'],
  ]],
  ['img', 'ratio', [
    ['aspect-ratio: 3', 'block 500x166.7, float 0x0, flex 500x166.7, flex stretch 270x90, column 500x166.7, grid 500x166.7, grid stretch 500x166.7, inline 500x166.7, abs 500x166.7'],
    ['aspect-ratio: auto 3', 'block 500x250, float 0x0'],
    ['aspect-ratio: 3; max-width: 60px', 'block 60x20, float 0x0'],
    ['aspect-ratio: 3; max-height: 20px', 'block 60x20, float 0x0'],
    ['aspect-ratio: 3; min-width: 400px', 'block 500x166.7, float 400x133.3'],
    ['aspect-ratio: 3; min-height: 80px', 'block 500x166.7, float 240x80'],
    ['aspect-ratio: 3; padding: 0 10px; box-sizing: border-box', 'block 500x166.7, float 20x6.7'],
    ['aspect-ratio: 3; padding: 0 10px', 'block 500x160, float 20x0'],
    ['zoom: 2', 'block 500x250, float 0x0'],
    ['zoom: 2; aspect-ratio: 3', 'block 500x166.7, float 0x0'],
    ['aspect-ratio: 3; height: 30px', 'block 90x30, float 90x30'],
    ['aspect-ratio: 3; width: 30px', 'block 30x10, float 30x10'],
    ['contain: size', 'block 0x0, float 0x0'],
    ['aspect-ratio: 3; contain: size', 'block 0x0, float 0x0'],
    ['aspect-ratio: 3; max-width: 100%', 'block 500x166.7, float 0x0'],
    ['aspect-ratio: 3; height: min-content', 'block 500x166.7, float 0x0'],
    ['object-view-box: inset(10%)', 'block 500x250, float 0x0'],
    ['', 'block 500x250, float 0x0, flex 500x250, flex stretch 180x90, column 500x250, grid 500x250, grid stretch 500x250, inline 500x250, abs 500x250'],
  ]],
  ['object', 'high with a ratio', [
    ['', 'block 100x50, float 100x50'],
    ['aspect-ratio: 3', 'block 150x50, float 150x50'],
    ['aspect-ratio: auto 3', 'block 100x50, float 100x50'],
  ]],
  ['object', 'both', [
    ['', 'block 80x50, float 80x50'],
    ['aspect-ratio: auto 3', 'block 80x50, float 80x50'],
  ]],
  ['object', 'high', [
    ['', 'block 300x50, float 300x50'],
    ['aspect-ratio: 3', 'block 150x50, float 150x50'],
    ['aspect-ratio: auto 3', 'block 150x50, float 150x50'],
  ]],
  ['object', 'none', [
    ['', 'block 300x150, float 300x150'],
    ['aspect-ratio: 3', 'block 500x166.7, float 0x0'],
    ['aspect-ratio: auto 3', 'block 500x166.7, float 0x0'],
  ]],
  ['object', 'ratio', [
    ['', 'block 500x250, float 0x0'],
    ['aspect-ratio: 3', 'block 500x166.7, float 0x0'],
    ['aspect-ratio: auto 3', 'block 500x250, float 0x0'],
  ]],
  ['embed', 'high with a ratio', [
    ['', 'block 100x50, float 100x50'],
    ['aspect-ratio: 3', 'block 150x50, float 150x50'],
    ['aspect-ratio: auto 3', 'block 100x50, float 100x50'],
  ]],
  ['embed', 'both', [
    ['', 'block 80x50, float 80x50'],
    ['aspect-ratio: auto 3', 'block 80x50, float 80x50'],
  ]],
  ['embed', 'high', [
    ['', 'block 300x50, float 300x50'],
    ['aspect-ratio: 3', 'block 150x50, float 150x50'],
    ['aspect-ratio: auto 3', 'block 150x50, float 150x50'],
  ]],
  ['embed', 'none', [
    ['', 'block 300x150, float 300x150'],
    ['aspect-ratio: 3', 'block 500x166.7, float 0x0'],
    ['aspect-ratio: auto 3', 'block 500x166.7, float 0x0'],
  ]],
  ['embed', 'ratio', [
    ['', 'block 500x250, float 0x0'],
    ['aspect-ratio: 3', 'block 500x166.7, float 0x0'],
    ['aspect-ratio: auto 3', 'block 500x250, float 0x0'],
  ]],
  ['span', 'high with a ratio', [
    ['', 'block 100x50, float 100x50'],
    ['aspect-ratio: 3', 'block 150x50, float 150x50'],
    ['aspect-ratio: auto 3', 'block 100x50, float 100x50'],
  ]],
  ['span', 'both', [
    ['', 'block 80x50, float 80x50'],
    ['aspect-ratio: auto 3', 'block 80x50, float 80x50'],
  ]],
  ['span', 'high', [
    ['', 'block 300x50, float 300x50'],
    ['aspect-ratio: 3', 'block 150x50, float 150x50'],
    ['aspect-ratio: auto 3', 'block 150x50, float 150x50'],
  ]],
  ['span', 'none', [
    ['', 'block 300x150, float 300x150'],
    ['aspect-ratio: 3', 'block 500x166.7, float 0x0'],
    ['aspect-ratio: auto 3', 'block 500x166.7, float 0x0'],
  ]],
  ['span', 'ratio', [
    ['', 'block 500x250, float 0x0'],
    ['aspect-ratio: 3', 'block 500x166.7, float 0x0'],
    ['aspect-ratio: auto 3', 'block 500x250, float 0x0'],
  ]],
  ['svg', 'high with a ratio', [
    ['', 'block 100x50, float 100x50'],
    ['aspect-ratio: 3', 'block 150x50, float 150x50'],
    ['aspect-ratio: auto 3', 'block 100x50, float 100x50'],
  ]],
  ['svg', 'both', [
    ['', 'block 80x50, float 80x50'],
    ['aspect-ratio: 3', 'block 80x50, float 80x50'],
    ['aspect-ratio: auto 3', 'block 80x50, float 80x50'],
  ]],
  ['svg', 'high', [
    ['', 'block 300x50, float 300x50'],
    ['aspect-ratio: 3', 'block 150x50, float 150x50'],
    ['aspect-ratio: auto 3', 'block 150x50, float 150x50'],
  ]],
  ['svg', 'none', [
    ['', 'block 300x150, float 300x150'],
    ['aspect-ratio: 3', 'block 500x166.7, float 0x0'],
    ['aspect-ratio: auto 3', 'block 500x166.7, float 0x0'],
  ]],
  ['svg', 'ratio', [
    ['', 'block 500x250, float 0x0'],
    ['aspect-ratio: 3', 'block 500x166.7, float 0x0'],
    ['aspect-ratio: auto 3', 'block 500x250, float 0x0'],
  ]],
];
const PLACES = {
  block: 'width: 500px', float: 'float: left', flex: 'display: flex; width: 500px; align-items: start', 'flex stretch': 'display: flex; width: 500px; height: 90px',
  column: 'display: flex; flex-direction: column; width: 500px; align-items: start', grid: 'display: grid; width: 500px; justify-items: start; align-items: start',
  'grid stretch': 'display: grid; width: 500px; height: 90px', inline: 'width: 500px; font-size: 0', abs: 'position: relative; width: 500px; height: 90px',
};
const ELEMENTS = {
  img: url => Object.assign(new Image(), { src: url }),
  object: url => Object.assign(document.createElement('object'), { type: 'image/svg+xml', data: url }),
  embed: url => Object.assign(document.createElement('embed'), { type: 'image/svg+xml', src: url }),
  span: url => { const one = document.createElement('span'); one.style.content = `url("${url}")`; return one; },
  svg: (url, file) => { const box = document.createElement('div'); box.innerHTML = file; return box.firstChild; },
};
// Puts all of them into the page; `ratiosOff` says which are not as large as that once their pictures are there.
globalThis.placeDrawings = () => {
  const placed = [];
  for (const [element, drawing, rows] of drawingRatios) for (const [style, places] of rows) for (const said of places.split(', ')) {
    const [, place, size] = /^(.*) (\S+)$/.exec(said);
    const file = `<svg xmlns="http://www.w3.org/2000/svg" ${DRAWINGS[drawing]}></svg>`;
    const box = document.createElement('div'), one = ELEMENTS[element]('data:image/svg+xml,' + encodeURIComponent(file), file);
    box.style.cssText = PLACES[place];
    one.style.cssText += (place === 'inline' ? '' : '; display: block; ') + style + (place === 'abs' ? '; position: absolute' : '');
    box.append(one);
    // (Below the floats before it.)
    const own = document.createElement('div');
    own.style.cssText = 'display: flow-root; clear: both; width: 600px';
    own.append(box);
    document.body.append(own);
    placed.push([`${element}, ${drawing} [${place}] ${style}`, one, size]);
  }
  globalThis.ratiosOff = () => placed.flatMap(([what, one, size]) => {
    const { width, height } = one.getBoundingClientRect(), [w, h] = size.split('x').map(Number);
    return Math.abs(width - w) <= 0.15 && Math.abs(height - h) <= 0.15 ? [] : [`${what}: ${+width.toFixed(1)}x${+height.toFixed(1)}, not ${size}`];
  }).join('\n') || 'ok';
  return placed.length;
};
