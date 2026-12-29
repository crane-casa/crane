// Which elements are at a pixel, whose place a point of whole numbers says (CSSOM View 5; GitHub #1742). A row is what is in a box of 400 by 200 px at the window's corner, whose elements are all
// absolutely positioned, and a line for each pixel down from 10 to 60 that has some of the element `t`: the first and the last pixel across that has. (tests/html/sel667_pixel_test.zig, which a
// browser runs as it stands.)
globalThis.pixelRows = [
  // One pixel between two; of no size; less than a 64th of a pixel, and more, at the left and at the right.
  '<i class=t style="left: 28.23px; top: 11.65px; width: 1px; height: 1px"></i>',
  '<i class=t style="left: 20.65px; top: 20.2px; width: .4px; height: .2px"></i>',
  '<i class=t style="left: 20.5px; top: 20px; width: 0; height: 3px"></i>',
  '<i class=t style="left: 20px; top: 20.5px; width: 3px; height: 0"></i>',
  '<i class=t style="left: 20.98px; top: 20px; width: 3px; height: 1px"></i>',
  '<i class=t style="left: 18px; top: 20px; width: 3.02px; height: 1px"></i>',
  // Round corners, of the box and of what clips it.
  '<i class=t style="left: 20px; top: 20px; width: 12px; height: 12px; border-radius: 50%"></i>',
  '<div style="left: 20.4px; top: 20.4px; width: 5px; height: 3px; overflow: hidden"><i class=t style="left: -20px; top: -20px; width: 100px; height: 100px"></i></div>',
  '<div style="left: 20px; top: 20px; width: 12px; height: 12px; border-radius: 50%; overflow: hidden"><i class=t style="left: -20px; top: -20px; width: 100px; height: 100px"></i></div>',
  '<div style="left: 20.4px; top: 20.4px; width: 0; height: 3px; overflow: hidden"><i class=t style="left: -20px; top: -20px; width: 100px; height: 100px"></i></div>',
  '<div style="left: 20.4px; top: 20.4px; width: 5px; height: 3px; overflow-x: clip"><i class=t style="left: -20px; top: -2px; width: 100px; height: 5px"></i></div>',
  // A clip path has the point itself, or not.
  '<i class=t style="left: 20px; top: 20px; width: 12px; height: 6px; clip-path: inset(1.4px 2.4px)"></i>',
  // Turned, and nearer.
  '<i class=t style="left: 20px; top: 20px; width: 8px; height: 8px; transform: rotate(45deg)"></i>',
  '<i class=t style="left: 20.4px; top: 20.4px; width: 1px; height: 1px; transform: scale(5); transform-origin: 0 0"></i>',
  '<i class=t style="left: 0; top: 0; width: 4px; height: 2px; transform: translate(20.5px, 20.5px)"></i>',
  // In a scroller.
  '<div style="left: 20.4px; top: 20px; width: 9px; height: 9px; overflow: hidden scroll; scrollbar-width: none"><i class=t style="left: 2.2px; top: 3px; width: 1px; height: 1px"></i></div>',
];
const put = (html) => {
  document.body.innerHTML = `<style>#w * { position: absolute }</style><div id="w" style="position: absolute; left: 0; top: 0; width: 400px; height: 200px">${html}</div>`;
  return document.querySelector('.t');
};
globalThis.pixels = () => {
  const out = [];
  for (const row of pixelRows) {
    const t = put(row), lines = [];
    for (let y = 10; y < 60; y++) {
      let first = null, last;
      for (let x = 10; x < 60; x++) if (document.elementFromPoint(x, y) === t) { first ??= x; last = x; }
      if (first !== null) lines.push(`${y}: ${first}-${last}`);
    }
    out.push(lines.join(', ') || 'nowhere');
  }
  document.body.innerHTML = '';
  return out.join('\n');
};
// Of two beside each other, which share a pixel, the upper one is there first: it is the one that was painted last.
globalThis.shared = () => {
  put('<i class=t id=a style="left: 10px; top: 20px; width: 10.5px; height: 9px"></i><i id=b style="left: 20.5px; top: 20px; width: 9px; height: 9px"></i>');
  const out = [19, 20, 21].map((x) => x + document.elementsFromPoint(x, 22).slice(0, 2).map((e) => e.id).join(''));
  document.body.innerHTML = '';
  return out.join(' ');
};
