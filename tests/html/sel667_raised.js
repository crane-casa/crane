// How far what is in a line is raised by `vertical-align`: a row is the content, its style, the height of its paragraph and, for each <i>, how far its
// lower edge is above that of the last one, which stands on the line. An <i> is a box of 1 by 10 px without a line in it, whose lower edge is on the
// baseline of what it is in. (tests/html/sel667_raised_test.zig; Chrome 160 and Firefox 162 on Linux, where nothing is said both have them.)
globalThis.raisedRows = [
  ['x<sup><i></i></sup><i></i>', '', 25.33, [6.33], 'Firefox asks the font how high a superscript is: 5.43, and 24.93'],
  ['x<sup><a><b><i></i></b></a></sup><i></i>', '', 25.33, [6.33], 'the same'],
  ['x<sub><i></i></sub><i></i>', '', 25.2, [-4.2], 'Firefox: -3.2 and 23.7'],
  ['x<sup><sup><i></i></sup></sup><i></i>', '', 30.78, [11.78], 'Firefox: 9.97 and 28.47'],
  ['x<sup><i></i></sup><i></i>', 'line-height: normal', 22.33, [6.33], 'Firefox: 5.43 and 22.43'],
  ['x<span style="vertical-align: 5px"><i></i></span><i></i>', '', 25, [5]],
  ['x<span style="vertical-align: 5px"><b><span style="vertical-align: 5px"><i></i></span><i></i></b></span><i></i>', '', 30, [10, 5]],
  ['x<span style="vertical-align: 50%"><b style="font-size: 8px"><i></i></b></span><i></i>', '', 30, [10]],
  ['x<span style="vertical-align: 5px"><i style="vertical-align: 5px"></i></span><i></i>', '', 25, [10]],
  ['x<span style="vertical-align: -5px"><i style="vertical-align: baseline"></i></span><i></i>', '', 25, [-5]],
  ['x<span style="vertical-align: 5px"><b style="vertical-align: sub"><i></i></b></span><i></i>', '', 25, [0.8], 'Firefox: 1.8'],
  // An edge of the line is the line's, and what is in a box at one goes with it.
  ['x<b style="vertical-align: top; line-height: 8px; font-size: 8px"><u><i style="height: 0"></i></u></b><i style="height: 0"></i>', '', 20, [9], 'Firefox: 8.5'],
  ['x<b style="vertical-align: bottom; line-height: 8px; font-size: 8px"><u><i style="height: 0"></i></u></b><i style="height: 0"></i>', '', 20, [-3], 'Firefox: -3.5'],
];
globalThis.raised = (rows = raisedRows) => {
  const off = [], box = document.createElement('div'); document.body.append(box); box.innerHTML = '<style>.raised i { display: inline-block; width: 1px; height: 10px }</style>';
  const to = (n) => Math.round(n * 100) / 100;
  for (const [content, style, height, places] of rows) {
    const p = document.createElement('p'); p.className = 'raised'; p.style.cssText = 'margin: 0; width: 300px; font: 16px/20px "Liberation Sans", Arial, sans-serif; ' + style; p.innerHTML = content; box.append(p);
    const edges = [...p.querySelectorAll('i')].map((i) => i.getBoundingClientRect().bottom), last = edges.pop(), found = [to(p.getBoundingClientRect().height), edges.map((e) => to(last - e))];
    if (Math.abs(found[0] - height) > 0.02 || found[1].some((e, i) => Math.abs(e - places[i]) > 0.02)) off.push(`${content} {${style}}: ${found[0]} [${found[1]}] for ${height} [${places}]`);
    // The rectangles of what is in the raised box are in it: those of its text, and of the elements around the text.
    p.innerHTML = 'x<sup>1<a>2</a></sup>'; const sup = p.lastChild, own = sup.getBoundingClientRect(), range = document.createRange(); range.selectNodeContents(sup.lastChild.firstChild);
    for (const e of [sup.lastChild, range]) if (Math.abs(e.getBoundingClientRect().top - own.top) > 0.02) off.push(`${style}: what is in a <sup> is ${to(e.getBoundingClientRect().top - own.top)} px below its top`);
  }
  box.remove(); return off.length ? off.join('\n') : 'ok';
};
// How far below the top of its line a letter stands: half of what the line is higher by than its letters, in whole pixels, in Chrome 160 (Firefox 162
// halves it, and its letters are higher). A row is the size of the letters, the line's height and that distance.
globalThis.letterRows = [
  ['16px', 'normal', 0], ['16px', '1', -1], ['16px', '1.2', 1], ['16px', '1.5', 3], ['16px', '20px', 1], ['16px', '21px', 2], ['11px', '21px', 4], ['13.333px', '1.5', 2], ['14px', '1.4', 1], ['24px', '1.6', 5], ['32px', '1', -2],
];
// How high a form control is, and how far below its top the letters around it have their baseline.
globalThis.controlRows = [
  ['<input value="a">', '11px/1.5', 22.5, 15], ['<input value="a" style="height: 40px">', '16px/1.2', 46, 28], ['<input value="a" style="height: 41px">', '16px/21px', 47, 28.5], ['<button>a</button>', '11px/21px', 27, 17],
  ['<select style="height: 41px"><option>a</select>', '16px/21px', 41, 26], ['<input type="file">', '11px/21px', 21, 14], ['<input type="file">', '15px/1.5', 23.5, 17], ['<b style="display: inline-block">a</b>', '12px/21px', 21, 14],
];
globalThis.placed = () => {
  const off = [], box = document.createElement('div'), to = (n) => Math.round(n * 100) / 100; document.body.append(box);
  for (const [size, height, distance] of letterRows) {
    box.innerHTML = `<p style='margin: 0; width: 300px; font: ${size}/${height} "Liberation Sans", Arial, sans-serif'>x<span>y</span></p>`;
    const p = box.firstChild, found = to(p.lastChild.getBoundingClientRect().top - p.getBoundingClientRect().top);
    if (Math.abs(found - distance) > 0.02) off.push(`${size}/${height}: ${found} for ${distance}`);
  }
  for (const [content, font, height, baseline] of controlRows) {
    box.innerHTML = `<p style="margin: 0; width: 600px; font: 16px/40px Arial">${content}<i style="display: inline-block; width: 1px; height: 0"></i></p>`;
    const p = box.firstChild; p.firstChild.style.font = font + ' "Liberation Sans", Arial, sans-serif';
    const own = p.firstChild.getBoundingClientRect(), found = [to(own.height), to(p.lastChild.getBoundingClientRect().top - own.top)];
    if (Math.abs(found[0] - height) > 0.02 || Math.abs(found[1] - baseline) > 0.02) off.push(`${content} {${font}}: ${found} for ${[height, baseline]}`);
  }
  box.remove(); return off.length ? off.join('\n') : 'ok';
};
