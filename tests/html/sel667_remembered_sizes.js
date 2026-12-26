// How large an element with `contain-intrinsic-size: auto …` was before it skipped its contents (CSS Sizing 4 5.2.1; GitHub #1397). A browser runs this as it stands: each
// function answers "ok", or a line for each answer that is another one than Chrome's.
globalThis.rememberedStyles = '<style>.t { width: max-content; height: max-content } .b { contain-intrinsic-size: auto 1px auto 2px } .w { contain-intrinsic-width: auto 3px } .h { contain-intrinsic-height: auto 4px } .o { contain-intrinsic-size: auto none } .n { contain-intrinsic-size: 5px 6px } .skip { content-visibility: hidden } .v { writing-mode: vertical-lr } .none { display: none } .in { display: inline } .flex { display: flex } .large { width: 100px; height: 50px } .small { width: 75px; height: 25px }</style>';
globalThis.rememberedFrames = (win = window) => new Promise((resolve) => win.requestAnimationFrame(() => win.requestAnimationFrame(resolve)));

// Each is a list of steps for the element `t`, in `p`, around `c`: classes that it has from there on (a word before a colon says whose), "frames" to wait for the next
// rendering, a function, or [the size that it has, ...]. Its size is read only where one is asked for.
globalThis.rememberedRows = [
  ['skips its contents, was seen, and is seen again', ['c:large', 'b skip', [1, 2], 'b', [100, 50], 'frames', 'b skip', [100, 50], 'c:small', [100, 50], 'b', [75, 25], 'b skip', [100, 50], 'b', 'frames', 'b skip', [75, 25]]],
  ['nobody read a size before', ['c:large', 'b', 'frames', 'b skip', [100, 50]]],
  ['nothing in it', ['b', 'frames', 'b skip', 'c:large', [0, 0]]],
  ['never seen', ['c:large', 'b skip', 'frames', 'frames', [1, 2], 'n skip', [5, 6], 'skip', [0, 0]]],
  ['a length alone', ['c:large', 'n', 'frames', 'n skip', [5, 6]]],
  ['auto and none', ['c:large', 'o skip', [0, 0], 'o', 'frames', 'o skip', [100, 50]]],
  ['its width alone', ['c:large', 'w', 'frames', 'w h skip', [100, 4]]],
  ['its height alone', ['c:large', 'h', 'frames', 'w h skip', [3, 50]]],
  ['held to a size for a moment', ['c:large', 'b', 'frames', (o) => { o.t.style.contain = 'size'; }, [1, 2], (o) => { o.t.style.contain = ''; }, 'b skip', [100, 50]]],
  ['held to a size for a frame, which it has then', ['c:large', 'b', 'frames', (o) => { o.t.style.contain = 'size'; }, 'frames', [1, 2], (o) => { o.t.style.containIntrinsicSize = 'auto 12px'; }, [12, 12], 'b skip', [1, 2]]],
  ['held to a width for a frame', ['c:large', 'b', 'frames', (o) => { o.t.style.contain = 'inline-size'; o.c.className = 'small'; }, [1, 25], 'frames', (o) => { o.t.style.contain = ''; }, 'b skip', [1, 25]]],
  ['a text from top to bottom', ['c:large', 'b', 'frames', 'b skip', [100, 50], 'b skip v', [50, 100]]],
  ['no box for a while', ['c:large', 'b', 'frames', 'p:none', [0, 0], 'frames', 'p:', 'b skip', [100, 50]]],
  ['no box while it says auto no more', ['c:large', 'b', 'frames', 'b skip', [100, 50], 'p:none', '', [0, 0], 'frames', 'p:', 'b skip', [100, 50]]],
  ['a box that is made without auto', ['c:large', 'b', 'frames', 'b skip', 'p:none', 'skip', [0, 0], 'p:', [0, 0], 'b skip', [1, 2]]],
  ['says auto no more', ['c:large', 'b', 'frames', 'skip', [0, 0], 'b skip', [1, 2]]],
  ['says auto no more for a frame', ['c:large', 'b', 'frames', '', 'frames', 'b skip', [1, 2]]],
  ['another display', ['c:large', 'b', 'frames', 'b skip', 'c:', [100, 50], 'b skip flex', [100, 50]]],
  ['in a line for a while', ['c:large', 'b', 'frames', 'b in', [0, 0], 'frames', 'b skip', 'c:', [100, 50]]],
  ['out of the document and back in one task', ['c:large', 'b', 'frames', 'b skip', [100, 50], (o) => o.t.remove(), [0, 0], (o) => o.p.append(o.t), [100, 50]]],
  ['out of the document for a frame', ['c:large', 'b', 'frames', 'b skip', [100, 50], (o) => o.t.remove(), [0, 0], 'frames', (o) => o.p.append(o.t), [1, 2]]],
  ['out of the document with what is around it, and nothing read', ['c:large', 'b', 'frames', (o) => o.p.remove(), 'frames', 'b skip', (o) => o.at.append(o.p), [1, 2]]],
  ['in what skips its contents', ['c:large', 'b', 'frames', 'p:skip', 'c:small', 'frames', 'p:', 'b skip', [100, 50]]],
  ['by its style attribute', ['c:large', (o) => o.t.setAttribute('style', 'contain-intrinsic-size: auto 7px'), 'frames', 'skip', [100, 50]]],
  ['by its style', ['c:large', (o) => { o.t.style.containIntrinsicWidth = 'auto 8px'; }, 'frames', 'skip', [100, 0]]],
  ['by a variable', ['c:large', (o) => { o.at.style.setProperty('--a', 'auto 9px'); o.t.style.cssText = 'contain-intrinsic-size: var(--a)'; }, 'frames', 'skip', [100, 50]]],
  ['of a page that no rule says it of, when a rule comes', ['c:large', (o) => { const s = o.at.appendChild(document.createElement('style')); s.sheet.insertRule('.late { contain-intrinsic-size: auto 11px }'); }, 'late', 'frames', 'late skip', [100, 50]]],
  ['in its script\'s own observer', ['c:large', 'b', (o) => new Promise((resolve) => { new o.win.ResizeObserver((_, own) => { own.disconnect(); o.t.className = 't b skip'; resolve(); }).observe(o.t); }), [100, 50]]],
  ['in a callback of the frame, which comes before', [() => new Promise((resolve) => setTimeout(resolve, 0)), 'c:large', 'b', (o) => new Promise((resolve) => { o.win.requestAnimationFrame(() => { o.t.className = 't b skip'; o.was = [o.t.clientWidth, o.t.clientHeight]; resolve(); }); }), (o) => { if (String(o.was) !== '1,2') throw new Error(`was ${o.was}`); }, [1, 2]]],
];

const rememberedAt = (into = document.body) => {
  const at = into.appendChild(into.ownerDocument.createElement('div')); at.innerHTML = `${rememberedStyles}<div><div class=t><div></div></div></div>`;
  const p = at.children[1], t = p.firstChild; return { at, p, t, c: t.firstChild, win: at.ownerDocument.defaultView };
};
const rememberedSize = (e) => [e.clientWidth, e.clientHeight];

globalThis.rememberedMoments = async (into) => {
  const wrong = [];
  for (const [name, steps] of rememberedRows) {
    const o = rememberedAt(into); let n = 0;
    for (const step of steps) {
      n++;
      try {
        if (step === 'frames') await rememberedFrames(o.win);
        else if (typeof step === 'function') await step(o);
        else if (typeof step === 'string') { const [, whose, classes] = /^(?:([pc]):)?(.*)$/.exec(step); if (whose) o[whose].className = classes; else o.t.className = `t ${classes}`; }
        else if (String(rememberedSize(o.t)) !== String(step)) wrong.push(`${name}, step ${n}: ${rememberedSize(o.t)} (and not ${step})`);
      } catch (e) { wrong.push(`${name}, step ${n}: ${e}`); }
    }
    o.at.remove();
  }
  return wrong.join('\n') || 'ok';
};

// As in css-sizing/contain-intrinsic-size/auto-007.html: elements of every kind that nobody has asked anything about.
globalThis.rememberedKinds = async () => {
  const at = document.body.appendChild(document.createElement('div')), wrong = [];
  at.innerHTML = '<style>.k { width: max-content; height: max-content; border: 1px solid } .k::before { content: ""; display: block; width: 320px; height: 240px } .size { contain: size } .kw { contain-intrinsic-width: auto 1px } .kh { contain-intrinsic-height: auto 2px } .kb { contain-intrinsic-size: auto 3px auto 4px } .hold .k { content-visibility: hidden }</style>'
    + '<section><div></div><div style="overflow: scroll"></div><div style="display: grid"></div><div style="display: flex"></div><fieldset></fieldset>'
    + `<img src="data:image/svg+xml,${encodeURIComponent('<svg xmlns="http://www.w3.org/2000/svg" width="100" height="75"/>')}"><svg></svg><canvas></canvas><iframe></iframe><video></video>`
    + '<button></button><select><option>Lorem ipsum</select><select multiple><option>Lorem ipsum</select></section>';
  const section = at.lastChild, all = [], image = section.querySelector('img');
  await image.decode().catch(() => {});
  for (const e of [...section.children]) {
    e.classList.add('k');
    const copies = ['kw', 'kh', 'kb'].map((c) => { const copy = e.cloneNode(true); copy.classList.add(c); return copy; }), [w, h] = rememberedSize(e);
    e.classList.add('size'); const [cw, ch] = rememberedSize(e);
    copies.forEach((copy, i) => all.push([`${e.localName}${e.getAttribute('style') ? ` ${e.getAttribute('style')}` : e.multiple ? ' multiple' : ''}, ${['width', 'height', 'both'][i]}`, copy, [i === 1 ? cw : w, i === 0 ? ch : h]]));
  }
  section.replaceChildren(...all.map(([, e]) => e));
  await rememberedFrames();
  section.className = 'hold';
  for (const [name, e, size] of all) if (String(rememberedSize(e)) !== String(size)) wrong.push(`${name}: ${rememberedSize(e)} (and not ${size})`);
  at.remove();
  return wrong.join('\n') || 'ok';
};

// The sheets of a shadow tree, the document's own that script made, and a document in a frame.
globalThis.rememberedPlaces = async () => {
  const at = document.body.appendChild(document.createElement('div')), wrong = [], sheet = new CSSStyleSheet(), said = (name, e, size) => { if (String(rememberedSize(e)) !== String(size)) wrong.push(`${name}: ${rememberedSize(e)} (and not ${size})`); };
  sheet.replaceSync('.t { width: max-content; height: max-content; contain-intrinsic-size: auto 1px auto 2px } .t div { width: 100px; height: 50px } .skip { content-visibility: hidden }');
  const root = at.attachShadow({ mode: 'open' }); root.adoptedStyleSheets = [sheet]; root.innerHTML = '<div class=t><div></div></div>';
  await rememberedFrames(); root.firstChild.className = 't skip'; said('in a shadow tree', root.firstChild, [100, 50]);
  const frame = document.body.appendChild(document.createElement('iframe')); await new Promise((resolve) => { frame.onload = resolve; frame.srcdoc = '<!doctype html><body>'; });
  const inner = await rememberedMoments.call(null, frame.contentDocument.body);
  if (inner !== 'ok') wrong.push(`in a frame: ${inner}`);
  frame.remove(); at.remove();
  return wrong.join('\n') || 'ok';
};
