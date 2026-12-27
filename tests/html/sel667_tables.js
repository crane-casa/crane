// Where the parts of a table are (GitHub #512), in px from the box around it: "table 0,0 87.1x50 | tbody ..." for each element, and `t` for any other that is asked for.
// (tests/html/sel667_tables_test.zig; a browser runs it as it stands.) These are Chrome 160's answers in 16px monospace on Linux; Firefox 162 has the same but where a
// row says otherwise. How high letters are is what their font says (GitHub #1664): 18.6 px, 0.7 px below the top of a line of 20 px, as in Safari 27.3, where Chrome has 19 px and 0 and Firefox
// 19 px and 0.5. Safari has the tables and the cells here too, and counts the space between the cells to their rows.
globalThis.tableBoxes = (html, more) => {
  let at = document.getElementById('tableplace');
  if (!at) { at = document.createElement('div'); at.id = 'tableplace'; at.style.cssText = 'position: absolute; left: 0; top: 0; width: 600px; font: 16px/20px monospace'; document.body.append(at); }
  at.innerHTML = html; more?.(at);
  const o = at.getBoundingClientRect(), n = (v) => Math.round(v * 10) / 10, sel = 'table, caption, tr, td, th, tbody, thead, tfoot, col, colgroup, t';
  const said = [...at.querySelectorAll(sel)].map((e) => { const r = e.getBoundingClientRect(); return `${e.localName} ${n(r.left - o.left)},${n(r.top - o.top)} ${n(r.width)}x${n(r.height)}`; }).join(' | ');
  at.innerHTML = ''; return said;
};
// Each: what is on the page, what is where, and what a script does first.
globalThis.tableRows = () => {
  const T = (inner, s = '', a = '') => `<table ${a} style="${s}">${inner}</table>`, D = (display, inner, s = '') => `<t style="display: ${display}; ${s}">${inner}</t>`;
  const four = '<tr><td>aa<td>bbbb<tr><td>cccc<td>d', two = '<tr><td>aa<td>bbbb', B = (inner, w) => inner.replaceAll('<td>', `<td style="border: ${w} solid">`);
  // A <t> in `into`, by script: the parser would put it elsewhere.
  const put = (into, where, s = '', text = 'x') => (at) => { const e = document.createElement('t'); e.style.cssText = `display: block; ${s}`; e.textContent = text; at.querySelector(into)[where](e); };
  return {
    // A line break is a part of the text whatever its style says (#1540): in a table it is in a cell of nobody's, and in a group of columns it is not there.
    'a br between two words, as a cell': [D('block', 'aaaa<br style="display: table-cell">bbbb'), 't 0,0 600x40'],
    'a br as a row': [D('table', D('block', 'aa') + '<br style="display: table-row">' + D('block', 'bb')), 't 0,0 19.3x60 | t 0,0 19.3x20 | t 0,40 19.3x20'],
    'a wbr as a row': [D('table', D('block', 'aa') + '<wbr style="display: table-row">' + D('block', 'bb')), 't 0,0 19.3x60 | t 0,0 19.3x20 | t 0,40 19.3x20'],
    'a br between two cells': [D('table', D('table-row', `${D('table-cell', 'aa')}<br>${D('table-cell', 'bb')}`)), 't 0,0 38.5x20 | t 0,0 38.5x20 | t 0,0 19.3x20 | t 19.3,0 19.3x20'],
    'a wbr between two cells': [D('table', D('table-row', `${D('table-cell', 'aa')}<wbr>${D('table-cell', 'bb')}`)), 't 0,0 38.5x20 | t 0,0 38.5x20 | t 0,0 19.3x20 | t 19.3,0 19.3x20'],
    'a br as a caption': [D('table', '<br style="display: table-caption">' + D('table-row', D('table-cell', 'aa'))), 't 0,0 19.3x40 | t 0,20 19.3x20 | t 0,20 19.3x20'],
    'a wbr as a column': [D('table', D('table-column-group', '<wbr style="display: table-column; width: 50px">') + D('block', 'x')), 't 0,0 9.6x20 | t 0,0 9.6x20 | t 0,0 9.6x20'],
    'a wbr put into a group of columns': [D('table', D('table-column-group', '') + D('block', 'x')), 't 0,0 9.6x20 | t 0,0 9.6x20 | t 0,0 9.6x20', (at) => { at.getBoundingClientRect(); const e = document.createElement('wbr'); e.style.cssText = 'display: table-column; width: 50px'; at.querySelectorAll('t')[1].append(e); }],
    'a br put into a row': [D('table', D('table-row', D('table-cell', 'aa'))), 't 0,0 19.3x20 | t 0,0 19.3x20 | t 0,0 19.3x20', (at) => { at.getBoundingClientRect(); const e = document.createElement('br'); e.style.display = 'table-cell'; at.querySelectorAll('t')[1].append(e); }],
    // The table itself: its spacing, its borders and paddings, its captions.
    'the plain one': [T(four), 'table 0,0 87.1x50 | tbody 2,2 83.1x46 | tr 2,2 83.1x22 | td 2,2 40.5x22 | td 44.5,2 40.5x22 | tr 2,26 83.1x22 | td 2,26 40.5x22 | td 44.5,26 40.5x22'],
    'with borders': [T(four, 'border: 3px solid; border-spacing: 5px 7px; padding: 4px'), 'table 0,0 110.1x79 | tbody 12,14 86.1x51 | tr 12,14 86.1x22 | td 12,14 40.5x22 | td 57.5,14 40.5x22 | tr 12,43 86.1x22 | td 12,43 40.5x22 | td 57.5,43 40.5x22'],
    'a head and a foot': [T('<tfoot><tr><td>foot</tfoot><tbody><tr><td>body</tbody><thead><tr><td>head</thead>'), 'table 0,0 44.5x74 | tfoot 2,50 40.5x22 | tr 2,50 40.5x22 | td 2,50 40.5x22 | tbody 2,26 40.5x22 | tr 2,26 40.5x22 | td 2,26 40.5x22 | thead 2,2 40.5x22 | tr 2,2 40.5x22 | td 2,2 40.5x22'],
    'from right to left': [T(four, '', 'dir=rtl'), 'table 0,0 87.1x50 | tbody 2,2 83.1x46 | tr 2,2 83.1x22 | td 44.5,2 40.5x22 | td 2,2 40.5x22 | tr 2,26 83.1x22 | td 44.5,26 40.5x22 | td 2,26 40.5x22'],
    'by attributes': [T(two, '', 'cellpadding=5 cellspacing=3 border=1'), 'table 0,0 92.8x40 | tbody 4,4 84.8x32 | tr 4,4 84.8x32 | td 4,4 31.3x32 | td 38.3,4 50.5x32'],
    'with margins': [T('<tr><td>aa', 'margin: 10px auto'), 'table 287.4,10 25.3x26 | tbody 289.4,12 21.3x22 | tr 289.4,12 21.3x22 | td 289.4,12 21.3x22'],
    'in a cell': [T(`<tr><td>${T('<tr><td>aa<td>b')}<td>c`), 'table 0,0 58.5x32 | tbody 2,2 54.5x28 | tr 2,2 54.5x28 | td 2,2 40.9x28 | table 3,3 38.9x26 | tbody 5,5 34.9x22 | tr 5,5 34.9x22 | td 5,5 21.3x22 | td 28.3,5 11.6x22 | td 44.9,2 11.6x28'],
    'a caption': [T(`<caption>title of all</caption>${two}`), 'table 0,0 67.8x66 | caption 0,0 67.8x40 | tbody 2,42 63.8x22 | tr 2,42 63.8x22 | td 2,42 21.3x22 | td 25.3,42 40.5x22'],
    'a caption below': [T(`<caption style="caption-side: bottom; padding: 2px">title</caption>${two}`, 'border: 3px solid'), 'table 0,0 73.8x56 | caption 0,32 73.8x24 | tbody 5,5 63.8x22 | tr 5,5 63.8x22 | td 5,5 21.3x22 | td 28.3,5 40.5x22'],
    'a caption with margins': [T('<caption style="margin: 3px 5px 7px 9px">title</caption><tr><td>aaaaaaaa<td>bbbb', 'border: 3px solid'), 'table 0,0 131.6x62 | caption 9,3 117.6x20 | tbody 5,35 121.6x22 | tr 5,35 121.6x22 | td 5,35 79.1x22 | td 86.1,35 40.5x22', null, 'Firefox: the margins are outside of the table'],
    'a caption that is wider': [T('<caption>internationalization of it</caption><tr><td>aa'), 'table 0,0 192.7x66 | caption 0,0 192.7x40 | tbody 2,42 188.7x22 | tr 2,42 188.7x22 | td 2,42 188.7x22', null, 'Firefox: the cells are no wider for it'],
    'a caption with a width that is wider': [T('<caption style="width: 200px">t</caption><tr><td>aaaaaaaa'), 'table 0,0 200x46 | caption 0,0 200x20 | tbody 2,22 196x22 | tr 2,22 196x22 | td 2,22 196x22', null, 'Firefox: the cells are no wider for it'],
    'a caption that is wider than a width': [T('<caption>tttttttttttttttttttt</caption><tr><td>aa', 'width: 50px'), 'table 0,0 192.7x46 | caption 0,0 192.7x20 | tbody 2,22 188.7x22 | tr 2,22 188.7x22 | td 2,22 188.7x22', null, 'Firefox: the cells are no wider for it'],
    'two captions': [T(`<caption>one</caption><caption>two</caption>${two}`), 'table 0,0 67.8x66 | caption 0,0 67.8x20 | caption 0,20 67.8x20 | tbody 2,42 63.8x22 | tr 2,42 63.8x22 | td 2,42 21.3x22 | td 25.3,42 40.5x22', null, 'Firefox: the first alone'],
    'a caption with a width': [T('<caption style="width: 30px">a b c d</caption><tr><td>aaaaaaaa<td>bbbb'), 'table 0,0 125.6x66 | caption 0,0 30x40 | tbody 2,42 121.6x22 | tr 2,42 121.6x22 | td 2,42 79.1x22 | td 83.1,42 40.5x22'],
    'a caption in percent': [T('<caption style="width: 50%">t</caption><tr><td>aaaaaaaa'), 'table 0,0 83.1x46 | caption 0,0 41.5x20 | tbody 2,22 79.1x22 | tr 2,22 79.1x22 | td 2,22 79.1x22', null, 'Firefox: of what the table is in'],
    'a caption in the middle': [T('<caption style="width: 30px; margin: auto">t</caption><tr><td>aaaaaaaa'), 'table 0,0 83.1x46 | caption 26.5,0 30x20 | tbody 2,22 79.1x22 | tr 2,22 79.1x22 | td 2,22 79.1x22'],
    'margins and a caption': [T('<caption>title</caption><tr><td>aaaaaaaa', 'margin: 10px 20px') + '<t style="display: block">x</t>', 'table 20,10 83.1x46 | caption 20,10 83.1x20 | tbody 22,32 79.1x22 | tr 22,32 79.1x22 | td 22,32 79.1x22 | t 0,66 600x20'],
    // Its columns.
    'cols': [T(`<col style="width: 50px"><col>${four}`), 'table 0,0 96.5x50 | colgroup 2,2 92.5x46 | col 2,2 50x46 | col 54,2 40.5x46 | tbody 2,2 92.5x46 | tr 2,2 92.5x22 | td 2,2 50x22 | td 54,2 40.5x22 | tr 2,26 92.5x22 | td 2,26 50x22 | td 54,26 40.5x22'],
    'a colgroup': [T(`<colgroup><col><col style="width: 70px"></colgroup>${two}`), 'table 0,0 97.3x26 | colgroup 2,2 93.3x22 | col 2,2 21.3x22 | col 25.3,2 70x22 | tbody 2,2 93.3x22 | tr 2,2 93.3x22 | td 2,2 21.3x22 | td 25.3,2 70x22'],
    'a colgroup with a width': [T(`<colgroup style="width: 60px"><col><col style="width: 70px"></colgroup>${two}<td>c`), 'table 0,0 149.6x26 | colgroup 2,2 132x22 | col 2,2 60x22 | col 64,2 70x22 | tbody 2,2 145.6x22 | tr 2,2 145.6x22 | td 2,2 60x22 | td 64,2 70x22 | td 136,2 11.6x22'],
    'a colgroup with a width attribute': [T('<colgroup width="100px"></colgroup><colgroup width=50 span=2></colgroup><tr><td>x<td>y<td>z'), 'table 0,0 208x26 | colgroup 2,2 100x22 | colgroup 104,2 102x22 | tbody 2,2 204x22 | tr 2,2 204x22 | td 2,2 100x22 | td 104,2 50x22 | td 156,2 50x22'],
    'a colgroup with a span': [T(`<colgroup span=2 style="width: 70px"></colgroup>${two}<td>c`), 'table 0,0 159.6x26 | colgroup 2,2 142x22 | tbody 2,2 155.6x22 | tr 2,2 155.6x22 | td 2,2 70x22 | td 74,2 70x22 | td 146,2 11.6x22'],
    'columns nobody uses': [T('<col><col><col style="width: 50px"><tr><td>aa'), 'table 0,0 77.3x26 | colgroup 2,2 73.3x22 | col 2,2 21.3x22 | col 23.3,2 0x0 | col 25.3,2 50x22 | tbody 2,2 73.3x22 | tr 2,2 73.3x22 | td 2,2 21.3x22', null, 'Firefox: the second one is after the spacing'],
    'fewer cells': [T('<tr><td>a<td>b<td>c<tr><td>d'), 'table 0,0 42.9x50 | tbody 2,2 38.9x46 | tr 2,2 38.9x22 | td 2,2 11.6x22 | td 15.6,2 11.6x22 | td 29.3,2 11.6x22 | tr 2,26 38.9x22 | td 2,26 11.6x22'],
    'a cell over two columns': [T('<tr><td colspan=2>aaaaaaaaaa<tr><td>b<td>ccc'), 'table 0,0 102.3x50 | tbody 2,2 98.3x46 | tr 2,2 98.3x22 | td 2,2 98.3x22 | tr 2,26 98.3x22 | td 2,26 26.3x22 | td 30.3,26 70x22'],
    'a cell over nothing': [T('<tr><td colspan=5>aa'), 'table 0,0 25.3x26 | tbody 2,2 21.3x22 | tr 2,2 21.3x22 | td 2,2 21.3x22'],
    'cells over nothing': [T('<tr><td colspan=5>aa<td>b<tr><td colspan=3>c<td colspan=3>d'), 'table 0,0 38.9x50 | tbody 2,2 34.9x46 | tr 2,2 34.9x22 | td 2,2 21.3x22 | td 25.3,2 11.6x22 | tr 2,26 34.9x22 | td 2,26 19.3x22 | td 23.3,26 13.6x22'],
    'a width': [T(four, 'width: 300px'), 'table 0,0 300x50 | tbody 2,2 296x46 | tr 2,2 296x22 | td 2,2 147x22 | td 151,2 147x22 | tr 2,26 296x22 | td 2,26 147x22 | td 151,26 147x22'],
    'a width in percent': [T(four, 'width: 50%'), 'table 0,0 300x50 | tbody 2,2 296x46 | tr 2,2 296x22 | td 2,2 147x22 | td 151,2 147x22 | tr 2,26 296x22 | td 2,26 147x22 | td 151,26 147x22'],
    'a width that is too narrow': [T('<tr><td>aaa aaa aaa<td>bbbb bbbb', 'width: 100px'), 'table 0,0 100x66 | tbody 2,2 96x62 | tr 2,2 96x62 | td 2,2 44.8x62 | td 48.8,2 49.2x62'],
    'a least width': [T(four, 'min-width: 200px'), 'table 0,0 200x50 | tbody 2,2 196x46 | tr 2,2 196x22 | td 2,2 97x22 | td 101,2 97x22 | tr 2,26 196x22 | td 2,26 97x22 | td 101,26 97x22'],
    'a largest width': [T('<tr><td>aaa aaa aaa<td>bbbb bbbb', 'max-width: 100px'), 'table 0,0 100x66 | tbody 2,2 96x62 | tr 2,2 96x62 | td 2,2 44.8x62 | td 48.8,2 49.2x62'],
    'a largest width that is too narrow': [T('<tr><td>aaa aaa aaa<td>bbbb bbbb', 'max-width: 30px'), 'table 0,0 77.4x66 | tbody 2,2 73.4x62 | tr 2,2 73.4x62 | td 2,2 30.9x62 | td 34.9,2 40.5x62'],
    'widths by name': [['min-content', 'max-content', 'fit-content'].map((w) => T('<tr><td>aaa aaa<td>bb', `width: ${w}`)).join(''), 'table 0,0 58.2x46 | tbody 2,2 54.2x42 | tr 2,2 54.2x42 | td 2,2 30.9x42 | td 34.9,2 21.3x42 | table 0,46 96.7x26 | tbody 2,48 92.7x22 | tr 2,48 92.7x22 | td 2,48 69.4x22 | td 73.4,48 21.3x22 | table 0,72 96.7x26 | tbody 2,74 92.7x22 | tr 2,74 92.7x22 | td 2,74 69.4x22 | td 73.4,74 21.3x22'],
    'cells in percent': [T('<tr><td style="width: 30%">aa<td>bbbb<td>cc', 'width: 300px'), 'table 0,0 300x26 | tbody 2,2 296x22 | tr 2,2 296x22 | td 2,2 87.6x22 | td 91.6,2 134.1x22 | td 227.7,2 70.3x22'],
    'cells in percent, no width': [T('<tr><td style="width: 30%">aa<td>bbbb<td>cc'), 'table 0,0 96.3x26 | tbody 2,2 92.3x22 | tr 2,2 92.3x22 | td 2,2 26.5x22 | td 30.5,2 40.5x22 | td 73,2 21.3x22'],
    'more than all in percent': [T('<tr><td style="width: 60%">aa<td style="width: 60%">b<td>c', 'width: 300px'), 'table 0,0 300x26 | tbody 2,2 296x22 | tr 2,2 296x22 | td 2,2 168.3x22 | td 172.3,2 112.1x22 | td 286.4,2 11.6x22'],
    'all in percent': [T('<tr><td style="width: 100%">aa<td>b', 'width: 300px'), 'table 0,0 300x26 | tbody 2,2 296x22 | tr 2,2 296x22 | td 2,2 282.4x22 | td 286.4,2 11.6x22'],
    'all in percent, no width': [T('<tr><td style="width: 100%">aa<td>b'), 'table 0,0 600x26 | tbody 2,2 596x22 | tr 2,2 596x22 | td 2,2 582.4x22 | td 586.4,2 11.6x22'],
    'a cell with a width': [T('<tr><td style="width: 100px">aa<td>bbbb<td>cc', 'width: 300px'), 'table 0,0 300x26 | tbody 2,2 296x22 | tr 2,2 296x22 | td 2,2 102x22 | td 106,2 124.6x22 | td 232.6,2 65.4x22'],
    'all cells with widths': [T('<tr><td style="width: 50px">aa<td style="width: 100px">bbbb', 'width: 300px'), 'table 0,0 300x26 | tbody 2,2 296x22 | tr 2,2 296x22 | td 2,2 99.3x22 | td 103.3,2 194.7x22'],
    'a cell with a least width': [T('<tr><td style="min-width: 100px; width: 50px">aa<td>bbbb'), 'table 0,0 148.5x26 | tbody 2,2 144.5x22 | tr 2,2 144.5x22 | td 2,2 102x22 | td 106,2 40.5x22'],
    'a cell with a largest width': [T('<tr><td style="max-width: 30px">aa aa aa<td>bbbb'), 'table 0,0 78.5x66 | tbody 2,2 74.5x62 | tr 2,2 74.5x62 | td 2,2 32x62 | td 36,2 40.5x62'],
    'a cell with a largest width and one word': [T('<tr><td style="max-width: 30px">aaaaaaaa<td>bbbb'), 'table 0,0 78.5x26 | tbody 2,2 74.5x22 | tr 2,2 74.5x22 | td 2,2 32x22 | td 36,2 40.5x22'],
    'a cell with a border box': [T('<tr><td style="width: 100px; height: 40px; box-sizing: border-box; padding: 10px">aa<td>bbbb'), 'table 0,0 146.5x44 | tbody 2,2 142.5x40 | tr 2,2 142.5x40 | td 2,2 100x40 | td 104,2 40.5x40'],
    'a cell without room for its border': [T('<tr><td style="border: 10px solid; width: 5px; box-sizing: border-box"><td>b'), 'table 0,0 39.6x26 | tbody 2,2 35.6x22 | tr 2,2 35.6x22 | td 2,2 22x22 | td 26,2 11.6x22'],
    'a cell with margins': [T('<tr><td style="margin: 20px">aa<td>b'), 'table 0,0 38.9x26 | tbody 2,2 34.9x22 | tr 2,2 34.9x22 | td 2,2 21.3x22 | td 25.3,2 11.6x22'],
    'a cell that is calculated': [T('<tr><td style="width: calc(50% - 10px)">aa<td>b', 'width: 300px'), 'table 0,0 300x26 | tbody 2,2 296x22 | tr 2,2 296x22 | td 2,2 190x22 | td 194,2 104x22'],
    'paddings in percent': [T('<tr><td style="padding: 10%">aa<td>bbbb', 'width: 300px'), 'table 0,0 300x83.2 | tbody 2,2 296x79.2 | tr 2,2 296x79.2 | td 2,2 94.7x79.2 | td 98.7,2 199.3x79.2', null, 'Chrome: of the row across, and of the table for how high the cell is: 80'],
    'paddings in percent of a row': [T(`<tr><td style="padding: 30%">${D('block', '', 'width: 20px; height: 20px')}`, 'width: 120px; border-spacing: 10px'), 'table 0,0 120x100 | tbody 10,10 100x80 | tr 10,10 100x80 | td 10,10 100x80 | t 40,40 20x20', null, 'Chrome: 92 high, as above'],
    'paddings that are wider than their cell': [T(`<tr><td style="border: 10px solid; padding: 30%">${D('block', '', 'width: 20px; height: 20px')}<td style="border: 10px solid; padding: 30%">${D('block', '', 'width: 20px; height: 20px')}`, 'border-spacing: 0'), 'table 0,0 80x88 | tbody 0,0 80x88 | tr 0,0 80x88 | td 0,0 40x88 | t 34,34 20x20 | td 40,0 40x88 | t 74,34 20x20'],
    'paddings of the table in percent': [T(two, 'padding: 10%'), 'table 0,0 187.8x146 | tbody 62,62 63.8x22 | tr 62,62 63.8x22 | td 62,62 21.3x22 | td 85.3,62 40.5x22'],
    'a wide cell in percent': [T('<tr><td colspan=2 style="width: 60%">aa<td>b<tr><td>c<td>dddd<td>e', 'width: 300px'), 'table 0,0 300x50 | tbody 2,2 296x46 | tr 2,2 296x22 | td 2,2 177.2x22 | td 181.2,2 116.8x22 | tr 2,26 296x22 | td 2,26 39.1x22 | td 43.1,26 136.1x22 | td 181.2,26 116.8x22'],
    'a wide cell with a width': [T('<tr><td colspan=2 style="width: 200px">aa<td>b<tr><td>c<td>dddd<td>e'), 'table 0,0 219.6x50 | tbody 2,2 215.6x46 | tr 2,2 215.6x22 | td 2,2 202x22 | td 206,2 11.6x22 | tr 2,26 215.6x22 | td 2,26 44.6x22 | td 48.6,26 155.4x22 | td 206,26 11.6x22'],
    'a wide cell with a width over one': [T('<tr><td colspan=2 style="width: 200px">aa<td>b<tr><td style="width: 20px">c<td>dddd<td>e'), 'table 0,0 219.6x50 | tbody 2,2 215.6x46 | tr 2,2 215.6x22 | td 2,2 202x22 | td 206,2 11.6x22 | tr 2,26 215.6x22 | td 2,26 22x22 | td 26,26 178x22 | td 206,26 11.6x22'],
    'a full one in a float': [`<t style="float: left">${T(two, 'width: 100%')}</t>`, 't 0,0 67.8x26 | table 0,0 67.8x26 | tbody 2,2 63.8x22 | tr 2,2 63.8x22 | td 2,2 21.3x22 | td 25.3,2 40.5x22'],
    // `table-layout: fixed`
    'fixed': [T('<tr><td style="width: 50px">aaaaaaaaaa<td>bbbb<td>cc', 'width: 300px; table-layout: fixed'), 'table 0,0 300x26 | tbody 2,2 296x22 | tr 2,2 296x22 | td 2,2 52x22 | td 56,2 120x22 | td 178,2 120x22'],
    'fixed in percent': [T('<tr><td style="width: 20%">aaaaaaaaaa<td>bbbb<td>cc', 'width: 300px; table-layout: fixed'), 'table 0,0 300x26 | tbody 2,2 296x22 | tr 2,2 296x22 | td 2,2 60.4x22 | td 64.4,2 115.8x22 | td 182.2,2 115.8x22'],
    'fixed without a width': [T('<tr><td style="width: 50px">aaaaaaaaaa<td>bbbb<td>cc', 'table-layout: fixed'), 'table 0,0 168.1x26 | tbody 2,2 164.1x22 | tr 2,2 164.1x22 | td 2,2 98.3x22 | td 102.3,2 40.5x22 | td 144.9,2 21.3x22'],
    'fixed with a wide cell': [T('<tr><td colspan=2 style="width: 200px">aa<td>b<tr><td>c<td>dddd<td>e', 'table-layout: fixed; width: 400px'), 'table 0,0 400x50 | tbody 2,2 396x46 | tr 2,2 396x22 | td 2,2 202x22 | td 206,2 192x22 | tr 2,26 396x22 | td 2,26 100x22 | td 104,26 100x22 | td 206,26 192x22'],
    'fixed with a wide cell in percent': [T('<tr><td colspan=2 style="width: 60%">aa<td>b<tr><td>c<td>dddd<td>e', 'table-layout: fixed; width: 400px'), 'table 0,0 400x50 | tbody 2,2 396x46 | tr 2,2 396x22 | td 2,2 237.2x22 | td 241.2,2 156.8x22 | tr 2,26 396x22 | td 2,26 117.6x22 | td 121.6,26 117.6x22 | td 241.2,26 156.8x22'],
    'fixed with cols': [T('<col style="width: 100px"><col><col style="width: 25%"><tr><td>aa<td>b<td>c', 'table-layout: fixed; width: 400px'), 'table 0,0 400x26 | colgroup 2,2 396x22 | col 2,2 100x22 | col 104,2 194x22 | col 300,2 98x22 | tbody 2,2 396x22 | tr 2,2 396x22 | td 2,2 100x22 | td 104,2 194x22 | td 300,2 98x22'],
    'fixed with too much': [T('<col style="width: 300px"><col style="width: 200px"><tr><td>aa<td>b', 'table-layout: fixed; width: 400px'), 'table 0,0 506x26 | colgroup 2,2 502x22 | col 2,2 300x22 | col 304,2 200x22 | tbody 2,2 502x22 | tr 2,2 502x22 | td 2,2 300x22 | td 304,2 200x22'],
    'fixed with too little': [T('<col style="width: 50px"><col style="width: 100px"><tr><td>aa<td>b', 'table-layout: fixed; width: 400px'), 'table 0,0 400x26 | colgroup 2,2 396x22 | col 2,2 131.3x22 | col 135.3,2 262.7x22 | tbody 2,2 396x22 | tr 2,2 396x22 | td 2,2 131.3x22 | td 135.3,2 262.7x22'],
    'fixed and full': [T('<tr><td>aa<td>bbbbbbbbbb', 'table-layout: fixed; width: 100%'), 'table 0,0 600x26 | tbody 2,2 596x22 | tr 2,2 596x22 | td 2,2 297x22 | td 301,2 297x22'],
    'fixed and full in a float': [`<t style="float: left">${T('<tr><td>aa<td>bbbbbbbbbb', 'table-layout: fixed; width: 100%')}</t>`, 't 0,0 600x26 | table 0,0 600x26 | tbody 2,2 596x22 | tr 2,2 596x22 | td 2,2 297x22 | td 301,2 297x22'],
    'fixed with more cells below': [T('<tr><td>aa<tr><td>b<td>c<td>d', 'table-layout: fixed; width: 400px'), 'table 0,0 400x50 | tbody 2,2 396x46 | tr 2,2 396x22 | td 2,2 130.7x22 | tr 2,26 396x22 | td 2,26 130.7x22 | td 134.7,26 130.7x22 | td 267.3,26 130.7x22'],
    // Its rows.
    'a height': [T(four, 'height: 200px'), 'table 0,0 87.1x200 | tbody 2,2 83.1x196 | tr 2,2 83.1x97 | td 2,2 40.5x97 | td 44.5,2 40.5x97 | tr 2,101 83.1x97 | td 2,101 40.5x97 | td 44.5,101 40.5x97'],
    'a height with borders': [T(four, 'height: 200px; padding: 10px; border: 5px solid'), 'table 0,0 117.1x200 | tbody 17,17 83.1x166 | tr 17,17 83.1x82 | td 17,17 40.5x82 | td 59.5,17 40.5x82 | tr 17,101 83.1x82 | td 17,101 40.5x82 | td 59.5,101 40.5x82'],
    'a height and a caption': [T(`<caption>title</caption>${four}`, 'height: 200px'), 'table 0,0 87.1x220 | caption 0,0 87.1x20 | tbody 2,22 83.1x196 | tr 2,22 83.1x97 | td 2,22 40.5x97 | td 44.5,22 40.5x97 | tr 2,121 83.1x97 | td 2,121 40.5x97 | td 44.5,121 40.5x97'],
    'a least height': [T(four, 'min-height: 100px'), 'table 0,0 87.1x100 | tbody 2,2 83.1x96 | tr 2,2 83.1x47 | td 2,2 40.5x47 | td 44.5,2 40.5x47 | tr 2,51 83.1x47 | td 2,51 40.5x47 | td 44.5,51 40.5x47'],
    'a ratio': [T('<tr><td>x', 'width: 200px; aspect-ratio: 2'), 'table 0,0 200x100 | tbody 2,2 196x96 | tr 2,2 196x96 | td 2,2 196x96'],
    'a ratio, and a least height that says nothing of the width': [T('<tr><td>x', 'width: 40px; min-height: 40px; aspect-ratio: 3 / 2'), 'table 0,0 40x40 | tbody 2,2 36x36 | tr 2,2 36x36 | td 2,2 36x36'],
    'a ratio, and a width that is less than its columns need': [T('<tr><td>aaa', 'width: 10px; min-height: 40px; aspect-ratio: 1'), 'table 0,0 34.9x40 | tbody 2,2 30.9x36 | tr 2,2 30.9x36 | td 2,2 30.9x36'],
    'a ratio of a height that is too little for its columns': [T('<tr><td>aaa', 'height: 20px; aspect-ratio: 1; max-width: min-content'), 'table 0,0 34.9x26 | tbody 2,2 30.9x22 | tr 2,2 30.9x22 | td 2,2 30.9x22'],
    'a ratio of a least width by its columns': [T('<tr><td>aaa', 'height: 20px; aspect-ratio: 1; min-width: min-content'), 'table 0,0 34.9x26 | tbody 2,2 30.9x22 | tr 2,2 30.9x22 | td 2,2 30.9x22'],
    'a ratio, and a largest height that is too little for its columns': [T('<tr><td>aaa', 'max-height: 10px; aspect-ratio: 1'), 'table 0,0 34.9x26 | tbody 2,2 30.9x22 | tr 2,2 30.9x22 | td 2,2 30.9x22'],
    'a ratio of a height, in a float': ['<t style="float: left; display: block">' + T('<tr><td>aaa', 'height: 20px; aspect-ratio: 1') + '</t>', 't 0,0 34.9x26 | table 0,0 34.9x26 | tbody 2,2 30.9x22 | tr 2,2 30.9x22 | td 2,2 30.9x22'],
    'a ratio, and a least height, in a float': ['<t style="float: left; display: block">' + T('<tr><td>aaa', 'width: 40px; min-height: 60px; aspect-ratio: 1') + '</t>', 't 0,0 40x60 | table 0,0 40x60 | tbody 2,2 36x56 | tr 2,2 36x56 | td 2,2 36x56', null, 'Chrome: the float is 60px wide.'],
    'a ratio in a flex container': ['<t style="display: flex">' + T('<tr><td>aaa', 'height: 20px; aspect-ratio: 1') + '</t>', 't 0,0 600x26 | table 0,0 34.9x26 | tbody 2,2 30.9x22 | tr 2,2 30.9x22 | td 2,2 30.9x22'],
    'a ratio, positioned': ['<t style="display: block; position: relative">' + T('<tr><td>aaa', 'position: absolute; height: 20px; aspect-ratio: 1') + '</t>', 't 0,0 600x0 | table 0,0 34.9x26 | tbody 2,2 30.9x22 | tr 2,2 30.9x22 | td 2,2 30.9x22'],
    'a ratio, and a cell in percent': [T('<tr><td style="height: 30%">x<tr><td>x', 'width: 200px; aspect-ratio: 2'), 'table 0,0 200x100 | tbody 2,2 196x96 | tr 2,2 196x28.8 | td 2,2 196x28.8 | tr 2,32.8 196x65.2 | td 2,32.8 196x65.2', null, 'Firefox: 28.2 and 65.8'],
    'a row that nothing is left for': [T(['auto', 'hidden'].map((o) => `<tr><td style="padding: 0">${D('block', D('block', '', 'height: 100px'), `height: 100%; overflow: ${o}`)}`).join(''), 'width: 100px; height: 100px; border-spacing: 0'), 'table 0,0 100x100 | tbody 0,0 100x100 | tr 0,0 100x0 | td 0,0 100x0 | t 0,0 100x0 | t 0,0 100x100 | tr 0,0 100x100 | td 0,0 100x100 | t 0,0 100x100 | t 0,0 100x100', null, 'Firefox: as high as what is in it; Chrome 85 px beside a scroll bar'],
    'a largest height': [T(four, 'max-height: 20px'), 'table 0,0 87.1x50 | tbody 2,2 83.1x46 | tr 2,2 83.1x22 | td 2,2 40.5x22 | td 44.5,2 40.5x22 | tr 2,26 83.1x22 | td 2,26 40.5x22 | td 44.5,26 40.5x22'],
    'a height above the largest': [T(four, 'height: 200px; max-height: 100px'), 'table 0,0 87.1x100 | tbody 2,2 83.1x96 | tr 2,2 83.1x47 | td 2,2 40.5x47 | td 44.5,2 40.5x47 | tr 2,51 83.1x47 | td 2,51 40.5x47 | td 44.5,51 40.5x47'],
    'a full height': [`<t style="display: block; height: 150px">${T(two, 'height: 100%')}</t>`, 't 0,0 600x150 | table 0,0 67.8x150 | tbody 2,2 63.8x146 | tr 2,2 63.8x146 | td 2,2 21.3x146 | td 25.3,2 40.5x146'],
    'a full height and a caption': [`<t style="display: block; height: 150px">${T(`<caption>title</caption>${two}`, 'height: 100%')}</t>`, 't 0,0 600x150 | table 0,0 67.8x170 | caption 0,0 67.8x20 | tbody 2,22 63.8x146 | tr 2,22 63.8x146 | td 2,22 21.3x146 | td 25.3,22 40.5x146'],
    'rows with heights': [T('<tr style="height: 40px"><td>aa<tr><td style="height: 50px">cccc<tr><td>e'), 'table 0,0 44.5x122 | tbody 2,2 40.5x118 | tr 2,2 40.5x40 | td 2,2 40.5x40 | tr 2,44 40.5x52 | td 2,44 40.5x52 | tr 2,98 40.5x22 | td 2,98 40.5x22'],
    'rows with heights in a height': [T('<tr style="height: 40px"><td>aa<tr><td>cccc<tr><td>e', 'height: 200px'), 'table 0,0 44.5x200 | tbody 2,2 40.5x196 | tr 2,2 40.5x40 | td 2,2 40.5x40 | tr 2,44 40.5x76 | td 2,44 40.5x76 | tr 2,122 40.5x76 | td 2,122 40.5x76'],
    'a row in percent': [T('<tr style="height: 50%"><td>aa<tr><td>cccc<tr><td>e', 'height: 200px'), 'table 0,0 44.5x200 | tbody 2,2 40.5x196 | tr 2,2 40.5x98 | td 2,2 40.5x98 | tr 2,102 40.5x47 | td 2,102 40.5x47 | tr 2,151 40.5x47 | td 2,151 40.5x47', null, 'Firefox: of the rows without what is between them'],
    'a cell in percent down': [T('<tr><td style="height: 50%">a<td>b<tr><td>c', 'height: 200px'), 'table 0,0 29.3x200 | tbody 2,2 25.3x196 | tr 2,2 25.3x98 | td 2,2 11.6x98 | td 15.6,2 11.6x98 | tr 2,102 25.3x96 | td 2,102 11.6x96', null, 'Firefox: the same'],
    'a cell in percent down, no height': [T('<tr><td style="height: 50%">a<td>b<tr><td>c'), 'table 0,0 29.3x50 | tbody 2,2 25.3x46 | tr 2,2 25.3x22 | td 2,2 11.6x22 | td 15.6,2 11.6x22 | tr 2,26 25.3x22 | td 2,26 11.6x22'],
    'a cell with a least height': [T('<tr><td style="min-height: 50px">aa<td>bbbb'), 'table 0,0 67.8x26 | tbody 2,2 63.8x22 | tr 2,2 63.8x22 | td 2,2 21.3x22 | td 25.3,2 40.5x22'],
    'a cell with a largest height': [T('<tr><td style="max-height: 10px; height: 50px">aa<td>bbbb'), 'table 0,0 67.8x56 | tbody 2,2 63.8x52 | tr 2,2 63.8x52 | td 2,2 21.3x52 | td 25.3,2 40.5x52'],
    'a height that is calculated': [T('<tr><td style="height: calc(20px + 1em)">aa<td>b'), 'table 0,0 38.9x42 | tbody 2,2 34.9x38 | tr 2,2 34.9x38 | td 2,2 21.3x38 | td 25.3,2 11.6x38'],
    'a group with a height': [T('<tbody style="height: 100px"><tr><td>aa<tr><td>b</tbody><tbody><tr><td>c'), 'table 0,0 25.3x128 | tbody 2,2 21.3x100 | tr 2,2 21.3x49 | td 2,2 21.3x49 | tr 2,53 21.3x49 | td 2,53 21.3x49 | tbody 2,104 21.3x22 | tr 2,104 21.3x22 | td 2,104 21.3x22'],
    'groups with heights in a height': [T('<thead><tr><td>h</thead><tbody style="height: 60px"><tr><td>aa<tr><td>b</tbody><tbody><tr><td>c</tbody><tfoot><tr><td>f</tfoot>', 'height: 300px'), 'table 0,0 25.3x300 | thead 2,2 21.3x22 | tr 2,2 21.3x22 | td 2,2 21.3x22 | tbody 2,26 21.3x60 | tr 2,26 21.3x29 | td 2,26 21.3x29 | tr 2,57 21.3x29 | td 2,57 21.3x29 | tbody 2,88 21.3x186 | tr 2,88 21.3x186 | td 2,88 21.3x186 | tfoot 2,276 21.3x22 | tr 2,276 21.3x22 | td 2,276 21.3x22'],
    'groups in percent': [T('<tbody style="height: 50%"><tr><td>aa</tbody><tbody style="height: 25%"><tr><td>c</tbody>', 'height: 300px'), 'table 0,0 25.3x300 | tbody 2,2 21.3x196 | tr 2,2 21.3x196 | td 2,2 21.3x196 | tbody 2,200 21.3x98 | tr 2,200 21.3x98 | td 2,200 21.3x98'],
    'an empty row': [T('<tr></tr><tr><td>a'), 'table 0,0 15.6x28 | tbody 2,2 11.6x24 | tr 2,2 11.6x0 | tr 2,4 11.6x22 | td 2,4 11.6x22'],
    'an empty cell': [T('<tr><td></td><td>a</td>'), 'table 0,0 19.6x26 | tbody 2,2 15.6x22 | tr 2,2 15.6x22 | td 2,2 2x22 | td 6,2 11.6x22'],
    'an empty group': [T('<tbody></tbody><tbody><tr><td>a'), 'table 0,0 15.6x26 | tbody 2,0 11.6x0 | tbody 2,2 11.6x22 | tr 2,2 11.6x22 | td 2,2 11.6x22', null, 'Firefox: there is spacing around it'],
    'an empty group with a height': [T('<tbody style="height: 50px"></tbody><tbody><tr><td>a'), 'table 0,0 15.6x76 | tbody 2,0 11.6x50 | tbody 2,52 11.6x22 | tr 2,52 11.6x22 | td 2,52 11.6x22', null, 'Firefox: it has none'],
    'a cell over two rows': [T('<tr><td rowspan=2>a<br>a<br>a<br>a<td>b<tr><td>c'), 'table 0,0 29.3x86 | tbody 2,2 25.3x82 | tr 2,2 25.3x40 | td 2,2 11.6x82 | td 15.6,2 11.6x40 | tr 2,44 25.3x40 | td 15.6,44 11.6x40'],
    'a cell over all that come': [T('<tr><td rowspan=0>a<td>b<tr><td>c<tr><td>d'), 'table 0,0 29.3x74 | tbody 2,2 25.3x70 | tr 2,2 25.3x22 | td 2,2 11.6x70 | td 15.6,2 11.6x22 | tr 2,26 25.3x22 | td 15.6,26 11.6x22 | tr 2,50 25.3x22 | td 15.6,50 11.6x22'],
    'a cell over more than there are': [T('<tbody><tr><td rowspan=5>a<td>b<tr><td>c</tbody><tbody><tr><td>d<td>e'), 'table 0,0 29.3x74 | tbody 2,2 25.3x46 | tr 2,2 25.3x22 | td 2,2 11.6x46 | td 15.6,2 11.6x22 | tr 2,26 25.3x22 | td 15.6,26 11.6x22 | tbody 2,50 25.3x22 | tr 2,50 25.3x22 | td 2,50 11.6x22 | td 15.6,50 11.6x22'],
    'a tall cell over rows with heights': [T('<tr style="height: 30px"><td rowspan=2 style="height: 200px">a<td>b<tr><td>c'), 'table 0,0 29.3x206 | tbody 2,2 25.3x202 | tr 2,2 25.3x30 | td 2,2 11.6x202 | td 15.6,2 11.6x30 | tr 2,34 25.3x170 | td 15.6,34 11.6x170'],
    'two tall cells': [T('<tr><td rowspan=2 style="height: 100px">a<td>b<td rowspan=3 style="height: 200px">x<tr><td>c<tr><td>d<td>e'), 'table 0,0 42.9x206 | tbody 2,2 38.9x202 | tr 2,2 38.9x81.1 | td 2,2 11.6x164.3 | td 15.6,2 11.6x81.1 | td 29.3,2 11.6x202 | tr 2,85.1 38.9x81.1 | td 15.6,85.1 11.6x81.1 | tr 2,168.3 38.9x35.7 | td 2,168.3 11.6x35.7 | td 15.6,168.3 11.6x35.7'],
    'tall and wide cells': [T('<tr><td rowspan=2 colspan=2>a<br>a<br>a<td>b<tr><td>c<tr><td>d<td colspan=2 rowspan=2>eeeeeeeeee<tr><td>f<tr><td>g<td>h<td>i'), 'table 0,0 116x138 | tbody 2,2 112x134 | tr 2,2 112x30 | td 2,2 61.8x62 | td 65.8,2 48.2x30 | tr 2,34 112x30 | td 65.8,34 48.2x30 | tr 2,66 112x22 | td 2,66 11.6x22 | td 15.6,66 98.3x46 | tr 2,90 112x22 | td 2,90 11.6x22 | tr 2,114 112x22 | td 2,114 11.6x22 | td 15.6,114 48.2x22 | td 65.8,114 48.2x22'],
    // Where the contents of a cell are.
    'vertical-align': [T(`<tr>${['top; height: 60px', 'middle', 'bottom', 'baseline'].map((v) => `<td style="vertical-align: ${v}"><t>a</t>`).join('')}`), 'table 0,0 56.5x66 | tbody 2,2 52.5x62 | tr 2,2 52.5x62 | td 2,2 11.6x62 | t 3,3.7 9.6x18.6 | td 15.6,2 11.6x62 | t 16.6,23.7 9.6x18.6 | td 29.3,2 11.6x62 | t 30.3,43.7 9.6x18.6 | td 42.9,2 11.6x62 | t 43.9,3.7 9.6x18.6'],
    'baselines': [T('<tr style="vertical-align: baseline"><td><t>a</t><td style="font-size: 32px; line-height: 40px"><t>a</t><td style="padding-top: 9px"><t>a</t><td><td style="vertical-align: bottom"><t>a</t>'), 'table 0,0 70.2x46 | tbody 2,2 66.2x42 | tr 2,2 66.2x42 | td 2,2 11.6x42 | t 3,19.2 9.6x18.6 | td 15.6,2 21.3x42 | t 16.6,4.4 19.3x37.3 | td 38.9,2 11.6x42 | t 39.9,19.2 9.6x18.6 | td 52.5,2 2x42 | td 56.5,2 11.6x42 | t 57.5,23.7 9.6x18.6'],
    'a tall cell at its bottom': [T('<tr><td rowspan=2 style="vertical-align: bottom"><t>a</t><td>b<tr><td>c<br>c'), 'table 0,0 29.3x70 | tbody 2,2 25.3x66 | tr 2,2 25.3x22 | td 2,2 11.6x66 | t 3,47.7 9.6x18.6 | td 15.6,2 11.6x22 | tr 2,26 25.3x42 | td 15.6,26 11.6x42'],
    'half of a cell with a height': [T('<tr><td style="height: 100px"><t style="display: block; height: 50%">a</t><td>b'), 'table 0,0 29.3x106 | tbody 2,2 25.3x102 | tr 2,2 25.3x102 | td 2,2 11.6x102 | t 3,28 9.6x50 | td 15.6,2 11.6x102'],
    'half of a cell in a height': [T('<tr><td><t style="display: block; height: 50%">a</t><td>b', 'height: 100px'), 'table 0,0 29.3x100 | tbody 2,2 25.3x96 | tr 2,2 25.3x96 | td 2,2 11.6x96 | t 3,26.5 9.6x47 | td 15.6,2 11.6x96', null, 'Firefox: as if that said nothing'],
    'half of a cell': [T('<tr><td><t style="display: block; height: 50%">a</t><td>b<br>b<br>b'), 'table 0,0 29.3x66 | tbody 2,2 25.3x62 | tr 2,2 25.3x62 | td 2,2 11.6x62 | t 3,23 9.6x20 | td 15.6,2 11.6x62'],
    'all of a cell in a row with a height': [T('<tr style="height: 100px"><td><t style="display: block; height: 100%">a</t><td>b'), 'table 0,0 29.3x104 | tbody 2,2 25.3x100 | tr 2,2 25.3x100 | td 2,2 11.6x100 | t 3,42 9.6x20 | td 15.6,2 11.6x100'],
    'all of a cell that scrolls': [T('<tr><td><t style="display: block; height: 100%; overflow: auto">a<br>a<br>a</t><td>b'), 'table 0,0 29.3x66 | tbody 2,2 25.3x62 | tr 2,2 25.3x62 | td 2,2 11.6x62 | t 3,3 9.6x60 | td 15.6,2 11.6x62'],
    'all of a cell in a height that scrolls': [T('<tr><td><t style="display: block; height: 100%; overflow: auto">a<br>a<br>a</t><td>b', 'height: 50px'), 'table 0,0 29.3x50 | tbody 2,2 25.3x46 | tr 2,2 25.3x46 | td 2,2 11.6x46 | t 3,3 9.6x44 | td 15.6,2 11.6x46', null, 'Firefox: as high as what is in it'],
    // How wide the contents of a cell are is asked before its row has a height: what a percentage of that would make of them counts for nothing.
    'a picture as high as a cell in percent': [T(`<tr><td style="height: 100%"><canvas width=20 height=20 style="display: block; height: 100%"></canvas><td>b`, 'height: 100px'), 'table 0,0 39.6x100 | tbody 2,2 35.6x96 | tr 2,2 35.6x96 | td 2,2 22x96 | td 26,2 11.6x96'],
    'columns as high as a cell in percent': [T(`<tr><td style="height: 100%">${D('flex', D('block', '', 'width: 20px; height: 40px').repeat(3), 'flex-flow: column wrap; height: 100%')}<td>b`, 'height: 100px'), 'table 0,0 39.6x126 | tbody 2,2 35.6x122 | tr 2,2 35.6x122 | td 2,2 22x122 | t 3,3 20x120 | t 3,3 20x40 | t 3,43 20x40 | t 3,83 20x40 | td 26,2 11.6x122'],
    'the same in a flex container between its insets': [`<t style="display: block; position: relative; height: 120px"><t style="display: flex; position: absolute; left: 0; top: 0; bottom: 20px">${T(`<tr><td style="height: 100%">${D('flex', D('block', '', 'width: 20px; height: 40px').repeat(3), 'flex-flow: column wrap; height: 100%')}<td>b`)}</t></t>`, 't 0,0 600x120 | t 0,0 39.6x100 | table 0,0 39.6x126 | tbody 2,2 35.6x122 | tr 2,2 35.6x122 | td 2,2 22x122 | t 3,3 20x120 | t 3,3 20x40 | t 3,43 20x40 | t 3,83 20x40 | td 26,2 11.6x122'],
    'a picture as high as a cell in percent, between insets': [`<t style="display: block; position: relative; height: 120px"><t style="display: flex; position: absolute; left: 0; top: 0; bottom: 20px">${T('<tr><td style="height: 100%"><canvas width=20 height=20 style="display: block; height: 100%"></canvas><td>b')}</t></t>`, 't 0,0 600x120 | t 0,0 39.6x100 | table 0,0 39.6x100 | tbody 2,2 35.6x96 | tr 2,2 35.6x96 | td 2,2 22x96 | td 26,2 11.6x96'],
    'a full table in a cell with a height': [T(`<tr><td style="height: 100px">${T('<tr><td>a', 'height: 100%')}<td>b`), 'table 0,0 35.3x106 | tbody 2,2 31.3x102 | tr 2,2 31.3x102 | td 2,2 17.6x102 | table 3,3 15.6x100 | tbody 5,5 11.6x96 | tr 5,5 11.6x96 | td 5,5 11.6x96 | td 21.6,2 11.6x102'],
    'a full table in a cell': [T(`<tr><td>${T('<tr><td>a', 'height: 100%')}<td>b<br>b<br>b`), 'table 0,0 35.3x66 | tbody 2,2 31.3x62 | tr 2,2 31.3x62 | td 2,2 17.6x62 | table 3,20 15.6x26 | tbody 5,22 11.6x22 | tr 5,22 11.6x22 | td 5,22 11.6x22 | td 21.6,2 11.6x62'],
    'a box at the corner of a cell': [T('<tr><td style="position: relative; height: 60px; vertical-align: bottom">aa<t style="position: absolute; right: 0; bottom: 0">x</t><td>bbbb'), 'table 0,0 67.8x66 | tbody 2,2 63.8x62 | tr 2,2 63.8x62 | td 2,2 21.3x62 | t 13.6,44 9.6x20 | td 25.3,2 40.5x62'],
    'a positioned box where it was': [T('<tr><td style="position: relative; height: 60px; vertical-align: bottom">aa<t style="display: block; position: absolute">x</t><td>bbbb'), 'table 0,0 67.8x66 | tbody 2,2 63.8x62 | tr 2,2 63.8x62 | td 2,2 21.3x62 | t 3,63 9.6x20 | td 25.3,2 40.5x62'],
    'a row that is moved': [T('<tr style="position: relative; left: 5px; top: 7px"><td>aa<td>bbbb<tr><td>c'), 'table 0,0 67.8x50 | tbody 2,2 63.8x46 | tr 7,9 63.8x22 | td 7,9 21.3x22 | td 30.3,9 40.5x22 | tr 2,26 63.8x22 | td 2,26 21.3x22'],
    'a cell that is moved': [T('<tr><td style="position: relative; left: 5px; top: 7px">aa<td>bbbb'), 'table 0,0 67.8x26 | tbody 2,2 63.8x22 | tr 2,2 63.8x22 | td 7,9 21.3x22 | td 25.3,2 40.5x22'],
    // `visibility: collapse`
    'a hidden column': [T('<col><col style="visibility: collapse"><tr><td>aa<td>bbbb<td>c'), 'table 0,0 38.9x26 | colgroup 2,2 21.3x22 | col 2,2 21.3x22 | col 23.3,2 0x0 | tbody 2,2 34.9x22 | tr 2,2 34.9x22 | td 2,2 21.3x22 | td 23.3,2 0x22 | td 25.3,2 11.6x22', null, 'Firefox: the columns say where they were'],
    'a hidden column in a width': [T('<col><col style="visibility: collapse"><tr><td>aa<td>bbbb<td>c', 'width: 200px'), 'table 0,0 92x26 | colgroup 2,2 55.6x22 | col 2,2 55.6x22 | col 57.6,2 0x0 | tbody 2,2 88x22 | tr 2,2 88x22 | td 2,2 55.6x22 | td 57.6,2 0x22 | td 59.6,2 30.5x22', null, 'Firefox: the same'],
    'a hidden column under a wide cell': [T('<col><col style="visibility: collapse"><tr><td>aa<td>bbbb<td>c<tr><td colspan=2>x<td>y'), 'table 0,0 38.9x50 | colgroup 2,2 21.3x46 | col 2,2 21.3x46 | col 23.3,2 0x0 | tbody 2,2 34.9x46 | tr 2,2 34.9x22 | td 2,2 21.3x22 | td 23.3,2 0x22 | td 25.3,2 11.6x22 | tr 2,26 34.9x22 | td 2,26 21.3x22 | td 25.3,26 11.6x22', null, 'Firefox: the same'],
    'a hidden row': [T('<tr><td>aa<tr style="visibility: collapse"><td>bbbb<tr><td>c'), 'table 0,0 44.5x50 | tbody 2,2 40.5x46 | tr 2,2 40.5x22 | td 2,2 40.5x22 | tr 2,24 40.5x0 | td 2,24 40.5x0 | tr 2,26 40.5x22 | td 2,26 40.5x22', null, 'Firefox: it is behind the spacing'],
    'a hidden row in a height': [T('<tr><td>aa<tr style="visibility: collapse"><td>bbbb<tr><td>c', 'height: 200px'), 'table 0,0 44.5x134 | tbody 2,2 40.5x130 | tr 2,2 40.5x64 | td 2,2 40.5x64 | tr 2,66 40.5x0 | td 2,66 40.5x0 | tr 2,68 40.5x64 | td 2,68 40.5x64', null, 'Firefox: the same'],
    'a hidden row under a tall cell': [T('<tr><td rowspan=3>aa<td>b<tr style="visibility: collapse"><td>bbbb<tr><td>c'), 'table 0,0 67.8x50 | tbody 2,2 63.8x46 | tr 2,2 63.8x22 | td 2,2 21.3x46 | td 25.3,2 40.5x22 | tr 2,24 63.8x0 | td 25.3,24 40.5x0 | tr 2,26 63.8x22 | td 25.3,26 40.5x22', null, 'Firefox: the same'],
    // `border-collapse: collapse`
    'collapsed': [T(B(four, '1px'), 'border-collapse: collapse'), 'table 0,0 84.1x47 | tbody 0.5,0.5 83.1x46 | tr 0.5,0.5 83.1x23 | td 0.5,0.5 41.5x23 | td 42,0.5 41.5x23 | tr 0.5,23.5 83.1x23 | td 0.5,23.5 41.5x23 | td 42,23.5 41.5x23'],
    'collapsed, one is thick': [T('<tr><td style="border: 1px solid">aa<td style="border: 9px solid">bbbb<tr><td style="border: 1px solid">cccc<td style="border: 1px solid">d', 'border-collapse: collapse; border: 3px solid'), 'table 0,0 98.1x65 | tbody 1.5,4.5 92.1x59 | tr 1.5,4.5 92.1x31 | td 1.5,4.5 42.5x31 | td 44,4.5 49.5x31 | tr 1.5,35.5 92.1x28 | td 1.5,35.5 42.5x28 | td 44,35.5 49.5x28'],
    'collapsed, one is hidden': [T('<tr><td style="border: 9px hidden">aa<td style="border: 1px solid">bbbb<tr><td style="border: 1px solid">cccc<td style="border: 1px solid">d', 'border-collapse: collapse'), 'table 0,0 83.6x47 | tbody 0.5,0.5 82.6x46 | tr 0.5,0.5 82.6x23 | td 0.5,0.5 41.5x23 | td 42,0.5 41x23 | tr 0.5,23.5 82.6x23 | td 0.5,23.5 41.5x23 | td 42,23.5 41x23'],
    'collapsed, of rows and columns': [T('<col style="border: 5px solid"><col><tr style="border: 3px solid"><td>aa<td>bbbb<tr><td>cccc<td>d', 'border-collapse: collapse'), 'table 0,0 94.1x57 | colgroup 2.5,2.5 90.1x52 | col 2.5,2.5 45.5x52 | col 48,2.5 44.5x52 | tbody 2.5,2.5 90.1x52 | tr 2.5,2.5 90.1x26 | td 2.5,2.5 45.5x26 | td 48,2.5 44.5x26 | tr 2.5,28.5 90.1x26 | td 2.5,28.5 45.5x26 | td 48,28.5 44.5x26'],
    'collapsed, of groups': [T('<colgroup style="border: 5px solid"><col><col></colgroup><tbody style="border: 3px solid"><tr><td>aa<td>bbbb<td>c</tbody><tbody><tr><td>cccc<td>d', 'border-collapse: collapse'), 'table 0,0 105.7x57 | colgroup 2.5,2.5 86.1x52 | col 2.5,2.5 43x52 | col 45.5,2.5 43x52 | tbody 2.5,2.5 101.7x26 | tr 2.5,2.5 101.7x26 | td 2.5,2.5 43x26 | td 45.5,2.5 43x26 | td 88.6,2.5 15.6x26 | tbody 2.5,28.5 101.7x26 | tr 2.5,28.5 101.7x26 | td 2.5,28.5 43x26 | td 45.5,28.5 43x26'],
    'collapsed, over two': [T('<tr><td colspan=2 style="border: 5px solid">aa<td>b<tr><td style="border: 1px solid">cccc<td rowspan=2 style="border: 9px solid">d<td>e<tr><td>f<td>g', 'border-collapse: collapse'), 'table 0,0 84.8x83.5 | tbody 2.5,2.5 82.3x76.5 | tr 2.5,2.5 82.3x29 | td 2.5,2.5 66.2x29 | td 68.7,2.5 16.1x29 | tr 2.5,31.5 82.3x25 | td 2.5,31.5 45.5x25 | td 48,31.5 20.6x47.5 | td 68.7,31.5 16.1x25 | tr 2.5,56.5 82.3x22.5 | td 2.5,56.5 45.5x22.5 | td 68.7,56.5 16.1x22.5', null, 'Chrome: the table is half a px wider, with the 1 px where the next row begins at its end'],
    'collapsed, from right to left': [T('<tr><td style="border-left: 5px solid">aa<td style="border-right: 9px solid">bbbb', 'border-collapse: collapse', 'dir=rtl'), 'table 0,0 70.8x22 | tbody 0,0 70.8x22 | tr 0,0 70.8x22 | td 45,0 25.8x22 | td 0,0 45x22'],
    'collapsed with a width and a height': [T(B(four, '4px'), 'border-collapse: collapse; width: 200px; height: 100px'), 'table 0,0 200x100 | tbody 2,2 196x96 | tr 2,2 196x48 | td 2,2 98x48 | td 100,2 98x48 | tr 2,50 196x48 | td 2,50 98x48 | td 100,50 98x48'],
    'collapsed, a cell with a width': [T('<tr><td style="border: 4px solid; width: 50px; height: 30px">aa<td>b', 'border-collapse: collapse'), 'table 0,0 71.6x40 | tbody 2,2 69.6x36 | tr 2,2 69.6x36 | td 2,2 56x36 | td 58,2 13.6x36'],
    'collapsed, with spacing and paddings': [T(B(two, '2px'), 'border-collapse: collapse; border: 6px solid; border-spacing: 9px; padding: 9px'), 'table 0,0 75.8x34 | tbody 3,3 69.8x28 | tr 3,3 69.8x28 | td 3,3 25.3x28 | td 28.3,3 44.5x28'],
    'collapsed, a col over many': [T('<col span=1000 style="border-left: 6px solid"><tr><td colspan=999>aa<td>b<tr><td colspan=1000>cc', 'border-collapse: collapse; border: 2px solid'), 'table 0,0 46.9x48 | colgroup 3,1 42.9x46 | col 3,1 42.9x46 | tbody 3,1 42.9x46 | tr 3,1 42.9x23 | td 3,1 27.3x23 | td 30.3,1 15.6x23 | tr 3,24 42.9x23 | td 3,24 42.9x23'],
    'collapsed, a colgroup over many': [T('<colgroup span=3 style="border-left: 6px solid"></colgroup><tr><td>aa<td>b<td>cc', 'border-collapse: collapse; border: 2px solid'), 'table 0,0 62.2x26 | colgroup 3,1 58.2x24 | tbody 3,1 58.2x24 | tr 3,1 58.2x24 | td 3,1 24.3x24 | td 27.3,1 11.6x24 | td 38.9,1 22.3x24'],
    'collapsed, a col for two': [T('<col span=2 style="border: 4px solid"><tr><td>aa<td>b<td>cc', 'border-collapse: collapse'), 'table 0,0 66.2x30 | colgroup 2,2 40.9x26 | col 2,2 40.9x26 | tbody 2,2 64.2x26 | tr 2,2 64.2x26 | td 2,2 25.3x26 | td 27.3,2 15.6x26 | td 42.9,2 23.3x26'],
    // Tables without cells.
    'no cell': [T('', 'border: 1px solid'), 'table 0,0 2x2'],
    'no cell, a width and a height': [T('', 'border: 1px solid; width: 50px; height: 30px'), 'table 0,0 50x30'],
    'no cell but a row': [T('<tr></tr>', 'border: 1px solid'), 'table 0,0 2x2 | tbody 1,1 0x0 | tr 1,1 0x0', null, 'Firefox: the row is at 3,3'],
    // (CSS Tables 3 3.2, step 2 B, has a table without a column as high as it says itself; Chrome and WPT's tentative tests as high as its rows: docs/deviations.md.)
    'no cell but a row with a height': [T('<tr style="height: 40px"></tr>', 'border: 1px solid'), 'table 0,0 2x42 | tbody 1,1 0x40 | tr 1,1 0x40', null, 'Firefox: the table has no height of its rows, and these their spacing'],
    'no cell but two rows, one with a height': [T('<tr style="height: 20px"><tr>', 'border-spacing: 10px'), 'table 0,0 0x20 | tbody 0,0 0x20 | tr 0,0 0x20 | tr 0,20 0x0', null, 'Firefox: the table has no height of its rows, and these their spacing'],
    'no cell but two rows in a table that is higher': [T('<tr><tr>', 'border-spacing: 10px; height: 60px'), 'table 0,0 0x60 | tbody 0,0 0x30 | tr 0,0 0x15 | tr 0,15 0x15', null, 'Firefox: the table has no height of its rows, and these their spacing. (WPT css/css-tables/tentative/table-rows-with-zero-columns.html)'],
    'no cell but a group with a height': [T('<tbody style="height: 60px"><tr>', 'border-spacing: 10px'), 'table 0,0 0x60 | tbody 0,0 0x60 | tr 0,0 0x60', null, 'Firefox: the table has no height of its rows, and these their spacing'],
    'no cell but a group in a table that is higher': [T('<tbody>', 'border-spacing: 10px; height: 60px'), 'table 0,0 0x60 | tbody 0,0 0x40', null, 'Firefox: the table has no height of its rows, and these their spacing'],
    'no cell but a caption': [T('<caption>title of</caption>', 'border: 1px solid'), 'table 0,0 48.2x42 | caption 0,0 48.2x40'],
    'no cell but a column': [T('<col style="width: 50px">', 'border: 1px solid'), 'table 0,0 2x2 | colgroup 1,1 0x0 | col 1,1 0x0', null, 'Chrome and Firefox: 56 px wide. (WPT css/css-tables/html5-table-formatting-1.html)'],
    'no cell, collapsed': [T('', 'border-collapse: collapse; border: 6px solid'), 'table 0,0 0x0'],
    // Parts of a table that are in something else, and the other way round (CSS Tables 3 2.2.1).
    'by display': [D('table', D('table-row', D('table-cell', 'aa') + D('table-cell', 'bb'))), 't 0,0 38.5x20 | t 0,0 38.5x20 | t 0,0 19.3x20 | t 19.3,0 19.3x20'],
    'by display, with a width and paddings': [D('table', D('table-cell', 'aa'), 'width: 100px; height: 100px; padding: 10px; border: 5px solid'), 't 0,0 130x130 | t 15,15 100x100'],
    'cells without a row': [D('table', D('table-cell', 'aa') + D('table-cell', 'bb')), 't 0,0 38.5x20 | t 0,0 19.3x20 | t 19.3,0 19.3x20'],
    'cells without a table': [D('block', D('table-cell', 'aa') + D('table-cell', 'bb')), 't 0,0 600x20 | t 0,0 19.3x20 | t 19.3,0 19.3x20'],
    'cells without a table, with spaces': [D('block', `${D('table-cell', 'aa')} ${D('table-cell', 'bb')} ${D('inline', 'c')}`), 't 0,0 600x40 | t 0,0 19.3x20 | t 19.3,0 19.3x20 | t 0,20.7 9.6x18.6'],
    'cells without a table and a text': [D('block', `x ${D('table-cell', 'aa')} ${D('table-cell', 'bb')} y ${D('table-cell', 'cc')}`), 't 0,0 600x80 | t 0,20 19.3x20 | t 19.3,20 19.3x20 | t 0,60 19.3x20'],
    'cells on a line': [D('block', `x${D('inline', D('table-cell', 'aa') + D('table-cell', 'bb'))}y`), 't 0,0 600x20 | t 9.6,0.7 38.5x18.6 | t 9.6,0 19.3x20 | t 28.9,0 19.3x20'],
    'rows without a table': [D('block', D('table-row', D('table-cell', 'aa')) + D('table-row', D('table-cell', 'bbb')) + 'x'), 't 0,0 600x60 | t 0,0 28.9x20 | t 0,0 28.9x20 | t 0,20 28.9x20 | t 0,20 28.9x20'],
    'rows and cells in a table': [D('table', D('table-row', D('table-cell', 'aa')) + D('table-cell', 'bbb') + D('table-cell', 'c') + D('table-row', D('table-cell', 'dddd'))), 't 0,0 48.2x60 | t 0,0 48.2x20 | t 0,0 38.5x20 | t 0,20 38.5x20 | t 38.5,20 9.6x20 | t 0,40 48.2x20 | t 0,40 38.5x20'],
    'a row in a row': [D('table', D('table-row', D('table-row', D('table-cell', 'aa')))), 't 0,0 19.3x20 | t 0,0 19.3x20 | t 0,0 19.3x20 | t 0,0 19.3x20'],
    'a table in a table': [D('table', D('table', D('table-cell', 'aa'))), 't 0,0 19.3x20 | t 0,0 19.3x20 | t 0,0 19.3x20'],
    'a text in a table': [D('table', `aa ${D('inline', 'b')}${D('block', 'ccc')}`), 't 0,0 38.5x40 | t 28.9,0.7 9.6x18.6 | t 0,20 38.5x20'],
    'a text among cells': [D('table', `${D('table-cell', 'aa')}text${D('table-cell', 'b')}`), 't 0,0 67.4x20 | t 0,0 19.3x20 | t 57.8,0 9.6x20'],
    'a float in a table': [D('table', D('table-cell', 'aa', 'float: left') + D('table-cell', 'b')), 't 0,0 28.9x24.5 | t 0,0 19.3x20 | t 19.3,0 9.6x24.5', null, 'Firefox: a cell with a float alone has no baseline'],
    'a box in a row': [T(two), 'table 0,0 89.1x26 | tbody 2,2 85.1x22 | tr 2,2 85.1x22 | t 2,2 19.3x20 | td 23.3,2 21.3x22 | td 46.5,2 40.5x22', put('tr', 'prepend', '', 'xx')],
    'a box among the rows': [T(two), 'table 0,0 67.8x48 | tbody 2,2 63.8x44 | t 2,2 21.3x20 | tr 2,24 63.8x22 | td 2,24 21.3x22 | td 25.3,24 40.5x22', put('tbody', 'prepend', '', 'xx')],
    'a float in a row': [T(two), 'table 0,0 79.4x26 | tbody 2,2 75.4x22 | tr 2,2 75.4x22 | td 2,2 21.3x22 | td 25.3,2 40.5x22 | t 67.8,2 9.6x20', put('tr', 'append', 'float: right')],
    'a positioned box in a row': [T(two), 'table 0,0 69.8x26 | tbody 2,2 65.8x22 | tr 2,2 65.8x22 | td 2,2 21.3x22 | td 25.3,2 40.5x22 | t 67.8,2 9.6x20', put('tr', 'append', 'position: absolute')],
    'a positioned box in a table': [T(two), 'table 0,0 67.8x28 | tbody 2,2 63.8x22 | tr 2,2 63.8x22 | td 2,2 21.3x22 | td 25.3,2 40.5x22 | t 2,26 9.6x20', put('table', 'append', 'position: absolute')],
    'a positioned box before the rows': [T(two), 'table 0,0 67.8x28 | t 2,2 9.6x20 | tbody 2,4 63.8x22 | tr 2,4 63.8x22 | td 2,4 21.3x22 | td 25.3,4 40.5x22', put('table', 'prepend', 'position: absolute')],
    // What a table is in.
    'on a line': [D('block', `x${T('<tr><td><t>a</t><tr><td>b', 'display: inline-table')}<t>y</t>`), 't 0,0 600x50 | table 9.6,0 15.6x50 | tbody 11.6,2 11.6x46 | tr 11.6,2 11.6x22 | td 11.6,2 11.6x22 | t 12.6,3.7 9.6x18.6 | tr 11.6,26 11.6x22 | td 11.6,26 11.6x22 | t 25.3,8.1 9.6x18.6'],
    'on a line with a caption': [D('block', `x${T('<caption>c</caption><tr><td><t>a</t><tr><td>b', 'display: inline-table')}<t>y</t>`), 't 0,0 600x70 | table 9.6,0 15.6x70 | caption 9.6,0 15.6x20 | tbody 11.6,22 11.6x46 | tr 11.6,22 11.6x22 | td 11.6,22 11.6x22 | t 12.6,23.7 9.6x18.6 | tr 11.6,46 11.6x22 | td 11.6,46 11.6x22 | t 25.3,28.1 9.6x18.6'],
    'in the middle of a line': [D('block', `x${T('<tr><td><t>a</t><tr><td>b', 'display: inline-table; vertical-align: middle')}<t>y</t>`), 't 0,0 600x50 | table 9.6,0 15.6x50 | tbody 11.6,2 11.6x46 | tr 11.6,2 11.6x22 | td 11.6,2 11.6x22 | t 12.6,3.7 9.6x18.6 | tr 11.6,26 11.6x22 | td 11.6,26 11.6x22 | t 25.3,14.5 9.6x18.6'],
    'in an inline-block': [D('block', `x${D('inline-block', T('<tr><td>a<tr><td>b'))}<t>y</t>`), 't 0,0 600x54.5 | t 9.6,0 15.6x50 | table 9.6,0 15.6x50 | tbody 11.6,2 11.6x46 | tr 11.6,2 11.6x22 | td 11.6,2 11.6x22 | tr 11.6,26 11.6x22 | td 11.6,26 11.6x22 | t 25.3,35.1 9.6x18.6'],
    'as an item': [D('flex', `${T('<tr><td>a<td>b')}${D('block', 'x')}`, 'width: 400px; height: 100px'), 't 0,0 400x100 | table 0,0 29.3x100 | tbody 2,2 25.3x96 | tr 2,2 25.3x96 | td 2,2 11.6x96 | td 15.6,2 11.6x96 | t 29.3,0 9.6x100'],
    'as an item that grows': [D('flex', `${T('<tr><td>a<td>b', 'flex: 1')}${D('block', 'x')}`, 'width: 400px'), 't 0,0 400x26 | table 0,0 390.4x26 | tbody 2,2 386.4x22 | tr 2,2 386.4x22 | td 2,2 192.2x22 | td 196.2,2 192.2x22 | t 390.4,0 9.6x26'],
    'as an item that grows down': [D('flex', `${T('<tr><td>a<td>b', 'flex: 1')}${D('block', 'x')}`, 'flex-direction: column; width: 400px; height: 200px'), 't 0,0 400x200 | table 0,0 400x180 | tbody 2,2 396x176 | tr 2,2 396x176 | td 2,2 197x176 | td 201,2 197x176 | t 0,180 400x20'],
    'as a float': [T('<tr><td>a<td>b', 'float: right') + D('block', 'x'), 'table 570.7,0 29.3x26 | tbody 572.7,2 25.3x22 | tr 572.7,2 25.3x22 | td 572.7,2 11.6x22 | td 586.4,2 11.6x22 | t 0,0 600x20'],
    'beside a float': [D('block', D('block', 'f', 'float: left; width: 100px; height: 30px') + T('<tr><td>a<td>b') + 'x', 'width: 300px'), 't 0,0 300x46 | t 0,0 100x30 | table 100,0 29.3x26 | tbody 102,2 25.3x22 | tr 102,2 25.3x22 | td 102,2 11.6x22 | td 115.6,2 11.6x22'],
    'full beside a float': [D('block', D('block', 'f', 'float: left; width: 100px; height: 30px') + T('<tr><td>a<td>b', 'width: 100%') + 'x', 'width: 300px'), 't 0,0 300x76 | t 0,0 100x30 | table 0,30 300x26 | tbody 2,32 296x22 | tr 2,32 296x22 | td 2,32 147x22 | td 151,32 147x22'],
    'positioned': [D('block', T('<tr><td>a<td>b', 'position: absolute; right: 10px; bottom: 5px'), 'position: relative; height: 100px'), 't 0,0 600x100 | table 560.7,69 29.3x26 | tbody 562.7,71 25.3x22 | tr 562.7,71 25.3x22 | td 562.7,71 11.6x22 | td 576.4,71 11.6x22'],
    'positioned between two sides': [D('block', T('<tr><td>a<td>b', 'position: absolute; left: 10px; right: 10px; top: 5px; bottom: 5px'), 'position: relative; height: 100px'), 't 0,0 600x100 | table 10,5 29.3x26 | tbody 12,7 25.3x22 | tr 12,7 25.3x22 | td 12,7 11.6x22 | td 25.6,7 11.6x22'],
  };
};
globalThis.tables = () => {
  const wrong = [], parts = (s) => s.split(/[ ,x|]+/);
  for (const [name, [html, want, more]] of Object.entries(tableRows())) {
    const got = tableBoxes(html, more), a = parts(got), b = parts(want);
    if (a.length !== b.length || a.some((v, i) => v !== b[i] && !(Math.abs(v - b[i]) < 0.21))) wrong.push(`${name}: ${got}\n${' '.repeat(name.length)}  ${want}`);
  }
  return wrong.join('\n') || 'ok';
};
// What the rest of the platform reads of them: the wrapper around a table and its captions has no border (CSS Tables 3 4.1, CSSOM View 6 and 7; WPT css/cssom-view/
// table-client-props.html), so nothing of the table's is between the two corners. Firefox has all of this; in Chrome `clientLeft` is the table's border, and `offsetLeft` in
// it is from there, and its `height` has the caption in it.
globalThis.tableReads = () => {
  const wrong = [], four = '<tr><td>aa<td>bbbb<tr><td>cccc<td>d', T = (inner, s) => `<table style="${s}"><caption>title</caption>${inner}</table>`;
  // offsetLeft, offsetTop, offsetWidth, offsetHeight, clientLeft, clientTop, clientWidth, clientHeight, and the used `width` and `height`.
  const pages = [[T(four, 'border: 3px solid; padding: 4px'), {
    table: [0, 0, 101, 84, 0, 0, 101, 84, 101.06, 64], caption: [0, 0, 101, 20, 0, 0, 101, 20, 101.06, 20], tbody: [9, 29, 83, 46, 0, 0, 83, 46, 83.06, 46],
    'tr + tr': [9, 53, 83, 22, 0, 0, 83, 22, 83.06, 22], 'td + td': [52, 29, 41, 22, 0, 0, 41, 22, 38.53, 20],
  }], [T(`<col>${four.replaceAll('<td>', '<td style="border: 5px solid">')}`, 'border-collapse: collapse; border: 3px solid; padding: 4px'), {
    table: [0, 0, 96, 79, 0, 0, 96, 79, 96.06, 59], caption: [0, 0, 96, 20, 0, 0, 96, 20, 96.06, 20], col: [3, 23, 46, 54, 0, 0, 46, 54, 45.53, 54],
    'tr + tr': [3, 50, 91, 27, 0, 0, 91, 27, 91.06, 27], td: [3, 23, 46, 27, 3, 3, 41, 22, 38.53, 20],
  }]];
  tableBoxes('');
  const at = document.getElementById('tableplace');
  for (const [html, all] of pages) {
    at.innerHTML = html;
    for (const [sel, want] of Object.entries(all)) {
      const e = at.querySelector(sel), c = getComputedStyle(e), got = [e.offsetLeft, e.offsetTop, e.offsetWidth, e.offsetHeight, e.clientLeft, e.clientTop, e.clientWidth, e.clientHeight, parseFloat(c.width), parseFloat(c.height)];
      if (got.some((v, i) => !(Math.abs(v - want[i]) < 0.02))) wrong.push(`${sel}: ${got}, not ${want}`);
      if (e.offsetParent !== (sel === 'table' ? at : at.querySelector('table'))) wrong.push(`${sel}: in ${e.offsetParent?.localName}`);
    }
  }
  at.innerHTML = ''; return wrong.join('\n') || 'ok';
};
// What a point is on: a cell, and the table wherever there is none.
globalThis.tableHits = () => {
  const wrong = [], pages = [
    ['<table style="border-spacing: 10px; border: 5px solid; padding: 5px"><tr><td>aa<td>bbbb<tr><td>cccc<td>d</table>', '2,2 table 7,7 table 12,12 table 22,22 td 58,22 td 65,25 table 22,45 table 75,60 td'],
    ['<table><tr><td>a<td>b<br>b<br>b</table>', '5,5 td 5,35 td 5,60 td 20,60 td'],
  ];
  tableBoxes('');
  const at = document.getElementById('tableplace');
  for (const [html, want] of pages) {
    at.innerHTML = html; const o = at.getBoundingClientRect();
    const got = want.match(/\d+,\d+/g).map((p) => { const [x, y] = p.split(','); return `${p} ${document.elementFromPoint(o.left + +x, o.top + +y)?.localName}`; }).join(' ');
    if (got !== want) wrong.push(`${got}, not ${want}`);
  }
  at.innerHTML = ''; return wrong.join('\n') || 'ok';
};
// Tables that a script changes, a read after each change. (A Debug build lays the page out whole after every one, and compares.)
globalThis.tableChanges = (seed, count) => {
  const rand = () => { seed = (seed + 0x6D2B79F5) | 0; let t = Math.imul(seed ^ (seed >>> 15), 1 | seed); t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t; return ((t ^ (t >>> 14)) >>> 0) / 4294967296; }, pick = (l) => l[Math.floor(rand() * l.length)];
  tableBoxes('');
  const at = document.getElementById('tableplace'), words = () => 'abcdefgh'[Math.floor(rand() * 8)].repeat(1 + Math.floor(rand() * 7)) + (rand() < 0.3 ? ` ${'xyz'[Math.floor(rand() * 3)].repeat(3)}` : '');
  const make = (name, inner) => { const e = document.createElement(name); if (inner) e.append(inner); return e; };
  const cell = () => { const e = make(pick(['td', 'td', 'td', 'th']), words()); if (rand() < 0.2) e.colSpan = 1 + Math.floor(rand() * 4); if (rand() < 0.2) e.rowSpan = Math.floor(rand() * 4); return e; };
  const row = () => { const e = make('tr'); for (let i = Math.floor(rand() * 5); i > 0; i--) e.append(cell()); return e; };
  const group = () => { const e = make(pick(['tbody', 'tbody', 'thead', 'tfoot'])); for (let i = Math.floor(rand() * 4); i > 0; i--) e.append(row()); return e; };
  const table = () => { const e = make('table'); for (let i = 1 + Math.floor(rand() * 3); i > 0; i--) e.append(group()); return e; };
  at.append(table());
  const styles = ['width: 60px', 'width: 30%', 'height: 40px', 'height: 50%', 'min-width: 90px', 'max-width: 50px', 'border: 3px solid', 'border: 7px hidden', 'padding: 5px 10%', 'visibility: collapse', 'vertical-align: bottom', 'vertical-align: baseline', 'display: block',
    'display: none', 'display: table-cell', 'display: table-row', 'display: contents', 'display: inline', 'position: relative; left: 4px', 'position: absolute', 'float: left', 'overflow: auto; height: 100%', 'font-size: 24px', 'direction: rtl'];
  const tables = ['border-collapse: collapse', 'border-collapse: collapse; border: 5px solid', 'table-layout: fixed; width: 300px', 'width: 400px', 'height: 200px', 'width: 100%', 'border-spacing: 7px 3px', 'display: inline-table', 'caption-side: bottom', 'padding: 6px; border: 2px solid'];
  let seen = 0;
  for (let i = 0; i < count; i++) {
    const all = [...at.querySelectorAll('*')], e = all.length ? pick(all) : at, inside = e === at ? at : e, kind = inside.localName;
    switch (Math.floor(rand() * 12)) {
      case 0: inside.append(pick([cell, row, group, table, () => make('caption', words()), () => make('col'), () => make('div', words()), () => words(), () => ' '])()); break;
      case 1: inside.prepend(pick([cell, row, group, () => make('caption', words()), () => { const c = make('colgroup'); c.append(make('col'), make('col')); return c; }, () => make('span', words()), () => ' '])()); break;
      case 2: if (e !== at) e.after(pick([cell, row, group, () => words(), () => make('i', words())])()); break;
      case 3: if (e !== at) e.remove(); break;
      case 4: if (e !== at) e.replaceWith(pick([cell, row, group])()); break;
      case 5: case 6: e.style.cssText = kind === 'table' ? pick(tables) : pick(styles); break;
      case 7: if (e !== at) e.style.cssText += `; ${kind === 'table' ? pick(tables) : pick(styles)}`; break;
      case 8: if (kind === 'td' || kind === 'th') { if (rand() < 0.5) e.colSpan = Math.floor(rand() * 4); else e.rowSpan = Math.floor(rand() * 4); } else if (kind === 'col' || kind === 'colgroup') e.span = Math.floor(rand() * 4); break;
      case 9: { const t = [...(function* () { const w = document.createTreeWalker(at, NodeFilter.SHOW_TEXT); while (w.nextNode()) yield w.currentNode; })()]; if (t.length) pick(t).data = pick([words(), words(), ' ', '']); break; }
      case 10: if (kind === 'td' || kind === 'th') e.append(rand() < 0.3 ? table() : make('div', words())); break;
      case 11: if (e !== at) { const to = pick(all); if (!e.contains(to)) to.append(e); } break;
    }
    if (at.querySelectorAll('*').length > 120) at.replaceChildren(table());
    if (rand() < 0.7) for (const t of at.children) seen += t.getBoundingClientRect().height > 0 ? 1 : 0;
  }
  at.innerHTML = ''; return seen > count / 4 ? 'ok' : `${seen} tables seen in ${count} changes`;
};
