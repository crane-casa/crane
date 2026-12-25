// What `clip-path` takes away of a box, and the pointer with it (CSS Masking 1 5, CSS Shapes 1; GitHub #1339). A row is the style of a box of 100 by 60 px that
// is at 20,20, what is in it, how far it is scrolled down, and a picture of what is found: a line for every 10 px down from 5, and in it a letter for every
// 10 px to the right from 5. `#` is the box, a letter an element of that name in it, and `.` what is behind. (tests/html/sel667_clip_path_test.zig, which a
// browser runs as it stands, with WPT's Ahem.)
//
// Chrome 160 and Firefox 162 have all of these but for the rows with an F, which are Chrome's: Firefox finds the corners that are cut round, or otherwise, of
// a box that is all there is to the path; and nothing of an inline box that is on two lines. Those with a C are by the text: the corners of a padding or a
// content box are those of the border box less the border and the padding (CSS Backgrounds 3 5.2). Chrome asks whether a whole px at the point has any of
// such a box, and its content box is less round.
const CHILD = '<i style="position: absolute; left: -20px; top: -20px; width: 140px; height: 100px"></i>';
globalThis.clipRows = [
  // Rectangles, with round corners too.
  ['', 'clip-path: none', '', 0,
    '............../............../..##########../..##########../..##########../..##########../..##########../..##########../............../..............'],
  ['', 'clip-path: inset(10px 20px)', '', 0,
    '............../............../............../....######..../....######..../....######..../....######..../............../............../..............'],
  ['', 'clip-path: inset(10px 20px 30px 0)', '', 0,
    '............../............../............../..########..../..########..../............../............../............../............../..............'],
  ['', 'clip-path: inset(10% 20%)', '', 0,
    '............../............../............../....######..../....######..../....######..../....######..../............../............../..............'],
  ['', 'clip-path: inset(calc(50% - 20px) 25%)', '', 0,
    '............../............../............../....#####...../....#####...../....#####...../....#####...../............../............../..............'],
  ['', 'clip-path: inset(0 0 100% 0)', CHILD, 0,
    '............../............../............../............../............../............../............../............../............../..............'],
  ['', 'clip-path: inset(40px 0)', CHILD, 0,
    '............../............../............../............../............../............../............../............../............../..............'],
  ['', 'clip-path: inset(-10px)', CHILD, 0,
    '............../.iiiiiiiiiiii./.iiiiiiiiiiii./.iiiiiiiiiiii./.iiiiiiiiiiii./.iiiiiiiiiiii./.iiiiiiiiiiii./.iiiiiiiiiiii./.iiiiiiiiiiii./..............'],
  ['', 'clip-path: inset(0 round 30px)', '', 0,
    '............../............../...########.../..##########../..##########../..##########../..##########../...########.../............../..............'],
  ['', 'clip-path: inset(0 round 50% 0)', '', 0,
    '............../............../....########../...#########../..##########../..##########../..#########.../..########..../............../..............'],
  ['', 'clip-path: inset(0 round 60px 10px / 30px 10px)', '', 0,
    '............../............../.....#######../...#########../..##########../..##########../..#########.../..#######...../............../..............'],
  ['', 'clip-path: inset(0 60px 0 0 round 40% 0 0 0)', '', 0,
    '............../............../....##......../..####......../..####......../..####......../..####......../..####......../............../..............'],
  ['', 'clip-path: inset(10px 20px 10px 20px round 100%)', '', 0,
    '............../............../............../.....####...../....######..../....######..../.....####...../............../............../..............'],
  ['', 'clip-path: rect(10px 80px 50px 20px)', '', 0,
    '............../............../............../....######..../....######..../....######..../....######..../............../............../..............'],
  ['', 'clip-path: rect(auto 80px auto 20px round 20px)', '', 0,
    '............../............../.....####...../....######..../....######..../....######..../....######..../.....####...../............../..............'],
  ['', 'clip-path: xywh(10px 10px 50% 50%)', '', 0,
    '............../............../............../...#####....../...#####....../...#####....../............../............../............../..............'],
  ['', 'clip-path: xywh(10px 0 70px 100% round 0 30px)', '', 0,
    '............../............../...######...../...#######..../...#######..../...#######..../...#######..../....######..../............../..............'],
  // Circles and ellipses.
  ['', 'clip-path: circle(28px)', '', 0,
    '............../............../......##....../.....####...../....######..../....######..../.....####...../......##....../............../..............'],
  ['', 'clip-path: circle()', '', 0,
    '............../............../.....####...../....######..../....######..../....######..../....######..../.....####...../............../..............'],
  ['', 'clip-path: circle(50%)', CHILD, 0,
    '............../.....iiii...../....iiiiii..../...iiiiiiii.../...iiiiiiii.../...iiiiiiii.../...iiiiiiii.../....iiiiii..../.....iiii...../..............'],
  ['', 'clip-path: circle(farthest-side)', CHILD, 0,
    '.....iiii...../...iiiiiiii.../...iiiiiiii.../..iiiiiiiiii../..iiiiiiiiii../..iiiiiiiiii../..iiiiiiiiii../...iiiiiiii.../...iiiiiiii.../.....iiii.....'],
  ['', 'clip-path: circle(42px at 20px 30px)', CHILD, 0,
    '............../..iiii......../.iiiiii......./iiiiiiii....../iiiiiiii....../iiiiiiii....../iiiiiiii....../.iiiiii......./..iiii......../..............'],
  ['', 'clip-path: circle(closest-side at 32px 50%)', '', 0,
    '............../............../....###......./...#####....../..######....../..######....../...#####....../....###......./............../..............'],
  ['', 'clip-path: circle(0)', CHILD, 0,
    '............../............../............../............../............../............../............../............../............../..............'],
  ['', 'clip-path: ellipse(42px 18px)', '', 0,
    '............../............../............../.....####...../...########.../...########.../.....####...../............../............../..............'],
  ['', 'clip-path: ellipse()', '', 0,
    '............../............../....######..../...########.../..##########../..##########../...########.../....######..../............../..............'],
  ['', 'clip-path: ellipse(farthest-side closest-side at 32px 22px)', CHILD, 0,
    '............../............../.iiiiiiiii..../iiiiiiiiiiii../iiiiiiiiiiii../iiiiiiiiiii.../............../............../............../..............'],
  ['', 'clip-path: ellipse(25% 50% at right bottom)', CHILD, 0,
    '............../............../............../............../............../...........ii./..........iiii/..........iiii/..........iiii/..........iiii'],
  // Polygons.
  ['', 'clip-path: polygon(0 0, 100% 0, 0 100%)', '', 0,
    '............../............../..#########.../..########..../..######....../..####......../..###........./..#.........../............../..............'],
  ['', 'clip-path: polygon(0 0, 100% 0, 100% 100%, 0 100%, 0 20px, 80px 20px, 80px 40px, 0 40px)', '', 0,
    '............../............../..##########../..##########../..##########../..##########../..##########../..##########../............../..............'],
  ['', 'clip-path: polygon(evenodd, -20px -20px, 120px -20px, 120px 80px, -20px 80px, -20px -20px, 20px 20px, 80px 20px, 80px 40px, 20px 40px, 20px 20px)', CHILD, 0,
    'iiiiiiiiiiiiii/iiiiiiiiiiiiii/iiiiiiiiiiiiii/iiiiiiiiiiiiii/iiii......iiii/iiii......iiii/iiiiiiiiiiiiii/iiiiiiiiiiiiii/iiiiiiiiiiiiii/iiiiiiiiiiiiii'],
  ['', 'clip-path: polygon(0 0, 50px 0)', '', 0,
    '............../............../............../............../............../............../............../............../............../..............'],
  // Lines and curves.
  ['', 'clip-path: path("M 0 0 H 50 V 40 H 0 Z M 70 20 h 20 v 30 h -20 z")', '', 0,
    '............../............../..#####......./..#####......./..#####..##.../..#####..##.../.........##.../............../............../..............'],
  ['', 'clip-path: path(evenodd, "M 0 0 H 100 V 60 H 0 Z M 20 20 H 80 V 40 H 20 Z")', '', 0,
    '............../............../..##########../..##########../..##......##../..##......##../..##########../..##########../............../..............'],
  ['', 'clip-path: shape(from 0 0, line to 100% 0, vline by 30px, hline to 50%, vline to 100%, hline by -50px, close)', '', 0,
    '............../............../..##########../..##########../..##########../..#####......./..#####......./..#####......./............../..............'],
  ['', 'clip-path: shape(from 0 100%, curve to 100% 100% with 0 -60px / 100% -60px, close)', '', 0,
    '............../............../...########.../...########.../..##########../..##########../..##########../..##########../............../..............'],
  ['', 'clip-path: shape(from 0 50%, arc to 100% 50% of 50px 30px cw, line to 100% 100%, hline to 0, close)', '', 0,
    '............../............../....######..../...########.../..##########../..##########../..##########../..##########../............../..............'],
  ['', 'clip-path: shape(from 10px 10px, hline to 90px, vline to 50px, move by -60px 0, line to 10px 10px, close)', '', 0,
    '............../............../............../....#######.../......#####.../........###.../..........#.../............../............../..............'],
  ['', 'clip-path: shape(from 0 0, curve to 100% 0 with 50% 110px, vline to 0, close)', '', 0,
    '............../............../..##########../...########.../...########.../....######..../.....####...../............../............../..............'],
  ['', 'clip-path: shape(from 0 0, curve by 100px 0 with 0 80px from start / 0 80px from end, close)', '', 0,
    '............../............../..##########../..##########../..##########../...########.../....######..../.....####...../............../..............'],
  ['', 'clip-path: shape(from 0 0, curve by 50px 30px with 50px 0, smooth to 100% 100%, hline to 0, close)', '', 0,
    '............../............../..###........./..#####......./..#####......./..#####......./..#####......./..#######...../............../..............'],
  ['', 'clip-path: shape(from 50px 0, arc by 0 60px of 30px ccw large, close)', '', 0,
    '............../............../.....##......./....###......./....###......./....###......./....###......./.....##......./............../..............'],
  ['', 'clip-path: shape(evenodd from 0 0, hline to 100%, vline to 100%, hline to 0, close, move to 20px 20px, hline by 60px, vline by 20px, hline by -60px)', '', 0,
    '............../............../..##########../..##########../..##......##../..##......##../..##########../..##########../............../..............'],
  ['', 'clip-path: shape(from 10px 10px, line by 40px 0, smooth by 40px 40px with 40px 0, hline by -80px, close)', '', 0,
    '............../............../............../...######...../...#######..../...########.../...########.../............../............../..............'],
  // About another box of the element, and that box itself, with its round corners.
  ['', 'clip-path: inset(0); box-sizing: border-box; border: 10px solid; padding: 10px', '', 0,
    '............../............../..##########../..##########../..##########../..##########../..##########../..##########../............../..............'],
  ['', 'clip-path: inset(0) padding-box; box-sizing: border-box; border: 10px solid; padding: 10px', '', 0,
    '............../............../............../...########.../...########.../...########.../...########.../............../............../..............'],
  ['', 'clip-path: inset(0) content-box; box-sizing: border-box; border: 10px solid; padding: 10px', '', 0,
    '............../............../............../............../....######..../....######..../............../............../............../..............'],
  ['', 'clip-path: content-box; box-sizing: border-box; border: 10px solid; padding: 10px', '', 0,
    '............../............../............../............../....######..../....######..../............../............../............../..............'],
  ['', 'clip-path: fill-box; box-sizing: border-box; border: 10px solid; padding: 10px', '', 0,
    '............../............../............../............../....######..../....######..../............../............../............../..............'],
  ['', 'clip-path: view-box; box-sizing: border-box; border: 10px solid; padding: 10px', '', 0,
    '............../............../..##########../..##########../..##########../..##########../..##########../..##########../............../..............'],
  ['', 'clip-path: margin-box; margin: 10px', CHILD, 0,
    '............../............../..iiiiiiiiiiii/..iiiiiiiiiiii/..iiiiiiiiiiii/..iiiiiiiiiiii/..iiiiiiiiiiii/..iiiiiiiiiiii/..iiiiiiiiiiii/..iiiiiiiiiiii'],
  ['', 'clip-path: inset(10px) margin-box; margin: -10px', CHILD, 0,
    '............../............../............../...iiiiii...../...iiiiii...../............../............../............../............../..............'],
  ['F', 'clip-path: border-box; border-radius: 30px', CHILD, 0,
    '............../............../...iiiiiiii.../..iiiiiiiiii../..iiiiiiiiii../..iiiiiiiiii../..iiiiiiiiii../...iiiiiiii.../............../..............'],
  ['CF', 'clip-path: padding-box; box-sizing: border-box; border: 10px solid; border-radius: 30px', CHILD, 0,
    '............../............../............../....iiiiii..../...iiiiiiii.../...iiiiiiii.../....iiiiii..../............../............../..............'],
  ['', 'clip-path: circle(20px at right 40px bottom 30px)', '', 0,
    '............../............../............../.......##...../......####..../......####..../.......##...../............../............../..............'],
  ['F', 'clip-path: margin-box; margin: 10px; border-radius: 30px', CHILD, 0,
    '............../............../....iiiiiiii../...iiiiiiiiii./..iiiiiiiiiiii/..iiiiiiiiiiii/..iiiiiiiiiiii/..iiiiiiiiiiii/...iiiiiiiiii./....iiiiiiii..'],
  ['CF', 'clip-path: content-box; box-sizing: border-box; border: 10px solid; padding: 5px; border-radius: 35px', CHILD, 0,
    '............../............../............../.....iiii...../....iiiiii..../....iiiiii..../............../............../............../..............'],
  ['F', 'clip-path: border-box; border-radius: 30px; corner-shape: notch', '', 0,
    '............../............../.....####...../.....####...../.....####...../.....####...../.....####...../.....####...../............../..............'],
  // What is in it, whatever it is placed in; and the box where it is seen.
  ['', '', '<i style="display: block; width: 40px; height: 20px; margin: 10px; clip-path: margin-box"><b style="position: absolute; left: -20px; top: -20px; width: 140px; height: 100px"></b></i>', 0,
    '............../............../..bbbbbb####../..bbbbbb####../..bbbbbb####../..bbbbbb####../..##########../..##########../............../..............'],
  ['', '', '<i style="display: block; width: 40px; height: 20px; margin: 10px auto; clip-path: margin-box"><b style="position: absolute; left: -20px; top: -20px; width: 140px; height: 100px"></b></i>', 0,
    '............../............../..bbbbbbbbbb../..bbbbbbbbbb../..bbbbbbbbbb../..bbbbbbbbbb../..##########../..##########../............../..............'],
  ['', 'clip-path: circle(50%) content-box; box-sizing: border-box; padding: 0 40px 0 0', '', 0,
    '............../............../...####......./..######....../..######....../..######....../..######....../...####......./............../..............'],
  ['', 'clip-path: inset(10px 20px)', '<i style="display: block; height: 30px"></i>', 0,
    '............../............../............../....iiiiii..../....iiiiii..../....######..../....######..../............../............../..............'],
  ['', 'clip-path: inset(10px 20px); position: static', '<i style="position: absolute; left: 0; top: 0; width: 140px; height: 100px"></i>', 0,
    '............../..iiiiii....../..iiiiii....../..iiiiii....../..iiiiii....../............../............../............../............../..............'],
  ['', 'clip-path: inset(10px 20px)', '<i style="position: fixed; left: 0; top: 0; width: 400px; height: 400px"></i>', 0,
    '............../............../............../....iiiiii..../....iiiiii..../....iiiiii..../....iiiiii..../............../............../..............'],
  ['', 'clip-path: inset(10px 20px)', '<i style="float: left; width: 60px; height: 90px; clip-path: circle(30px)"></i>', 0,
    '............../............../............../....######..../....iii###..../....iiii##..../....iiii##..../............../............../..............'],
  ['', 'clip-path: inset(10px 20px); overflow: hidden', CHILD, 0,
    '............../............../............../....iiiiii..../....iiiiii..../....iiiiii..../....iiiiii..../............../............../..............'],
  ['', 'clip-path: inset(10px 20px); transform: rotate(90deg)', '', 0,
    '............../............../.....####...../.....####...../.....####...../.....####...../.....####...../.....####...../............../..............'],
  ['', 'clip-path: inset(0 50% 0 0); transform: translate(20px, 10px) scale(0.5); transform-origin: 0 0', '', 0,
    '............../............../............../....##......../....##......../....##......../............../............../............../..............'],
  ['', 'clip-path: inset(0 0 40px 0)', '<i style="display: block; height: 30px; transform: translateY(40px)"></i>', 0,
    '............../............../..##########../..##########../............../............../............../............../............../..............'],
  ['', 'clip-path: inset(0 0 40px 0)', '<i style="display: block; height: 30px; transform: translateY(-30px)"></i>', 0,
    '............../............../..##########../..##########../............../............../............../............../............../..............'],
  ['', 'overflow: scroll; scrollbar-width: none', '<i style="display: block; height: 200px; clip-path: inset(50px 20px 100px)"></i>', 30,
    '............../............../..##########../..##########../..##iiiiii##../..##iiiiii##../..##iiiiii##../..##iiiiii##../............../..............'],
  ['', 'overflow: scroll; scrollbar-width: none; clip-path: inset(10px 20px)', '<i style="display: block; height: 200px"></i>', 30,
    '............../............../............../....iiiiii..../....iiiiii..../....iiiiii..../....iiiiii..../............../............../..............'],
  ['', 'clip-path: inset(10px 20px)', '<i popover=manual style="border: 0; padding: 0; margin: 0; inset: auto; left: 0; top: 0; width: 60px; height: 40px"></i>', 0,
    'iiiiii......../iiiiii......../iiiiii......../iiiiii####..../....######..../....######..../....######..../............../............../..............'],
  ['', '', '<i style="display: block; height: 60px; clip-path: inset(10px 0)"><b style="display: block; height: 60px; clip-path: inset(0 20px)"></b></i>', 0,
    '............../............../..##########../..iibbbbbbii../..iibbbbbbii../..iibbbbbbii../..iibbbbbbii../..##########../............../..............'],
  ['', 'font: 20px/1 Ahem', '<i style="padding: 10px; clip-path: inset(0 10px) content-box">XX</i>', 0,
    '............../............../..##ii######../..##ii######../..##########../..##########../..##########../..##########../............../..............'],
  ['', 'font: 20px/1 Ahem', '<i style="display: contents; clip-path: inset(50%)">XX</i>', 0,
    '............../............../..iiii######../..iiii######../..##########../..##########../..##########../..##########../............../..............'],
  ['', '', '<canvas width=80 height=50 style="display: block; clip-path: circle(24px)"></canvas>', 0,
    '............../............../..###cc#####../..##cccc####../..##cccc####../..##cccc####../..###cc#####../..##########../............../..............'],
  ['', '', '<svg width=80 height=50 style="display: block; clip-path: inset(10px 20px)"><rect width=80 height=30 /></svg>', 0,
    '............../............../..##########../..##rrrr####../..##rrrr####../..##ssss####../..##########../..##########../............../..............'],
  ['', 'display: flex', '<i style="width: 50px; clip-path: inset(10px)"></i><b style="width: 50px"></b>', 0,
    '............../............../..#####bbbbb../..#iii#bbbbb../..#iii#bbbbb../..#iii#bbbbb../..#iii#bbbbb../..#####bbbbb../............../..............'],
  ['F', 'font: 20px/1 Ahem; width: 100px', 'XX <i style="clip-path: inset(0 0 10px 10px)">XX XXX</i>', 0,
    '............../............../..#######iii../..##########../..##########../..##########../..##########../..##########../............../..............'],
  // A clipPath element: about the corner of the box's border edge, or as large as that.
  ['', 'clip-path: url(#one)', '<svg width=0 height=0 style="position: absolute"><clipPath id=one><rect x=10 y=10 width=50 height=30 /><circle cx=80 cy=40 r=14 /></clipPath></svg>', 0,
    '............../............../............../...#####....../...#####....../...#####.##.../.........##.../............../............../..............'],
  ['', 'clip-path: url(#one)', '<svg width=0 height=0 style="position: absolute"><clipPath id=one clipPathUnits=objectBoundingBox><rect x=.1 y=.2 width=.5 height=.5 /></clipPath></svg>', 0,
    '............../............../............../...#####....../...#####....../...#####....../............../............../............../..............'],
  ['', 'clip-path: url(#one)', '<svg width=0 height=0 style="position: absolute"><clipPath id=one transform="translate(20 10)"><rect width=50 height=30 /></clipPath></svg>', 0,
    '............../............../............../....#####...../....#####...../....#####...../............../............../............../..............'],
  ['', 'clip-path: url(#one); box-sizing: border-box; border: 10px solid; padding: 10px', '<svg width=0 height=0 style="position: absolute"><clipPath id=one><rect width=50 height=30 /></clipPath></svg>', 0,
    '............../............../..#####......./..#####......./..#####......./............../............../............../............../..............'],
  ['', 'clip-path: url(#one)', '<svg width=0 height=0 style="position: absolute"><clipPath id=one><path clip-rule=evenodd d="M 0 0 H 100 V 60 H 0 Z M 20 20 H 80 V 40 H 20 Z" /></clipPath></svg>', 0,
    '............../............../..##########../..##########../..##......##../..##......##../..##########../..##########../............../..............'],
  ['', 'clip-path: url(#none)', '', 0,
    '............../............../..##########../..##########../..##########../..##########../..##########../..##########../............../..............'],
];
globalThis.picture = (css, content, scrolled = 0) => {
  const host = document.createElement('div'); host.style.cssText = 'position: absolute; left: 0; top: 0; width: 140px; height: 100px';
  host.innerHTML = '<u id=behind style="position: absolute; left: 0; top: 0; width: 140px; height: 100px"></u><div id=box></div>'; document.body.append(host);
  const box = host.lastChild; box.style.cssText = 'position: absolute; left: 20px; top: 20px; width: 100px; height: 60px; ' + css; box.innerHTML = content; box.scrollTop = scrolled;
  for (const shown of box.querySelectorAll('[popover]')) shown.showPopover();
  const lines = [];
  for (let y = 5; y < 100; y += 10) {
    let line = '';
    for (let x = 5; x < 140; x += 10) { const found = document.elementFromPoint(x, y); line += found === box ? '#' : box.contains(found) ? found.localName[0] : found && found.id === 'behind' ? '.' : '?'; }
    lines.push(line);
  }
  host.remove(); return lines.join('/');
};
globalThis.clipped = (rows = clipRows) => {
  const margins = document.createElement('style'); margins.textContent = '* { margin: 0 }'; document.body.append(margins);
  const off = rows.flatMap(([, css, content, scrolled, expected]) => { const found = picture(css, content, scrolled); return found === expected ? [] : [`${css} ${content}\n${found.replaceAll('/', '\n')}\nfor\n${expected.replaceAll('/', '\n')}`]; });
  margins.remove(); return off.length ? off.join('\n\n') : 'ok';
};
// As a script and an animation change the path, with nothing laid out for it: what is at the middle of the box after each step.
globalThis.clippedThen = () => {
  const box = document.createElement('p'), behind = document.createElement('u'), found = []; behind.append(box); document.body.append(behind);
  behind.style.cssText = 'position: absolute; left: 0; top: 0; width: 200px; height: 200px'; box.style.cssText = 'margin: 0; position: absolute; width: 100px; height: 100px';
  const at = (step) => { step(); found.push(document.elementFromPoint(50, 50).localName); };
  at(() => {}); at(() => { box.style.clipPath = 'inset(0 0 100% 0)'; }); at(() => { box.style.clipPath = 'inset(0 0 40% 0)'; }); at(() => { box.style.clipPath = 'circle(20px at 0 0)'; });
  at(() => { box.style.width = '20px'; }); at(() => { box.style.clipPath = 'none'; }); at(() => { box.style.width = '100px'; });
  let let_down; at(() => { let_down = box.animate([{ clipPath: 'inset(0 0 100% 0)' }, { clipPath: 'inset(0 0 0% 0)' }], { duration: 1000 }); let_down.pause(); let_down.currentTime = 200; });
  at(() => { let_down.currentTime = 700; }); at(() => { let_down.currentTime = 400; }); at(() => { let_down.cancel(); });
  behind.remove(); return found.join(' ');
};
