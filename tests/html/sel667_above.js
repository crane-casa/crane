// What is above what at a point: a row is a content, points from its corner, and the ids of the boxes there, from the topmost down to the box around the
// content. (tests/html/sel667_above_test.zig; Chrome 160 and Firefox 162 on Linux have all of these.)
globalThis.aboveRows = [
  // The floats are above the boxes of the blocks, whose lines they stand beside, and what is on the lines above both.
  ['<div id=a style="float: left; width: 50px; height: 50px"></div><p id=c style="margin: 0; height: 60px">text</p>', [[10, 10], [10, 55], [60, 10]], 'a>c c c'],
  ['<div id=a style="float: left; width: 50px; height: 50px"><div id=b style="width: 80px; height: 20px"></div></div><div id=c style="height: 60px"><i id=d style="display: inline-block; width: 40px; height: 20px; margin-left: -20px"></i></div>', [[70, 10], [40, 10], [10, 10]], 'b>c d>b>a>c b>a>c'],
  ['<div id=a style="overflow: hidden; width: 100px; height: 50px"><div id=b style="float: left; width: 30px; height: 30px"></div></div><div id=c style="margin-top: -40px; height: 50px"></div>', [[10, 20], [50, 20]], 'b>c>a c>a'],
  ['<span id=a>aaaa</span><div id=c style="width: 50px; height: 50px; margin-top: -10px"></div>', [[5, 14]], 'a>c'],
  ['<span id=a style="display: inline-block; width: 50px; height: 50px"></span><div id=c style="width: 50px; height: 50px; margin-top: -30px"></div>', [[10, 40]], 'a>c'],
  ['<div id=a style="width: 60px"><span id=b style="display: inline-block; width: 60px; height: 30px; vertical-align: top"><div id=c style="height: 50px"></div></span></div><p id=d style="margin: 0; height: 30px"></p>', [[10, 40]], 'c>d'],
  // Each with all that is in it, in the same order: a float in a float, one in an inline block, a block in an inline box.
  ['<div id=a style="float: left; width: 100px; height: 50px"><div id=b style="float: left; width: 40px; height: 40px"></div><p id=d style="margin: 0; height: 50px"></p></div><div id=c style="height: 60px"></div>', [[10, 10], [60, 10]], 'b>d>a>c d>a>c'],
  ['<span id=a style="display: inline-block; width: 60px; height: 40px"><b id=b style="float: left; width: 30px; height: 30px"></b><p id=d style="margin: 0; height: 40px"></p></span><div id=c style="margin-top: -30px; height: 40px"></div>', [[10, 20], [50, 20]], 'b>d>a>c d>a>c'],
  ['<span id=a><div id=b style="height: 20px"></div></span><p id=c style="margin: -10px 0 0; height: 30px"></p>', [[10, 15]], 'c>b>a'],
  // The positioned ones are above all of those, wherever they are in them, but for a negative `z-index`: above the box that holds them alone.
  ['<div id=a style="float: left; width: 50px; height: 50px"><div id=b style="position: relative; width: 50px; height: 20px"></div></div><div id=c style="position: relative; height: 60px"></div>', [[10, 10], [10, 30]], 'c>b>a c>a'],
  ['<div id=a style="position: relative; z-index: 0; width: 100px; height: 100px"><div id=c style="position: absolute; z-index: -1; width: 50px; height: 50px"></div><div id=d style="width: 30px; height: 30px"></div></div>', [[10, 10], [40, 40], [70, 70]], 'd>c>a c>a a'],
  ['<div id=a style="width: 100px; height: 100px"><div id=c style="position: absolute; z-index: -1; width: 50px; height: 50px"></div></div>', [[10, 10]], 'a'],
  // One that is positioned and no more is no context of its own: what has a `z-index` in it is above and below what the page around it has. So a menu is
  // above what comes after the box that it hangs in.
  ['<div id=a style="position: relative; height: 20px"><div id=b style="position: absolute; top: 10px; z-index: 1; width: 50px; height: 50px"></div></div><div id=c style="position: relative; height: 60px"></div>', [[10, 15], [10, 40], [70, 40]], 'b>a b>c c'],
  ['<div id=a style="position: relative; height: 20px"><div id=d style="position: relative"><div id=b style="position: absolute; top: 10px; z-index: 1; width: 50px; height: 50px"></div></div></div><div id=c style="position: relative; z-index: 0; height: 60px"></div>', [[10, 40]], 'b>c'],
  ['<div id=a style="position: relative; width: 60px; height: 60px"><p id=d style="margin: 0; height: 60px"></p><div id=b style="position: relative; top: -60px; z-index: -1; width: 50px; height: 50px"></div></div><div id=c style="margin-top: -60px; height: 60px"></div>', [[10, 10], [80, 10]], 'd>a>c c'],
  ['<div id=a style="position: relative; width: 60px; height: 60px"><i id=b style="float: left; width: 30px; height: 30px"></i><p id=d style="margin: 0; height: 60px"></p><b id=e style="position: absolute; left: 0; top: 0; width: 20px; height: 20px"></b></div>', [[10, 10], [25, 10]], 'e>b>d>a b>d>a'],
  // With a `z-index` it is one, and so is one that sticks or that is contained.
  ['<div id=a style="position: relative; z-index: 0; height: 20px"><div id=b style="position: absolute; top: 10px; z-index: 1; width: 50px; height: 50px"></div></div><div id=c style="position: relative; height: 60px"></div>', [[10, 15], [10, 40]], 'b>a c>b'],
  ['<div id=a style="position: sticky; height: 20px"><div id=b style="position: absolute; top: 10px; z-index: 1; width: 50px; height: 50px"></div></div><div id=c style="position: relative; height: 60px"></div>', [[10, 40]], 'c>b'],
  ['<div id=a style="contain: layout; height: 20px"><div id=b style="position: absolute; top: 10px; z-index: 1; width: 50px; height: 50px"></div></div><div id=c style="position: relative; height: 60px"></div>', [[10, 40]], 'c>b'],
  // The rows of a table and their groups are nowhere: their cells are.
  ['<table id=t style="border-spacing: 0"><tr id=r><td id=a style="padding: 0; width: 50px; height: 50px"></td></tr></table><div id=c style="width: 30px; height: 30px; margin-top: -20px"></div>', [[10, 40], [40, 40]], 'c>a>t a>t'],
];
globalThis.above = (rows = aboveRows) => {
  const off = [], box = document.createElement('div'); box.style.cssText = 'position: relative; margin: 20px; width: 300px; height: 200px; font: 16px/20px "Liberation Sans", Arial, sans-serif'; document.body.prepend(box);
  for (const [content, points, expected] of rows) {
    box.innerHTML = content; const o = box.getBoundingClientRect();
    const found = points.map(([x, y]) => { const all = document.elementsFromPoint(o.left + x, o.top + y); return all.slice(0, all.indexOf(box)).map((e) => e.id || e.localName).join('>') || '-'; }).join(' ');
    if (found !== expected) off.push(`${content}: ${found} for ${expected}`);
  }
  box.remove(); return off.length ? off.join('\n') : 'ok';
};
