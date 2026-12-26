// Absolutely positioned boxes that `align-self` and `justify-self` place (CSS Position 3 4.3, CSS Align 3 4.4.1.2, 6.1.2, 6.2.2; GitHub #1325). A row is
// the style of a box of 400 by 100 px, that of an absolutely positioned one in it, what is in that one, before it and after it, and where it is for each value
// of the two properties together (`left` and `right`: of `justify-self` alone): "30,10 20x20" from the corner of the first box.
// (tests/html/sel667_aligned_test.zig. In a browser with WPT's Ahem.)
//
// Chrome 160 and Firefox 162 have all of these but for the values with an "F:", which are Chrome's: Firefox aligns no box without insets in a block or on a
// line, though CSS Position 3 3.5.3 has a rectangle there for it; it takes the insets that leave less than nothing as they are, where 3.5.2 has the one at the
// end give; it keeps a box in a scroll container's visible part, where CSS Align 3 4.4.1.2 lets it go on to where that scrolls; `stretch` fills nothing there
// for a picture or a box with a ratio (WPT css-align/abspos/stretch-intrinsic-size-htb-htb.html); and `normal`, said and not left out, is `start`.
globalThis.alignedRows = [
  // A box between two insets on each axis.
  ['', 'width: 20px; height: 20px; inset: 10px 40px 20px 30px', '', '', '',
    'normal, auto, stretch, baseline, start, self-start, flex-start, left at 30,10 20x20; last baseline, end, self-end, flex-end, safe end, unsafe end at 340,60 20x20; center, safe center, unsafe center at 185,35 20x20; right at 340,10 20x20'],
  // One without a size: only `normal` and `stretch` fill what the insets leave.
  ['', 'inset: 10px 40px 20px 30px', 'XX', '', '',
    'normal, auto, stretch at 30,10 330x70; baseline, start, self-start, flex-start at 30,10 20x10; last baseline, end, self-end, flex-end, safe end, unsafe end at 340,70 20x10; center, safe center, unsafe center at 185,40 20x10; left at 30,10 20x70; right at 340,10 20x70'],
  ['', 'inset: 10px 40px 20px 30px', 'XXXXXXXXXX XXXXXXXXXX XXXXXXXXXX XXXXXXXXXX XXXXXXXXXX', '', '',
    'normal, stretch at 30,10 330x70; start at 30,10 330x20; end at 30,60 330x20; center at 30,35 330x20'],
  // By the direction of the lines of the containing block, and for `self-start` and `self-end` by the box's own.
  ['direction: rtl', 'width: 20px; height: 20px; inset: 10px 40px 20px 30px', '', '', '',
    'normal, auto, stretch, baseline, start, self-start, flex-start, right at 340,10 20x20; last baseline, end, self-end, flex-end, safe end, unsafe end at 30,60 20x20; center, safe center, unsafe center at 185,35 20x20; left at 30,10 20x20'],
  ['', 'direction: rtl; width: 20px; height: 20px; inset: 10px 40px 20px 30px', '', '', '',
    'normal, auto, stretch, baseline, start, flex-start, left at 30,10 20x20; last baseline, end, flex-end, safe end, unsafe end at 340,60 20x20; center, safe center, unsafe center at 185,35 20x20; self-start, right at 340,10 20x20; self-end at 30,60 20x20'],
  ['writing-mode: vertical-rl', 'width: 20px; height: 20px; inset: 10px 40px 20px 30px', '', '', '',
    'normal, auto, stretch, baseline, start, self-start, flex-start, left at 340,10 20x20; last baseline, end, self-end, flex-end, safe end, unsafe end at 30,60 20x20; center, safe center, unsafe center at 185,35 20x20; right at 340,60 20x20'],
  ['writing-mode: vertical-lr', 'width: 20px; height: 20px; inset: 10px 40px 20px 30px', '', '', '',
    'normal, auto, stretch, baseline, start, self-start, flex-start, left at 30,10 20x20; last baseline, end, self-end, flex-end, safe end, unsafe end at 340,60 20x20; center, safe center, unsafe center at 185,35 20x20; right at 30,60 20x20'],
  ['writing-mode: vertical-rl; direction: rtl', 'width: 20px; height: 20px; inset: 10px 40px 20px 30px', '', '', '',
    'normal, stretch, start at 340,60 20x20; end at 30,10 20x20; center at 185,35 20x20'],
  ['', 'writing-mode: vertical-rl; width: 20px; height: 20px; inset: 10px 40px 20px 30px', '', '', '',
    'self-start at 340,10 20x20; self-end at 30,60 20x20; end at 340,60 20x20'],
  // One that has no room between them is kept in the containing block, as far as that goes, but where `safe` or `unsafe` says where it is.
  ['', 'width: 360px; height: 90px; inset: 10px 40px 20px 30px', '', '', '',
    'normal, auto, stretch, baseline, start, self-start, flex-start, safe end, safe center, left at 30,10 360x90; last baseline, end, self-end, flex-end at 0,0 360x90; center, unsafe center at 15,0 360x90; unsafe end at 0,-10 360x90; right at 0,10 360x90'],
  ['', 'width: 500px; height: 140px; inset: 10px 40px 20px 30px', '', '', '',
    'F:normal, auto, safe end, safe center at 30,10 500x140; stretch, baseline, last baseline, start, end, center, self-start, self-end, flex-start, flex-end at 0,0 500x140; unsafe end at -140,-60 500x140; unsafe center at -55,-25 500x140; left, right at 0,10 500x140'],
  ['direction: rtl', 'width: 360px; height: 90px; inset: 10px 40px 20px 30px', '', '', '',
    'normal, auto, stretch, baseline, start, self-start, flex-start, safe end, safe center, right at 0,10 360x90; last baseline, end, self-end, flex-end at 30,0 360x90; center, unsafe center at 15,0 360x90; unsafe end at 30,-10 360x90; left at 30,10 360x90'],
  ['direction: rtl', 'width: 500px; height: 140px; inset: 10px 40px 20px 30px', '', '', '',
    'F:normal, auto, safe end, safe center at -140,10 500x140; stretch, baseline, last baseline, start, end, center, self-start, self-end, flex-start, flex-end at -100,0 500x140; unsafe end at 30,-60 500x140; unsafe center at -55,-25 500x140; left, right at -100,10 500x140'],
  ['overflow: hidden', 'width: 500px; height: 140px; inset: 10px 40px 20px 30px', '', '', '',
    'F:normal, F:stretch, F:start at 30,10 500x140; end, center at 0,0 500x140'],
  ['overflow: hidden; direction: rtl', 'width: 500px; height: 140px; inset: 10px 40px 20px 30px', '', '', '',
    'F:normal, F:stretch, F:start at -140,10 500x140; end, center at -100,0 500x140'],
  ['', 'width: 20px; height: 20px; inset: 60px 250px', '', '', '',
    'normal, stretch, start at 250,60 20x20; F:end at 230,40 20x20; F:center at 240,50 20x20'],
  ['direction: rtl', 'width: 20px; height: 20px; inset: 60px 250px', '', '', '',
    'normal, stretch, start at 130,60 20x20; F:end at 150,40 20x20; F:center at 140,50 20x20'],
  // With margins; automatic ones take what is left before anything is aligned.
  ['', 'width: 20px; height: 20px; inset: 10px 40px 20px 30px; margin: 1px 2px 3px 4px', '', '', '',
    'normal, stretch, start at 34,11 20x20; end at 338,57 20x20; center at 186,34 20x20'],
  ['', 'width: 20px; height: 20px; inset: 10px 40px 20px 30px; margin: auto', '', '', '',
    'normal, stretch, start, end, center at 185,35 20x20'],
  ['', 'width: 20px; height: 20px; inset: 10px 40px 20px 30px; margin: auto auto 0 0', '', '', '',
    'normal, stretch, start, end, center at 30,60 20x20'],
  ['', 'inset: 10px 40px 20px 30px; margin: auto 0', 'XX', '', '',
    'normal, stretch at 30,10 330x70; start at 30,40 20x10; end at 340,40 20x10; center at 185,40 20x10'],
  // With one inset it is beside that, and with none where it was met.
  ['', 'width: 20px; height: 20px; top: 10px; bottom: 20px; right: 40px', '', '', '',
    'normal, stretch, start at 340,10 20x20; end at 340,60 20x20; center at 340,35 20x20'],
  ['', 'width: 20px; height: 20px; top: 10px; bottom: 20px; left: 30px', '', '', '',
    'normal, stretch, start at 30,10 20x20; end at 30,60 20x20; center at 30,35 20x20'],
  ['', 'width: 20px; height: 20px; bottom: 20px; right: 40px; left: 30px', '', '', '',
    'normal, stretch, start at 30,60 20x20; end at 340,60 20x20; center at 185,60 20x20'],
  ['', 'width: 20px; height: 20px; top: 10px; right: 40px; left: 30px', '', '', '',
    'normal, stretch, start at 30,10 20x20; end at 340,10 20x20; center at 185,10 20x20'],
  ['', 'top: 10px; bottom: 20px; right: 40px', 'XX', '', '',
    'normal, stretch at 340,10 20x70; start at 340,10 20x10; end at 340,70 20x10; center at 340,40 20x10'],
  // Sizes of its own.
  ['', 'top: 20%; bottom: 10px; left: 0; right: 0; height: 100%; width: 50%', '', '', '',
    'F:normal at 0,20 200x100; stretch, start at 0,0 200x100; end at 200,0 200x100; center at 100,0 200x100'],
  ['', 'inset: 10px 40px 20px 30px; min-width: 60px; min-height: 30px', 'XX', '', '',
    'normal, stretch at 30,10 330x70; start at 30,10 60x30; end at 300,50 60x30; center at 165,30 60x30'],
  ['', 'inset: 10px 40px 20px 30px; max-width: 60px; max-height: 30px', 'XX', '', '',
    'normal, stretch at 30,10 60x30; start at 30,10 20x10; end at 340,70 20x10; center at 185,40 20x10'],
  ['', 'inset: 10px 40px 20px 30px; box-sizing: border-box; border: 3px solid; padding: 2px', 'XX', '', '',
    'normal, stretch at 30,10 330x70; start at 30,10 30x20; end at 330,60 30x20; center at 180,35 30x20'],
  ['', 'inset: 10px 40px 20px 30px; width: 40px; aspect-ratio: 2 / 1', 'XX', '', '',
    'normal, start at 30,10 40x20; F:stretch at 30,10 40x70; end at 320,60 40x20; center at 175,35 40x20'],
  ['', 'inset: 10px 40px 20px 30px; height: 40px; aspect-ratio: 2 / 1', 'XX', '', '',
    'normal, start at 30,10 80x40; F:stretch at 30,10 330x40; end at 280,40 80x40; center at 155,25 80x40'],
  ['', 'inset: 10px 40px 20px 30px; aspect-ratio: 2 / 1', 'XX', '', '',
    'F:normal at 30,10 330x165; F:stretch at 30,10 330x70; start at 30,10 20x10; end at 340,70 20x10; center at 185,40 20x10'],
  ['', 'inset: 10px 40px 20px 30px', '<canvas width=30 height=10>', '', '',
    'normal, start at 30,10 30x10; F:stretch at 30,10 330x70; end at 330,70 30x10; center at 180,40 30x10'],
  // In a flex and in a grid container.
  ['display: flex; padding: 5px 10px 15px 20px', 'width: 20px; height: 20px; inset: 10px 40px 20px 30px', '', '', '',
    'normal, stretch, start at 30,10 20x20; end at 370,80 20x20; center at 200,45 20x20'],
  ['display: grid; padding: 5px 10px 15px 20px', 'width: 20px; height: 20px; inset: 10px 40px 20px 30px', '', '', '',
    'normal, stretch, start at 30,10 20x20; end at 370,80 20x20; center at 200,45 20x20'],
  // Without insets a child of a grid container stands in that, or in the padding box of one that is its containing block.
  ['display: grid; padding: 5px 10px 15px 20px', 'width: 20px; height: 20px', '', '', '',
    'normal, auto, stretch, baseline, start, self-start, flex-start, left at 0,0 20x20; last baseline, end, self-end, flex-end, safe end, unsafe end at 410,100 20x20; center, safe center, unsafe center at 205,50 20x20; right at 410,0 20x20'],
  ['', 'width: 20px; height: 20px', '', '<div style="display: grid; margin: 5px 10px; padding: 3px 6px 9px 12px; width: 200px; height: 50px">', '</div>',
    'normal, auto, stretch, baseline, start, self-start, flex-start, left at 22,3 20x20; last baseline, end, self-end, flex-end, safe end, unsafe end at 202,33 20x20; center, safe center, unsafe center at 112,18 20x20; right at 202,3 20x20'],
  ['', 'width: 20px; height: 20px', '', '<div style="display: grid; margin: 5px 10px; padding: 3px 6px 9px 12px; width: 200px; "><p style="height: 30px"></p>', '</div>',
    'normal, stretch, start at 22,3 20x20; end at 202,13 20x20; center at 112,8 20x20'],
  ['', 'width: 20px; height: 20px', '', '<div style="display: grid; direction: rtl; margin: 5px 10px; padding: 3px 6px 9px 12px; width: 200px; height: 50px">', '</div>',
    'normal, stretch, start at 202,3 20x20; end at 22,33 20x20; center at 112,18 20x20'],
  // And one of a block between the sides of that, at the height that it was met at.
  ['', 'width: 20px; height: 20px', '', '<p style="height: 15px"></p>', '',
    'normal, auto, stretch, baseline, start, self-start, flex-start, left at 0,15 20x20; F:last baseline, F:end, F:self-end, F:flex-end, F:unsafe end at 380,-5 20x20; F:center, F:safe center, F:unsafe center at 190,5 20x20; F:right at 380,15 20x20'],
  ['direction: rtl; padding: 5px 10px', '', 'XX', '<p style="height: 15px"></p>', '',
    'normal, stretch, start at 390,20 20x10; F:end at 10,10 20x10; F:center at 200,15 20x10'],
  ['', 'width: 20px; height: 20px', '', '<div style="margin: 5px 10px; padding: 3px 6px 9px 12px; width: 200px; height: 50px">', '</div>',
    'normal, stretch, start at 22,3 20x20; F:end at 202,-17 20x20; F:center at 112,-7 20x20'],
  ['', 'width: 20px; height: 20px; top: 10px; bottom: 20px', '', '<p style="height: 15px"></p>', '',
    'normal, stretch, start at 0,10 20x20; F:end at 380,60 20x20; F:center at 190,35 20x20'],
  ['', 'width: 20px; height: 20px; left: 30px; right: 40px', '', '<p style="height: 15px"></p>', '',
    'normal, stretch, start at 30,15 20x20; F:end at 340,-5 20x20; F:center at 185,5 20x20'],
  ['direction: rtl', 'width: 20px; height: 20px', '', '', '',
    'normal, stretch, start, self-start at 380,0 20x20; F:end, F:self-end at 0,-20 20x20; F:center at 190,-10 20x20'],
  // One on a line is at its place there, and one with nothing beside it is not aligned.
  ['', 'display: inline; width: 20px; height: 20px', '', 'XXX ', ' YYYY',
    'normal, stretch, start at 40,0 20x20; F:end at 20,-10 20x20; F:center at 30,-5 20x20'],
  ['', 'display: inline; width: 20px; height: 20px', '', 'XXX<br>', '',
    'normal, stretch, start at 0,10 20x20; F:end at -20,-10 20x20; F:center at -10,0 20x20'],
  ['', 'display: inline; width: 20px; height: 20px', '', '<div>', '</div>',
    'normal, stretch, start, end, center at 0,0 20x20'],
  ['', 'display: inline; width: 20px; height: 20px', '', '<p style="height: 15px"></p>', '',
    'normal, stretch, start, end, center at 0,15 20x20'],
  ['direction: rtl', 'display: inline; width: 20px; height: 20px', '', '', '',
    'normal, stretch, start, end, center at 380,0 20x20'],
  // A block that is met on a line is under it, and in Chrome its rectangle is no wider there than that of the others.
  ['', 'width: 20px; height: 20px', '', 'XXX ', ' YYYY',
    'normal, stretch, start at 0,10 20x20; F:end at -20,0 20x20; F:center at -10,5 20x20; F:right at -20,10 20x20'],
  ['', 'width: 20px; height: 20px', '', 'XXX<br>', '',
    'normal, stretch, start at 0,10 20x20; F:end at -20,-10 20x20; F:center at -10,0 20x20'],
  ['', 'width: 20px; height: 20px', '', '<b></b>', '',
    'normal, stretch, start at 0,0 20x20; F:end at -20,-20 20x20; F:center at -10,-10 20x20'],
  ['direction: rtl', 'width: 20px; height: 20px', '', 'XXX ', '',
    'normal, stretch, start at 380,10 20x20; F:end at 400,0 20x20; F:center at 390,5 20x20'],
];
// Without insets and with `auto`, by the container's `justify-items` and `align-items`: its style, what is before the box, and where that is.
globalThis.itemsRows = [
  ['', '<p style="height: 15px"></p>',
    'normal, stretch, baseline, start, self-start, flex-start, left at 0,15 20x20; F:last baseline, F:end, F:self-end, F:flex-end, F:safe end, F:unsafe end, F:right, F:legacy right at 380,15 20x20; F:center, F:safe center, F:unsafe center, F:legacy center at 190,15 20x20'],
  ['display: grid', '',
    'normal, stretch, baseline, start, self-start, flex-start, left at 0,0 20x20; last baseline, end, self-end, flex-end, safe end, unsafe end at 380,80 20x20; center, safe center, unsafe center at 190,40 20x20; right, legacy right at 380,0 20x20; legacy center at 190,0 20x20'],
  ['', 'XXX',
    'normal, stretch, baseline, last baseline, start, end, center, self-start, self-end, flex-start, flex-end, safe end, unsafe end, safe center, unsafe center, left, right, legacy center, legacy right at 0,10 20x20'],
  ['', 'XXX<br>',
    'normal, stretch, start, end, center, right, legacy right at 0,10 20x20'],
  ['', '<b></b>',
    'normal, stretch, start, end, center, right, legacy right at 0,0 20x20'],
];
globalThis.aligned = () => {
  const off = [], host = document.createElement('div'), margins = document.createElement('style'); host.style.cssText = 'position: absolute; left: 500px; top: 150px; font: 10px/1 Ahem';
  margins.textContent = 'p, canvas { margin: 0 }'; document.body.append(margins, host);
  const place = (around, style, inner, before, after) => {
    const canvas = inner.startsWith('<canvas'), name = canvas ? 'canvas width=30 height=10' : 'div';
    host.innerHTML = `<div style="position: relative; width: 400px; height: 100px; ${around}">${before}<${name} id=aligned style="position: absolute; ${style}">${canvas ? '</canvas>' : inner + '</div>'}${after}</div>`;
    const c = host.firstChild.getBoundingClientRect(), b = document.getElementById('aligned').getBoundingClientRect(), r = (n) => Math.round(n * 10) / 10;
    return `${r(b.left - c.left)},${r(b.top - c.top)} ${r(b.width)}x${r(b.height)}`;
  };
  const each = (places, of) => {
    for (const group of places.split('; ')) for (const [values, expected] = group.split(' at '), list = values.split(', '); list.length;) {
      const value = list.shift().replace('F:', ''), found = of(value); if (found[1] !== expected) off.push(`${found[0]} ${value}: ${found[1]} for ${expected}`);
    }
  };
  for (const [around, style, inner, before, after, places] of alignedRows)
    each(places, (value) => [`{${around}} {${style}} ${before}${inner}`, place(around, `${style}; justify-self: ${value}` + (value === 'left' || value === 'right' ? '' : `; align-self: ${value}`), inner, before, after)]);
  for (const [around, before, places] of itemsRows)
    each(places, (value) => [`{${around}} items ${before}`, place(`${around}; justify-items: ${value}` + (/legacy|left|right/.test(value) ? '' : `; align-items: ${value}`), 'width: 20px; height: 20px', '', before, '')]);
  margins.remove(); host.remove(); return off.length ? off.join('\n') : 'ok';
};
