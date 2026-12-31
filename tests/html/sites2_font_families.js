// Which faces of a page the browsers ask for (GitHub #1661): each row's text, what the families of its list have, and which of them are asked for. Asked on December 29, 2026, of
// Chrome 160, Firefox 162 and Safari 27.3 (its WebKit), each family by a file of its own. Where the three differ the row says whose answer it has.
globalThis.fontFamilies = (() => {
  const files = {
    latin: 'AAEAAAAKAIAAAwAgT1MvMkT/RNYAAAEoAAAAYGNtYXAAXwG+AAABkAAAAPJnbHlmFvbCpAAAAowAAAAWaGVhZGCmQtQAAACsAAAANmhoZWEEsgGSAAAA5AAAACRobXR4AfQAAAAAAYgAAAAGbG9jYQALAAAAAAKEAAAABm1heHAABAAFAAABCAAAACBuYW1lALl9CAAAAqQAAAA8cG9zdAADAAAAAALgAAAAIAABAAAAAQAAHL8EH18PPPUAAwPoAAAAAAAAAAAAAAAAAAAAAAAAAAABkAH0AAAAAwACAAAAAAAAAAEAAAMg/zgAAAH0AAAAZAGQAAEAAAAAAAAAAAAAAAAAAAABAAEAAAACAAMAAQAAAAAAAgAAAAAAAAAAAAAAAAAAAAAAAwH0AZAABQAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAPz8/PwAAACAAfgMgAAAAAAMgAMgAAAAAAAAAAAAAAAAAAAAgAAAB9AAAAAAAAAAAAAIAAAADAAAAFAADAAEAAAAUAAQA3gAAAAQABAABAAAAfv//AAAAIP//AAAAAQAEAAAAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAAAAAAAAAsAAAABAAAAAAGQAfQAAgAAMREhAZAB9AAAAAAAAAQANgABAAAAAAABAAEAAAABAAAAAAACAAEAAQADAAEECQABAAIAAgADAAEECQACAAIABHRyAHQAcgADAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
    low: 'AAEAAAAKAIAAAwAgT1MvMkVARNIAAAEoAAAAYGNtYXAAfQEOAAABkAAAAGhnbHlmFvbCpAAAAgAAAAAWaGVhZGCmQtQAAACsAAAANmhoZWEEsgGSAAAA5AAAACRobXR4AfQAAAAAAYgAAAAGbG9jYQALAAAAAAH4AAAABm1heHAABAAFAAABCAAAACBuYW1lALl9CAAAAhgAAAA8cG9zdAADAAAAAAJUAAAAIAABAAAAAQAAHAEIQV8PPPUAAwPoAAAAAAAAAAAAAAAAAAAAAAAAAAABkAH0AAAAAwACAAAAAAAAAAEAAAMg/zgAAAH0AAAAZAGQAAEAAAAAAAAAAAAAAAAAAAABAAEAAAACAAMAAQAAAAAAAgAAAAAAAAAAAAAAAAAAAAAAAwH0AZAABQAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAPz8/PwAAAGEAegMgAAAAAAMgAMgAAAAAAAAAAAAAAAAAAAAgAAAB9AAAAAAAAAAAAAIAAAADAAAAFAADAAEAAAAUAAQAVAAAAAQABAABAAAAev//AAAAYf//AAAAAQAEAAAAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAAAAAALAAAAAQAAAAABkAH0AAIAADERIQGQAfQAAAAAAAAEADYAAQAAAAAAAQABAAAAAQAAAAAAAgABAAEAAwABBAkAAQACAAIAAwABBAkAAgACAAR0cgB0AHIAAwAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA==',
    lowsp: 'AAEAAAAKAIAAAwAgT1MvMkT/RNIAAAEoAAAAYGNtYXAA3QDcAAABkAAAAHBnbHlmFvbCpAAAAggAAAAWaGVhZGCmQtQAAACsAAAANmhoZWEEsgGSAAAA5AAAACRobXR4AfQAAAAAAYgAAAAGbG9jYQALAAAAAAIAAAAABm1heHAABAAFAAABCAAAACBuYW1lALl9CAAAAiAAAAA8cG9zdAADAAAAAAJcAAAAIAABAAAAAQAAG8MIfV8PPPUAAwPoAAAAAAAAAAAAAAAAAAAAAAAAAAABkAH0AAAAAwACAAAAAAAAAAEAAAMg/zgAAAH0AAAAZAGQAAEAAAAAAAAAAAAAAAAAAAABAAEAAAACAAMAAQAAAAAAAgAAAAAAAAAAAAAAAAAAAAAAAwH0AZAABQAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAPz8/PwAAACAAegMgAAAAAAMgAMgAAAAAAAAAAAAAAAAAAAAgAAAB9AAAAAAAAAAAAAIAAAADAAAAFAADAAEAAAAUAAQAXAAAAAYABAABAAIAIAB6//8AAAAgAGH////hAAAAAQAAAAQAAAABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAAAAAAsAAAABAAAAAAGQAfQAAgAAMREhAZAB9AAAAAAAAAQANgABAAAAAAABAAEAAAABAAAAAAACAAEAAQADAAEECQABAAIAAgADAAEECQACAAIABHRyAHQAcgADAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
    nospace: 'AAEAAAAKAIAAAwAgT1MvMkUARNYAAAEoAAAAYGNtYXAAXwG8AAABkAAAAPBnbHlmFvbCpAAAAogAAAAWaGVhZGCmQtQAAACsAAAANmhoZWEEsgGSAAAA5AAAACRobXR4AfQAAAAAAYgAAAAGbG9jYQALAAAAAAKAAAAABm1heHAABAAFAAABCAAAACBuYW1lALl9CAAAAqAAAAA8cG9zdAADAAAAAALcAAAAIAABAAAAAQAAHL0ENV8PPPUAAwPoAAAAAAAAAAAAAAAAAAAAAAAAAAABkAH0AAAAAwACAAAAAAAAAAEAAAMg/zgAAAH0AAAAZAGQAAEAAAAAAAAAAAAAAAAAAAABAAEAAAACAAMAAQAAAAAAAgAAAAAAAAAAAAAAAAAAAAAAAwH0AZAABQAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAPz8/PwAAACEAfgMgAAAAAAMgAMgAAAAAAAAAAAAAAAAAAAAgAAAB9AAAAAAAAAAAAAIAAAADAAAAFAADAAEAAAAUAAQA3AAAAAQABAABAAAAfv//AAAAIf//AAAAAQAEAAAAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQAAAAAACwAAAAEAAAAAAZAB9AACAAAxESEBkAH0AAAAAAAABAA2AAEAAAAAAAEAAQAAAAEAAAAAAAIAAQABAAMAAQQJAAEAAgACAAMAAQQJAAIAAgAEdHIAdAByAAMAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=',
    eacute: 'AAEAAAAKAIAAAwAgT1MvMkUBRUEAAAEoAAAAYGNtYXACEwEEAAABkAAAAPpnbHlmFvbCpAAAApQAAAAWaGVhZGCmQtQAAACsAAAANmhoZWEEsgGSAAAA5AAAACRobXR4AfQAAAAAAYgAAAAGbG9jYQALAAAAAAKMAAAABm1heHAABAAFAAABCAAAACBuYW1lALl9CAAAAqwAAAA8cG9zdAADAAAAAALoAAAAIAABAAAAAQAAGVMElV8PPPUAAwPoAAAAAAAAAAAAAAAAAAAAAAAAAAABkAH0AAAAAwACAAAAAAAAAAEAAAMg/zgAAAH0AAAAZAGQAAEAAAAAAAAAAAAAAAAAAAABAAEAAAACAAMAAQAAAAAAAgAAAAAAAAAAAAAAAAAAAAAAAwH0AZAABQAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAADAAAAAAAAAAAAAAAAPz8/PwAAACAA6QMgAAAAAAMgAMgAAAAAAAAAAAAAAAAAAAAgAAAB9AAAAAAAAAAAAAIAAAADAAAAFAADAAEAAAAUAAQA5gAAAAYABAABAAIAfgDp//8AAAAgAOn//wAA/xgAAQAGAAAAAAABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAAAAAAAACwAAAAEAAAAAAZAB9AACAAAxESEBkAH0AAAAAAAABAA2AAEAAAAAAAEAAQAAAAEAAAAAAAIAAQABAAMAAQQJAAEAAgACAAMAAQQJAAIAAgAEdHIAdAByAAMAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=',
    arabic: 'AAEAAAAKAIAAAwAgT1MvMmT/SqIAAAEoAAAAYGNtYXAMdQEEAAABkAAAAJBnbHlmFvbCpAAAAigAAAAWaGVhZGCmQtQAAACsAAAANmhoZWEEsgGSAAAA5AAAACRobXR4AfQAAAAAAYgAAAAGbG9jYQALAAAAAAIgAAAABm1heHAABAAFAAABCAAAACBuYW1lALl9CAAAAkAAAAA8cG9zdAADAAAAAAJ8AAAAIAABAAAAAQAAxJL77V8PPPUAAwPoAAAAAAAAAAAAAAAAAAAAAAAAAAABkAH0AAAAAwACAAAAAAAAAAEAAAMg/zgAAAH0AAAAZAGQAAEAAAAAAAAAAAAAAAAAAAABAAEAAAACAAMAAQAAAAAAAgAAAAAAAAAAAAAAAAAAAAAAAwH0AZAABQAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACABAAAAAAAAAAAAAAAAPz8/PwAAACAGSgMgAAAAAAMgAMgAAAAAAAAAAAAAAAAAAAAgAAAB9AAAAAAAAAAAAAIAAAADAAAAFAADAAEAAAAUAAQAfAAAAAYABAABAAIAIAZK//8AAAAgBiH////hAAAAAQAAAAQAAAABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQABAAEAAQAAAAAACwAAAAEAAAAAAZAB9AACAAAxESEBkAH0AAAAAAAABAA2AAEAAAAAAAEAAQAAAAEAAAAAAAIAAQABAAMAAQQJAAEAAgACAAMAAQQJAAIAAgAEdHIAdAByAAMAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=',
    gone: 'AAAA',
  };
  // [what, its families in the order of the list, the text, which are asked for (a "-" behind one that could not be had), more of the style]. A family is a file, a file with a unicode-range
  // ("latin U+0-7F"), a list of such faces, or, with a "=" before it, a name that no rule has.
  const rows = [
    ['letters that the first has', ['latin', 'latin', 'latin'], 'abc', 'A'],
    ['the first is not there', ['gone', 'latin', 'latin'], 'abc', 'A-B'],
    ['the first two are not there', ['gone', 'gone', 'latin', 'latin'], 'abc', 'A-B-C'],
    ['an Arabic letter', ['latin', 'arabic', 'latin'], 'abc \u0639', 'AB'],
    ['a letter that nobody has', ['latin', 'arabic', 'latin'], 'abc \u6f22', 'ABC'],
    ['a line feed and a tab', ['latin', 'latin'], 'a\nb\tc', 'A'],
    ['the same, pre', ['latin', 'latin'], 'a\nb\tc', 'A', 'white-space: pre'],
    ['a no-break space', ['latin', 'latin'], 'a\u00a0b', 'A'],
    ['a soft hyphen (Chrome)', ['latin', 'latin'], 'a\u00adb', 'A'],
    ['what nobody sees (Chrome and Firefox)', ['latin', 'latin'], 'a\u200bb\u200dc\u200cd\u2060e\u200ef\ufeffg\ufe0eh\u2066i\u2069j', 'A'],
    ['a control character (Firefox)', ['latin', 'latin'], 'a\u007fb', 'A'],
    ['an accent', ['eacute', 'latin'], '\u00e9', 'A'],
    ['an accent that the font has not', ['latin', 'eacute', 'latin'], '\u00e9', 'AB'],
    ['an emoji', ['latin', 'latin'], '\u{1f600}', 'AB'],
    ['two kinds of hyphens', ['latin', 'latin'], 'a\u2010b\u2011c', 'A'],
    ['spaces of another width (Chrome)', ['latin', 'latin'], 'a\u2009b\u2003c', 'A'],
    ['an ideographic space', ['latin', 'latin'], 'a\u3000b', 'AB'],
    ['no space in the font', ['nospace', 'latin'], 'a b', 'AB'],
    ['no space in the font, one word (Chrome and Safari)', ['nospace', 'latin'], 'ab', 'A'],
    ['nothing (Chrome and Safari)', ['latin', 'latin'], '', ''],
    ['a unicode-range without the space (Chrome and Firefox)', ['latin U+61-7A', 'latin', 'latin'], 'abc', 'AB'],
    ['a unicode-range with the space alone', ['latin U+20', 'latin', 'latin'], 'abc', 'AB'],
    ['a unicode-range of another script', ['arabic U+600-6FF', 'latin', 'latin'], 'abc', 'B'],
    ['a unicode-range with what the font has not', ['latin U+0-7F, U+600-6FF', 'arabic', 'latin'], 'a\u0639', 'AB'],
    ['a family of two faces, the last has the letter by its range alone', [['arabic U+600-6FF', 'latin U+0-7F, U+600-6FF'], 'arabic'], '\u0639', 'AA'],
    ['a family of two faces for the same letters, the last lacks them', [['latin', 'arabic'], 'latin'], 'abc', 'AA'],
    ['a family of two faces, the last has all', [['low', 'latin'], 'latin'], 'ABC', 'A'],
    ['capitals by the style', ['lowsp', 'latin'], 'abc', 'AB', 'text-transform: uppercase'],
    ['capitals by the style that the font has', ['latin', 'latin'], 'abc', 'A', 'text-transform: uppercase'],
    ['no capitals by the style', ['lowsp', 'latin'], 'ABC', 'A', 'text-transform: lowercase'],
    ['small capitals (Chrome and Safari)', ['lowsp', 'latin'], 'abc', 'AB', 'font-variant: small-caps'],
    ['hidden', ['latin', 'latin'], 'abc', 'A', 'visibility: hidden'],
    ['not shown', ['latin', 'latin'], 'abc', '', 'display: none'],
    ['an installed font before it', ['=Arial', 'latin'], 'abc', ''],
    ['an installed font before it, a letter that it has not', ['=Arial', 'latin'], 'a\u6f22', 'B'],
    ['a name that nobody has before it', ['=No Such Font', 'latin'], 'abc', 'B'],
    ['a generic family before it', ['=sans-serif', 'latin'], 'abc', ''],
    ['a generic family before it, a letter that nobody has', ['=sans-serif', 'latin'], 'abc\ue000', 'B'],
    ['a generic family between, a letter of another script (Chrome and Safari)', ['latin', '=sans-serif', 'arabic'], 'abc \u0639', 'AC'],
    ['system-ui before it', ['=system-ui', 'latin'], 'abc', ''],
    ['a letter of private use', ['latin', 'latin'], '\ue000', 'AB'],
    ['a letter of private use, by unicode-range', ['latin', 'latin U+E000-F8FF', 'latin'], '\ue000', 'ABC'],
    // What a style puts where a line ends (GitHub #2370), asked on December 31, 2026.
    ['the string of text-overflow', ['latin', 'arabic'], 'abc abc abc abc abc abc', 'AB', 'width: 40px; overflow: hidden; white-space: nowrap; text-overflow: "\u0639"'],
    ['the string of text-overflow where nothing is cut off', ['latin', 'arabic'], 'a', 'A', 'overflow: hidden; white-space: nowrap; text-overflow: "\u0639"'],
    ['the string of text-overflow of a box that cuts off nothing', ['latin', 'arabic'], 'abc abc abc abc abc abc', 'A', 'width: 40px; white-space: nowrap; text-overflow: "\u0639"'],
    ['the string of text-overflow, not shown', ['latin', 'arabic'], 'abc abc abc abc abc abc', '', 'display: none; width: 40px; overflow: hidden; white-space: nowrap; text-overflow: "\u0639"'],
    ['two strings of text-overflow, of which the second is at the end (Firefox)', ['latin', 'arabic', 'eacute'], 'abc abc abc abc abc abc', 'ABC', 'width: 40px; overflow: hidden; white-space: nowrap; text-overflow: "\u0639" "\u00e9"'],
    ['the string of text-overflow in vertical lines', ['latin', 'arabic'], 'abc abc abc abc abc abc', 'AB', 'writing-mode: vertical-rl; height: 40px; overflow: hidden; white-space: nowrap; text-overflow: "\u0639"'],
    ['the ellipsis of text-overflow, which the first has not (Firefox and Safari)', ['nospace', 'latin'], 'abcabcabcabcabcabcabcabcabcabc', 'AB', 'width: 40px; overflow: hidden; white-space: nowrap; text-overflow: ellipsis'],
    ['the ellipsis of text-overflow where nothing is cut off (Chrome and Safari)', ['nospace', 'latin'], 'abc', 'A', 'overflow: hidden; white-space: nowrap; text-overflow: ellipsis'],
    ['the ellipsis of -webkit-line-clamp (Firefox and Safari)', ['nospace', 'latin'], 'abcabcabc\u200babcabcabc\u200babcabcabc', 'AB', 'width: 80px; overflow: hidden; display: -webkit-box; -webkit-box-orient: vertical; -webkit-line-clamp: 1'],
    ['hyphenate-character where a line ends at a soft hyphen', ['latin', 'arabic'], 'abcabcabc\u00adabcabcabc', 'AB', 'width: 80px; hyphenate-character: "\u0639"'],
    ['hyphenate-character at a soft hyphen where no line ends (Chrome)', ['latin', 'arabic'], 'a\u00adb', 'A', 'hyphenate-character: "\u0639"'],
    ['hyphenate-character without a soft hyphen', ['latin', 'arabic'], 'abc', 'A', 'hyphenate-character: "\u0639"'],
    ['hyphenate-character, and no hyphens (Chrome and Firefox)', ['latin', 'arabic'], 'abcabcabc\u00adabcabcabc', 'A', 'width: 80px; hyphens: none; hyphenate-character: "\u0639"'],
  ];
  const nameOf = (i, j) => `r${i}${String.fromCharCode(65 + j)}`;
  const face = (family, file) => { const at = file.indexOf(' '), name = at < 0 ? file : file.slice(0, at); return `@font-face { font-family: ${family}; src: url("data:font/ttf;base64,${files[name]}"); ${at < 0 ? '' : 'unicode-range:' + file.slice(at)} }`; };
  const asked = (row) => { const said = []; for (const f of document.fonts) if (f.family.replace(/[A-Z]$/, '') === row && f.status !== 'unloaded') said.push(f.family.slice(-1) + (f.status === 'error' ? '-' : f.status === 'loading' ? '?' : '')); return said.join(''); };
  return {
    show() {
      document.head.appendChild(document.createElement('style')).textContent = rows.flatMap(([, list], i) => list.flatMap((its, j) => [its].flat().filter((f) => f[0] !== '=').map((f) => face(nameOf(i, j), f)))).join('\n');
      for (const [i, [, list, text, , style]] of rows.entries()) {
        const p = document.createElement('p'), quoted = (n) => ['sans-serif', 'system-ui'].includes(n) ? n : `"${n}"`;
        p.style.cssText = `font-family: ${list.map((f, j) => f[0] === '=' ? quoted(f.slice(1)) : nameOf(i, j)).join(', ')}; ${style ?? ''}`;
        p.textContent = text;
        document.body.append(p);
      }
    },
    wrong: () => rows.map(([what, , , want], i) => [what, want, asked(`r${i}`)]).filter(([, want, got]) => got !== want).map(([what, want, got]) => `${what}: ${got || 'none'} (and not ${want || 'none'})`).join('\n'),
    /// `list` as the families X0, X1, ...: a paragraph with `text` in them.
    one(list, text) {
      document.head.appendChild(document.createElement('style')).textContent = list.map((f, j) => face(`X${j}`, f)).join('\n');
      document.body.innerHTML = `<p id=p style="font-family: ${list.map((_, j) => `X${j}`).join(', ')}"></p>`;
      p.textContent = text;
    },
    asked: () => [...document.fonts].map((f) => ({ unloaded: '.', loading: '?', loaded: '+', error: '-' })[f.status]).join(''),
    file: (name) => `url("data:font/ttf;base64,${files[name]}")`,
    bytes: (name) => Uint8Array.from(atob(files[name]), (c) => c.charCodeAt(0)),
  };
})();
