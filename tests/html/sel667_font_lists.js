// Which font a list of families comes to (GitHub #1492): how wide a text is in it at 16 px, how wide `0` is (`ch`) and how high a line (`lh`). These are Chrome 160's
// answers on Linux, whose fonts the layout measures with on every system: on a Mac and on Windows a browser has others, `system-ui` first of all. Firefox 162 on Linux passes over
// the same names but for `cursive` and `fantasy`; its `serif` and `sans-serif` are DejaVu's there.
// (tests/html/sel667_font_lists_test.zig; a browser runs it as it stands.)
globalThis.fontLists = () => ({
  // CSS Fonts 4 2.1.3: a generic family that there is no font for matches nothing, and the next one counts. Tailwind CSS begins every page's list so.
  'ui-sans-serif, system-ui, sans-serif': 'dejavu',
  'ui-sans-serif, sans-serif': 'sans',
  'ui-serif, serif': 'serif',
  'ui-monospace, monospace': 'mono',
  'ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, "Liberation Mono", monospace': 'courier',
  'ui-rounded, sans-serif': 'sans',
  'ui-rounded, monospace': 'mono',
  'cursive, sans-serif': 'sans',
  'fantasy, monospace': 'mono',
  'math, sans-serif': 'sans',
  // What a list comes to that names none of them.
  'ui-sans-serif': 'serif', 'cursive': 'serif', 'fantasy': 'serif', 'math': 'serif', 'nothing': 'serif',
  // What a desktop has for its own windows.
  'system-ui': 'dejavu', 'system-ui, sans-serif': 'dejavu', 'system-ui, Arial': 'dejavu',
  '-apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif': 'sans',
  '-apple-system, BlinkMacSystemFont, "Segoe UI", system-ui, sans-serif': 'dejavu',
  // Names of fonts that are not there, and of those that others stand for.
  'Verdana, Arial, sans-serif': 'sans', 'Verdana, Geneva, sans-serif': 'sans', 'Tahoma, Verdana, serif': 'serif', 'Verdana': 'serif', 'Arial': 'sans', 'Helvetica, serif': 'sans', '"DejaVu Sans"': 'dejavu',
  'Arimo, serif': 'sans', 'Tinos, sans-serif': 'serif', 'Cousine, serif': 'courier',
  // A site's own fonts, one for each script, before those that every system has: the names are longer together than what the layout keeps of a list.
  'SiteSans, SiteSans-Arab, SiteSans-Cyrl, SiteSans-Grek, SiteSans-Hebr, SiteSans-Thai, SiteSans-Deva, SiteSansFallbackOfAll, "Helvetica Neue", helvetica, arial, "Hiragino Sans"': 'sans',
  // A name in quotes is no generic family, whatever it says.
  '"sans-serif", monospace': 'mono',
});
globalThis.fontListsSay = () => {
  const at = document.createElement('div'); at.style.cssText = 'position: absolute; left: 0; top: 0; font-size: 16px; line-height: normal'; document.body.append(at);
  const n = (v) => Math.round(v * 100) / 100;
  const of = (list) => {
    at.innerHTML = '<span style="white-space: pre">Hacker News mmmiiillWW</span><i style="display: block; width: 10ch; height: 1lh"></i>'; at.style.fontFamily = list;
    const i = at.lastChild.getBoundingClientRect(); return [n(at.firstChild.getBoundingClientRect().width), n(i.width), n(i.height)];
  };
  // (`"DejaVu Sans"` and the rest by their own names: 209.78, 187.55, 180.39, 211.92 and 211.23 px in Chrome.)
  const fonts = { dejavu: [209.78, 101.8, 19], sans: [187.55, 88.98, 18], serif: [180.39, 80, 18], mono: [211.92, 96.33, 19], courier: [211.23, 96.02, 18] };
  const wrong = [];
  for (const [list, font] of Object.entries(fontLists())) { const got = of(list), want = fonts[font]; if (got.some((v, k) => Math.abs(v - want[k]) > 0.06)) wrong.push(`${list}: ${got}, not ${font}: ${want}`); }
  at.remove(); return wrong.join('\n') || 'ok';
};
