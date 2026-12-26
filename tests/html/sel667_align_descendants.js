// Where a block stands that is in an element which aligns what is in it (HTML 15.2 "align descendants"; GitHub #1489): how far to the right each box with a name (`n`)
// begins in a room of 600 px, and how wide it is. (tests/html/sel667_align_descendants_test.zig; a browser runs it as it stands.) Chrome 160 and Firefox 162 say the same
// but where a row says otherwise.
globalThis.alignRows = () => {
  const B = (style, inner = 'x', tag = 'div', attrs = '') => `<${tag} n ${attrs} style="height: 10px; ${style}">${inner}</${tag}>`, W = 'width: 100px;';
  return {
    'in center': [`<center>${B(W)}</center>`, '250 100'],
    'a table in center': [`<center><table n cellspacing=0 cellpadding=0 style="width: 100px"><tr><td>x</table></center>`, '250 100'],
    'a table in center, by its contents': [`<center><table n cellspacing=0 cellpadding=0><tr><td>xx</table></center>`, '290.4 19.3'],
    'div align=center': [`<div align=center>${B(W)}</div>`, '250 100'],
    'div align=middle': [`<div align=middle>${B(W)}</div>`, '250 100'],
    'div align=right': [`<div align=right>${B(W)}</div>`, '500 100'],
    'div align=left in center': [`<center><div align=left>${B(W)}</div></center>`, '0 100'],
    'h2 align=center': [`<h2 align=center>${B(W)}</h2>`, '0 100'], // Firefox: in the middle.
    'in a cell': [`<table cellspacing=0 cellpadding=0 width=300><tr><td align=center>${B(W)}</table>`, '100 100'],
    'in a row': [`<table cellspacing=0 cellpadding=0 width=300><tr align=right><td>${B(W)}</table>`, '200 100'],
    'in a th': [`<table cellspacing=0 cellpadding=0 width=300><tr><th>${B(W)}</table>`, '0 100'],
    'a table in a cell': [`<table cellspacing=0 cellpadding=0 width=300><tr><td align=center><table n cellspacing=0 cellpadding=0 width=100><tr><td>x</table></table>`, '100 100'],
    'by text-align': [`<div style="text-align: center">${B(W)}</div>`, '0 100'],
    'with margins': [`<center>${B(W + 'margin: 0 20px 0 40px')}</center>`, '260 100'],
    'with margins, right': [`<div align=right>${B(W + 'margin: 0 20px 0 40px')}</div>`, '480 100'],
    'with an auto margin': [`<center>${B(W + 'margin-left: auto')}</center>`, '500 100'],
    'with the other': [`<center>${B(W + 'margin-right: auto')}</center>`, '0 100'],
    'with both': [`<div align=right>${B(W + 'margin: auto')}</div>`, '250 100'],
    'too wide': [`<center>${B('width: 900px')}</center>`, '0 900'],
    'too wide, right': [`<div align=right>${B('width: 900px')}</div>`, '0 900'],
    'as wide': [`<center>${B('')}</center>`, '0 600'],
    'in one in it': [`<center><div style="width: 50%" n>${B(W)}</div></center>`, '150 300 | 250 100'],
    'a float': [`<center>${B(W + 'float: left')}</center>`, '0 100'],
    'beside a float': [`<center><b style="float: left; width: 50px; height: 30px"></b><div n style="width: 100px; overflow: hidden">x</div></center>`, '275 100'],
    'a flex container': [`<center>${B(W + 'display: flex')}</center>`, '250 100'],
    'a picture': [`<center><img n width=100 height=10 style="display: block"></center>`, '250 100'],
    'a rule': [`<center><hr n width=100></center>`, '249 102'],
    'a rule, left': [`<center><hr n width=100 align=left></center>`, '0 102'],
    'a table, left': [`<center><table n align=left cellspacing=0 width=100><tr><td>x</table></center>`, '0 100'],
    'from right to left': [`<center dir=rtl>${B(W)}</center>`, '250 100'],
    'left, from right to left': [`<div align=left dir=rtl>${B(W)}</div>`, '0 100'],
    'moved': [`<center>${B(W + 'position: relative; left: 5px')}</center>`, '255 100'],
    'positioned': [`<center style="position: relative">${B(W + 'position: absolute')}</center>`, '0 100'],
    'positioned with a side': [`<center style="position: relative">${B(W + 'position: absolute; right: 0')}</center>`, '500 100'],
    'a list': [`<center><ul n style="width: 100px; margin: 0; padding: 0"><li n>x</ul></center>`, '250 100 | 250 100'],
    'an item': [`<center style="display: flex">${B(W)}</center>`, '0 100'],
    'a fieldset': [`<center><fieldset n style="width: 100px; margin: 0; padding: 0; border: 0">x</fieldset></center>`, '250 100'],
    'a button': [`<center><button n style="display: block; width: 100px">x</button></center>`, '250 100'],
    'by its name': [`<div style="text-align: -webkit-right">${B(W)}</div>`, '500 100'],
    'text in it': [`<center><i n style="font-style: normal">xx</i></center>`, '290.4 19.3'],
    'a column': [`<center>${B('max-width: 200px')}</center>`, '200 200'],
  };
};
globalThis.alignPlace = () => {
  let at = document.getElementById('alignplace');
  if (!at) { at = document.createElement('div'); at.id = 'alignplace'; at.style.cssText = 'position: absolute; left: 0; top: 0; width: 600px; font: 16px/20px monospace'; document.body.append(at); }
  return at;
};
globalThis.alignBoxes = () => {
  const n = (v) => Math.round(v * 10) / 10;
  return [...alignPlace().querySelectorAll('[n]')].map((e) => { const r = e.getBoundingClientRect(); return `${n(r.left)} ${n(r.width)}`; }).join(' | ');
};
globalThis.alignedAs = (got, want) => { const a = got.split(/[ |]+/), b = want.split(/[ |]+/); return a.length === b.length && a.every((v, i) => Math.abs(v - b[i]) < 0.11); };
globalThis.alignDescendants = () => {
  const wrong = [], at = alignPlace();
  for (const [name, [html, want]] of Object.entries(alignRows())) {
    at.innerHTML = html;
    if (!alignedAs(alignBoxes(), want)) wrong.push(`${name}: ${alignBoxes()}, not ${want}`);
  }
  at.innerHTML = ''; return wrong.join('\n') || 'ok';
};
// What a script does to them: the element that aligns, the one between, the box itself.
globalThis.alignChanges = () => {
  const wrong = [], at = alignPlace();
  at.innerHTML = '<div id="outer"><div id="inner"><div n id="box" style="width: 100px; height: 10px">x</div></div></div>';
  const [outer, inner, box] = ['outer', 'inner', 'box'].map((id) => document.getElementById(id));
  const steps = [
    ['nothing', () => {}, '0 100'],
    ['align', () => { outer.align = 'center'; }, '250 100'],
    ['right', () => { outer.align = 'right'; }, '500 100'],
    ['another one in it', () => { inner.align = 'left'; }, '0 100'],
    ['no more', () => { inner.removeAttribute('align'); }, '500 100'],
    ['narrower', () => { outer.style.width = '400px'; }, '300 100'],
    ['wider', () => { box.style.width = '200px'; }, '200 200'],
    ['a margin', () => { box.style.marginRight = '50px'; }, '150 200'],
    ['text alone', () => { inner.style.textAlign = 'center'; }, '0 200'],
    ['by name', () => { inner.style.textAlign = '-webkit-center'; }, '75 200'],
    ['a text beside it', () => { inner.prepend('text'); }, '75 200'],
    ['a table', () => { box.style.display = 'table'; }, '75 200'],
    ['a float', () => { box.style.float = 'left'; }, '0 200'],
    ['none', () => { box.style.float = ''; inner.style.textAlign = ''; outer.removeAttribute('align'); }, '0 200'],
  ];
  for (const [name, step, want] of steps) { step(); if (!alignedAs(alignBoxes(), want)) wrong.push(`${name}: ${alignBoxes()}, not ${want}`); }
  at.innerHTML = ''; return wrong.join('\n') || 'ok';
};
