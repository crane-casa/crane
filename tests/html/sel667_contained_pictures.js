// How large a replaced element is with size containment (CSS Contain 2 3.1 and 3.2): it has no size and no ratio of its own there, but `contain-intrinsic-size`, on a line as
// well as in a block. Chrome 160 and Firefox 162 agree in every row, but that the sign for a missing picture is 24 px high in Firefox; `high`: how high each is of itself,
// which `inline-size` leaves it. (tests/html/sel667_contained_pictures_test.zig; a browser runs it as it stands.)
globalThis.containedRows = () => {
  const drawing = (attributes) => `data:image/svg+xml,<svg xmlns="http://www.w3.org/2000/svg" ${attributes}/>`;
  const kinds = {
    'a picture': [`<img class=k src='${drawing('width="100" height="50"')}'>`, 50], 'one with a ratio alone': [`<img class=k src='${drawing('viewBox="0 0 2 1"')}'>`, 150],
    'one that did not come': ['<img class=k src="data:image/png,x">', 16], 'a canvas': ['<canvas class=k></canvas>', 150], 'a drawing': ['<svg class=k></svg>', 150],
    'a drawing with a ratio': ['<svg class=k viewBox="0 0 2 1"></svg>', 150], 'a video': ['<video class=k></video>', 150], 'a frame': ['<iframe class=k></iframe>', 150],
    'an object': ['<object class=k type="text/html" data="data:text/html,x"></object>', 150],
    'an image button': [`<input type=image class=k src='${drawing('width="100" height="50"')}'>`, 50],
  };
  const rows = [];
  for (const [kind, [html, high]] of Object.entries(kinds)) {
    const row = (style, ...want) => rows.push([`${kind}, ${style}`, html.replace('class=k', `class=k style="${style}"`), want]);
    row('contain: inline-size', 0, high);
    row('contain: size', 0, 0);
    row('contain: strict', 0, 0);
    row('container-type: inline-size', 0, high);
    row('content-visibility: hidden', 0, 0);
    row('contain: size; contain-intrinsic-size: 30px 40px', 30, 40);
    row('contain: inline-size; contain-intrinsic-size: 30px 40px', 30, high);
    row('contain: size; aspect-ratio: 2 / 1; width: 60px', 60, 30);
    row('contain: size; aspect-ratio: auto 2 / 1; height: 60px', 120, 60);
    row('contain: size; min-width: 25px', 25, 0);
    if (kind === 'one that did not come') continue; // (A block of its own in Chrome.)
    row('contain: size; width: 60px', 60, 0);
    row('display: block; contain: size', 0, 0);
    row('display: block; contain: inline-size', 0, high);
    row('contain: paint', ...(kind === 'one with a ratio alone' || kind === 'a drawing with a ratio' ? [400, 200] : [high * 2, high]));
  }
  return rows;
};
globalThis.contained = async () => {
  const wrong = [], all = containedRows(), place = document.createElement('div');
  place.innerHTML = '<style>.k { border: 0; margin: 0; padding: 0 }</style>' + all.map(([, html]) => `<div style="width: 400px">${html}</div>`).join('');
  const elements = [...place.querySelectorAll('.k')], there = Promise.all(elements.filter((e) => e.hasAttribute('src') || e.hasAttribute('data')).map((e) => new Promise((r) => { e.onload = e.onerror = r; })));
  document.body.append(place); await there;
  const say = (e) => { const r = e.getBoundingClientRect(); return [Math.round(r.width), Math.round(r.height)]; };
  all.forEach(([name, , want], i) => { const got = say(elements[i]); if (String(got) !== String(want)) wrong.push(`${name}: ${got}, not ${want}`); });
  // From one to the other and back, on a line and as a block.
  const picture = elements[0];
  for (const [style, want] of [['', '100,50'], ['contain: size', '0,0'], ['contain: inline-size', '0,50'], ['', '100,50'], ['display: block; contain: size', '0,0'], ['display: block', '100,50']]) {
    picture.style.cssText = style; const got = String(say(picture)); if (got !== want) wrong.push(`then ${style || 'nothing'}: ${got}, not ${want}`);
  }
  place.remove(); return wrong.length ? `${wrong.length} of ${all.length}:\n${wrong.join('\n')}` : 'ok';
};
