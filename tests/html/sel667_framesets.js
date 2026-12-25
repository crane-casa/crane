// The frames of a frameset (HTML 15.6; GitHub #1358): a row is a page in a window of 400 by 200 px, and what is in it: where the set and the frames are and
// how large, with the size of each frame's window; what is at 50,40, at 103,100, at 300,53 and at 300,150, an element by its number in that list; and
// how large the page is that can be scrolled. (tests/html/sel667_framesets_test.zig, which a browser runs as it stands.)
//
// Chrome 160 has all of these but for the rows with a C, and Firefox 162 but for those with an F: most of these are its frames that are parts of a px
// wide.
const F = (n, more = '') => Array.from({ length: n }, () => `<frame${more}>`).join('');
globalThis.frameRows = [
  // Lengths, percentages and shares, across and down.
  ['', `<frameset cols="100,*">${F(2)}</frameset>`,
    '0 0 400 200, 0 0 100 200 (100 200), 106 0 294 200 (294 200); 1 0 2 2; 400 200'],
  ['F', `<frameset rows="30%,*">${F(2)}</frameset>`,
    '0 0 400 200, 0 0 400 58 (400 58), 0 64 400 136 (400 136); 1 2 1 2; 400 200'],
  ['F', `<frameset cols="1*,2*">${F(2)}</frameset>`,
    '0 0 400 200, 0 0 131 200 (131 200), 137 0 263 200 (263 200); 1 1 2 2; 400 200'],
  ['', `<frameset cols="100,*" rows="50,*">${F(4)}</frameset>`,
    '0 0 400 200, 0 0 100 50 (100 50), 106 0 294 50 (294 50), 0 56 100 144 (100 144), 106 56 294 144 (294 144); 1 0 0 4; 400 200'],
  ['F', `<frameset cols="50,10%,*,2*">${F(4)}</frameset>`,
    '0 0 400 200, 0 0 50 200 (50 200), 56 0 38 200 (38 200), 100 0 98 200 (98 200), 204 0 196 200 (196 200); 0 3 4 4; 400 200'],
  ['F', `<frameset cols="*,*,*">${F(3)}</frameset>`,
    '0 0 400 200, 0 0 129 200 (129 200), 135 0 129 200 (129 200), 270 0 130 200 (130 200); 1 1 3 3; 400 200'],
  ['F', `<frameset cols="0*,3*">${F(2)}</frameset>`,
    '0 0 400 200, 0 0 98 200 (98 200), 104 0 296 200 (296 200); 1 0 2 2; 400 200'],
  ['', `<frameset cols="0,*">${F(2)}</frameset>`,
    '0 0 400 200, 0 0 0 200 (0 200), 6 0 394 200 (394 200); 2 2 2 2; 400 200'],
  ['F', `<frameset cols="33.3%,*,20.9">${F(3)}</frameset>`,
    '0 0 400 200, 0 0 129 200 (129 200), 135 0 239 200 (239 200), 380 0 20 200 (20 200); 1 1 2 2; 400 200'],
  // More than there is room for, and less with nothing that takes a share.
  ['', `<frameset cols="300,300">${F(2)}</frameset>`,
    '0 0 400 200, 0 0 197 200 (197 200), 203 0 197 200 (197 200); 1 1 2 2; 400 200'],
  ['', `<frameset cols="300,100,*">${F(3)}</frameset>`,
    '0 0 400 200, 0 0 291 200 (291 200), 297 0 97 200 (97 200), 400 0 0 200 (0 200); 1 1 2 2; 400 200'],
  ['', `<frameset cols="80%,80%">${F(2)}</frameset>`,
    '0 0 400 200, 0 0 197 200 (197 200), 203 0 197 200 (197 200); 1 1 2 2; 400 200'],
  ['', `<frameset cols="300,80%,*">${F(3)}</frameset>`,
    '0 0 400 200, 0 0 300 200 (300 200), 306 0 88 200 (88 200), 400 0 0 200 (0 200); 1 1 0 0; 400 200'],
  ['F', `<frameset cols="100,50">${F(2)}</frameset>`,
    '0 0 400 200, 0 0 262 200 (262 200), 268 0 132 200 (132 200); 1 1 2 2; 400 200'],
  ['F', `<frameset cols="20%,30%">${F(2)}</frameset>`,
    '0 0 400 200, 0 0 156 200 (156 200), 162 0 238 200 (238 200); 1 1 2 2; 400 200'],
  ['', `<frameset cols="100,20%">${F(2)}</frameset>`,
    '0 0 400 200, 0 0 100 200 (100 200), 106 0 294 200 (294 200); 1 0 2 2; 400 200'],
  ['', `<frameset cols="0,0">${F(2)}</frameset>`,
    '0 0 400 200, 0 0 197 200 (197 200), 203 0 197 200 (197 200); 1 1 2 2; 400 200'],
  // Too many frames, too few, and no list.
  ['', `<frameset cols="100,*">${F(3)}</frameset>`,
    '0 0 400 200, 0 0 100 200 (100 200), 106 0 294 200 (294 200), 0 0 0 0 (0 0); 1 0 2 2; 400 200'],
  ['', `<frameset cols="100,*,100">${F(1)}</frameset>`,
    '0 0 400 200, 0 0 100 200 (100 200); 1 0 0 0; 400 200'],
  ['', `<frameset>${F(2)}</frameset>`,
    '0 0 400 200, 0 0 400 200 (400 200), 0 0 0 0 (0 0); 1 1 1 1; 400 200'],
  ['', `<frameset cols="">${F(2)}</frameset>`,
    '0 0 400 200, 0 0 400 200 (400 200), 0 0 0 0 (0 0); 1 1 1 1; 400 200'],
  ['', `<frameset cols="*">${F(2)}</frameset>`,
    '0 0 400 200, 0 0 400 200 (400 200), 0 0 0 0 (0 0); 1 1 1 1; 400 200'],
  // How the lists are read.
  ['F', `<frameset cols="100px, 20 %, *">${F(3)}</frameset>`,
    '0 0 400 200, 0 0 100 200 (100 200), 106 0 77 200 (77 200), 189 0 211 200 (211 200); 1 0 3 3; 400 200'],
  ['', `<frameset cols=" 100 , * ">${F(2)}</frameset>`,
    '0 0 400 200, 0 0 100 200 (100 200), 106 0 294 200 (294 200); 1 0 2 2; 400 200'],
  ['', `<frameset cols="100,*,">${F(3)}</frameset>`,
    '0 0 400 200, 0 0 100 200 (100 200), 106 0 294 200 (294 200), 0 0 0 0 (0 0); 1 0 2 2; 400 200'],
  ['', `<frameset cols="junk,100">${F(2)}</frameset>`,
    '0 0 400 200, 0 0 0 200 (0 200), 6 0 394 200 (394 200); 2 2 2 2; 400 200'],
  ['', `<frameset cols="-50,*">${F(2)}</frameset>`,
    '0 0 400 200, 0 0 0 200 (0 200), 6 0 394 200 (394 200); 2 2 2 2; 400 200'],
  ['', `<frameset cols="1.5*,1*">${F(2)}</frameset>`,
    '0 0 400 200, 0 0 197 200 (197 200), 203 0 197 200 (197 200); 1 1 2 2; 400 200'],
  ['', `<frameset cols="100;200">${F(2)}</frameset>`,
    '0 0 400 200, 0 0 400 200 (400 200), 0 0 0 0 (0 0); 1 1 1 1; 400 200'],
  ['F', `<frameset cols=",*">${F(2)}</frameset>`,
    '0 0 400 200, 0 0 197 200 (197 200), 203 0 197 200 (197 200); 1 1 2 2; 400 200'],
  // What is between two frames.
  ['', `<frameset cols="100,*" border="0">${F(2)}</frameset>`,
    '0 0 400 200, 0 0 100 200 (100 200), 100 0 300 200 (300 200); 1 2 2 2; 400 200'],
  ['', `<frameset cols="100,*" border="20">${F(2)}</frameset>`,
    '0 0 400 200, 0 0 100 200 (100 200), 120 0 280 200 (280 200); 1 0 2 2; 400 200'],
  ['', `<frameset cols="100,*" border="5px">${F(2)}</frameset>`,
    '0 0 400 200, 0 0 100 200 (100 200), 105 0 295 200 (295 200); 1 0 2 2; 400 200'],
  ['', `<frameset cols="100,*" border="junk">${F(2)}</frameset>`,
    '0 0 400 200, 0 0 100 200 (100 200), 100 0 300 200 (300 200); 1 2 2 2; 400 200'],
  ['C', `<frameset cols="100,*" border="-5">${F(2)}</frameset>`,
    '0 0 400 200, 0 0 100 200 (100 200), 100 0 300 200 (300 200); 1 2 2 2; 400 200'],
  ['C', `<frameset cols="100,*" border="1000">${F(2)}</frameset>`,
    '0 0 400 200, 0 0 100 200 (100 200), 200 0 200 200 (200 200); 1 0 2 2; 400 200'],
  ['', `<frameset cols="100,*" frameborder="0">${F(2)}</frameset>`,
    '0 0 400 200, 0 0 100 200 (100 200), 100 0 300 200 (300 200); 1 2 2 2; 400 200'],
  ['', `<frameset cols="100,*" frameborder="NO">${F(2)}</frameset>`,
    '0 0 400 200, 0 0 100 200 (100 200), 100 0 300 200 (300 200); 1 2 2 2; 400 200'],
  ['', `<frameset cols="100,*" frameborder="yes">${F(2)}</frameset>`,
    '0 0 400 200, 0 0 100 200 (100 200), 106 0 294 200 (294 200); 1 0 2 2; 400 200'],
  ['', `<frameset cols="100,*" frameborder="junk">${F(2)}</frameset>`,
    '0 0 400 200, 0 0 100 200 (100 200), 106 0 294 200 (294 200); 1 0 2 2; 400 200'],
  ['', `<frameset cols="100,*" frameborder="0" border="8">${F(2)}</frameset>`,
    '0 0 400 200, 0 0 100 200 (100 200), 100 0 300 200 (300 200); 1 2 2 2; 400 200'],
  ['', `<frameset cols="100,*" frameborder="1" border="0">${F(2)}</frameset>`,
    '0 0 400 200, 0 0 100 200 (100 200), 100 0 300 200 (300 200); 1 2 2 2; 400 200'],
  ['', `<frameset cols="100,*" framespacing="0">${F(2)}</frameset>`,
    '0 0 400 200, 0 0 100 200 (100 200), 106 0 294 200 (294 200); 1 0 2 2; 400 200'],
  ['', `<frameset cols="100,*">${F(2, ' frameborder="0"')}</frameset>`,
    '0 0 400 200, 0 0 100 200 (100 200), 106 0 294 200 (294 200); 1 0 2 2; 400 200'],
  // One in another.
  ['', `<frameset cols="100,*"><frame><frameset rows="50,*">${F(2)}</frameset></frameset>`,
    '0 0 400 200, 0 0 100 200 (100 200), 106 0 294 200, 106 0 294 50 (294 50), 106 56 294 144 (294 144); 1 0 2 4; 400 200'],
  ['', `<frameset cols="100,*" border="10"><frame><frameset rows="50,*">${F(2)}</frameset></frameset>`,
    '0 0 400 200, 0 0 100 200 (100 200), 110 0 290 200, 110 0 290 50 (290 50), 110 60 290 140 (290 140); 1 0 2 4; 400 200'],
  ['', `<frameset cols="100,*"><frame><frameset rows="50,*" border="10">${F(2)}</frameset></frameset>`,
    '0 0 400 200, 0 0 100 200 (100 200), 106 0 294 200, 106 0 294 50 (294 50), 106 60 294 140 (294 140); 1 0 2 4; 400 200'],
  ['', `<frameset cols="100,*"><frame><frameset rows="50,*" frameborder="0">${F(2)}</frameset></frameset>`,
    '0 0 400 200, 0 0 100 200 (100 200), 106 0 294 200, 106 0 294 50 (294 50), 106 50 294 150 (294 150); 1 0 4 4; 400 200'],
  ['', `<frameset cols="100,*" frameborder="0"><frame><frameset rows="50,*">${F(2)}</frameset></frameset>`,
    '0 0 400 200, 0 0 100 200 (100 200), 100 0 300 200, 100 0 300 50 (300 50), 100 50 300 150 (300 150); 1 4 4 4; 400 200'],
  ['', `<frameset cols="100,*" frameborder="0"><frame><frameset rows="50,*" frameborder="1">${F(2)}</frameset></frameset>`,
    '0 0 400 200, 0 0 100 200 (100 200), 100 0 300 200, 100 0 300 50 (300 50), 100 50 300 150 (300 150); 1 4 4 4; 400 200'],
  ['', `<frameset cols="100,*" border="0"><frame><frameset rows="50,*" border="8">${F(2)}</frameset></frameset>`,
    '0 0 400 200, 0 0 100 200 (100 200), 100 0 300 200, 100 0 300 50 (300 50), 100 58 300 142 (300 142); 1 4 2 4; 400 200'],
  ['', `<frameset rows="50,*"><frameset cols="*,*">${F(2)}</frameset><frameset cols="100,*"><frame><frameset rows="*,*">${F(2)}</frameset></frameset></frameset>`,
    '0 0 400 200, 0 0 400 50, 0 0 197 50 (197 50), 203 0 197 50 (197 50), 0 56 400 144, 0 56 100 144 (100 144), 106 56 294 144, 106 56 294 69 (294 69), 106 131 294 69 (294 69); 2 4 0 8; 400 200'],
  // Their styles have hardly a say.
  ['', `<frameset cols="100,*"><frame style="margin: 10px; width: 20px; height: 30px; float: right"><frame style="position: absolute; left: 50px; top: 20px"></frameset>`,
    '0 0 400 200, 0 0 100 200 (100 200), 106 0 294 200 (294 200); 1 0 2 2; 400 200'],
  ['', `<frameset cols="100,*"><frame style="position: relative; left: 50px"><frame style="display: none"></frameset>`,
    '0 0 400 200, 0 0 100 200 (100 200), 106 0 294 200 (294 200); 1 0 2 2; 400 200'],
  ['F', `<frameset cols="100,*"><frame style="border: 5px solid; padding: 3px"><frame></frameset>`,
    '0 0 400 200, 0 0 100 200 (84 184), 106 0 294 200 (294 200); 1 0 2 2; 400 200'],
  ['F', `<frameset cols="100,*"><frame style="visibility: hidden"><frame style="transform: translate(5px, 6px)"></frameset>`,
    '0 0 400 200, 0 0 100 200 (100 200), 111 6 294 200 (294 200); 0 0 2 2; 405 206'],
  ['', `<frameset cols="100,*" style="border: 5px solid; padding: 5px; width: 200px; height: 100px">${F(2)}</frameset>`,
    '0 0 400 200, 0 0 100 200 (100 200), 106 0 294 200 (294 200); 1 0 2 2; 400 200'],
  ['', `<frameset cols="100,*" style="margin: 10px">${F(2)}</frameset>`,
    '10 10 400 200, 10 10 100 200 (100 200), 116 10 294 200 (294 200); 1 1 2 2; 410 220'],
  ['', `<frameset cols="100,*" style="position: absolute; left: 10px; top: 20px">${F(2)}</frameset>`,
    '0 0 400 200, 0 0 100 200 (100 200), 106 0 294 200 (294 200); 1 0 2 2; 400 200'],
  ['', `<frameset cols="100,*" style="display: none">${F(2)}</frameset>`,
    '0 0 400 200, 0 0 100 200 (100 200), 106 0 294 200 (294 200); 1 0 2 2; 400 200'],
  ['', `<frameset cols="100,*" style="display: flex; float: right">${F(2)}</frameset>`,
    '0 0 400 200, 0 0 100 200 (100 200), 106 0 294 200 (294 200); 1 0 2 2; 400 200'],
  ['F', `<frameset cols="100,*" style="visibility: hidden">${F(2)}</frameset>`,
    '0 0 400 200, 0 0 100 200 (100 200), 106 0 294 200 (294 200); html html html html; 400 200'],
];
globalThis.framesOf = (set, width = 400) => {
  const frame = document.createElement('iframe'); frame.style.cssText = `width: ${width}px; height: 200px; border: 0`; document.body.append(frame);
  const there = frame.contentDocument; there.open(); there.write('<!doctype html><title>t</title>' + set); there.close(); return frame;
};
globalThis.framesAt = (frame) => {
  const there = frame.contentDocument, all = [...there.querySelectorAll('frameset, frame')], root = there.documentElement;
  const named = (x, y) => { const at = there.elementFromPoint(x, y); return at ? (all.includes(at) ? all.indexOf(at) : at.localName) : 'null'; };
  const said = all.map((e) => { const r = e.getBoundingClientRect(); return `${r.x} ${r.y} ${r.width} ${r.height}` + (e.localName === 'frame' ? ` (${e.contentWindow.innerWidth} ${e.contentWindow.innerHeight})` : ''); });
  return `${said.join(', ')}; ${named(50, 40)} ${named(103, 100)} ${named(300, 53)} ${named(300, 150)}; ${root.scrollWidth} ${root.scrollHeight}`;
};
globalThis.framesets = (rows = frameRows) => {
  const off = [];
  for (const [, set, expected] of rows) { const frame = framesOf(set), said = framesAt(frame); frame.remove(); if (said !== expected) off.push(`${set}: ${said} for ${expected}`); }
  return off.length ? off.join('\n') : 'ok';
};
// What the frames' windows hear of when their set or the page changes, and how wide they are then. (In Chrome they hear at first of the size that they are made
// with, and nothing where the rows are taken away, which leaves them as they were.)
globalThis.frameSteps = async () => {
  const frame = framesOf('<frameset cols="100,*"><frame><frame></frameset>'), there = frame.contentDocument, set = there.querySelector('frameset'), steps = [];
  const windows = [...there.querySelectorAll('frame')].map((f) => f.contentWindow); let heard = [];
  windows.forEach((w, i) => w.addEventListener('resize', () => heard.push(i)));
  const then = async (name, change) => {
    if (change) change();
    for (let i = 0; i < 3; i++) await new Promise((done) => requestAnimationFrame(done));
    steps.push(`${name} ${heard.sort().join('') || '-'} ${[...there.querySelectorAll('frame')].map((f) => f.contentWindow.innerWidth).join(' ')}`); heard = [];
  };
  await then('first');
  await then('cols', () => { set.cols = '150,*'; });
  await then('rows', () => { set.rows = '50,*'; });
  await then('no rows', () => { set.removeAttribute('rows'); });
  await then('border', () => { set.setAttribute('border', '0'); });
  await then('page', () => { frame.style.width = '500px'; });
  await then('list', () => { set.cols = '50,150,*'; });
  await then('one more', () => { set.append(there.createElement('frame')); });
  await then('one less', () => { set.firstElementChild.remove(); });
  await then('something else', () => { set.prepend(there.createElement('div'), 'text'); });
  frame.remove(); return steps.join('; ');
};
