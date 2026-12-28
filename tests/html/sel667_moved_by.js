// What an animation makes of a box by the properties that it is on, whatever values it gives them now ("the user agent must act as if the will-change property ... on the element additionally includes all the
// properties animated by the animation", CSS Animations 1 3; tests/html/sel667_moved_by_test.zig; Firefox 162 has all of it but for a filter, Safari 27.3 all; in Chrome 160 one that waits or runs holds what is fixed too, and one that is over is no stacking context). Each row: the keyframes, how they are played, and whether the element holds
// a fixed box in it then, and whether it is over a positioned one before it.
globalThis.movedByRows = () => ({
  'none': ['', '', 'free under'],
  'a transform that is none, as it runs': ['from, to { transform: none }', '100s', 'free over'],
  'a transform that has yet to begin': ['from, to { transform: none }', '100s 100s', 'free over'],
  'a scale that has yet to begin': ['from, to { scale: 1 }', '100s 100s', 'free over'],
  'a full opacity that has yet to begin': ['from, to { opacity: 1 }', '100s 100s', 'free over'],
  'a filter that is none': ['from, to { filter: none }', '100s 100s', 'free over'],
  'a clip that is none': ['from, to { clip-path: none }', '100s 100s', 'free over'],
  'a color': ['from, to { color: red }', '100s', 'free under'],
  'one that is over': ['from, to { transform: none }', '1s -5s', 'free under'],
  'one that is over and fills': ['from, to { transform: none }', '1s -5s forwards', 'free over'],
  'one that is over and has moved it': ['from, to { transform: translateX(0) }', '1s -5s forwards', 'held over'],
});
globalThis.movedBySaid = (rows = movedByRows()) => {
  const wrong = [];
  for (const [name, [frames, played, wanted]] of Object.entries(rows)) {
    const frame = document.createElement('iframe'); frame.style.cssText = 'width: 200px; height: 200px; border: 0'; document.body.append(frame);
    const doc = frame.contentDocument; doc.open();
    doc.write(`<!doctype html><style>* { margin: 0 } @keyframes k { ${frames} } #a { position: absolute; left: 0; top: 0; width: 100px; height: 20px } #t { margin-left: 30px; height: 20px; ${played && `animation: k ${played}`} } #f { position: fixed; left: 0; top: 0; width: 5px; height: 5px }</style><div id=a></div><div id=t><b id=f></b></div>`); doc.close();
    const [t, f] = ['t', 'f'].map((id) => doc.getElementById(id)), got = `${f.getBoundingClientRect().x === 30 ? 'held' : 'free'} ${doc.elementFromPoint(60, 10) === t ? 'over' : 'under'}`;
    if (got !== wanted) wrong.push(`${name}: ${got}, not ${wanted}`);
    t.style.animation = 'none';
    if (f.getBoundingClientRect().x !== 0) wrong.push(`${name}: it is held once the animation is gone`);
    frame.remove();
  }
  return wrong.join('\n') || 'ok';
};
