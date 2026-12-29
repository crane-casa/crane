// How high a box of `height: 100%` is in a page without a doctype whose frame says its margins (HTML 15.3.2, Quirks Mode 3.5 and 3.7; GitHub #1709, #1746): as high as the
// window less the margins of the body, whoever says those. For sites2_frame_heights_test.zig, and for any browser: `table()`, a promise of where each box is.
(() => {
  const frame = (inside, attributes = {}) => {
    const f = document.createElement('iframe');
    for (const [name, value] of Object.entries(attributes)) f.setAttribute(name, value);
    f.style.cssText = 'width: 300px; height: 150px; border: 0';
    document.body.replaceChildren(f);
    // (No srcdoc of a frame is in quirks mode.)
    f.contentDocument.write(inside);
    f.contentDocument.close();
    return f;
  };
  const place = (f) => { const r = f.contentDocument.getElementById('t').getBoundingClientRect(); return [r.x, r.y, r.width, r.height].map(Math.round).join(' '); };

  globalThis.table = async () => {
    const lines = [];
    for (const [says, attributes] of [['nothing', {}], ['20 and 10', { marginheight: 20, marginwidth: 10 }], ['0 and 0', { marginheight: 0, marginwidth: 0 }], ['20', { marginheight: 20 }]]) {
      for (const [box, html] of [['height: 100%', '<div id=t style="height: 100%"></div>'], ['a table of 100%', '<table id=t height="100%" cellspacing=0 cellpadding=0 border=0><tr><td></table>'], ['half as high, in a box', '<div><div id=t style="height: 50%"></div></div>']]) {
        lines.push(`the frame says ${says}, ${box} | ${place(frame(`<body>${html}`, attributes))}`);
      }
    }
    const f = frame('<body><div id=t style="height: 100%"></div>', { marginheight: 20 }), places = [place(f)];
    f.setAttribute('marginheight', 5);
    places.push(place(f));
    f.removeAttribute('marginheight');
    places.push(place(f));
    lines.push(`20, then 5, then none | ${places.join(', ')}`);
    lines.push(`with a doctype | ${place(frame('<!doctype html><body><div id=t style="height: 100%">', { marginheight: 20 }))}`);
    document.body.replaceChildren();
    return lines.join('\n');
  };
})();
