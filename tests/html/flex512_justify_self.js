// Where a block with `justify-self` stands, and how wide it is (CSS Align 3 6.1.1; GitHub #1614): how far to the right each box with a name (`n`) begins in a room of 600 px,
// and how wide it is. (tests/html/flex512_justify_self_test.zig; a browser runs it as it stands.) Chrome 160 says all of this, and Safari 27.3 but where a row says
// otherwise; in Firefox 162 `justify-self` says nothing to a block.
globalThis.justifyRows = () => {
  const B = (style, inner = '<i></i>', tag = 'div', attrs = '') => `<${tag} n ${attrs} style="${style}">${inner}</${tag}>`, W = 'width: 100px;';
  return {
    'legacy on the box around': [`<div style="justify-items: legacy center">${B('')}</div>`, '280 40'], // Safari: 0 600.
    'legacy further up': [`<div style="justify-items: legacy right"><div n>${B('')}</div></div>`, '560 40 | 560 40'], // Safari: 0 600.
    'legacy, and the box around says another': [`<div style="justify-items: legacy right"><div n style="justify-items: center; justify-self: normal">${B('')}</div></div>`, '0 600 | 280 40'],
    'legacy alone': [`<div style="justify-items: legacy">${B('')}</div>`, '0 600'],
    'place-items': [`<div style="place-items: center">${B(W)}</div>`, '250 100'],
    'place-self': [`<div>${B(W + 'place-self: end')}</div>`, '500 100'],
    'normal in center': [`<center>${B(W + 'justify-self: normal')}</center>`, '250 100'],
    'start in center': [`<center>${B(W + 'justify-self: start')}</center>`, '0 100'],
    'stretch in center': [`<center>${B(W + 'justify-self: stretch')}</center>`, '0 100'], // Safari: 250 100.
    'by its contents': [`<div>${B('justify-self: center', '<i></i><i></i>')}</div>`, '260 80'],
    'automatic margins': [`<div>${B('justify-self: right; margin: 0 auto')}</div>`, '280 40'],
    'a legend, which it does not move': [`<fieldset style="margin: 0; padding: 0; border: 0"><legend n style="padding: 0; justify-self: end"><i></i></legend></fieldset>`, '0 40'],
    'a fieldset': [`<fieldset n style="margin: 0; padding: 0; border: 0; justify-self: end"><legend n style="padding: 0"><i></i></legend></fieldset>`, '560 40 | 560 40'],
    'in a fieldset': [`<fieldset style="margin: 0; padding: 0; border: 0; justify-items: end">${B('')}</fieldset>`, '560 40'],
    'in a button': [`<button style="display: block; width: 200px; padding: 0; border: 0; justify-items: end">${B('')}</button>`, '160 40'], // Safari: 0 200.
    'a button': [`<button n style="display: block; padding: 0; border: 0; justify-self: end"><i></i></button>`, '560 40'],
    'a field': [`<input n style="display: block; width: 100px; box-sizing: border-box; justify-self: end">`, '500 100'],
    'a list box': [`<select n size=3 style="display: block; width: 100px; justify-self: end"><option>x</select>`, '500 100'],
    'a picture': [`<img n width=100 height=10 style="display: block; justify-self: end">`, '500 100'],
    'a canvas that is stretched': [`<canvas n width=100 height=10 style="display: block; justify-self: stretch"></canvas>`, '0 600'], // Safari: 0 100.
    'a table that is stretched': [`<table n cellspacing=0 cellpadding=0 style="justify-self: stretch"><tr><td><i></i></table>`, '0 600'], // Safari: 0 40.
    'an item of a list': [`<ul style="margin: 0; padding: 0">${B('justify-self: end; list-style: none', '<i></i>', 'li')}</ul>`, '560 40'],
    'details': [`<details n open style="justify-self: center"><summary n style="list-style: none"><i></i></summary><i></i><i></i></details>`, '260 80 | 260 80'],
    'a dialog': [`<dialog n open style="position: static; margin: 0; padding: 0; border: 0; justify-self: end"><i></i></dialog>`, '560 40'],
    'the block in an inline box': [`<div style="justify-items: center"><span>${B('')}</span></div>`, '0 600'], // Safari: 280 40.
    'in a shadow tree': [`<div class="host" style="justify-items: end">${B('')}</div>`, '560 40'],
  };
};
globalThis.justifyPlace = () => {
  let at = document.getElementById('justifyplace');
  if (!at) {
    at = document.createElement('div'); at.id = 'justifyplace'; at.style.cssText = 'position: absolute; left: 0; top: 0; width: 600px; font: 16px/20px monospace';
    const s = document.createElement('style'); s.textContent = '#justifyplace i { display: inline-block; width: 40px; height: 10px; vertical-align: top }'; document.head.append(s); document.body.append(at);
  }
  return at;
};
globalThis.justifiedBoxes = () => {
  const n = (v) => Math.round(v * 10) / 10;
  return [...justifyPlace().querySelectorAll('[n]')].map((e) => { const r = e.getBoundingClientRect(); return `${n(r.left)} ${n(r.width)}`; }).join(' | ');
};
globalThis.justifyBlocks = (all) => {
  const out = [], at = justifyPlace();
  for (const [name, [html, want]] of Object.entries(justifyRows())) {
    at.innerHTML = html;
    for (const host of at.querySelectorAll('.host')) host.attachShadow({ mode: 'open' }).innerHTML = '<slot></slot>';
    const got = justifiedBoxes(); if (all || got !== want) out.push(`${name}: ${got}, not ${want}`);
  }
  at.innerHTML = ''; return out.join('\n') || 'ok';
};
// What a script does to one: the box around it, the one between, the box itself, what is in it.
globalThis.justifyChanges = (all) => {
  const out = [], at = justifyPlace();
  at.innerHTML = '<div id="outer"><div id="inner"><div n id="box"><i id="in"></i></div></div></div>';
  const [outer, inner, box, held] = ['outer', 'inner', 'box', 'in'].map((id) => document.getElementById(id));
  const steps = [
    ['nothing', () => {}, '0 600'],
    ['justify-self', () => { box.style.justifySelf = 'center'; }, '280 40'],
    ['more in it', () => { box.append(document.createElement('i')); }, '260 80'],
    ['what is in it is wider', () => { held.style.width = '100px'; }, '230 140'],
    ['a text in it', () => { box.append(document.createElement('br'), 'x'); }, '230 140'],
    ['less in it', () => { held.nextSibling.remove(); }, '250 100'],
    ['the box around is narrower', () => { outer.style.width = '400px'; }, '150 100'],
    ['auto', () => { box.style.justifySelf = ''; }, '0 400'],
    ['the box around says it', () => { inner.style.justifyItems = 'end'; }, '300 100'], // Safari 27.3 leaves it where it was until something else has it laid out.
    ['and another', () => { inner.style.justifyItems = 'start'; }, '0 100'],
    ['from right to left', () => { inner.dir = 'rtl'; }, '300 100'],
    ['another is before it', () => { inner.prepend(document.createElement('p')); }, '300 100'],
    ['it is said further up', () => { inner.style.justifyItems = ''; outer.style.justifyItems = 'legacy center'; }, '150 100'], // Safari: 0 400.
    ['a width', () => { box.style.width = '200px'; }, '100 200'], // Safari: 200 200.
    ['a margin', () => { box.style.marginLeft = '50px'; }, '125 200'], // Safari: 200 200.
    ['an automatic one', () => { box.style.marginRight = 'auto'; }, '125 200'], // Safari: 50 200. (The one between is as wide as it with its margin, and in the middle.)
    ['a float beside it', () => { outer.style.justifyItems = ''; box.style.cssText = 'justify-self: end; overflow: hidden'; const f = document.createElement('b'); f.style.cssText = 'float: left; width: 60px; height: 50px'; inner.prepend(f); inner.dir = ''; }, '300 100'], // Safari: 360 100.
    ['the float is at the other side', () => { inner.firstChild.style.float = 'right'; }, '240 100'], // Safari: 300 100.
    ['no float', () => { inner.firstChild.remove(); }, '300 100'],
    ['an inline box around it', () => { const s = document.createElement('span'); inner.append(s); s.append(box); box.style.justifySelf = ''; }, '0 400'], // Safari: 150 100.
    ['it says it itself', () => { box.style.justifySelf = 'end'; }, '300 100'],
    ['out of the inline box', () => { inner.append(box); inner.style.justifyItems = 'center'; box.style.justifySelf = ''; }, '150 100'],
    ['into another box', () => { outer.append(box); outer.style.justifyItems = 'right'; }, '300 100'],
    ['none', () => { outer.style.justifyItems = ''; }, '0 400'], // Safari: 0 100.
  ];
  for (const [name, step, want] of steps) {
    step(); const got = justifiedBoxes(); if (all || got !== want) out.push(`${name}: ${got}, not ${want}`);
    // It is clicked where it is seen, and beside it is nothing of it.
    const seen = box.getBoundingClientRect(), hits = (x) => box.contains(document.elementFromPoint(x, seen.top + 1));
    if (!hits(seen.left + 1) || !hits(seen.right - 1) || (seen.left > 1 && hits(seen.left - 1)) || hits(seen.right + 1)) out.push(`${name}: hit elsewhere`);
  }
  at.innerHTML = ''; return out.join('\n') || 'ok';
};
