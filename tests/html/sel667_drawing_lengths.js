// What a script reads of a length of a drawing that is a percentage (SVG 2 4.5.2, 8.9; GitHub #1710): it is of the box that the page has laid out for the outermost svg element, or of the
// viewBox. tests/html/sel667_drawing_lengths_test.zig, which a browser runs as it stands.
//
// Rows of a name, and of what is in a box 400 px wide.
const SHAPES = '<rect x="10%" y="10%" width="50%" height="50%"/><circle r="10%"/>';
const drawing = (more, inside = SHAPES) => `<svg ${more}>${inside}</svg>`;
globalThis.lengthRows = [
  ['50%', drawing('width="50%" height="100" style="display: block"')],
  ['100%', drawing('width="100%" height="100"')],
  ['no width', drawing('height="100" style="display: block"')],
  ['neither', drawing('')],
  ['px', drawing('width="200" height="100"')],
  ['px, and another width in its style', drawing('width="200" height="100" style="width: 120px"')],
  ['of its style alone', drawing('style="width: 25%; height: 60px"')],
  ['held', drawing('width="800" height="100" style="max-width: 100%"')],
  ['with paddings', drawing('width="200" height="100" style="padding: 10px; border: 1px solid"')],
  ['with paddings in it', drawing('width="200" height="100" style="padding: 10px; border: 1px solid; box-sizing: border-box"')],
  ['viewBox', drawing('width="50%" height="100" viewBox="0 0 40 20"')],
  ['not shown', drawing('width="50%" height="100" style="display: none"')],
  ['an item', `<div style="display: flex">${drawing('height="100" style="flex: 1"')}<b style="width: 100px"></b></div>`],
  ['twice as large', drawing('width="50%" height="100" style="transform: scale(2)"')],
  ['zoomed', drawing('width="50%" height="100" style="zoom: 2"')],
  ['in another', drawing('width="50%" height="100"', drawing('width="50%" height="50%"'))],
];
const said = (lengths) => lengths.map((length) => Math.round(length.baseVal.value * 100) / 100).join(' ');
globalThis.around = () => { document.body.innerHTML = '<div style="width: 400px"></div>'; return document.body.firstChild; };
globalThis.lengths = () => {
  const out = [], box = around();
  for (const [name, inside] of lengthRows) {
    box.innerHTML = inside;
    const svg = [...box.querySelectorAll('svg')].pop(), rect = svg.querySelector('rect'), circle = svg.querySelector('circle');
    out.push(`${name}: ${said([svg.width, svg.height])}, ${said([rect.x, rect.y, rect.width, rect.height])}, ${said([circle.r])}`);
  }
  box.innerHTML = '<svg width="50%" height="100"><text x="10% 20%" dx="5%"></text></svg>';
  const text = box.querySelector('text');
  out.push('of a list: ' + [text.x.baseVal.getItem(0), text.x.baseVal.getItem(1), text.dx.baseVal.getItem(0)].map((length) => Math.round(length.value)).join(' '));
  return out.join('\n');
};
// The same length after what it is a part of has changed; and what is written for a number of pixels.
globalThis.lengthsThen = () => {
  const box = around(), out = [];
  box.innerHTML = drawing('width="50%" height="100"');
  const svg = box.firstChild, rect = svg.firstChild, say = () => out.push(rect.width.baseVal.value);
  say();
  box.style.width = '600px'; say();
  svg.setAttribute('width', '25%'); say();
  box.style.width = '400px'; say();
  rect.width.baseVal.value = 30; out.push(rect.getAttribute('width'));
  return out.join(' ');
};
