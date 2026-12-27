// Where the elements of a drawing are: for each, getCTM(); getScreenCTM(); getBBox(); getBoundingClientRect() and the number of its rectangles, as
// Chrome 160 said on 2026-12-24, and the elements at points of the page. Firefox 162 and Safari 27.3 were asked the same, and agree on most of it.
// What Crane says otherwise has its reason in src/dom/svg_geometry.zig: the box of a turned shape is the smallest around it, an element that is
// in no place still has a box of its own, and getBBox() takes options (Firefox).
const S = ([m]) => `<svg id=s width=100 height=50>${m}</svg>`, S2 = ([m]) => `<svg id=s width=200 height=100>${m}</svg>`;
const places = [
  ['issue', '<svg id=s width=100 height=50 viewBox="0 0 200 100"><g id=g transform="translate(20 0)"><rect id=r x=40 y=20 width=30 height=30 /></g></svg>', { s: '0.5 0 0 0.5 0 0; 0.5 0 0 0.5 8 8; 60 20 30 30; 8 8 100 50 1', g: '0.5 0 0 0.5 10 0; 0.5 0 0 0.5 18 8; 40 20 30 30; 38 18 15 15 1', r: '0.5 0 0 0.5 10 0; 0.5 0 0 0.5 18 8; 40 20 30 30; 38 18 15 15 1' }],
  ['ratio default', '<svg id=s width=100 height=50 viewBox="0 0 10 10" preserveAspectRatio=""><rect id=r x=1 y=2 width=3 height=4 /></svg>', { s: '5 0 0 5 25 0; 5 0 0 5 33 8; 1 2 3 4; 8 8 100 50 1', r: '5 0 0 5 25 0; 5 0 0 5 33 8; 1 2 3 4; 38 18 15 20 1' }],
  ['ratio xMinYMin', '<svg id=s width=100 height=50 viewBox="0 0 10 10" preserveAspectRatio="xMinYMin"><rect id=r x=1 y=2 width=3 height=4 /></svg>', { s: '5 0 0 5 0 0; 5 0 0 5 8 8; 1 2 3 4; 8 8 100 50 1', r: '5 0 0 5 0 0; 5 0 0 5 8 8; 1 2 3 4; 13 18 15 20 1' }],
  ['ratio xMaxYMax slice', '<svg id=s width=100 height=50 viewBox="0 0 10 10" preserveAspectRatio="xMaxYMax slice"><rect id=r x=1 y=2 width=3 height=4 /></svg>', { s: '10 0 0 10 0 -50; 10 0 0 10 8 -42; 1 2 3 4; 8 8 100 50 1', r: '10 0 0 10 0 -50; 10 0 0 10 8 -42; 1 2 3 4; 18 -22 30 40 1' }],
  ['ratio none', '<svg id=s width=100 height=50 viewBox="0 0 10 10" preserveAspectRatio="none"><rect id=r x=1 y=2 width=3 height=4 /></svg>', { s: '10 0 0 5 0 0; 10 0 0 5 8 8; 1 2 3 4; 8 8 100 50 1', r: '10 0 0 5 0 0; 10 0 0 5 8 8; 1 2 3 4; 18 18 30 20 1' }],
  ['ratio xMidYMid slice', '<svg id=s width=100 height=50 viewBox="0 0 10 10" preserveAspectRatio="xMidYMid slice"><rect id=r x=1 y=2 width=3 height=4 /></svg>', { s: '10 0 0 10 0 -25; 10 0 0 10 8 -17; 1 2 3 4; 8 8 100 50 1', r: '10 0 0 10 0 -25; 10 0 0 10 8 -17; 1 2 3 4; 18 3 30 40 1' }],
  ['viewBox with an origin', '<svg id=s width=100 height=50 viewBox="-5 5 20 10"><rect id=r width=3 height=4 /></svg>', { s: '5 0 0 5 25 -25; 5 0 0 5 33 -17; 0 0 3 4; 8 8 100 50 1', r: '5 0 0 5 25 -25; 5 0 0 5 33 -17; 0 0 3 4; 33 -17 15 20 1' }],
  ['no viewBox', S`<rect id=r x=1 y=2 width=3 height=4 />`, { s: '1 0 0 1 0 0; 1 0 0 1 8 8; 1 2 3 4; 8 8 100 50 1', r: '1 0 0 1 0 0; 1 0 0 1 8 8; 1 2 3 4; 9 10 3 4 1' }],
  ['empty viewBox', '<svg id=s width=100 height=50 viewBox="0 0 0 10"><rect id=r x=1 y=2 width=3 height=4 /></svg>', { s: '1 0 0 1 0 0; 1 0 0 1 8 8; 1 2 3 4; 8 8 100 50 1', r: '1 0 0 1 0 0; 1 0 0 1 8 8; 1 2 3 4; 9 10 3 4 1' }],
  ['nested', '<svg id=s width=100 height=50 viewBox="0 0 200 100"><svg id=n x=10 y=20 width=50 height=40 viewBox="0 0 5 5"><rect id=r x=1 y=1 width=2 height=2 /></svg></svg>', { s: '0.5 0 0 0.5 0 0; 0.5 0 0 0.5 8 8; 23 28 16 16; 8 8 100 50 1', n: '4 0 0 4 7.5 10; 4 0 0 4 15.5 18; 1 1 2 2; 19.5 22 8 8 1', r: '8 0 0 8 15 20; 4 0 0 4 15.5 18; 1 1 2 2; 19.5 22 8 8 1' }],
  ['nested in per cent', S`<g transform="scale(2)"><svg id=n x="10%" width="50%" height="50%" viewBox="0 0 5 5"><rect id=r x=1 y=1 width=2 height=2 /></svg></g>`, { n: '10 0 0 10 45 0; 10 0 0 10 53 8; 1 1 2 2; 63 18 20 20 1', r: '5 0 0 5 22.5 0; 10 0 0 10 53 8; 1 1 2 2; 63 18 20 20 1' }],
  ['nested, no size', S`<svg id=n x=5 y=6><rect id=r x=1 y=1 width="50%" height="10%" /></svg>`, { n: '1 0 0 1 5 6; 1 0 0 1 13 14; 1 1 50 5; 14 15 50 5 1', r: '1 0 0 1 5 6; 1 0 0 1 13 14; 1 1 50 5; 14 15 50 5 1' }],
  ['use', S`<defs><rect id=o x=1 y=2 width=3 height=4 /></defs><use id=u href="#o" x=10 y=20 transform="scale(2)" />`, { u: '2 0 0 2 0 0; 2 0 0 2 8 8; 11 22 3 4; 30 52 6 8 1', o: '1 0 0 1 0 0; 1 0 0 1 8 8; 1 2 3 4; 0 0 0 0 0' }],
  ['use of a symbol', S`<symbol id=y viewBox="0 0 10 10"><rect id=o x=1 y=2 width=3 height=4 /></symbol><use id=u href="#y" x=10 y=5 width=20 height=20 />`, { u: '1 0 0 1 0 0; 1 0 0 1 8 8; 12 9 6 8; 20 17 6 8 1', o: '1 0 0 1 0 0; 1 0 0 1 8 8; 1 2 3 4; 0 0 0 0 0' }],
  ['use of a g', S`<g id=o transform="translate(5 5)"><circle cx=5 cy=5 r=5 /><rect x=20 width=5 height=5 /></g><use id=u href="#o" x=10 y=20 />`, { u: '1 0 0 1 0 0; 1 0 0 1 8 8; 15 25 25 10; 23 33 25 10 1', o: '1 0 0 1 5 5; 1 0 0 1 13 13; 0 0 25 10; 13 13 25 10 1' }],
  ['transform=rotate(90)', S`<rect id=r x=10 y=20 width=30 height=10 transform="rotate(90)" />`, { r: '0 1 -1 0 0 0; 0 1 -1 0 8 8; 10 20 30 10; -22 18 10 30 1' }],
  ['transform=rotate(30 10 10)', S`<rect id=r x=10 y=20 width=30 height=10 transform="rotate(30 10 10)" />`, { r: '0.87 0.5 -0.5 0.87 6.34 -3.66; 0.87 0.5 -0.5 0.87 14.34 4.34; 10 20 30 10; 8 26.66 30.98 23.66 1' }],
  ['transform=scale(2 3)', S`<rect id=r x=10 y=20 width=30 height=10 transform="scale(2 3)" />`, { r: '2 0 0 3 0 0; 2 0 0 3 8 8; 10 20 30 10; 28 68 60 30 1' }],
  ['transform=skewX(45)', S`<rect id=r x=10 y=20 width=30 height=10 transform="skewX(45)" />`, { r: '1 0 1 1 0 0; 1 0 1 1 8 8; 10 20 30 10; 38 28 40 10 1' }],
  ['transform=matrix(1 2 3 4 5 6)', S`<rect id=r x=10 y=20 width=30 height=10 transform="matrix(1 2 3 4 5 6)" />`, { r: '1 2 3 4 5 6; 1 2 3 4 13 14; 10 20 30 10; 83 114 60 100 1' }],
  ['transform=translate(5) rotate(90) scale(2)', S`<rect id=r x=10 y=20 width=30 height=10 transform="translate(5) rotate(90) scale(2)" />`, { r: '0 2 -2 0 5 0; 0 2 -2 0 13 8; 10 20 30 10; -47 28 20 60 1' }],
  ['transform=scale(0)', S`<rect id=r x=10 y=20 width=30 height=10 transform="scale(0)" />`, { r: '0 0 0 0 0 0; 0 0 0 0 8 8; 10 20 30 10; 8 8 0 0 1' }],
  ['transform=nonsense', S`<rect id=r x=10 y=20 width=30 height=10 transform="nonsense" />`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 10 20 30 10; 18 28 30 10 1' }],
  ['css rotate', S`<rect id=r x=10 y=20 width=30 height=10 style="transform: rotate(90deg)" />`, { r: '0 1 -1 0 0 0; 0 1 -1 0 8 8; 10 20 30 10; -22 18 10 30 1' }],
  ['css rotate, origin center', S`<rect id=r x=10 y=20 width=30 height=10 style="transform: rotate(90deg); transform-origin: center" />`, { r: '0 1 -1 0 75 -25; 0 1 -1 0 83 -17; 10 20 30 10; 53 -7 10 30 1' }],
  ['css rotate, fill-box', S`<rect id=r x=10 y=20 width=30 height=10 style="transform: rotate(90deg); transform-box: fill-box; transform-origin: center" />`, { r: '0 1 -1 0 50 0; 0 1 -1 0 58 8; 10 20 30 10; 28 18 10 30 1' }],
  ['css translate per cent', S`<rect id=r x=10 y=20 width=30 height=10 style="transform: translate(10%, 20px)" />`, { r: '1 0 0 1 10 20; 1 0 0 1 18 28; 10 20 30 10; 28 48 30 10 1' }],
  ['css over attribute', S`<rect id=r x=10 y=20 width=30 height=10 transform="translate(50)" style="transform: translate(5px)" />`, { r: '1 0 0 1 5 0; 1 0 0 1 13 8; 10 20 30 10; 23 28 30 10 1' }],
  ['css rotate and scale properties', S`<rect id=r x=10 y=20 width=30 height=10 style="translate: 5px 5px; scale: 2" />`, { r: '2 0 0 2 5 5; 2 0 0 2 13 13; 10 20 30 10; 33 53 60 20 1' }],
  ['circle', S`<circle id=r cx=10 cy=20 r=5 />`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 5 15 10 10; 13 23 10 10 1' }],
  ['circle without r', S`<circle id=r cx=10 cy=20 />`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 0 0 0 0; 8 8 0 0 1' }],
  ['ellipse', S`<ellipse id=r cx=10 cy=20 rx=5 ry=3 />`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 5 17 10 6; 13 25 10 6 1' }],
  ['line', S`<line id=r x1=5 y1=6 x2=1 y2=16 />`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 1 6 4 10; 9 14 4 10 1' }],
  ['line, flat', S`<line id=r x1=5 y1=6 x2=15 y2=6 />`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 5 6 10 0; 13 14 10 0 1' }],
  ['polyline', S`<polyline id=r points="1,2 3,8 10,1" />`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 1 1 9 7; 9 9 9 7 1' }],
  ['polygon', S`<polygon id=r points="1,2 3,8 10,1" />`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 1 1 9 7; 9 9 9 7 1' }],
  ['polygon, none', S`<polygon id=r points="" />`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 0 0 0 0; 8 8 0 0 1' }],
  ['polygon, one point', S`<polygon id=r points="7 8" />`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 7 8 0 0; 15 16 0 0 1' }],
  ['path', S`<path id=r d="M10 10L20 30L5 40z" />`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 5 10 15 30; 13 18 15 30 1' }],
  ['path, cubic', S`<path id=r d="M0 0C0 40 40 40 40 0" />`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 0 0 40 30; 8 8 40 30 1' }],
  ['path, quadratic', S`<path id=r d="M0 0Q20 40 40 0" />`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 0 0 40 20; 8 8 40 20 1' }],
  ['path, arc', S`<path id=r d="M10 10A20 10 30 1 1 30 20" />`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 4.37 -6.33 36.06 26.46; 12.37 1.67 36.06 26.46 1' }],
  ['path, moves', S`<path id=r d="M5 5M20 30" />`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 20 30 0 0; 28 38 0 0 1' }],
  ['path, move and line', S`<path id=r d="M50 50M5 5L20 30" />`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 5 5 15 25; 13 13 15 25 1' }],
  ['path, line then move', S`<path id=r d="M5 5L20 30M50 50" />`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 5 5 15 25; 13 13 15 25 1' }],
  ['path, none', S`<path id=r />`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 0 0 0 0; 8 8 0 0 1' }],
  ['path, bad', S`<path id=r d="M5 5L10 10X" />`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 5 5 5 5; 13 13 5 5 1' }],
  ['path, move only', S`<path id=r d="M5 6" />`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 5 6 0 0; 13 14 0 0 1' }],
  ['rect round', S`<rect id=r x=1 y=2 width=30 height=20 rx=5 />`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 1 2 30 20; 9 10 30 20 1' }],
  ['rect zero wide', S`<rect id=r x=1 y=2 width=0 height=20 />`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 0 0 0 0; 8 8 0 0 1' }],
  ['rect no size', S`<rect id=r x=1 y=2 />`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 0 0 0 0; 8 8 0 0 1' }],
  ['rect negative', S`<rect id=r x=1 y=2 width=-5 height=5 />`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 0 0 0 0; 8 8 0 0 1' }],
  ['rect in em', S`<rect id=r x="1em" y="10%" width="2em" height="1cm" />`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 16 5 32 37.8; 24 13 32 37.8 1' }],
  ['rect by css', S`<rect id=r style="x: 3px; y: 4px; width: 20px; height: 10px" />`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 3 4 20 10; 11 12 20 10 1' }],
  ['image', S`<image id=r x=5 y=6 width=10 height=12 />`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 5 6 10 12; 13 14 10 12 1' }],
  ['image no size', S`<image id=r x=5 y=6 />`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 0 0 0 0; 8 8 0 0 1' }],
  ['foreignObject', S`<foreignObject id=r x=5 y=6 width=10 height=12><div>x</div></foreignObject>`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 5 6 10 12; 13 14 10 12 1' }],
  ['stroked', S`<rect id=r x=10 y=10 width=20 height=10 stroke=red stroke-width=4 />`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 10 10 20 10; 18 18 20 10 1' }],
  ['stroked line', S`<line id=r x1=10 y1=10 x2=30 y2=10 stroke=red stroke-width=4 />`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 10 10 20 0; 18 18 20 0 1' }],
  ['fill none', S`<rect id=r x=10 y=10 width=20 height=10 fill=none />`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 10 10 20 10; 18 18 20 10 1' }],
  ['g empty', S`<g id=r></g>`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 0 0 0 0; 8 8 0 0 1' }],
  ['g of two', S`<g id=r><rect x=1 y=1 width=2 height=2 /><rect x=10 y=10 width=5 height=5 /></g>`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 1 1 14 14; 9 9 14 14 1' }],
  ['g, child moved', S`<g id=r><rect x=1 y=1 width=2 height=2 transform="translate(10 0) rotate(45)" /></g>`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 8.59 1.41 2.83 2.83; 16.59 9.41 2.83 2.83 1' }],
  ['g, child display none', S`<g id=r><rect x=1 y=1 width=2 height=2 /><rect x=10 y=10 width=5 height=5 display=none /></g>`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 1 1 2 2; 9 9 2 2 1' }],
  ['g, child hidden', S`<g id=r><rect x=1 y=1 width=2 height=2 /><rect x=10 y=10 width=5 height=5 visibility=hidden /></g>`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 1 1 14 14; 9 9 14 14 1' }],
  ['g, child of no size', S`<g id=r><rect x=1 y=1 width=2 height=2 /><rect x=10 y=10 /></g>`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 1 1 2 2; 9 9 2 2 1' }],
  ['g, child zero wide', S`<g id=r><rect x=1 y=1 width=2 height=2 /><rect x=10 y=10 width=0 height=5 /></g>`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 1 1 2 2; 9 9 2 2 1' }],
  ['g, empty path in it', S`<g id=r><rect x=1 y=1 width=2 height=2 /><path /></g>`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 1 1 2 2; 9 9 2 2 1' }],
  ['g with defs', S`<g id=r><rect x=1 y=1 width=2 height=2 /><defs><rect x=10 y=10 width=5 height=5 /></defs></g>`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 1 1 2 2; 9 9 2 2 1' }],
  ['g with svg', S`<g id=r><svg x=5 y=5 width=10 height=10><rect width=50 height=50 /></svg></g>`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 5 5 50 50; 13 13 50 50 1' }],
  ['g, clipped', S`<g id=r><clipPath id=c><rect width=2 height=2 /></clipPath><rect width=20 height=20 clip-path="url(#c)" /></g>`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 0 0 20 20; 8 8 20 20 1' }],
  ['g with empty g', S`<g id=r><rect x=5 y=5 width=2 height=2 /><g></g></g>`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 5 5 2 2; 13 13 2 2 1' }],
  ['g with a', S`<g id=r><a><rect x=5 y=5 width=2 height=2 /></a></g>`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 5 5 2 2; 13 13 2 2 1' }],
  ['g with symbol', S`<g id=r><symbol><rect x=5 y=5 width=2 height=2 /></symbol></g>`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 0 0 0 0; 8 8 0 0 1' }],
  ['svg bbox', '<svg id=s width=100 height=50 viewBox="0 0 200 100"><rect x=10 y=10 width=20 height=20 /><rect x=300 width=5 height=5 /></svg>', { s: '0.5 0 0 0.5 0 0; 0.5 0 0 0.5 8 8; 10 0 295 30; 8 8 100 50 1' }],
  ['defs', S`<defs id=d><rect id=r x=1 y=1 width=2 height=2 /></defs><clipPath id=c><rect id=q width=2 height=2 /></clipPath>`, { d: '1 0 0 1 0 0; 1 0 0 1 8 8; 0 0 0 0; 0 0 0 0 0', r: '1 0 0 1 0 0; 1 0 0 1 8 8; 1 1 2 2; 0 0 0 0 0', q: '1 0 0 1 0 0; 1 0 0 1 8 8; 0 0 2 2; 0 0 0 0 0' }],
  ['display none', S`<rect id=r x=1 y=1 width=2 height=2 display=none /><g display=none><rect id=q x=1 y=1 width=2 height=2 transform="translate(5)" /></g>`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 0 0 0 0; 0 0 0 0 0', q: '1 0 0 1 5 0; 1 0 0 1 13 8; 1 1 2 2; 0 0 0 0 0' }],
  ['svg display none', '<svg id=s width=100 height=50 viewBox="0 0 10 10" style="display: none"><rect id=r x=1 y=1 width=2 height=2 /></svg>', { s: '1 0 0 1 0 0; 1 0 0 1 0 0; 0 0 0 0; 0 0 0 0 0', r: '1 0 0 1 0 0; 1 0 0 1 0 0; 0 0 0 0; 0 0 0 0 0' }],
  ['border and padding', '<svg id=s width=100 height=50 viewBox="0 0 100 50" style="border: 3px solid; padding: 2px 4px"><rect id=r x=1 y=1 width=2 height=2 /></svg>', { s: '1 0 0 1 0 0; 1 0 0 1 15 13; 1 1 2 2; 8 8 114 60 1', r: '1 0 0 1 0 0; 1 0 0 1 15 13; 1 1 2 2; 16 14 2 2 1' }],
  ['svg in per cent', '<div style="width: 200px; height: 80px"><svg id=s width="50%" height="50%" viewBox="0 0 10 10"><rect id=r x=1 y=1 width=2 height=2 /></svg></div>', { s: '4 0 0 4 30 0; 4 0 0 4 38 8; 1 1 2 2; 8 8 100 40 1', r: '4 0 0 4 30 0; 4 0 0 4 38 8; 1 1 2 2; 42 12 8 8 1' }],
  ['svg by css', '<svg id=s style="width: 60px; height: 30px" viewBox="0 0 10 10"><rect id=r x=1 y=1 width=2 height=2 /></svg>', { s: '3 0 0 3 15 0; 3 0 0 3 23 8; 1 1 2 2; 8 8 60 30 1', r: '3 0 0 3 15 0; 3 0 0 3 23 8; 1 1 2 2; 26 11 6 6 1' }],
  ['svg of nothing', '<div style="width: 400px"><svg id=s><rect id=r x=1 y=1 width="10%" height="10%" /></svg></div>', { s: '1 0 0 1 0 0; 1 0 0 1 8 8; 1 1 30 15; 8 8 300 150 1', r: '1 0 0 1 0 0; 1 0 0 1 8 8; 1 1 30 15; 9 9 30 15 1' }],
  ['scrolled', '<div style="height: 3000px"><div style="height: 500px"></div><svg id=s width=100 height=50><rect id=r x=1 y=1 width=2 height=2 /></svg></div>', { s: '1 0 0 1 0 0; 1 0 0 1 8 208; 1 1 2 2; 8 208 100 50 1', r: '1 0 0 1 0 0; 1 0 0 1 8 208; 1 1 2 2; 9 209 2 2 1' }, () => scrollTo(0, 300)],
  ['a in svg', S`<a id=a transform="translate(3 4)"><rect id=r x=1 y=1 width=2 height=2 /></a>`, { a: '1 0 0 1 3 4; 1 0 0 1 11 12; 1 1 2 2; 12 13 2 2 1', r: '1 0 0 1 3 4; 1 0 0 1 11 12; 1 1 2 2; 12 13 2 2 1' }],
  ['switch', S`<switch id=w><rect id=r x=1 y=1 width=2 height=2 /><rect id=q x=11 y=1 width=2 height=2 /></switch>`, { w: '1 0 0 1 0 0; 1 0 0 1 8 8; 1 1 2 2; 9 9 2 2 1', r: '1 0 0 1 0 0; 1 0 0 1 8 8; 1 1 2 2; 9 9 2 2 1', q: '1 0 0 1 0 0; 1 0 0 1 8 8; 11 1 2 2; 0 0 0 0 0' }],
  ['unknown element', S`<thing id=t><rect id=r x=1 y=1 width=2 height=2 /></thing>`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 1 1 2 2; 0 0 0 0 0' }],
  ['circle turned in a g', S2`<g id=g><circle id=r cx=20 cy=20 r=10 transform="rotate(45 20 20)" /></g>`, { g: '1 0 0 1 0 0; 1 0 0 1 8 8; 10 10 20 20; 18 18 20 20 1', r: '0.71 0.71 -0.71 0.71 20 -8.28; 0.71 0.71 -0.71 0.71 28 -0.28; 10 10 20 20; 18 18 20 20 1' }],
  ['path turned in a g', S2`<g id=g><path id=r d="M10 10C10 40 50 40 50 10" transform="rotate(30)" /></g>`, { g: '1 0 0 1 0 0; 1 0 0 1 8 8; -0.03 13.66 38.33 32.14; 7.97 21.66 38.33 32.14 1', r: '0.87 0.5 -0.5 0.87 0 0; 0.87 0.5 -0.5 0.87 8 8; 10 10 40 22.5; 7.97 21.66 38.33 32.14 1' }],
  ['two turned gs', S2`<g id=g><g id=h transform="rotate(45)"><rect id=r x=10 width=10 height=10 transform="rotate(-45)" /></g></g>`, { g: '1 0 0 1 0 0; 1 0 0 1 8 8; 10 0 10 10; 18 8 10 10 1', h: '0.71 0.71 -0.71 0.71 0 0; 0.71 0.71 -0.71 0.71 8 8; 7.07 -14.14 14.14 14.14; 18 8 10 10 1', r: '1 0 0 1 0 0; 1 0 0 1 8 8; 10 0 10 10; 18 8 10 10 1' }],
  ['inner svg, transform attribute', S2`<svg id=n x=10 y=5 width=50 height=50 transform="translate(7 3) scale(2)"><rect id=r width=10 height=10 /></svg>`, { n: '2 0 0 2 27 13; 2 0 0 2 35 21; 0 0 10 10; 35 21 20 20 1', r: '2 0 0 2 27 13; 2 0 0 2 35 21; 0 0 10 10; 35 21 20 20 1' }],
  ['inner svg, css transform', S2`<svg id=n x=10 y=5 width=50 height=50 style="transform: translate(7px, 3px)"><rect id=r width=10 height=10 /></svg>`, { n: '1 0 0 1 17 8; 1 0 0 1 25 16; 0 0 10 10; 25 16 10 10 1', r: '1 0 0 1 17 8; 1 0 0 1 25 16; 0 0 10 10; 25 16 10 10 1' }],
  ['inner svg by css', S2`<svg id=n style="x: 10px; y: 5px; width: 40px; height: 20px" viewBox="0 0 4 2"><rect id=r width=1 height=1 /></svg>`, { n: '50 0 0 50 0 0; 50 0 0 50 8 8; 0 0 1 1; 8 8 50 50 1', r: '50 0 0 50 0 0; 50 0 0 50 8 8; 0 0 1 1; 8 8 50 50 1' }],
  ['per cent of the viewBox', '<svg id=s width=200 height=100 viewBox="0 0 400 100"><rect id=r x="10%" y="10%" width="50%" height="50%" /><circle id=c cx="50%" cy="50%" r="10%" /><line id=l x2="100%" y2="50%" /><ellipse id=e rx="10%" ry="10%" /></svg>', { r: '0.5 0 0 0.5 0 25; 0.5 0 0 0.5 8 33; 40 10 200 50; 28 38 100 25 1', c: '0.5 0 0 0.5 0 25; 0.5 0 0 0.5 8 33; 170.85 20.85 58.31 58.31; 93.42 43.42 29.15 29.15 1', l: '0.5 0 0 0.5 0 25; 0.5 0 0 0.5 8 33; 0 0 400 50; 8 33 200 25 1', e: '0.5 0 0 0.5 0 25; 0.5 0 0 0.5 8 33; -40 -10 80 20; -12 28 40 10 1' }],
  ['per cent of the box', S2`<rect id=r x="10%" y="10%" width="50%" height="50%" /><circle id=c cx="50%" cy="50%" r="10%" />`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 20 10 100 50; 28 18 100 50 1', c: '1 0 0 1 0 0; 1 0 0 1 8 8; 84.19 34.19 31.62 31.62; 92.19 42.19 31.62 31.62 1' }],
  ['units', '<svg id=s width=200 height=100 style="font-size: 20px"><rect id=r x="1in" y="1cm" width="10mm" height="12pt" /><rect id=q x="1vw" width="1ex" height="1rem" /></svg>', { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 96 37.8 37.8 16; 104 45.8 37.8 16 1' }],
  ['rx alone', S2`<rect id=r width=30 height=20 rx=40 /><ellipse id=e cx=50 cy=20 rx=9 /><ellipse id=f cx=50 cy=20 ry=9 />`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 0 0 30 20; 8 8 30 20 1', e: '1 0 0 1 0 0; 1 0 0 1 8 8; 41 11 18 18; 49 19 18 18 1', f: '1 0 0 1 0 0; 1 0 0 1 8 8; 41 11 18 18; 49 19 18 18 1' }],
  ['auto size of a rect', S2`<rect id=r x=5 height=20 /><rect id=q style="width: auto; height: 10px" />`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 0 0 0 0; 8 8 0 0 1', q: '1 0 0 1 0 0; 1 0 0 1 8 8; 0 0 0 0; 8 8 0 0 1' }],
  ['use of svg', S2`<svg id=o width=20 height=10 viewBox="0 0 2 1"><rect id=i width=1 height=1 /></svg><use id=u href="#o" x=50 y=5 /><use id=v href="#o" x=100 width=40 height=20 />`, { o: '10 0 0 10 0 0; 10 0 0 10 8 8; 0 0 1 1; 8 8 10 10 1', i: '10 0 0 10 0 0; 10 0 0 10 8 8; 0 0 1 1; 8 8 10 10 1', u: '1 0 0 1 0 0; 1 0 0 1 8 8; 50 5 10 10; 58 13 10 10 1', v: '1 0 0 1 0 0; 1 0 0 1 8 8; 100 0 20 20; 108 8 20 20 1' }],
  ['use of a symbol, no size', S2`<symbol id=y viewBox="0 0 10 10"><rect width=5 height=5 /></symbol><use id=u href="#y" x=10 />`, { u: '1 0 0 1 0 0; 1 0 0 1 8 8; 60 0 50 50; 68 8 50 50 1' }],
  ['use of a symbol with a size', S2`<symbol id=y viewBox="0 0 10 10" width=20 height=20 x=3><rect width=5 height=5 /></symbol><use id=u href="#y" x=10 />`, { u: '1 0 0 1 0 0; 1 0 0 1 8 8; 13 0 10 10; 21 8 10 10 1' }],
  ['use of a use', S2`<rect id=o width=5 height=5 /><use id=a href="#o" x=10 transform="scale(2)" /><use id=b href="#a" y=20 />`, { a: '2 0 0 2 0 0; 2 0 0 2 8 8; 10 0 5 5; 28 8 10 10 1', b: '1 0 0 1 0 0; 1 0 0 1 8 8; 20 20 10 10; 28 28 10 10 1' }],
  ['use of nothing', S2`<use id=u href="#nothing" x=10 y=10 /><use id=v x=3 />`, { u: '1 0 0 1 0 0; 1 0 0 1 8 8; 0 0 0 0; 18 18 0 0 1', v: '1 0 0 1 0 0; 1 0 0 1 8 8; 0 0 0 0; 11 8 0 0 1' }],
  ['use of a hidden thing', S2`<rect id=o width=5 height=5 display=none /><use id=u href="#o" x=10 />`, { u: '1 0 0 1 0 0; 1 0 0 1 8 8; 0 0 0 0; 18 8 0 0 1' }],
  ['switch by language', S2`<switch id=w><rect id=q systemLanguage="xx" x=9 width=2 height=2 /><rect id=r x=1 width=2 height=2 /></switch><g id=g><rect id=p requiredExtensions="http://nothing.test/" width=5 height=5 /></g>`, { w: '1 0 0 1 0 0; 1 0 0 1 8 8; 1 0 2 2; 9 8 2 2 1', q: '1 0 0 1 0 0; 1 0 0 1 8 8; 0 0 0 0; 0 0 0 0 0', r: '1 0 0 1 0 0; 1 0 0 1 8 8; 1 0 2 2; 9 8 2 2 1', g: '1 0 0 1 0 0; 1 0 0 1 8 8; 0 0 0 0; 8 8 0 0 1', p: '1 0 0 1 0 0; 1 0 0 1 8 8; 0 0 0 0; 0 0 0 0 0' }],
  ['in paint servers', S2`<marker><rect id=m width=1 height=1 /></marker><pattern><rect id=p width=1 height=1 /></pattern><mask><rect id=k width=1 height=1 /></mask><symbol><rect id=y width=1 height=1 /></symbol><linearGradient id=l /><title id=t>x</title><style id=z></style><desc id=de>y</desc><metadata id=me></metadata>`, { m: '1 0 0 1 0 0; 1 0 0 1 8 8; 0 0 1 1; 0 0 0 0 0', p: '1 0 0 1 0 0; 1 0 0 1 8 8; 0 0 1 1; 0 0 0 0 0', k: '1 0 0 1 0 0; 1 0 0 1 8 8; 0 0 1 1; 0 0 0 0 0', y: '1 0 0 1 0 0; 1 0 0 1 8 8; 0 0 1 1; 0 0 0 0 0', l: 'throws TypeError; throws TypeError; throws TypeError; 0 0 0 0 0', t: 'throws TypeError; throws TypeError; throws TypeError; 0 0 0 0 0', z: 'throws TypeError; throws TypeError; throws TypeError; 0 0 0 0 0' }],
  ['display contents', S2`<g id=g style="display: contents" transform="translate(5)"><rect id=r width=5 height=5 /></g>`, { g: '1 0 0 1 0 0; 1 0 0 1 8 8; 0 0 0 0; 0 0 0 0 0', r: '1 0 0 1 0 0; 1 0 0 1 8 8; 0 0 5 5; 8 8 5 5 1' }],
  ['in a scrolled box', '<div id=box style="height: 60px; width: 150px; overflow: auto"><div style="height: 20px"></div><svg id=s width=200 height=100 ><rect id=r x=20 y=20 width=10 height=10 /></svg></div>', { s: '1 0 0 1 0 0; 1 0 0 1 -2 13; 20 20 10 10; -2 13 200 100 1', r: '1 0 0 1 0 0; 1 0 0 1 -2 13; 20 20 10 10; 18 33 10 10 1' }, () => { $('box').scrollTo(10, 15); }],
  ['of no height', '<svg id=s width=100 height=0 viewBox="0 0 10 10"><rect id=r width=5 height=5 /></svg>', { s: '1 0 0 1 0 0; 1 0 0 1 8 8; 0 0 5 5; 8 8 100 0 1', r: '1 0 0 1 0 0; 1 0 0 1 8 8; 0 0 5 5; 8 8 5 5 1' }],
  ['ratio by css', '<svg id=s style="width: 100px; height: 50px; object-fit: fill" preserveAspectRatio="xMaxYMid" viewBox="0 0 10 10"><rect id=r width=5 height=5 /></svg>', { s: '5 0 0 5 50 0; 5 0 0 5 58 8; 0 0 5 5; 8 8 100 50 1', r: '5 0 0 5 50 0; 5 0 0 5 58 8; 0 0 5 5; 58 8 25 25 1' }],
  ['path closed, then on', S2`<path id=r d="M10 10H20V20zL0 5" /><path id=q d="m5 5h5v5zm10 0h5" />`, { r: '1 0 0 1 0 0; 1 0 0 1 8 8; 0 5 20 15; 8 13 20 15 1', q: '1 0 0 1 0 0; 1 0 0 1 8 8; 5 5 15 5; 13 13 15 5 1' }],
  // Its letters are as high as their font says, as in Safari 27.3 (GitHub #1664): Chrome 160 counts whole px, 14 and 3, and Firefox 162's box is 2 px wider on each side and 19 px high.
  ['text', S`<text id=t x=10 y=20>hello</text><g id=g transform="translate(5 5)"><text>x</text></g>`, { t: '1 0 0 1 0 0; 1 0 0 1 8 8; 10 5.74 31.99 17.72; 18 13.74 31.99 17.72 1', g: '1 0 0 1 5 5; 1 0 0 1 13 13; 0 -14.26 8 17.72; 13 -1.26 8 17.72 1' }],
];
// The elements at a point, topmost first, up to the outermost svg element.
const points = [
  ['plain', S2`<rect id=back width=60 height=60 /><circle id=dot cx=60 cy=30 r=20 fill=blue />`, [15, 15, 'back s'], [68, 38, 'dot back s'], [68, 60, 'back s'], [50, 20, 'back s'], [150, 80, 's'], [208, 50, ''], [300, 50, '']],
  ['a g', S2`<g id=g><rect id=one width=50 height=50 /></g><a id=a><rect id=two x=60 width=50 height=50 /></a>`, [20, 20, 'one s'], [80, 20, 'two s']],
  ['fill none', S2`<rect id=r x=10 y=10 width=50 height=50 fill=none stroke=black stroke-width=6 />`, [18, 38, 'r s'], [43, 43, 's'], [16, 16, 'r s'], [14, 14, 's']],
  ['events none', S2`<circle id=r cx=30 cy=30 r=20 fill=none stroke-width=6  />`, [38, 38, 's'], [18, 38, 's'], [21, 21, 's']],
  ['events all', S2`<circle id=r cx=30 cy=30 r=20 fill=none stroke-width=6 pointer-events=all />`, [38, 38, 'r s'], [18, 38, 'r s'], [21, 21, 's']],
  ['events fill', S2`<circle id=r cx=30 cy=30 r=20 fill=none stroke-width=6 pointer-events=fill />`, [38, 38, 'r s'], [18, 38, 'r s'], [21, 21, 's']],
  ['events stroke', S2`<circle id=r cx=30 cy=30 r=20 fill=none stroke-width=6 pointer-events=stroke />`, [38, 38, 's'], [18, 38, 'r s'], [21, 21, 's']],
  ['events painted', S2`<circle id=r cx=30 cy=30 r=20 fill=none stroke-width=6 pointer-events=painted />`, [38, 38, 's'], [18, 38, 's'], [21, 21, 's']],
  ['events visible', S2`<circle id=r cx=30 cy=30 r=20 fill=none stroke-width=6 pointer-events=visible />`, [38, 38, 'r s'], [18, 38, 'r s'], [21, 21, 's']],
  ['events visible hidden', S2`<circle id=r cx=30 cy=30 r=20 fill=none stroke-width=6 pointer-events=visible visibility=hidden />`, [38, 38, 's'], [18, 38, 's'], [21, 21, 's']],
  ['events painted hidden', S2`<circle id=r cx=30 cy=30 r=20 fill=none stroke-width=6 pointer-events=painted visibility=hidden stroke=black />`, [38, 38, 's'], [18, 38, 'r s'], [21, 21, 's']],
  ['events off', S2`<circle id=r cx=30 cy=30 r=20 fill=none stroke-width=6 pointer-events=none />`, [38, 38, 's'], [18, 38, 's'], [21, 21, 's']],
  ['events box', S2`<circle id=r cx=30 cy=30 r=20 fill=none stroke-width=6 pointer-events=bounding-box />`, [38, 38, 'r s'], [18, 38, 'r s'], [21, 21, 'r s']],
  ['events auto', S2`<circle id=r cx=30 cy=30 r=20 fill=none stroke-width=6 pointer-events=auto />`, [38, 38, 's'], [18, 38, 's'], [21, 21, 's']],
  ['opacity 0', S2`<rect id=r width=50 height=50 opacity=0 />`, [20, 20, 'r s']],
  ['hidden', S2`<rect id=r width=50 height=50 visibility=hidden />`, [20, 20, 's']],
  ['transparent', S2`<rect id=r width=50 height=50 fill=transparent />`, [20, 20, 'r s']],
  ['clip-path', S2`<clipPath id=c><rect width=10 height=10 /></clipPath><rect id=r width=50 height=50 clip-path="url(#c)" />`, [12, 12, 'r s'], [40, 40, 's']],
  ['nested clips', S2`<svg id=n x=10 y=10 width=20 height=20><rect id=r width=50 height=50 /></svg><svg id=m x=100 width=20 height=20 overflow=visible><rect id=q width=50 height=50 /></svg>`, [25, 25, 'r s'], [45, 45, 's'], [115, 15, 'q s'], [150, 45, 'q s']],
  ['outside the svg', '<svg id=s width=50 height=50><rect id=r width=150 height=30 /></svg><svg id=v width=50 height=50 style="overflow: visible"><rect id=q width=150 height=30 /></svg>', [20, 20, 'r s'], [100, 20, ''], [20, 70, 'q v'], [100, 70, '']],
  ['use hit', S2`<defs><rect id=o width=30 height=30 /></defs><use id=u href="#o" x=50 />`, [70, 20, 'u s']],
  ['path rules', S2`<path id=r fill-rule=evenodd d="M0 0H60V60H0zM20 20H40V40H20z" /><line id=l x1=100 y1=10 x2=150 y2=10 stroke=black stroke-width=8 /><polyline id=p points="100,50 150,50 150,90" />`, [18, 18, 'r s'], [38, 38, 's'], [130, 20, 'l s'], [130, 28, 's'], [150, 70, 'p s'], [115, 95, 's']],
  ['text and image', S2`<image id=i width=40 height=40 /><foreignObject id=f x=60 width=40 height=40><div id=d style="height: 20px"></div></foreignObject>`, [20, 20, 'i s'], [80, 15, 'd f s'], [80, 40, 'f s']],
  ['html over it', '<svg id=s width=200 height=100><rect id=r width=200 height=100 /></svg><div id=over style="position: absolute; left: 20px; top: 20px; width: 30px; height: 30px"></div>', [15, 15, 'r s'], [30, 30, 'over r s']],
  ['transformed', '<svg id=s width=200 height=100 viewBox="0 0 100 50"><g transform="translate(10 10) rotate(45)"><rect id=r width=20 height=20 /></g></svg>', [28, 48, 'r s'], [48, 33, 's']],
  ['empty places', S2`<path id=r d="" /><rect id=q width=0 height=50 stroke=black />`, [8, 20, 's'], [20, 20, 's']],
  ['caps', S2`<line id=r x1=20 y1=20 x2=40 y2=20 stroke=red stroke-width=10 /><line id=q x1=20 y1=50 x2=40 y2=50 stroke=red stroke-width=10 stroke-linecap=square /><line id=p x1=20 y1=80 x2=40 y2=80 stroke=red stroke-width=10 stroke-dasharray="4 8" />`, [50, 28, 's'], [50, 58, 'q s'], [38, 88, 's'], [30, 88, 'p s']],
  ['non-scaling stroke', S2`<g transform="scale(4)"><line id=r x1=5 y1=5 x2=20 y2=5 stroke=red stroke-width=4 vector-effect="non-scaling-stroke" /><line id=q x1=5 y1=15 x2=20 y2=15 stroke=red stroke-width=4 /></g>`, [48, 28, 'r s'], [48, 32, 's'], [48, 68, 'q s'], [48, 74, 'q s']],
  ['clip units', S2`<clipPath id=c clipPathUnits=objectBoundingBox><rect width=.5 height=.5 /></clipPath><rect id=r x=20 y=20 width=40 height=40 clip-path="url(#c)" />`, [38, 38, 'r s'], [58, 58, 's']],
  ['clip on g', S2`<clipPath id=c><circle cx=20 cy=20 r=10 /></clipPath><g clip-path="url(#c)"><rect id=r width=40 height=40 /></g>`, [28, 28, 'r s'], [12, 12, 's'], [28, 40, 's']],
  ['clip of nothing', S2`<clipPath id=c></clipPath><rect id=r width=40 height=40 clip-path="url(#c)" /><rect id=q x=50 width=40 height=40 clip-path="url(#none)" />`, [28, 28, 's'], [78, 28, 'q s']],
  ['clip shapes', S2`<rect id=r width=40 height=40 style="clip-path: circle(10px at 20px 20px)" /><rect id=q x=50 width=40 height=40 style="clip-path: inset(10px)" />`, [28, 28, 'r s'], [12, 12, 's'], [78, 28, 'q s'], [62, 12, 's']],
  ['clip-rule', S2`<clipPath id=c><path clip-rule=evenodd d="M0 0H40V40H0zM10 10H30V30H10z" /></clipPath><rect id=r width=40 height=40 clip-path="url(#c)" />`, [12, 12, 'r s'], [28, 28, 's']],
  ['clip with a transform', S2`<clipPath id=c transform="translate(20)"><rect width=10 height=40 transform="translate(5)" /></clipPath><rect id=r width=60 height=40 clip-path="url(#c)" />`, [35, 28, 'r s'], [13, 28, 's'], [30, 28, 's']],
  ['events of the svg', '<svg id=s width=200 height=100 style="pointer-events: none"><rect id=r width=40 height=40 pointer-events=all /><rect id=q x=50 width=40 height=40 /></svg>', [28, 28, 'r'], [78, 28, ''], [150, 60, '']],
  ['events of a g', S2`<g pointer-events=none><rect id=r width=40 height=40 /><rect id=q x=50 width=40 height=40 pointer-events=auto /></g>`, [28, 28, 's'], [78, 28, 'q s']],
  ['box of a g', S2`<g id=g pointer-events=bounding-box><rect id=r width=10 height=10 /><rect id=q x=50 y=50 width=10 height=10 /></g>`, [40, 40, 'g s'], [12, 12, 'r g s']],
  ['mask', S2`<mask id=m><rect width=5 height=5 fill=white /></mask><rect id=r width=40 height=40 mask="url(#m)" />`, [40, 40, 'r s']],
  ['gradient, no fill', S2`<rect id=r width=40 height=40 fill="url(#none)" /><rect id=q x=50 width=40 height=40 fill="url(#none) none" /><rect id=p x=100 width=40 height=40 fill="none" stroke="none" />`, [28, 28, 's'], [78, 28, 's'], [128, 28, 's']],
  ['order', S2`<rect id=r width=40 height=40 /><rect id=q width=40 height=40 style="z-index: -1" /><use id=u href="#r" />`, [28, 28, 'u q r s']],
  ['use of a g, hit', S2`<defs><g id=o><rect id=x width=20 height=20 /><rect id=y x=30 width=20 height=20 /></g></defs><use id=u href="#o" /><symbol id=sy viewBox="0 0 10 10"><rect width=20 height=5 /></symbol><use id=v href="#sy" x=100 width=20 height=20 />`, [12, 12, 'u s'], [30, 12, 's'], [46, 12, 'u s'], [112, 12, 'v s'], [112, 26, 's'], [134, 12, 's']],
  ['display none', S2`<rect id=r width=40 height=40 display=none /><g display=none><rect id=q width=40 height=40 /></g><defs><rect id=p width=40 height=40 /></defs>`, [20, 20, 's']],
  ['padding of the svg', '<svg id=s width=100 height=50 style="border: 5px solid; padding: 10px"><rect id=r width=300 height=300 /></svg>', [10, 30, 's'], [15, 15, 's'], [24, 24, 'r s'], [120, 38, 'r s']],
  ['scaled to nothing', S2`<rect id=r width=40 height=40 transform="scale(0)" />`, [8, 8, 's'], [20, 20, 's']],
  ['far', S2`<rect id=r x=-500 y=-500 width=5000 height=5000 />`, [100, 50, 'r s'], [208, 109, ''], [9, 9, 'r s']],
  ['the svg hidden, a shape not', '<svg id=s width=200 height=100 style="visibility: hidden"><rect id=r width=40 height=40 visibility=visible /><rect id=q x=50 width=40 height=40 /></svg>', [28, 28, 'r'], [78, 28, ''], [150, 60, '']],
  // The coordinates of a clip path of a use element begin at its x and y (Chrome; Firefox finds nothing of such an element, though its box is the same).
  ['clip of a use', S2`<defs><rect id=o width=100 height=80 /></defs><clipPath id=c><rect width=20 height=20 /></clipPath><use id=u href="#o" x=50 y=10 clip-path="url(#c)" />`, [13, 13, 's'], [63, 23, 'u s'], [77, 37, 'u s'], [83, 23, 's']],
  ['clip of a turned use', S2`<defs><rect id=o width=100 height=80 /></defs><clipPath id=c><rect width=20 height=20 /></clipPath><use id=u href="#o" x=50 y=10 transform="translate(20 0)" clip-path="url(#c)" />`, [33, 13, 's'], [63, 23, 's'], [83, 23, 'u s'], [103, 23, 's']],
  ['clip of a use by the view box', S2`<defs><rect id=o width=100 height=80 /></defs><use id=u href="#o" x=50 y=10 style="clip-path: polygon(0 0, 20px 0, 20px 20px, 0 20px) view-box" />`, [13, 13, 's'], [63, 23, 'u s'], [77, 37, 'u s'], [83, 23, 's']],
  ['a clipped use in a clip path', S2`<defs><circle id=o cx=50 cy=50 r=30 /></defs><clipPath id=c><rect width=50 height=100 /></clipPath><clipPath id=d><use href="#o" clip-path="url(#c)" /></clipPath><rect id=r width=100 height=100 clip-path="url(#d)" />`, [48, 58, 'r s'], [68, 58, 's'], [18, 58, 's']],
  ['a moved one', S2`<defs><circle id=o cx=30 cy=30 r=30 /></defs><clipPath id=c><rect width=20 height=100 /></clipPath><clipPath id=d><use href="#o" x=20 clip-path="url(#c)" /></clipPath><rect id=r width=100 height=100 clip-path="url(#d)" />`, [33, 38, 'r s'], [46, 38, 'r s'], [53, 38, 's']],
  // Dashes by the length that the author says (SVG 2 9.6.1).
  ['pathLength', S2`<line id=r x1=10 y1=50 x2=110 y2=50 pathLength=10 stroke=red stroke-width=10 stroke-dasharray="2 2" />`, [23, 58, 'r s'], [43, 58, 's'], [63, 58, 'r s'], [83, 58, 's']],
  ['pathLength and an offset', S2`<line id=r x1=10 y1=50 x2=110 y2=50 pathLength=10 stroke=red stroke-width=10 stroke-dasharray="2 2" stroke-dashoffset=2 />`, [23, 58, 's'], [43, 58, 'r s']],
  ['pathLength of 0', S2`<line id=r x1=10 y1=50 x2=110 y2=50 pathLength=0 stroke=red stroke-width=10 stroke-dasharray="0 2" />`, [23, 58, 'r s'], [43, 58, 'r s']],
  ['pathLength of a stroke that does not scale', S2`<g transform="scale(2)"><line id=r x1=5 y1=25 x2=55 y2=25 pathLength=10 stroke=red stroke-width=10 stroke-dasharray="2 2" vector-effect=non-scaling-stroke /></g>`, [23, 58, 'r s'], [33, 58, 's'], [43, 58, 'r s'], [53, 58, 's']],
  ['the edge of a round stroke', S2`<ellipse id=r cx=100 cy=50 rx=40 ry=40 fill=none stroke=red stroke-width=10 />`, [108, 103, 'r s'], [108, 13, 'r s'], [153, 58, 'r s'], [108, 104, 's']],
];
// getBBox() with options.
const options = [
  ['line', S2`<line id=r x1=10 y1=10 x2=30 y2=10 stroke=red stroke-width=6 />`, [{stroke: true}, '10 7 20 6']],
  ['line square', S2`<line id=r x1=10 y1=10 x2=30 y2=10 stroke-linecap=square stroke=red stroke-width=6 />`, [{stroke: true}, '7 7 26 6']],
  ['line round', S2`<line id=r x1=10 y1=10 x2=30 y2=10 stroke-linecap=round stroke=red stroke-width=6 />`, [{stroke: true}, '7 7 26 6']],
  ['slanted line', S2`<line id=r x1=10 y1=10 x2=30 y2=30 stroke=red stroke-width=6 />`, [{stroke: true}, '7.88 7.88 24.24 24.24']],
  ['miter', S2`<polyline id=r points="10,30 20,10 30,30" fill=none stroke=red stroke-width=6 />`, [{stroke: true}, '7.32 3.29 25.37 28.05']],
  ['sharp miter', S2`<polyline id=r points="10,60 13,10 16,60" fill=none stroke=red stroke-width=6 />`, [{stroke: true}, '7.01 9.82 11.99 50.36']],
  ['bevel', S2`<polyline id=r points="10,30 20,10 30,30" fill=none stroke-linejoin=bevel stroke=red stroke-width=6 />`, [{stroke: true}, '7.32 8.66 25.37 22.68']],
  ['round', S2`<polyline id=r points="10,30 20,10 30,30" fill=none stroke-linejoin=round stroke=red stroke-width=6 />`, [{stroke: true}, '7.32 7 25.37 24.34']],
  ['polygon', S2`<polygon id=r points="10,30 20,10 30,30" stroke=red stroke-width=6 />`, [{stroke: true}, '5.15 3.29 29.71 29.71']],
  ['circle', S2`<circle id=r cx=20 cy=20 r=10 stroke=red stroke-width=6 />`, [{stroke: true}, '7 7 26 26']],
  ['curve', S2`<path id=r d="M10 10C10 40 50 40 50 10" fill=none stroke=red stroke-width=6 />`, [{stroke: true}, '7 10 46 25.5']],
  ['g', S2`<g id=r stroke=red stroke-width=6><rect x=10 y=10 width=5 height=5 /><circle cx=40 cy=20 r=5 stroke=none /></g>`, [{stroke: true}, '7 7 38 18']],
  ['non-scaling', S2`<rect id=r x=10 y=10 width=5 height=5 transform="scale(2)" vector-effect="non-scaling-stroke" stroke=red stroke-width=6 />`, [{stroke: true}, '8.5 8.5 8 8']],
  ['of zero', S2`<rect id=r x=10 y=10 width=5 height=5 stroke=red stroke-width=0 />`, [{stroke: true}, '10 10 5 5']],
  ['markers', S2`<marker id=mm markerWidth=4 markerHeight=4 refX=2 refY=2 orient=auto><rect width=4 height=4 /></marker><line id=r x1=10 y1=10 x2=30 y2=10 stroke=red stroke-width=2 marker-start="url(#mm)" marker-end="url(#mm)" />`, [{}, '10 10 20 0'], [{markers: true}, '6 6 28 8'], [{markers: true, stroke: true}, '6 6 28 8']],
  ['clipped', S2`<clipPath id=c><rect x=12 y=12 width=5 height=50 /></clipPath><rect id=r x=10 y=10 width=20 height=20 clip-path="url(#c)" />`, [{}, '10 10 20 20'], [{clipped: true}, '12 12 5 18']],
  ['clipped g', S2`<clipPath id=c><circle cx=15 cy=15 r=5 /></clipPath><g id=r clip-path="url(#c)"><rect width=20 height=20 /></g>`, [{}, '0 0 20 20'], [{clipped: true}, '10 10 10 10']],
  ['clipped svg', S2`<svg id=r width=10 height=10><rect width=20 height=20 /></svg>`, [{}, '0 0 20 20'], [{clipped: true}, '0 0 10 10']],
  // Firefox; WPT's SVGGraphicsElement.getBBox-05.html has both.
  ['clipped use', '<svg width=300 height=300><defs><rect id=o x=20 y=20 width=180 height=180 stroke=cyan stroke-width=8 /></defs><clipPath id=c><circle cx=110 cy=20 r=90 /></clipPath><use id=r href="#o" x=50 y=50 clip-path="url(#c)" /></svg>', [{}, '70 70 180 180'], [{stroke: true, clipped: true}, '70 66 180 94']],
  ['clipped by a clipped use', '<svg width=300 height=300><defs><circle id=o cx=150 cy=150 r=50 /></defs><clipPath id=a><circle cx=100 cy=100 r=50 /></clipPath><clipPath id=c><use href="#o" clip-path="url(#a)" /></clipPath><rect id=r width=200 height=200 clip-path="url(#c)" /></svg>', [{clipped: true}, '100 100 50 50']],
];

const round = v => Math.round(v * 100) / 100 + 0, list = (o, names) => names.map(n => round(o[n])).join(' ');
const tried = f => { try { return f(); } catch (e) { return 'throws ' + e.name; } };
const matrix = m => list(m, ['a', 'b', 'c', 'd', 'e', 'f']), box = r => list(r, ['x', 'y', 'width', 'height']);
const stage = document.createElement('div'); document.body.append(stage);
const wrong = [], $ = id => document.getElementById(id), same = (what, got, want) => { if (got !== want) wrong.push(what + ': ' + got + ' | not ' + want); };
for (const [name, markup, want, first] of places) {
  stage.innerHTML = markup; if (first) first();
  for (const id in want) { const e = $(id);
    same(name + ', ' + id, [() => matrix(e.getCTM()), () => matrix(e.getScreenCTM()), () => box(e.getBBox()), () => box(e.getBoundingClientRect()) + ' ' + e.getClientRects().length].map(tried).join('; '), want[id]); }
  scrollTo(0, 0);
}
for (const [name, markup, ...asked] of points) {
  stage.innerHTML = markup;
  for (const [x, y, want] of asked) {
    const all = document.elementsFromPoint(x, y), at = all.indexOf(stage), names = (at < 0 ? all.filter(e => stage.contains(e)) : all.slice(0, at)).map(e => e.id).join(' ');
    same(name + ' at ' + x + ', ' + y, names, want);
    if (want) same(name + ' at ' + x + ', ' + y + ', the first', document.elementFromPoint(x, y).id, want.split(' ')[0]);
  }
}
for (const [name, markup, ...asked] of options) { stage.innerHTML = markup; for (const [given, want] of asked) same('getBBox ' + name + ' ' + JSON.stringify(given), tried(() => box($('r').getBBox(given))), want); }
// Of no drawing on the page: the identity, and boxes of nothing, as in all three.
const NS = 'http://www.w3.org/2000/svg', alone = document.createElementNS(NS, 'rect'), loose = document.createElementNS(NS, 'svg');
for (const [k, v] of Object.entries({ width: 5, height: 6, transform: 'translate(3)' })) alone.setAttribute(k, v);
const nowhere = '1 0 0 1 0 0; 1 0 0 1 0 0; 0 0 0 0', of = e => [matrix(e.getCTM()), matrix(e.getScreenCTM()), box(e.getBBox())].join('; ');
same('rect alone', tried(() => of(alone)), nowhere);
loose.setAttribute('viewBox', '0 0 10 10'), loose.append(alone);
same('rect of an svg element that is in no document', tried(() => of(alone)), nowhere);
stage.innerHTML = S`<rect id=r width=1 height=1 />`;
const r = $('r'), m = tried(() => r.getCTM()), b = tried(() => r.getBBox());
same('the objects', [m, b].map(o => Object.prototype.toString.call(o)).join(), '[object SVGMatrix],[object SVGRect]');
same('new each time', [r.getCTM() === m, r.getBBox() === b].join(), 'false,false');
m.a = 5, b.x = 5;
same('of their own', r.getCTM().a + ' ' + r.getBBox().x, '1 0');
globalThis.answer = wrong.length + ' wrong' + (wrong.length ? '\n' + wrong.join('\n') : '');
