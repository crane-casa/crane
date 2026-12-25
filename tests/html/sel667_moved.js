// Boxes that are somewhere else than the flow puts them, with nothing laid out for it: transforms, and boxes that stick while something is scrolled.
// Each row is run as it stands in a browser; the figures are Chrome 160's and Firefox 162's on Linux, but for a hundredth of a pixel and for what a
// line of text is high. (tests/html/sel667_moved_test.zig)
globalThis.movedRows = [
  // [content, where a, c and s are: left, top, width and height; in brackets offsetLeft, offsetTop, scrollWidth and scrollHeight; what is done first]
  ['<div id=a class=b style="transform: translate(10px, 20px)"></div>', 'a 40 50 100 50'],
  ['<div id=a class=b style="transform: translate(-50%, -50%)"></div>', 'a -20 5 100 50'],
  ['<div id=a class=b style="transform: scale(2)"></div>', 'a -20 5 200 100'],
  ['<div id=a class=b style="transform: scale(2, 0.5); transform-origin: 0 0"></div>', 'a 30 30 200 25'],
  ['<div id=a class=b style="transform: rotate(90deg)"></div>', 'a 55 5 50 100'],
  ['<div id=a class=b style="transform: rotate(45deg); transform-origin: right bottom"></div>', 'a 59.29 -26.07 106.07 106.07'],
  ['<div id=a class=b style="transform: skewX(30deg)"></div>', 'a 15.57 30 128.87 50'],
  ['<div id=a class=b style="transform: matrix(1, 0.5, -0.5, 1, 10, 20)"></div>', 'a 27.5 25 125 100'],
  ['<div id=a class=b style="translate: 10px 20%"></div>', 'a 40 40 100 50'],
  ['<div id=a class=b style="rotate: 90deg; scale: 2 0.5; translate: 5px"></div>', 'a 72.5 -45 25 200'],
  ['<div id=a class=b style="rotate: 90deg; scale: 2 0.5; translate: 5px; transform: translateX(10px) rotate(30deg)"></div>', 'a 61.67 -36.6 46.65 223.21'],
  ['<div id=a class=b style="transform: rotate(90deg)"><div id=c style="margin-left: 10px; width: 20px; height: 10px"></div></div>', 'a 55 5 50 100, c 95 15 10 20'],
  ['<div id=a class=b style="transform: scale(2)"><div id=c style="margin-left: 10px; width: 20px; height: 10px; transform: rotate(90deg)"></div></div>', 'a -20 5 200 100, c 10 -5 20 40'],
  // A drawing is moved with its box.
  ['<div id=a class=b style="transform: scale(2); transform-origin: 0 0"><svg id=s width=50 height=40 style="display: block; border: 1px solid"><rect id=c x=10 y=5 width=20 height=10 /></svg></div>', 'a 30 30 200 100, s 30 30 104 84, c 52 42 40 20'],
  ['<div class=b><svg id=s width=50 height=40 style="display: block; transform: rotate(90deg)"><rect id=c x=10 y=5 width=20 height=10 /></svg></div>', 's 35 25 40 50, c 60 35 10 20'],
  // (Chrome's. Firefox turns the box that the shape has in the drawing, and has the box around that.)
  ['<div class=b style="transform: rotate(-30deg)"><svg id=s width=50 height=40 style="display: block"><g transform="rotate(30)"><rect id=c x=10 y=5 width=20 height=10 /></g></svg></div>', 's 24.2 33.35 63.3 59.64, c 34.2 63.35 20 10'],
  // In three dimensions, and made flat at each box that does not say otherwise.
  ['<div id=a class=b style="transform: rotateY(60deg)"></div>', 'a 55 30 50 50'],
  ['<div id=a class=b style="transform: perspective(200px) rotateY(45deg)"></div>', 'a 37.05 24.63 72.99 60.74'],
  ['<div class=b style="perspective: 200px"><div id=a style="width: 60px; height: 40px; transform: rotateY(45deg)"></div></div>', 'a 33.9 27.03 47.2 44.75'],
  ['<div class=b style="perspective: 200px; perspective-origin: 0 0"><div id=a style="width: 60px; height: 40px; transform: translateZ(50px)"></div></div>', 'a 30 30 80 53.33'],
  ['<div class=b style="transform: rotateY(90deg); transform-style: preserve-3d"><div id=a style="width: 60px; height: 40px; transform: rotateY(-90deg)"></div></div>', 'a 50 30 60 40'],
  ['<div class=b style="transform: rotateY(60deg)"><div id=a style="width: 60px; height: 40px; transform: rotateY(-60deg)"></div></div>', 'a 62.5 30 15 40'],
  ['<div class=b style="transform: rotateY(60deg); transform-style: preserve-3d; overflow: clip"><div id=a style="width: 60px; height: 40px; transform: rotateY(-60deg)"></div></div>', 'a 62.5 30 15 40'],
  ['<div class=b style="transform: rotateY(60deg); transform-style: preserve-3d; opacity: 0.5"><div id=a style="width: 60px; height: 40px; transform: rotateY(-60deg)"></div></div>', 'a 62.5 30 15 40'],
  ['<div class=b style="transform: rotateY(60deg); transform-style: preserve-3d; will-change: opacity"><div id=a style="width: 60px; height: 40px; transform: rotateY(-60deg)"></div></div>', 'a 62.5 30 15 40'],
  ['<div class=b style="transform: rotateX(45deg) translateZ(20px)"><div id=a style="width: 60px; height: 40px"></div></div>', 'a 30 23.18 60 28.28'],
  // Such a box holds the fixed and the absolute ones in it.
  ['<div id=a class=b style="transform: translate(10px, 20px)"><div id=c style="position: fixed; left: 5px; top: 5px; width: 10px; height: 10px"></div></div>', 'a 40 50 100 50, c 45 55 10 10'],
  ['<div id=a class=b style="transform: translate(0)"><div><div id=c style="position: absolute; right: 5px; bottom: 5px; width: 10px; height: 10px"></div></div></div>', 'a 30 30 100 50, c 115 65 10 10'],
  ['<div class=b style="translate: 0"><div id=c style="position: fixed; inset: 5px"></div></div>', 'c 35 35 90 40'],
  ['<div class=b style="rotate: 0deg"><div id=c style="position: fixed; inset: 5px"></div></div>', 'c 35 35 90 40'],
  ['<div class=b style="scale: 1"><div id=c style="position: fixed; inset: 5px"></div></div>', 'c 35 35 90 40'],
  ['<div class=b style="perspective: 100px"><div id=c style="position: fixed; inset: 5px"></div></div>', 'c 35 35 90 40'],
  ['<div class=b style="filter: blur(0)"><div id=c style="position: fixed; inset: 5px"></div></div>', 'c 35 35 90 40'],
  ['<div class=b style="backdrop-filter: blur(1px)"><div id=c style="position: fixed; inset: 5px"></div></div>', 'c 35 35 90 40'],
  ['<div class=b style="will-change: transform"><div id=c style="position: fixed; inset: 5px"></div></div>', 'c 35 35 90 40'],
  ['<div class=b style="will-change: filter"><div id=c style="position: fixed; inset: 5px"></div></div>', 'c 35 35 90 40'],
  ['<div class=b style="will-change: opacity"><div id=c style="position: fixed; left: 5px; top: 5px; width: 10px; height: 10px"></div></div>', 'c 5 5 10 10'],
  ['<div class=b style="transform-style: preserve-3d"><div id=c style="position: fixed; inset: 5px"></div></div>', 'c 35 35 90 40'],
  ['<div class=b style="will-change: contain"><div id=c style="position: fixed; inset: 5px"></div></div>', 'c 35 35 90 40'],
  ['<div class=b style="will-change: top, -webkit-transform"><div id=c style="position: fixed; inset: 5px"></div></div>', 'c 35 35 90 40'],
  ['<div class=b style="will-change: content-visibility"><div id=c style="position: fixed; left: 5px; top: 5px; width: 10px; height: 10px"></div></div>', 'c 5 5 10 10'],
  // One that may be positioned holds the absolute ones, and stands where it stood.
  ['<div id=a style="will-change: position; top: 5px; left: 5px; width: 100px; height: 50px"><div id=c style="position: absolute; right: 0; bottom: 0; width: 10px; height: 10px"></div></div>', 'a 10 0 100 50, c 100 40 10 10'],
  ['<div style="will-change: position; width: 100px; height: 50px"><div id=c style="position: fixed; left: 5px; top: 5px; width: 10px; height: 10px"></div></div>', 'c 5 5 10 10'],
  ['<div class=b style="opacity: 0.5"><div id=c style="position: fixed; left: 5px; top: 5px; width: 10px; height: 10px"></div></div>', 'c 5 5 10 10'],
  ['<div class=b>aa <span style="transform: translate(1px); will-change: transform"><b id=c style="position: absolute; left: 5px; top: 5px; width: 10px; height: 10px"></b></span></div>', 'c 35 35 10 10'],
  // What overflows is where it is drawn; an offset is the layout's.
  ['<div id=a class=b style="overflow: auto; scrollbar-width: none"><div id=c style="width: 50px; height: 20px; transform: translate(100px, 60px)"></div></div>', 'a 30 30 100 50 (20 30 150 80), c 130 90 50 20 (0 0 50 20)'],
  // What overflows is where it is drawn; an offset is the layout's.
  ['<div id=a class=b style="overflow: auto; scrollbar-width: none"><div id=c style="width: 50px; height: 20px; transform: scale(4)"></div></div>', 'a 30 30 100 50 (20 30 125 50), c -45 0 200 80 (0 0 50 20)'],
  ['<div id=a class=b><div id=c style="width: 50px; height: 20px; transform: rotate(45deg) translate(100px)"></div></div>', 'a 30 30 100 50 (20 30 120 105), c 100.96 85.96 49.5 49.5 (0 0 50 20)'],
  ['<div id=a class=b style="transform: scale(2)"><div id=s style="overflow: auto; scrollbar-width: none; height: 30px"><div style="height: 100px"><div id=c style="height: 10px"></div></div></div></div>', 'a -20 5 200 100 (20 30 100 50), s -20 5 200 60 (0 0 100 100), c -20 -5 200 20 (0 0 100 10)', (at) => { at.s.scrollTop = 5; }],
  ['<div id=s class=b style="overflow: auto; scrollbar-width: none"><div style="height: 200px"><div id=a style="height: 40px; transform: rotate(90deg)"><div id=c style="width: 10px; height: 10px"></div></div></div></div>', 's 30 30 100 50 (20 30 100 200), a 60 -15 40 100 (0 0 100 40), c 90 -15 10 10 (0 0 10 10)', (at) => { at.s.scrollTop = 15; }],
  ['<div id=a class=b style="transform: scale(0)"><div id=c style="height: 10px"></div></div>', 'a 80 55 0 0, c 80 55 0 0'],
  // A box that holds a fixed one no more, inside of something that is scrolled.
  ['<div id=s class=b style="overflow: auto; scrollbar-width: none"><div style="height: 200px"><div id=a style="height: 40px; transform: translate(10px)"><div id=c style="position: fixed; left: 5px; top: 5px; width: 10px; height: 10px"></div></div></div></div>', 's 30 30 100 50, a 40 15 100 40, c 45 20 10 10', (at) => { at.s.scrollTop = 15; }],
  ['<style>.no { transform: none !important }</style><div id=s class=b style="overflow: auto; scrollbar-width: none"><div style="height: 200px"><div id=a style="height: 40px; transform: translate(10px)"><div id=c style="position: fixed; left: 5px; top: 5px; width: 10px; height: 10px"></div></div></div></div>', 's 30 30 100 50, a 30 15 100 40, c 5 5 10 10', (at) => { at.s.scrollTop = 15; at.c.getBoundingClientRect(); at.a.className = 'no'; }],
];
// What is at a point: the ids there, "box" for the box around, one for each point from that box's corner.
globalThis.hitRows = [
  ['<div id=a style="width: 100px; height: 100px; transform: rotate(45deg)"></div>', [[50, 50], [2, 2], [50, -15], [98, 50], [98, 98], [110, 50]], 'a box a a box a'],
  ['<div id=a style="width: 100px; height: 40px; transform: translate(50px, 20px)"><div id=c style="width: 20px; height: 20px"></div></div>', [[10, 10], [55, 25], [80, 45], [145, 55], [155, 55]], 'box c a a box'],
  ['<div id=a style="width: 50px; height: 50px; transform: scale(2); transform-origin: 0 0"><div id=c style="margin: 10px; width: 10px; height: 10px; transform: translate(10px)"></div></div>', [[5, 5], [25, 25], [45, 25], [58, 38], [62, 38], [99, 99]], 'a a a a a a'],
  ['<div id=a style="width: 50px; height: 50px; transform: scale(0)"></div>', [[25, 25], [5, 5]], 'box box'],
  ['<div id=a style="width: 50px; height: 50px; transform: rotateY(60deg)"></div>', [[25, 25], [5, 25], [14, 25], [45, 25]], 'a box a box'],
  ['<div id=a style="width: 50px; height: 50px; transform: rotateY(180deg); backface-visibility: hidden"></div>', [[25, 25]], 'box'],
  ['<div id=a style="width: 50px; height: 50px; transform: rotateY(180deg)"></div>', [[25, 25]], 'a'],
  ['<div id=a style="width: 60px; height: 60px; transform: rotateY(180deg); backface-visibility: hidden"><div id=c style="width: 60px; height: 60px; transform: translate(0); transform-style: preserve-3d"><div id=d style="width: 60px; height: 60px; transform: translateZ(5px)"></div></div></div>', [[30, 30]], 'box'],
  ['<div id=a style="width: 60px; height: 60px; transform: rotateY(180deg); transform-style: preserve-3d"><div id=c style="position: absolute; inset: 0; backface-visibility: hidden"></div><div id=d style="position: absolute; inset: 0; backface-visibility: hidden; transform: rotateY(180deg)"></div></div>', [[30, 30]], 'd'],
  ['<div id=a style="width: 60px; height: 60px; transform: scale(2); transform-origin: 0 0"><svg id=s width=50 height=40 style="display: block"><rect id=c x=10 y=5 width=20 height=10 /></svg></div>', [[15, 7], [25, 15], [55, 25], [65, 25], [110, 50]], 's c c s a'],
  // In one space the nearer one is above, and the box whose space it is stands at its own plane.
  [`<div id=s class=s><div id=a class=p style="transform: translateZ(10px)"></div><div id=c class=p style="transform: translateZ(-10px)"></div></div>`, [[50, 50]], 'a'],
  [`<div id=s class=s><div id=a class=p style="z-index: 1; transform: translateZ(-10px)"></div><div id=c class=p style="transform: translateZ(10px)"></div></div>`, [[50, 50]], 'c'],
  [`<div id=s class=s><div id=a class=p></div><div id=c class=p style="transform: translateZ(-10px)"></div></div>`, [[50, 50]], 'a'],
  [`<div id=s class=s><div id=c class=p style="transform: translateZ(-10px)"></div></div>`, [[50, 50]], 's'],
  [`<div id=s class="s flat"><div id=a class=p style="transform: translateZ(10px)"></div><div id=c class=p style="transform: translateZ(-10px)"></div></div>`, [[50, 50]], 'c'],
  [`<div id=s class=s><div id=a class=p style="transform: rotateY(45deg)"></div><div id=c class=p style="transform: rotateY(-45deg)"></div></div>`, [[30, 50], [70, 50]], 'a c'],
  [`<div id=s class=s style="transform: rotateY(30deg)"><div id=a class=p style="transform: translateZ(50px)"></div><div id=b class=p style="transform: rotateY(90deg) translateZ(50px)"></div><div id=c class=p style="transform: rotateY(180deg) translateZ(50px)"></div><div id=d class=p style="transform: rotateY(-90deg) translateZ(50px)"></div></div>`, [[10, 50], [50, 50], [90, 50], [110, 50]], 'd a a a'],
  [`<div id=s class=s><div id=a class=p style="transform: translateZ(10px)"><b id=e class=p style="z-index: -1"></b></div><div id=c class=p style="transform: translateZ(-10px)"></div></div>`, [[50, 50]], 'e'],
  [`<div id=s class=s><div id=t class="p s" style="transform: translateZ(-20px)"><div id=a class=p style="transform: translateZ(10px)"></div></div><div id=c class=p style="transform: translateZ(-15px)"></div></div>`, [[50, 50]], 's'],
  [`<div id=t style="width: 100px; height: 100px; perspective: 200px"><div id=s class=s style="transform: rotateY(180deg)"><div id=a class=p style="transform: translateZ(10px)"></div><div id=c class=p style="transform: translateZ(-10px)"></div></div></div>`, [[50, 50]], 'c'],
  // Which is above: a transformed box is painted with the positioned ones.
  ['<div id=a style="width: 50px; height: 50px; transform: translate(0)"></div><div id=c style="width: 50px; height: 50px; margin-top: -30px"></div>', [[25, 10], [25, 40], [25, 60]], 'a a c'],
  ['<div id=a style="width: 50px; height: 50px; opacity: 0.5"></div><div id=c style="width: 50px; height: 50px; margin-top: -30px"></div>', [[25, 40]], 'a'],
  ['<div id=a style="width: 50px; height: 50px; filter: blur(0)"></div><div id=c style="width: 50px; height: 50px; margin-top: -30px"></div>', [[25, 40]], 'a'],
  ['<span id=a style="opacity: 0.5; display: inline">aaaa</span><div id=c style="width: 50px; height: 50px; margin-top: -10px"></div>', [[5, 14]], 'a'],
  ['<span id=a style="transform: translate(0)">aaaa</span><div id=c style="width: 50px; height: 50px; margin-top: -10px"></div>', [[5, 14]], 'a'],
  ['<div id=a style="width: 50px; height: 50px; will-change: transform"></div><div id=c style="width: 50px; height: 50px; margin-top: -30px"></div>', [[25, 40]], 'a'],
  ['<div id=a style="width: 50px; height: 50px; will-change: position"></div><div id=c style="width: 50px; height: 50px; margin-top: -30px"></div>', [[25, 40]], 'a'],
  ['<div id=a style="width: 50px; height: 50px; will-change: mask"></div><div id=c style="width: 50px; height: 50px; margin-top: -30px"></div>', [[25, 40]], 'a'],
  ['<div id=a style="width: 50px; height: 50px; will-change: z-index"></div><div id=c style="width: 50px; height: 50px; margin-top: -30px"></div>', [[25, 40]], 'c'],
  ['<div id=a style="position: relative; height: 20px; will-change: z-index"><div id=c style="position: absolute; top: 10px; z-index: 5; width: 50px; height: 50px"></div></div><div id=d style="position: relative; height: 60px"></div>', [[10, 40]], 'd'],
  ['<div id=a style="width: 50px; height: 50px; isolation: isolate"></div><div id=c style="width: 50px; height: 50px; margin-top: -30px"></div>', [[25, 40]], 'a'],
  ['<div id=a style="width: 50px; height: 50px; mix-blend-mode: multiply"></div><div id=c style="width: 50px; height: 50px; margin-top: -30px"></div>', [[25, 40]], 'a'],
  ['<div id=a style="width: 50px; height: 50px; clip-path: inset(0)"></div><div id=c style="width: 50px; height: 50px; margin-top: -30px"></div>', [[25, 40]], 'a'],
  ['<div id=a style="width: 50px; height: 50px; perspective: 100px"></div><div id=c style="width: 50px; height: 50px; margin-top: -30px"></div>', [[25, 40]], 'a'],
  ['<div id=a style="width: 50px; height: 50px; position: sticky"></div><div id=c style="width: 50px; height: 50px; margin-top: -30px"></div>', [[25, 40]], 'a'],
  ['<div id=a style="transform: translate(0)"><div id=c style="position: absolute; z-index: -1; width: 50px; height: 50px"></div><div id=d style="width: 30px; height: 30px"></div></div>', [[10, 10], [40, 40]], 'd c'],
  ['<div id=a style="opacity: 0.9"><div id=c style="position: absolute; z-index: 5; width: 50px; height: 50px"></div></div><div id=d style="position: absolute; z-index: 1; width: 50px; height: 50px"></div>', [[10, 10]], 'd'],
  ['<div id=a style="position: relative; opacity: 0.9; height: 20px"><div id=c style="position: absolute; top: 10px; z-index: 5; width: 50px; height: 50px"></div></div><div id=d style="position: relative; height: 60px"></div>', [[10, 40]], 'd'],
  ['<div id=a style="position: relative; height: 20px"><div id=c style="position: absolute; top: 10px; z-index: 5; width: 50px; height: 50px; transform: translate(5px)"></div></div><div id=d style="transform: translate(0); height: 60px"></div>', [[10, 40]], 'c'],
  // A box that clips, in and around a transformed one.
  ['<div id=a style="width: 50px; height: 50px; overflow: hidden; transform: rotate(45deg)"><div id=c style="width: 100px; height: 100px"></div></div>', [[25, 25], [2, 2], [25, -8], [70, 25]], 'c box c box'],
  ['<div id=a style="width: 50px; height: 50px; overflow: hidden"><div id=c style="width: 50px; height: 50px; transform: translate(30px)"></div></div>', [[10, 10], [40, 10], [60, 10]], 'a c box'],
  ['<div id=s style="width: 50px; height: 50px; overflow: scroll; scrollbar-width: none; transform: scale(2); transform-origin: 0 0"><div style="height: 200px"><div id=a style="height: 20px"></div><div id=c style="height: 20px"></div></div></div>', [[10, 5], [10, 15], [10, 35], [10, 60]], 'a a c div', (at) => { at.s.scrollTop = 10; }],
];
// Boxes that stick in #s: at each scroll position, how far a and c are from the corner of #s, and their offsetTop.
globalThis.stickyRows = [
  ['<div id=s style="height: 100px"><div style="height: 40px"></div><div id=a style="position: sticky; top: 10px; height: 20px"></div><div style="height: 400px"></div></div>', [0, 20, 40, 100, 300], 'a 0,40 40; a 0,20 40; a 0,10 50; a 0,10 110; a 0,10 310'],
  ['<div id=s style="height: 100px"><div style="height: 200px"><div style="height: 40px"></div><div id=a style="position: sticky; top: 10px; height: 20px; margin: 5px 0"><div id=c style="height: 5px"></div></div></div><div style="height: 400px"></div></div>', [0, 60, 150, 170, 180, 200, 300], 'a 0,45 45 c 0,45 0; a 0,10 70 c 0,10 0; a 0,10 160 c 0,10 0; a 0,5 175 c 0,5 0; a 0,-5 175 c 0,-5 0; a 0,-25 175 c 0,-25 0; a 0,-125 175 c 0,-125 0'],
  ['<div id=s style="height: 100px"><div style="height: 300px"></div><div id=a style="position: sticky; bottom: 10px; height: 20px"></div><div style="height: 100px"></div></div>', [0, 100, 200, 240, 300], 'a 0,70 70; a 0,70 170; a 0,70 270; a 0,60 300; a 0,0 300'],
  ['<div id=s style="height: 100px"><div style="height: 50px"></div><div style="height: 200px"><div style="height: 80px"></div><div id=a style="position: sticky; top: 0; bottom: 0; height: 20px"></div></div><div style="height: 300px"></div></div>', [0, 30, 80, 150, 240, 300], 'a 0,80 80; a 0,80 110; a 0,50 130; a 0,0 150; a 0,-10 230; a 0,-70 230'],
  ['<div id=s style="height: 100px"><div style="padding: 10px; height: 300px"><div id=a style="position: sticky; top: 0; height: 200px"><div style="height: 30px"></div><div id=c style="position: sticky; top: 20px; height: 10px"></div><div style="height: 100px"></div></div></div><div style="height: 300px"></div></div>', [0, 15, 60, 120, 200, 260], 'a 10,10 10 c 10,40 30; a 10,0 15 c 10,30 30; a 10,0 60 c 10,30 30; a 10,-10 110 c 10,20 30; a 10,-90 110 c 10,20 110; a 10,-150 110 c 10,20 170'],
  ['<div id=s style="height: 100px; border: 3px solid; padding: 7px"><div id=a style="position: sticky; top: 20%; height: 20px; left: 5px"></div><div style="height: 400px"></div></div>', [0, 5, 50], 'a 10,30 27; a 10,30 32; a 10,30 77'],
  ['<div id=s style="height: 100px"><div style="width: 600px; height: 50px"><div id=a style="position: sticky; left: 10px; width: 50px; height: 20px; display: inline-block"></div></div><div style="height: 400px"></div></div>', [[0, 0], [50, 0], [300, 20], [570, 0]], 'a 10,0 0; a 10,0 0; a 10,-20 0; a 10,0 0'],
  ['<div id=s style="height: 100px"><div style="overflow: hidden"><div id=a style="position: sticky; top: 0; height: 20px"></div><div style="height: 300px"></div></div></div>', [0, 50], 'a 0,0 0; a 0,-50 0'],
  ['<div id=s style="height: 100px"><div style="overflow: clip"><div id=a style="position: sticky; top: 0; height: 20px"></div><div style="height: 300px"></div></div></div>', [0, 50], 'a 0,0 0; a 0,0 50'],
  ['<div id=s style="height: 100px"><div style="transform: scale(0.5); transform-origin: 0 0; height: 300px"><div id=a style="position: sticky; top: 10px; height: 20px"></div></div><div style="height: 300px"></div></div>', [0, 50, 200], 'a 0,5 10; a 0,-20 60; a 0,-95 210'],
  ['<div id=s style="height: 100px"><div id=a style="position: sticky; top: 0; height: 20px; transform: translate(5px, 5px)"></div><div style="height: 300px"></div></div>', [0, 50], 'a 5,5 0; a 5,5 50'],
  ['<div id=s style="height: 100px"><div style="height: 40px"></div><div id=a style="position: sticky; top: 0; height: 20px"><div id=c style="position: absolute; top: 5px; width: 10px; height: 5px"></div></div><div style="height: 300px"></div></div>', [0, 100], 'a 0,40 40 c 0,45 5; a 0,0 100 c 0,5 5'],
  ['<div id=s style="height: 100px"><div id=a style="position: sticky; height: 20px"></div><div style="height: 300px"></div></div>', [0, 50], 'a 0,0 0; a 0,-50 0'],
  ['<div id=s style="height: 100px"><table style="border-collapse: separate; border-spacing: 0"><tr><th id=a style="position: sticky; top: 0; height: 20px; padding: 0">x</th></tr><tr><td style="height: 300px"></td></tr></table></div>', [0, 50], 'a 0,0 0; a 0,0 50'],
  ['<div id=s style="height: 100px"><span><i id=a style="position: sticky; top: 10px">x</i></span><div style="height: 300px"></div></div>', [0, 50], 'a 0,10 10; a 0,10 60'],
];
// Where an image says that it is, `x` and `y` "ignoring any transforms that apply to the element and its ancestors" (CSSOM View 8), from the corner of what
// it is in: it is where it was laid out, moved by what is scrolled alone.
globalThis.imageRows = [
  ['<img id=i>', '0 0'],
  ['<img id=i style="transform: translate(40px, 30px)">', '0 0'],
  ['<div style="transform: translate(40px, 30px); padding: 5px"><img id=i></div>', '5 5'],
  ['<div style="transform: rotate(90deg); padding: 5px; width: 100px"><img id=i></div>', '5 5'],
  ['<div style="transform: scale(2); padding: 3px"><p style="margin: 0; height: 20px; width: 30px; transform: rotate(10deg)"><img id=i></p></div>', '3 3'],
  ['<div style="position: absolute; left: 5px; top: 6px; width: 50px; height: 50px; transform: translate(10px, 10px)"><img id=i style="position: fixed; left: 3px; top: 4px"></div>', '8 10'],
  ['<div id=s style="overflow: scroll; width: 100px; height: 50px; scrollbar-width: none; transform: scale(3)"><p style="margin: 0; height: 60px"></p><img id=i><p style="margin: 0; height: 160px"></p></div>', '0 45', (at) => { at.s.scrollTop = 15; }],
];
globalThis.moved = {
  to: (n) => Math.round(n * 100) / 100,
  /// The elements of `box` that have an id, by it.
  named: (box) => Object.fromEntries([...box.querySelectorAll('[id]')].map((e) => [e.id, e])),
  /// Whether two answers are the same, to two hundredths of a pixel.
  same: (found, expected) => { const a = found.split(/[ ,]/), b = expected.split(/[ ,]/); return a.length === b.length && a.every((x, i) => x === b[i] || Math.abs(parseFloat(x.replace(/[()]/g, '')) - parseFloat(b[i].replace(/[()]/g, ''))) <= 0.02); },
  run(rows, style, read) {
    const off = [], box = document.createElement('div'); document.body.style.margin = 0; document.body.prepend(box);
    for (const row of rows) { box.style.cssText = style; box.innerHTML = row[0]; const [found, expected] = read(box, this.named(box), row); if (!this.same(found, expected)) off.push(`${row[0]}: ${found} for ${expected}`); }
    box.remove(); return off.length ? off.join('\n') : 'ok';
  },
  rects() {
    return this.run(movedRows, 'position: relative; left: 10px; width: 300px; height: 200px', (box, at, [content, expected, then]) => {
      box.insertAdjacentHTML('beforeend', '<style>.b { position: absolute; left: 20px; top: 30px; width: 100px; height: 50px; font: 16px/20px Arial }</style>'); if (then) then(at);
      const all = []; for (const id in at) { const e = at[id], r = e.getBoundingClientRect(); all.push([id, r.left, r.top, r.width, r.height].map((n) => typeof n === 'string' ? n : this.to(n)).join(' ') + (expected.includes('(') ? ` (${[e.offsetLeft, e.offsetTop, e.scrollWidth, e.scrollHeight].join(' ')})` : '')); }
      return [all.join(', '), expected];
    });
  },
  hits() {
    return this.run(hitRows, 'position: relative; margin: 20px; width: 300px; height: 200px', (box, at, [content, points, expected, then]) => {
      box.insertAdjacentHTML('beforeend', '<style>.p { position: absolute; left: 0; top: 0; width: 100px; height: 100px } .s { width: 100px; height: 100px; transform-style: preserve-3d } .flat { transform-style: flat }</style>');
      if (then) then(at); const o = box.getBoundingClientRect();
      return [points.map(([x, y]) => { const e = document.elementFromPoint(o.left + x, o.top + y); return e === box ? 'box' : e?.id || e?.localName; }).join(' '), expected];
    });
  },
  images() {
    return this.run(imageRows, 'position: relative; margin: 20px; width: 300px; height: 200px', (box, at, [, expected, then]) => {
      box.insertAdjacentHTML('beforeend', '<style>img { display: block; width: 20px; height: 10px }</style>'); if (then) then(at);
      const o = box.getBoundingClientRect(); return [`${at.i.x - o.left} ${at.i.y - o.top}`, expected];
    });
  },
  /// getScreenCTM() goes on through the boxes around the drawing.
  drawn() {
    const box = document.createElement('div'); box.style.cssText = 'position: absolute; left: 30px; top: 40px; width: 100px; height: 50px; transform: scale(2) rotate(90deg)';
    box.innerHTML = '<svg width=50 height=40><rect x=10 y=5 width=20 height=10 /></svg>'; document.body.append(box);
    const m = box.querySelector('rect').getScreenCTM(), found = [m.a, m.b, m.c, m.d, m.e, m.f].map((n) => this.to(n)).join(' '); box.remove();
    return this.same(found, '0 2 -2 0 130 -35') ? 'ok' : found;
  },
  sticky() {
    return this.run(stickyRows, 'margin: 20px; width: 200px; font: 16px/20px "Liberation Sans", Arial', (box, at, [content, positions, expected]) => {
      box.insertAdjacentHTML('beforeend', '<style>#s { position: relative; overflow: scroll; scrollbar-width: none }</style>');
      return [positions.map((p) => {
        const [x, y] = Array.isArray(p) ? p : [0, p]; at.s.scrollTo(x, y); const o = at.s.getBoundingClientRect();
        return ['a', 'c'].filter((id) => at[id]).map((id) => { const r = at[id].getBoundingClientRect(); return `${id} ${this.to(r.left - o.left)},${this.to(r.top - o.top)} ${at[id].offsetTop}`; }).join(' ');
      }).join('; '), expected];
    });
  },
};
