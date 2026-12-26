// `align-content` in a block container (CSS Align 3 5.1.1; GitHub #1390): a page in a box 300 px wide, and where each element with an id is, x, y, width and height.
// (tests/html/sel667_align_content_test.zig, which a browser runs as it stands.)
//
// Chrome 160 and Firefox 162 have all of these but for `last baseline`, which is as `end` in Firefox alone, as the text has it, and for a table cell that says
// `align-content`, which is Chrome's.
const W = 'width: 200px; height: 100px;', B = '<div id=a style="height: 20px"></div>';
// In a box that is higher than what is in it, in one that is lower, and in one of those that is a scroll container.
globalThis.contentValues = [
  ['normal', 'o 0 0 200 100, a 0 0 200 20', 'o 0 0 200 10, a 0 0 200 20', 'o 0 0 200 10, a 0 0 200 20'],
  ['start', 'o 0 0 200 100, a 0 0 200 20', 'o 0 0 200 10, a 0 0 200 20', 'o 0 0 200 10, a 0 0 200 20'],
  ['center', 'o 0 0 200 100, a 0 40 200 20', 'o 0 0 200 10, a 0 0 200 20', 'o 0 0 200 10, a 0 0 200 20'],
  ['end', 'o 0 0 200 100, a 0 80 200 20', 'o 0 0 200 10, a 0 0 200 20', 'o 0 0 200 10, a 0 0 200 20'],
  ['flex-start', 'o 0 0 200 100, a 0 0 200 20', 'o 0 0 200 10, a 0 0 200 20', 'o 0 0 200 10, a 0 0 200 20'],
  ['flex-end', 'o 0 0 200 100, a 0 80 200 20', 'o 0 0 200 10, a 0 0 200 20', 'o 0 0 200 10, a 0 0 200 20'],
  ['space-between', 'o 0 0 200 100, a 0 0 200 20', 'o 0 0 200 10, a 0 0 200 20', 'o 0 0 200 10, a 0 0 200 20'],
  ['space-around', 'o 0 0 200 100, a 0 40 200 20', 'o 0 0 200 10, a 0 0 200 20', 'o 0 0 200 10, a 0 0 200 20'],
  ['space-evenly', 'o 0 0 200 100, a 0 40 200 20', 'o 0 0 200 10, a 0 0 200 20', 'o 0 0 200 10, a 0 0 200 20'],
  ['stretch', 'o 0 0 200 100, a 0 0 200 20', 'o 0 0 200 10, a 0 0 200 20', 'o 0 0 200 10, a 0 0 200 20'],
  ['baseline', 'o 0 0 200 100, a 0 0 200 20', 'o 0 0 200 10, a 0 0 200 20', 'o 0 0 200 10, a 0 0 200 20'],
  ['last baseline', 'o 0 0 200 100, a 0 80 200 20', 'o 0 0 200 10, a 0 0 200 20', 'o 0 0 200 10, a 0 0 200 20'],
  ['safe center', 'o 0 0 200 100, a 0 40 200 20', 'o 0 0 200 10, a 0 0 200 20', 'o 0 0 200 10, a 0 0 200 20'],
  ['unsafe center', 'o 0 0 200 100, a 0 40 200 20', 'o 0 0 200 10, a 0 -5 200 20', 'o 0 0 200 10, a 0 -5 200 20'],
  ['safe end', 'o 0 0 200 100, a 0 80 200 20', 'o 0 0 200 10, a 0 0 200 20', 'o 0 0 200 10, a 0 0 200 20'],
  ['unsafe end', 'o 0 0 200 100, a 0 80 200 20', 'o 0 0 200 10, a 0 -10 200 20', 'o 0 0 200 10, a 0 -10 200 20'],
];
globalThis.contentRows = [
  // What the contents are.
  [`<div id=o style="${W} align-content: center"><div id=a style="margin: 10px 0; height: 20px"></div></div>`, 'o 0 0 200 100, a 0 40 200 20'],
  [`<div id=o style="${W} align-content: start"><div id=a style="margin: 10px 0; height: 20px"></div></div>`, 'o 0 0 200 100, a 0 10 200 20'],
  [`<div id=o style="${W} align-content: normal"><div id=a style="margin: 10px 0; height: 20px"></div></div>`, 'o 0 0 200 100, a 0 0 200 20'],
  [`<div id=o style="${W} align-content: center"><div id=a style="margin: 10px 0 30px; height: 20px"></div></div>`, 'o 0 0 200 100, a 0 30 200 20'],
  [`<div id=o style="${W} align-content: center"><i id=a style="display: inline-block; width: 10px; height: 10px; vertical-align: top"></i></div>`, 'o 0 0 200 100, a 0 45 10 10'],
  [`<div id=o style="${W} align-content: end"><i id=a style="float: left; width: 10px; height: 30px"></i></div>`, 'o 0 0 200 100, a 0 70 10 30'],
  [`<div id=o style="${W} align-content: end"><i id=a style="float: left; width: 10px; height: 30px"></i><div id=b style="height: 10px"></div></div>`, 'o 0 0 200 100, a 0 70 10 30, b 0 70 200 10'],
  [`<div id=o style="${W} align-content: end">${B}<div id=b style="height: 10px"></div></div>`, 'o 0 0 200 100, a 0 70 200 20, b 0 90 200 10'],
  [`<div id=o style="${W} align-content: center"><div id=a style="height: 50%"></div></div>`, 'o 0 0 200 100, a 0 25 200 50'],
  [`<div id=o style="${W} align-content: center"><div id=a style="height: 100%"></div></div>`, 'o 0 0 200 100, a 0 0 200 100'],
  [`<div id=o style="${W} align-content: center; padding: 5px 0 15px; border-top: 3px solid">${B}</div>`, 'o 0 0 200 123, a 0 48 200 20'],
  [`<div id=o style="${W} align-content: center; box-sizing: border-box; padding: 5px 0 15px">${B}</div>`, 'o 0 0 200 100, a 0 35 200 20'],
  [`<div id=o style="${W} align-content: center"></div>`, 'o 0 0 200 100'],
  [`<div id=o style="${W} align-content: center"><div id=a style="position: relative; top: 5px; height: 20px"></div></div>`, 'o 0 0 200 100, a 0 45 200 20'],
  [`<div id=o style="${W} align-content: center"><div id=a style="position: sticky; top: 0; height: 20px"></div></div>`, 'o 0 0 200 100, a 0 40 200 20'],
  [`<div id=o style="${W} align-content: center; position: relative"><i id=a style="position: absolute; width: 10px; height: 10px"></i><div id=b style="height: 20px"></div></div>`, 'o 0 0 200 100, a 0 40 10 10, b 0 40 200 20'],
  [`<div id=o style="${W} align-content: center; position: relative"><div id=b style="height: 20px"></div><i id=a style="position: absolute; width: 10px; height: 10px"></i></div>`, 'o 0 0 200 100, b 0 40 200 20, a 0 60 10 10'],
  [`<div id=o style="${W} align-content: center; position: relative"><i id=a style="position: absolute; top: 0; width: 10px; height: 10px"></i><div id=b style="height: 20px"></div></div>`, 'o 0 0 200 100, a 0 0 10 10, b 0 40 200 20'],
  [`<div id=o style="${W} align-content: center; position: relative"><i id=a style="position: absolute; bottom: 0; width: 10px; height: 10px"></i></div>`, 'o 0 0 200 100, a 0 90 10 10'],
  [`<div id=o style="${W} align-content: center"><div id=b style="${W} height: 50px; align-content: end">${B}</div></div>`, 'o 0 0 200 100, b 0 25 200 50, a 0 55 200 20'],
  // How high the box is.
  [`<div id=o style="width: 200px; min-height: 100px; align-content: center">${B}</div>`, 'o 0 0 200 100, a 0 40 200 20'],
  [`<div id=o style="width: 200px; min-height: 10px; align-content: center">${B}</div>`, 'o 0 0 200 20, a 0 0 200 20'],
  [`<div id=o style="width: 200px; height: 100px; max-height: 60px; align-content: center">${B}</div>`, 'o 0 0 200 60, a 0 20 200 20'],
  [`<div id=o style="width: 200px; align-content: center">${B}</div>`, 'o 0 0 200 20, a 0 0 200 20'],
  [`<div style="${W}"><div id=o style="height: 50%; align-content: center">${B}</div></div>`, 'o 0 0 200 50, a 0 15 200 20'],
  [`<div id=o style="width: 200px; aspect-ratio: 2; align-content: center">${B}</div>`, 'o 0 0 200 100, a 0 40 200 20'],
  [`<div style="${W} position: relative"><div id=o style="position: absolute; inset: 0; align-content: center">${B}</div></div>`, 'o 0 0 200 100, a 0 40 200 20'],
  [`<div style="${W} display: flex"><div id=o style="align-content: center">${B}</div></div>`, 'o 0 0 0 100, a 0 40 0 20'],
  [`<div style="${W} display: flex; flex-direction: column"><div id=o style="flex: 1; align-content: center">${B}</div></div>`, 'o 0 0 200 100, a 0 40 200 20'],
  [`<div style="${W} display: flex"><div id=o style="height: 60px; align-content: end">${B}</div></div>`, 'o 0 0 0 60, a 0 40 0 20'],
  // Which boxes.
  [`<i id=o style="display: inline-block; width: 50px; height: 60px; align-content: center; vertical-align: top">${B}</i>`, 'o 0 0 50 60, a 0 20 50 20'],
  [`<i id=o style="float: left; width: 50px; height: 60px; align-content: center">${B}</i>`, 'o 0 0 50 60, a 0 20 50 20'],
  [`<ul style="margin: 0; padding: 0"><li id=o style="height: 60px; align-content: center">${B}</li></ul>`, 'o 0 0 300 60, a 0 20 300 20'],
  [`<section id=o style="display: flow-root; height: 60px; align-content: center">${B}</section>`, 'o 0 0 300 60, a 0 20 300 20'],
  [`<fieldset id=o style="border: 0; padding: 0; margin: 0; height: 60px; align-content: center">${B}</fieldset>`, 'o 0 0 300 60, a 0 20 300 20'],
  [`<button id=o style="border: 0; padding: 0; width: 50px; height: 60px; align-content: start; vertical-align: top">${B}</button>`, 'o 0 0 50 60, a 0 20 50 20'],
  [`<button id=o style="border: 0; padding: 0; width: 50px; height: 60px; align-content: end; vertical-align: top">${B}</button>`, 'o 0 0 50 60, a 0 20 50 20'],
  [`<button id=o style="border: 0; padding: 0; width: 50px; height: 60px; vertical-align: top">${B}</button>`, 'o 0 0 50 60, a 0 20 50 20'],
  [`<details id=o open style="height: 60px; align-content: center"><summary id=b style="display: block; height: 10px"></summary>${B}</details>`, 'o 0 0 300 60, b 0 15 300 10, a 0 25 300 20'],
  [`<div id=o style="display: table-cell; width: 50px; height: 60px; align-content: center">${B}</div>`, 'o 0 0 50 60, a 0 20 50 20'],
  [`<div id=o style="display: table-cell; width: 50px; height: 60px; align-content: end">${B}</div>`, 'o 0 0 50 60, a 0 40 50 20'],
  [`<div id=o style="display: table-cell; width: 50px; height: 60px; vertical-align: middle">${B}</div>`, 'o 0 0 50 60, a 0 20 50 20'],
  [`<div id=o style="display: inline; align-content: center">${B}</div>`, 'o 0 0 300 20, a 0 0 300 20'],
  // In a line and a row: the baseline.
  // Beside a float: a context of its own.
  [`<div style="width: 200px"><i style="float: left; width: 30px; height: 60px"></i><div id=o style="height: 40px; align-content: start">${B}</div></div>`, 'o 30 0 170 40, a 30 0 170 20'],
  [`<div style="width: 200px"><i style="float: left; width: 30px; height: 60px"></i><div id=o style="height: 40px; align-content: normal">${B}</div></div>`, 'o 0 0 200 40, a 0 0 200 20'],
  [`<div style="width: 200px"><div id=o style="align-content: start"><i style="float: left; width: 30px; height: 60px"></i></div></div>`, 'o 0 0 200 60'],
  [`<div style="width: 200px"><div id=o style="align-content: normal"><i style="float: left; width: 30px; height: 60px"></i></div></div>`, 'o 0 0 200 0'],
  [`<div style="width: 200px"><div id=o style="align-content: unsafe normal"><i style="float: left; width: 30px; height: 60px"></i></div></div>`, 'o 0 0 200 0'],
];
// How far a box can be scrolled whose contents are higher: from where it is, the least and the most, and its scrollHeight.
globalThis.contentScrolls = [
  ['center', 'hidden', 'o 0 0 200 50, a 0 0 200 80; from 0, 0 to 30, 80'],
  ['center', 'auto', 'o 0 0 200 50, a 0 0 200 80; from 0, 0 to 30, 80'],
  ['center', 'visible', 'o 0 0 200 50, a 0 0 200 80; from 0, 0 to 0, 80'],
  ['center', 'clip', 'o 0 0 200 50, a 0 0 200 80; from 0, 0 to 0, 80'],
  ['end', 'hidden', 'o 0 0 200 50, a 0 0 200 80; from 0, 0 to 30, 80'],
  ['end', 'auto', 'o 0 0 200 50, a 0 0 200 80; from 0, 0 to 30, 80'],
  ['end', 'visible', 'o 0 0 200 50, a 0 0 200 80; from 0, 0 to 0, 80'],
  ['end', 'clip', 'o 0 0 200 50, a 0 0 200 80; from 0, 0 to 0, 80'],
  ['safe center', 'hidden', 'o 0 0 200 50, a 0 0 200 80; from 0, 0 to 30, 80'],
  ['safe center', 'auto', 'o 0 0 200 50, a 0 0 200 80; from 0, 0 to 30, 80'],
  ['safe center', 'visible', 'o 0 0 200 50, a 0 0 200 80; from 0, 0 to 0, 80'],
  ['safe center', 'clip', 'o 0 0 200 50, a 0 0 200 80; from 0, 0 to 0, 80'],
  ['unsafe center', 'hidden', 'o 0 0 200 50, a 0 -15 200 80; from 0, 0 to 15, 65'],
  ['unsafe center', 'auto', 'o 0 0 200 50, a 0 -15 200 80; from 0, 0 to 15, 65'],
  ['unsafe center', 'visible', 'o 0 0 200 50, a 0 -15 200 80; from 0, 0 to 0, 65'],
  ['unsafe center', 'clip', 'o 0 0 200 50, a 0 -15 200 80; from 0, 0 to 0, 65'],
  ['unsafe end', 'hidden', 'o 0 0 200 50, a 0 -30 200 80; from 0, 0 to 0, 50'],
  ['unsafe end', 'auto', 'o 0 0 200 50, a 0 -30 200 80; from 0, 0 to 0, 50'],
  ['unsafe end', 'visible', 'o 0 0 200 50, a 0 -30 200 80; from 0, 0 to 0, 50'],
  ['unsafe end', 'clip', 'o 0 0 200 50, a 0 -30 200 80; from 0, 0 to 0, 50'],
  ['start', 'hidden', 'o 0 0 200 50, a 0 0 200 80; from 0, 0 to 30, 80'],
  ['start', 'auto', 'o 0 0 200 50, a 0 0 200 80; from 0, 0 to 30, 80'],
  ['start', 'visible', 'o 0 0 200 50, a 0 0 200 80; from 0, 0 to 0, 80'],
  ['start', 'clip', 'o 0 0 200 50, a 0 0 200 80; from 0, 0 to 0, 80'],
  ['space-around', 'hidden', 'o 0 0 200 50, a 0 0 200 80; from 0, 0 to 30, 80'],
  ['space-around', 'auto', 'o 0 0 200 50, a 0 0 200 80; from 0, 0 to 30, 80'],
  ['space-around', 'visible', 'o 0 0 200 50, a 0 0 200 80; from 0, 0 to 0, 80'],
  ['space-around', 'clip', 'o 0 0 200 50, a 0 0 200 80; from 0, 0 to 0, 80'],
];
const placed = (html, scrolls) => {
  const at = document.createElement('div'); at.style.cssText = 'position: relative; width: 300px; font: 10px/10px monospace'; at.innerHTML = html; document.body.style.margin = 0; document.body.prepend(at);
  const root = at.getBoundingClientRect(), n = (v) => Math.round(v * 100) / 100;
  let said = [...at.querySelectorAll('[id]')].map((e) => { const r = e.getBoundingClientRect(); return `${e.id} ${n(r.x - root.x)} ${n(r.y - root.y)} ${n(r.width)} ${n(r.height)}`; }).join(', ');
  if (scrolls) { const o = at.querySelector('#o'), was = o.scrollTop; o.scrollTop = -1000; const least = o.scrollTop; o.scrollTop = 1000; said += `; from ${was}, ${least} to ${o.scrollTop}, ${o.scrollHeight}`; }
  at.remove(); return said;
};
globalThis.contentsPlaced = () => {
  const off = [], ask = (html, expected, scrolls) => { const said = placed(html, scrolls); if (said !== expected) off.push(`${html}: ${said} for ${expected}`); };
  for (const [v, high, low, held] of contentValues) {
    ask(`<div id=o style="${W} align-content: ${v}">${B}</div>`, high); ask(`<div id=o style="width: 200px; height: 10px; align-content: ${v}">${B}</div>`, low); ask(`<div id=o style="width: 200px; height: 10px; overflow: hidden; align-content: ${v}">${B}</div>`, held);
  }
  for (const [html, expected] of contentRows) ask(html, expected);
  for (const [v, o, expected] of contentScrolls) ask(`<div id=o style="width: 200px; height: 50px; overflow: ${o}; scrollbar-width: none; align-content: ${v}"><div id=a style="height: 80px"></div></div>`, expected, true);
  return off.length ? off.join('\n') : 'ok';
};
// A box whose contents are in its middle or at its end, and what changes: where `a`, `b` and what is positioned beside them are after each step.
globalThis.contentSteps = () => {
  const at = document.createElement('div'); at.style.cssText = 'position: relative; width: 300px; font: 10px/10px monospace'; document.body.style.margin = 0; document.body.prepend(at);
  at.innerHTML = '<div style="width: 200px; height: 100px"><div style="margin: 10px 0; height: 20px"></div><i style="position: absolute; width: 5px; height: 5px"></i></div><p style="margin: 0; height: 5px"></p>';
  const o = at.firstChild, a = o.firstChild, i = o.lastChild, p = at.lastChild, said = [], y = (e) => Math.round((e.getBoundingClientRect().y - at.getBoundingClientRect().y) * 100) / 100;
  const then = (name, change) => { if (change) change(); said.push(`${name}: ${y(o)} ${o.offsetHeight}, ${y(a)}, ${y(i)}, ${y(p)}`); };
  then('first'); then('center', () => { o.style.alignContent = 'center'; }); then('higher', () => { o.style.height = '140px'; }); then('as high as it is', () => { o.style.height = ''; }); then('at least', () => { o.style.minHeight = '60px'; });
  then('end', () => { o.style.alignContent = 'end'; }); then('a higher one', () => { a.style.height = '50px'; }); then('no room', () => { o.style.minHeight = ''; o.style.height = '30px'; }); then('unsafe', () => { o.style.alignContent = 'unsafe end'; });
  then('room', () => { o.style.height = '90px'; }); then('one more', () => { const more = document.createElement('div'); more.style.height = '10px'; o.insertBefore(more, i); }); then('it is gone', () => o.removeChild(i.previousSibling)); then('padding', () => { o.style.padding = '10px 0'; });
  then('normal', () => { o.style.alignContent = ''; }); then('no padding', () => { o.style.padding = ''; }); then('start', () => { o.style.alignContent = 'start'; }); then('of a context', () => { o.style.alignContent = ''; o.style.overflow = 'hidden'; });
  at.remove(); return said.join('\n');
};
