// How far a page scrolls, by its html element's margins and place (CSS Overflow 3 3.3; GitHub #1133): a row is the style of the html element, of the body, what
// is in that, and `scrollWidth` and `scrollHeight` of the html element in a window of 300 by 200 px, and how far `scrollTo()` goes, at the start too where that
// is not 0. (tests/html/sel667_root_scroll_test.zig.)
//
// Chrome 160 has all of these, and Firefox 162 but for the rows with an F: there the margin at the end of an html element that is in the flow is scrolled to
// by nobody, which it is in any other scroller.
const big = '<div style="width: 400px; height: 500px"></div>', small = '<div style="width: 40px; height: 50px"></div>';
globalThis.rootRows = [
  // Without a margin and with one: at the start of the page it moves all that there is, and at the end it is scrolled to, as the margin of any box in a scroller.
  ['', '', 'margin: 0', big, '400 500, to 100 300'],
  ['F', 'margin: 10px 20px', 'margin: 0', big, '420 520, to 120 320'],
  ['F', 'margin: 10px 20px 30px 40px', 'margin: 0', big, '440 540, to 140 340'],
  ['', 'margin: 10px 20px 30px 40px', 'margin: 0', small, '300 200, to 0 0'],
  ['F', 'margin: 10px 20px 30px 40px; height: 300px', 'margin: 0', small, '300 340, to 0 140'],
  ['F', 'margin: 10px 20px 30px 40px; width: 350px; height: 300px', 'margin: 0', small, '410 340, to 110 140'],
  ['', 'margin: 10px 20px 30px 40px; width: 350px; height: 300px', 'margin: 0', big, '440 510, to 140 310'],
  ['', 'margin: -10px -20px', 'margin: 0', big, '380 490, to 80 290'],
  ['', 'margin: -10px -20px -30px -40px', 'margin: 0', small, '320 200, to 20 0'],
  // Its padding and its border are in its box, and a margin of the body in it.
  ['', 'padding: 10px 20px 30px 40px', 'margin: 0', big, '440 540, to 140 340'],
  ['', 'border: solid; border-width: 1px 2px 3px 4px', 'margin: 0', big, '404 504, to 104 304'],
  ['F', 'margin: 5px; border: solid; border-width: 1px 2px 3px 4px; padding: 10px 20px 30px 40px', 'margin: 0', big, '449 554, to 149 354'],
  ['', '', 'margin: 10px 20px 30px 40px', big, '440 540, to 140 340'],
  ['', '', 'margin: 10px 20px 30px 40px', small, '300 200, to 0 0'],
  ['F', 'margin: 7px', 'margin: 10px 20px 30px 40px', big, '447 554, to 147 354'],
  // Positioned it is where its insets have it, with no margin at the end; a relative one is moved, and what it leaves stays.
  ['', 'position: absolute; top: 10px; left: 20px', 'margin: 0', big, '420 510, to 120 310'],
  ['', 'position: absolute; top: 10px; left: 20px', 'margin: 0', small, '300 200, to 0 0'],
  ['', 'position: absolute; top: 10px; left: 20px; width: 350px; height: 300px', 'margin: 0', small, '370 310, to 70 110'],
  ['', 'position: absolute', 'margin: 0', big, '400 500, to 100 300'],
  ['', 'position: absolute; margin: 10px 20px 30px 40px', 'margin: 0', big, '440 510, to 140 310'],
  ['', 'position: absolute; right: 20px; bottom: 10px', 'margin: 0', big, '300 200, to 0 0'],
  ['', 'position: relative; top: 10px; left: 20px', 'margin: 0', big, '420 510, to 120 310'],
  ['', 'position: relative; top: 10px; left: 20px; width: 350px; height: 300px', 'margin: 0', small, '370 310, to 70 110'],
  ['F', 'position: relative; top: -10px; left: -20px', 'margin: 0', big, '380 500, to 80 300'],
  // A fixed one is not scrolled to, nor is anything in it.
  ['', 'position: fixed', 'margin: 0', big, '300 200, to 0 0'],
  ['', 'position: fixed; inset: 0', 'margin: 0', big, '300 200, to 0 0'],
  ['', 'position: fixed; top: 10px; left: 20px', 'margin: 0', big, '300 200, to 0 0'],
  ['', 'position: fixed; overflow: auto; width: 200px; height: 100px', 'margin: 0', big, '300 200, to 0 0'],
  // A float, and one that a transform moves or makes larger.
  ['F', 'float: left; width: 400px; margin: 10px 20px', 'margin: 0', big, '440 520, to 140 320'],
  ['', 'transform: translate(20px, 10px)', 'margin: 0', big, '420 510, to 120 310'],
  ['', 'transform: scale(2); transform-origin: 0 0', 'margin: 0', big, '800 1000, to 500 800'],
  // A right-to-left page is scrolled to the left, from the right edge of the window.
  ['F', 'direction: rtl; margin: 10px 20px 30px 40px', 'margin: 0', big, '420 540, to 0 340 and -120 0'],
  ['', 'direction: rtl; position: absolute; top: 10px; right: 20px', 'margin: 0', big, '420 510, to 0 310 and -120 0'],
  ['', 'direction: rtl; position: absolute; top: 10px; left: 20px', 'margin: 0', big, '300 510, to 0 310'],
  // One whose `overflow` is the window's, one that lets nothing out, and what is positioned in none of its boxes.
  ['F', 'overflow: hidden; margin: 10px 20px', 'margin: 0', big, '420 520, to 120 320'],
  ['F', 'overflow: hidden; margin: 10px 20px', 'margin: 0; overflow: auto', big, '300 520, to 0 320'],
  ['F', 'contain: layout; margin: 10px 20px', 'margin: 0', big, '300 520, to 0 320'],
  ['', 'margin: 10px 20px', 'margin: 0; position: absolute; top: 5px; left: 6px', big, '406 505, to 106 305'],
  ['', 'margin: 10px 20px', 'margin: 0; position: fixed', big, '300 200, to 0 0'],
  ['', 'margin: 10px 20px', 'margin: 0', big + '<div style="position: absolute; left: 500px; top: 600px; width: 10px; height: 10px"></div>', '510 610, to 210 410'],
  ['', 'position: absolute; top: 10px; left: 20px', 'margin: 0', big + '<div style="position: absolute; left: 500px; top: 600px; width: 10px; height: 10px"></div>', '530 620, to 230 420'],
];
globalThis.rootScrolls = () => {
  const off = [];
  for (const [, html, body, content, expected] of rootRows) {
    const frame = document.createElement('iframe'); frame.style.cssText = 'border: 0; width: 300px; height: 200px; position: absolute; left: 0; top: 0'; document.body.append(frame);
    const doc = frame.contentDocument; doc.open(); doc.write(`<!doctype html><html style="${html}"><head><style>* { scrollbar-width: none }</style></head><body style="${body}">${content}</body></html>`); doc.close();
    const e = doc.documentElement, w = frame.contentWindow, at = () => `${Math.round(w.scrollX)} ${Math.round(w.scrollY)}`, size = `${e.scrollWidth} ${e.scrollHeight}`;
    w.scrollTo(9999, 9999); const end = at(); w.scrollTo(-9999, -9999); const start = at(); frame.remove();
    const found = `${size}, to ${end}${start === '0 0' ? '' : ' and ' + start}`; if (found !== expected) off.push(`html {${html}} body {${body}} ${content.length}: ${found} for ${expected}`);
  }
  return off.length ? off.join('\n') : 'ok';
};
