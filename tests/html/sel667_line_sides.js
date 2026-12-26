// Where a line begins and ends (GitHub #1449): the spaces that hang behind it, the sides of the inline boxes on it, and which of those have room there.
// (tests/html/sel667_line_sides_test.zig; a browser runs it as it stands.)
//
// Lengths are in letters and px, "3+9" for three letters and 9 px: Chrome 160 and Firefox 162 have all of these, but where a row says otherwise.
globalThis.sidesPlace = () => { const at = document.createElement('div'); at.style.cssText = 'position: absolute; left: 0; top: 0; font: 16px/20px monospace'; document.body.append(at); return at; };
globalThis.lengths = (at) => { at.innerHTML = '<i>' + 'x'.repeat(100) + '</i>'; const w = at.firstChild.getBoundingClientRect().width / 100; at.innerHTML = ''; return (s) => { const [l, px] = `${s}`.split('+').map(Number); return l * w + (px || 0); }; };
// Each line of `div`: where it begins, and its letters.
globalThis.linesIn = (div) => {
  const o = div.getBoundingClientRect(), lines = [], walk = document.createTreeWalker(div, NodeFilter.SHOW_TEXT), r = document.createRange();
  for (let t; (t = walk.nextNode());) for (let i = 0; i < t.length; i++) {
    r.setStart(t, i); r.setEnd(t, i + 1);
    const b = [...r.getClientRects()].find((c) => c.width > 0), last = lines.at(-1); if (!b) continue;
    const line = Math.round((b.top + b.height / 2 - o.top - 10) / 20);
    if (last?.line === line) last.text += t.data[i]; else lines.push({ line, x: b.left - o.left, text: t.data[i] });
  }
  return lines;
};
globalThis.lineSides = () => {
  const at = sidesPlace(), px = lengths(at), wrong = [], F = (w) => `<i style="float: right; width: ${w}px; height: 4px"></i>`;
  // The width, what is in it, its lines ("|" between them) and the boxes of `<u>` ("left width line").
  const rows = {
    'a padding before a space': ['11+4', 'aaa bbb ccc<u style="padding-left: 9px"> dd</u>', 'aaa bbb|ccc dd', '3 3+9 1'],
    'one that has room': ['11+9', 'aaa bbb ccc<u style="padding-left: 9px"> dd</u>', 'aaa bbb ccc|dd', '11 0+9 0, 0 2 1'],
    'a margin': ['11+4', 'aaa bbb ccc<u style="margin-left: 9px"> dd</u>', 'aaa bbb|ccc dd', '3+9 3 1'],
    'a border': ['11+4', 'aaa bbb ccc<u style="border-left: 9px solid"> dd</u>', 'aaa bbb|ccc dd', '3 3+9 1'],
    'before a break': ['11+4', 'aaa bbb ccc<u style="padding-left: 9px"><br>dd</u>', 'aaa bbb|ccc|dd', '3 0+9 1, 0 2 2'],
    'before a wbr': ['11+4', 'aaa bbb ccc<u style="padding-left: 9px"><wbr>dd</u>', 'aaa bbb|cccdd', '3 2+9 1'],
    'before a kept space': ['11+4', 'aaa bbb ccc<u style="padding-left: 9px; white-space: pre-wrap"> dd</u>', 'aaa bbb|ccc dd', '3 3+9 1'],
    'before a kept break': ['11+4', '<s style="white-space: pre-wrap">aaa bbb ccc<u style="padding-left: 9px">\ndd</u></s>', 'aaa bbb|ccc|dd', '3 0+9 1, 0 2 2'],
    'behind a space': ['11+4', 'aaa bbb ccc <u style="padding-left: 9px"> dd</u>', 'aaa bbb ccc|dd', '0 2+9 1', 'Firefox: the line ends before "ccc"'],
    'behind a space, before a break': ['11+4', 'aaa bbb ccc <u style="padding-left: 9px"><br>dd</u>', 'aaa bbb|ccc|dd', '3 0+9 1, 0 2 2'],
    'behind a space, and room for all but that': ['11+4', 'aaa bbb cc <u style="padding-left: 9px"><br>dd</u>', 'aaa bbb cc|dd', '10 0+9 0, 0 2 1'],
    'behind a hyphen, before a break': ['11+4', 'aaa bbb-cc-<u style="padding-left: 9px"><br>dd</u>', 'aaa bbb-|cc-|dd', '3 0+9 1, 0 2 2'],
    'behind a wbr, before a break': ['11+4', 'aaa bbb<wbr>cccc<wbr><u style="padding-left: 9px"><br>dd</u>', 'aaa bbbcccc|dd', '0 0+9 1, 0 2 2'],
    'behind an image, before a break': ['11+4', 'aaa bbb<img width=38 height=5><u style="padding-left: 9px"><br>dd</u>', 'aaa bbb|dd', '0+38 0+9 1, 0 2 2', 'Safari; Chrome and Firefox: the image stays'],
    'behind an image that no line has room for': ['4', '<img width=60 height=5><u style="padding-left: 9px"> dd</u>', 'dd', '0 2+9 1'],
    'behind a long word': ['5+2', '<s style="overflow-wrap: anywhere">aaaaaaaaaaaaaaa<u style="padding-left: 9px"> dd</u></s>', 'aaaaa|aaaaa|aaaaa|dd', '0 2+9 3'],
    'behind a word that is parted where nothing else is': ['5+2', '<s style="overflow-wrap: anywhere">aaaaa<u style="padding-left: 9px"> dd</u></s>', 'aaaaa|dd', '0 2+9 1'],
    'and before a break': ['5+2', '<s style="overflow-wrap: anywhere">aaaaa<u style="padding-left: 9px"><br>dd</u></s>', 'aaaaa|dd', '0 0+9 1, 0 2 2', 'Firefox: the last letter goes to the next line'],
    'behind such a word that is behind a space': ['5+2', '<s style="overflow-wrap: anywhere">aa aaa<u style="padding-left: 9px"> dd</u></s>', 'aa|aaa|dd', '3 0+9 1, 0 2 2'],
    'behind an image and a space, before a break': ['11+4', 'aaa bbb<img width=38 height=5> <u style="padding-left: 9px"><br>dd</u>', 'aaa bbb|dd', '0+38 0+9 1, 0 2 2', 'Chrome and Firefox: the image stays; Safari: so does the padding'],
    'behind an image that does not wrap': ['11+4', '<s style="white-space: nowrap">aaa bbb<img width=38 height=5><u style="padding-left: 9px"><br>dd</u></s>', 'aaa bbb|dd', '7+38 0+9 0, 0 2 1'],
    'of two boxes': ['11+4', 'aaa bbb ccc<u style="padding-left: 2px"><b style="padding-left: 7px; font: inherit"> dd</b></u>', 'aaa bbb|ccc dd', '3 3+9 1'],
    'one box ends, another begins': ['11+4', 'aaa bbb <b style="padding-right: 4px; font: inherit">ccc</b><u style="padding-left: 4px"> dd</u>', 'aaa bbb|ccc dd', '3+4 3+4 1'],
    'taken back by a margin': ['11+4', 'aaa bbb ccc<u style="padding-left: 9px"><b style="margin-left: -9px; font: inherit"> dd</b></u>', 'aaa bbb ccc|dd', '11 0 0, 0 2 1'],
    'with a float behind it': ['11+4', `aaa bbb ccc<u style="padding-left: 9px">${F(4)} dd</u>`, 'aaa bbb|ccc dd', '3 3+9 1'],
    'nothing else on the line': ['3', '<u style="padding-left: 40px"> dd</u>', 'dd', '0 2+40 0'],
    'before a block': ['11+4', 'aaa bbb ccc<u style="padding-left: 9px"><div>dd</div></u>', 'aaa bbb|ccc|dd', '3 0+9 1, 0 11+4 2, 0 0 3', 'Chrome: 9 px between "ccc" and the block'],
    // An inline box with nothing but a float in it stays on the line that it is met on.
    'an empty box with a float': ['11+4', `aaa bbb <u style="padding: 0 5px">${F(4)}</u>dddd`, 'aaa bbb|dddd', '7 0+10 0'],
    'with one that has no room there': ['11+4', `aaa bbb <u style="padding: 0 5px">${F(60)}</u>dddd`, 'aaa bbb|dddd', '7 0+10 0'],
    'with two': ['11+4', `aaa bbb <u style="padding: 0 5px">${F(4)}${F(4)}</u>dddd`, 'aaa bbb|dddd', '7 0+10 0'],
    'with spaces around it': ['11+4', `aaa bbb <u style="padding: 0 5px"> ${F(4)} </u>dddd`, 'aaa bbb|dddd', '7 0+10 0'],
    'behind a float': ['11+4', `aaa bbb ${F(4)}<u style="padding: 0 5px"></u>dddd`, 'aaa bbb|dddd', '7 0+10 0'],
    'behind a break': ['11+4', `aaa bbb<br><u style="padding: 0 5px">${F(4)}</u>dddd`, 'aaa bbb|dddd', '0 0+10 1'],
    // The box of an inline element goes from where its content begins to where that ends.
    'a padding in it, where its line ends': ['10+4', '<u>aaaa <b style="padding: 0 5px; font: inherit">bbb</b> cccccc</u>', 'aaaa bbb|cccccc', '0 8+10 0, 0 6 1'],
    'where its line begins': ['10+4', '<u>aaaa <b style="padding: 0 5px; font: inherit">bbbbbbb</b> cccccc</u>', 'aaaa|bbbbbbb|cccccc', '0 4 0, 0 7+10 1, 0 6 2'],
    'a margin and a border': ['10+4', '<u>aaaa <b style="margin: 0 5px; border: 1px solid; font: inherit">bbb</b> cccccc</u>', 'aaaa bbb|cccccc', '0 8+12 0, 0 6 1'],
    'two boxes deep': ['10+4', '<u>aaaa <s><b style="padding: 0 5px; font: inherit">bbb</b></s> cccccc</u>', 'aaaa bbb|cccccc', '0 8+10 0, 0 6 1'],
    'a box that goes on': ['10+4', '<u>aaaa <b style="padding: 0 5px; font: inherit">bbb cccccc</b></u>', 'aaaa bbb|cccccc', '0 8+5 0, 0 6+5 1'],
    'an empty box where its line ends': ['10+4', '<u>aaaa bbb<b style="padding: 0 5px; font: inherit"></b> cccccc</u>', 'aaaa bbb|cccccc', '0 8+10 0, 0 6 1'],
    'a break in a box': ['10+4', '<u>aaaa <b style="padding: 0 5px; font: inherit"><br></b>cccccc</u>', 'aaaa|cccccc', '0 4+10 0, 0 6 1'],
    'a negative margin before it': ['20', '<u><b style="margin-left: -6px; font: inherit">word</b></u>', 'word', '0 4+-6 0'],
    'behind it': ['20', '<u><b style="margin-right: -6px; font: inherit">word</b></u>', 'word', '0 4+-6 0'],
    'on both sides': ['20', 'a <u>b<b style="margin: 0 -3px; font: inherit">word</b></u>', 'a bword', '2 5+-6 0'],
    'and more behind it': ['20', '<u><b style="margin-left: -6px; font: inherit">word</b>b</u>', 'wordb', '0 5+-6 0'],
    'of an empty box': ['20', 'a <u>a<b style="margin: 0 -3px; font: inherit"></b></u>', 'a a', '2 1+-6 0'],
    'more than there is': ['20', 'a <u><b style="margin: 0 -30px; font: inherit">word</b></u>', 'a word', '2 0 0'],
    'of an image': ['20', '<u><img style="margin: 0 -3px" width=20 height=10></u>', '', '0 0+14 0'],
  };
  const near = (a, b) => Math.abs(a - b) < 0.6;
  for (const [name, [width, html, text, boxes]] of Object.entries(rows)) {
    at.innerHTML = `<div style="width: ${px(width)}px">${html}</div>`;
    const div = at.firstChild, o = div.getBoundingClientRect(), lines = linesIn(div).map((l) => l.text.trim()).join('|');
    if (lines !== text) wrong.push(`${name}: ${lines}, not ${text}`);
    // (Chrome has a rectangle for each piece of a text.)
    const got = [];
    for (const r of div.querySelector('u').getClientRects()) { const line = Math.floor((r.top + r.height / 2 - o.top) / 20), last = got.at(-1); if (last?.line === line) { last.l = Math.min(last.l, r.left - o.left); last.r = Math.max(last.r, r.right - o.left); } else got.push({ l: r.left - o.left, r: r.right - o.left, line }); }
    const want = boxes.split(', ').map((b) => b.split(' ')).map(([l, w, line]) => ({ l: px(l), w: Math.max(0, px(w)), line: +line }));
    if (got.length !== want.length || want.some((b, i) => !near(b.l, got[i].l) || !near(b.w, got[i].r - got[i].l) || b.line !== got[i].line)) wrong.push(`${name}: ${got.map((b) => `${b.l.toFixed(1)} ${(b.r - b.l).toFixed(1)} ${b.line}`).join(', ')}, not ${want.map((b) => `${b.l.toFixed(1)} ${b.w.toFixed(1)} ${b.line}`).join(', ')}`);
  }
  at.remove(); return wrong.join('\n') || 'ok';
};
// Each line of a text whose spaces are kept, in a block with every `text-align`, by a model of CSS Text 4 4.3.2: the spaces that a line is wrapped behind hang, so the line is set without them; those
// at the end of the text or before a line break in it are set with the line as far as it has room for them. Nothing scrolls to any of them (in Firefox something does).
globalThis.keptSpaces = (seed, count) => {
  const rand = () => { seed = (seed + 0x6D2B79F5) | 0; let t = Math.imul(seed ^ (seed >>> 15), 1 | seed); t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t; return ((t ^ (t >>> 14)) >>> 0) / 4294967296; }, pick = (l) => l[Math.floor(rand() * l.length)];
  const at = sidesPlace(), px = lengths(at), letter = px(1), wrong = [];
  for (let i = 0; i < count && wrong.length < 5; i++) {
    const wide = pick([6, 7, 9, 12]), part = pick([0, 0.4, 0.9]), room = (wide + part) * letter, rtl = rand() < 0.3, align = pick(['left', 'right', 'center', 'start', 'end']);
    let text = ''; for (let k = 0, n = 1 + Math.floor(rand() * 6); k < n; k++) text += 'abcdefgh'[k % 8].repeat(1 + Math.floor(rand() * 6)) + (rand() < 0.2 ? pick(['\n', ' \n', '  \n']) : ' '.repeat(pick([1, 1, 1, 2, 3])));
    if (rand() < 0.5) text = text.trimEnd();
    // Its lines, in letters: what is on each, and how many spaces are behind that, which count where the line is not wrapped there.
    const lines = [];
    for (const paragraph of text.replace(/\n$/, '').split('\n')) {
      let own = '';
      for (const word of paragraph.match(/\S+ */g) ?? ['']) { if (own && (own + word.trimEnd()).length > wide + part) { lines.push([own, true]); own = ''; } own += word; }
      lines.push([own, false]);
    }
    at.innerHTML = `<div style="width: ${room}px; white-space: pre-wrap; text-align: ${align}; overflow: auto" dir=${rtl ? 'rtl' : 'ltr'}><span></span></div>`;
    const div = at.firstChild; div.firstChild.textContent = text;
    const side = align === 'start' ? rtl ? 'right' : 'left' : align === 'end' ? rtl ? 'left' : 'right' : align;
    const got = linesIn(div).filter((l) => l.text.trim()), o = div.getBoundingClientRect();
    const want = lines.filter(([own]) => own).map(([own, wrapped]) => {
      const letters = own.trimEnd().length * letter, behind = wrapped ? 0 : Math.min((own.length - own.trimEnd().length) * letter, room - letters), slack = room - letters - behind;
      return (side === 'left' ? 0 : side === 'right' ? slack : slack / 2) + (rtl ? behind : 0);
    });
    // (Where the letters of each line begin: in a right-to-left block its spaces are to their left.)
    const r = document.createRange(), t = div.firstChild.firstChild, starts = []; let from = 0;
    for (const [own] of lines) { if (own) { const first = text.indexOf(own.trimEnd(), from); r.setStart(t, first); r.setEnd(t, first + 1); starts.push(r.getBoundingClientRect().left - o.left); from = first + own.trimEnd().length; } }
    if (got.length !== want.length || starts.some((x, k) => Math.abs(x - want[k]) > 0.6)) wrong.push(`${JSON.stringify(text)}, ${wide + part} letters wide, ${align}${rtl ? ', rtl' : ''}: ${starts.map((x) => x.toFixed(1))}, not ${want.map((x) => x.toFixed(1))}`);
    else if (div.scrollWidth > Math.round(room)) wrong.push(`${JSON.stringify(text)}, ${wide + part} letters wide, ${align}: scrolls to ${div.scrollWidth}`);
  }
  at.remove(); return wrong.join('\n') || 'ok';
};
// And in a text area, which keeps its spaces: where the first line begins is asked by the letter that a point is nearest to.
globalThis.areaLines = () => {
  const at = sidesPlace(), px = lengths(at), wrong = [], letter = px(1);
  for (const [align, begins] of [['left', [0, 0]], ['right', ['0.4', '0.4']], ['center', ['0.2', '0.2']], ['end', ['0.4', '0.4']]]) {
    at.innerHTML = `<textarea style="display: block; box-sizing: border-box; width: ${px('10.4')}px; height: 40px; margin: 0; padding: 0; border: 0; font: inherit; overflow: hidden; resize: none; text-align: ${align}">aaaaaaaaaa bbbbbbbbbb</textarea>`;
    // The middle of a letter parts the place before it from the one behind it.
    begins.forEach((begin, line) => { for (const k of [2, 7]) for (const side of [-1, 1]) {
      const found = document.caretPositionFromPoint(px(begin) + (k + 0.5) * letter + side, line * 20 + 10), want = line * 11 + k + (side > 0 ? 1 : 0);
      if (found?.offset !== want) wrong.push(`${align}, line ${line}, letter ${k}${side < 0 ? ' left' : ' right'}: ${found?.offset}, not ${want}`);
    } });
  }
  at.remove(); return wrong.join('\n') || 'ok';
};
// A float that comes right behind a line break, with nothing but the ends of the elements around it before the next word: it is at the top of the next line, and the words go
// round it. (An old page has its pictures so, as `<font>Title<br><img align=left></font>`.)
globalThis.floatsBehindBreaks = () => {
  const at = sidesPlace(), px = lengths(at), wrong = [], P = (side) => `<canvas width=40 height=30 style="float: ${side}"></canvas>`;
  // What is in a box of twelve letters, where the picture is, and the lines: their letters and where they begin, in px. Then the height of the box.
  const rows = {
    'in the element of the break': [`<b>aaaa<br>${P('left')}</b>bbbb cccc dddd`, '0 20', 'aaaa 0|bbbb 40|cccc 40|dddd 0', 80],
    'to the right': [`<b>aaaa<br>${P('right')}</b>bbbb cccc dddd`, '12-40 20', 'aaaa 0|bbbb 0|cccc 0|dddd 0', 80],
    'in two elements': [`<a><b>aaaa<br>${P('left')}</b></a>bbbb cccc dddd`, '0 20', 'aaaa 0|bbbb 40|cccc 40|dddd 0', 80],
    'with spaces around it': [`<b>aaaa<br> ${P('left')} </b> bbbb cccc dddd`, '0 20', 'aaaa 0|bbbb 40|cccc 40|dddd 0', 80],
    'in an element of its own': [`aaaa<br><b>${P('left')}</b>bbbb cccc dddd`, '0 20', 'aaaa 0|bbbb 40|cccc 40|dddd 0', 80],
    'behind a break of the text': [`<b style="white-space: pre-line">aaaa\n${P('left')}</b>bbbb cccc dddd`, '0 20', 'aaaa 0|bbbb 40|cccc 40|dddd 0', 80],
    'with a padding behind it': [`<b style="padding-right: 6px">aaaa<br>${P('left')}</b>bbbb cccc dddd`, '0 20', 'aaaa 0|bbbb 46|cccc 40|dddd 0', 80],
    'two of them': [`<b>aaaa<br>${P('left')}${P('right')}</b>bbb cccc dddd`, '0 20', 'aaaa 0|bbb 40|cccc dddd 0', 70],
    'with nothing behind it': [`<b>aaaa<br>${P('left')}</b>`, '0 20', 'aaaa 0', 50],
    'with a block behind it': [`<b>aaaa<br>${P('left')}</b><p style="margin: 0">bbbb cccc dddd</p>`, '0 20', 'aaaa 0|bbbb 40|cccc 40|dddd 0', 80],
  };
  for (const [name, [html, place, lines, height]] of Object.entries(rows)) {
    at.innerHTML = `<div style="display: flow-root; width: ${px(12)}px">${html}</div>`;
    const div = at.firstChild, o = div.getBoundingClientRect(), c = at.querySelector('canvas').getBoundingClientRect(), said = [];
    const [x, y] = place.split(' '), wanted = x === '12-40' ? px(12) - 40 : +x;
    if (Math.abs(c.left - o.left - wanted) > 0.6 || Math.abs(c.top - o.top - y) > 0.6) said.push(`the picture is at ${(c.left - o.left).toFixed(1)} ${c.top - o.top}`);
    const found = linesIn(div), all = lines.split('|').map((l) => [l.slice(0, l.lastIndexOf(' ')), +l.slice(l.lastIndexOf(' '))]);
    if (found.length !== all.length || found.some((l, i) => l.text.trim() !== all[i][0] || Math.abs(l.x - all[i][1]) > 0.6)) said.push(found.map((l) => `${l.text.trim()} ${l.x.toFixed(1)}`).join('|'));
    if (Math.abs(o.height - height) > 0.6) said.push(`${o.height} high`);
    if (said.length) wrong.push(`${name}: ${said.join(', ')}`);
  }
  at.remove(); return wrong.join('\n') || 'ok';
};
// Of random elements in one another, with sides: each one's box on a line begins where the first thing in it begins there, and ends where the last one ends, both with their margins.
globalThis.keptBehindEdges = () => {
  const at = sidesPlace(), px = lengths(at), wrong = [], b = (inside, side = 3) => `<b style="padding-left: ${side}px">${inside}</b>`;
  // What is in a box of so many letters whose spaces are kept, how many lines that is, and which of them its element begins on: the spaces behind the start of an element
  // go with what is before them, all of them, and hang (CSS Text 3 4.1.3; UAX #14 LB7).
  const rows = {
    'a word that is too wide': [5, `xxxxxx${b('    yyyy')}`, 2, 0],
    'and a space': [5, `xxxxxx ${b('    yyyy')}`, 2, 0],
    'the spaces alone': [5, `xxxxxx${b('    ')}yyyy`, 2, 0],
    'the spaces alone, at the end': [5, `xxxxxx${b('    ')}`, 1, 0],
    'to the end': [5, `<div style="text-align: end">xxxxxx${b('    yyyy')}</div>`, 2, 0],
    'with a line break behind the spaces': [5, `xxxxxx${b('    <br>yyyy')}`, 2, 0],
    'with a <wbr> behind the spaces': [5, `xxxxxx${b('    <wbr>yyyy')}`, 2, 0],
    'a hyphen before the word': [5, `i-xxxxx-${b('    yyyy')}`, 3, 1],
    'a picture': [5, `<canvas width=${px(6)} height=5></canvas>${b('    yyyy')}`, 3, 1],
    'a word that has room without the edge': [6, `x yyyy${b('    zz')}`, 3, 1],
    'a word that has room, and a wide edge': [6, `x yy${b('    zz', px(2) + 5)}`, 3, 1],
    'no edge': [6, `x yyyy${b('    zz', 0)}`, 2, 0],
    // What stands before a line break needs room for the edge, and not for the spaces that hang behind it.
    'a word that has room, spaces and a line break': [6, `x yy${b('    <br>zz')}`, 2, 0],
    'the edge has no room before the line break': [6, `x yy${b('    <br>zz', px(2) + 5)}`, 3, 1],
    'a word that has room, spaces and the end': [6, `x yy${b('    ')}`, 1, 0],
    'a word that has room, spaces and a block': [6, `x yy${b('    <p style="margin: 0">zz</p>')}`, 2, 0],
    'a word that may be parted': [5, `<div style="overflow-wrap: anywhere">xxxxxxx${b('    <br>yyyy')}</div>`, 3, 1],
    'a word as long as the line': [5, `xxxxx${b('  <br>y')}`, 2, 0],
    'one that may be parted': [5, `<div style="overflow-wrap: anywhere">xxxxx${b('  <br>y')}</div>`, 3, 1],
    'one that may be parted, and a word': [5, `<div style="overflow-wrap: anywhere">xxxxx${b('  yy')}</div>`, 2, 1],
    // An edge behind spaces that hang goes over the end of the line with them (Chrome; in Firefox the line ends before the word, or in it).
    'an edge behind the spaces, and a line break': [5, `<b style="padding-right: 7px">xx xx  </b><i style="padding-left: 3px"><br>y</i>`, 2, 0],
    'behind the spaces of a word that may be parted': [5, `<div style="overflow-wrap: anywhere"><b style="padding-right: 7px">xxxx  </b><i style="padding-left: 3px"><br>y</i></div>`, 2, 0],
  };
  for (const [name, [width, html, lines, first]] of Object.entries(rows)) {
    at.innerHTML = `<div style="width: ${px(width) + 1}px; white-space: pre-wrap">${html}</div>`;
    const said = `${Math.round(at.firstChild.getBoundingClientRect().height / 20)} lines, from line ${Math.floor(at.querySelector('b').getClientRects()[0].top / 20)}`;
    if (said !== `${lines} lines, from line ${first}`) wrong.push(`${name}: ${said} (and not ${lines}, ${first})`);
  }
  at.remove();
  return wrong.join('\n') || 'ok';
};

globalThis.boxesAround = (seed, count) => {
  const rand = () => { seed = (seed + 0x6D2B79F5) | 0; let t = Math.imul(seed ^ (seed >>> 15), 1 | seed); t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t; return ((t ^ (t >>> 14)) >>> 0) / 4294967296; }, pick = (l) => l[Math.floor(rand() * l.length)];
  const words = () => { let text = rand() < 0.4 ? ' ' : ''; for (let i = 0, n = 1 + Math.floor(rand() * 4); i < n; i++) text += (i ? ' ' : '') + 'abcdef'[Math.floor(rand() * 6)].repeat(1 + Math.floor(rand() * 6)); return text + (rand() < 0.4 ? ' ' : ''); };
  const sides = () => { const s = []; for (const [chance, name, values] of [[0.35, 'padding', ['0 5px', '0 0 0 7px', '0 3px 0 0']], [0.2, 'border', ['1px solid', '2px solid']], [0.3, 'margin', ['0 4px', '0 -4px', '0 0 0 -3px', '0 -5px 0 0', '0 6px 0 0']]]) if (rand() < chance) s.push(`${name}: ${pick(values)}`); return s.join('; '); };
  const some = (depth) => { let html = ''; for (let i = 0, n = 1 + Math.floor(rand() * 3); i < n; i++) { const r = rand(); html += r < 0.5 || depth === 3 ? words() : r < 0.55 ? '<br>' : r < 0.6 ? '<img width=14 height=8>' : `<u style="${sides()}">${some(depth + 1)}</u>`; } return html; };
  const at = sidesPlace(), px = lengths(at), wrong = [];
  for (let i = 0; i < count && wrong.length < 5; i++) {
    const html = `<div style="width: ${px(pick([8, 11, 15, 22]))}px">${some(0)}</div>`; at.innerHTML = html;
    const div = at.firstChild, top = div.getBoundingClientRect().top;
    // What `node` has on each line, with its margins where it begins and ends.
    const onLines = (node, rects) => { const lines = new Map(); for (const r of rects) { const line = Math.floor((r.top + r.height / 2 - top) / 20), own = lines.get(line); if (own) { own.l = Math.min(own.l, r.left); own.r = Math.max(own.r, r.right); } else lines.set(line, { l: r.left, r: r.right }); } return lines; };
    const boxOf = (node, which) => {
      if (node.nodeType === 3) { const r = document.createRange(); r.selectNodeContents(node); return onLines(node, [...r.getClientRects()].filter((b) => b.width > 0)); }
      const lines = onLines(node, node.getClientRects()), style = getComputedStyle(node), n = (name) => parseFloat(style[name]) || 0, keys = [...lines.keys()];
      if (keys.length) { lines.get(Math.min(...keys)).l += which === 'margin' ? -n('marginLeft') : n('borderLeftWidth') + n('paddingLeft'); lines.get(Math.max(...keys)).r += which === 'margin' ? n('marginRight') : -n('borderRightWidth') - n('paddingRight'); }
      return lines;
    };
    for (const u of div.querySelectorAll('u')) {
      const inner = boxOf(u, 'content'), children = [...u.childNodes].filter((c) => c.localName !== 'br').map((c) => boxOf(c, 'margin'));
      for (const [line, own] of inner) {
        const there = children.map((c) => c.get(line)).filter(Boolean); if (own.r - own.l < 0.6 || !there.length) continue;
        const l = there[0].l, r = there.at(-1).r;
        // (Margins that take back more than there is leave a box of no width.)
        if (r > l && (Math.abs(own.l - l) > 0.6 || Math.abs(own.r - r) > 0.6)) { wrong.push(`${html}: <u style="${u.getAttribute('style')}">, line ${line}: ${own.l.toFixed(1)} to ${own.r.toFixed(1)}, not ${l.toFixed(1)} to ${r.toFixed(1)}`); break; }
      }
    }
  }
  at.remove(); return wrong.join('\n') || 'ok';
};
