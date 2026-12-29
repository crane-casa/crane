// The box of what a details element holds beside its summary, whose style a page may say: ::details-content (CSS Pseudo 4 4.4.1; GitHub #717; tests/html/sel667_details_content_test.zig; a browser runs
// it as it stands). Each row: a style sheet, the element's attributes, what is in it, and steps; and after each of them where the elements with a `t` are, and the color of `b`.
globalThis.contentRows = () => {
  const summary = '<summary t=s style="display: block; height: 10px"></summary>', two = `${summary}<div t=b style="height: 20px"></div><div t=c style="height: 5px; width: 30px"></div>`;
  return {
    'it has a frame': ['::details-content { padding: 5px; border: 1px solid }', 'open', two, [['', 'd=0,0,200,47 | s=0,0,200,10 | b=6,16,188,20 | c=6,36,30,5']]],
    'what is in it inherits from it, and the summary does not': ['details { color: red } ::details-content { color: rgb(0, 128, 0) } .x::details-content { color: rgb(0, 0, 255); padding-top: 3px }', 'open', two,
      [['', 'd=0,0,200,35 | s=0,0,200,10 | b=0,10,200,20 | c=0,30,30,5 rgb(0, 128, 0) rgb(255, 0, 0)'], ['d.className = "x"', 'd=0,0,200,38 | s=0,0,200,10 | b=0,13,200,20 | c=0,33,30,5 rgb(0, 0, 255) rgb(255, 0, 0)'], ['d.className = ""', 'd=0,0,200,35 | s=0,0,200,10 | b=0,10,200,20 | c=0,30,30,5 rgb(0, 128, 0) rgb(255, 0, 0)']]],
    'a closed one that shows it all the same': ['::details-content { content-visibility: visible }', '', two, [['', 'd=0,0,200,35 | s=0,0,200,10 | b=0,10,200,20 | c=0,30,30,5'], ['d.open = true', 'd=0,0,200,35 | s=0,0,200,10 | b=0,10,200,20 | c=0,30,30,5']]],
    'an open one that does not': ['.x::details-content { content-visibility: hidden; height: 7px }', 'open', two, [['', 'd=0,0,200,35 | s=0,0,200,10 | b=0,10,200,20 | c=0,30,30,5'], ['d.className = "x"', 'd=0,0,200,17 | s=0,0,200,10 | b=0,10,200,20 | c=0,30,30,5']]],
    'closed and opened': ['::details-content { height: 0 } details[open]::details-content { height: 40px }', '', two, [['', 'd=0,0,200,10 | s=0,0,200,10 | b=0,10,200,20 | c=0,30,30,5'], ['d.open = true', 'd=0,0,200,50 | s=0,0,200,10 | b=0,10,200,20 | c=0,30,30,5'], ['d.open = false', 'd=0,0,200,10 | s=0,0,200,10 | b=0,10,200,20 | c=0,30,30,5']]],
    'none, and what is in it are items of the element': ['details { display: grid; grid-template-columns: 50px 60px } ::details-content { display: contents }', 'open', two, [['', 'd=0,0,200,25 | s=0,0,50,10 | b=50,0,60,20 | c=0,20,30,5'], ['b.remove()', 'd=0,0,200,10 | s=0,0,50,10 | c=50,0,30,5']]],
    'a row of its own': ['::details-content { display: flex; gap: 3px } [t] { flex: 1 }', 'open', two, [['', 'd=0,0,200,30 | s=0,0,200,10 | b=0,10,98.5,20 | c=101.5,10,98.5,5'], ['d.append(e)', 'd=0,0,200,30 | s=0,0,200,10 | b=0,10,64.7,20 | c=67.7,10,64.7,5 | e=135.3,10,64.7,4']]],
    'another summary comes first': ['::details-content { padding-left: 4px }', 'open', two, [['s.remove()', ''], ['d.append(s)', 'd=0,0,200,35 | b=4,10,196,20 | c=4,30,30,5 | s=0,0,200,10']]],
    'the rule goes': ['::details-content { padding-left: 4px }', 'open', two, [['', 'd=0,0,200,35 | s=0,0,200,10 | b=4,10,196,20 | c=4,30,30,5'], ['style.deleteRule(1)', 'd=0,0,200,35 | s=0,0,200,10 | b=0,10,200,20 | c=0,30,30,5']]],
  };
};
globalThis.contentsSaid = (rows = contentRows()) => {
  const wrong = [], n = (v) => Math.round(v * 10) / 10;
  for (const [name, [css, attributes, inside, steps]] of Object.entries(rows)) {
    const frame = document.createElement('iframe'); frame.style.cssText = 'width: 200px; height: 200px; border: 0'; document.body.append(frame);
    const doc = frame.contentDocument; doc.open(); doc.write(`<!doctype html><style>* { margin: 0 } ${css}</style><details t=d ${attributes}>${inside}</details>`); doc.close();
    const of = Object.fromEntries([...doc.querySelectorAll('[t]')].map((e) => [e.getAttribute('t'), e])), e = doc.createElement('div'); e.setAttribute('t', 'e'); e.style.height = '4px';
    for (const [step, wanted] of steps) {
      new Function('d', 's', 'b', 'c', 'e', 'style', step)(of.d, of.s, of.b, of.c, e, doc.querySelector('style').sheet);
      if (!wanted) continue;
      const places = [...doc.querySelectorAll('[t]')].filter((of) => of.getClientRects().length).map((of) => { const r = of.getBoundingClientRect(); return `${of.getAttribute('t')}=${[r.x, r.y, r.width, r.height].map(n).join()}`; }).join(' | ');
      const colors = wanted.includes('rgb') ? ` ${[of.b, of.s].map((of) => getComputedStyle(of).color).join(' ')}` : '', got = places + colors;
      if (got !== wanted) wrong.push(`${name}, ${step || 'at first'}: ${got}, not ${wanted}`);
    }
    frame.remove();
  }
  return wrong.join('\n') || 'ok';
};
