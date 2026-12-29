// A font that a rule names with local(), by its full name or its PostScript name (CSS Fonts 4 4.3.3.1; GitHub #1725). tests/html/sel667_local_fonts_test.zig, which a browser runs as it stands
// on a machine with Arial, Times New Roman and Courier New.
//
// Rows of the `src` of a rule, its other descriptors, and the font that a text in it is as wide as: a `font` of the page, or none for a face that ends in an error.
const SIZE = '40px ';
globalThis.localRows = [
  ['local("Arial")', '', SIZE + 'Arial'],
  ['local(Arial)', '', SIZE + 'Arial'],
  ['local("ArialMT")', '', SIZE + 'Arial'],
  ['local("ARIAL")', '', SIZE + 'Arial'],
  ['local("Arial Bold")', '', 'bold ' + SIZE + 'Arial'],
  ['local("Arial-BoldMT")', '', 'bold ' + SIZE + 'Arial'],
  ['local(Arial-ItalicMT)', '', 'italic ' + SIZE + 'Arial'],
  ['local("Arial Bold Italic")', '', 'italic bold ' + SIZE + 'Arial'],
  ['local("Times New Roman")', '', SIZE + 'Times New Roman'],
  ['local("TimesNewRomanPS-BoldMT")', '', 'bold ' + SIZE + 'Times New Roman'],
  ['local("Times New Roman Italic")', '', 'italic ' + SIZE + 'Times New Roman'],
  ['local("CourierNewPSMT")', '', SIZE + 'Courier New'],
  // The names of the family and of the style put together, a family that no font is called, and a word that stands for a font.
  ['local("Arial Regular")', '', null],
  ['local("Arial Black Bold")', '', null],
  ['local("sans-serif")', '', null],
  ['local("No Such Font")', '', null],
  // The next source, behind one that is not there, and a source behind one that is, which nobody asks for.
  ['local("No Such Font"), local("Arial")', '', SIZE + 'Arial'],
  ['url(data:font/ttf,none), local("Arial")', '', SIZE + 'Arial'],
  ['local("Arial"), url(data:font/ttf,none)', '', SIZE + 'Arial'],
  // As site builders write it beside a web font.
  ['local("Arial")', 'size-adjust: 200%', '80px Arial'],
  ['local("Arial")', 'ascent-override: 90%; descent-override: 60%; line-gap-override: 0%', SIZE + 'Arial', 60],
];
// (With letters that stand closer to one another.)
const TEXT = 'AVAST! To Type, \"We\" P. a quick fox';
globalThis.locals = async () => {
  const out = [];
  document.body.innerHTML = '<style></style><span style="white-space: pre"></span>';
  const [style, span] = document.body.children;
  span.textContent = TEXT;
  const measure = (font) => { span.style.font = font; const box = span.getBoundingClientRect(); return [box.width, span.offsetHeight]; };
  let i = 0;
  for (const [src, more, font, high] of localRows) {
    const name = 'Named' + i++;
    style.textContent = `@font-face { font-family: ${name}; src: ${src}; ${more} }`;
    const face = [...document.fonts][0];
    // (monospace, which none of them is, would be another width.)
    measure(`${SIZE}${name}, monospace`);
    await face.load().catch(() => {});
    const own = measure(`${SIZE}${name}, monospace`), other = font === null ? measure(SIZE + 'monospace') : measure(font);
    const right = Math.abs(own[0] - other[0]) < 0.6 && (high === undefined || Math.abs(own[1] - high) <= 1);
    if (!right || face.status !== (font === null ? 'error' : 'loaded')) out.push(`${src}: ${face.status} ${own} for ${other}`);
  }
  const say = (face) => face.load().then((loaded) => loaded.status, (e) => e.name + ' ' + face.status);
  out.push(await say(new FontFace('Made', 'local("Arial")')), await say(new FontFace('Made', 'local("No Such Font")')));
  document.body.innerHTML = '';
  return out.join('\n');
};
