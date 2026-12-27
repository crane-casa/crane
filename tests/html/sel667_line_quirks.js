// How high the lines are in quirks mode, in limited quirks mode and in the other one (Quirks Mode 3.3 and 3.4; GitHub #1434): an old page's row with an image and no text is as high as the
// image. A row is a page - `I` is an image of 30 by 30 px - and then, for each mode, how high its `t` is and where its images, `d` and `i` begin below the top of that: in quirks mode, in limited
// quirks mode where that is another answer, and in no quirks mode. (tests/html/sel667_line_quirks_test.zig; a browser runs it as it stands.)
//
// What a line has below its baseline is what its font says and half of the leading (CSS 2 10.8.1; GitHub #1664): 3.6 px in this one, so that a line of an image of 30 px is 33.6 px high, as in
// Safari 27.3. Chrome 160 counts whole px, 34, and Firefox 162 has 34.4. Safari has the rest too but for a <wbr> alone, the spaces that a <pre> keeps, `display: contents`,
// controls that are of another size there, and `vertical-align: top` and `bottom` beside a text.
//
// But for that Chrome has all of these but the three with an O. A border or a padding at a side of an inline box counts on each line that the box is on, as the specification says and Firefox and Safari have
// it; in Chrome it counts on the line of that side alone. And a text in an element with `display: contents` stands in the inline box around that, whose line height it is, as in Firefox.
// Firefox 162, whose own letters make a line of 19 px for 18, has all but these: there a margin counts too, a border above or below, a space that has collapsed, and a line break in a <pre> behind
// an image, while a soft hyphen and a <wbr> do not, and a list item's lines have its strut where its marker is alone. The specification has the first four as here.
globalThis.lineQuirkRows = [
  ['<div id=t>I</div>', '30 0', null, '33.6 0'],
  ['<div id=t>I I</div>', '33.6 0 0', null, '33.6 0 0'],
  ['<table cellspacing=0 cellpadding=0><tr><td id=t>I</table>', '30 0', null, '33.6 0'],
  ['<table cellspacing=0 cellpadding=0><tr><td id=t>I I</table>', '33.6 0 0', null, '33.6 0 0'],
  ['<table cellspacing=0 cellpadding=0><tr><td id=t><a href="#">I</a></table>', '30 0', null, '33.6 0'],
  ['<table cellspacing=0 cellpadding=0><tr><td id=t><a href="#">I</a>x</table>', '33.6 0', null, '33.6 0'],
  ['<pre id=t>I</pre>', '30 0', null, '34 0'],
  ['<pre id=t>I </pre>', '34 0', null, '34 0'],
  ['<div id=t><i style="display: inline-block; width: 5px; height: 30px"></i></div>', '30', null, '33.6'],
  ['<div id=t><i style="display: inline-block; width: 5px; height: 30px; vertical-align: middle"></i></div>', '30', null, '30'],
  ['<div id=t><i style="display: inline-block; width: 5px; height: 30px; vertical-align: top"></i></div>', '30', null, '30'],
  ['<div id=t><i style="display: inline-block; width: 5px">x</i></div>', '18', null, '18'],
  ['<div id=t><i style="display: inline-block; width: 5px; height: 2px"></i></div>', '2', null, '18'],
  ['<div id=t><input style="height: 30px; box-sizing: border-box"></div>', '30', null, '30'],
  ['<div id=t><button style="height: 30px"></button></div>', '30', null, '30.6'],
  ['<div id=t><iframe height=30></iframe></div>', '34', null, '37.6'],
  ['<div id=t><span></span></div>', '0', null, '0'],
  ['span { margin: 1px } <div id=t><span></span></div>', '0', null, '18'],
  ['span { padding: 1px 0 } <div id=t><span></span></div>', '0', null, '0'],
  ['span { border: 1px solid } <div id=t><span></span></div>', '18', null, '18'],
  ['span { padding-left: 1px } <div id=t><span></span></div>', '18', null, '18'],
  ['span { padding-left: 1px } <div id=t style="line-height: 40px"><span></span></div>', '40', null, '40'],
  ['<div id=t><br></div>', '18', null, '18'],
  ['<div id=t>x<br><br>x</div>', '54', null, '54'],
  ['<div id=t style="line-height: 40px">x</div>', '40', null, '40'],
  ['<div id=t style="line-height: 40px"><span style="line-height: 10px">x</span></div>', '10', null, '40'],
  ['<div id=t style="line-height: 40px"><span style="line-height: 10px">x</span> </div>', '10', null, '40'],
  ['<div id=t style="line-height: 40px"><span style="line-height: 10px">x</span>y</div>', '40', null, '40'],
  ['<div id=t style="font-size: 40px"><span style="font-size: 10px">x</span></div>', '11', null, '47'],
  ['<div id=t style="font-size: 40px"><b><span style="font-size: 10px">x</span></b></div>', '11', null, '47'],
  ['<div id=t style="font-size: 40px"><b>y<span style="font-size: 10px">x</span></b></div>', '47', null, '47'],
  ['<div id=t style="line-height: 40px">I</div>', '30 0', null, '44.6 0'],
  ['<ul><li id=t>I</ul>', '33.6 0', null, '33.6 0'],
  ['<ul style="list-style-position: inside"><li id=t>I</ul>', '33.6 0', null, '33.6 0'],
  ['<ul><li id=t></ul>', '18', null, '18'],
  ['<ul style="line-height: 40px"><li id=t><span style="line-height: 10px">x</span></ul>', '40', null, '40'],
  ['#t::before { content: "" } <div id=t></div>', '0', null, '0'],
  ['#t::before { content: ""; border: solid } <div id=t></div>', '18', null, '18'],
  ['<div id=t style="white-space: pre"> </div>', '18', null, '18'],
  ['<div id=t style="white-space: pre-wrap"><i> </i></div>', '18', null, '18'],
  ['<div id=t style="line-height: 40px"><sub style="font-size: 10px; line-height: 10px">x</sub></div>', '10', null, '40'],
  ['<div id=t><textarea style="height: 30px"></textarea></div>', '30', '36', '39.6'],
  ['<div id=t style="display: flex"><i>I</i></div>', '30 0', null, '33.6 0'],
  ['<div id=t>x<br>I</div>', '48 18', null, '51.6 18'],
  ['<div id=t>I<br>x</div>', '48 0', null, '51.6 0'],
  ['<div id=t>I<br>I</div>', '60 0 30', null, '67.2 0 33.6'],
  ['<div id=t>I<br></div>', '30 0', null, '33.6 0'],
  ['<div id=t><a>x<br>I</a></div>', '48 18', null, '51.6 18'],
  ['<div id=t><a>I<br>x</a></div>', '48 0', null, '51.6 0'],
  ['<div id=t><a>I<br>I</a></div>', '60 0 30', null, '67.2 0 33.6'],
  ['<div id=t><a>x</a><br><a>I</a></div>', '48 18', null, '51.6 18'],
  ['<div id=t><a style="padding-left: 1px">I<br>I</a></div>', '67.2 0 33.6', null, '67.2 0 33.6', 'O'],
  ['<div id=t><a style="padding-right: 1px">I<br>I</a></div>', '67.2 0 33.6', null, '67.2 0 33.6', 'O'],
  ['<div id=t><a style="border: 1px solid; border-width: 1px 0">I</a></div>', '30 0', null, '33.6 0'],
  ['<div id=t><a style="padding: 0 1px">I</a></div>', '33.6 0', null, '33.6 0'],
  ['<div id=t><a style="margin: 0 1px">I</a></div>', '30 0', null, '33.6 0'],
  ['<div id=t><a style="padding: 0 1px"></a>I</div>', '33.6 0', null, '33.6 0'],
  ['<div id=t>I<wbr>I</div>', '30 0 0', null, '33.6 0 0'],
  ['<div id=t>I<wbr></div>', '30 0', null, '33.6 0'],
  ['<div id=t><wbr></div>', '18', null, '18'],
  ['<div id=t>I&shy;</div>', '33.6 0', null, '33.6 0'],
  ['<div id=t>I&nbsp;</div>', '33.6 0', null, '33.6 0'],
  ['<div id=t>I<font size=1>&nbsp;</font></div>', '32.1 0', null, '33.6 0'],
  ['<div id=t> I </div>', '30 0', null, '33.6 0'],
  ['<div id=t><a> I </a> </div>', '30 0', null, '33.6 0'],
  ['<div id=t>I<a> </a>I</div>', '33.6 0 0', null, '33.6 0 0'],
  ['<ul><li id=t>x<br>I</ul>', '51.6 18', null, '51.6 18'],
  ['<ul><li id=t>I<br>I</ul>', '67.2 0 33.6', null, '67.2 0 33.6'],
  ['<ul style="list-style: none"><li id=t>I</ul>', '33.6 0', null, '33.6 0'],
  ['<ul style="list-style: none"><li id=t>I<br>I</ul>', '67.2 0 33.6', null, '67.2 0 33.6'],
  ['<ul style="list-style: none"><li id=t><a>I</a></ul>', '33.6 0', null, '33.6 0'],
  ['<ul><li id=t><div id=d>I</div></ul>', '30 0 0', null, '33.6 0 0'],
  ['<ul style="list-style-position: inside"><li id=t>I<br>I</ul>', '67.2 0 33.6', null, '67.2 0 33.6'],
  ['<ul><li id=t><div id=d>I</div>I</ul>', '60 0 0 30', null, '67.2 0 0 33.6'],
  ['<ul style="list-style-image: url(P)"><li id=t>I</ul>', '33.6 0', null, '33.6 0'],
  ['<pre id=t>I\n</pre>', '30 0', null, '34 0'],
  ['<pre id=t>\nI\nI\n\n</pre>', '79 0 30', null, '86.9 0 34'],
  ['<div id=t style="white-space: pre-wrap">I </div>', '33.6 0', null, '33.6 0'],
  ['<div id=t style="white-space: pre-wrap; width: 32px">I  I</div>', '63.6 0 33.6', null, '67.2 0 33.6'],
  ['<div id=t style="white-space: pre-line">I \nI</div>', '60 0 30', null, '67.2 0 33.6'],
  ['<div id=t><i style="display: inline-block; width: 5px; height: 30px; margin-bottom: -5px"></i></div>', '25', null, '28.6'],
  ['<div id=t><img src="P" width=30 height=30 style="vertical-align: 10px"></div>', '30 0', null, '43.6 0'],
  ['<div id=t><img src="P" width=30 height=30 style="vertical-align: -10px"></div>', '30 0', null, '30 0'],
  ['<div id=t><sub>I</sub></div>', '30 0', null, '33.5 0'],
  ['<div id=t><sup>I</sup></div>', '30 0', null, '39.9 0'],
  ['<div id=t><sub>I</sub>I</div>', '34.2 4.2 0', null, '37.7 4.2 0'],
  ['<div id=t><sub>I</sub>x</div>', '30 0', null, '33.5 0'],
  ['<div id=t><img src="P" width=30 height=30 style="vertical-align: middle">I</div>', '41.3 11.3 0', null, '41.3 11.3 0'],
  ['<div id=t><img src="P" width=30 height=30 style="vertical-align: text-top"></div>', '30 0', null, '30.1 0.1'],
  ['<div id=t><img src="P" width=30 height=30 style="vertical-align: text-bottom"></div>', '30 0', null, '30.1 0'],
  ['<div id=t><img src="P" width=30 height=30 style="vertical-align: top"><img src="P" width=30 height=40 style="vertical-align: bottom"></div>', '40 0 0', null, '40 0 0'],
  ['<div id=t><img src="P" width=30 height=30 style="vertical-align: top">I</div>', '30 0 0', null, '33.6 0 0'],
  ['<div id=t><img src="P" width=30 height=50 style="vertical-align: top">I</div>', '50 0 0', null, '50 0 0'],
  ['<div id=t><span style="line-height: 50px">I</span></div>', '30 0', null, '50 0.4'],
  ['<div id=t><span style="line-height: 50px">I</span>x</div>', '33.6 0', null, '50 0.4'],
  ['<div id=t><span style="line-height: 50px"></span>x</div>', '18', null, '50'],
  ['<div id=t><span style="font-size: 40px">I</span>x</div>', '33.6 0', null, '47 7'],
  ['<div id=t style="line-height: 40px"><a style="line-height: 10px"><br></a></div>', '10', null, '40'],
  ['<div id=t style="line-height: 40px"><a style="line-height: 10px">x<br>y</a></div>', '20', null, '80'],
  ['<div id=t style="line-height: 40px"><a style="line-height: 10px">x</a><br>I</div>', '40 10', null, '84.6 40'],
  ['<div id=t style="line-height: 0">I</div>', '30 0', null, '30 0'],
  ['<div id=t style="line-height: 40px"><span style="display: contents">x</span></div>', '40', null, '40'],
  ['<div id=t style="line-height: 40px"><span style="display: contents; line-height: 10px">x</span></div>', '40', null, '40', 'O'],
  ['<div id=t contenteditable>I</div>', '30 0', null, '33.6 0'],
  ['<div id=t contenteditable></div>', '18', null, '18'],
  ['<div id=t contenteditable><br></div>', '18', null, '18'],
  ['#t::before { content: " " }<div id=t>I</div>', '30 0', null, '33.6 0'],
  ['#t::before { content: "a" }<div id=t>I</div>', '33.6 0', null, '33.6 0'],
  ['#t::after { content: "" }<div id=t>I</div>', '30 0', null, '33.6 0'],
  ['<div id=t><b style="position: absolute">x</b>I</div>', '30 0', null, '33.6 0'],
  ['<div id=t><b style="float: left">x</b>I</div>', '30 0', null, '33.6 0'],
  ['<div id=t><a>I<div id=d style="height: 5px"></div>I</a></div>', '65 0 30 35', null, '72.2 0 33.6 38.6'],
  ['<div id=t><a>x<div id=d style="height: 5px"></div>I</a></div>', '53 18 23', null, '56.6 18 23'],
  ['<button id=t style="padding: 0; border: 0">I</button>', '30 0', null, '32.9 0'],
  ['<fieldset style="margin: 0; padding: 0; border: 0"><legend id=t style="padding: 0">I</legend></fieldset>', '30 0', null, '33.6 0'],
  ['<div id=t><i style="display: inline-block">I</i></div>', '30 0', null, '33.6 0'],
  ['<div id=t><i style="display: inline-block">I</i>x</div>', '33.6 0', null, '33.6 0'],
  ['<div id=t><input type=checkbox style="margin: 0"></div>', '13', null, '18'],
  ['<div id=t><label><input type=checkbox style="margin: 0"></label></div>', '13', null, '18'],
  ['<div id=t><input style="height: 10px; border: 0; padding: 0"></div>', '10', null, '18'],
  ['<div id=t><select></select></div>', '19', null, '19.3'],
  ['<div id=t><video height=30></video></div>', '30', null, '33.6'],
  ['<div id=t><svg height=30></svg></div>', '30', null, '33.6'],
  ['<div id=t><canvas height=30></canvas></div>', '30', null, '33.6'],
  ['<div id=t style="width: 40px">word I</div>', '48 18', null, '51.6 18'],
  ['<div id=t style="width: 40px"><a>word I word</a></div>', '66 18', null, '69.6 18'],
  ['<div id=t style="width: 40px">I I</div>', '60 0 30', null, '67.2 0 33.6'],
  ['<div id=t style="width: 40px"><a>I I</a></div>', '60 0 30', null, '67.2 0 33.6'],
  ['<table cellspacing=0 cellpadding=0><tr height=1><td id=t>I<td>x</table>', '30 0', null, '33.6 0'],
  ['<div id=t style="display: inline-block; line-height: 40px">I</div>', '30 0', null, '44.6 0'],
  ['<center id=t><font size=5>I</font></center>', '30 0', null, '35.4 0'],
  ['<div id=t><nobr>I</nobr></div>', '30 0', null, '33.6 0'],
  ['<div id=t><a href=x>I<br><font size=1>x</font></a></div>', '41 0', null, '51.6 0'],
  ['<div id=t style="display: grid"><i>I</i></div>', '30 0', null, '33.6 0'],
  ['<div id=t style="columns: 2">I</div>', '30 0', null, '33.6 0'],
  ['<div id=t style="overflow: hidden"><i id=i style="float: left">I</i></div>', '30 0 0', null, '33.6 0 0'],
  ['<div id=t style="line-height: 40px"><i id=i style="line-height: 10px; padding: 3px">x</i></div>', '10 -6.9', null, '40 8.1'],
  ['<div id=t style="line-height: 40px"><i id=i style="line-height: 10px; padding: 3px"></i>I</div>', '30 12.7 0', null, '44.6 12.7 0'],
  // What is in a link at the top of its line, or at the bottom, is there with it (GitHub #1540).
  ['<div id=t>x<a style="vertical-align: top">I</a></div>', '30 0', null, '33.6 0'],
  ['<div id=t><a style="vertical-align: top">I</a></div>', '30 0', null, '33.6 0'],
  ['<div id=t>x<a style="vertical-align: bottom">I</a></div>', '30 0', null, '33.6 0'],
  ['<div id=t>x<a style="vertical-align: top">y<b style="vertical-align: 10px">z</b></a></div>', '28', null, '28'],
  ['<div id=t style="line-height: 40px">x<a style="vertical-align: top; line-height: 10px">I</a></div>', '40 0', null, '40 0'],
  ['<div id=t style="line-height: 10px">x<a style="vertical-align: top; line-height: 40px">I</a></div>', '30 0', null, '44.6 0'],
];
globalThis.lineQuirks = (rows = lineQuirkRows) => {
  const image = '<img src="data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAACklEQVR4nGMAAQAABQABDQottAAAAABJRU5ErkJggg==" width=30 height=30>', wrong = [], frames = [];
  for (const doctype of ['', '<!DOCTYPE HTML PUBLIC "-//W3C//DTD HTML 4.01 Transitional//EN" "http://www.w3.org/TR/html4/loose.dtd">', '<!doctype html>']) {
    const f = document.createElement('iframe'); f.style.cssText = 'width: 300px; height: 200px; border: 0'; document.body.append(f); const d = f.contentDocument; d.open(); d.write(`${doctype}<style id=style></style><body style="margin: 0; font: 16px/normal serif">`); d.close(); frames.push(f);
  }
  const page = (d, row) => { const [, style, body] = /^([^<]*)([^]*)$/.exec(row); d.getElementById('style').textContent = style; d.body.innerHTML = body.replace(/(?<=^|>|\s|[a-z];|x|\n)I(?=$|<|\s|&|I|\n)/g, image); };
  const said = (d) => { const r = d.getElementById('t').getBoundingClientRect(); return [r.height, ...[...d.body.querySelectorAll('img, #d, #i')].map((e) => e.getBoundingClientRect().top - r.top)].map((n) => Math.round(n * 10) / 10 + 0).join(' '); };
  for (const [row, quirks, limited, standards] of rows) [quirks, limited ?? quirks, standards].forEach((want, i) => { page(frames[i].contentDocument, row); const got = said(frames[i].contentDocument); if (got !== want) wrong.push(`${['quirks', 'limited quirks', 'no quirks'][i]} ${row}: ${got}, not ${want}`); });
  for (const f of frames) f.remove();
  return wrong.slice(0, 60).join('\n') || 'ok';
};
// A line's height follows what comes to stand on it and what goes, in the two quirks modes.
globalThis.lineQuirkSteps = () => {
  const said = [];
  for (const doctype of ['', '<!DOCTYPE HTML PUBLIC "-//W3C//DTD HTML 4.01 Transitional//EN" "http://www.w3.org/TR/html4/loose.dtd">']) {
    const f = document.createElement('iframe'); document.body.append(f); const d = f.contentDocument; d.open(); d.write(`${doctype}<body style="margin: 0; font: 16px/normal serif"><div id=t style="line-height: 40px"><a id=a style="line-height: 10px"><img id=i width=30 height=30></a></div><p id=p style="margin: 0">x`); d.close();
    const [t, a, i, p] = ['t', 'a', 'i', 'p'].map((id) => d.getElementById(id)), now = (name) => said.push(`${name}: ${t.offsetHeight} ${p.offsetTop}`), text = d.createTextNode('');
    now('an image'); a.append(text); now('an empty text'); text.data = 'x'; now('a word'); text.data = ' '; now('a space that collapses'); text.data = '\xa0'; now('one that does not'); t.append(text); now('beside the link'); text.data = ''; now('nothing');
    a.style.paddingLeft = '1px'; now('a padding'); a.style.lineHeight = '50px'; now('a higher line'); a.style.paddingLeft = ''; now('no padding'); i.after(d.createElement('br')); now('a br behind it'); a.lastChild.before('x'); now('a word before that'); i.remove(); now('no image'); a.firstChild.remove(); now('a br alone'); a.firstChild.remove(); now('nothing at all');
    f.remove();
  }
  return said.slice(0, said.length / 2).join() === said.slice(said.length / 2).join() ? said.slice(0, said.length / 2).join('\n') : said.join('\n');
};
