// What is at a point beside a round corner: rows as those of sel667_above.js, whose function runs them ("-": nothing but the box around the content). A
// corner is not there outside of its curve, for the box itself and for what the box clips. (tests/html/sel667_corners_test.zig; Chrome 160 and Firefox 162
// on Linux have all of these, but where a row says so.)
globalThis.cornerRows = [
  ['<div id=a style="width: 100px; height: 100px; border-radius: 50%"></div>', [[50, 50], [10, 10], [13, 13], [16, 16], [90, 10], [10, 90], [90, 90], [1, 50], [50, 1]], 'a - - a - - - a a'],
  ['<div id=a style="width: 100px; height: 60px; border-radius: 40px 0 20px"></div>', [[5, 5], [95, 5], [95, 55], [92, 52], [5, 55]], '- a - a a'],
  ['<div id=a style="width: 200px; height: 60px; border-radius: 80px / 20px"></div>', [[10, 5], [40, 5], [190, 55], [160, 55]], '- a - a'],
  ['<div id=a style="width: 100px; height: 80px; border-radius: 50% / 25%"></div>', [[10, 5], [30, 4]], '- a'],
  ['<div id=a style="width: 100px; height: 80px; border-radius: calc(10px + 10%)"></div>', [[3, 3], [8, 8]], '- a'],
  // Two that have no room beside one another are made smaller, and all of them with those.
  ['<div id=a style="width: 100px; height: 60px; border-radius: 100px"></div>', [[5, 5], [10, 10], [20, 8]], '- a a'],
  ['<div id=a style="width: 100px; height: 60px; border-radius: calc(infinity * 1px)"></div>', [[5, 5], [10, 10]], '- a'],
  ['<div id=a style="width: 60px; height: 60px; border-radius: 60px 20px"></div>', [[10, 10], [14, 14], [58, 2], [50, 10]], '- a - a'],
  // It is the border's edge.
  ['<div id=a style="width: 80px; height: 60px; border: 10px solid; border-radius: 30px"></div>', [[5, 5], [10, 10], [95, 75]], '- a -'],
  // What is in the box is there, but where the box clips it: to the curve of the padding's edge.
  ['<div id=a style="width: 100px; height: 100px; border-radius: 50%"><div id=b style="height: 100px"></div></div>', [[5, 5], [50, 50]], 'b b>a'],
  ['<div id=a style="width: 100px; height: 100px; border-radius: 50%; overflow: hidden"><div id=b style="height: 100px"></div></div>', [[5, 5], [50, 50]], '- b>a'],
  ['<div id=a style="width: 80px; height: 80px; border: 10px solid; border-radius: 50%; overflow: hidden"><div id=b style="height: 80px"></div></div>', [[50, 5], [19, 19], [25, 25], [5, 5]], 'a a b>a -'],
  ['<div id=a style="width: 100px; height: 90px; border: solid; border-width: 5px 30px; border-radius: 40px; overflow: hidden"><div id=b style="height: 90px"></div></div>', [[31, 8], [36, 12]], 'a b>a'],
  ['<div id=a style="width: 60px; height: 60px; border: 20px solid; border-radius: 15px; overflow: hidden"><div id=b style="height: 60px"></div></div>', [[21, 21]], 'b>a'],
  ['<div id=a style="width: 100px; height: 100px; border-radius: 50%; overflow: clip"><div id=b style="height: 100px"></div></div>', [[5, 5]], '-'],
  ['<div id=a style="width: 100px; height: 100px; border-radius: 50%; contain: paint"><div id=b style="height: 100px"></div></div>', [[5, 5]], '-'],
  // Farther out than the box the curve is as much larger, but a small one less than that ("outset-adjusted border radius", CSS Borders 4 3; Firefox has
  // the second one as much larger too).
  ['<div id=a style="position: absolute; left: 40px; top: 40px; width: 100px; height: 100px; border-radius: 50%; overflow: clip; overflow-clip-margin: 20px"><div id=b style="position: absolute; inset: -20px"></div></div>', [[25, 25], [42, 42], [30, 90]], '- b b'],
  ['<div id=a style="position: absolute; left: 40px; top: 40px; width: 100px; height: 100px; border-radius: 10px; overflow: clip; overflow-clip-margin: 30px"><div id=b style="position: absolute; inset: -40px"></div></div>', [[5, 90], [15, 15], [20, 20]], '- - b'],
  ['<div id=a style="width: 100px; height: 100px; border-radius: 50%; overflow: scroll; scrollbar-width: none"><div id=b style="height: 500px"></div></div>', [[5, 5], [95, 95], [50, 95]], '- - b>a'],
  ['<div id=a style="width: 100px; height: 100px; border-radius: 50%; overflow: hidden"><div id=b style="position: absolute; left: 0; top: 0; width: 100px; height: 100px"></div></div>', [[5, 5]], 'b'],
  ['<div id=a style="width: 100px; height: 100px; border-radius: 50%; overflow: hidden"><div id=b style="width: 100px; height: 100px; overflow: hidden"><p id=c style="margin: 0; height: 100px"></p></div></div>', [[5, 5], [50, 50]], '- c>b>a'],
  // An image, a drawing, a button, a cell, a box of an element's style.
  ['<img id=a width=100 height=100 style="border-radius: 50%; display: block">', [[5, 5], [50, 50]], '- a'],
  ['<svg id=a width=100 height=100 style="border-radius: 50%; display: block"><rect id=b width=100 height=100 /></svg>', [[5, 5], [50, 50]], '- b>a'],
  ['<button id=a style="border-radius: 50%; display: block; width: 100px; height: 100px"></button>', [[5, 5], [50, 50]], '- a'],
  ['<table id=t style="border-spacing: 0"><tr><td id=a style="padding: 0; width: 100px; height: 100px; border-radius: 50%"></td></tr></table>', [[5, 5], [50, 50]], 't a>t'],
  // With the borders of a table's cells made one the corners "have no effect" by CSS Backgrounds 3 4.6, and are round in both browsers.
  ['<table id=t style="border-collapse: collapse"><tr><td id=a style="padding: 0; width: 100px; height: 100px; border-radius: 50%"></td></tr></table>', [[5, 5]], 't'],
  ['<table id=t style="border-collapse: collapse; border-radius: 50%"><tr><td id=a style="padding: 0; width: 100px; height: 100px"></td></tr></table>', [[5, 5]], 'a'],
  ['<style>#a::before { content: ""; display: block; width: 100px; height: 100px; border-radius: 50% }</style><div id=a style="width: 100px; height: 0"></div>', [[5, 5], [50, 50]], '- a'],
  // An element's pieces on the lines have the corners of where it begins and ends.
  ['<span id=a style="padding: 20px; line-height: 60px; border-radius: 20px">text</span>', [[2, 3], [2, 57], [10, 30]], '- - a'],
  ['<span id=a style="padding: 20px; line-height: 60px; border-radius: 20px">text<br>text</span>', [[2, 3], [2, 57], [43, 3], [43, 57], [2, 63], [2, 117], [43, 63], [43, 117]], '- - a a a a - -'],
  // A box that is turned has its corners with it.
  ['<div id=a style="width: 100px; height: 100px; border-radius: 0 0 100px; transform: rotate(90deg)"></div>', [[5, 95], [95, 95]], '- a'],
  ['<div id=a style="width: 100px; height: 100px; border-radius: 50%; overflow: hidden"><div id=b style="height: 100px; transform: scale(2)"></div></div>', [[5, 5], [50, 50]], '- b>a'],
];
// The curve is that of a box that clips on both axes (CSS Borders 4 3.1), and Chrome paints it so; what it paints there it does not find. Firefox has a
// curve in both.
globalThis.oneAxisRows = [
  ['<div id=a style="width: 100px; height: 100px; border-radius: 50%; overflow: clip visible"><div id=b style="height: 100px"></div></div>', [[5, 5]], 'b'],
];
// Chrome alone has `corner-shape` (3.7).
globalThis.shapeRows = [
  ['<div id=a style="width: 100px; height: 100px; border-radius: 50px; corner-shape: bevel"></div>', [[20, 20], [30, 30], [80, 80]], '- a -'],
  ['<div id=a style="width: 100px; height: 100px; border-radius: 50px; corner-shape: scoop"></div>', [[30, 30], [40, 40]], '- a'],
  ['<div id=a style="width: 100px; height: 100px; border-radius: 50px; corner-shape: notch"></div>', [[45, 45], [55, 45]], '- -'],
  ['<div id=a style="width: 100px; height: 100px; border-radius: 40px; corner-shape: notch"></div>', [[35, 35], [45, 35], [5, 50]], '- a a'],
  ['<div id=a style="width: 100px; height: 100px; border-radius: 50px; corner-shape: square"></div>', [[2, 2]], 'a'],
  ['<div id=a style="width: 100px; height: 100px; border-radius: 50px; corner-shape: squircle"></div>', [[5, 5], [10, 10]], '- a'],
  ['<div id=a style="width: 100px; height: 100px; border-radius: 50px; corner-shape: round bevel square notch"></div>', [[10, 10], [80, 20], [98, 98], [20, 80]], '- - a -'],
  ['<div id=a style="width: 80px; height: 80px; border: 10px solid; border-radius: 50px; corner-shape: bevel; overflow: hidden"><div id=b style="height: 80px"></div></div>', [[20, 20], [27, 27], [40, 40]], '- a b>a'],
];
