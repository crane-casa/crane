// Links (GitHub #1675) that begin behind a space, whose text goes to the next line: where they begin, and the positioned boxes in them: tests/html/sel667_badges_test.zig. A browser runs this file as it stands.
globalThis.badges = (cases) => Object.entries(cases).map(([name, html]) => {
  const div = document.body.appendChild(document.createElement('div'));
  div.style.cssText = 'width: 42px; font: 20px/20px monospace; position: relative';
  div.innerHTML = '<style>a { position: relative } i { position: absolute; top: 3px; left: 5px; width: 5px; height: 5px }</style>' + html;
  const { top, left } = div.getBoundingClientRect(), of = (e) => [...e.getClientRects()].map((r) => `${Math.round((r.left - left) / 12)},${Math.floor((r.top - top + 10) / 20)},${Math.round(r.width / 12)}`).join(' ');
  const said = `${name}: ${of(div.querySelector('a'))}` + [...div.querySelectorAll('i')].map((i) => { const r = i.getBoundingClientRect(); return ` / ${Math.round((r.left - left - 5) / 12)},${Math.floor((r.top - top) / 20)}`; }).join('');
  div.remove();
  return said;
}).join('\n');
globalThis.badge_cases = {
  'a space, a badge, a space': 'B <a> <i></i> AAA A</a>',
  'without the last space': 'B <a> <i></i>AAA A</a>',
  'line breaks': '\nB\n<a>\n<i></i>\nAAA A\n<i></i>\n</a>',
  'two badges': 'B <a> <i></i> <i></i> AAA A</a>',
  'in two boxes': 'B <a><b> <i></i> AAA A</b></a>',
  'the space in the outer one': 'B <a> <b><i></i> AAA A</b></a>',
  'a badge first': 'B <a><i></i> AAA A</a>',
  'a space alone': 'B <a> AAA A</a>',
  'nothing': 'B <a>AAA A</a>',
  'with padding': 'B <a style="padding: 0 1px"> <i></i> AAA A</a>',
  'behind a letter': 'B<a> <i></i> AAA A</a>',
  'a space that has no room': 'BBB <a> <i></i> AAA A</a>',
  'a float too': 'B <a> <i style="position: static; float: right; width: 1px; height: 1px"></i> <i></i> AAA A</a>',
  'spaces kept': '<span style="white-space: pre-wrap">B <a> <i></i> AAA A</a></span>',
  'no wrapping in it': 'B <a style="white-space: nowrap"> <i></i> AAA A</a>',
  'behind a line break': 'B<br><a> <i></i> AAAA A</a>',
};
