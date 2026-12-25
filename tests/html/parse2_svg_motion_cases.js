// Where an `animateMotion` puts what it moves (SVG Animations 2 2.15; GitHub #1194): the place, and the turn after an @, at 0, 1, 2, 3, 4 and 5
// seconds. Chrome 159 and Firefox 162 were asked the same on 2026-12-25 (wpt-results/lanes/parse2/evidence/motion-*.txt). Forty-eight of the 75
// answers are both browsers'. Where they differ, the row is what the specification says:
// - Firefox's, for lengths with a unit, points of a `path` under calcMode="linear", an `mpath` of any shape, `rotate="45"`, the way at a
//   corner (SVG 2 9.4: that of what comes next) and the last value that `accumulate` adds;
// - Chrome's, for an unknown calcMode (the default), an `mpath` of nothing, and `keyPoints`, which are what `keyTimes` are for in the calcMode
//   that a motion has by itself too (WPT animateMotion-keyPoints-001.html);
// - neither's, for a `moveto` within a path, which is no point, the keyPoints of `values`, a turn around the origin of the coordinates and not
//   around the transform-origin, a to-animation above another motion, which begins where that one has the element, and the places on an arc and
//   on a curve, which are exact here and some hundredths beside that in both browsers.
//
// A case: its name, the places, the attributes of the `animateMotion` (4 seconds and frozen, where nothing else is written), what is in it, what
// the moved element has, and what stands beside the `animateMotion`.
const cases = [
  ['from-to', '0,0 | 25,10 | 50,20 | 75,30 | 100,40 | 100,40', 'from="0,0" to="100,40"'],
  ['from-to with spaces', '10,20 | 35,30 | 60,40 | 85,50 | 110,60 | 110,60', 'from=" 10  20 " to="110 , 60"'],
  ['to', '0,0 | 25,0 | 50,0 | 75,0 | 100,0 | 100,0', 'to="100,0"'],
  ['by', '0,0 | 25,5 | 50,10 | 75,15 | 100,20 | 100,20', 'by="100,20"'],
  ['from-by', '10,10 | 35,15 | 60,20 | 85,25 | 110,30 | 110,30', 'from="10,10" by="100,20"'],
  ['values', '0,0 | 100,0 | 100,100 | 100,200 | 100,300 | 100,300', 'values="0,0;100,0;100,300"'],
  ['values, linear', '0,0 | 50,0 | 100,0 | 100,150 | 100,300 | 100,300', 'calcMode="linear" values="0,0;100,0;100,300"'],
  ['values, linear, keyTimes', '0,0 | 33.33,0 | 66.67,0 | 100,0 | 100,300 | 100,300', 'calcMode="linear" keyTimes="0;.75;1" values="0,0;100,0;100,300"'],
  ['values, paced, keyTimes', '0,0 | 100,0 | 100,100 | 100,200 | 100,300 | 100,300', 'keyTimes="0;.75;1" values="0,0;100,0;100,300"'],
  ['values, discrete', '0,0 | 0,0 | 100,0 | 100,300 | 100,300 | 100,300', 'calcMode="discrete" values="0,0;100,0;100,300"'],
  ['values, spline', '0,0 | 0.08,0 | 0.88,0 | 5.07,0 | 100,0 | 100,0', 'calcMode="spline" keyTimes="0;1" keySplines="1 0 1 0" values="0,0;100,0"'],
  ['values, a trailing semicolon', '0,0 | 25,0 | 50,0 | 75,0 | 100,0 | 100,0', 'values="0,0;100,0;"'],
  ['values, one', '20,30 | 20,30 | 20,30 | 20,30 | 20,30 | 20,30', 'values="20,30"'],
  ['values, one not a point', '0,0 | 0,0 | 0,0 | 0,0 | 0,0 | 0,0', 'values="0,0;100;200,0"'],
  ['values, nonsense calcMode', '0,0 | 100,0 | 100,100 | 100,200 | 100,300 | 100,300', 'calcMode="x" values="0,0;100,0;100,300"'],
  ['units', '0,0 | 24,9.45 | 48,18.9 | 72,28.35 | 96,37.8 | 96,37.8', 'from="0,0" to="1in,1cm"'],
  ['per cent', '0,0 | 0,0 | 0,0 | 0,0 | 0,0 | 0,0', 'from="0,0" to="50%,50%"'],
  ['junk after a point', '0,0 | 0,0 | 0,0 | 0,0 | 0,0 | 0,0', 'from="0,0" to="100,40 x"'],
  ['nothing', '0,0 | 0,0 | 0,0 | 0,0 | 0,0 | 0,0', ''],
  ['path', '0,0 | 100,0 | 100,100 | 100,200 | 100,300 | 100,300', 'path="M0,0 H100 V300"'],
  ['path, linear', '0,0 | 50,0 | 100,0 | 100,150 | 100,300 | 100,300', 'calcMode="linear" path="M0,0 H100 V300"'],
  ['path, linear, keyTimes', '0,0 | 33.33,0 | 66.67,0 | 100,0 | 100,300 | 100,300', 'calcMode="linear" keyTimes="0;.75;1" path="M0,0 H100 V300"'],
  ['path, too few keyTimes', '0,0 | 0,0 | 0,0 | 0,0 | 0,0 | 0,0', 'calcMode="linear" keyTimes="0;1" path="M0,0 H100 V300"'],
  ['path, discrete', '0,0 | 0,0 | 100,0 | 100,300 | 100,300 | 100,300', 'calcMode="discrete" path="M0,0 H100 V300"'],
  ['path, a move within', '0,0 | 50,0 | 100,0 | 250,0 | 300,0 | 300,0', 'path="M0,0 H100 M200,0 H300"'],
  ['path, a move within, linear', '0,0 | 50,0 | 100,0 | 250,0 | 300,0 | 300,0', 'calcMode="linear" path="M0,0 H100 M200,0 H300"'],
  ['path, a move within, discrete', '0,0 | 0,0 | 100,0 | 300,0 | 300,0 | 300,0', 'calcMode="discrete" path="M0,0 H100 M200,0 H300"'],
  ['path, closed', '0,0 | 100,0@90 | 100,100@180 | 0,100@-90 | 0,0@-90 | 0,0@-90', 'path="M0,0 H100 V100 H0 Z" rotate="auto"'],
  ['path, an arc', '100,0@90 | 92.39,38.27@112.5 | 70.71,70.71@135 | 38.27,92.39@157.5 | 0,100@180 | 0,100@180', 'path="M100,0 A100,100 0 0 1 0,100" rotate="auto"'],
  ['path, a curve', '0,0 | 31.34,17.68@52.23 | 50,50@63.43 | 68.66,82.32@52.23 | 100,100 | 100,100', 'path="M0,0 C50,0 50,100 100,100" rotate="auto"'],
  ['path, broken', '0,0 | 25,0 | 50,0 | 75,0 | 100,0 | 100,0', 'path="M0,0 H100 L 5"'],
  ['path, empty', '0,0 | 0,0 | 0,0 | 0,0 | 0,0 | 0,0', 'path=""'],
  ['path, nonsense', '0,0 | 0,0 | 0,0 | 0,0 | 0,0 | 0,0', 'path="x"'],
  ['path before values', '0,0 | 25,0 | 50,0 | 75,0 | 100,0 | 100,0', 'path="M0,0 H100" values="0,0;0,50"'],
  ['values before from', '0,0 | 0,12.5 | 0,25 | 0,37.5 | 0,50 | 0,50', 'values="0,0;0,50" from="0,0" to="100,0"'],
  ['mpath', '0,0 | 25,0 | 50,0 | 75,0 | 100,0 | 100,0', '', '<mpath href="#way"/>'],
  ['mpath, xlink', '0,0 | 25,0 | 50,0 | 75,0 | 100,0 | 100,0', '', '<mpath xlink:href="#way"/>'],
  ['mpath before path', '0,0 | 25,0 | 50,0 | 75,0 | 100,0 | 100,0', 'path="M0,0 V50"', '<mpath href="#way"/>'],
  ['mpath of nothing, path', '0,0 | 0,12.5 | 0,25 | 0,37.5 | 0,50 | 0,50', 'path="M0,0 V50"', '<mpath href="#none"/>'],
  ['mpath of nothing', '0,0 | 0,0 | 0,0 | 0,0 | 0,0 | 0,0', '', '<mpath href="#none"/>'],
  ['mpath of a line', '10,0 | 35,0 | 60,0 | 85,0 | 110,0 | 110,0', '', '<mpath href="#line"/>'],
  ['mpath of a rect', '5,6 | 80,6 | 105,56 | 30,56 | 5,6 | 5,6', '', '<mpath href="#box"/>'],
  ['mpath of a circle', '50,0 | 0,50 | -50,0 | 0,-50 | 50,0 | 50,0', '', '<mpath href="#ring"/>'],
  ['mpath of a g', '0,0 | 0,0 | 0,0 | 0,0 | 0,0 | 0,0', '', '<mpath href="#group"/>'],
  ['keyPoints', '0,0 | 12.5,0 | 25,0 | 62.5,0 | 100,0 | 100,0', 'keyPoints="0;.25;1" keyTimes="0;.5;1" path="M0,0 H100"'],
  ['keyPoints, linear', '0,0 | 12.5,0 | 25,0 | 62.5,0 | 100,0 | 100,0', 'calcMode="linear" keyPoints="0;.25;1" keyTimes="0;.5;1" path="M0,0 H100"'],
  ['keyPoints, discrete', '100,0 | 100,0 | 25,0 | 25,0 | 0,0 | 0,0', 'calcMode="discrete" keyPoints="1;.25;0" keyTimes="0;.5;1" path="M0,0 H100"'],
  ['keyPoints, spline', '0,0 | 0.08,0 | 0.88,0 | 5.07,0 | 100,0 | 100,0', 'calcMode="spline" keyPoints="0;1" keyTimes="0;1" keySplines="1 0 1 0" path="M0,0 H100"'],
  ['keyPoints back', '100,0 | 75,0 | 50,0 | 25,0 | 0,0 | 0,0', 'keyPoints="1;0" keyTimes="0;1" path="M0,0 H100"'],
  ['keyPoints of values', '0,0 | 12.5,0 | 25,0 | 62.5,0 | 100,0 | 100,0', 'keyPoints="0;.25;1" keyTimes="0;.5;1" values="0,0;100,0"'],
  ['keyPoints, no keyTimes', '0,0 | 0,0 | 0,0 | 0,0 | 0,0 | 0,0', 'keyPoints="0;.25;1" path="M0,0 H100"'],
  ['keyPoints, too few', '0,0 | 0,0 | 0,0 | 0,0 | 0,0 | 0,0', 'keyPoints="0;1" keyTimes="0;.5;1" path="M0,0 H100"'],
  ['keyPoints beyond', '0,0 | 0,0 | 0,0 | 0,0 | 0,0 | 0,0', 'keyPoints="0;2" keyTimes="0;1" path="M0,0 H100"'],
  ['rotate auto', '0,0@90 | 0,25@90 | 0,50@90 | 0,75@90 | 0,100@90 | 0,100@90', 'from="0,0" to="0,100" rotate="auto"'],
  ['rotate auto-reverse', '0,0@-90 | 0,25@-90 | 0,50@-90 | 0,75@-90 | 0,100@-90 | 0,100@-90', 'from="0,0" to="0,100" rotate="auto-reverse"'],
  ['rotate 45', '0,0@45 | 25,0@45 | 50,0@45 | 75,0@45 | 100,0@45 | 100,0@45', 'from="0,0" to="100,0" rotate="45"'],
  ['rotate x', '0,0 | 25,0 | 50,0 | 75,0 | 100,0 | 100,0', 'from="0,0" to="100,0" rotate="x"'],
  ['rotate auto, values', '0,0 | 100,0@90 | 100,100@90 | 100,200@90 | 100,300@90 | 100,300@90', 'values="0,0;100,0;100,300" rotate="auto"'],
  ['rotate auto, discrete', '0,0 | 0,0 | 100,0@90 | 100,300@90 | 100,300@90 | 100,300@90', 'calcMode="discrete" values="0,0;100,0;100,300" rotate="auto"'],
  ['rotate auto, nowhere', '9,9 | 9,9 | 9,9 | 9,9 | 9,9 | 9,9', 'from="9,9" to="9,9" rotate="auto"'],
  ['accumulate', '0,0 | 50,0 | 100,0 | 150,0 | 200,0 | 200,0', 'from="0,0" to="100,0" dur="2s" repeatCount="2" accumulate="sum"'],
  ['accumulate, path from elsewhere', '10,0 | 55,0 | 110,0 | 155,0 | 200,0 | 200,0', 'path="M10,0 H100" dur="2s" repeatCount="2" accumulate="sum"'],
  ['accumulate, keyPoints', '0,0 | 25,0 | 50,0 | 75,0 | 100,0 | 100,0', 'keyPoints="0;.5" keyTimes="0;1" path="M0,0 H100" dur="2s" repeatCount="2" accumulate="sum"'],
  ['accumulate, to', '0,0 | 50,0 | 0,0 | 50,0 | 100,0 | 100,0', 'to="100,0" dur="2s" repeatCount="2" accumulate="sum"'],
  ['accumulate, by', '0,0 | 50,0 | 100,0 | 150,0 | 200,0 | 200,0', 'by="100,0" dur="2s" repeatCount="2" accumulate="sum"'],
  ['with a transform', '0,0@90 | 25,0@90 | 50,0@90 | 75,0@90 | 100,0@90 | 100,0@90', 'from="0,0" to="100,0"', '', 'transform="rotate(90)"'],
  ['with a transform, rotate auto', '-6,5@90 | -6,30@90 | -6,55@90 | -6,80@90 | -6,105@90 | -6,105@90', 'from="0,0" to="0,100" rotate="auto"', '', 'transform="translate(5 6)"'],
  ['with transform-origin', '0,0@90 | 25,0@90 | 50,0@90 | 75,0@90 | 100,0@90 | 100,0@90', 'from="0,0" to="100,0" rotate="90"', '', 'style="transform-origin: 50px 50px"'],
  ['two, the later wins', '0,0 | 0,25 | 0,50 | 0,75 | 0,100 | 0,100', 'from="0,0" to="100,0"', '', '', '<animateMotion dur="4s" fill="freeze" from="0,0" to="0,100"/>'],
  ['two, added', '0,0 | 25,25 | 50,50 | 75,75 | 100,100 | 100,100', 'from="0,0" to="100,0"', '', '', '<animateMotion dur="4s" fill="freeze" additive="sum" from="0,0" to="0,100"/>'],
  ['two, added to a turned one', '0,0@90 | 0,0@90 | 0,0@90 | 0,0@90 | 0,0@90 | 0,0@90', 'from="0,0" to="100,0" rotate="90"', '', '', '<animateMotion dur="4s" fill="freeze" additive="sum" from="0,0" to="0,100"/>'],
  ['two, by', '0,0 | 25,25 | 50,50 | 75,75 | 100,100 | 100,100', 'from="0,0" to="100,0"', '', '', '<animateMotion dur="4s" fill="freeze" by="0,100"/>'],
  ['two, to', '40,40 | 55,55 | 70,70 | 85,85 | 100,100 | 100,100', 'values="40,40"', '', '', '<animateMotion dur="4s" fill="freeze" to="100,100"/>'],
  ['no duration', '10,20 | 10,20 | 10,20 | 10,20 | 10,20 | 10,20', 'dur="indefinite" path="M10,20 H100"'],
  ['removed at its end', '0,0 | 25,0 | 50,0 | 75,0 | 0,0 | 0,0', 'fill="remove" from="0,0" to="100,0"'],
];
const markup = ([, , attributes, inside = '', own = '', beside = '']) => '<svg width="400" height="300" style="display: block"><defs><path id="way" d="M0,0 H100"/><line id="line" x1="10" x2="110"/><rect id="box" x="5" y="6" width="100" height="50"/><circle id="ring" r="50"/><g id="group"><path d="M0,0 H50"/></g></defs>' +
  `<rect class="moved" width="10" height="10" ${own}><animateMotion ${/dur=/.test(attributes) ? '' : 'dur="4s"'} ${/fill=/.test(attributes) ? '' : 'fill="freeze"'} ${attributes}>${inside}</animateMotion>${beside}</rect></svg>`;
const short = v => String(Math.round(v * 100) / 100 + 0);
const place = element => { const m = element.getCTM(), at = short(m.e) + ',' + short(m.f), turn = short(Math.atan2(m.b, m.a) * 180 / Math.PI); return turn === '0' ? at : at + '@' + turn; };
document.body.innerHTML = cases.map(markup).join('');
const drawings = [...document.querySelectorAll('svg')], seen = drawings.map(() => []);
