// `align` on a picture, a frame and an image button (HTML 15.4.3), and the value of `vertical-align` that its `middle` is (GitHub #1519).
// (tests/html/sel667_align_pictures_test.zig. In a browser with WPT's Ahem.)
//
// Chrome 160, Firefox 162 and Safari 27.3 have all of these, but that `middle` is `-moz-middle-with-baseline` in Firefox. Of `bottom` the standard's style
// sheet says `vertical-align: bottom`, and of `absbottom` it says nothing; all three have what is here, and pages are written by it.
const MIDDLE = globalThis.CSS && CSS.supports('vertical-align', '-moz-middle-with-baseline') ? '-moz-middle-with-baseline' : '-webkit-baseline-middle';
// [the value, the height of a line of 24 px with the element in it, 50 px high, how far down that is, its `vertical-align`]
globalThis.alignRows = [
  [null, '56 0 baseline'], ['middle', '50 0 MIDDLE'], ['center', '50 0 MIDDLE'], ['MidDle', '50 0 MIDDLE'],
  ['bottom', '56 0 baseline'], ['BOTTOM', '56 0 baseline'], ['absbottom', '50 0 bottom'], ['top', '50 0 top'], ['texttop', '52 2 text-top'],
  ['absmiddle', '50 0 middle'], ['abscenter', '50 0 middle'], ['baseline', '56 0 baseline'],
  [' middle', '56 0 baseline'], ['middle ', '56 0 baseline'], ['bogus', '56 0 baseline'], ['', '56 0 baseline'],
];
const ALIGNED = {
  img: a => `<img ${a} width=50 height=50>`,
  iframe: a => `<iframe ${a} width=50 height=50 frameborder=0></iframe>`,
  input: a => `<input type=image ${a} width=50 height=50 alt="">`,
};
// Those that say nothing of it: the attribute is none of theirs.
const NOT_ALIGNED = {
  video: a => `<video ${a} width=50 height=50></video>`,
  canvas: a => `<canvas ${a} width=50 height=50></canvas>`,
  button: a => `<button ${a} style="width: 50px; height: 50px; padding: 0; border: 0"></button>`,
};
// The value itself, on boxes of each kind: [what it is, the text, the height of the line and where each `.t` is].
globalThis.middleRows = [
  ['small letters', 'x<span class=t style="font-size: 10px; line-height: 12px; MID">x</span>x', '24 20,13,10,10'],
  ['large letters', 'x<span class=t style="font-size: 50px; line-height: 50px; MID">x</span>x', '50 20,0,50,50'],
  ['lines', 'x<span class=t style="display: inline-block; MID">a<br>b<br>c</span>x', '72 20,0,20,72'],
  ['margins', 'x<span class=t style="display: inline-block; width: 10px; height: 30px; margin: 4px 0 10px; MID"></span>x', '44 20,4,10,30'],
  ['in a raised one', 'x<span style="vertical-align: super"><canvas class=t width=20 height=60 style="MID"></canvas></span>x', '60 20,0,20,60'],
  ['in one of the same', 'x<span class=t style="MID; font-size: 40px; line-height: 40px"><canvas class=t width=20 height=60></canvas></span>x', '68 20,28,20,40 20,0,20,60'],
  ['a cell', '<table cellspacing=0 cellpadding=0><tr><td style="height: 100px; font-size: 40px; line-height: 40px">x<td style="MID"><i class=t style="display: block; width: 20px; height: 20px"></i></table>', '100 40,0,20,20'],
  ['two pictures', '<canvas class=t width=20 height=60 style="MID"></canvas><canvas class=t width=20 height=30 style="MID"></canvas><canvas class=t width=20 height=30></canvas>', '60 0,0,20,60 20,15,20,30 40,0,20,30'],
  ['a table', 'x<table class=t cellspacing=0 cellpadding=0 style="display: inline-table; MID"><tr><td>x<tr><td>x</table>x', '48 20,0,20,48'],
];
const inLine = html => {
  const line = document.createElement('div');
  line.style.cssText = 'font: 20px/24px Ahem; position: absolute; left: 0; top: 0; white-space: nowrap';
  line.innerHTML = html;
  document.body.append(line);
  return line;
};
globalThis.alignedPictures = () => {
  const wrong = [];
  const ask = (element, make, rows, all) => {
    for (const [value, said] of rows) {
      const line = inLine(`x${make(value === null ? '' : `align="${value}"`)}x`), one = line.children[0];
      const got = `${line.offsetHeight} ${+one.getBoundingClientRect().top.toFixed(2)} ${getComputedStyle(one).verticalAlign}`;
      const expected = (all || said).replace('MIDDLE', MIDDLE);
      if (got !== expected) wrong.push(`${element} align=${JSON.stringify(value)}: ${got}, not ${expected}`);
      line.remove();
    }
  };
  for (const element in ALIGNED) ask(element, ALIGNED[element], alignRows);
  for (const element in NOT_ALIGNED) ask(element, NOT_ALIGNED[element], alignRows, '56 0 baseline');
  return wrong.join('\n') || 'ok';
};
globalThis.middleOnBaseline = () => {
  const wrong = [];
  for (const [what, html, expected] of middleRows) {
    const line = inLine(html.replaceAll('MID', `vertical-align: ${MIDDLE}`));
    const got = [line.offsetHeight, ...[...line.querySelectorAll('.t')].map(e => {
      const r = e.getBoundingClientRect();
      return [r.left, r.top, r.width, r.height].map(x => +x.toFixed(2)).join();
    })].join(' ');
    if (got !== expected) wrong.push(`${what}: ${got}, not ${expected}`);
    line.remove();
  }
  // A page can say again what it has read.
  const style = document.createElement('i').style;
  style.verticalAlign = MIDDLE.toUpperCase();
  if (style.verticalAlign !== MIDDLE) wrong.push(`set: ${JSON.stringify(style.verticalAlign)}`);
  // A change of it moves what is laid out.
  const line = inLine('x<canvas width=50 height=50></canvas>x');
  const seen = [null, 'middle', '', MIDDLE, 'bottom', MIDDLE, ''].map(value => {
    if (value !== null) line.children[0].style.verticalAlign = value;
    return line.offsetHeight;
  }).join();
  if (seen !== '56,50,56,50,50,50,56') wrong.push(`changed: ${seen}`);
  line.remove();
  return wrong.join('\n') || 'ok';
};
