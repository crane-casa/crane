// How large a control is with `field-sizing: content` (CSS Forms 1 7.1; GitHub #1769). tests/html/sel667_fitted_fields_test.zig, which a browser runs as it stands.
//
// Rows of a control in a box 400 px wide, whose width and height are those of its content box: what a browser has around that is another matter.
const LONG = 'The quick brown fox jumps over the lazy dog and runs away from it as fast as ever it can';
const flex = (style, inside) => `<div style="display: flex; ${style}">${inside}</div>`;
globalThis.fieldRows = [
  ['a field', '<input value=ab>'], ['with a hint too', '<input value=a placeholder="a hint of words">'], ['its hint', '<input placeholder="a hint of words">'],
  ['a large hint', '<input class=big placeholder="a hint">'], ['nothing', '<input>'], ['longer than there is room', `<input value="${LONG}">`], ['held', `<input value="${LONG}" style="max-width: 100px">`],
  ['at least', '<input value=ab style="min-width: 100px">'], ['a block', '<input value=ab style="display: block">'], ['spaces', '<input value="a b   ">'], ['with a size', '<input size=40 value=ab>'],
  ['a number', '<input type=number value=1>'], ['no number', '<input type=number>'], ['the hint of one', '<input type=number placeholder=hint>'],
  ['a password', '<input type=password value=ab>'], ['capitals', '<input value=ab style="text-transform: uppercase">'],
  ['an area', '<textarea>one</textarea>'], ['an empty one', '<textarea></textarea>'], ['rows and columns', '<textarea rows=4 cols=40>one</textarea>'], ['two lines', '<textarea>one\ntwo</textarea>'],
  ['a line that is begun', '<textarea>one\n</textarea>'], ['a long line', `<textarea>${LONG}</textarea>`], ['of a width', `<textarea style="width: 100px">${LONG}</textarea>`],
  ['held', `<textarea style="max-width: 100px">${LONG}</textarea>`], ['of a height', `<textarea style="height: 30px">${LONG}</textarea>`],
  ['held down', `<textarea style="width: 100px; max-height: 50px">${LONG}</textarea>`], ['in one line', `<textarea style="white-space: pre">${LONG}</textarea>`], ['wrap', `<textarea wrap=off>${LONG}</textarea>`],
  ['its hint', `<textarea placeholder="${LONG}"></textarea>`], ['at least so high', '<textarea style="min-height: 64px">one</textarea>'], ['a float', `<textarea style="float: left">${LONG}</textarea>`],
  ['a large hint of one', '<textarea class=big style="width: 120px" placeholder="two words of it are long enough for the lines to break"></textarea>'], ['a small one', '<textarea class=small placeholder=hint></textarea>'],
  ['held in itself', '<textarea style="contain: size">one</textarea>'], ['and a field', '<input value=ab style="contain: size">'], ['to a size', '<textarea style="contain: size; contain-intrinsic-size: 30px 10px">one</textarea>'],
  ['along its lines', '<textarea style="contain: inline-size">one</textarea>'], ['as narrow as can be', `<textarea style="width: min-content">${LONG}</textarea>`], ['positioned', `<textarea style="position: absolute; left: 0">${LONG}</textarea>`],
  ['an item', flex('width: 300px', `<textarea style="flex: 1">${LONG}</textarea><b style="width: 100px"></b>`)], ['an item with a least height', flex('width: 300px', '<textarea style="width: 100%; min-height: 64px">one</textarea>')],
  ['an item of a column', flex('width: 200px; flex-direction: column', `<textarea>${LONG}</textarea>`)], ['one at the start of it', flex('width: 200px; flex-direction: column; align-items: start', `<textarea>${LONG}</textarea>`)],
  ['in a grid', `<div style="display: grid; width: 200px"><textarea>${LONG}</textarea></div>`],
  ['a drop-down box', '<select><option>a<option>a very long option</select>'], ['another choice', '<select><option>a<option selected>a very long option</select>'],
  ['a popup of many', '<select multiple size=1><option>a<option>a very long option</select>'], ['one of them taken', '<select multiple size=1><option>a<option selected>a very long option</select>'],
  ['two of them', '<select multiple size=1><option selected>a<option selected>a very long option</select>'], ['one held in itself', '<select multiple size=1 style="contain: size"><option selected>a</select>'],
  ['and a drop-down box', '<select style="contain: size"><option>a</select>'],
  ['a list box', '<select size=2><option>a<option>b<option>c<option>d<option>e<option>longer</select>'], ['a high one', '<select size=6><option>a<option>b</select>'], ['an empty one', '<select size=4></select>'],
];
globalThis.sizeOf = (element) => {
  const style = getComputedStyle(element);
  return Math.round(parseFloat(style.width) * 10) / 10 + ' ' + Math.round(parseFloat(style.height) * 10) / 10;
};
globalThis.begin = () => {
  document.body.innerHTML = '<style>* { font: 16px/20px Arial } input, textarea, select { field-sizing: content; box-sizing: content-box; padding: 0; margin: 0 } .big::placeholder { font-size: 30px; line-height: 40px } .small::placeholder { font-size: 8px; line-height: normal }</style>'
    + '<div style="width: 400px"></div>';
  return document.body.lastChild;
};
globalThis.fields = () => {
  const box = begin(), out = [];
  for (const [name, inside] of fieldRows) {
    box.innerHTML = inside;
    out.push(`${name}: ${sizeOf(box.querySelector('input, textarea, select'))}`);
  }
  document.body.innerHTML = '';
  return out.join('\n');
};
// Each after a change of what it shows.
globalThis.fieldsThen = () => {
  const box = begin(), out = [];
  const say = (element) => out.push(sizeOf(element));
  box.innerHTML = '<textarea></textarea>';
  const area = box.firstChild;
  say(area);
  area.value = 'abc'; say(area);
  area.value = 'a\nb\nc'; say(area);
  area.setRangeText('zz\n', 0, 1); say(area);
  area.value = ''; area.placeholder = 'hello'; say(area);
  area.style.fieldSizing = 'fixed'; area.style.fieldSizing = 'content'; say(area);
  area.style.fontSize = '32px'; say(area);
  box.innerHTML = '<input>';
  const input = box.firstChild;
  say(input);
  input.value = 'abcd'; say(input);
  input.setAttribute('type', 'password'); say(input);
  input.setAttribute('type', 'text'); input.removeAttribute('value'); input.value = ''; input.setAttribute('placeholder', 'ab'); say(input);
  box.innerHTML = '<select><option>a<option>long one</select>';
  const select = box.firstChild, wide = () => { const now = parseFloat(getComputedStyle(select).width); out.push(Math.round((now - first) * 10) / 10); };
  const first = parseFloat(getComputedStyle(select).width);
  select.selectedIndex = 1; wide();
  select.options[1].text = 'a'; wide();
  select.options[1].text = 'aaa'; wide();
  document.body.innerHTML = '';
  return out.join(', ');
};
// Random controls in random boxes, and `count` changes of them, each of which is laid out.
globalThis.anyFields = (seed, count) => {
  const r = (n) => { seed = (Math.imul(seed, 1103515245) + 12345) >>> 0; return (seed >>> 16) % n; }, pick = (all) => all[r(all.length)];
  const words = () => { let out = ''; for (let i = r(12); i > 0; i--) out += pick(['a', 'longer', 'words\n', 'of ', ' ', 'x-y', 'supercalifragilistic', '\n']) + pick(['', ' ']); return out; };
  const boxes = ['', 'display: flex', 'display: flex; flex-direction: column', 'display: flex; flex-wrap: wrap; align-items: start', 'display: grid; grid-template-columns: auto 1fr', 'display: grid; grid-template-columns: min-content max-content',
    'float: left', 'position: absolute', 'width: min-content', 'width: max-content', 'display: inline-block', 'columns: 2', 'display: table', 'writing-mode: vertical-rl'];
  const says = ['width: 100px', 'width: 50%', 'width: min-content', 'width: max-content', 'max-width: 80px', 'min-width: 120px', 'height: 40px', 'max-height: 50px', 'min-height: 90px', 'flex: 1', 'float: left', 'display: block',
    'font-size: 30px', 'line-height: 2', 'padding: 7px', 'white-space: pre', 'overflow-wrap: anywhere', 'word-break: break-all', 'box-sizing: border-box', 'aspect-ratio: 2', 'letter-spacing: 3px', 'position: absolute', 'align-self: stretch', 'text-transform: uppercase',
    'field-sizing: fixed', 'zoom: 1.5', 'direction: rtl'];
  const make = () => {
    const control = document.createElement(pick(['input', 'textarea', 'textarea', 'select']));
    if (control.localName === 'select') {
      if (r(3) === 0) { control.multiple = true; if (r(2)) control.size = 1; }
      for (let i = r(4); i > 0; i--) control.append(new Option(words()));
    }
    else { if (r(2)) control.value = words(); if (r(2)) control.placeholder = words(); }
    if (r(3) === 0) control.style.cssText = pick(says);
    return control;
  };
  begin();
  const root = document.body.lastChild;
  for (let i = 3 + r(4); i > 0; i--) { const box = document.createElement('div'); box.style.cssText = pick(boxes); for (let j = 1 + r(3); j > 0; j--) box.append(make(), pick(['', 'text', ' '])); (r(3) ? root : root.lastElementChild ?? root).append(box); }
  root.offsetHeight;
  for (let i = 0; i < count; i++) {
    const controls = root.querySelectorAll('input, textarea, select'), one = controls[r(controls.length)], box = pick([root, ...root.querySelectorAll('div')]);
    switch (r(11)) {
      case 0: case 1: if (one.localName === 'select') { if (r(2) && one.length) { const taken = one.options[r(one.length)]; taken.selected = !taken.selected; } else one.selectedIndex = r(one.length + 1) - 1; } else one.value = words(); break;
      case 2: if (one.localName === 'select') { if (one.length) one.options[r(one.length)].text = words(); } else one.placeholder = words(); break;
      case 3: one.style.cssText = pick(says) + ';' + pick(says); break;
      case 4: one.style.cssText = ''; break;
      case 5: box.style.cssText = pick(boxes); break;
      case 6: root.style.width = pick(['400px', '150px', '61px', '900px']); break;
      case 7: if (one.localName === 'input') one.type = pick(['text', 'number', 'password', 'date', 'checkbox', 'search']); else if (one.localName === 'select') one.size = r(4); else { one.rows = 1 + r(5); one.cols = 1 + r(30); } break;
      case 8: box.append(make()); break;
      case 9: if (controls.length > 2) one.remove(); break;
      case 10: box.style.fontSize = pick(['', '10px', '24px']); break;
    }
    if (r(3)) root.offsetHeight; else one.getBoundingClientRect();
  }
  root.offsetHeight;
  document.body.innerHTML = '';
  return 'done';
};
