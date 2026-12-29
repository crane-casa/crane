// Where the boxes of a multi-column container are (CSS Multi-column Layout 1, CSS Fragmentation 3; GitHub #1372): a row is the style of a container that is
// 320px wide, what is in it, and the client rectangles of each element with an attribute `t`, from the container's corner: one for each column that it is in.
// A is a line of 20px, B a block of 30px. (tests/html/flex512_columns_test.zig.)
// Chrome 160, Firefox 162 and Safari 27.3 have the same on 36 of the 45 rows. Firefox knows no `-webkit-column-*`, `orphans`, `widows` or `break-before: column`,
// and moves a row of a grid whole: 7 rows. Safari has one piece more, of no height, of the box above a heading across the columns: 3 rows.
const A = 'a<br>';
const B = (name, style = '') => '<div t=' + name + ' style="height: 30px; ' + style + '"></div>';
const C3 = 'columns: 3; column-gap: 10px';
const C2 = 'columns: 2; column-gap: 20px';
globalThis.columnRows = [
  ['columns: 3; column-gap: 10px', B('a') + B('b') + B('c'), '320x30: a 0,0,100,30 | b 110,0,100,30 | c 220,0,100,30'],
  ['columns: 100px; column-gap: 10px', B('a') + B('b') + B('c'), '320x30: a 0,0,100,30 | b 110,0,100,30 | c 220,0,100,30'],
  ['columns: 100px 2; column-gap: 10px', B('a') + B('b') + B('c'), '320x45: a 0,0,155,30 | b 0,30,155,15 + 165,0,155,15 | c 165,15,155,30'],
  ['column-width: 5em; font-size: 20px', B('a') + B('b') + B('c'), '320x45: a 0,0,150,30 | b 0,30,150,15 + 170,0,150,15 | c 170,15,150,30'],
  ['columns: 2; font-size: 20px', B('a') + B('b'), '320x30: a 0,0,150,30 | b 170,0,150,30'],
  ['columns: 2; column-gap: 5%', B('a') + B('b'), '320x30: a 0,0,152,30 | b 168,0,152,30'],
  ['-webkit-column-count: 2; -webkit-column-gap: 20px', B('a') + B('b'), '320x30: a 0,0,150,30 | b 170,0,150,30'],
  ['column-count: auto; column-width: auto; column-gap: 20px', B('a') + B('b'), '320x60: a 0,0,320,30 | b 0,30,320,30'],
  [C3 + '; height: 40px; column-fill: auto', B('a') + B('b') + B('c'), '320x40: a 0,0,100,30 | b 0,30,100,10 + 110,0,100,20 | c 110,20,100,20 + 220,0,100,10'],
  [C3 + '; height: 40px', B('a') + B('b'), '320x40: a 0,0,100,20 + 110,0,100,10 | b 110,10,100,10 + 220,0,100,20'],
  [C3 + '; height: 20px; column-fill: auto', B('a') + B('b') + B('c'), '320x20: a 0,0,100,20 + 110,0,100,10 | b 110,10,100,10 + 220,0,100,20 | c 330,0,100,20 + 440,0,100,10'],
  [C3 + '; max-height: 35px', B('a') + B('b') + B('c') + B('d') + B('e'), '320x35: a 0,0,100,30 | b 0,30,100,5 + 110,0,100,25 | c 110,25,100,10 + 220,0,100,20 | d 220,20,100,15 + 330,0,100,15 | e 330,15,100,20 + 440,0,100,10'],
  [C3 + '; direction: rtl', B('a') + B('b') + B('c'), '320x30: a 220,0,100,30 | b 110,0,100,30 | c 0,0,100,30'],
  [C2 + '; padding: 5px; border: 1px solid', B('a') + B('b'), '332x42: a 6,6,150,30 | b 176,6,150,30'],
  // Lines.
  [C2, '<p t=p>' + A.repeat(4) + '</p>', '320x40: p 0,0,150,40 + 170,0,150,40'],
  [C2, '<p t=p>' + A.repeat(5) + '</p>', '320x60: p 0,0,150,60 + 170,0,150,40'],
  [C2 + '; orphans: 3; widows: 1', '<p t=p>' + A.repeat(4) + '</p>', '320x60: p 0,0,150,60 + 170,0,150,20'],
  [C2 + '; orphans: 1; widows: 3', '<p t=p>' + A.repeat(4) + '</p>', '320x60: p 0,0,150,60 + 170,0,150,60'],
  [C2, '<p t=p style="orphans: 1; widows: 1">' + A.repeat(3) + '</p>', '320x40: p 0,0,150,40 + 170,0,150,20'],
  // The names of a break.
  [C3, B('a') + B('b', 'break-before: column'), '320x30: a 0,0,100,30 | b 110,0,100,30'],
  [C3, B('a', 'break-after: column') + B('b'), '320x30: a 0,0,100,30 | b 110,0,100,30'],
  [C3, B('a') + B('b', 'break-before: page'), '320x20: a 0,0,100,20 + 110,0,100,10 | b 110,10,100,10 + 220,0,100,20'],
  [C3, B('a') + B('b', 'page-break-before: always'), '320x20: a 0,0,100,20 + 110,0,100,10 | b 110,10,100,10 + 220,0,100,20'],
  [C3, B('a') + B('b') + B('c', 'break-before: avoid') + B('d'), '320x40: a 0,0,100,30 | b 0,30,100,10 + 110,0,100,20 | c 110,20,100,20 + 220,0,100,10 | d 220,10,100,30'],
  [C3, B('a') + B('b') + B('c', 'break-before: avoid-column') + B('d'), '320x40: a 0,0,100,30 | b 0,30,100,10 + 110,0,100,20 | c 110,20,100,20 + 220,0,100,10 | d 220,10,100,30'],
  [C3 + '; height: 40px; column-fill: auto', B('a') + B('b', 'break-inside: avoid') + B('c'), '320x40: a 0,0,100,30 | b 110,0,100,30 | c 110,30,100,10 + 220,0,100,20'],
  [C3 + '; height: 40px; column-fill: auto', B('a') + B('b', 'break-inside: avoid-column') + B('c'), '320x40: a 0,0,100,30 | b 110,0,100,30 | c 110,30,100,10 + 220,0,100,20'],
  [C3 + '; height: 40px; column-fill: auto', B('a') + B('b', 'page-break-inside: avoid') + B('c'), '320x40: a 0,0,100,30 | b 110,0,100,30 | c 110,30,100,10 + 220,0,100,20'],
  [C3 + '; height: 40px; column-fill: auto', B('a') + B('b', 'break-inside: avoid-page') + B('c'), '320x40: a 0,0,100,30 | b 0,30,100,10 + 110,0,100,20 | c 110,20,100,20 + 220,0,100,10'],
  // A heading across.
  [C2, B('a') + B('b') + '<h2 t=h style="column-span: all; margin: 10px 0; height: 20px"></h2>' + B('c') + B('d'), '320x100: a 0,0,150,30 | b 170,0,150,30 | h 0,40,320,20 | c 0,70,150,30 | d 170,70,150,30'],
  [C2, '<section t=s>' + B('a') + '<h2 t=h style="column-span: all; margin: 0; height: 20px"></h2>' + B('b') + '</section>', '320x50: s 0,0,150,15 + 170,0,150,15 + 0,35,150,15 + 170,35,150,15 | a 0,0,150,15 + 170,0,150,15 | h 0,15,320,20 | b 0,35,150,15 + 170,35,150,15'],
  [C2, B('a') + '<h2 t=h style="-webkit-column-span: all; margin: 0; height: 20px"></h2>' + B('b'), '320x50: a 0,0,150,15 + 170,0,150,15 | h 0,15,320,20 | b 0,35,150,15 + 170,35,150,15'],
  // What a page has in columns.
  [C3 + '; height: 40px; column-fill: auto', B('a') + '<img t=i width=20 height=30 style="display: block" alt="">' + B('b'), '320x40: a 0,0,100,30 | i 110,0,20,30 | b 110,30,100,10 + 220,0,100,20'],
  [C3 + '; height: 40px; column-fill: auto', B('a') + '<button t=x style="display: block; box-sizing: border-box; width: 50px; height: 30px"></button>' + B('b'), '320x40: a 0,0,100,30 | x 110,0,50,30 | b 110,30,100,10 + 220,0,100,20'],
  [C3 + '; height: 40px; column-fill: auto', B('a') + '<ul t=u style="margin: 0; padding: 0 0 0 20px"><li t=l>a</li><li t=m>a</li></ul>', '320x40: a 0,0,100,30 | u 110,0,100,40 | l 130,0,80,20 | m 130,20,80,20'],
  [C3 + '; height: 40px; column-fill: auto', B('a') + '<div t=f style="display: flex">' + B('x', 'flex: 1') + B('y', 'flex: 1; height: 50px') + '</div>' + B('b'), '320x40: a 0,0,100,30 | f 0,30,100,10 + 110,0,100,40 | x 0,30,50,10 + 110,0,50,20 | y 50,30,50,10 + 160,0,50,40 | b 220,0,100,30'],
  [C3 + '; height: 40px; column-fill: auto', B('a') + '<div t=g style="display: grid; grid-template-columns: 1fr 1fr">' + B('x') + B('y') + B('z') + '</div>', '320x40: a 0,0,100,30 | g 0,30,100,10 + 110,0,100,40 + 220,0,100,10 | x 0,30,50,10 + 110,0,50,20 | y 50,30,50,10 + 160,0,50,20 | z 110,20,50,20 + 220,0,50,10'],
  [C3 + '; height: 40px; column-fill: auto', B('a') + '<div t=o style="overflow: auto; height: 30px">' + B('x') + B('y') + '</div>', '320x40: a 0,0,100,30 | o 110,0,100,30 | x 110,0,100,30 | y 110,30,100,30'],
  [C3 + '; height: 40px; column-fill: auto', B('a') + '<div t=f style="float: left; width: 20px; height: 30px"></div>' + B('b'), '320x40: a 0,0,100,30 | f 0,30,20,10 + 110,0,20,20 | b 0,30,100,10 + 110,0,100,20'],
  [C3 + '; height: 40px; column-fill: auto', B('a') + '<div t=r style="position: relative; height: 30px"><i t=p style="position: absolute; right: 0; top: 15px; width: 10px; height: 10px"></i></div>', '320x40: a 0,0,100,30 | r 0,30,100,10 + 110,0,100,20 | p 200,5,10,10'],
  [C3 + '; height: 40px; column-fill: auto; position: relative', B('a') + B('b') + '<i t=p style="position: absolute; right: 0; bottom: 0; width: 10px; height: 10px"></i>', '320x40: a 0,0,100,30 | b 0,30,100,10 + 110,0,100,20 | p 310,30,10,10'],
  // Columns that a box has not.
  ['display: flex; columns: 3', B('a', 'width: 20px') + B('b', 'width: 20px'), '320x30: a 0,0,20,30 | b 20,0,20,30'],
  ['display: grid; columns: 3; column-gap: 0', B('a') + B('b'), '320x60: a 0,0,320,30 | b 0,30,320,30'],
  // In boxes that are as wide as their contents.
  ['display: inline-block; width: auto; ' + C2, B('a', 'width: 40px') + B('b', 'width: 30px'), '100x30: a 0,0,40,30 | b 60,0,30,30'],
  ['float: left; width: auto; columns: 50px; column-gap: 10px', B('a', 'width: 40px') + B('b', 'width: 30px'), '50x60: a 0,0,40,30 | b 0,30,30,30'],
];
globalThis.columnsOf = ([style, inner]) => {
  const c = document.createElement('div');
  c.setAttribute('style', 'width: 320px; font: 10px/20px monospace; ' + style);
  c.innerHTML = inner;
  for (const p of c.querySelectorAll('p')) p.style.margin = 0;
  document.body.appendChild(c);
  const o = c.getBoundingClientRect();
  const round = v => Math.round(v * 10) / 10 + 0;
  const said = [...c.querySelectorAll('[t]')].map(e => e.getAttribute('t') + ' ' + [...e.getClientRects()].map(r => [r.left - o.left, r.top - o.top, r.width, r.height].map(round).join(',')).join(' + '));
  c.remove();
  return round(o.width) + 'x' + round(o.height) + ': ' + said.join(' | ');
};
// What else a page asks of boxes in columns, and after a change of what is in them.
globalThis.columnsAsked = () => {
  const out = [];
  const c = document.createElement('div');
  c.style.cssText = 'position: absolute; left: 100px; top: 50px; width: 320px; height: 40px; column-fill: auto; font: 10px/20px monospace; ' + C3;
  c.innerHTML = '<div id=a style="height: 30px"></div><div id=b style="height: 60px"></div><div id=d style="height: 90px">x</div>';
  document.body.appendChild(c);
  const [a, b, d] = c.children;
  const at = (x, y) => { const e = document.elementFromPoint(100 + x, 50 + y); return e === c ? 'c' : e && e.id || (e && e.localName); };
  const sizes = e => [e.offsetLeft, e.offsetTop, e.offsetWidth, e.offsetHeight, e.clientWidth, e.clientHeight, e.scrollWidth, e.scrollHeight].join(' ');
  out.push('b ' + sizes(b), 'd ' + sizes(d), 'c ' + sizes(c));
  out.push('at ' + [at(50, 20), at(50, 35), at(105, 20), at(150, 20), at(260, 5), at(260, 20), at(370, 20)].join(' '));
  out.push('style ' + getComputedStyle(b).height + ' ' + getComputedStyle(b).width + ' ' + getComputedStyle(c).columnCount + ' ' + getComputedStyle(c).columnGap);
  // A line of a text, in which column and which of them there.
  const text = document.createElement('div');
  text.style.cssText = 'width: 320px; font: 10px/20px monospace; ' + C2;
  text.innerHTML = 'a<br>a<br>a<span>b</span><br><span>c<br>d</span><br>e';
  document.body.appendChild(text);
  const from = text.getBoundingClientRect();
  const places = rects => [...rects].filter(r => r.width > 0).map(r => Math.floor((r.left - from.left) / 170) + '/' + Math.floor((r.top - from.top) / 20)).join(' ');
  out.push('lines ' + [...text.querySelectorAll('span')].map(e => places(e.getClientRects())).join(' | '));
  const range = document.createRange();
  range.setStart(text.childNodes[2], 0);
  range.setEnd(text.lastChild, 1);
  const around = range.getBoundingClientRect();
  out.push('range ' + places(range.getClientRects()) + ', lines ' + Math.floor((around.top - from.top) / 20) + ' to ' + Math.ceil((around.bottom - from.top) / 20));
  text.remove();
  const box = d.getBoundingClientRect();
  out.push('around d ' + [box.left - 100, box.top - 50, box.width, box.height].map(v => Math.round(v)).join(' '));
  a.style.height = '50px';
  out.push('b ' + sizes(b), 'c ' + sizes(c));
  b.remove();
  out.push('d ' + sizes(d), 'rects ' + d.getClientRects().length);
  c.style.columnCount = 1;
  out.push('d ' + sizes(d), 'rects ' + d.getClientRects().length, 'c ' + sizes(c));
  c.style.columnCount = 'auto';
  out.push('d ' + sizes(d), 'c ' + sizes(c));
  c.remove();
  return out.join('\n');
};
// What a transform moves in columns: a box in several of them goes as one, about a point of all of it from where its first piece begins, whatever was read
// before of how far it can be scrolled.
globalThis.columnsMoved = () => {
  const out = [];
  const c = document.createElement('div');
  c.style.cssText = 'position: absolute; left: 100px; top: 50px; width: 600px; height: 100px; columns: 3; column-gap: 0; column-fill: auto';
  c.innerHTML = '<div style="height: 60px"></div><div id=m><div id=n style="height: 70px"></div><div id=o style="height: 50px; break-inside: avoid"></div></div>';
  document.body.appendChild(c);
  const [m, n, o] = ['m', 'n', 'o'].map(id => document.getElementById(id));
  const round = v => Math.round(v * 100) / 100 + 0;
  const rects = e => [...e.getClientRects()].map(r => [r.left - 100, r.top - 50, r.width, r.height].map(round).join(',')).join(' + ');
  const all = () => 'm ' + rects(m) + ' | n ' + rects(n) + ' | o ' + rects(o);
  const at = (x, y) => { const e = document.elementFromPoint(100 + x, 50 + y); return e === c ? 'c' : e && e.id || (e && e.localName); };
  for (const how of ['scale(.5)', 'translate(10%, 10%)', 'rotate(90deg)']) {
    m.style.transform = how;
    out.push(how + ': ' + all());
    const wide = m.scrollWidth + ' ' + m.scrollHeight;
    const again = all();
    out.push(again === out[out.length - 1].slice(how.length + 2) ? 'the same after ' + wide : 'other after ' + wide + ': ' + again);
  }
  m.style.transform = 'scale(.5)';
  m.style.transformOrigin = '0 0';
  out.push('from its corner: ' + all(), 'at ' + [at(50, 70), at(50, 90), at(110, 40), at(110, 65), at(210, 50)].join(' '));
  n.style.height = '30px';
  out.push('n is less high: ' + all());
  c.remove();
  return out.join('\n');
};
globalThis.columns = () => {
  const wrong = [];
  for (const row of columnRows) {
    const said = columnsOf(row);
    if (said !== row[2]) wrong.push(row[0] + ' { ' + row[1] + ' }\n    is     ' + said + '\n    wanted ' + row[2]);
  }
  return wrong.length === 0 ? 'ok' : wrong.join('\n');
};
// A book that is read a page at a time: columns as wide as the box, which shows one of them.
globalThis.columnsTurned = () => {
  const out = [];
  const c = document.createElement('div');
  c.style.cssText = 'width: 300px; height: 100px; overflow: hidden; columns: 300px; column-gap: 20px; column-fill: auto; font: 10px/20px monospace; position: relative';
  c.innerHTML = Array.from({ length: 42 }, (_, i) => '<p style="margin: 0; height: 20px">' + i + '</p>').join('');
  document.body.appendChild(c);
  const from = c.getBoundingClientRect();
  const shown = () => { const e = document.elementFromPoint(from.left + 5, from.top + 5); return e.textContent.length < 3 ? e.textContent : e.localName; };
  const say = what => out.push(what + ': ' + [c.scrollLeft, c.scrollTop].join(',') + ' shows ' + shown());
  out.push('sizes ' + [c.clientWidth, c.scrollWidth, c.clientHeight, c.scrollHeight].join(' '));
  c.children[17].scrollIntoView(); say('to 17');
  c.scrollLeft = 640; say('to the third');
  c.children[41].scrollIntoView({ block: 'nearest', inline: 'nearest' }); say('to the last');
  c.scrollTo(1e6, 1e6); say('as far as it goes');
  c.children[3].scrollIntoView({ inline: 'center' }); say('to 3');
  c.children[20].focus(); say('no focus');
  c.children[22].tabIndex = 0; c.children[22].focus(); say('focus of 22');
  c.children[22].style.height = '45px'; say('22 is higher');
  out.push('22 ' + [...c.children[22].getClientRects()].map(r => [r.left - from.left, r.top - from.top, r.width, r.height].join(',')).join(' + ') + ' offset ' + [c.children[22].offsetLeft, c.children[22].offsetTop].join(','));
  c.style.width = '260px'; c.style.columnWidth = '260px'; say('a narrower one');
  out.push('sizes ' + [c.clientWidth, c.scrollWidth].join(' '));
  c.remove();
  return out.join('\n');
};
// Rows of columns, one below the other (`column-height`, `column-wrap`: CSS Multi-column Layout 2 4.2, 4.4), as a script changes what makes them.
globalThis.columnsBelow = () => {
  const out = [];
  const c = document.createElement('div');
  c.style.cssText = 'width: 200px; columns: 2 / 50px; column-gap: 0; font: 10px/20px monospace; position: relative';
  c.innerHTML = '<p t=a style="margin: 0; height: 50px"></p><p t=b style="margin: 0; height: 50px"></p><p t=d style="margin: 0; height: 50px"></p>';
  document.body.appendChild(c);
  const d = c.lastChild;
  const say = what => {
    const from = c.getBoundingClientRect();
    const at = document.elementFromPoint(from.left + 105, from.top + 65);
    out.push(what + ': ' + c.offsetHeight + ' | ' + [...d.getClientRects()].map(r => [r.left - from.left, r.top - from.top, r.width, r.height].join(',')).join(' + ') + ' | ' + (c.contains(at) ? at.getAttribute('t') : 'none') + ' | ' + getComputedStyle(c).columnWrap);
  };
  say('as it comes');
  c.style.columnWrap = 'nowrap'; say('nowrap');
  c.style.columns = '2 / 50px'; say('columns again');
  c.style.rowGap = '20px'; say('a gap of 20');
  c.style.columnHeight = '30px'; say('columns of 30');
  c.style.columnHeight = 'auto'; say('of no height');
  c.style.height = '50px'; say('the box has one');
  c.style.columnWrap = 'wrap'; say('wrap');
  c.style.height = ''; c.style.columns = 'auto'; c.style.columnHeight = '60px'; say('a height alone');
  out.push([CSS.supports('column-wrap: wrap'), CSS.supports('column-wrap', 'nowrap'), CSS.supports('column-wrap: 1'), 'columnWrap' in c.style].join(' '));
  c.style.columns = '3 / 1em'; out.push([c.style.columns, c.style.columnWrap].join(' ; '));
  c.style.columnWrap = 'nowrap'; out.push([c.style.columns, c.style.columnWrap].join(' ; '));
  c.remove();
  return out.join('\n');
};
