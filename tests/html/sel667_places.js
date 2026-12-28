// Where some boxes are that a web test of Chrome 160, Firefox 162 and Safari 27.3 has by a picture alone (GitHub #717; tests/html/sel667_places_test.zig; a browser runs it as it stands). Each row is a
// page's body, and the border box of each element with a `t`, from the page's corner. Nothing in them is a letter.
globalThis.placesRows = () => {
  const canvas = (w, h, s) => `<canvas t=c width=${w} height=${h} style="${s}"></canvas>`;
  return {
    'a picture in a cell with a height: a largest height is of that': [`<div t=a style="display: table-cell; height: 100px; line-height: 0">${canvas(200, 200, 'max-height: 100%')}</div>`, 'a=0,0,100,100 | c=0,0,100,100'],
    'a picture in a cell with a height that is higher in the end': [`<div style="display: table"><div t=a style="display: table-cell; height: 50px; line-height: 0">${canvas(1, 1, 'height: 200%')}</div><div style="display: table-cell"><div style="height: 100px"></div></div></div>`, 'a=0,0,100,100 | c=0,0,100,100'],
    'the same as a block in a span': [`<div style="display: table"><div t=a style="display: table-cell; height: 50px"><span>${canvas(1, 1, 'display: block; height: 200%')}</span></div><div style="display: table-cell"><div style="height: 100px"></div></div></div>`, 'a=0,0,100,100 | c=0,0,100,100'],
    'what is in the child of a cell has no percentage of that in quirks mode': ['<!-- quirks --><div t=a style="display: table-cell; height: 100px"><div t=b style="width: 100px"><div t=c style="height: 100%"></div></div></div>', 'a=0,0,100,100 | b=0,0,100,0 | c=0,0,100,0'],
    'a positioned box in a cell that is empty but for it': ['<table style="width: 100px; height: 100px; position: relative; line-height: 0; border-spacing: 0"><td style="vertical-align: baseline; width: 50px; padding: 0"><div style="display: inline-block; width: 50px; height: 100px"></div></td><td style="vertical-align: baseline; width: 50px; padding: 0"> <div t=a style="position: absolute; width: 50px; height: 100px"></div></td></table>', 'a=50,0,50,100'],
    ...Object.fromEntries([['vertical-lr', 0, 10, 10], ['vertical-rl', 0, 10, 0]].map(([mode, text, empty, across]) => [`items of ${mode} in a column by their baselines, one of them empty, and one whose lines lie across`, [`<div style="display: grid; width: 200px; justify-items: baseline; justify-content: start; font: 10px/1 monospace"><div t=a style="writing-mode: ${mode}; width: 40px; height: 30px"></div><div t=b style="writing-mode: ${mode}; font-size: 20px; height: 40px">X</div><div t=c style="width: 30px; height: 20px"></div></div>`, `a=${empty},0,40,30 | b=${text},30,20,40 | c=${across},70,30,20`]])),
    'a gap of a length and a percentage of a width that the grid makes': ['<div t=a style="display: inline-grid; gap: calc(20px + 5%); grid-template: 90px 90px / 90px 90px"><div></div><div></div><div></div><div t=b></div></div>', 'a=0,0,200,200 | b=120,120,90,90'],
    'the same of a flex container': ['<div t=a style="display: flex; width: max-content; gap: calc(20px + 5%)"><div style="flex: none; width: 90px; height: 10px"></div><div t=b style="flex: none; width: 90px; height: 10px"></div></div>', 'a=0,0,200,10 | b=120,0,90,10'],
    'pictures that say they are 0 wide or high': [[['0px', '20px', 'viewBox="0 0 50 100"'], ['20px', '0px', 'viewBox="0 0 50 100"'], ['0px', '20px', '']].map(([w, h, more], i) => `<svg t=${i} style="display: block" width="${w}" height="${h}" ${more}></svg>`).join(''), '0=0,0,0,20 | 1=0,20,20,0 | 2=0,20,0,20'],
    'columns that a height makes by the ratio': ['<div t=a style="display: inline-grid; vertical-align: top; aspect-ratio: 1; min-height: 60px; grid-template-columns: repeat(auto-fill, 50px)"></div>', 'a=0,0,100,100'],
    'tracks that fill what contain-intrinsic-size says': ['<div style="display: grid; contain: size; contain-intrinsic-size: 70px 80px; width: max-content; gap: 5px; grid-template: repeat(auto-fit, 10px) / repeat(auto-fit, 15px)"><div t=a></div><div></div><div></div><div t=b></div></div>', 'a=0,0,15,10 | b=0,15,15,10'],
    'a subgrid that says how large it is, in tracks of fr': ['<div t=a style="display: grid; width: max-content; grid-template: repeat(4, minmax(0, 1fr)) / repeat(10, minmax(0, 1fr))"><div style="display: grid; width: 50px; height: 50px; grid-area: 1 / 1 / -1 / -1; grid-template: subgrid / subgrid"><div style="width: 10px; height: 25px"></div></div></div>', 'a=0,0,100,100'],
    'positioned boxes in a grid without a track': [`<div style="display: grid; width: 100px; height: 100px; position: relative; padding: 5px">${['1/1/auto/auto', 'auto/auto/1/1'].map((area, i) => `<div t=${i} style="position: absolute; inset: 0; grid-area: ${area}"></div>`).join('')}</div>`, '0=5,5,105,105 | 1=0,0,5,5'],
    'a positioned child of a flex container that has no room where it stands safely': [['row', 'column'].map((way, i) => `<div style="display: flex; flex-direction: ${way}; width: 50px; height: 50px"><div t=${i} style="position: absolute; align-self: safe center; width: 65px; height: 65px"></div></div>`).join(''), '0=0,0,65,65 | 1=0,50,65,65'],
    'a table with a caption in a column of items': ['<div style="display: flex; flex-direction: column; width: 100px"><table t=a style="border-spacing: 0; height: 90px"><caption style="height: 10px"></caption><td></td></table></div>', 'a=0,0,100,100'],
    ...Object.fromEntries(['inline-table', 'table-cell', 'table', 'grid'].map((display, i) => [`a button that says ${display}`, [`<button t=a style="display: ${display}; width: 60px; height: 50px; margin: 0; border: 0; padding: 0"><div t=b style="height: 10px; width: 30px"></div></button>`, i === 3 ? 'a=0,0,60,50 | b=0,0,30,10' : 'a=0,0,60,50 | b=0,20,30,10']])),
    'an item of a -webkit-box': ['<div style="display: -webkit-box; -webkit-box-align: end; width: 90px; height: 90px; margin-top: 10px"><div t=a style="min-width: 100px; min-height: 100px; align-self: safe center"></div></div>', 'a=0,0,100,100'],
    'a -webkit-box from its other end': ['<div style="display: -webkit-box; -webkit-box-direction: reverse; width: 100px"><div t=a style="width: 20px; height: 5px"></div><div t=b style="width: 30px; height: 5px"></div></div>', 'a=80,0,20,5 | b=50,0,30,5'],
    'the groups of a -webkit-box': ['<div style="display: -webkit-box; width: 100px"><div t=a style="width: 20px; height: 5px; -webkit-box-ordinal-group: 2"></div><div t=b style="width: 30px; height: 5px; order: 3"></div></div>', 'a=30,0,20,5 | b=0,0,30,5'],
    'a slider that may be narrower than it is by itself': ['<div style="width: 30px"><input t=a type=range style="display: block; margin: 0; width: 50%; min-width: min-content"></div>', 'a=0,0,15,16'],
    'a picture whose lines go down asks for all of its width': ['<div t=a style="width: min-content"><canvas width=100 height=100 style="display: block; writing-mode: vertical-rl; block-size: 100%"></canvas></div>', 'a=0,0,100,100'],
  };
};
globalThis.placesOf = (html) => {
  const frame = document.createElement('iframe');
  frame.style.cssText = 'width: 800px; height: 600px; border: 0';
  document.body.append(frame);
  const doc = frame.contentDocument;
  doc.open(); doc.write(`${html.startsWith('<!-- quirks -->') ? '' : '<!doctype html>'}<body style="margin: 0">${html}`); doc.close();
  const n = (v) => Math.round(v * 10) / 10;
  const said = [...doc.querySelectorAll('[t]')].map((e) => { const r = e.getBoundingClientRect(); return `${e.getAttribute('t')}=${[r.x, r.y, r.width, r.height].map(n).join()}`; }).join(' | ');
  frame.remove();
  return said;
};
globalThis.places = () => {
  const wrong = [];
  for (const [name, [html, wanted]] of Object.entries(placesRows())) { const got = placesOf(html); if (got !== wanted) wrong.push(`${name}: ${got}, not ${wanted}`); }
  return wrong.join('\n') || 'ok';
};
