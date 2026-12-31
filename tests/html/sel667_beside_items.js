// The marker that stands beside a list item (CSS Lists 3 3.5, CSS Pseudo-Elements 4; GitHub #1750, #1292): which pixels beside the item are on the item for it - in a line through its first line,
// and down from its top in the sixteenth column from it - and how large the marker says that it is. tests/html/sel667_beside_items_test.zig, which a browser runs as it stands.
const picture = (width, height) => `url("data:image/svg+xml,<svg xmlns='http://www.w3.org/2000/svg' width='${width}' height='${height}'/>")`;
globalThis.markerRows = [
  ['disc', ''], ['circle', 'list-style-type: circle'], ['square', 'list-style-type: square'], ['decimal', 'list-style-type: decimal'], ['upper-roman', 'list-style-type: upper-roman'],
  ['string', 'list-style-type: "abc "'], ['content', '', 'content: "abc "'], ['no content', '', 'content: none'], ['none', 'list-style: none'],
  ['picture', 'list-style-image: ' + picture(50, 10)], ['high picture', 'list-style-image: ' + picture(20, 60)], ['picture as content', '', 'content: ' + picture(50, 10)],
  ['text and picture', '', 'content: "ab" ' + picture(20, 40)], ['large', 'list-style-type: decimal', 'font-size: 40px; line-height: 50px'], ['small', 'list-style-type: decimal', 'font-size: 10px; line-height: 12px'],
  ['two lines', 'list-style-type: decimal', '', 'x<br>y'], ['a block first', 'list-style-type: decimal', '', '<div style="padding-top: 20px">x</div>'], ['nothing in it', 'list-style-type: decimal', '', ''],
  ['paddings', 'list-style-type: decimal; padding: 10px 0 0 15px; border: 3px solid'], ['from right to left', 'list-style-type: decimal; direction: rtl'], ['a disc at the right', 'direction: rtl'],
  ['a small disc', 'font-size: 10px'], ['a large disc', 'font-size: 40px; line-height: 50px'], ['clipped by the item', 'list-style-type: decimal; overflow: hidden'],
  ['in the item', 'list-style-type: decimal; list-style-position: inside'], ['not for a pointer', 'pointer-events: none'],
];
const span = (all) => (all.length === 0 ? 'none' : `${all[0]}-${all[all.length - 1]}`);
globalThis.placeItem = (i) => {
  const [, item, marker = '', inside = 'x'] = markerRows[i];
  document.body.style.margin = 0;
  document.body.innerHTML = `<style>ul { margin: 0; padding: 80px 0 80px 120px; font: 20px/30px monospace; width: 200px } li { ${item} } li::marker { ${marker} }</style><ul><li>${inside}</li></ul>`;
  document.body.offsetHeight;
};
globalThis.askItem = (i) => {
  const [name] = markerRows[i], li = document.querySelector('li'), box = li.getBoundingClientRect(), is_rtl = getComputedStyle(li).direction === 'rtl';
  const has = (distance, y) => document.elementFromPoint(is_rtl ? box.right + distance - 1 : box.left - distance, y) === li;
  const across = [], down = [];
  for (let d = 1; d < 110; d++) if (has(d, box.top + (name === 'a block first' ? 35 : 15))) across.push(d);
  for (let y = -20; y < 100; y++) if (has(16, box.top + y)) down.push(y);
  const size = getComputedStyle(li, '::marker');
  return `${name}: ${span(across)}, ${span(down)}, ${[size.width, size.height].map((length) => (length === 'auto' ? length : Math.round(parseFloat(length)))).join(' ')}`;
};
// In a browser: `await beside()`.
globalThis.beside = async () => {
  const out = [];
  for (let i = 0; i < markerRows.length; i++) { placeItem(i); await new Promise((done) => setTimeout(done, 50)); out.push(askItem(i)); }
  document.body.innerHTML = '';
  return out.join('\n');
};
// The number of the last item after each change: how wide its marker says that it is, in letters of 12px, and whether a point as far from the item is still on it.
globalThis.numbersThen = () => {
  document.body.innerHTML = '<style>ol { margin: 0; padding: 0 0 0 200px; font: 20px/30px monospace } .roman { list-style-type: upper-roman } .red { color: red } .off { display: none }</style><ol id=list>' + '<li>x</li>'.repeat(9) + '</ol>';
  const list = document.getElementById('list'), out = [];
  const say = (name) => {
    const last = list.lastElementChild, wide = parseFloat(getComputedStyle(last, '::marker').width), box = last.getBoundingClientRect();
    const has = (distance) => document.elementFromPoint(box.left - distance, box.top + 15) === last;
    out.push(`${name}: ${Math.round(wide / 12.04)} ${has(1)} ${has(wide - 1)} ${has(wide + 2)}`);
  };
  say('nine'); list.className = 'red'; say('red'); list.append(document.createElement('li')); say('ten'); list.start = 991; say('from 991'); list.lastElementChild.value = 7; say('its own'); list.lastElementChild.removeAttribute('value'); list.className = 'roman'; say('roman');
  list.className = ''; list.start = 1; list.firstElementChild.className = 'off'; say('nine again'); list.firstElementChild.className = ''; say('ten again'); list.firstElementChild.remove(); say('one gone'); list.style.counterReset = 'list-item 98'; say('reset');
  document.body.innerHTML = '';
  return out.join('\n');
};
