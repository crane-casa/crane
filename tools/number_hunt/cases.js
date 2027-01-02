// The cases of the files that are named, a task for each number in each (tools/number_hunt.zig `Kind`; CASES is written by it).
'use strict';
const scene = () => {
  stage.innerHTML = '<div class=a>some words of a text <span class=b>and more</span><img class=b alt=x><input class=b></div><div class=f><i class=b>one</i><i class=b>two</i></div><table class=a><tr><td class=b>1<td>2</table><ul class=a><li class=b>x</ul>';
  return stage;
};
const kinds = {
  style: (text) => {
    for (const where of ['.b', '.a, .b, .f']) {
      scene();
      const sheet = stage.appendChild(document.createElement('style'));
      sheet.textContent = `.f { display: flex } ${where} { ${text} }`;
      for (const e of stage.querySelectorAll('.a, .b, .f')) { e.getBoundingClientRect(); e.scrollHeight; const s = getComputedStyle(e); s.width; s.height; s.transform; }
      document.elementFromPoint(20, 20);
      for (const p of sheet.sheet.cssRules[1]?.style ?? []) getComputedStyle(stage.querySelector('.b'))[p];
    }
  },
  // A property that an animation comes from and goes to, by itself and added to itself, and that the typed interface reads and writes.
  motion: (text) => {
    scene();
    const at = text.indexOf(':'), name = text.slice(0, at), value = text.slice(at + 1).trim(), e = stage.querySelector('.b'), s = getComputedStyle(e);
    const key = name.replace(/-([a-z])/g, (_, c) => c.toUpperCase());
    for (const other of ['0', '1px', 'red', 'none', 'initial']) for (const both of [[value, other], [other, value]]) {
      const a = e.animate({ [key]: both }, { duration: 1000, iterations: 5, composite: 'accumulate', iterationComposite: 'accumulate' });
      a.pause();
      for (const t of [300, 3500]) { a.currentTime = t; s[key]; e.offsetWidth; }
      try { a.commitStyles(); } catch {}
      a.cancel(); e.style.cssText = '';
    }
    try { e.animate({ opacity: [0, 1] }, { duration: 1000, easing: value }).currentTime = 300; s.opacity; } catch {}
    try { for (const one of CSSStyleValue.parseAll(name, value)) { e.attributeStyleMap.set(name, one); String(one); one.toSum?.('px'); one.toMatrix?.(); } } catch {}
    try { String(e.computedStyleMap().get(name)); } catch {}
    e.style.cssText = `transition: ${name} 1s`; s[key]; e.style.setProperty(name, value); s[key]; e.style.setProperty(name, 'initial'); s[key];
  },
  svg: (text) => {
    stage.innerHTML = `<svg width="200" height="200" viewBox="0 0 100 100">${text}</svg>`;
    for (const e of stage.querySelectorAll('svg, svg *')) { e.getBoundingClientRect(); try { e.getBBox?.(); e.getCTM?.(); e.getTotalLength?.(); e.getPointAtLength?.(1); } catch {} }
    document.elementFromPoint(20, 20);
  },
  canvas: (text) => {
    const c = stage.appendChild(document.createElement('canvas')).getContext('2d');
    new Function('c', text)(c);
    c.getImageData(0, 0, 1, 1);
  },
  script: (text) => new Function(text)(),
};
const tasks = [];
const add = (kind, text_) => tasks.push([`${kind} ${text_.slice(0, 200)}`, () => kinds[kind](text_)]);
for (const [kind, words] of CASES) {
  // (Two numbers by turns: the first of a case has the one, the next the other.)
  const parts = words.split('NUMBER');
  if (asked.get('pairs')) { if (parts.length > 2) for (const two of PAIRS) add(kind, parts.reduce((a, b, i) => a + text(two[(i - 1) % 2]) + b)); }
  else for (const v of NUMBERS) add(kind, words.replaceAll('NUMBER', text(v)));
}
run(tasks);
