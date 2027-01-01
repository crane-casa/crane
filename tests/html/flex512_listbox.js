// The rows of a list box, a select with `multiple` or a `size` above 1, through the whole browser (HTML 15.5.16; GitHub #1403): where they are, what is at a
// point, how the box scrolls, and what a script's choice brings into view (tests/html/flex512_listbox_test.zig). A line of `listBoxRows` has each element with
// an attribute `t`, from the corner of the box around the select; the selects are 120px wide, but for those of `listBoxWidths`.
const put = (html) => { const h = document.createElement('div'); h.style.cssText = 'position: relative; width: 400px; font: 10px/1 Ahem'; h.innerHTML = html; document.body.append(h); return h; };
const round = (v) => Math.round(v * 10) / 10;
const place = (e, o) => [...e.getClientRects()].map((r) => [r.x - o.x, r.y - o.y, r.width, r.height].map(round).join()).join('+') || 'none';
const S = (more, inside, style = 'width: 120px') => `<select t=s ${more} style="font: inherit; ${style}">${inside}</select>`;
const all = (h) => { const o = h.getBoundingClientRect(); return [...h.querySelectorAll('[t]')].map((e) => e.getAttribute('t') + ' ' + place(e, o)).join(' | '); };
const abc = '<option t=a>one<option t=b>two<option t=c>three';
const many = (n, more, chosen = []) => put(S(more, Array.from({ length: n }, (_, i) => `<option${chosen.includes(i) ? ' selected' : ''}>option ${i}`).join(''))).firstChild;
const on = (select) => { for (let e = select; e; e = e.parentNode) if (e.parentNode === document.body) return e.remove(); };

globalThis.listBoxRows = () => [
  S('size=3', abc),
  S('size=2', abc),
  S('multiple', '<option t=a>one'),
  S('size=5', '<optgroup t=g label=group><option t=a>one<option t=b>two</optgroup><option t=c>three'),
  S('size=3', '<option t=a>one<option t=b hidden>two<option t=c disabled>three'),
  S('size=3', 'text <option t=a>one</option> more <hr><div t=x>in a box <option t=b>two</option></div>'),
  S('size=3', '<button t=k>button</button><option t=a>one'),
  S('size=2', abc, 'width: 120px; padding: 3px; border-width: 2px'),
  S('size=2', '<option t=a style="padding: 4px; font-size: 20px">one<option t=b>two'),
  S('size=3', abc, 'width: 120px; display: flex; flex-wrap: wrap; columns: 2'),
  S('size=3', '<option t=a style="line-height: 90px">one<optgroup t=g label=group><option t=b>two', 'width: 120px; line-height: 50px'),
  '<div style="columns: 2; column-gap: 0; height: 30px; column-fill: auto"><div style="height: 10px"></div>' + S('size=3', abc) + '</div>',
].map((html) => { const h = put(html), out = all(h); h.remove(); return out; }).join('\n');

// (The numbers of the browsers that were asked have no scrollbar in them.)
globalThis.listBoxWidths = () => [S('size=3', abc, ''), S('size=3', '', ''), S('size=3', '<optgroup label=x><option t=a>one', ''), S('size=2', abc, 'contain: size'), S('size=2', abc, 'contain: size; contain-intrinsic-size: 55px 66px')]
  .map((html) => { const h = put(html), s = h.firstChild, out = s.offsetWidth + 'x' + s.offsetHeight; h.remove(); return out; }).join(' ');

globalThis.listBoxAsked = () => {
  const h = put('<select t=s size=5 style="font: inherit; width: 120px"><option t=a>one<optgroup t=g label=group><option t=b label="a label">two</optgroup><option t=c>three<option t=d>four<option t=e>five</select><select t=l style="font: inherit"><option t=o>one<optgroup t=p label=group><option t=q>two</select>');
  const e = Object.fromEntries([...h.querySelectorAll('[t]')].map((x) => [x.getAttribute('t'), x])), out = [];
  const name = (x) => !x ? 'nothing' : x.getAttribute('t') || x.localName; const o = h.getBoundingClientRect(); const at = (x, y) => name(document.elementFromPoint(o.x + x, o.y + y));
  out.push('sizes ' + ['client', 'scroll', 'offset'].map((k) => e.s[k + 'Width'] + 'x' + e.s[k + 'Height']).join(' ') + ', an option ' + [e.b.offsetLeft, e.b.offsetTop, e.b.offsetWidth, e.b.offsetHeight] + ' in ' + name(e.b.offsetParent));
  out.push('rendered ' + ['a', 'g', 'b', 'o', 'p', 'q'].map((k) => k + ' ' + e[k].checkVisibility()).join(', '));
  out.push('at ' + [[60, 7], [115, 7], [60, 20], [60, 33], [0, 0], [60, 80]].map((p) => at(...p)).join(' '));
  const c = (x, ...p) => p.map((q) => getComputedStyle(x)[q]).join(' ');
  out.push('style ' + c(e.s, 'overflowX', 'overflowY', 'whiteSpace', 'verticalAlign') + ' | ' + c(e.a, 'display', 'padding', 'minHeight', 'width', 'height') + ' | ' + c(e.b, 'paddingLeft', 'fontWeight') + ' | ' + c(e.g, 'fontWeight', 'height'));
  out.push('text ' + JSON.stringify([e.s.innerText, e.b.innerText, e.g.innerText]));
  h.remove(); return out.join('\n');
};

// Rows of 13px, four of which show.
globalThis.listBoxScrolled = () => {
  const s = many(20, 'size=4'), o = s.parentNode.getBoundingClientRect(), out = [`sizes ${s.clientHeight} ${s.scrollHeight}`];
  const say = (what) => out.push(`${what}: ${s.scrollTop} ${s.scrollLeft}, ${round(s.options[5].getBoundingClientRect().y - o.y)}, at the first row ${document.elementFromPoint(o.x + 60, o.y + 7).label}`);
  say('at first'); s.scrollTop = 26; say('scrollTop = 26'); s.scrollTop = 1e4; say('... = 10000'); s.scrollTop = -4; say('... = -4'); s.scrollLeft = 9; say('scrollLeft = 9'); s.scrollBy(0, 13); say('scrollBy(0, 13)');
  s.options[15].scrollIntoView({ block: 'nearest' }); say('15 into view'); s.options[2].scrollIntoView(); say('2 into view'); scrollTo(0, 0);
  s.style.overflow = 'visible'; s.scrollTop = 39; say(`overflow: ${getComputedStyle(s).overflow}, scrollTop = 39`); s.size = 18; say('size = 18'); on(s); return out.join('\n');
};

// Which row is the first to be seen after a script chose one: Chrome and Firefox bring it into view by the next frame, which may pass at each `yield`.
globalThis.listBoxChosen = function* () {
  const out = [], top = (s) => round(s.scrollTop / 13);
  const run = function* (what, more, chosen, ...steps) {
    const s = many(20, more, chosen), seen = []; yield; seen.push(top(s)); for (const f of steps) { f(s); yield; seen.push(top(s)); } out.push(`${what}: ${seen.join(' ')}`); on(s);
  };
  const far = (s) => { s.scrollTop = 130; };
  for (const more of ['size=4', 'size=4 multiple']) {
    out.push(more);
    yield* run('12 chosen in the page', more, [12]); yield* run('3, 7 and 12', more, [3, 7, 12]);
    yield* run('selectedIndex = 18, 17, 3, -1, 0', more, [], ...[18, 17, 3, -1, 0].map((i) => (s) => { s.selectedIndex = i; }));
    yield* run('value = option 9, none', more, [], (s) => { s.value = 'option 9'; }, (s) => { s.value = 'none'; });
    yield* run('selected = true of 15, then of 16', more, [], (s) => { s.options[15].selected = true; }, (s) => { s.options[16].selected = true; });
    yield* run('scrolled to 10, selected = true of the chosen 2, selectedIndex = 2', more, [2], far, (s) => { s.options[2].selected = true; }, (s) => { s.selectedIndex = 2; });
    yield* run('scrolled to 10, one comes at the end, and one that is chosen', more, [2], far, (s) => s.add(new Option('new')), (s) => s.add(new Option('new', 'new', true, true)));
    yield* run('scrolled to 10, a class, a width, hidden, shown', more, [2], far, (s) => { s.className = 'x'; }, (s) => { s.style.width = '200px'; }, (s) => { s.style.display = 'none'; }, (s) => { s.style.display = ''; });
    yield* run('scrolled to 10, taken out, put back', more, [15], far, (s) => { s.was = s.parentNode; s.remove(); }, (s) => { s.was.append(s); });
    yield* run('hidden, 15 chosen, shown', more, [], (s) => { s.style.display = 'none'; }, (s) => { s.selectedIndex = 15; }, (s) => { s.style.display = ''; });
    yield* run('scrolled to 10, focus()', more, [2], far, (s) => s.focus());
    yield* run('2 chosen, the form reset to 15', more, [15], (s) => { s.selectedIndex = 2; }, (s) => { const f = document.createElement('form'); s.replaceWith(f); f.append(s); }, (s) => s.form.reset());
  }
  return out.join('\n');
};
// ... with no frame between.
globalThis.straight = (steps) => { for (;;) { const step = steps.next(); if (step.done) return step.value; } };

// One thing after the other, each beside the same select made anew.
globalThis.listBoxChanges = () => {
  const h = put('<select t=s size=4 style="font: inherit; width: 120px">' + abc + '</select>'), s = h.firstChild, out = []; h.getBoundingClientRect();
  const look = (what) => { const now = all(h), again = put(h.innerHTML), anew = all(again); again.remove(); out.push(`${what}: ${now}${now === anew ? '' : ' BUT ANEW ' + anew}`); };
  const [a, b, c] = s.options; const group = (label) => { const g = document.createElement('optgroup'); g.setAttribute('t', 'g'); if (label != null) g.label = label; return g; };
  look('at first'); a.label = 'x'; look('a label'); a.removeAttribute('label'); a.textContent = ''; look('no text'); a.textContent = 'one'; b.hidden = true; look('b hidden'); b.hidden = false;
  const g = group('group'); s.prepend(g); look('an empty group'); g.append(b); look('b in it'); g.prepend(c); look('c before that'); g.label = ''; look('no label'); s.append(b); look('b out of it');
  const d = document.createElement('div'); d.setAttribute('t', 'd'); d.append(document.createElement('legend'), c); g.append(d.firstChild, d); look('a legend'); g.firstChild.remove(); look('none'); g.replaceWith(c); look('no group');
  s.append('text'); look('text'); c.style.height = '20px'; look('c is higher'); s.size = 2; look('two rows'); s.size = 1; s.multiple = false; look('a drop-down box'); s.multiple = true; look('a popup of many'); s.size = 2; look('two rows again'); c.remove(); look('c is gone'); s.textContent = ''; look('nothing'); h.remove(); return out.join('\n');
};

// Whether something is chosen in a list of many, which a script has filled and emptied one option at a time: what `required` asks, and `:invalid`.
globalThis.listBoxOneByOne = () => {
  const s = many(6, 'multiple required size=3', [4]), o = [...s.options], out = [];
  const say = (what) => out.push(`${what}: ${[...s.selectedOptions].map((x) => x.index).join(' ') || 'none'}, ${s.validity.valueMissing ? 'missing' : 'there'}, ${s.matches(':invalid') ? 'invalid' : 'valid'}`);
  say('at first'); o[4].selected = false; say('4 let go of'); o[1].selected = false; say('1, which was not chosen'); for (const x of o) x.selected = true; say('all chosen');
  for (const x of o.slice(0, 5)) x.selected = false; say('the first five let go of'); s.append(o[0]); say('0 at the end'); o[5].remove(); say('5 taken out'); o[0].selected = true; say('0 chosen');
  o[0].selected = false; s.append(new Option('new', 'new', true, true)); say('one that comes chosen'); s.multiple = false; say('one choice'); on(s); return out.join('\n');
};
