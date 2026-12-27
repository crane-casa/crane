// How far the text of a page in a frame keeps from its edges: the body's own attributes, and `marginheight` and `marginwidth` of the frame that it is in
// (HTML 15.3.2). For sites2_frame_margins_test.zig, and for any browser: `table()` and `textsOwn()`, promises of the computed margins, top right bottom left.
(() => {
  const wait = (ms) => new Promise((next) => setTimeout(next, ms));
  // `inside`: what is in its srcdoc, or null for the first document of a frame; `attributes`: the frame's.
  const frame = (inside, attributes = {}) => new Promise((done) => {
    const f = document.createElement('iframe');
    for (const [name, value] of Object.entries(attributes)) f.setAttribute(name, value);
    if (inside !== null) f.srcdoc = inside;
    f.onload = () => done(f);
    document.body.replaceChildren(f);
    if (inside === null) done(f);
  });
  const margins = (f, body = f.contentDocument.body) => { const s = f.contentWindow.getComputedStyle(body); return [s.marginTop, s.marginRight, s.marginBottom, s.marginLeft].map(parseFloat).join(' '); };
  const page = (own = '') => `<!doctype html><body ${own}>x`;
  // A page without a doctype. (No srcdoc of a frame is in quirks mode.)
  const quirky = async (inside, attributes) => { const f = await frame(null, attributes); f.contentDocument.write(inside); f.contentDocument.close(); return f; };
  const said = async (origin) => {
    // From inside, where nobody else may look.
    const heard = new Promise((done) => addEventListener('message', (event) => done(event.data), { once: true }));
    await frame(null, { marginheight: 1, marginwidth: 2, src: origin });
    return heard;
  };

  globalThis.table = async () => {
    const lines = [], say = (name, value) => lines.push(`${name} | ${value}`);
    say('no attribute', margins(await frame(page())));
    for (const attributes of [{ marginheight: 0, marginwidth: 0 }, { marginheight: 0 }, { marginwidth: 3 }, { marginheight: 'x', marginwidth: 3 }, { marginheight: '' }, { marginheight: -3 }, { marginheight: '5%' }, { marginheight: '4px' }, { marginheight: 2.7 }, { marginheight: ' 6' }]) {
      say(JSON.stringify(attributes), margins(await frame(page(), attributes)));
    }
    const both = { marginheight: 1, marginwidth: 2 };
    for (const own of ['', 'marginheight=x', 'marginheight=x marginwidth=x', 'topmargin=x', 'topmargin=-1', 'bottommargin=5', 'rightmargin=5']) say(`1 and 2, <body ${own}>`, margins(await frame(page(own), both)));
    say('1 and 2, body { margin: 3px }', margins(await frame(`<style>body { margin: 3px }</style>${page()}`, both)));
    { const f = await quirky('<body>x', both); say('1 and 2, in quirks mode', `${f.contentDocument.compatMode}, ${margins(f)}`); }
    say('1 and 2, the first document of the frame', margins(await frame(null, both)));
    // The body's own, in any page.
    for (const own of ['topmargin=5', 'leftmargin=5', 'marginheight=5', 'marginwidth=5', 'bottommargin=6 topmargin=5', 'marginheight=x topmargin=5', 'topmargin=5 marginheight=x', 'marginheight="" topmargin=5', 'topmargin=5%', 'leftmargin=5.5', 'marginheight=x', 'topmargin=-1']) say(`<body ${own}>`, margins(await frame(page(own))));
    say('x and x, <body topmargin=5>', margins(await frame(page('topmargin=5'), { marginheight: 'x', marginwidth: 'x' })));
    {
      const f = await frame(page(), both), inner = f.contentDocument;
      f.setAttribute('marginheight', 9);
      const now = margins(f);
      f.marginWidth = 7;
      say('another number, and by its member', `${now}, ${margins(f)}`);
      const other = inner.createElement('body');
      inner.body.append(other);
      say('a body in the body', margins(f, other));
      inner.body.replaceWith(inner.createElement('body'));
      say('another body', margins(f));
      inner.body.setAttribute('topmargin', 'x');
      const kept = margins(f);
      f.removeAttribute('marginheight');
      say('the attribute goes', `${kept}, ${margins(f)}`);
      f.setAttribute('marginheight', 4);
      say('and comes', margins(f));
      inner.body.setAttribute('style', 'margin-top: revert; margin-left: unset; margin-right: revert-layer');
      say('revert, unset, revert-layer', margins(f));
    }
    {
      const f = await frame('<frameset rows="50%,50%"><frame marginheight=1 marginwidth=2 src="about:blank"><frame src="about:blank"></frameset>');
      await wait(50);
      const [one, two] = f.contentDocument.querySelectorAll('frame');
      const before = `${margins(one)}, ${margins(two)}`;
      two.setAttribute('marginwidth', 6);
      say('frames of a frameset', `${before}, ${margins(two)}`);
    }
    say('a page of another origin', await said(`data:text/html,${encodeURIComponent('<!doctype html><body>x<script>parent.postMessage([getComputedStyle(document.body).marginTop, getComputedStyle(document.body).marginRight].map(parseFloat).join(" "), "*")</' + 'script>')}`));
    document.body.replaceChildren();
    return lines.join('\n');
  };

  // In what follows the three browsers differ, and Firefox 162 goes by the text.
  globalThis.textsOwn = async () => {
    const lines = [], say = (name, value) => lines.push(`${name} | ${value}`), both = { marginheight: 1, marginwidth: 2 };
    for (const own of ['marginheight=5', 'marginwidth=5', 'topmargin=5', 'leftmargin=5', 'marginheight=0', 'marginheight=5 topmargin=6', 'topmargin=6 marginheight=5', 'marginheight=x topmargin=5']) say(`1 and 2, <body ${own}>`, margins(await frame(page(own), both)));
    for (const own of ['marginheight=5 topmargin=6', 'topmargin=6 marginheight=5', 'topmargin=5 bottommargin=6', 'leftmargin=5 rightmargin=6', 'bottommargin=5', 'rightmargin=5']) say(`<body ${own}>`, margins(await frame(page(own))));
    document.body.replaceChildren();
    return lines.join('\n');
  };
})();
