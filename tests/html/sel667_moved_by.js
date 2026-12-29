// What an animation makes of a box by the properties that it is on, whatever values it gives them now ("the user agent must act as if the will-change property ... on the element additionally includes all the
// properties animated by the animation", CSS Animations 1 3; tests/html/sel667_moved_by_test.zig). Chrome 160 holds what is fixed in it while it waits or runs, Firefox 162 and Safari 27.3 by the values alone; one
// that is over and fills is a stacking context in Firefox and Safari and none in Chrome. Each row: the keyframes, how they are played, and whether the element holds a fixed box in it then, and whether it is over a
// positioned one before it; and the same once each of its animations has come to its end.
globalThis.movedByRows = () => ({
  'none': ['', '', 'free under'],
  'a transform that is none, as it runs': ['from, to { transform: none }', '100s', 'held over'],
  'a transform that has yet to begin': ['from, to { transform: none }', '100s 100s', 'held over'],
  'a scale that has yet to begin': ['from, to { scale: 1 }', '100s 100s', 'held over'],
  'a full opacity that has yet to begin': ['from, to { opacity: 1 }', '100s 100s', 'free over'],
  'a filter that is none': ['from, to { filter: none }', '100s 100s', 'held over'],
  'a clip that is none': ['from, to { clip-path: none }', '100s 100s', 'free over'],
  'a color': ['from, to { color: red }', '100s', 'free under'],
  'one that runs and fills': ['from, to { transform: none }', '100s forwards', 'held over', 'free over'],
  'one that runs and does not': ['from, to { transform: none }', '100s', 'held over', 'free under'],
  'one that waits before it goes back': ['from, to { transform: none }', '100s 100s both', 'held over', 'free over'],
  'one that stands still': ['from, to { transform: none }', '100s infinite paused', 'held over'],
  'one that is over': ['from, to { transform: none }', '1s -5s', 'free under'],
  'one that is over and fills': ['from, to { transform: none }', '1s -5s forwards', 'free over'],
  'one that is over and has moved it': ['from, to { transform: translateX(0) }', '1s -5s forwards', 'held over'],
});
globalThis.movedBySaid = (rows = movedByRows()) => {
  const wrong = [];
  for (const [name, [frames, played, wanted, ended]] of Object.entries(rows)) {
    const frame = document.createElement('iframe'); frame.style.cssText = 'width: 200px; height: 200px; border: 0'; document.body.append(frame);
    const doc = frame.contentDocument; doc.open();
    doc.write(`<!doctype html><style>* { margin: 0 } @keyframes k { ${frames} } #a { position: absolute; left: 0; top: 0; width: 100px; height: 20px } #t { margin-left: 30px; height: 20px; ${played && `animation: k ${played}`} } #f { position: fixed; left: 0; top: 0; width: 5px; height: 5px }</style><div id=a></div><div id=t><b id=f></b></div>`); doc.close();
    const [t, f] = ['t', 'f'].map((id) => doc.getElementById(id)), now = () => `${f.getBoundingClientRect().x === 30 ? 'held' : 'free'} ${doc.elementFromPoint(60, 10) === t ? 'over' : 'under'}`, got = now();
    if (got !== wanted) wrong.push(`${name}: ${got}, not ${wanted}`);
    if (ended) { for (const one of t.getAnimations()) one.finish(); const then = now(); if (then !== ended) wrong.push(`${name}, at its end: ${then}, not ${ended}`); }
    t.style.animation = 'none';
    if (f.getBoundingClientRect().x !== 0) wrong.push(`${name}: it is held once the animation is gone`);
    frame.remove();
  }
  return wrong.join('\n') || 'ok';
};
