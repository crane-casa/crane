// Each operation, constructor and attribute that the IDL has with a number in it, on an object of its interface, with each number at each place (tools/number_hunt.zig; DICTS and OPS are of number_hunt/model.zig).
'use strict';
// What would take the page away, stop it, or write over it.
const away=new Set(('Window.close Window.open Window.alert Window.confirm Window.prompt Window.print Window.stop Window.location Window.blur Document.open Document.write Document.writeln Document.close Document.location Document.body Document.domain Document.execCommand Window.fetch HTMLFormElement.submit HTMLFormElement.requestSubmit History.back History.forward History.go History.pushState History.replaceState Navigation.back Navigation.forward Navigation.navigate Navigation.reload Navigation.traverseTo Window.reportError Window.name Element.outerHTML Node.textContent HTMLElement.innerText HTMLElement.outerText Element.innerHTML HTMLIFrameElement.src HTMLElement.nonce').split(' '));

const makersOf = {}, objects = {};
const takes = (k, seen = []) => k[0] === 'n' || ((k[0] === 'q' || k[0] === 'r') && takes(k[1], seen)) || (k[0] === 'd' && !seen.includes(k[1]) && (DICTS[k[1]] ?? []).some(([, x]) => takes(x, [...seen, k[1]])));
const given = (k, v, depth, name) => {
  switch (k[0]) {
    case 'n': case '*': return v;
    case 's': return name === 'type' ? 'x' : text(v);
    case 'b': return true;
    case 'e': return k[1][0] ?? '';
    case 'q': return [given(k[1], v, depth + 1)];
    case 'r': return { a: given(k[1], v, depth + 1) };
    case 'o': { const own = makersOf[k[1]]; const o = own ? make[own[0]]() : stage; return typeof o?.then === 'function' ? stage : o; }
    case 'd': return depth > 2 ? {} : dictionary(k[1], v, depth + 1);
  }
};
// With `only` that member alone, and those that have to be there.
const dictionary = (name, v, depth, only) => {
  const out = {};
  for (const [member, k, required] of DICTS[name] ?? []) {
    if (!required && (only === undefined ? !takes(k) : member !== only)) continue;
    out[member] = given(k, takes(k) ? v : 'a', depth, member);
  }
  return out;
};
(async () => {
for (const n in make) {
  let o;
  // (Some come after a wait, and one that does not come is none.)
  try { o = make[n](); if (typeof o?.then === 'function') o = await Promise.race([o, rest(2000)]); } catch { continue; }
  // (document.all is no object to ==.)
  if (o === undefined || o === null) continue;
  objects[n] = o;
  for (let p = Object.getPrototypeOf(o); p; p = Object.getPrototypeOf(p)) { const c = Object.hasOwn(p, 'constructor') && p.constructor?.name; if (c) (makersOf[c] ??= []).push(n); }
}
stage.textContent = '';
// One whose own interface it is, and the first and the last of those that inherit from it.
const some = (name) => { const all = makersOf[name] ?? [], own = all.filter((n) => objects[n].constructor?.name === name); return [...new Set(name === 'HTMLInputElement' ? all : [...own.slice(0, 1), ...all.slice(0, 1), ...all.slice(-1)])]; };
const tasks = [], open = new Set();
for (const [name, how, member, kinds] of OPS) {
  if (away.has(name + '.' + member)) continue;
  const its = self[name];
  // Not on this page: another kind of global has it, or no page of Crane's does.
  if (its === undefined || (how !== 'n' && !(how === 's' ? member in its : its.prototype ? member in its.prototype || member in self && its === self.Window : member in its))) continue;
  const on = how === 'n' || how === 's' ? [[name, () => its]] : its.prototype ? some(name).map((n) => [n, make[n]]) : [[name, () => its]];
  if (on.length === 0) { open.add(name); continue; }
  const places = kinds.map((k, i) => [k, i]).filter(([k]) => takes(k) || k[0] === '*').map(([, i]) => i);
  const forms = [null, ...(places.length > 1 ? places : [])].map((at) => [at === null ? '' : ' at ' + at, (v) => kinds.map((k, i) => at === null || at === i ? given(k, v, 0) : given(k, 2, 0))]);
  kinds.forEach((k, i) => { if (k[0] === 'd') for (const [m, x] of DICTS[k[1]] ?? []) if (takes(x)) forms.push([' {' + m + '}', (v) => kinds.map((y, j) => j === i ? dictionary(k[1], v, 1, m) : given(y, 2, 0))]); });
  // With `--pairs=1` two of the places have one each, and nothing else is asked.
  const two = PAIRS.length === 0 ? [] : places.flatMap((a, i) => places.slice(i + 1).map((b) => [` at ${a} and ${b}`, ([v, w]) => kinds.map((k, at) => given(k, at === a ? v : at === b ? w : 2, 0))]));
  if (PAIRS.length !== 0) kinds.forEach((k, i) => { if (k[0] === 'd') {
    const members = (DICTS[k[1]] ?? []).filter(([, x]) => takes(x)).map(([m]) => m);
    members.forEach((a, n) => { for (const b of members.slice(n + 1)) two.push([` {${a}, ${b}}`, ([v, w]) => kinds.map((y, j) => j === i ? { ...dictionary(k[1], w, 1, b), ...dictionary(k[1], v, 1, a), [b]: dictionary(k[1], w, 1, b)[b] } : given(y, 2, 0))]); });
  } });
  for (const [n, makes] of on) for (const [form, of] of PAIRS.length === 0 ? forms : two) for (const v of PAIRS.length === 0 ? NUMBERS : PAIRS) tasks.push([`${how === 'n' ? 'new ' + name : name + '.' + member + ' of ' + n}${form} with ${[v].flat().map(text).join(' and ')}`, () => {
    const ask = (o) => {
      const all = of(v);
      if (how === 'n') return new o(...all);
      if (how !== 'a') return o[member](...all);
      o[member] = all[0];
      void o[member];
    };
    const o = makes();
    return typeof o?.then === 'function' ? o.then(ask) : ask(o);
  }]);
}
run(tasks, [...open].sort());
})();
