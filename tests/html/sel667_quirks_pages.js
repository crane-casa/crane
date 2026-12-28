// Pages without a doctype, in quirks mode (GitHub #1732, #1746, #1747): the default margins that are left out, how high the body is, what a height in percent is of, and
// what the body and the html element say of the window.
// (tests/html/sel667_quirks_pages_test.zig; a browser runs it as it stands: `quirksRows()` and `quirksSteps()` in a page with a doctype.)
//
// A row is its name, a page as a file has it, and the answer. Chrome 160, Firefox 162 and Safari 27.3 were asked, on Linux and a Mac: a row that not all three have ends with those that
// have it, by their first letters. (A list is half a px higher in Firefox, for its marker.)
const cell = (html, tag = 'td') => `<table cellpadding=0 cellspacing=0><${tag}>${html}</${tag}></table>`;
// How the first heading, paragraph or list stands (HTML 15.3.9): its top and its height, the same of its cell, and its computed margins above and below. The text's way is Firefox's. In Chrome
// and Safari the computed margin stays, and is left out where it would come through the top of a body or a cell, whatever is between ("a paragraph in a div", "behind an empty inline").
const MARGINS = [
  ['a heading first', '<h1 id=x>a</h1>', '8+20, 0 21.4', 'F'], ['a paragraph first', '<p id=x>a</p>', '8+20, 0 16', 'F'], ['a list first', '<ul id=x><li>a</ul>', '8+20, 0 16', 'F'], ['terms first', '<dl id=x><dt>a</dl>', '8+20, 0 16', 'F'], ['a quotation first', '<blockquote id=x>a</blockquote>', '8+20, 0 16', 'F'], ['a menu first', '<menu id=x><li>a</menu>', '8+20, 0 16', 'F'],
  ['a figure first, which has no such rule', '<figure id=x>a</figure>', '16+20, 16 16'], ['a line first', '<hr id=x>', '8+2, 8 8'], ['a paragraph in a div', '<div><p id=x>a</p></div>', '16+20, 16 16', 'F'], ['behind text', 'b<p id=x>a</p>', '44+20, 16 16'], ['behind an empty inline', '<b></b><p id=x>a</p>', '16+20, 16 16', 'F'],
  ['behind a comment and spaces', '<!-- c --> \n <p id=x>a</p>', '8+20, 0 16', 'F'], ['behind an element that is not shown', '<body><i hidden></i><p id=x>a</p>', '16+20, 16 16', 'F'], ['behind an element out of the flow', '<body><i style="position:absolute">a</i><p id=x>a</p>', '16+20, 16 16', 'F'], ['behind a no-break space', '&nbsp;<p id=x>a</p>', '44+20, 16 16'],
  ['the second one', '<p>b</p><p id=x>a</p>', '44+20, 16 16'], ['with a margin of its own', '<p id=x style="margin-top:20px">a</p>', '20+20, 20 16'], ['with the margin of the sheet, said by the page', '<style>p{margin:1em 0}</style><p id=x>a</p>', '16+20, 16 16'], ['with `margin: revert-layer`', '<p id=x style="margin:revert-layer">a</p>', '8+20, 0 16', 'F'],
  ['with nothing in it', '<p id=x></p>a', '8+0, 0 0', 'F'], ['with spaces and a comment in it', '<p id=x> <!-- c --> </p>a', '8+0, 0 0', 'F'], ['with an empty element in it', '<p id=x><b></b></p>a', '16+0, 0 16', 'F'], ['with nothing in it, behind text', 'b<p id=x></p>a', '44+0, 16 16'], ['a list with nothing in it', '<ul id=x></ul>a', '8+0, 0 0', 'F'],
  ['alone in a cell', cell('<p id=x>a</p>'), '8+20 in 8+20, 0 0', 'F'], ['first in a cell', cell('<p id=x>a</p>b'), '8+20 in 8+56, 0 16', 'F'], ['last in a cell', cell('b<p id=x>a</p>'), '44+20 in 8+56, 16 0', 'F'], ['last in a cell but for spaces and a comment', cell('b<p id=x>a</p> <!-- c --> '), '44+20 in 8+56, 16 0', 'F'], ['alone in a header cell', cell('<p id=x>a</p>', 'th'), '8+20 in 8+20, 0 0', 'F'],
  ['a heading last in a cell', cell('b<h1 id=x>a</h1>'), '49.4+20 in 8+82.9, 21.4 21.4'], ['a list last in a cell', cell('b<ul id=x><li>a</ul>'), '44+20 in 8+72, 16 16', 'F'], ['a heading with nothing in it, last in a cell', cell('b<h1 id=x></h1>'), '28+0 in 8+41.4, 0 21.4', 'F'], ['a list with nothing in it, last in a cell', cell('b<ul id=x></ul>'), '28+0 in 8+36, 0 16', 'F'],
  ['a paragraph with nothing in it, last in a cell', cell('b<p id=x></p>'), '28+0 in 8+20, 0 0', 'F'], ['a paragraph with nothing in it, alone in a cell', cell('<p id=x></p>'), '8+0 in 8+0, 0 0', 'F'], ['in a div in a cell', cell('<div><p id=x>a</p></div>'), '24+20 in 8+52, 16 16', 'F'], ['in a caption', '<table cellpadding=0 cellspacing=0><caption><p id=x>a</p></caption></table>', '24+20, 16 16'],
  ['in a box that is a cell by its style', '<div style="display:table-cell"><p id=x>a</p></div>', '24+20, 16 16', 'F'], ['in an inline-block', '<div style="display:inline-block"><p id=x>a</p></div>', '24+20, 16 16'], ['in a float', '<div style="float:left"><p id=x>a</p></div>', '24+20, 16 16'],
  ['a body without a margin', '<body style="margin:0"><p id=x>a</p>', '0+20, 0 16', 'F'], ['it floats', '<p id=x style="float:left">a</p>', '8+20, 0 16', 'F'], ['in a shadow tree of the body', '<body><div id=host><template shadowrootmode=open><p id=x>a</p></template></div>', '16+20, 16 16', 'F'],
];
// How high the body is that fills the window (Quirks Mode 3.7), and the page: less the margins that came through it. Firefox does not have the quirk.
const block = '<div id=x style="margin:20px 0;height:10px"></div>';
const BODIES = [
  ['a paragraph', '<p id=x>a</p>', '8+20, body 8+276, page 300', 'CS'], ['a block with margins', block, '20+10, body 20+260, page 300', 'CS'], ['text and that', 'b' + block, '48+10, body 8+272, page 300', 'CS'], ['that and text', block + 'b', '20+10, body 20+272, page 300', 'CS'], ['one with nothing in it', '<div id=x style="margin:20px 0"></div>', '20+0, body 20+272, page 300', 'S'], ['other margins, and none of the body', '<body style="margin:0"><div id=x style="margin:30px 0 40px;height:10px"></div>', '30+10, body 30+230, page 300', 'CS'],
  ['a body with larger ones', '<body style="margin:30px">' + block, '30+10, body 30+240, page 300', 'CS'], ['a border', '<body style="border:1px solid">' + block, '29+10, body 8+284, page 300', 'CS'], ['padding above', '<body style="padding-top:1px">' + block, '29+10, body 8+272, page 300', 'CS'], ['padding below', '<body style="padding-bottom:1px">' + block, '20+10, body 20+272, page 300', 'CS'], ['a flow-root', '<body style="display:flow-root">' + block, '28+10, body 8+284, page 300', 'CS'],
  ['a flex container', '<body style="display:flex"><div id=x style="margin:20px 0;height:10px">a</div>', '28+10, body 8+284, page 300', 'CS'], ['a grid', '<body style="display:grid"><div id=x style="margin:20px 0;height:10px">a</div>', '28+10, body 8+284, page 300', 'CS'], ['a body that says overflow', '<body style="overflow:auto">' + block, '20+10, body 20+260, page 300', 'CS'], ['a negative margin above', '<div id=x style="margin-top:-20px;height:30px"></div>', '-12+30, body -12+304, page 300', 'CS'],
  ['a negative margin below', '<div id=x style="margin-bottom:-20px;height:30px"></div>', '8+30, body 8+304, page 312', 'CS'], ['a float', '<div id=x style="float:left;margin:20px;height:10px">a</div>', '28+10, body 8+284, page 300', 'CS'], ['more than the window', '<div id=x style="margin:20px 0;height:400px"></div>', '20+400, body 20+400, page 440'], ['nearly as high as the window', '<div id=x style="margin:20px 0;height:270px"></div>', '20+270, body 20+270, page 310'],
  ['a least height', '<body style="min-height:100px">' + block, '20+10, body 20+260, page 300', 'CS'], ['a larger least height', '<body style="min-height:400px">' + block, '20+10, body 20+400, page 428'], ['a largest height', '<body style="max-height:100px">' + block, '20+10, body 20+260, page 300', 'S'], ['a height', '<body style="height:100px">' + block, '20+10, body 20+100, page 300'], ['margins of the html element', '<html style="margin:10px 0"><body>' + block, '30+10, body 30+240, page 300', 'CS'],
  ['padding of the html element', '<html style="padding:10px 0"><body>' + block, '30+10, body 30+240, page 300', 'CS'], ['a height of the html element', '<html style="height:150px"><body>' + block, '20+10, body 20+110, page 300', 'C'], ['blocks in one another', '<div style="margin-top:12px"><div style="margin-top:25px">' + block + '</div></div>', '25+10, body 25+255, page 300', 'CS'], ['it floats', '<body style="float:left">' + block, '28+10, body 8+50, page 300'],
  ['a least height of the html element', '<html style="min-height:400px"><body>' + block, '20+10, body 20+360, page 400', 'C'], ['a largest one', '<html style="max-height:100px"><body>' + block, '20+10, body 20+60, page 300', 'C'], ['its height and a larger least one', '<html style="height:150px;min-height:200px"><body>' + block, '20+10, body 20+160, page 300', 'C'],
  ['it is positioned', '<body style="position:absolute">' + block, '28+10, body 8+50, page 300'], ['nothing in it', '<div id=x></div>', '8+0, body 8+284, page 300', 'CS'],
];
// How high a box is whose height is a percentage of nothing nearer than the window (3.5).
const full = '<div id=x style="height:100%"></div>', st = (css, html = full) => `<style>${css}</style>${html}`;
const PERCENT = [
  ['all of it', full, '284'], ['half of it, in a block', '<div><div id=x style="height:50%"></div></div>', '142'], ['a body without a margin', st('body{margin:0}'), '300'], ['padding of the body', st('body{margin:0;padding:10px}'), '280'], ['a border of the body', st('body{margin:0;border:10px solid}'), '280'], ['margins of the html element', st('html{margin:10px}'), '264'],
  ['its padding', st('html{padding:10px}'), '264'], ['its border', st('html{border:10px solid}'), '264'], ['its height and margins', st('html{height:100%;margin:10px}'), '284'], ['its height and padding', st('html{height:150px;padding:10px}'), '134'], ['the same, of its border box', st('html{height:150px;padding:10px;box-sizing:border-box}'), '114'],
  ['a height of the body', st('body{height:100%;margin:10px}'), '300'], ['half a height of the body', st('body{height:50%}'), '150'], ['larger margins of the body', st('body{margin:120px 0}'), '60'], ['no room is left', st('body{margin:160px 0}'), '0'], ['margins in percent', st('body{margin:10%}'), '220'], ['padding in percent', st('body{margin:0;padding:10%}'), '220'],
  ['a body on a line', st('body{display:inline}html{margin:10px}'), '280'], ['a body that is a flow-root', st('body{display:flow-root}'), '284'], ['a body that floats', st('body{float:left}', '<div id=x style="height:100%">a</div>'), '300', 'CS'], ['a body that is moved', st('body{position:relative}'), '284'], ['a body that is positioned', st('body{position:absolute}'), '0'],
  ['the blocks around it have margins', '<div style="margin:20px;padding:5px">' + full + '</div>', '284'], ['a table', '<table id=x height=100%><tr><td>a</table>', '284'], ['in a table', '<table height=100%><tr><td>' + full + '</table>', '278'], ['in a float', '<div style="float:left"><div id=x style="height:100%">a</div></div>', '284'],
  ['an inline-block', '<span id=x style="display:inline-block;height:100%">a</span>', '284'], ['a text area', '<textarea id=x style="height:100%"></textarea>', '284'], ['a frame', '<iframe id=x style="height:100%;border:0"></iframe>', '284', 'CF'], ['a canvas', '<canvas id=x style="height:50%"></canvas>', '142', 'CF'], ['its border box', '<div id=x style="height:100%;box-sizing:border-box;border:5px solid"></div>', '284'],
  ['in a flex container', '<div style="display:flex"><div id=x style="height:100%">a</div></div>', '20'], ['positioned', '<div id=x style="position:absolute;height:100%"></div>', '300'], ['in a scroller', '<div style="overflow:auto">' + full + '</div>', '284'], ['in a fieldset', '<fieldset style="padding:0;margin:0;border:0">' + full + '</fieldset>', '284', 'CS'],
  ['a calculation', '<div id=x style="height:calc(100% - 10px)"></div>', '274', 'CS'], ['a least height', '<div id=x style="min-height:100%"></div>', '284', 'CS'], ['a largest height', '<div id=x style="height:200px;max-height:50%"></div>', '142', 'CS'],
];
// How high a box is that is stretched down (CSS Sizing 4 4.2) in a body that fills the window or the html element. Firefox has no such height: it is `auto` there.
const up = '<div id=x style="height:stretch"></div>', floats = '<div id=x style="height:stretch;float:left">a</div>', onLine = '<b id=x style="height:stretch;display:inline-block">a</b>';
const STRETCHED = [
  ['a block', up, '284', 'CS'], ['a float', floats, '284', 'CS'], ['an inline-block', onLine, '284', 'CS'], ['a flex container', '<div id=x style="height:stretch;display:flex">a</div>', '284', 'CS'], ['a table', '<table id=x style="height:stretch"><tr><td>a</table>', '284', 'CS'],
  ['a block in an html element with a height', st('html{height:150px}', up), '134', 'CS'], ['a float there', st('html{height:150px}', floats), '134', 'CS'], ['an inline-block there', st('html{height:150px}', onLine), '134', 'CS'],
  ['an html element of 100% with margins', st('html{height:100%;margin:10px}', up), '284', 'CS'], ['one with padding and a border', st('html{padding:10px;border:5px solid}', up), '254', 'CS'], ['with a height and padding', st('html{height:150px;padding:10px}', up), '134', 'CS'],
  ['with a least height', st('html{min-height:400px}', up), '384', 'CS'], ['with a largest one', st('html{max-height:100px}', up), '84', 'CS'], ['with a height and a larger least one', st('html{height:150px;min-height:200px}', up), '184', 'CS'],
  ['with a least height of twice the window', st('html{min-height:200%}', up), '584', 'CS'], ['margins, padding and a border of the body', st('body{margin:20px;padding:10px;border:1px solid}', up), '238', 'CS'], ['half a height of the body', st('body{height:50%}', up), '150', 'CS'],
  ['a least height of the body', st('body{min-height:400px}', up), '400', 'CS'], ['of its border box', st('body{min-height:400px;box-sizing:border-box;padding:10px}', up), '380', 'CS'], ['a largest height of the body', st('body{max-height:100px}', up), '100', 'CS'],
  ['a body that floats', st('body{float:left}', up), '0'], ['a positioned body', st('body{position:absolute}', up), '0'], ['a body that is a flow-root', st('body{display:flow-root}', up), '284', 'CS'], ['a flex body', st('body{display:flex}', up), '284', 'CS'],
  ['its own margins', '<div id=x style="height:stretch;margin:10px 0"></div>', '284', 'CS'], ['those of a float', '<div id=x style="height:stretch;float:left;margin:10px 0">a</div>', '264', 'CS'], ['in a block in the body', '<div>' + up + '</div>', '0'], ['a float in one', '<div>' + floats + '</div>', '20'],
  ['on a line in a span', '<span>' + onLine + '</span>', '284', 'CS'], ['a least height', '<div id=x style="min-height:stretch"></div>', '284', 'CS'], ['a largest height', '<div id=x style="height:1000px;max-height:stretch"></div>', '284', 'CS'], ['no room is left', st('body{margin:200px 0}', up), '0'],
];
// What a body and an html element say of the window and of the page (CSSOM View 6): clientWidth, clientHeight, scrollWidth, scrollHeight.
const high = '<div id=x style="height:400px"></div>';
const WINDOW = [
  ['less than the window', '<div id=x style="height:10px"></div>', 'body 400 300 400 300, html 400 300 400 300', 'CS'], ['more than it', high, 'body 400 300 400 416, html 400 416 400 416'], ['and wider', '<div id=x style="height:400px;width:500px"></div>', 'body 400 300 508 416, html 400 416 508 416'], ['a body without a margin', st('body{margin:0}', high), 'body 400 300 400 400, html 400 400 400 400'], ['a lower body', st('body{height:100px}', high), 'body 400 300 400 408, html 400 300 400 408', 'CS'], ['one that says overflow', st('body{height:100px;overflow:auto}', high), 'body 400 300 400 408, html 400 300 400 408', 'CS'],
  ['one that scrolls itself', st('body{height:100px;overflow:auto}html{overflow:hidden}', high), 'body 400 300 384 400, html 400 300 400 300', 'CS'], ['one with padding and a border', st('body{padding:20px;border:3px solid}', high), 'body 400 300 400 462, html 400 462 400 462'], ['margins of the html element', st('html{margin:10px}', high), 'body 400 300 400 436, html 380 416 380 416', 'CS'], ['a body that is not shown', st('body{display:none}', high), 'body 400 300 400 300, html 400 300 400 300', 'CS'], ['a page that is not shown', st('html{display:none}', high), 'body 400 300 400 300, html 0 0 0 0'],
];

// A page in a frame of 400 by 300 px, of `html` as a file has it: without a doctype in quirks mode.
const quirksPage = (html, doctype = '') => {
  const frame = document.getElementById('quirks') ?? document.body.appendChild(Object.assign(document.createElement('iframe'), { id: 'quirks', scrolling: 'no', style: 'width: 400px; height: 300px; border: 0' }));
  const d = frame.contentDocument;
  d.open(); d.write(`${doctype}<style>* { line-height: 20px !important }</style>${html}`); d.close();
  return d;
};
const px = (v) => Math.round(v * 10) / 10;
const from = (e) => { const r = e.getBoundingClientRect(); return `${px(r.top)}+${px(r.height)}`; };
const sizes = (e) => [e.clientWidth, e.clientHeight, e.scrollWidth, e.scrollHeight].join(' ');
const quirksKinds = {
  margins: (d) => { const x = d.getElementById('x') ?? d.getElementById('host').shadowRoot.getElementById('x'), s = d.defaultView.getComputedStyle(x), c = x.closest('td, th'); return `${from(x)}${c ? ` in ${from(c)}` : ''}, ${px(parseFloat(s.marginTop))} ${px(parseFloat(s.marginBottom))}`; },
  bodies: (d) => `${from(d.getElementById('x'))}, body ${from(d.body)}, page ${d.scrollingElement.scrollHeight}`,
  percent: (d) => `${px(d.getElementById('x').getBoundingClientRect().height)}`,
  stretched: (d) => quirksKinds.percent(d),
  window: (d) => `body ${sizes(d.body)}, html ${sizes(d.documentElement)}`,
};

globalThis.quirksRows = () => {
  let wrong = '';
  for (const [kind, rows] of Object.entries({ margins: MARGINS, bodies: BODIES, percent: PERCENT, stretched: STRETCHED, window: WINDOW })) for (const [name, html, expected] of rows) {
    let said; try { said = quirksKinds[kind](quirksPage(html)); } catch (e) { said = String(e); }
    if (said !== expected) wrong += `${kind}, ${name}: ${said}, expected ${expected}\n`;
  }
  return wrong || 'ok';
};

// The same pages with a doctype have none of it.
globalThis.standardRows = () => {
  const row = (rows, name) => rows.find((r) => r[0] === name)[1], doctype = '<!doctype html>', said = [];
  for (const name of ['a paragraph first', 'with nothing in it', 'alone in a cell', 'a paragraph with nothing in it, last in a cell']) said.push(quirksKinds.margins(quirksPage(row(MARGINS, name), doctype)));
  for (const name of ['a block with margins', 'one with nothing in it']) said.push(quirksKinds.bodies(quirksPage(row(BODIES, name), doctype)));
  for (const name of ['all of it', 'its height and margins', 'a height of the body', 'in a table']) said.push(quirksKinds.percent(quirksPage(row(PERCENT, name), doctype)));
  for (const name of ['more than it', 'a lower body', 'one that scrolls itself', 'a body that is not shown', 'a page that is not shown']) said.push(quirksKinds.window(quirksPage(row(WINDOW, name), doctype)));
  return said.join('\n');
};

// What a script changes beside a paragraph, in it and around it: after each step it stands, and has the margins, that it has in a page that was made so; and so with the body's height.
globalThis.quirksSteps = () => {
  const d = quirksPage('<div id=a></div><p id=x>a</p><table cellpadding=0 cellspacing=0><td id=c>b<p id=y>a</p></td></table>'), $ = (id) => d.getElementById(id);
  const now = () => [...d.querySelectorAll('p, td')].map((e) => { const s = d.defaultView.getComputedStyle(e); return `${from(e)} ${px(parseFloat(s.marginTop))} ${px(parseFloat(s.marginBottom))}`; }).join('; ') + `; ${from(d.body)}; ${d.body.scrollHeight}`;
  const x = $('x'), y = $('y'), c = $('c'), a = $('a'), text = d.createTextNode(''), spaces = d.createTextNode(' ');
  const steps = {
    'as it is': () => {},
    'what was before it goes': () => a.remove(),
    'white space comes before it': () => x.before(spaces),
    'which is a text now': () => { spaces.data = 'text'; },
    'and white space again': () => { spaces.data = '\n'; },
    'and has nothing': () => { spaces.data = ''; },
    'and a letter': () => { spaces.data = 'a'; },
    'the text goes': () => spaces.remove(),
    'a comment comes': () => x.before(d.createComment('text')),
    'an element comes before the comment': () => d.body.prepend(a),
    'it goes behind the paragraph': () => x.after(a),
    'another paragraph comes first': () => x.before(d.createElement('p')),
    'it has a text': () => { x.previousElementSibling.textContent = 'b'; },
    'the text is white space': () => { x.previousElementSibling.firstChild.data = ' '; },
    'a break comes to it': () => x.previousElementSibling.append(d.createElement('br')),
    'the paragraph goes into it': () => x.previousElementSibling.append(x),
    'and out of it': () => d.body.prepend(x),
    'a text comes behind the one in the cell': () => y.after(text),
    'it has a letter': () => { text.data = 'c'; },
    'it goes before it': () => y.before(text),
    'the cell has nothing before it': () => { text.remove(); c.firstChild.data = ' '; },
    'and nothing in it': () => { y.textContent = ''; },
    'and a text before it': () => { c.firstChild.data = 'b'; },
    'the paragraph takes the place of all that': () => c.replaceChildren(y),
    'its text is said by innerHTML': () => { y.innerHTML = 'text'; },
    'all of the body anew': () => { d.body.innerHTML = '\n<p>a</p><p>b</p>'; },
    'the body has a class that says a margin': () => { d.head.append(Object.assign(d.createElement('style'), { textContent: '.m { margin: 30px 0 } .n p { margin-top: 1em }' })); d.body.className = 'm'; },
    'and one for the paragraphs': () => { d.body.className = 'n'; },
    'and none': () => { d.body.className = ''; },
  };
  let wrong = '';
  for (const [name, step] of Object.entries(steps)) {
    step(); const found = now(), html = d.documentElement;
    const copy = html.cloneNode(true); html.replaceWith(copy); const fresh = now(); copy.replaceWith(html); now();
    if (found !== fresh) wrong += `${name}: ${found} (and a new one ${fresh})\n`;
  }
  return wrong || 'ok';
};

// A box of 100% and a float that is stretched, in a page whose frame, body and html element change: at once as high as in a page that was made so.
globalThis.quirksHeights = () => {
  const d = quirksPage('<div><div id=x style="height:100%"></div></div><b id=y style="float:left;height:stretch">a</b>'), h = () => ['x', 'y'].map((id) => px(d.getElementById(id).getBoundingClientRect().height)).join('/'), frame = d.defaultView.frameElement, root = d.documentElement, said = [h()];
  for (const step of [() => { d.body.style.margin = '20px'; }, () => { d.body.style.padding = '5px 0'; }, () => { root.style.borderTop = '3px solid'; }, () => { frame.style.height = '200px'; }, () => { root.style.height = '100px'; }, () => { root.style.height = ''; d.body.style.position = 'relative'; },
    () => { d.body.style.cssText = ''; root.style.cssText = ''; }, () => { frame.style.height = '300px'; }]) { step(); said.push(h()); }
  return said.join(' ');
};
