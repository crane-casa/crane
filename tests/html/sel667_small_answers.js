// Small answers about style, scrolling and clips (GitHub #1405), each as Chrome 160 and Firefox 162 give it unless it says otherwise.
// (tests/html/sel667_small_answers_test.zig, which a browser runs as it stands.)
const smallAt = (html) => { const at = document.createElement('div'); document.body.prepend(at); at.innerHTML = html; return at; };
// What the browser's own style sheet says of some elements: `display`, `overflow`, `overflow-clip-margin`, `cursor`, `white-space`.
globalThis.smallStyles = () => {
  const tags = { textarea: '<textarea></textarea>', img: '<img>', canvas: '<canvas></canvas>', video: '<video></video>', audio: '<audio controls></audio>', select: '<select></select>', option: '<select><option></option></select>', label: '<label></label>', 'in a label': '<label><b></b></label>', 'a field in a label': '<label><input></label>', file: '<input type=file>', marquee: '<marquee></marquee>' };
  return Object.entries(tags).map(([name, html]) => { const at = smallAt(html); let e = at.firstChild; if (name === 'option' || name.includes('label') && e.firstChild) e = e.firstChild; const c = getComputedStyle(e); const said = `${name}: ${c.display} ${c.overflow} ${c.overflowClipMargin} ${c.cursor} ${c.whiteSpace}`; at.remove(); return said; }).join('\n');
};
// Where scrollIntoView() takes a scroller 100 px wide and high to, for a box as wide as that, a narrower and a wider one, from `scrollLeft` and 0. The box is 200 px down.
globalThis.smallScrolls = () => {
  const said = [];
  for (const [name, size, x, from] of [['as wide', 100, 200, 0], ['as wide, a part in view', 100, 50, 0], ['as wide, before', 100, 50, 300], ['as wide, in view', 100, 50, 50], ['narrower', 90, 200, 0], ['wider', 110, 200, 0], ['wider, around it', 300, 0, 50]]) {
    const at = smallAt(`<div style="position: relative; width: 100px; height: 100px; overflow: hidden"><div style="width: 1000px; height: 1000px"></div><p style="position: absolute; margin: 0; left: ${x}px; top: 200px; width: ${size}px; height: ${size}px"></p></div>`);
    const o = at.firstChild, p = o.lastChild, line = [];
    for (const how of [undefined, { block: 'nearest', inline: 'nearest' }, { block: 'end', inline: 'end' }]) { o.scrollLeft = from; o.scrollTop = 0; p.scrollIntoView(how); line.push(`${o.scrollLeft} ${o.scrollTop}`); }
    // (Chrome and Safari have it, Firefox has not.)
    if (p.scrollIntoViewIfNeeded) for (const center of [undefined, true, false]) { o.scrollLeft = from; o.scrollTop = 0; p.scrollIntoViewIfNeeded(center); line.push(`${o.scrollLeft} ${o.scrollTop}`); }
    said.push(`${name}: ${line.join(', ')}`); at.remove();
  }
  return said.join('\n');
};
// `innerText` of what is skipped, and in what is not there.
globalThis.smallTexts = () => {
  const at = smallAt('<div id=a style="content-visibility: hidden">x<p id=b>y <i id=c>z</i></p></div><div id=d style="display: none">z<p id=e>w</p></div><p id=f>before <span style="content-visibility: hidden; display: inline-block">in</span> after</p><details id=g><summary>s</summary><p id=h>text</p></details>');
  const said = ['a', 'b', 'c', 'd', 'e', 'f', 'g', 'h'].map((i) => { const e = at.querySelector('#' + i); return `${i} ${JSON.stringify(e.innerText)} ${JSON.stringify(e.outerText)} ${JSON.stringify(e.textContent.length)}`; }).join(', ');
  at.remove(); return said;
};
// What a ResizeObserver hears of a box while something skips it, and after: each step is a change, and what it hears by the end of the frame after it.
globalThis.smallObserved = {
  begin() {
    this.at = smallAt('<details open><summary>s</summary><p id=p style="margin: 0; width: 50px; height: 20px"></p></details><div><p id=q style="margin: 0; width: 50px; height: 20px"></p></div>');
    this.d = this.at.firstChild; this.p = this.at.querySelector('#p'); this.q = this.at.querySelector('#q'); this.w = this.q.parentNode; this.heard = [];
    this.ro = new ResizeObserver((entries) => this.heard.push(...entries.map((e) => `${e.target.id} ${e.contentRect.width}x${e.contentRect.height}`))); this.ro.observe(this.p); this.ro.observe(this.q);
  },
  said() { return this.heard.splice(0).join(', ') || 'nothing'; },
  steps: [['closed', (o) => { o.d.open = false; }], ['wider', (o) => { o.p.style.width = '70px'; }], ['open', (o) => { o.d.open = true; }], ['closed again', (o) => { o.d.open = false; }], ['open as it was', (o) => { o.d.open = true; }],
    ['hidden', (o) => { o.w.style.contentVisibility = 'hidden'; }], ['wider in it', (o) => { o.q.style.width = '80px'; o.q.getBoundingClientRect(); }], ['seen', (o) => { o.w.style.contentVisibility = ''; }], ['none', (o) => { o.w.style.display = 'none'; }], ['back', (o) => { o.w.style.display = ''; }]],
  async all() { const lines = [], frame = async (name) => { let done = false; requestAnimationFrame(() => setTimeout(() => { done = true; }, 0)); for (let i = 0; i < 50 && !done; i++) await new Promise((r) => setTimeout(r, 20)); lines.push(`${name}: ${this.said()}`); }; this.begin(); await frame('first'); for (const [name, step] of this.steps) { step(this); await frame(name); } this.ro.disconnect(); this.at.remove(); return lines.join('\n'); },
};
// Where a scroller is that skips its contents, how much there is to scroll in it, and where it is when they are seen again. (Firefox 162's; Chrome 160 has nothing to scroll in it until they are seen.)
globalThis.smallSkipped = () => {
  const at = smallAt('<div style="width: 100px; height: 100px; overflow: hidden"><div style="width: 300px; height: 300px"><p id=in style="margin: 0; width: 20px; height: 20px"></p></div></div><div></div>'), o = at.firstChild, w = at.lastChild, said = [];
  const now = (name, change) => { if (change) change(); said.push(`${name}: ${o.scrollLeft} ${o.scrollTop} of ${o.scrollWidth} ${o.scrollHeight}`); };
  now('scrolled', () => { o.scrollLeft = 25; o.scrollTop = 30; }); now('hidden', () => { o.style.contentVisibility = 'hidden'; }); now('moved', () => { o.scrollLeft = 40; }); now('asked for a box in it', () => at.querySelector('#in').getBoundingClientRect()); now('moved again', () => { o.scrollTop = 50; }); now('shown', () => { o.style.contentVisibility = ''; });
  now('hidden and shown', () => { o.style.contentVisibility = 'hidden'; document.body.offsetHeight; o.style.contentVisibility = ''; }); now('less to scroll while it was hidden', () => { o.style.contentVisibility = 'hidden'; document.body.offsetHeight; o.firstChild.style.width = '110px'; o.style.contentVisibility = ''; });
  now('in a hidden box', () => { w.append(o); o.firstChild.style.width = '300px'; o.scrollLeft = 25; o.scrollTop = 30; w.style.contentVisibility = 'hidden'; }); now('moved', () => { o.scrollLeft = 60; }); now('shown', () => { w.style.contentVisibility = ''; });
  at.remove(); return said.join('\n');
};
// A box of 10lh beside ten lines, where the line's height is the font's.
globalThis.smallLines = () => ['font: 20px serif', 'font: 16px monospace', 'font: 13.3333px Arial', 'font: 40px sans-serif', 'font: 20px/1.5 serif', 'font: 20px/30px serif', 'font: 0px serif'].map((css) => {
  const at = smallAt(`<div style="${css}; width: 10lh"><i style="display: block; width: 1lh"></i>X<br>X<br>X<br>X<br>X<br>X<br>X<br>X<br>X<br>X</div>`), e = at.firstChild, off = e.offsetWidth - e.offsetHeight, one = e.offsetWidth - 10 * e.firstChild.offsetWidth;
  at.remove(); return `${css}: ${off} ${Math.abs(one) <= 5 ? 'one' : one}`;
}).join('\n');
// On the root: its own line's height for a width, and the initial font's for the font's size and the line's height themselves.
globalThis.smallRootLines = () => {
  const root = document.documentElement, p = document.createElement('p'); p.style.cssText = 'position: absolute; margin: 0'; p.textContent = 'x'; document.body.append(p);
  const high = () => parseFloat(getComputedStyle(p).height), size = () => parseFloat(getComputedStyle(root).fontSize), said = [];
  root.style.cssText = 'font-size: initial; line-height: initial'; const first = high();
  for (const unit of ['1lh', '1rlh', '2lh', '2rlh']) {
    root.style.cssText = `font-size: 142px; line-height: ${unit}`; said.push(`${unit} ${high() - parseFloat(unit) * first}`);
    root.style.cssText = `font-size: ${unit}; line-height: 142px`; said.push(size() - parseFloat(unit) * first);
  }
  root.style.cssText = 'font: 30px serif'; p.style.width = '10rlh'; const ten = p.offsetWidth, one = high(); p.style.fontSize = '10px'; said.push(`rlh ${ten - 10 * one}, ${p.offsetWidth - ten}`);
  root.style.cssText = ''; p.remove(); return said.join(', ');
};
// The screen of a window whose frame has gone.
globalThis.smallScreen = () => { const f = document.createElement('iframe'); document.body.append(f); const w = f.contentWindow, s = w.screen, before = s.width > 0 && s.availHeight > 0; f.remove(); return `${before}; ${['width', 'height', 'availWidth', 'availHeight', 'availTop', 'availLeft', 'colorDepth', 'pixelDepth'].map((k) => `${k} ${s[k]}`).join(', ')}; ${w.screen === s}`; };
// The used `transform-origin`, `transform` and `perspective-origin` of what is in a drawing, by the reference box of each `transform-box`. (Firefox 162's; Chrome 160 has no reference box for
// a perspective there, and says 0px 0px.)
globalThis.smallTransforms = () => {
  const said = [];
  for (const box of ['view-box', 'fill-box', 'stroke-box', 'content-box', 'border-box']) for (const [name, html] of [
    ['rect', '<svg width=300 height=150><rect id=t x=10 y=20 width=100 height=60 stroke=black stroke-width=10 /></svg>'],
    ['viewBox', '<svg width=300 height=150 viewBox="0 0 50 50"><rect id=t x=10 y=20 width=20 height=10 stroke=black stroke-width=2 /></svg>'],
    ['inner svg', '<svg width=300 height=150><svg width=80 height=40><rect id=t x=10 y=20 width=20 height=10 /></svg></svg>'],
    ['g', '<svg width=300 height=150><g id=t><rect x=10 y=20 width=100 height=60 /></g></svg>'],
    ['empty g', '<svg width=300 height=150><g id=t></g></svg>'],
    ['in defs', '<svg width=300 height=150><defs><rect id=t width=20 height=10 /></defs></svg>'],
    ['foreignObject', '<svg width=300 height=150><foreignObject id=t x=5 y=6 width=40 height=20 style="padding: 5px"></foreignObject></svg>'],
  ]) {
    const at = smallAt(html), t = at.querySelector('#t'), c = getComputedStyle(t); t.style.transformBox = box; const own = c.transformOrigin; t.style.transform = 'translate(50%, 50%) rotate(0deg)'; const m = c.transform; t.style.transformOrigin = '50% 25%'; t.style.perspectiveOrigin = '50% 25%';
    said.push(`${box} ${name}: ${own}; ${m.replace('matrix(1, 0, 0, 1, ', '(')}; ${c.transformOrigin}; ${c.perspectiveOrigin}`); at.remove();
  }
  return said.join('\n');
};
// The points of a box 200 px wide and high, 25 px apart, that a clipPath leaves whose own clip is another one: of the page and of a drawing, and one line for both units of both clip paths,
// which make no difference. (A shape on a clipPath counts in Chrome, and not in Firefox.)
globalThis.smallClips = () => {
  const said = [], unit = (kind, box, page) => (kind === 'objectBoundingBox' ? box : page), units = ['objectBoundingBox', 'userSpaceOnUse'];
  for (const target of ['div', 'rect']) for (const [name, outerIs, innerIs] of [['two', '', ''], ['the outer moved', 'transform="translate(50 0)"', ''], ['the outer larger', 'transform="scale(2)"', ''], ['the inner moved', '', 'transform="translate(50 0)"'], ['three', '', 'clip-path="url(#smallThird)"'], ['a shape', '', 'shape']]) {
    const all = new Set();
    for (const outer of units) for (const inner of units) {
      const defs = `<clipPath id=smallThird clipPathUnits=${inner}><rect ${unit(inner, 'width=1 height=0.25', 'width=200 height=50')} /></clipPath><clipPath id=smallInner clipPathUnits=${inner} ${innerIs === 'shape' ? '' : innerIs}><circle ${unit(inner, 'cx=0.25 cy=0.25 r=0.25', 'cx=50 cy=50 r=50')} /></clipPath><clipPath id=smallOuter clipPathUnits=${outer} ${outerIs} clip-path="${innerIs === 'shape' ? 'circle(50px at 50px 50px)' : 'url(#smallInner)'}"><rect ${unit(outer, 'width=0.5 height=0.5', 'width=100 height=100')} /></clipPath>`;
      const at = smallAt(target === 'div' ? `<div style="position: absolute; left: 0; top: 0; width: 200px; height: 200px; clip-path: url(#smallOuter)"></div><svg height=0>${defs}</svg>` : `<svg width=200 height=200 style="position: absolute; left: 0; top: 0">${defs}<rect id=smallTarget width=200 height=200 clip-path="url(#smallOuter)" /></svg>`);
      const e = target === 'div' ? at.firstChild : at.querySelector('#smallTarget');
      let rows = ''; for (let y = 12; y < 200; y += 25) { for (let x = 12; x < 200; x += 25) rows += document.elementFromPoint(x, y) === e ? '#' : '.'; rows += '/'; } all.add(rows.replace(/(\.{8}\/)+$/, '')); at.remove();
    }
    said.push(`${target}, ${name}: ${[...all].join(' or ')}`);
  }
  return said.join('\n');
};
// A registered property whose value counts the element's siblings, in a rule and in the keyframes of an animation, before and after one of them goes, and of a part of a shadow tree, whose rule
// from outside may not count: both are 1 there (docs/deviations.md; GitHub #1438). Chrome 160 and Firefox 162 have 1 too, but count in a registered property all the same, 7 for 6; Firefox does not
// look at the keyframes again when a sibling goes.
globalThis.smallCounts = () => {
  const at = smallAt('<style>@property --smallN { syntax: "<integer>"; inherits: false; initial-value: 0 } @property --smallL { syntax: "<length>"; inherits: false; initial-value: 0px } @keyframes smallCount { from, to { --smallN: sibling-index(); --smallL: calc(7px * sibling-count()) } } .rule { --smallN: calc(10 * sibling-index()); --smallL: calc(1px * sibling-count()) } .frames { animation: smallCount 100s paused } div::part(it) { --smallN: calc(5 + sibling-index()) }</style><i></i><i></i><i class=rule></i><i class=frames></i><div></div>');
  const shadow = at.lastChild.attachShadow({ mode: 'open' }); shadow.innerHTML = '<u></u><u part=it></u>'; const said = [];
  const now = (name) => said.push(`${name}: ${['.rule', '.frames'].map((s) => { const c = getComputedStyle(at.querySelector(s)); return `${c.getPropertyValue('--smallN')} ${c.getPropertyValue('--smallL')}`; }).join(', ')}, ${getComputedStyle(shadow.lastChild).getPropertyValue('--smallN')}`);
  now('first'); at.querySelector('i').remove(); now('one less'); at.append(document.createElement('i')); now('one more'); at.remove(); return said.join('\n');
};
// And in the ranges of style(), in if() on the element itself and in @container on the container. Each word is a list item's: "yes" where the range holds. (Firefox 162 has no if(). Chrome 160 has
// all of these but the last word: in a custom property it counts the siblings for a rule from outside of the element's shadow tree too, docs/deviations.md.)
globalThis.smallRanges = () => {
  const at = smallAt(`<style>@property --smallL { syntax: "<length>"; inherits: false; initial-value: 0px }
    p { --smallL: calc(100px * sibling-index()); --is-two: if(style(sibling-index() = 2): yes; else: no); --even: if(style(mod(sibling-index(), 2) = 0): yes; else: no); --more: if(style(sibling-index() > 1): yes; else: no);
      --length: if(style(--smallL = calc(100px * sibling-index())): yes; else: no); --next: if(style(--smallL = calc(100px * (sibling-index() + 1))): yes; else: no); --of-three: if(style(sibling-count() = 3): yes; else: no);
      color: if(style(sibling-index() = 2): rgb(0, 128, 0); else: rgb(1, 1, 1)) }
    p::before { --is-two: if(style(sibling-index() = 2): yes; else: no) }
    @container style(sibling-index() = 2) { .two { opacity: 0.5 } } @container style(--smallL = calc(100px * sibling-index())) { .length { opacity: 0.5 } } @container style(1 < sibling-index() <= 3) { .more { opacity: 0.5 } }
    div::part(it) { --outer: if(style(sibling-index() = 1): yes; else: no) }</style><section>${'<p><b class=two></b><b class=length></b><b class=more></b></p>'.repeat(3)}</section><ol>${'<li><b class=two></b></li>'.repeat(3)}</ol><div></div>`);
  const list = at.querySelector('section'), plain = at.querySelector('ol'), said = [], shadow = at.lastChild.attachShadow({ mode: 'open' }); shadow.innerHTML = '<style>u { --inner: if(style(sibling-index() = 3): yes; else: no) }</style><u></u><u part=it></u>';
  const each = (f) => [...list.children].map(f).join(' ');
  const now = (name) => { said.push(`${name}: ${['--is-two', '--even', '--more', '--length', '--next', '--of-three'].map((n) => each((p) => getComputedStyle(p).getPropertyValue(n))).join(', ')}, ${each((p) => getComputedStyle(p).color === 'rgb(0, 128, 0)' ? 'green' : 'black')}, ${each((p) => getComputedStyle(p, '::before').getPropertyValue('--is-two'))}`);
    said.push(`  in the container: ${['.two', '.length', '.more'].map((s) => each((p) => getComputedStyle(p.querySelector(s)).opacity === '0.5' ? 'yes' : 'no')).join(', ')}`); };
  now('first'); list.append(list.firstChild); now('the first is last'); list.lastChild.remove(); now('one less');
  // (A container whose own style asks for no count.)
  const items = () => said.push(`a plain container: ${[...plain.children].map((l) => getComputedStyle(l.firstChild).opacity === '0.5' ? 'yes' : 'no').join(' ')}`); items(); plain.firstChild.remove(); items(); plain.prepend(document.createElement('li')); plain.firstChild.innerHTML = '<b class=two></b>'; items(); plain.append(plain.firstChild); items();
  const it = getComputedStyle(shadow.lastChild); said.push(`in a shadow tree: ${it.getPropertyValue('--inner')}, ${it.getPropertyValue('--outer')}`); at.remove(); return said.join('\n');
};
// A transition of a custom property from no value and to none; and what a value that an animation makes of two keeps of the taint of one (CSS Values 5 8.7.2: no url() is loaded that would tell
// what an attribute says). Chrome 160 has all of these, but that the keyframe of no value says nothing, where Firefox 162 says `initial` as here. Firefox begins no transition to the same text
// where only its taint is another.
globalThis.smallTaints = () => {
  const said = [], number = '@property --smallW { syntax: "<number>"; inherits: false; initial-value: 0 }', url = 'url("data:,a")';
  const row = (name, css, step) => { const at = smallAt(`<style>${css}</style><i data-n=42 data-m=1 data-u='${url}'></i>`), i = at.lastChild, c = getComputedStyle(i); c.backgroundImage; const more = step(i, i.getAnimations()[0]);
    said.push(`${name}: ${c.getPropertyValue('--smallW') || 'nothing'}, ${c.backgroundImage === 'none' ? 'no image' : 'an image'}${more === undefined ? '' : `, ${more}`}`); at.remove(); };
  const go = (i) => { i.className = 'go'; const all = i.getAnimations(); return all.length ? JSON.stringify(all[0].effect.getKeyframes().map((k) => k['--smallW'])) : 'no transition'; };
  const discrete = 'i { transition: --smallW 100s allow-discrete; background-image: var(--smallW) }';
  row('from nothing', `${discrete} .go { --smallW: ${url} }`, go);
  row('to nothing', `${discrete} i { --smallW: ${url} } .go { --smallW: initial }`, go);
  row('from an attribute', `${discrete} i { --smallW: attr(data-u type(*)) } .go { --smallW: none }`, go);
  row('to the same text, tainted', `${discrete} i { --smallW: ${url} } .go { --smallW: attr(data-u type(*)) }`, go);
  const frames = (from, to, at, value, more = '') => `${number} @keyframes smallF { from { --smallW: ${from} } to { --smallW: ${to} } } i { animation: smallF 100s linear -${at}s both paused; background-image: if(style(--smallW: ${value}): ${url}; else: none); ${more} }`;
  const tainted = 'attr(data-m type(<number>))';
  row('between two', frames('1', '3', 50, 2), () => {});
  row('from a tainted one, at its beginning', frames(tainted, '3', 0, 1), () => {});
  row('half way from it', frames(tainted, '3', 50, 2), () => {});
  row('at the end', frames(tainted, '3', 100, 3), () => {});
  row('to a tainted one, at the beginning', frames('3', tainted, 0, 3), () => {});
  row('added to one', frames('0', '0', 0, 42, '--smallW: attr(data-n type(<number>)); animation-composition: add'), () => {});
  row('to a tainted number that is the same', `${number} i { --smallW: 42; transition: --smallW 100s steps(1, start); background-image: if(style(--smallW: 42): ${url}; else: none) } @starting-style { i { --smallW: 0 } } .go { --smallW: attr(data-n type(<number>)) }`, (i, running) => { const before = getComputedStyle(i).backgroundImage !== 'none'; i.className = 'go'; return `an image before ${before}, ${running ? 'in a transition' : 'no transition'}`; });
  return said.join('\n');
};
// How many letters the last one of `x <c> x` stands behind, where `c` has no width: both spaces are there (CSS Text 3 4.1.1).
globalThis.smallSpaces = () => ['\u200b', '\u00ad', '\u200d', '\u2060', '\ufeff'].map((c) => {
  const at = smallAt(`<span style="font: 20px/1 monospace; white-space: normal">x ${c} x</span>`), span = at.firstChild, text = span.firstChild, r = document.createRange();
  r.setStart(text, 0); r.setEnd(text, 1); const wide = r.getBoundingClientRect().width;
  r.setStart(text, text.length - 1); r.setEnd(text, text.length);
  const said = Math.round((r.getBoundingClientRect().x - span.getBoundingClientRect().x) / wide * 10) / 10; at.remove(); return said;
}).join();
// Where the lines of a text end that has an eighth of an em between its ideographs and its letters: that is not there where a line ends between the two (`text-autospace`, CSS Text 4 8.4).
globalThis.autospaced = () => ['82px|<span>国国国国X国</span>', '82px|<span>XXXX国X</span>', '82px|国<span>国X国</span>', 'min-content|<span>国X</span>', 'max-content|<span>国X</span>', 'max-content|<span>国<b style="font-size: 40px">X</b></span>', 'max-content|<span><b style="font-size: 40px">X</b>国</span>', 'max-content|<span>国<b style="text-autospace: no-autospace">X</b></span>'].map((row) => {
  const [width, html] = row.split('|'), at = document.body.appendChild(document.createElement('div')); at.style.cssText = `position: absolute; left: 0; top: 0; width: ${width}; font: 20px/1 Ahem; text-autospace: normal`; at.innerHTML = html;
  const said = [...at.querySelector('span').getClientRects()].map((r) => [r.x, r.y, r.width].map((v) => Math.round(v * 10) / 10).join()).join('+'); at.remove(); return said;
}).join(' | ');
// The tracks of a grid whose lines go down, and of a subgrid of one whose lines do not.
globalThis.turnedTracks = () => {
  const at = smallAt(`<div style="display: grid; writing-mode: vertical-rl; width: 90px; height: 120px; grid-template-columns: 1fr 20px; grid-template-rows: 30px 1fr"></div>
    <div style="display: inline-grid; grid-auto-columns: 20px"><div style="display: grid; grid-column: 2 / span 4; writing-mode: vertical-lr; grid-template-rows: subgrid [a] repeat(auto-fill, [x]) [b]"><i style="grid-row: 1; height: 10px"></i></div></div>`);
  const out = [at.firstChild, at.lastChild.firstChild].map((e) => { const s = getComputedStyle(e); return `${s.gridTemplateColumns} / ${s.gridTemplateRows}`; }).join(' | ');
  at.remove();
  return out;
};
// Where it takes a scroller to a box whose scroll margin is its parent's, which says it in its own `style` attribute.
globalThis.smallInherited = () => {
  const at = smallAt('<div style="width: 100px; height: 100px; overflow: hidden; scroll-margin-top: 20px"><div style="height: 200px"></div><p style="margin: 0; height: 10px; scroll-margin-top: inherit"></p><div style="height: 200px"></div></div>');
  at.firstChild.children[1].scrollIntoView();
  const said = at.firstChild.scrollTop;
  at.remove();
  return String(said);
};
