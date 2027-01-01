// What is selected from one tree into another (selection/shadow-dom; GitHub #2106). Chrome 160, Firefox 162 and Safari 27.3 were asked with these rows; where they differ the test says it.
const sel = getSelection(), w = document.body.appendChild(document.createElement('div')); let o;
const make = () => {
  w.innerHTML = '<p id=a>Alpha</p><div id=h1>given1</div><p id=b>Bravo</p><div id=h2></div><p id=c>Charlie</p>';
  const q = (i) => document.getElementById(i), r1 = q('h1').attachShadow({ mode: 'open' }), r2 = q('h2').attachShadow({ mode: 'closed' });
  r1.innerHTML = '<i>inner1</i>'; r2.innerHTML = '<b>inner2</b><div></div>';
  const r3 = r2.querySelector('div').attachShadow({ mode: 'open' }); r3.innerHTML = 'deep3';
  sel.removeAllRanges();
  o = { a: q('a').firstChild, b: q('b').firstChild, c: q('c').firstChild, h1: q('h1'), h2: q('h2'), r1, r2, r3, t1: r1.firstChild.firstChild, t2: r2.firstChild.firstChild, t3: r3.firstChild, w, g: q('h1').firstChild };
};
const at = (node, offset) => { for (const k in o) if (o[k] === node) return k + ',' + offset; return node ? `${node.nodeName}${node.data ?? ''},${offset}` : 'null'; };
const of = (r) => r ? at(r.startContainer, r.startOffset) + '-' + at(r.endContainer, r.endOffset) : 'none';
const state = () => `${at(sel.anchorNode, sel.anchorOffset)}>${at(sel.focusNode, sel.focusOffset)} ${sel.type} ${sel.direction} ${sel.rangeCount ? of(sel.getRangeAt(0)) : 'none'} | ${of(sel.getComposedRanges({ shadowRoots: [o.r1, o.r2, o.r3] })[0])} | ${of(sel.getComposedRanges()[0])} | ${JSON.stringify(String(sel))}`;
const ends = (...rows) => rows.map(([x, i, y, j]) => { make(); sel.setBaseAndExtent(o[x], i, o[y], j); return `${x},${i} ${y},${j}: ${state()}`; }).join('\n');
const changed = (steps) => Object.entries(steps).map(([what, step]) => { make(); sel.setBaseAndExtent(o.t1, 3, o.t2, 3); step(); return `${what}: ${state()}`; }).join('\n');
