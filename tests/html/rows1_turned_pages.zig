//! A random page of transitions that are changed while they run, several times in a frame. Each row is there three times: as it is; with an important declaration, which
//! sends its styles through the cascade; and with a script that is handed its transitions as they begin. The three say the same, whatever is done to them.
//! `dropped`: the numbers of the parts (rules, and then what is done) that are left out, to find those that a fault needs. `asks`: how many of the three are held against each other.
//!
//! `turn(seed)` makes a page and changes it in 13 frames; `turned` says that it is through, and `faults` what of it was not the same. The numbers that `dropped` has are
//! of `parts`, its rules and what is done: with those that a fault does not need left out it can be read.
//!
//! A helper, not a test file: rows1_turned_transitions_test.zig.

pub const script =
    \\globalThis.turn = (seed, dropped = [], asks = 3) => {
    \\  let s = seed;
    \\  const r = (n) => { s = (Math.imul(s, 1103515245) + 12345) >>> 0; return (s >>> 8) % n; };
    \\  const pick = (list) => list[r(list.length)];
    \\  const values = {
    \\    'margin-left': ['0px', '10px', '-7px', '20%', '1em'], 'color': ['red', 'rgb(0, 120, 0)', 'rgba(9, 9, 9, 0.3)', 'inherit'], 'background-color': ['lime', 'transparent', 'currentcolor', 'rgb(1, 2, 3)'], 'opacity': ['0', '1', '0.3'],
    \\    'rotate': ['none', '1 0 -1 90deg', '-1 0 -1 90deg', '45deg', '-45deg'], 'transform': ['none', 'translateX(9px)', 'rotate(-90deg) scale(2)', 'matrix(-1, 0, 0, -1, 0, 0)'], 'width': ['10px', '50%', 'auto', '3em'], 'font-size': ['10px', '20px', '2em'],
    \\    'border-top-color': ['red', 'currentcolor', 'blue'], 'border-top-left-radius': ['0px', '9px', '20%'], 'line-height': ['normal', '20px', '2'], 'visibility': ['visible', 'hidden'], 'z-index': ['auto', '-3', '4'], 'display': ['block', 'none', 'inline-block'],
    \\    'filter': ['none', 'blur(3px)', 'hue-rotate(-90deg)'], 'box-shadow': ['none', '1px 1px red', 'inset 2px 2px 3px blue'], '--v': ['1px', '3px'], '--l': ['1px', '30px'], 'padding-left': ['0px', 'var(--l)', '5px'],
    \\  };
    \\  const names = Object.keys(values);
    \\  // (A keyframe has the names that a script has for a property: one with a hyphen says nothing.)
    \\  const keyframeName = (name) => name.startsWith('--') ? name : name.replace(/-./g, (part) => part[1].toUpperCase());
    \\  // What an element in each row has by a rule of its own, whatever goes on above it: values that what is above it has too now and then, and a transition that none of them ever begins.
    \\  const own = { 'color': 'rgb(255, 0, 0)', 'font-size': '20px', 'line-height': '20px', 'visibility': 'visible', '--l': '1px', '--v': '1px' }, owns = Object.values(own).join('|');
    \\  const declaration = () => { const name = pick(names); return `${name}: ${pick(values[name])}`; };
    \\  const timing = () => pick(['linear', 'ease', 'cubic-bezier(0.3, 2, 0.6, 1)', 'cubic-bezier(0.3, -2, 0.6, 3)', 'cubic-bezier(0, 2, 1, 2)', 'steps(3, end)', 'step-start', 'step-end', 'steps(2, jump-none)', 'steps(4, jump-both)', 'linear(0, 1.5 30%, -0.5 60%, 1)', 'linear(1, 0)']);
    \\  const duration = () => pick(['0s', '1e-7s', '1e-7s', '100s', '100s', '1e6s']), delay = () => pick(['0s', '0s', '0s', '0s', '-1e-8s', '-1s', '-50s', '-50s', '-1e6s', '1e-7s', '5s']);
    \\  const transition = () => Array.from({ length: 1 + r(3) }, () => `${r(3) ? 'all' : pick(names)} ${duration()} ${timing()} ${delay()}${r(3) ? '' : ' allow-discrete'}`).join(', ');
    \\  const classes = ['a', 'b', 'c'], ways = ['plain', 'cascade', 'shown'];
    \\  const parts = globalThis.parts = [], isThere = (what) => !dropped.includes(parts.push(what) - 1);
    \\  let sheet = `@property --l { syntax: "<length>"; inherits: true; initial-value: 2px } .row { width: 400px; font-size: 10px } .cascade, .cascade *, .cascade *::before { orphans: 2 !important }\n.e u { ${Object.entries(own).map((one) => one.join(': ')).join('; ')}; transition: all 100s allow-discrete }\n.e::before { content: "x" }\n`;
    \\  for (const c of classes) { sheet += `.${c} { ${declaration()}; ${declaration()} }\n.${c}::before { ${declaration()}; ${declaration()} }\n`; if (r(2)) sheet += `.${c} i { ${declaration()} }\n`; if (!r(3)) sheet += `.${c} { transition: ${transition()} }\n`; }
    \\  sheet += `.e::before { transition: ${transition()} }\n.e i { transition: ${transition()} }\n`; if (!r(4)) sheet += `@starting-style { .e { ${declaration()} } }\n`;
    \\  document.head.innerHTML = '<style></style>'; document.querySelector('style').textContent = sheet.split('\n').filter((rule, i) => i < 3 || rule === '' || isThere(rule)).join('\n'); document.body.textContent = '';
    \\  const rows = Array.from({ length: 1 + r(4) }, () => {
    \\    const tag = pick(['div', 'div', 'button', 'span', 'input', 'li']), style = `transition: ${transition()}; ${declaration()}`, listens = r(3), log = [[], [], []];
    \\    const three = ways.map((way, k) => {
    \\      const box = document.createElement('div'), e = document.createElement(tag); box.className = `row ${way}`; e.className = 'e'; e.style.cssText = style; if (tag !== 'input') e.innerHTML = 'y<i>z</i><u></u>'; box.append(e); document.body.append(box);
    \\      if (listens) for (const type of ['transitionrun', 'transitionstart', 'transitionend', 'transitioncancel']) box.addEventListener(type, (v) => { log[k].push([type, v.target.localName + v.pseudoElement, v.propertyName, v.elapsedTime].join()); if (listens === 2 && type === 'transitionend') v.target.classList.toggle('b'); });
    \\      return { box, e };
    \\    });
    \\    return { three, log };
    \\  });
    \\  const faults = [];
    \\  const say = ({ box, e }) => {
    \\    const out = [];
    \\    for (const [x, p] of [[e], [e, '::before'], ...(e.firstElementChild ? [[e.firstElementChild]] : [])]) { const c = getComputedStyle(x, p); out.push(x.localName + (p ?? '') + ' ' + names.map((name) => c.getPropertyValue(name)).join('|')); }
    \\    const u = e.lastElementChild; if (u) { const c = getComputedStyle(u), has = Object.keys(own).map((name) => c.getPropertyValue(name)).join('|'); if ((has !== owns || u.getAnimations().length) && faults.length < 4) faults.push(`seed ${seed}, frame ${frame}, its own: ${owns}\n  and has: ${has}`); }
    \\    const a = box.getBoundingClientRect(), b = e.getBoundingClientRect(); return [...out, `box ${[b.x - a.x, b.y - a.y, b.width, b.height, a.height].join(' ')}`].join('\n');
    \\  };
    \\  const told = (a) => { const at = a.effect?.getComputedTiming(); return [a.transitionProperty ?? a.constructor.name, a.effect?.pseudoElement, a.playState, a.pending, a.currentTime, a.startTime === null, a.playbackRate, a.replaceState, at?.progress, at?.duration, at?.delay, at?.easing, JSON.stringify(a.effect?.getKeyframes())].join(); };
    \\  // (The three are at other places of the page, so a box may differ by a last digit.)
    \\  const alike = (a, b) => a === b || a?.startsWith('box ') && b?.startsWith('box ') && a.split(' ').every((n, i) => i === 0 || Math.abs(n - b.split(' ')[i]) < 0.01);
    \\  const same = (what, three) => { for (let other = 1; other < asks; other++) { const a = three[0].split('\n'), b = three[other].split('\n'), k = a.findIndex((line, i) => !alike(line, b[i])); if (k < 0 && a.length === b.length) continue; const at = k < 0 ? a.length : k; if (faults.length < 4) faults.push(`seed ${seed}, frame ${frame}, ${what}: ${a[at]}\n  and ${ways[other]}: ${b[at]}`); return; } };
    \\  let frame = 0;
    \\  // (What a script reads makes the styles that getAnimations() makes: of what no box shows too.)
    \\  const show = () => { for (const { three } of rows) { three.map(say); three[2].box.getAnimations({ subtree: true }); } };
    \\  // What is done once, drawn and then run.
    \\  const change = () => {
    \\    const { three } = pick(rows), inner = !r(4), where = `${rows.findIndex((row) => row.three === three)}${inner ? ' i' : ''} `, all = (f) => () => three.forEach((one) => f(inner && one.e.firstElementChild ? one.e.firstElementChild : one.e, one));
    \\    switch (r(20)) {
    \\      default: { const c = pick(classes); return [where + 'toggles ' + c, all((e) => e.classList.toggle(c))]; }
    \\      case 5: case 6: case 7: { const name = pick(names), value = pick(values[name]); return [where + name + ': ' + value, all((e) => e.style.setProperty(name, value))]; }
    \\      case 8: { const name = pick(names); return [where + 'without ' + name, all((e) => e.style.removeProperty(name))]; }
    \\      case 9: case 10: { const t = transition(); return [where + 'transition: ' + t, all((e) => { e.style.transition = t; })]; }
    \\      case 11: return [where + 'without transition', all((e) => { e.style.transition = ''; })];
    \\      case 12: { const name = pick(names), value = pick(values[name]), d = r(2) * 1e5; return [where + `animates ${name} to ${value} in ${d}`, all((e) => e.animate({ [keyframeName(name)]: value }, { duration: d, fill: 'both' }))]; }
    \\      case 13: { const goes = r(3); return [where + (goes ? 'goes and comes' : 'moves'), () => { if (goes) { three.forEach(({ e }) => e.remove()); document.body.offsetWidth; } three.forEach(({ box, e }) => box.append(e)); }]; }
    \\      case 14: { const display = pick(['none', '']); return [where + 'box display: ' + display, () => three.forEach(({ box }) => { box.style.display = display; })]; }
    \\      // (A script is handed those of all three: from here on they are the same kind.)
    \\      case 15: case 16: {
    \\        const how = pick(['finish', 'cancel', 'pause', 'play', 'reverse', 'time', 'rate', 'short', 'target', 'commit', 'effect']), at = pick([0, 1e3, 5e4, 1e5, -1, 1e9]), which = r(3);
    \\        const does = { finish: (a) => a.finish(), cancel: (a) => a.cancel(), pause: (a) => a.pause(), play: (a) => a.play(), reverse: (a) => a.reverse(), time: (a) => { a.currentTime = at; }, rate: (a) => { a.playbackRate = at ? -1 : 2; }, short: (a) => a.effect.updateTiming({ duration: 0 }), target: (a) => { a.effect.target = null; }, commit: (a) => a.commitStyles(), effect: (a) => { a.effect = null; } }[how];
    \\        return [where + `animations from ${which} on: ${how} ${at}`, () => {
    \\          // (Each of the three has its styles brought up to date before and behind it: commitStyles() does so for all of them in the middle.)
    \\          three.map(say); const lists = three.map(({ box }) => box.getAnimations({ subtree: true }).slice(which)); for (const list of lists) for (const a of list) try { does(a); } catch {} three.map(say);
    \\        }];
    \\      }
    \\      case 17: return [where + 'lists', () => same('the animations', three.map(({ box }) => box.getAnimations({ subtree: true }).map(told).join('\n')))];
    \\    }
    \\  };
    \\  globalThis.faults = faults; globalThis.turned = false;
    \\  const reads = ({ three }) => () => same('a text', three.map(say));
    \\  const plan = Array.from({ length: 13 }, (_, k) => { const out = [], add = ([what, run]) => { if (isThere(`${k + 1}: ${what}`)) out.push(run); }; for (let i = 1 + r(6); i > 0; i--) { add(change()); if (r(3)) rows.forEach((row, n) => { if (r(2)) add([n + ' is read', reads(row)]); }); if (r(2)) add(['shows', show]); } return out; });
    \\  const again = (left) => {
    \\    for (const { three, log } of rows) { same('the events', log.map((of) => of.join('\n'))); }
    \\    frame++;
    \\    for (const run of plan[frame - 1]) run();
    \\    if (left > 0) requestAnimationFrame(() => again(left - 1)); else globalThis.turned = true;
    \\  };
    \\  requestAnimationFrame(() => again(12));
    \\};
;
