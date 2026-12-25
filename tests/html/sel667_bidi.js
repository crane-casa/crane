// Lines whose letters run both ways (UAX #9; CSS Writing Modes 4 2.4): a row is a content, the style of a box that it is in, 200 px wide where that does not
// say another width, and where its parts are: each box with an id by its rectangles, "30+20" for one of 20 px that begins 30 px from the left ("/1": on the
// second line), and behind the semicolon the letters of each text, "ab10" for an a at 10 px and a b after it, "\u05D0\u05D110-" for an \u05D0 that has the \u05D1 at its
// left, which is at 10. (tests/html/sel667_bidi_test.zig. In a browser with WPT's Ahem that has squares for the letters of Hebrew and Arabic too.)
//
// Chrome 160 and Firefox 162 have all of these but for the rows with a sign:
//   C: Chrome has an inline box without a border as its texts, one rectangle each, and a positioned box in an inline one breaks that; it places the box
//      by the direction of the letters around it, where CSS 2 10.3.7 has that of the block. What comes before a block in an inline box runs from the left
//      there, in a right-to-left block, and the hyphen that a line ends with is none of the text.
//   F: Firefox ends a box wherever a level ends, whether something else comes there or not (CSS Writing Modes 4 2.4.5.1 has it whole), and has an empty
//      one at the end of the letters before it that is farther from what comes next.
//   B: both have a part of no width for the line break beside the letters before it (2.4.5.1 has the box whole).
globalThis.bidiRows = [
  // What stands on a line of a right-to-left block begins at its right: what comes next is to the left of it. A run of Latin letters among that runs on.
  ['', '<canvas id=a width=30 height=10></canvas><canvas id=b width=50 height=10></canvas>', 'direction: rtl', 'a 170+30 b 120+50; '],
  ['', '<u id=a style="width: 30px"></u> <u id=b style="width: 50px"></u>', 'direction: rtl', 'a 170+30 b 110+50; 160'],
  ['', 'AA <u id=a style="width: 30px"></u>', 'direction: rtl', 'a 140+30; AA180  170'],
  ['', '<span id=a>אב</span> <span id=b>גדה</span>', 'direction: rtl', 'a 180+20 b 140+30; אב180-, 170, גדה140-'],
  ['', '<span id=a>aa</span> <span id=b>bbb</span>', 'direction: rtl', 'a 140+20 b 170+30; aa140, 160, bbb170'],
  ['', '<button id=a style="width: 30px; height: 10px; border: 0; padding: 0"></button><button id=b style="width: 50px; height: 10px; border: 0; padding: 0"></button>', 'direction: rtl', 'a 170+30 b 120+50; '],
  // And a run of right-to-left letters in a left-to-right block runs back: with the spaces in it, and what is no letter.
  ['', '<span id=a>אב</span> <span id=b>גדה</span>', '', 'a 40+20 b 0+30; אב40-, 30, גדה0-'],
  ['', 'אב cd ג 12 34 e', '', '; אב0-  cd 20 ג 110- 1290  80 3460  e130'],
  ['', 'אב cd ג 12 34 e', 'direction: rtl', '; אב 170- cd150  ג 120- 12100  90 3470  e50-'],
  ['', 'بب 12-34 a 5', 'direction: rtl', '; بب 170- 12150 -140 34120  110 a 580'],
  ['', 'a (אב) ג [b]', 'direction: rtl', '; a (אב) ג [b]80-'],
  ['', '<span id=a>aa</span><span id=b>!</span>', 'direction: rtl', 'a 180+20 b 170+10; aa180, !170'],
  ['', '<span id=a>(</span><span id=b>aa</span><span id=c>)</span>', 'direction: rtl', 'a 190+10 b 170+20 c 160+10; (190, aa170, )160'],
  ['', '<i id=a>אא</i> <u id=b style="width: 20px"></u> <i id=c>בב</i>', '', 'a 60+20 b 30+20 c 0+20; אא60-, 50, 20, בב0-'],
  ['', '<u id=b style="width: 20px"></u><i id=c>בב</i>', '', 'b 0+20 c 20+20; בב20-'],
  // `unicode-bidi`, by itself and as HTML has it.
  ['', 'aa <bdo id=a dir=rtl>bcd</bdo> ee', '', 'a 30+30; aa 0, bcd30-, ee60'],
  ['', 'aa <bdo id=a dir=ltr>אבג</bdo> ee', 'direction: rtl', 'a 140+30; aa 110, אבג140, ee170'],
  ['', '<bdi id=a>א</bdi>: <span id=b>12</span>', '', 'a 0+10 b 30+20; א0, : 10, 1230'],
  // An isolate is one thing beside what is around it, whatever that runs like: two of them, and one beside letters or a number.
  ['', '<bdi id=a>ab</bdi><bdi id=b>cd</bdi>', 'direction: rtl', 'a 180+20 b 160+20; ab180, cd160'],
  ['', '<bdi id=a>ab</bdi><span id=b>cd</span>', 'direction: rtl', 'a 180+20 b 160+20; ab180, cd160'],
  ['', '<span id=a>12</span><i id=b dir=ltr>אב</i><span id=c>34</span>', 'direction: rtl', 'a 180+20 b 160+20 c 140+20; 12180, אב160-, 34140'],
  ['', '<bdi id=a>אב</bdi><span id=b>גד</span>', '', 'a 0+20 b 20+20; אב0-, גד20-'],
  ['', '<bdi id=a>אב</bdi> <bdi id=b>גד</bdi>', '', 'a 0+20 b 30+20; אב0-, 20, גד30-'],
  ['F', '<i id=a style="unicode-bidi: isolate-override; direction: ltr">אב</i><i id=b style="unicode-bidi: plaintext">12 </i>', 'direction: rtl', 'a 180+20 b 160+20; אב180, 12160'],
  ['', '<i id=a style="unicode-bidi: embed; direction: ltr">ab</i><i id=b style="unicode-bidi: embed; direction: ltr">cd</i>', 'direction: rtl', 'a 160+20 b 180+20; ab160, cd180'],
  ['B', '<i dir=ltr id=a>ab<br>cd</i><bdi id=b>ef</bdi>', 'direction: rtl', 'a 180+20&180+20/1 b 160+20/1; ab180, cd180/1, ef160/1'],
  ['', '<bdi id=a></bdi><span id=b>ab</span><bdi id=c></bdi>12', 'direction: rtl', 'a 200+0 b 160+20 c 180+0; ab160, 12180'],
  ['', '<span id=a>א</span>: <span id=b>12</span>', '', 'a 40+10 b 0+20; א40, : 20-, 120'],
  ['C', 'aa <span id=a dir=auto>א <i id=b>!</i></span> cc', '', 'a 30+30 b 30+10; aa 0, א 40-, !30, cc60'],
  ['', 'a <span style="unicode-bidi: embed; direction: rtl">b ג d</span> e', '', '; a 0, b ג d20-, e70'],
  ['', '<span id=a>aa</span> <u id=b style="width: 20px"></u> bb', 'direction: rtl; unicode-bidi: bidi-override', 'a 180+20 b 150+20; aa180-, 170, bb120-'],
  ['', '<i id=a>אא</i> <canvas id=b width=20 height=10 style="unicode-bidi: embed; direction: ltr"></canvas> <i id=c>בב</i>', '', 'a 60+20 b 30+20 c 0+20; אא60-, 50, 20, בב0-'],
  // The first letter of each paragraph says which way it runs.
  ['', 'אב <u id=b style="width: 20px"></u>', 'unicode-bidi: plaintext', 'b 150+20; אב 170-'],
  ['', '<span id=a>aa</span> <u id=b style="width: 20px"></u>', 'direction: rtl; unicode-bidi: plaintext', 'a 0+20 b 30+20; aa0, 20'],
  ['', 'ab !\nאב !', 'white-space: pre; unicode-bidi: plaintext', '; ab !0 אב !160-/1'],
  // Controls in the text do the same.
  ['', 'a \u202bb א c\u202c d', '', '; a 0 b א c20-  d70'],
  ['', 'a \u2067b א c', '', '; a 0 b א c20-'],
  ['', '\u200f<span id=a>12</span>-<span id=b>34</span>', '', 'a 0+20 b 30+20; 120, -20, 3430'],
  // A box is in two pieces where something else stands between them, and only there. What it has at its start is at the side where its own direction
  // begins, on the first line, and what it has at its end on the last.
  ['', '<span id=s style="padding: 0 7px 0 3px">aa <i id=a>בב</i></span> <i id=b>גגג</i> dd', '', 's 0+33&73+27 a 73+20 b 33+30; aa 3, בב73-, 63, גגג33-, dd100'],
  ['', '<span id=s style="margin: 0 7px 0 3px; border: solid; border-width: 0 2px 0 1px">aa בב</span> גגג dd', '', 's 3+31&74+22; aa 4 בב74-, גגג34-  dd103'],
  ['', '<span id=s style="border: solid; border-width: 0 1px">אא bb</span> ccc דד', 'direction: rtl', 's 108+21&169+31; אא 169- bb109, ccc129  דד78-'],
  ['F', '<span id=s style="border: solid; border-width: 0 1px">אא bb בב</span>', '', 's 0+82; אא1-  bb 21 בב61-'],
  ['', '<span id=s style="border: solid; border-width: 0 1px">aa <span id=t style="border: solid; border-width: 0 2px">bb בב</span></span> גגג dd', '', 's 0+63&103+23 t 31+32&103+22; aa 1, bb 33 בב103-, גגג63-  dd126'],
  ['F', '<span id=a style="padding: 0 1px 0 2px">a<span id=b style="padding: 0 4px 0 8px">b<span id=c style="padding: 0 5px 0 3px">גד</span></span>e</span>', 'direction: rtl', 'a 127+73 b 139+36&185+14 c 147+28; a175, b185, גד150-, e129'],
  ['', 'aa <span id=s style="direction: rtl; padding: 0 7px 0 3px">bb</span> cc', '', 's 30+30; aa 0, bb33, cc60'],
  ['', 'aa <span id=s style="direction: rtl; padding: 0 7px 0 3px">bb cc dd ee</span> ff', 'width: 80px', 's 30+27&0+50/1&0+23/2; aa 0, bb30 cc dd0/1 ee3/2, ff23/2'],
  ['', 'aa <span id=s dir=rtl style="padding: 0 7px 0 3px">bb cc dd ee</span> ff', 'width: 80px', 's 30+27&0+50/1&0+23/2; aa 0, bb30 cc dd0/1 ee3/2, ff23/2'],
  ['', 'aa <span id=s dir=ltr style="padding: 0 7px 0 3px">bb cc dd ee</span> ff', 'direction: rtl; width: 80px', 's 57+23&30+50/1&23+27/2; aa 27, bb60 cc dd30/1 ee23/2, ff50/2'],
  ['', 'aa <span id=s style="padding: 0 7px 0 3px">bb cc dd ee</span> ff', 'direction: rtl; width: 80px', 's 53+27&30+50/1&27+23/2; aa 23, bb53 cc dd30/1 ee30/2, ff50/2'],
  ['F', 'aa<span id=a></span><u id=b style="width: 20px"></u><span id=c></span>', 'direction: rtl', 'a 180+0 b 160+20 c 160+0; aa180'],
  ['', 'aa<span id=a style="padding: 0 5px 0 3px"></span><u id=b style="width: 20px"></u>', 'direction: rtl', 'a 172+8 b 152+20; aa180'],
  // Each line by itself, once it is broken.
  ['', '<span id=a>aa</span> <span id=b>bb</span> <u id=c style="width: 20px"></u> <u id=d style="width: 10px"></u>', 'direction: rtl; width: 80px', 'a 30+20 b 60+20 c 0+20 d 70+10/1; aa30, 50, bb60, 20'],
  ['', '<span id=a>אב גד הו זח</span>', 'direction: rtl; width: 60px', 'a 10+50&10+50/1; אב גד10- הו זח10-/1'],
  ['', '<span id=a>אב גד הו זח</span>', 'width: 60px', 'a 0+50&0+50/1; אב גד0- הו זח0-/1'],
  ['', '<u id=a style="width: 30px"></u><u id=b style="width: 20px"></u><br id=r><u id=c style="width: 30px"></u><u id=d style="width: 20px"></u>', 'direction: rtl', 'a 170+30 b 150+20 r 150+0 c 170+30/1 d 150+20/1; '],
  ['F', '<span id=s dir=rtl style="border: solid; border-width: 0 1px">אא<br>bb ב</span> cc', '', 's 0+21&0+41/1; אא0-, bb21/1  ב1-/1, cc41/1'],
  ['B', '<bdo id=s dir=rtl>ab<br>cd</bdo> ef', '', 's 0+20&0+20/1; ab0-, cd0-/1, ef20/1'],
  ['', 'אבגדהוזח', 'direction: rtl; width: 30px; overflow-wrap: anywhere', '; אבג0- דהו0-/1 זח10-/2'],
  ['C', 'אאאא\u00adבבב', 'direction: rtl; width: 60px', '; אאאא\u00AD10- בבב30-/1'],
  ['CF', '<span id=a>aa <u id=b style="width: 20px"></u><div id=c>cc <u id=d style="width: 30px"></u></div>bb <u id=e style="width: 10px"></u></span>', 'direction: rtl', 'a 150+50&0+200/1&160+40/2 b 150+20 c 0+200/1 d 140+30/1 e 160+10/2; aa180  170, cc180/1  170/1, bb180/2  170/2'],
  // Spaces that are kept at the end of a line are at the end of its paragraph, and so are tabs.
  ['', '<span id=a>aa</span>  <span id=b>bb</span>   ', 'direction: rtl; white-space: pre-wrap', 'a 140+20 b 180+20; aa140, 160, bb180, 110-'],
  // `text-align` and an indent, by the direction of the block, and what is too long for it.
  ['', '<span id=a>aa</span> <u id=b style="width: 20px"></u>', 'direction: rtl; text-indent: 30px', 'a 150+20 b 120+20; aa150, 140'],
  ['', '<span id=a>aa</span> <u id=b style="width: 20px"></u>', 'direction: rtl; text-align: center', 'a 105+20 b 75+20; aa105, 95'],
  ['', '<span id=a>aa</span> <u id=b style="width: 20px"></u>', 'direction: rtl; text-align: end', 'a 30+20 b 0+20; aa30, 20'],
  ['', '<span id=a>אא</span> <u id=b style="width: 20px"></u>', 'text-align: right', 'a 150+20 b 180+20; אא150-, 170'],
  ['', '<u id=a style="width: 150px"></u><u id=b style="width: 100px"></u>', 'direction: rtl; white-space: nowrap', 'a 50+150 b -50+100; '],
  // A positioned box is where it was met on the line, a float at its side, and a relatively positioned one beside its own place.
  ['', 'aa <b id=a style="position: absolute; width: 10px; height: 10px"></b><u id=b style="width: 20px"></u>', 'direction: rtl', 'a 160+10 b 150+20; aa180  170'],
  ['', 'aa <u id=b style="width: 20px"></u><b id=a style="position: absolute; width: 10px; height: 10px"></b>', 'direction: rtl', 'b 150+20 a 140+10; aa180  170'],
  ['C', '<i id=c>אא<b id=a style="position: absolute; width: 10px; height: 10px"></b>בבב</i>', '', 'c 0+50 a 30+10; אא30-, בבב0-'],
  ['', '<b id=a style="float: left; width: 10px; height: 10px"></b>aa <u id=b style="width: 20px"></u>', 'direction: rtl', 'a 0+10 b 150+20; aa180  170'],
  ['', '<span id=a style="position: relative; left: 5px">aa</span> <u id=b style="width: 20px"></u>', 'direction: rtl', 'a 185+20 b 150+20; aa185, 170'],
];
globalThis.turned = (rows = bidiRows, say) => {
  const off = [], host = document.createElement('div'); host.style.cssText = 'position: absolute; left: 100px; top: 50px; font: 10px/1 Ahem';
  const style = document.createElement('style'); style.textContent = 'u { display: inline-block; height: 10px; vertical-align: top } i { font-style: normal } canvas, button { vertical-align: top }'; document.body.prepend(host); document.body.prepend(style);
  for (const [, content, css, expected] of rows) {
    host.innerHTML = '<div></div>'; const box = host.firstChild; box.style.cssText = 'width: 200px; ' + css; box.innerHTML = content;
    const o = box.getBoundingClientRect(), round = (n) => Math.round(n) + 0, line = (r) => { const y = round((r.top - o.top) / 10); return y ? `/${y}` : ''; };
    const place = (r) => `${round(r.left - o.left)}+${round(r.width)}${line(r)}`, byPlace = (a, b) => round(a.top / 5) - round(b.top / 5) || a.left - b.left;
    const boxes = [...box.querySelectorAll('[id]')].map((e) => `${e.id} ${[...e.getClientRects()].sort(byPlace).map(place).join('&')}`);
    // The letters of a text, each from where: `ab10` for an a at 10 and a b at 20, `אב10-` for an א at 20 and a ב at 10.
    const walker = document.createTreeWalker(box, NodeFilter.SHOW_TEXT), texts = [];
    while (walker.nextNode()) {
      const text = walker.currentNode, letters = [];
      for (let i = 0; i < text.length; i++) { const range = document.createRange(); range.setStart(text, i); range.setEnd(text, i + 1); const r = [...range.getClientRects()].find((x) => x.width > 0.5); if (r) letters.push([text.data[i] === '\t' ? '~' : text.data[i], round(r.left - o.left), line(r), round(r.width)]); }
      let said = '';
      for (let i = 0; i < letters.length;) {
        const [, x, y, w] = letters[i]; let to = i + 1, step = 0;
        while (to < letters.length && letters[to][2] === y) { const by = letters[to][1] - letters[to - 1][1], next = by === letters[to - 1][3] ? 1 : by === -letters[to][3] ? -1 : 0; if (!next || step && next !== step) break; step = next; to++; }
        said += `${letters.slice(i, to).map((l) => l[0]).join('')}${Math.min(x, letters[to - 1][1])}${step < 0 ? '-' : ''}${y} `; i = to;
      }
      if (said) texts.push(said.trim());
    }
    const found = `${boxes.join(' ')}; ${texts.join(', ')}`;
    if (say) off.push(found); else if (found !== expected) off.push(`{${css}} ${content}: ${found} for ${expected}`);
  }
  host.remove(); style.remove(); return say ? off : off.length ? off.join('\n') : 'ok';
};
// Where a caret is that a point is nearest to, as Firefox has it: the point is on a letter's left half or on its right one, and which of its edges is before
// it is for the way that it runs to say. Beside the line it is the edge of what stands there. (Chrome has what is behind the last letter for the latter,
// and one place for the two sides of where a run ends.)
globalThis.caretRows = [
  ['אב cd ג', '', [2, 7, 12, 17, 22, 27, 32, 37, 42, 47, 52, 57, 62, 67, 72, 117], '2 1 1 0 2 3 3 4 4 5 5 6 7 6 6 6'],
  ['אב cd ג', 'direction: rtl', [2, 52, 57, 62, 67, 72, 77, 82, 87, 92, 97, 102, 107, 112, 117], '7 7 6 6 5 3 4 4 5 3 2 2 1 1 0'],
  ['a <span>אבג</span> d', '', [2, 7, 12, 17, 22, 27, 32, 37, 42, 47, 52, 57, 67], '0 1 1 2 3 2 2 1 1 0 0 1 2'],
  ['aa <u style="width: 20px"></u> ב', 'direction: rtl', [2, 52, 57, 62, 67, 92, 97, 102, 107, 112, 117], '2 2 1 1 0 3 2 0 1 1 2'],
  ['אא 12 ב', 'direction: rtl', [57, 62, 67, 72, 77, 82, 87, 92, 97], '6 6 5 3 4 4 5 3 2'],
];
globalThis.carets = () => {
  const off = [], host = document.createElement('div'); host.style.cssText = 'position: absolute; left: 100px; top: 50px; font: 10px/1 Ahem'; document.body.prepend(host);
  for (const [content, css, at, expected] of caretRows) {
    host.innerHTML = `<style>u { display: inline-block; height: 10px; vertical-align: top }</style><div style="width: 120px; ${css}">${content}</div>`; const o = host.lastChild.getBoundingClientRect();
    const found = at.map((x) => document.caretPositionFromPoint(o.left + x, o.top + 5)?.offset).join(' '); if (found !== expected) off.push(`{${css}} ${content}: ${found} for ${expected}`);
  }
  host.remove(); return off.length ? off.join('\n') : 'ok';
};
