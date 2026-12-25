// Every training page declares steps; they run in order after the page's load, each on its own, in several rounds, and #done says that they ended and which failed.
'use strict';
const steps = [];
// How often all of them run: a page whose steps are long says a smaller number.
let rounds = 12;
const step = (name, run) => steps.push([name, run]);
const el = (tag, cls, text) => {
  const e = document.createElement(tag);
  if (cls) e.className = cls;
  if (text !== undefined) e.textContent = text;
  return e;
};
const frame = () => new Promise((r) => requestAnimationFrame(r));
const wait = (ms) => new Promise((r) => setTimeout(r, ms));
const root = () => {
  let r = document.getElementById('app');
  if (!r) {
    r = el('main');
    r.id = 'app';
    document.body.append(r);
  }
  return r;
};
const words =
  'time year people way day man thing woman life child world school state family student group country problem hand part place case week company system program question work government number night point home water room mother area money story fact month lot right study book eye job word business issue side kind head house service friend father power hour game line end member law car city community name president team minute idea kid body information back parent face others level office door health person art war history party result change morning reason research girl guy moment air teacher force education'
    .split(' ');
const sentence = (seed, n) => {
  let s = '';
  for (let i = 0; i < n; i++) s += (i ? ' ' : '') + words[(seed * 31 + i * 17 + ((seed * i) % 13)) % words.length];
  return s[0].toUpperCase() + s.slice(1) + '.';
};
addEventListener('load', async () => {
  const failed = [];
  for (let round = 0; round < rounds; round++) {
    for (const [name, run] of steps) {
      try {
        await run(round);
      } catch (e) {
        failed.push(name + ': ' + (e && (e.stack || e.message || e.name)));
      }
      await wait(0);
    }
  }
  const d = el('div', failed.length ? 'failed' : 'fine', failed.join('\n'));
  d.id = 'done';
  document.body.append(d);
});
