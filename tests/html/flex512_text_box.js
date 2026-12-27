// The rows of flex512_text_box_test.zig, which a browser runs as it stands: `textBoxHeights()` and the others answer a text.
const round = (x) => Math.round(x * 10) / 10;

function textBoxPage(html) {
  document.body.style.margin = '0';
  document.body.innerHTML = html;
  return (id) => document.getElementById(id).getBoundingClientRect();
}

/** How high a heading is, by the font's own measures: GitHub #1495's page, and the same in another font and with other edges. */
function textBoxHeights() {
  const out = [];
  for (const font of ["bold 32px 'Times New Roman'", '100px Arial']) for (const value of ['normal', 'trim-both cap alphabetic', 'trim-both ex alphabetic', 'trim-both text', 'trim-start cap', 'trim-end text alphabetic']) {
    const rect = textBoxPage(`<h1 id=h style="margin: 0; font: ${font}; text-box: ${value}">Title</h1>`);
    out.push(`${value} ${round(rect('h').height)}`);
  }
  return out.join('\n');
}

/** What a script changes: the box is as high as its lines, and what is below it moves. */
function textBoxChanges() {
  const rect = textBoxPage('<div id=a style="font: 20px/60px monospace"><p id=p style="margin: 0">x<br>x</p></div><div id=b style="height: 10px"></div>');
  const a = document.getElementById('a');
  const out = [round(rect('b').top)];
  a.style.textBoxTrim = 'trim-both';
  out.push(round(rect('b').top) < out[0]);
  a.style.borderTop = '1px solid';
  const own = rect('a').height;
  a.style.textBoxTrim = 'trim-end';
  out.push(rect('a').height > own);
  document.getElementById('p').style.paddingTop = '1px';
  a.style.textBoxTrim = 'trim-start';
  out.push(round(rect('a').height));
  a.style.textBoxTrim = '';
  out.push(round(rect('a').height));
  return out.join(' ');
}

/** Clicks and carets: the letters stand where they are seen, and a point above them is none of them. */
function textBoxPoints() {
  const rect = textBoxPage('<div id=u style="height: 20px"></div><div id=a style="font: 20px/60px monospace; text-box: trim-both text">xxxx</div><div id=b style="height: 20px"></div>');
  const at = (y) => document.elementFromPoint(5, y).id;
  const range = document.createRange();
  range.selectNodeContents(document.getElementById('a').firstChild);
  const line = range.getBoundingClientRect(), box = rect('a');
  const near = (x, y) => Math.abs(x - y) <= 1;
  return [at(box.top - 5), at(box.top + 5), at(box.bottom - 5), at(box.bottom + 5), near(line.top, box.top), near(line.bottom, box.bottom)].join(' ');
}
