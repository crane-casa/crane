// Where the baseline of a box is by what is in it (CSS 2 10.8.1, CSS Box Alignment 3 9.1; GitHub #1439): the last thing in an inline-block that scrolls, or a text area there, puts it on its own
// bottom margin edge; a box to tick, and a button with no line in it, have none for the box around them. Every number is how far below the top of the box what stands beside it has its own baseline.
// (tests/html/sel667_inner_baselines_test.zig; a browser runs it as it stands.)
//
// Chrome 160 has all of these. In Firefox 162 a text area's edge is that of its border, a list box and a button with no word made by <input> have no baseline in a box, one with a block has that
// one's bottom, and what is written in a list box begins 3 px lower. (A list box that is an item is 1 less in Chrome in four places: its line is 25 px down there, and 25.5 here, with the half
// of the leading as it is, and not in whole px.)
globalThis.baselinePlace = () => { const at = document.createElement('div'); at.style.cssText = 'font: 20px serif; line-height: 30px; position: absolute; left: 0; top: 0; width: 600px'; document.body.append(at); return at; };
globalThis.innerBaselines = () => {
  const at = baselinePlace(), wrong = [], B = 'display: block; font: inherit; box-sizing: border-box; height: 40px; border: 2px solid; padding: 5px 0 7px; margin: 3px 0 4px;';
  const inner = { 'empty button': `<button style="${B}"></button>`, 'button with a block': `<button style="${B}"><div style="height: 10px"></div></button>`, 'button with an image': `<button style="${B}"><img width=5 height=10></button>`, 'check box': `<input type=checkbox style="${B}">`,
    'text area': `<textarea style="${B}">x</textarea>`, 'list box': `<select multiple style="${B}"><option>x</select>`, 'submit without a word': `<input type=submit value="" style="${B}">`, 'field': `<input style="${B}">`, 'scroller': `<div style="${B} overflow: auto">x</div>`,
    'image': `<img style="${B}">`, 'inline-size contained': `<div style="${B} contain: layout">x</div>`, 'size contained': `<div style="${B} contain: size">x</div>` };
  const put = (html, more) => html.replace(/^<(\w+)/, '<$1 id=o').replace('display: block', more ?? 'display: block');
  const ways = { 'after a line': (h) => `<i id=o style="display: inline-block">x${h}</i>`, 'before a line': (h) => `<i id=o style="display: inline-block">${h}x</i>`, 'alone': (h) => `<i id=o style="display: inline-block">${h}</i>`,
    'item': (h) => `<b style="display: inline-flex; align-items: baseline">${put(h)}<i id=n>x</i></b>`, 'item, in a block': (h) => `<b style="display: inline-flex; align-items: baseline"><i id=o>${h}x</i><i id=n>x</i></b>`,
    'last item': (h) => `<b style="display: inline-flex; align-items: last baseline; height: 200px">${put(h)}<i id=n>x</i></b>`, 'last item, in a block': (h) => `<b style="display: inline-flex; align-items: last baseline; height: 200px"><i id=o>x${h}</i><i id=n>x</i></b>`,
    'on the line': (h) => put(h, 'display: inline-block') };
  // After a line, before a line, alone, item, item in a block, last item, last item in a block, on the line.
  const wanted = {
    'empty button': [22, 69, 47, 40, 69, 40, 22, 31],
    'button with a block': [22, 69, 47, 40, 69, 40, 22, 31],
    'button with an image': [62, 69, 32, 29, 32, 29, 62, 29],
    'check box': [22, 69, 47, 40, 69, 40, 22, 40],
    'text area': [77, 69, 47, 29, 32, 29, 62, 44],
    'list box': [77, 69, 47, 26, 29, 26, 59, 40],
    'submit without a word': [62, 69, 32, 29, 32, 29, 62, 29],
    'field': [59, 69, 29, 26, 29, 26, 59, 26],
    'scroller': [77, 69, 47, 29, 32, 29, 62, 44],
    'image': [22, 69, 47, 40, 69, 40, 22, 44],
    'inline-size contained': [22, 69, 47, 40, 69, 40, 22, 44],
    'size contained': [62, 69, 32, 29, 32, 29, 62, 29],
  };
  const top = (id) => document.getElementById(id)?.getBoundingClientRect().top;
  for (const name in wanted) Object.keys(ways).forEach((way, i) => {
    at.innerHTML = `${ways[way](inner[name])}<i id=m style="display: inline-block; width: 1px; height: 1px"></i>`;
    const got = Math.round((document.getElementById('n') ? top('n') + 22 : top('m') + 1) - top('o')); if (got !== wanted[name][i]) wrong.push(`${name}, ${way}: ${got}, not ${wanted[name][i]}`);
  });
  at.remove(); return wrong.join('\n') || 'ok';
};
// What scrolls after a line, in an inline-block: the baseline, and how high the box is.
globalThis.scrollerBaselines = () => {
  const at = baselinePlace(), wrong = [], H = (s, more = '') => `<div style="${s}">${more}</div>`, S = 'height: 40px; overflow: auto;';
  const rows = [
    ['a scroller with a line', H(S, 'x'), 70, 70], ['with nothing', H('height: 20px; overflow: auto'), 50, 50], ['with a margin', H('height: 20px; overflow: auto; margin: 3px 0 7px'), 60, 60], ['with edges', H('height: 20px; overflow: auto; padding: 3px; border: 2px solid'), 60, 60],
    ['that scrolls to the side', H('height: 20px; overflow-x: auto; overflow-y: hidden', 'x'), 50, 50], ['that hides', H('height: 40px; overflow: hidden', 'x'), 70, 70], ['that clips', H('height: 40px; overflow: clip', 'x'), 52, 70], ['with no height', H('overflow: auto'), 30, 30], ['of three lines', H(S, 'x<br>x<br>x'), 70, 70],
    ['in a block', H('padding: 4px', H('height: 20px; overflow: auto', 'x')), 54, 58], ['before a block', H('height: 20px; overflow: auto', 'x') + H('height: 10px'), 50, 60], ['before a line', H('height: 20px; overflow: auto', 'x') + 'x', 72, 80], ['before an empty block', H('height: 20px; overflow: auto', 'x') + H(''), 50, 50],
    ['a flex container', H(S + 'display: flex', 'x'), 52, 70], ['a flex container with nothing', H(S + 'display: flex'), 22, 70], ['a grid', H(S + 'display: grid', 'x'), 52, 70], ['a flow-root', H('height: 40px; display: flow-root', 'x'), 52, 70],
    ['a float', H(S + 'float: left', 'x'), 22, 40], ['a positioned one', H(S + 'position: absolute', 'x'), 22, 30], ['one moved', H(S + 'position: relative; top: 9px', 'x'), 70, 70], ['contained', H(S + 'contain: layout', 'x'), 70, 70],
  ];
  const said = () => { const o = document.getElementById('o').getBoundingClientRect(), m = document.getElementById('m').getBoundingClientRect(); return `${Math.round(m.bottom - o.top)} of ${Math.round(o.height)}`; };
  for (const [name, html, base, high] of rows) { at.innerHTML = `<i id=o style="display: inline-block">x${html}</i><i id=m style="display: inline-block; width: 1px; height: 1px"></i>`; if (said() !== `${base} of ${high}`) wrong.push(`${name}: ${said()}, not ${base} of ${high}`); }
  // And after each change of one.
  at.innerHTML = `<i id=o style="display: inline-block">x<div id=s style="height: 40px">y</div></i><i id=m style="display: inline-block; width: 1px; height: 1px"></i>`; const s = document.getElementById('s').style, is = (want) => { if (said() !== want) wrong.push(`${s.cssText}: ${said()}, not ${want}`); };
  is('52 of 70'); s.overflow = 'hidden'; is('70 of 70'); s.marginBottom = '5px'; is('75 of 75'); s.height = '50px'; is('85 of 85'); s.overflow = 'clip'; is('52 of 85'); s.overflow = 'auto'; is('85 of 85'); s.display = 'flex'; is('52 of 85'); s.display = ''; is('85 of 85');
  document.getElementById('s').after('z'); is('107 of 115'); document.getElementById('s').nextSibling.remove(); is('85 of 85'); s.cssFloat = 'left'; is('22 of 55'); s.cssFloat = ''; is('85 of 85'); s.overflow = ''; is('52 of 85');
  at.remove(); return wrong.join('\n') || 'ok';
};
// And of a box on a line that scrolls itself: a block container stands on its bottom margin edge, any other kind of box on its line, unless it is contained.
globalThis.ownBaselines = () => {
  const at = baselinePlace(), wrong = [], top = (id) => document.getElementById(id).getBoundingClientRect().top;
  for (const display of ['inline-block', 'inline-flex', 'inline-grid', 'inline-table']) for (const overflow of ['visible', 'auto', 'hidden', 'clip']) for (const contain of ['none', 'layout']) {
    at.innerHTML = `<i id=o style="display: ${display}; overflow: ${overflow}; contain: ${contain}; height: 40px; margin: 3px 0 4px">x</i><i id=m style="display: inline-block; width: 1px; height: 1px"></i>`;
    const want = contain === 'layout' || display === 'inline-block' && (overflow === 'auto' || overflow === 'hidden') ? 44 : 22, got = Math.round(top('m') + 1 - top('o')); if (got !== want) wrong.push(`${display}, ${overflow}, ${contain}: ${got}, not ${want}`);
  }
  at.remove(); return wrong.join('\n') || 'ok';
};
// A file's field is a block whose content `align-content` moves (CSS Box Alignment 3 5.1.1), and so is what stands beside it; a text field has its line in the middle whatever that says.
// How far down the letters before each begin, in 16px monospace with lines of 20px. (In Firefox one that is at the end is a px higher: its button is 2 px higher.)
globalThis.alignedFields = () => {
  const at = baselinePlace(), wrong = [], S = 'height: 60px; width: 60px; padding: 10px; box-sizing: border-box; margin: 10px 0;'; at.style.font = '16px/20px monospace';
  const rows = {
    'a file': [`<input type=file style="${S}">`, 20], 'a file in the middle': [`<input type=file style="${S} align-content: center">`, 29.5], 'a file at the end': [`<input type=file style="${S} align-content: end">`, 39],
    'a file with no room': [`<input type=file style="${S} height: 30px; align-content: center">`, 20], 'a text': [`<input value=x style="${S} align-content: end">`, 29.5], 'a button': [`<button style="${S} align-content: end">x</button>`, 29.5],
  };
  for (const [name, [html, want]] of Object.entries(rows)) {
    at.innerHTML = `<div>x${html}</div>`; const r = document.createRange(); r.selectNodeContents(at.firstChild.firstChild);
    const got = r.getBoundingClientRect().top - at.getBoundingClientRect().top; if (Math.abs(got - want) > 0.6) wrong.push(`${name}: ${got}, not ${want}`);
  }
  at.remove(); return wrong.join('\n') || 'ok';
};
