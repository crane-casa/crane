// Boxes that are held to so many lines (CSS Overflow 4 5): a row is a content, the style of the box that it is in, and what is asked of that: how high it
// is and how far what is in it goes ("20 of 40"), from where and how high each box with an id is, and what is found at 5, 15, 25, 35 and 45 px below its
// top ("after" is the box behind it, "-" is neither). (tests/html/sel667_line_clamp_test.zig, which a browser runs as it stands, with WPT's Ahem.)
//
// Chrome 160 and Firefox 162 have all of these but for the rows with a sign, where they are not one, or not what CSS Overflow 4 5.3.1 says:
//   C: Chrome does otherwise. The last margin above the cut counts for nothing there, and what is cut off is painted and hit where the box does not
//      clip it: Chrome lays the lines out and leaves it to `overflow: hidden` to hide them.
//   F: Firefox does otherwise. A block with no line in it is not cut off there, and of one with a line all is found but that; a float makes the box as
//      high as itself.
const HOLDS = 'display: -webkit-box; -webkit-box-orient: vertical; -webkit-line-clamp: 2; ';
globalThis.clampRows = [
  ['', 'AAAA BBBB CCCC DDDD', HOLDS + 'overflow: hidden', '20 of 40; ; box box after - -'],
  ['C', 'AAAA BBBB CCCC DDDD', HOLDS, '20 of 40; ; box box after - -'],
  ['', 'AAAA', HOLDS, '10 of 10; ; box after - - -'],
  ['', 'AAAA BBBB', HOLDS, '20 of 20; ; box box after - -'],
  ['', 'AAAA BBBB<br><!-- c --> ', HOLDS, '20 of 20; ; box box after - -'],
  ['', 'AAAA BBBB CCCC DDDD', HOLDS + '-webkit-line-clamp: 9', '40 of 40; ; box box box box after'],
  ['C', 'AAAA BBBB CCCC DDDD', HOLDS + '-webkit-line-clamp: 1', '10 of 40; ; box after - - -'],
  // It is one that says so, stands its boxes one below the other, and is a `-webkit-box`.
  ['', 'AAAA BBBB CCCC DDDD', 'display: -webkit-box; -webkit-line-clamp: 2', '40 of 40; ; box box box box after'],
  ['', 'AAAA BBBB CCCC DDDD', 'display: block; -webkit-box-orient: vertical; -webkit-line-clamp: 2', '40 of 40; ; box box box box after'],
  ['', 'AAAA BBBB CCCC DDDD', 'display: flow-root; -webkit-box-orient: vertical; -webkit-line-clamp: 2', '40 of 40; ; box box box box after'],
  ['', 'AAAA BBBB CCCC DDDD', 'display: flex; -webkit-box-orient: vertical; -webkit-line-clamp: 2', '40 of 40; ; box box box box after'],
  ['', 'AAAA BBBB CCCC DDDD', 'max-lines: 2', '40 of 40; ; box box box box after'],
  // Its own height, and its edges.
  ['', 'AAAA BBBB CCCC DDDD', HOLDS + 'height: 100px', '100 of 100; ; box box box box box'],
  ['', 'AAAA BBBB CCCC DDDD', HOLDS + 'min-height: 30px', '30 of 40; ; box box box after -'],
  ['C', 'AAAA BBBB CCCC DDDD', HOLDS + 'max-height: 15px', '15 of 40; ; box after - - -'],
  ['', 'AAAA BBBB CCCC DDDD', HOLDS + 'padding: 5px 0 7px; border: 2px solid', '36 of 45; ; box box box box after'],
  ['', 'AAAA BBBB CCCC DDDD', HOLDS + 'overflow: auto; scrollbar-width: none; height: 15px', '15 of 40; ; box after - - -'],
  ['', 'AAAA BBBBBB CCCCCCCC', HOLDS + 'width: max-content; max-width: 60px; overflow: hidden', '20 of 30; ; box box after - -'],
  // The lines of the blocks in it are counted together, and each is as high as what it still shows. Those that come after are where they would be, and
  // no part of it.
  ['', '<p id=b>AAAA</p><p id=c>BBBB CCCC</p>', HOLDS, '20 of 30; b 0+10 c 10+10; b c after - -'],
  ['', '<p id=b>AAAA BBBB</p><p id=c>CCCC</p>', HOLDS, '20 of 30; b 0+20 c 20+10; b b after - -'],
  ['', '<p id=b>AAAA</p><p id=c>BBBB</p><p id=d>CCCC</p>', HOLDS, '20 of 30; b 0+10 c 10+10 d 20+10; b c after - -'],
  ['', '<div id=b><div id=c><p id=d>AAAA</p></div>BBBB CCCC</div><p id=e>DDDD</p>', HOLDS, '20 of 30; b 0+20 c 0+10 d 0+10 e 20+10; d b after - -'],
  ['C', '<div id=b style="padding: 3px 0"><div id=c style="padding: 5px 0">AAAA BBBB CCCC</div><div id=d>DDDD</div></div><div id=e>EEEE</div>', HOLDS, '36 of 46; b 0+36 c 3+30 d 33+10 e 36+10; c c c b after'],
  ['CF', '<p id=b style="padding: 5px 0">AAAA BBBB</p><p id=c style="padding: 5px 0">CCCC</p>', HOLDS, '30 of 50; b 0+30 c 30+20; b b b after -'],
  ['', '<p id=b style="height: 50px">AAAA BBBB CCCC</p><p id=c>DDDD</p>', HOLDS, '50 of 60; b 0+50 c 50+10; b b b b b'],
  ['', '<p id=b style="min-height: 50px">AAAA BBBB CCCC</p><p id=c>DDDD</p>', HOLDS, '50 of 60; b 0+50 c 50+10; b b b b b'],
  ['C', '<p id=b style="max-height: 15px">AAAA BBBB CCCC</p><p id=c>DDDD</p>', HOLDS, '15 of 30; b 0+15 c 15+10; b after - - -'],
  ['', '<ul style="margin: 0; padding: 0; list-style: none"><li id=b>AAAA</li><li id=c>BBBB CCCC</li><li id=d>DDDD</li></ul>', HOLDS, '20 of 30; b 0+10 c 10+10 d 20+10; b c after - -'],
  ['', '<span id=b>AAAA<div id=c>BBBB CCCC</div>DDDD</span>', HOLDS, '20 of 30; b 0+30 c 10+10; b c after - -'],
  ['', '<b id=b>AAAA BBBB CCCC</b>', HOLDS + 'overflow: hidden', '20 of 30; b 0+30; b b after - -'],
  // The margins that end what is left of it are in it, as those of its last box.
  ['C', '<p id=b style="margin: 5px 0">AAAA</p><p id=c style="margin: 7px 0">BBBB CCCC</p><p id=d style="margin: 11px 0">DDDD</p>', HOLDS, '39 of 64; b 5+10 c 22+10 d 43+10; b box c box after'],
  ['C', '<p id=b style="margin: 5px 0">AAAA</p><p id=c style="margin: 7px 0">BBBB CCCC</p>', HOLDS, '39 of 42; b 5+10 c 22+10; b box c box after'],
  ['C', '<p id=b style="margin: 5px 0">AAAA</p><p id=c style="margin: 7px 0 13px; padding-bottom: 3px">BBBB CCCC</p>', HOLDS + 'padding-bottom: 2px', '50 of 50; b 5+10 c 22+13; b box c box box'],
  ['CF', '<div id=b><p id=c style="margin: 5px 0 9px">AAAA BBBB</p><p id=d>CCCC</p></div><p id=e>DDDD</p>', HOLDS, '34 of 44; b 5+20 c 5+20 d 34+10 e 34+10; c c box after -'],
  ['C', '<p id=b style="margin-bottom: -5px">AAAA BBBB</p><p id=c>CCCC</p>', HOLDS, '15 of 25; b 0+20 c 15+10; b after - - -'],
  ['C', '<p id=b>AAAA BBBB</p><p id=c style="margin-top: -5px">CCCC</p>', HOLDS, '20 of 25; b 0+20 c 15+10; b b after - -'],
  // A block with no line in it is cut off too, for it comes after the last line; one before that is not.
  ['F', 'AAAA BBBB<div id=b style="height: 5px"></div>', HOLDS, '20 of 25; b 20+5; box box after - -'],
  ['F', '<p id=b>AAAA BBBB</p><hr id=c style="margin: 0; border: 0; height: 3px">', HOLDS, '20 of 23; b 0+20 c 20+3; b b after - -'],
  ['', 'AAAA<div id=b style="height: 5px"></div>BBBB CCCC', HOLDS, '25 of 35; b 10+5; box box after - -'],
  ['', '<div id=b style="height: 5px"></div><div id=c style="height: 6px"></div><div id=d style="height: 7px"></div>', HOLDS, '18 of 18; b 0+5 c 5+6 d 11+7; c d after - -'],
  // The lines of a formatting context in it are its own.
  ['', '<u id=b style="display: inline-block; width: 40px">AAAA BBBB</u><br>CCCC DDDD', HOLDS, '30 of 40; b 0+20; b b box after -'],
  ['', '<div id=b style="overflow: hidden">AAAA BBBB CCCC</div><p id=c>DDDD EEEE FFFF</p>', HOLDS, '50 of 60; b 0+30 c 30+20; b b b c c'],
  ['', '<div id=b style="display: flex"><p id=c>AAAA BBBB CCCC</p></div><p id=d>DDDD EEEE FFFF</p>', HOLDS, '50 of 60; b 0+30 c 0+30 d 30+20; c c c d d'],
  ['', '<table id=b style="border-spacing: 0"><tr><td id=c style="padding: 0">AAAA BBBB CCCC</td></tr></table><p id=d>DDDD EEEE FFFF</p>', HOLDS, '50 of 60; b 0+30 c 0+30 d 30+20; c c c d d'],
  ['', '<div id=b style="' + HOLDS + '">AAAA BBBB CCCC</div><p id=c>DDDD EEEE FFFF</p>', HOLDS, '40 of 50; b 0+20 c 20+20; b b c c after'],
  // A float makes it no higher (WPT css-overflow/line-clamp/line-clamp-with-floats-015 to 017), and one after the cut is cut off.
  ['', '<i id=b style="float: left; width: 10px; height: 60px"></i>AAA BBB CCC DDD', HOLDS + 'overflow: hidden', '20 of 60; b 0+60; b b after - -'],
  ['F', '<i id=b style="float: left; width: 10px; height: 60px"></i>AAA BBB', HOLDS + 'overflow: hidden', '20 of 60; b 0+60; b b after - -'],
  ['C', '<p id=c>AAAA BBBB CCCC</p><i id=b style="float: left; width: 10px; height: 60px"></i>', HOLDS, '20 of 80; c 0+20 b 20+60; c c after - -'],
  ['', '<i id=b style="float: left; width: 10px; height: 60px"></i>AAA<br clear=all>BBBB CCCC', HOLDS, '70 of 80; b 0+60; b b b b b'],
  // An absolutely positioned box is seen, wherever it was met, but in one that is cut off.
  ['', 'AAAA BBBB CCCC<i id=b style="position: absolute; left: 0; bottom: 0; width: 10px; height: 15px"></i>', HOLDS + 'position: relative; overflow: hidden', '20 of 30; b 5+15; b b after - -'],
  ['CF', '<p id=c>AAAA BBBB</p><p id=d style="position: relative">CCCC<i id=b style="position: absolute; left: 0; top: 0; width: 10px; height: 60px"></i></p>', HOLDS, '20 of 80; c 0+20 d 20+10 b 20+60; c c after - -'],
  // Lines that a style keeps, and higher ones.
  ['', 'AAAA\nBBBB\nCCCC\n', HOLDS + 'white-space: pre', '20 of 30; ; box box after - -'],
  ['C', '\n\n\nAAAA', HOLDS + 'white-space: pre', '20 of 40; ; box box after - -'],
  ['', 'AAAA <u id=b style="display: inline-block; vertical-align: top; height: 20px; width: 40px"></u> CCCC', HOLDS, '30 of 40; b 10+20; box b b after -'],
  ['', '<p id=b style="height: 5px">AAAA BBBB</p><p id=c>CCCC</p>', HOLDS + 'overflow: hidden', '5 of 20; b 0+5 c 5+10; after - - - -'],
  // As an inline box, a float and a positioned one.
  ['', 'AAAA BBBB CCCC DDDD', HOLDS + 'display: -webkit-inline-box; vertical-align: top; overflow: hidden', '20 of 40; ; box box after - -'],
  ['', 'AAAA BBBB CCCC DDDD', HOLDS + 'position: absolute; overflow: hidden', '20 of 40; ; box box - - -'],
];
// `line-clamp` without the prefix, which neither of the two has yet: it is there for every block container, and with `-webkit-legacy` as above.
globalThis.lineClampRows = [
  ['', 'AAAA BBBB CCCC DDDD', 'line-clamp: 2', '20 of 40; ; box box after - -'],
  ['', '<p id=b style="margin: 5px 0">AAAA</p><p id=c style="margin: 7px 0">BBBB CCCC</p>', 'line-clamp: 2', '39 of 42; b 5+10 c 22+10; b box c box after'],
  ['', '<i id=b style="float: left; width: 10px; height: 60px"></i>AAA', 'line-clamp: 2; overflow: hidden', '10 of 60; b 0+60; b after - - -'],
  ['', 'AAAA BBBB CCCC DDDD', 'max-lines: 3; continue: collapse', '30 of 40; ; box box box after -'],
  ['', 'AAAA BBBB CCCC DDDD', 'line-clamp: 2 -webkit-legacy', '40 of 40; ; box box box box after'],
  ['', 'AAAA BBBB CCCC DDDD', 'line-clamp: "x"', '40 of 40; ; box box box box after'],
  ['', 'AAAA BBBB CCCC DDDD', 'display: inline-block; vertical-align: top; line-clamp: 2', '20 of 40; ; box box after - -'],
  ['', 'AAAA BBBB CCCC DDDD', 'display: flex; line-clamp: 2', '40 of 40; ; box box box box after'],
  ['', 'AAAA BBBB CCCC DDDD', 'display: -webkit-box; line-clamp: 2', '40 of 40; ; box box box box after'],
  ['', 'AAAA BBBB CCCC DDDD', 'display: -webkit-box; -webkit-box-orient: vertical; line-clamp: 2', '20 of 40; ; box box after - -'],
];
globalThis.clamped = (rows = clampRows) => {
  const off = [], host = document.createElement('div'); host.style.cssText = 'position: absolute; left: 100px; top: 50px; width: 40px; font: 10px/1 Ahem';
  const style = document.createElement('style'); style.textContent = 'p { margin: 0 }'; document.body.prepend(host); document.body.prepend(style);
  for (const [, content, css, expected] of rows) {
    host.innerHTML = '<div id=box></div><div id=after>ZZZZ</div>'; const box = host.firstChild; box.style.cssText = 'width: 40px; ' + css; box.innerHTML = content;
    const o = box.getBoundingClientRect(), round = Math.round, places = [...box.querySelectorAll('[id]')].map((e) => { const r = e.getBoundingClientRect(); return `${e.id} ${round(r.top - o.top)}+${round(r.height)}`; });
    const hits = [5, 15, 25, 35, 45].map((y) => { const e = document.elementFromPoint(o.left + 5, o.top + y); return host.contains(e) && e !== host ? e.id || e.localName : '-'; });
    const found = `${round(o.height)} of ${box.scrollHeight}; ${places.join(' ')}; ${hits.join(' ')}`;
    if (found !== expected) off.push(`${css} ${content}: ${found} for ${expected}`);
  }
  host.remove(); style.remove(); return off.length ? off.join('\n') : 'ok';
};
