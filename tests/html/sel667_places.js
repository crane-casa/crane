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
