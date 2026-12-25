// Lines that end beside the end of an inline box (CSS 2 9.4.2; GitHub #1337): a row is a content, a style, how wide the box around it is, which has no room
// there for the 8 px that the inline box has at its end, and what is on its lines; then the same with 7.9 px more; and last what is on them with 8 px more.
// (tests/html/sel667_line_edges_test.zig. In a browser with WPT's Ahem.)
//
// Chrome 160 and Firefox 162 have all of these but for the rows with an F: Firefox keeps the room on every line that the inline box is on, and wants it
// behind a space too.
globalThis.edgeRows = [
  // A box ends behind the last word of a line: the padding, border and margin that it has there go with the word.
  ['', 'aa <span class=e>bb cc</span> dd', '', 80, 'aabb/ccdd', 'aabbcc/dd'],
  ['', 'aa <span class=p>bb cc</span> dd', '', 88, 'aabb/ccdd', 'aabbcc/dd'],
  ['', 'aa <span style="margin-right: 8px">bb cc</span> dd', '', 80, 'aabb/ccdd', 'aabbcc/dd'],
  ['', 'aa bb <span class=e>cc</span> dd', '', 80, 'aabb/ccdd', 'aabbcc/dd'],
  ['', 'aa <span class=e>bb</span> cc', '', 50, 'aa/bb/cc', 'aabb/cc'],
  ['', '<span class=e>aa <i>bb</i></span> cc', '', 50, 'aa/bb/cc', 'aabb/cc'],
  ['', '<span class=e>aa <i class=s>bb</i></span> cc', '', 58, 'aa/bb/cc', 'aabb/cc'],
  ['', '<span class=e>aaaaa</span> b', '', 50, 'aaaaa/b', 'aaaaa/b'],
  ['', 'aa <span class=e>bb cc</span> dd', 'text-align: right', 80, 'aabb/ccdd', 'aabbcc/dd'],
  ['', 'aa <span class=e>bb cc</span> dd', 'white-space: nowrap', 80, 'aabbccdd', 'aabbccdd'],
  ['', 'aa <span class=e>bb cc</span> dd', 'white-space: pre-wrap', 80, 'aabb/ccdd', 'aabbcc/dd'],
  ['', 'aa <span class=e style="white-space: nowrap">bb cc</span> dd', '', 80, 'aa/bbcc/dd', 'aabbcc/dd'],
  // Two of them, and an empty one, which has both.
  ['', 'aa <i class=e><b class=e>bb cc</b></i> dd', '', 80, 'aabb/ccdd', 'aabb/ccdd'],
  ['', 'aa <span class=e>bb<b class=s></b></span> cc', '', 58, 'aa/bb/cc', 'aabb/cc'],
  ['', 'aa bb<span class=e></span> cc', '', 50, 'aa/bb/cc', 'aabb/cc'],
  ['', 'aa bb<span class=e></span>cc dd', '', 50, 'aa/bbcc/dd', 'aa/bbcc/dd'],
  ['', 'aa <span class=e>bb</span><span class=e>cc</span> dd', '', 50, 'aa/bbcc/dd', 'aa/bbcc/dd'],
  ['', 'aa <span class=e>bb cc</span><span class=s>dd</span>', '', 80, 'aabb/ccdd', 'aabb/ccdd'],
  // With no space behind it, where the line may end or not.
  ['', 'aa <span class=e>bb</span>, cc dd', '', 50, 'aa/bb,/ccdd', 'aa/bb,/ccdd'],
  ['', 'aa <span class=e>bb cc-dd</span> ee', '', 110, 'aabbcc-/ddee', 'aabbcc-dd/ee'],
  ['', 'aa <span class=e>bb cc-</span>dd ee', '', 90, 'aabb/cc-ddee', 'aabbcc-/ddee'],
  ['', 'aa <span class=e>bb cc<wbr></span>dd ee', '', 80, 'aabb/ccddee', 'aabbcc/ddee'],
  ['', 'aa <span class=e>bb cc</span><wbr>dd ee', '', 80, 'aabb/ccddee', 'aabbcc/ddee'],
  ['', 'aa <span class=e>bb cc\u00AD</span>dd ee', '', 90, 'aabb/ccddee', 'aabbcc/ddee'],
  ['', 'aa <span class=e>bb cc</span>\u00ADdd ee', '', 80, 'aabb/ccddee', 'aabb/ccddee'],
  ['', '<span class=e>一二三四五</span>六七', '', 50, '一二三四/五六七', '一二三四五/六七'],
  ['', '一<span class=e>二三四五</span>六七', '', 50, '一二三四/五六七', '一二三四五/六七'],
  ['', '一二三四<span class=e>五</span>六七', '', 50, '一二三四/五六七', '一二三四五/六七'],
  ['', '一二三四<span class=p>五</span>六七', '', 58, '一二三四/五六七', '一二三四五/六七'],
  ['F', '一二三四<span class=e>五。</span>六七', '', 60, '一二三四/五。六七', '一二三四五。/六七'],
  // Letters of a word that is taken apart.
  ['', '<span class=e>aaaaa</span> b', 'overflow-wrap: anywhere', 50, 'aaaa/ab', 'aaaaa/b'],
  ['F', '<span class=e>aaaaaaaaaaaa</span> b', 'overflow-wrap: anywhere', 60, 'aaaaaa/aaaaa/ab', 'aaaaaa/aaaaaa/b'],
  ['', 'a <span class=e>aaaa</span> b', 'overflow-wrap: anywhere', 60, 'a/aaaa/b', 'aaaaa/b'],
  ['', 'a <span class=e>aaaa</span> b', 'word-break: break-all', 60, 'aaaa/ab', 'aaaaa/b'],
  ['', '<span class=e>aaaaa</span>b', 'line-break: anywhere', 50, 'aaaa/ab', 'aaaaa/b'],
  // Behind a space the edge may stand out of the line, but not where nothing comes after the space.
  ['F', 'aa <span class=e>bb cc </span>dd', '', 80, 'aabbcc/dd', 'aabbcc/dd'],
  ['F', 'aa <span class=e>bb cc </span>dd', 'white-space: pre-wrap', 80, 'aabbcc/dd', 'aabbcc/dd'],
  ['F', 'aa <span class=e>bb </span><b class=s>cc</b>', '', 50, 'aabb/cc', 'aabb/cc'],
  ['F', 'aa bb <span class=e></span> cc', '', 50, 'aabb/cc', 'aabb/cc'],
  ['', 'aa <span class=e>bb cc</span>', '', 80, 'aabb/cc', 'aabbcc'],
  ['', 'aa <span class=e>bb cc </span>', '', 80, 'aabb/cc', 'aabbcc'],
  ['', 'aa <span class=e>bb </span> <i></i>', '', 50, 'aa/bb', 'aabb'],
  ['', 'aa <span class=e>bb cc</span><br>dd', '', 80, 'aabb/cc/dd', 'aabbcc/dd'],
  ['', 'aa <span class=e>bb cc </span><br>dd', '', 80, 'aabb/cc/dd', 'aabbcc/dd'],
  ['F', 'aa <span class=e>bb cc <br></span>dd', '', 80, 'aabbcc/dd', 'aabbcc/dd'],
  ['', 'aa <span class=e>bb cc</span><p>dd</p>', '', 80, 'aabb/cc/dd', 'aabbcc/dd'],
  ['', 'aa <span class=e>bb cc </span><p>dd</p>', '', 80, 'aabb/cc/dd', 'aabbcc/dd'],
  // Not only words, and what is on no line.
  ['', 'aa <span class=e>bb <u style="width: 20px"></u></span> cc', '', 80, 'aabb/cc', 'aabb/cc'],
  ['', 'aa <span class=e>bb <u style="width: 20px"></u></span><u style="width: 5px"></u> cc', '', 80, 'aabb/cc', 'aabb/cc'],
  ['', 'aa <span class=e>bb<i style="position: absolute">x</i></span> cc', '', 50, 'aa/bbx/cc', 'aabbx/cc'],
  ['', 'aa <span class=e>bb<i style="float: left; width: 5px; height: 5px"></i></span> cc', '', 50, 'aa/bb/cc', 'aabb/cc'],
  ['', 'aa <span class=e>bb<i style="float: left; width: 5px; height: 5px"></i>cc</span> dd', '', 70, 'aa/bbcc/dd', 'aa/bbcc/dd'],
  // A margin below zero makes no room for the word.
  ['', 'aa <span style="margin-right: -10px">bb cc</span> dd', '', 70, 'aabb/ccdd', 'aabb/ccdd'],
];
globalThis.edges = () => {
  const off = [], host = document.createElement('div'), style = document.createElement('style'); host.style.cssText = 'position: absolute; left: 100px; top: 50px; font: 10px/20px Ahem';
  style.textContent = 'p { margin: 0 } u { display: inline-block; height: 10px } .p { padding: 0 8px } .e { padding-right: 8px } .s { padding-left: 8px }'; document.body.append(style, host);
  const lines = (width, css, content) => {
    host.innerHTML = '<div></div>'; const box = host.firstChild; box.style.cssText = `width: ${width}px; ${css}`; box.innerHTML = content;
    const top = box.getBoundingClientRect().top, said = [], walker = document.createTreeWalker(box, NodeFilter.SHOW_TEXT), range = document.createRange();
    for (let text = walker.nextNode(); text; text = walker.nextNode()) for (let i = 0; i < text.length; i++) {
      if (/[\s\u00AD]/.test(text.data[i])) continue;
      range.setStart(text, i); range.setEnd(text, i + 1); const at = Math.round((range.getBoundingClientRect().top - top) / 20);
      while (said.length <= at) said.push(''); said[at] += text.data[i];
    }
    return said.join('/');
  };
  for (const [, content, css, width, without, with_] of edgeRows) for (const [more, expected] of [[0, without], [7.9, without], [8, with_]]) {
    const found = lines(width + more, css, content); if (found !== expected) off.push(`{${css}} ${content} in ${width + more}px: ${found} for ${expected}`);
  }
  style.remove(); host.remove(); return off.length ? off.join('\n') : 'ok';
};
