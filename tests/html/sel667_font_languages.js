// What a font does by the language of a text (CSS Fonts 4 7.1, `locl`; GitHub #2439): tests/html/sel667_font_languages_test.zig, which a browser runs as it stands. `file`: Lato Medium, whose "fi" is one letter
// but in Turkish, where its i would lose the dot, and which has other forms of Ş and Ţ in Romanian.
globalThis.languages = async () => {
  const out = [], face = new FontFace('Lato', Uint8Array.from(atob(file), (c) => c.charCodeAt(0)));
  document.fonts.add(face); await face.load();
  const two = (n) => Math.round(n * 100) / 100;
  document.body.innerHTML = '<style>span { font: 50px Lato }</style><canvas></canvas>';
  const canvas = document.querySelector('canvas'), context = canvas.getContext('2d'), none = new OffscreenCanvas(1, 1).getContext('2d');
  context.font = none.font = '50px Lato';
  const words = ['fi', 'fl', 'Şţ', 'AV'], span = document.body.appendChild(document.createElement('span'));
  const wide = (own) => words.map((word) => { span.textContent = word; return two(span.getBoundingClientRect().width); }).join(' ');
  const told = (own) => words.map((word) => two(own.measureText(word).width)).join(' ');
  for (const language of ['en', 'tr', 'TR-tr', 'az', 'az-Latn', 'ro', 'mo', 'sr', 'x-nothing', '']) {
    span.lang = language; context.lang = none.lang = language;
    out.push(`${language}: ${wide()} | ${told(context)} | ${told(none)}`);
  }
  // By what is around it, and when that changes.
  span.removeAttribute('lang'); context.lang = 'inherit';
  for (const [element, language] of [[document.documentElement, 'tr'], [document.body, 'en'], [document.body, 'tr'], [document.documentElement, ''], [document.body, '']]) {
    element.lang = language;
    out.push(`around it, ${language}: ${two(span.getBoundingClientRect().width)} ${told(context)}`);
    span.textContent = 'fi'; out.push(`and then ${two(span.getBoundingClientRect().width)}`);
  }
  document.body.lang = 'tr'; span.textContent = 'fi'; const before = two(span.getBoundingClientRect().width);
  document.body.lang = 'en'; out.push(`changed: ${before} ${two(span.getBoundingClientRect().width)}`);
  for (const css of ['font-language-override: "TRK"', 'font-language-override: normal', 'font-variant-ligatures: none', 'font-feature-settings: "liga" 1; font-language-override: "TRK"']) { span.style.cssText = css; out.push(`${css}: ${two(span.getBoundingClientRect().width)}`); }
  document.body.innerHTML = ''; document.fonts.delete(face); document.documentElement.removeAttribute('lang'); document.body.removeAttribute('lang');
  return out.join('\n');
};
