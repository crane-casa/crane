// Where a page begins whose body has an overflow (CSS Overflow 3 3.1.4; GitHub #1469): a row is the style of the html element, of the body, what is in that, and
// top and height of the html element, of the body and of the first box in it, and `scrollHeight` of the html element in a window of 300 by 200 px, and how wide the
// body is where that says something. (tests/html/sel667_body_overflow_test.zig.) Chrome 160 and Firefox 162 have all of these where a
// page is written so; in `bodyChanges()` Firefox does not follow the rows with a `contain` on the html element.
const titled = '<p style="margin: 30px 0; height: 20px">x</p>', floated = '<div style="float: left; width: 20px; height: 50px"></div>', wide = '<p style="margin: 30px 0; width: 400px; height: 20px">x</p>';
globalThis.bodyRows = [
  ['', '', titled, '0 80, 30 20, 30 20, 200'],
  ['', 'overflow: hidden', titled, '0 80, 30 20, 30 20, 200'],
  ['', 'overflow: auto', titled, '0 80, 30 20, 30 20, 200'],
  ['', 'overflow: scroll', titled, '0 80, 30 20, 30 20, 200'],
  ['', 'overflow-x: hidden', titled, '0 80, 30 20, 30 20, 200'],
  ['', 'overflow-y: hidden', titled, '0 80, 30 20, 30 20, 200'],
  ['', 'overflow: clip', titled, '0 80, 30 20, 30 20, 200'],
  ['', 'overflow-x: clip', titled, '0 80, 30 20, 30 20, 200'],
  ['overflow: visible', 'overflow: hidden', titled, '0 80, 30 20, 30 20, 200'],
  ['overflow: hidden', 'overflow: hidden', titled, '0 96, 8 80, 38 20, 200'],
  ['overflow: auto', 'overflow-x: hidden', titled, '0 96, 8 80, 38 20, 200'],
  ['overflow-x: hidden', 'overflow-x: hidden', titled, '0 96, 8 80, 38 20, 200'],
  ['overflow: clip', 'overflow: hidden', titled, '0 96, 8 80, 38 20, 200'],
  ['overflow-x: clip', 'overflow: hidden', titled, '0 96, 8 80, 38 20, 200'],
  ['', 'overflow: hidden; contain: paint', titled, '0 96, 8 80, 38 20, 200'],
  ['', 'overflow: hidden; contain: style', titled, '0 96, 8 80, 38 20, 200'],
  ['contain: paint', 'overflow: hidden', titled, '0 96, 8 80, 38 20, 200'],
  ['contain: style', 'overflow: hidden', titled, '0 96, 8 80, 38 20, 200'],
  ['', 'overflow: hidden; margin: 0', titled, '0 80, 30 20, 30 20, 200'],
  ['', 'overflow: hidden; margin: 0; border-top: 1px solid', titled, '0 81, 0 51, 31 20, 200'],
  ['', 'overflow: hidden; margin: 0; padding-bottom: 1px', titled, '0 81, 30 51, 30 20, 200'],
  ['', 'overflow: hidden; margin: 50px 0', titled, '0 120, 50 20, 50 20, 200'],
  ['', 'overflow: hidden; height: 40px', titled, '0 78, 30 40, 30 20, 200'],
  ['height: 100%', 'overflow-x: hidden; margin: 0; min-height: 100%', titled, '0 200, 30 200, 30 20, 230'],
  ['height: 100%', 'overflow-x: hidden; margin: 0; height: 100%', titled, '0 200, 30 200, 30 20, 230'],
  ['', 'overflow: hidden; display: flow-root', titled, '0 96, 8 80, 38 20, 200'],
  ['', 'overflow: hidden; display: flex', titled, '0 96, 8 80, 38 20, 200'],
  ['', 'overflow: hidden; position: relative', titled, '0 80, 30 20, 30 20, 200'],
  ['', 'overflow: hidden; float: left', titled, '0 96, 8 80, 38 20, 200'],
  ['', 'overflow: hidden; position: absolute', titled, '0 0, 8 80, 38 20, 200'],
  ['', '', floated, '0 58, 8 0, 8 50, 200'],
  ['', 'overflow: hidden', floated, '0 58, 8 0, 8 50, 200'],
  ['', 'overflow-x: hidden', floated, '0 58, 8 0, 8 50, 200'],
  ['overflow: hidden', 'overflow: hidden', floated, '0 66, 8 50, 8 50, 200'],
  ['', 'overflow: hidden', floated + titled, '0 80, 30 20, 30 50, 200'],
  ['', 'overflow: hidden', floated + '<p style="clear: both; margin: 5px 0; height: 20px">x</p>', '0 86, 8 70, 8 50, 200'],
  ['', 'overflow: hidden', '', '0 8, 8 0, 200'],
  ['', 'overflow: hidden; line-height: 20px', 'x', '0 36, 8 20, 200'],
  // An item with an overflow gets as narrow as there is room, whoever scrolls it.
  ['display: flex; width: 100px', 'margin: 0', wide, '0 80, 0 80, 30 20, 200, 400'],
  ['display: flex; width: 100px', 'margin: 0; overflow: hidden', wide, '0 80, 0 80, 30 20, 200, 100'],
  ['display: flex; width: 100px; overflow: hidden', 'margin: 0; overflow: hidden', wide, '0 80, 0 80, 30 20, 200, 100'],
  ['display: flex; flex-direction: column; height: 30px', 'margin: 0; overflow: hidden', titled, '0 30, 0 30, 30 20, 200, 300'],
  ['display: flex; flex-direction: column; height: 30px; overflow: hidden', 'margin: 0; overflow: hidden', titled, '0 30, 0 30, 30 20, 200, 300'],
];
const n = (v) => Math.round(v * 100) / 100;
globalThis.bodySaid = (doc) => {
  const e = doc.documentElement, b = doc.body, c = b.firstElementChild, of = (x) => { const r = x.getBoundingClientRect(); return `${n(r.top)} ${n(r.height)}`; };
  return `${of(e)}, ${of(b)}${c ? ', ' + of(c) : ''}, ${e.scrollHeight}${doc.defaultView.getComputedStyle(e).display === 'flex' ? ', ' + n(b.getBoundingClientRect().width) : ''}`;
};
const windowOf = () => { const frame = document.createElement('iframe'); frame.style.cssText = 'border: 0; width: 300px; height: 200px; position: absolute; left: 0; top: 0'; document.body.append(frame); return frame; };
globalThis.bodyWritten = (html, body, content) => {
  const frame = windowOf(), doc = frame.contentDocument;
  doc.open(); doc.write(`<!doctype html><html style="${html}"><head><style>* { scrollbar-width: none }</style></head><body style="${body}">${content}</body></html>`); doc.close();
  const said = bodySaid(doc); frame.remove(); return said;
};
// Each page written as it is.
globalThis.bodyPages = () => bodyRows.map(([html, body, content, expected]) => [bodyWritten(html, body, content), expected, `html {${html}} body {${body}} ${content}`]).filter(([found, expected]) => found !== expected).map((row) => row.join(' | ')).join('\n') || 'ok';
// One page that a script makes each of them, one after the other.
globalThis.bodyChanges = () => {
  const frame = windowOf(), doc = frame.contentDocument, off = [];
  doc.open(); doc.write('<!doctype html><html><head><style>* { scrollbar-width: none }</style></head><body></body></html>'); doc.close();
  let seed = 7, was = null;
  for (let i = 0; i < 3 * bodyRows.length; i++) {
    seed = (seed * 1103515245 + 12345) % 2147483648;
    const [html, body, content, expected] = bodyRows[seed % bodyRows.length];
    doc.documentElement.style.cssText = html; doc.body.style.cssText = body;
    if (content !== was) doc.body.innerHTML = was = content;
    const found = bodySaid(doc); if (found !== expected) off.push(`${i}: ${found} | ${expected} | html {${html}} body {${body}} ${content}`);
  }
  frame.remove(); return off.length ? off.join('\n') : 'ok';
};
// The first body element behind a frameset, which is the document's body for a script: how far below its top its first box is.
globalThis.bodyBehindFrameset = () => {
  const frame = windowOf(), doc = frame.contentDocument;
  doc.open(); doc.write('<!doctype html><html><body></body></html>'); doc.close();
  doc.body.remove(); doc.documentElement.append(doc.createElement('frameset'), doc.createElement('body'));
  const b = doc.documentElement.lastChild; b.innerHTML = titled;
  const said = ['', 'overflow: hidden', 'overflow: hidden; contain: paint'].map((style) => { b.style.cssText = style; return n(b.firstChild.getBoundingClientRect().top - b.getBoundingClientRect().top); }).join();
  frame.remove(); return said === '0,0,30' ? 'ok' : said;
};
