// What the constraint validation API says of the controls of a page (HTML 4.10.21), after changes of every kind in any order, beside what the
// text says of what the page has then, worked out here from nothing that a control may keep (GitHub #946).
// Chrome 160 comes to the end of it too, where what it says against the text is left out.
// `validityCases(steps, seed)` answers the first differences, or "right".
const validityCases = (steps, seed) => {
  let state = seed >>> 0 || 1;
  const random = n => { state ^= state << 13; state >>>= 0; state ^= state >>> 17; state ^= state << 5; state >>>= 0; return state % n; };
  const pick = list => list[random(list.length)];
  const page = document.body.appendChild(document.createElement('main'));
  const markup = `<form id=form><input id=text name=a value=abc><fieldset id=outer><legend id=legend><input id=inlegend name=l></legend><input id=mail type=email name=b value="a@b.c">
    <fieldset id=inner><input id=number type=number name=c value=5><select id=one name=d><option value="">none<option id=o1>x<option>y</select></fieldset></fieldset>
    <input id=box type=checkbox name=e><input id=r1 type=radio name=r value=1><input id=r2 type=radio name=r value=2><input id=r3 type=radio name=q value=3><textarea id=area name=f>text</textarea>
    <select id=many multiple name=g><option value="">none<option>x</select><button id=button>send</button></form><datalist id=list></datalist><div id=plain><input id=date type=date form=form value=2026-05-05></div><div id=other></div>`;
  page.innerHTML = markup;
  let controls = ['text', 'inlegend', 'mail', 'number', 'one', 'box', 'r1', 'r2', 'r3', 'area', 'many', 'button', 'date'].map(id => document.getElementById(id));
  const form = document.getElementById('form'), at = ['form', 'outer', 'inner', 'legend', 'list', 'plain', 'other'].map(id => document.getElementById(id));
  const kinds = ['text', 'search', 'tel', 'url', 'email', 'password', 'number', 'range', 'date', 'month', 'time', 'checkbox', 'radio', 'hidden', 'submit', 'reset', 'button', 'color', 'nothing'];
  const values = ['', 'a', 'abc', 'a@b.c', 'a@b.c, d@e.f', 'a@b', '@', 'https://a.test/x', 'a:b', 'http://', '5', '-3.5', '7.25', '1e2', '2026-05-05', '2026-06-30', '2026-05', '12:30', '12:30:30', 'x\ny', ' 5 ', ' a@b.c '];
  const attributes = { required: [''], readonly: [''], disabled: [''], pattern: ['[a-z]+', 'a.*', '.{2,4}', '(', ''], min: ['3', '10', '2026-05-10', '2026-06', '13:00', '', 'x'], max: ['4', '100', '2026-05-01', '2026-01', '12:00', '-5'], step: ['2', 'any', '0.5', '0', 'x', '7', '3600'],
    multiple: [''], minlength: ['2', '4'], maxlength: ['1', '3'], value: values, checked: [''], name: ['r', 'q', '', 'a'], form: ['form', 'nothing'], type: kinds, size: ['1', '4'] };

  // HTML 4.10.21.1 to .3, of what the page has now.
  const textual = ['text', 'search', 'tel', 'url', 'email', 'password'], timed = ['date', 'month', 'week', 'time', 'datetime-local'];
  const disabled = e => {
    if (e.hasAttribute('disabled')) return true;
    for (let f = e.parentElement; f; f = f.parentElement) if (f.localName === 'fieldset' && f.hasAttribute('disabled')) {
      const legend = [...f.children].find(c => c.localName === 'legend');
      if (!legend || !legend.contains(e)) return true;
    }
    return false;
  };
  const candidate = e => {
    if (disabled(e) || e.closest('datalist')) return false;
    if (e.localName === 'input') return !['hidden', 'reset', 'button'].includes(e.type) && !e.hasAttribute('readonly');
    if (e.localName === 'textarea') return !e.hasAttribute('readonly');
    return e.localName !== 'button' || e.type === 'submit';
  };
  const address = /^[a-zA-Z0-9.!#$%&'*+\/=?^_`{|}~-]+@[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?(?:\.[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)*$/;
  const parsed = text => { try { new URL(text); return true; } catch { return false; } };
  // The number that `text` is for a control of the type `type`, by a control made for it.
  const number = (type, text) => { if (text === null) return null; const e = document.createElement('input'); e.type = type === 'range' ? 'number' : type; e.setAttribute('value', text); return e.value === '' ? null : e.valueAsNumber; };
  const messages = new Map();
  const wants = e => {
    const input = e.localName === 'input', type = e.type, value = e.value, has = name => e.hasAttribute(name), flags = { customError: (messages.get(e) ?? '') !== '' };
    const mutable = !disabled(e) && !has('readonly');
    if (input && (textual.includes(type) || timed.includes(type) || type === 'number') || e.localName === 'textarea') flags.valueMissing = has('required') && mutable && value === '';
    if (input && type === 'checkbox') flags.valueMissing = has('required') && !e.checked;
    if (input && type === 'radio' && e.name) {
      const group = [...(e.isConnected ? document : e.getRootNode()).querySelectorAll('input')].filter(o => o.type === 'radio' && o.name === e.name && o.form === e.form);
      flags.valueMissing = group.some(o => o.hasAttribute('required')) && !group.some(o => o.checked);
    }
    if (e.localName === 'select' && has('required')) {
      const first = e.querySelector('option'), placeholder = !has('multiple') && !(e.size > 1) && first && first.value === '' && first.parentNode === e ? first : null;
      flags.valueMissing = ![...e.options].some(o => o.selected && o !== placeholder);
    }
    if (!input) return flags;
    if (type === 'email' && value !== '') flags.typeMismatch = !(has('multiple') ? value.split(',') : [value]).every(v => address.test(v));
    if (type === 'url' && value !== '') flags.typeMismatch = !parsed(value);
    if (textual.includes(type) && has('pattern') && value !== '') {
      let wanted = null;
      try { new RegExp(e.getAttribute('pattern'), 'v'); wanted = new RegExp('^(?:' + e.getAttribute('pattern') + ')$', 'v'); } catch {}
      if (wanted) flags.patternMismatch = !(type === 'email' && has('multiple') ? value.split(',').filter(v => v !== '') : [value]).every(v => wanted.test(v));
    }
    if ([...timed, 'number', 'range'].includes(type) && value !== '') {
      const own = type === 'range' ? +value : e.valueAsNumber, least = number(type, e.getAttribute('min')) ?? (type === 'range' ? 0 : null), most = number(type, e.getAttribute('max')) ?? (type === 'range' ? 100 : null);
      if (type === 'time' && least !== null && most !== null && least > most) flags.rangeUnderflow = flags.rangeOverflow = own < least && own > most;
      else { flags.rangeUnderflow = least !== null && own < least; flags.rangeOverflow = most !== null && own > most; }
      const scale = type === 'date' ? 864e5 : type === 'time' ? 1000 : 1, given = e.getAttribute('step'), n = /^-?(\d+(\.\d+)?|\.\d+)$/.test(given ?? '') ? +given : 0;
      if (given?.toLowerCase() !== 'any') { const step = (n > 0 ? n : type === 'time' ? 60 : 1) * scale, base = number(type, e.getAttribute('min')) ?? number(type, e.getAttribute('value')) ?? 0, off = Math.abs(own - base) % step; flags.stepMismatch = off > step * 1e-7 && step - off > step * 1e-7; }
    }
    return flags;
  };

  // A slider whose largest value is below its smallest is over it (HTML 4.10.5.1.13, Firefox), and is not in Chrome and Safari.
  const differs = e => e.type === 'range' && (number('range', e.getAttribute('max')) ?? 100) < (number('range', e.getAttribute('min')) ?? 0);

  const names = ['valueMissing', 'typeMismatch', 'patternMismatch', 'tooLong', 'tooShort', 'rangeUnderflow', 'rangeOverflow', 'stepMismatch', 'badInput', 'customError'];
  const wrong = [];
  let heard = [];
  page.addEventListener('invalid', event => heard.push(event.target), true);
  const look = what => {
    const bad = [];
    let whole = true;
    for (const e of controls) {
      if (differs(e)) { whole = false; continue; }
      const flags = wants(e), want = names.filter(n => flags[n]), valid = want.length === 0, asked = candidate(e), said = [], put = (name, got, wanted) => { if (got !== wanted) said.push(`${name} ${got}, not ${wanted}`); };
      put('flags', names.filter(n => e.validity[n]).join(), want.join());
      put('valid', e.validity.valid, valid); put('willValidate', e.willValidate, asked);
      heard = [];
      put('checkValidity()', e.checkValidity(), valid || !asked); put('events', heard.filter(h => h === e).length, valid || !asked || !page.contains(e) ? 0 : 1);
      put('a message', e.validationMessage !== '', asked && !valid);
      put(':valid', e.matches(':valid'), asked && valid); put(':invalid', e.matches(':invalid'), asked && !valid); put(':disabled', e.matches(':disabled'), disabled(e));
      if (asked && !valid && e.form === form) bad.push(e);
      if (said.length) wrong.push(`${what}: ${e.cloneNode(true).outerHTML} in ${e.parentNode?.id ?? e.parentNode?.nodeName}, value ${JSON.stringify(e.value)}: ${said.join('; ')}`);
    }
    if (!whole) return;
    heard = [];
    const all = form.checkValidity();
    if (all !== (bad.length === 0) || heard.length !== bad.length || !bad.every(e => heard.includes(e))) wrong.push(`${what}: form.checkValidity() ${all}, ${heard.map(e => e.id)}, not ${bad.map(e => e.id)}`);
    if (form.matches(':invalid') !== (bad.length !== 0) || form.matches(':valid') !== (bad.length === 0)) wrong.push(`${what}: the form's :invalid`);
  };

  look('at first');
  for (let i = 0; i < steps && wrong.length < 4; i++) {
    const e = pick(controls), name = pick(Object.keys(attributes));
    let what = `step ${i}, ${e.id}: `;
    switch (random(16)) {
      case 0: case 1: case 2: case 3: if (e.localName !== 'input' && (name === 'type' && e.localName !== 'button' || name === 'value')) break; { const value = pick(attributes[name]); what += `${name}="${value}"`; e.setAttribute(name, value); } break;
      case 4: case 5: what += 'without ' + name; e.removeAttribute(name); break;
      case 6: case 7: case 8: { const value = pick(values); if (e.localName === 'button') break; what += `.value = ${JSON.stringify(value)}`; e.value = value; } break;
      case 9: { const on = random(2) === 1; what += `.checked = ${on}`; e.checked = on; } break;
      case 10: { const message = pick(['', '', 'no']); what += `setCustomValidity("${message}")`; e.setCustomValidity(message); messages.set(e, message); } break;
      case 11: { const set = pick(at.slice(1, 3)), on = random(2) === 1; what = `step ${i}: ${set.id}.disabled = ${on}`; set.disabled = on; } break;
      case 12: { const to = pick(at); what += 'into ' + to.id; random(2) ? to.append(e) : to.prepend(e); } break;
      case 13: { const [from, to] = [pick(at.slice(1)), pick(at)]; if (from.contains(to)) break; what = `step ${i}: ${from.id} into ${to.id}`; random(2) ? to.append(from) : to.prepend(from); } break;
      case 14: {
        const selects = controls.filter(c => c.localName === 'select'), select = pick(selects), option = select.options[random(select.options.length || 1)];
        what = `step ${i}: ${select.id} `;
        const how = random(6);
        if (how === 0) { what += 'one option more'; select.add(new Option(pick(['', 'x', 'z']), pick(['', 'x'])), random(3)); } else if (!option) break;
        // (Before an option of the select's own an optgroup with nothing in it is no reason to Chrome alone that it is no placeholder.)
        else if (how === 1) { what += 'an option less'; const group = option.parentNode; option.remove(); if (group.localName === 'optgroup' && !group.firstElementChild) group.remove(); } else if (how === 2) { what += 'a value'; option.value = pick(['', 'v']); } else if (how === 3) { what += 'selected'; option.selected = !option.selected; } else if (how === 4) { what += 'disabled'; option.disabled = !option.disabled; }
        // (Of an optgroup in an optgroup Chrome lists the options too, against HTML 4.10.7 and Firefox.)
        else if (option.parentNode === select) { what += 'a group'; const group = document.createElement('optgroup'); option.replaceWith(group); group.append(option); }
      } break;
      default:
        if (random(3) === 0) { what = `step ${i}: reset()`; form.reset(); }
        else { what += 'its copy'; const copy = e.cloneNode(true); e.replaceWith(copy); controls = controls.map(c => c === e ? copy : c); if (!copy.parentNode) pick(at).append(copy); }
    }
    look(what);
  }
  page.remove();
  return wrong.length ? wrong.slice(0, 4).join('\n') : 'right';
};
