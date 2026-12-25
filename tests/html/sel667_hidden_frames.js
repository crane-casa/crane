// Documents of frames that have no box (HTML "being rendered", CSSOM View; GitHub #787): a row is how the frame is hidden, and what is asked in it: the
// size of its window and whether a media query of the width holds; how wide the text's box is, how many rectangles it and its text have, and whether it is
// visible; what is at 20,12 and at the corner; how large the root is, and how much of the page there is; whether there is a style, and what text; whether the
// field takes the focus, and whether an editing command does anything. (tests/html/sel667_hidden_frames_test.zig.)
//
// Firefox 162 has all of these but for the rows with an F, and Chrome 160 but for those with a C: there an element in such a frame has a style, and a window
// that was seen keeps the size that it had.
const NONE = '0x0 false; 0 0 0 false; null null; 0/0/0; -- "text"; false false';
const SHOWN = '300x150 true; 284 1 1 true; d html; 300/300/150; styled "te"; true true';
const make = (parent, css = '') => {
  const frame = parent.ownerDocument.createElement('iframe'); frame.setAttribute('style', 'width: 300px; height: 150px; border: 0; ' + css); parent.append(frame);
  const there = frame.contentDocument; there.open();
  there.write('<!doctype html><style>body { margin: 8px } div { height: 18px } input { display: block; box-sizing: border-box; width: 100px; height: 20px } p { margin: 0; height: 40px }</style>');
  there.write('<div id=d>te<span hidden>xt</span></div><input id=i><p id=e contenteditable>ab</p>'); there.close();
  return frame;
};
const box = (css, name = 'div') => { const at = document.createElement(name); at.style.cssText = css; document.body.append(at); return at; };
const asked = (frame) => {
  const there = frame.contentDocument, at = frame.contentWindow, d = there.getElementById('d'), field = there.getElementById('i'), edited = there.getElementById('e'), root = there.documentElement;
  const letters = there.createRange(); letters.selectNodeContents(d); const named = (e) => (e ? e.id || e.localName : 'null');
  const said = [`${at.innerWidth}x${at.innerHeight} ${at.matchMedia('(min-width: 1px)').matches}`, `${d.offsetWidth} ${d.getClientRects().length} ${letters.getClientRects().length} ${d.checkVisibility()}`,
    `${named(there.elementFromPoint(20, 12))} ${named(there.elementFromPoint(0, 0))}`, `${root.clientWidth}/${root.scrollWidth}/${root.scrollHeight}`,
    `${at.getComputedStyle(d).length > 0 ? 'styled' : '--'} "${d.innerText}"`];
  field.focus(); const focused = there.activeElement === field; field.blur();
  const selection = at.getSelection(); if (selection) selection.collapse(edited.firstChild, 1);
  const wrote = there.execCommand('insertText', false, 'X'); if (wrote) edited.textContent = 'ab';
  return [...said, `${focused} ${wrote}`].join('; ');
};
globalThis.hiddenRows = [
  // From the start, by itself, by what it is in, and by not being in the flat tree.
  ['C', () => make(document.body, 'display: none'), NONE],
  ['C', () => { const frame = make(document.body); frame.hidden = true; return frame; }, NONE],
  ['C', () => make(box('display: none')), NONE],
  ['C', () => make(box('display: none').appendChild(document.createElement('p'))), NONE],
  ['C', () => { const host = box(''); host.attachShadow({ mode: 'open' }); return make(host); }, NONE],
  ['', () => { const host = box(''); host.attachShadow({ mode: 'open' }).innerHTML = '<p><slot></slot></p>'; return make(host); }, SHOWN],
  ['', () => { const frame = make(document.body, 'display: none'); asked(frame); frame.style.display = ''; return frame; }, SHOWN],
  // Later, after it was asked where it was seen.
  ['C', () => { const frame = make(document.body); asked(frame); frame.style.display = 'none'; return frame; }, NONE],
  ['C', () => { const around = box(''), frame = make(around); asked(frame); around.style.display = 'none'; return frame; }, NONE],
  ['', () => { const frame = make(document.body); asked(frame); frame.style.display = 'none'; asked(frame); frame.style.display = ''; return frame; }, SHOWN],
  ['', () => { const around = box(''), frame = make(around); asked(frame); around.style.display = 'none'; asked(frame); around.style.display = 'block'; return frame; }, SHOWN],
  // With a frame between them, whichever of the two is hidden.
  ['C', () => make(make(document.body, 'display: none').contentDocument.body), NONE],
  ['C', () => make(make(document.body).contentDocument.body, 'display: none'), NONE],
  ['C', () => make(make(box('display: none')).contentDocument.body), NONE],
  ['C', () => make(make(make(document.body, 'display: none').contentDocument.body).contentDocument.body), NONE],
  ['C', () => { const outer = make(document.body), inner = make(outer.contentDocument.body); asked(inner); outer.style.display = 'none'; return inner; }, NONE],
  ['', () => { const outer = make(document.body, 'display: none'), inner = make(outer.contentDocument.body); asked(inner); outer.style.display = ''; return inner; }, SHOWN],
  ['', () => { const outer = make(document.body), inner = make(outer.contentDocument.body); asked(inner); outer.style.display = 'none'; asked(inner); outer.style.display = ''; return inner; }, SHOWN],
  // Not one of those: a frame that nobody sees, one with no size, one that is out of sight.
  ['F', () => make(document.body, 'visibility: hidden'), SHOWN],
  ['', () => make(document.body, 'opacity: 0'), SHOWN],
  ['', () => make(document.body, 'position: absolute; left: -9999px'), SHOWN],
  ['', () => make(document.body, 'width: 0; height: 0'), '0x0 false; 0 1 1 true; null null; 0/108/94; styled "te"; true true'],
  // In what something skips it is as an element of the page around it is there: with a box, for who asks for that, and not seen (CSS Contain 2 4). In Chrome
  // it has no size there until a script asks for the frame's own, and in Firefox what is in it is seen.
  ['CF', () => make(box('content-visibility: hidden')), '300x150 true; 284 1 1 false; d html; 300/300/150; styled "text"; false false'],
  ['CF', () => make(box('', 'details')), '300x150 true; 284 1 1 false; d html; 300/300/150; styled "text"; false false'],
  ['', () => { const more = box('', 'details'); more.open = true; return make(more); }, SHOWN],
];
globalThis.hiddenFrames = (rows = hiddenRows) => {
  const off = [];
  for (const [index, [, frame, expected]] of rows.entries()) {
    const found = asked(frame()); document.body.replaceChildren();
    if (found !== expected) off.push(`${index} ${String(frame).slice(6)}: ${found} for ${expected}`);
  }
  return off.length ? off.join('\n') : 'ok';
};
// What a frame hears of its size: whether `resize` and a media query's `change` were fired as it is hidden, seen and hidden again, and how wide it is then. In
// Firefox the first time that it is seen fires no `resize`, and in Chrome the window keeps its width while it is hidden. (The page keeps the list: one that it
// does not keep is another matter.)
globalThis.hiddenFrameEvents = async () => {
  const frame = make(document.body, 'display: none'), at = frame.contentWindow, steps = []; let resized = 0, changed = 0;
  const list = at.matchMedia('(min-width: 1px)'); globalThis.keptList = list;
  at.addEventListener('resize', () => resized++); list.addEventListener('change', () => changed++);
  const then = async (name, css) => {
    if (css) frame.style.cssText += css;
    for (let i = 0; i < 3; i++) await new Promise((done) => requestAnimationFrame(done));
    steps.push(`${name} ${resized} ${changed} ${at.innerWidth}`); resized = changed = 0;
  };
  await then('hidden');
  await then('seen', 'display: block');
  await then('hidden', 'display: none');
  await then('as large', 'display: block');
  await then('hidden', 'display: none');
  await then('narrower', 'width: 200px');
  await then('seen', 'display: block');
  await then('wider', 'width: 250px');
  frame.remove(); return steps.join('; ');
};
