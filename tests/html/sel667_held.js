// What is positioned in an inline element that holds it (CSS 2 10.1, point 4; CSS Position 3 2.1): a row is a content and where #c is, given the first and
// the last rectangle of #a: left, top, width and height. (tests/html/sel667_held_test.zig; Chrome 160 and Firefox 162 on Linux have all of these.)
{
  const at = (css, content = '') => `<b id=c class=c style="${css}">${content}</b>`, wide = (f, l) => Math.max(0, l.right - f.left);
  globalThis.heldRows = [
    [`aaaa <span id=a class=r>bbbb${at('left: 0; top: 0')}</span> cc`, (f) => [f.left, f.top, 10, 10]],
    [`aaaa <span id=a class=r>bbbb${at('right: 0; bottom: 0')}</span> cc`, (f) => [f.right - 10, f.bottom - 10, 10, 10]],
    [`aaaa <span id=a class=r>bbbb${at('right: -5px; top: -5px')}</span> cc`, (f) => [f.right - 5, f.top - 5, 10, 10]],
    [`aaaa <span id=a class=r>bbbb${at('left: 50%; top: 100%')}</span> cc`, (f) => [f.left + f.width / 2, f.bottom, 10, 10]],
    [`aaaa <span id=a class=r>bbbb${at('inset: 0; width: auto; height: auto')}</span> cc`, (f) => [f.left, f.top, f.width, f.height]],
    [`aaaa <span id=a class=r>bbbb${at('left: 0; top: 0; width: 50%; height: 100%')}</span> cc`, (f) => [f.left, f.top, f.width / 2, f.height]],
    [`aaaa <span id=a class=r>bbbb${at('left: 0; right: 0; margin: 0 auto')}</span> cc`, (f) => [f.left + f.width / 2 - 5, null, 10, 10]],
    // Inside of its edges, and with it where it is moved.
    [`aaaa <span id=a class=r style="padding: 3px 5px; border: 2px solid; margin: 0 4px">bbbb${at('left: 0; top: 0')}</span> cc`, (f) => [f.left + 2, f.top + 2, 10, 10]],
    [`aaaa <span id=a class=r style="padding: 3px 5px; border: 2px solid; margin: 0 4px">bbbb${at('right: 0; bottom: 0')}</span> cc`, (f) => [f.right - 12, f.bottom - 12, 10, 10]],
    [`aaaa <span id=a class=r style="top: 5px; left: 5px">bbbb${at('left: 0; top: 0')}</span> cc`, (f) => [f.left, f.top, 10, 10]],
    // On two lines it goes from where it begins to where it ends, and has no width where that is before.
    [`aaaa aaaa <span id=a class=r>bbbb bbbb bbbb bbbb bbbb${at('left: 0; top: 0')}</span> cc`, (f) => [f.left, f.top, 10, 10]],
    [`aaaa <span id=a class=r>bbbb bbbb bbbb bbbb bbbb bbbb${at('right: 0; bottom: 0')}</span> cc`, (f, l) => [f.left + wide(f, l) - 10, l.bottom - 10, 10, 10]],
    [`aaaa <span id=a class=r>bbbb bbbb bbbb bbbb bbbb bbbb${at('inset: 0; width: auto; height: auto')}</span> cc`, (f, l) => [f.left, f.top, wide(f, l), l.bottom - f.top]],
    [`aaaa aaaa aaaa aaa <span id=a class=r>bbbb bb${at('right: 0; top: 0')}</span> cc`, (f, l) => [f.left + wide(f, l) - 10, f.top, 10, 10]],
    [`aaaa aaaa aaaa aaa <span id=a class=r>bbbb bb${at('inset: 0; width: auto; height: auto')}</span> cc`, (f, l) => [f.left, f.top, wide(f, l), l.bottom - f.top]],
    // From the right in a right-to-left block.
    [`<div dir=rtl>aaaa <span id=a class=r>bbbb${at('left: 0; top: 0')}</span> cc</div>`, (f) => [f.left, f.top, 10, 10]],
    [`<div dir=rtl>aaaa aaaa aaaa aaa <span id=a class=r>bbbb bb${at('right: 0; top: 0')}</span> cc</div>`, (f) => [f.right - 10, f.top, 10, 10]],
    [`<div dir=rtl>aaaa aaaa aaaa aaa <span id=a class=r>bbbb bb${at('left: 0; top: 0')}</span> cc</div>`, (f, l) => [f.right - Math.max(0, f.right - l.left), f.top, 10, 10]],
    // Wherever it is in it, whatever else is; with nothing in it too.
    [`aaaa <span id=a class=r>bb<i>bb ${at('right: 0; top: 0')}</i></span> cc`, (f) => [f.right - 10, f.top, 10, 10]],
    [`aaaa <span id=a class=r>${at('left: 0; top: 0')}</span> cc`, (f) => [f.left, f.top, 10, 10]],
    [`aaaa <span id=a class=r>bb<div>dd</div>ee${at('left: 0; top: 0')}</span> cc`, (f) => [f.left, f.top, 10, 10]],
    [`aaaa <span id=a class=r>bb<div>dd</div>ee${at('right: 0; bottom: 0')}</span> cc`, (f, l) => [f.left + wide(f, l) - 10, l.bottom - 10, 10, 10]],
    [`aaaa <span id=a class=r>bb<div>dd${at('left: 0; top: 0')}</div>ee</span> cc`, (f) => [f.left, f.top, 10, 10]],
    // As wide as what is in it, as far as there is room.
    [`aaaa <span id=a class=r>bbbb${at('left: 0; top: 0; width: auto', '<u></u><u></u>')}</span> cc`, (f) => [f.left, f.top, 30, 10]],
    [`aaaa <span id=a class=r>bbbb${at('left: 10px; top: 0; width: auto', '<u></u><u></u>')}</span> cc`, (f) => [f.left + 10, f.top, f.width - 10, 10]],
    [`aaaa <span id=a class=r>bbbb${at('left: 30px; top: 0; width: auto', '<u></u><u></u>')}</span> cc`, (f) => [f.left + 30, f.top, 15, 10]],
    [`aaaa <span id=a class=r>bbbb${at('width: auto', '<u></u><u></u>')}</span> cc`, (f) => [f.right, null, 15, 10]],
    // No other inline element holds it, and a fixed one is held by none of these.
    [`aaaa <span class=r>b<span id=a>bbb${at('left: 0; top: 0')}</span></span> cc`, (f, l, p) => [p.left, p.top, 10, 10]],
    [`aaaa <span id=a class=r>bbbb<em id=o class=r style="position: absolute; left: 3px; top: 4px; width: 50px; height: 50px">${at('left: 0; top: 0')}</em></span> cc`, (f) => [f.left + 3, f.top + 4, 10, 10]],
    [`aaaa <span id=a class=r>bbbb${at('position: fixed; left: 7px; top: 9px')}</span> cc`, () => [7, 9, 10, 10]],
    // Whatever holds it: a filter does, of a fixed one too, and `will-change`; a transform does not, nothing of an inline element is moved by one.
    [`aaaa <span id=a style="filter: blur(0)">bbbb${at('right: 0; top: 0')}</span> cc`, (f) => [f.right - 10, f.top, 10, 10]],
    [`aaaa <span id=a style="filter: blur(0)">bbbb${at('position: fixed; left: 7px; top: 9px')}</span> cc`, (f) => [f.left + 7, f.top + 9, 10, 10]],
    [`aaaa <span id=a style="will-change: position">bbbb${at('right: 0; top: 0')}</span> cc`, (f) => [f.right - 10, f.top, 10, 10]],
    [`aaaa <span id=a style="transform: translate(50px)">bbbb${at('left: 0; top: 0')}</span> cc`, (f, l, p) => [p.left, p.top, 10, 10]],
  ];
}
globalThis.held = () => {
  const off = [], box = document.createElement('div'), to = (n) => Math.round(n * 100) / 100; document.body.append(box);
  for (const [content, expected] of heldRows) {
    box.innerHTML = '<style>.held { position: relative; width: 200px; height: 100px; margin: 20px; font: 16px/20px "Liberation Sans", Arial, sans-serif } .r { position: relative } .c { position: absolute; width: 10px; height: 10px; font-size: 0 } u { display: inline-block; width: 15px; height: 10px; vertical-align: top }</style><div class=held>' + content + '</div>';
    const all = [...box.querySelector('#a').getClientRects()], c = box.querySelector('#c'), r = c.getBoundingClientRect(), found = [r.left, r.top, r.width, r.height], wanted = expected(all[0], all.at(-1), box.querySelector('#a').parentNode.getClientRects()[0]);
    if (wanted.some((n, i) => n !== null && Math.abs(n - found[i]) > 0.03)) off.push(`${content}: ${found.map(to)} for ${wanted.map((n) => n === null ? '' : to(n))}`);
    // It says so itself, and is hit there.
    // (An offset is counted from the first piece, in Firefox from inside of its border.)
    const a = c.offsetParent, middle = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2);
    if (a?.id === 'a' && !content.includes('border') && (Math.abs(c.offsetLeft - r.left + all[0].left) > 0.52 || Math.abs(c.offsetTop - r.top + all[0].top) > 0.52)) off.push(`${content}: ${c.offsetLeft} ${c.offsetTop} from the element for ${to(r.left - all[0].left)} ${to(r.top - all[0].top)}`);
    if (r.width && middle !== c && !c.contains(middle)) off.push(`${content}: a point on it is on ${middle?.id || middle?.localName}`);
  }
  box.remove(); return off.length ? off.join('\n') : 'ok';
};
