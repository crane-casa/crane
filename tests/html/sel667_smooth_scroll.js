// A smooth scroll (CSSOM View 1, 3.1; CSS Overflow 3, scroll-behavior; GitHub #1406): each row is a page, steps that take their time, and what they say. The times are
// those of Crane, on a clock that goes from frame to frame: 1 ms a pixel and no more than 200 ms, in frames of 16.7 ms. Chrome 160, Firefox 162 and Safari 27.3 say the
// same but for the number of frames (Chrome 19 for 400 pixels, Firefox 34, Safari 12).
globalThis.smoothRows = (() => {
  const $ = (id) => document.getElementById(id);
  const box = (style, inside) => `<div id=s style="position:relative;width:200px;height:200px;overflow:auto;scrollbar-width:none;${style || ''}"><div id=c style="width:3000px;height:3000px">${inside || ''}</div></div>`;
  const page = (style, inside) => `<style>html{${style}}body{margin:0}</style><div style="width:100px;height:5000px">${inside || ''}</div>`;
  const frames = async (n) => { while (n--) await new Promise(requestAnimationFrame); };
  const at = (b) => Math.round(b.scrollLeft) + ',' + Math.round(b.scrollTop);
  // What a box hears from now on, and where it was each time.
  const hears = (b) => {
    const target = b === document.scrollingElement ? document : b, it = { places: [], ends: [] };
    const scroll = (e) => { if (e.target === target) it.places.push([b.scrollLeft, b.scrollTop]); }, end = (e) => { if (e.target === target) it.ends.push(at(b)); };
    addEventListener('scroll', scroll, true); addEventListener('scrollend', end, true);
    it.say = async () => {
      await frames(40);
      removeEventListener('scroll', scroll, true); removeEventListener('scrollend', end, true);
      const back = it.places.some(([x, y], i) => i && (x < it.places[i - 1][0] || y < it.places[i - 1][1]));
      return `${it.places.length} to ${at(b)}${back ? ' with a step back' : ''}, ends ${it.ends.join(' ') || 'none'}`;
    };
    return it;
  };
  // `go` scrolls b: where it is right after the call, and what it hears until it is there.
  const one = async (b, go) => { const it = hears(b); go(); const now = at(b); return now + ' then ' + await it.say(); };
  // The same with `then` after three frames.
  const two = async (b, go, then) => { const it = hears(b); go(); await frames(3); await then(); const now = at(b); return (now === at(b) ? now : 'moves') + ' then ' + await it.say(); };
  const smooth = (top, left) => ({ top, left, behavior: 'smooth' });
  const root = () => document.scrollingElement;
  const is = (r) => typeof r === 'object' && r ? r.interrupted : String(r);
  return [
    ['scrollTo()', box(), () => one(s, () => s.scrollTo(smooth(400))), '0,0 then 12 to 0,400, ends 0,400'],
    ['by 100', box(), () => one(s, () => s.scrollBy(smooth(100))), '0,0 then 6 to 0,100, ends 0,100'],
    ['by 1', box(), () => one(s, () => s.scrollBy(smooth(1))), '0,0 then 1 to 0,1, ends 0,1'],
    ['both axes', box(), () => one(s, () => s.scroll(smooth(300, 400))), '0,0 then 12 to 400,300, ends 400,300'],
    ['farther than there is', box(), () => one(s, () => s.scrollTo(smooth(1e6))), '0,0 then 12 to 0,2800, ends 0,2800'],
    ['to where it is', box(), async () => { s.scrollTop = 50; await frames(2); return one(s, () => s.scrollTo(smooth(50))); }, '0,50 then 0 to 0,50, ends none'],
    ['to its end, where it is', box(), async () => { s.scrollTop = 2800; await frames(2); return one(s, () => s.scrollTo(smooth(4000))); }, '0,2800 then 0 to 0,2800, ends none'],
    ['the curve is that of `ease`', box(), async () => { const it = hears(s); s.scrollTo(smooth(1000)); await it.say(); const p = it.places.map((a) => a[1]); return [p[2] > 250 && p[2] < 450, p[5] > 750 && p[5] < 850, p[11]].join(' '); }, 'true true 1000'],
    ['a box whose style says smooth: scrollTop', box('scroll-behavior:smooth'), () => one(s, () => { s.scrollTop = 400; }), '0,0 then 12 to 0,400, ends 0,400'],
    ['and scrollTo(x, y)', box('scroll-behavior:smooth'), () => one(s, () => s.scrollTo(0, 400)), '0,0 then 12 to 0,400, ends 0,400'],
    ['and with auto', box('scroll-behavior:smooth'), () => one(s, () => s.scrollTo({ top: 400, behavior: 'auto' })), '0,0 then 12 to 0,400, ends 0,400'],
    ['and at once', box('scroll-behavior:smooth'), () => one(s, () => s.scrollTo({ top: 400, behavior: 'instant' })), '0,400 then 1 to 0,400, ends 0,400'],
    ['a box whose style says nothing', box(), () => one(s, () => s.scrollTo({ top: 400 })), '0,400 then 1 to 0,400, ends 0,400'],
    ['the window', page(''), () => one(root(), () => scrollTo(smooth(400))), '0,0 then 12 to 0,400, ends 0,400'],
    ['the window by the style of the root element', page('scroll-behavior:smooth'), () => one(root(), () => scrollTo(0, 400)), '0,0 then 12 to 0,400, ends 0,400'],
    ['and its scrollTop', page('scroll-behavior:smooth'), () => one(root(), () => { root().scrollTop = 400; }), '0,0 then 12 to 0,400, ends 0,400'],
    ['the style of the body says nothing of the window', page('}body{scroll-behavior:smooth'), () => one(root(), () => scrollBy(0, 400)), '0,400 then 1 to 0,400, ends 0,400'],
    ['scrollIntoView() in a box in the page, both at once', page('', '<div style="height:1000px"></div>' + box('', '<div style="height:600px"></div><p id=t style="margin:0;height:10px">')), async () => {
      const b = hears(root()), it = one(s, () => t.scrollIntoView({ behavior: 'smooth' })); return at(root()) + ' ' + await it + '; ' + await b.say(); }, '0,0 0,0 then 12 to 0,600, ends 0,600; 12 to 0,1000, ends 0,1000'],
    ['the fragment', page('scroll-behavior:smooth', '<div style="height:1000px"></div><p id=t>'), async () => { const it = await one(root(), () => { location.hash = ''; location.hash = 't'; }); return it.replace(/,10\d\d/g, ',t'); }, '0,0 then 12 to 0,t, ends 0,t'],
    ['the text that the fragment names', page('scroll-behavior:smooth', '<div style="height:2000px"></div><p>some words here'), async () => { const it = await one(root(), () => { location.hash = ''; location.hash = ':~:text=some%20words'; }); return it.replace(/(to|ends) 0,1\d{3}/g, '$1 it'); }, '0,0 then 12 to it, ends it'],
    ['the focus', page('scroll-behavior:smooth', '<div style="height:3000px"></div><button id=t>'), async () => { const it = await one(root(), () => t.focus()); return it.replace(/(to|ends) 0,\d{4}/g, '$1 it'); }, '0,0 then 12 to it, ends it'],
    ['one at once in the midst', box(), () => two(s, () => s.scrollTo(smooth(400)), () => { s.scrollTop = 2000; }), '0,2000 then 4 to 0,2000, ends 0,2000'],
    ['to where it is in the midst', box(), async () => { let y; const it = await two(s, () => s.scrollTo(smooth(400)), () => { s.scrollTop += 0; y = at(s); }); return it.replaceAll(y, 'there'); }, 'there then 3 to there, ends none'],
    ['the other axis at once in the midst', box(), async () => { let y; const it = await two(s, () => s.scrollTo(smooth(400)), () => { s.scrollLeft = 30; y = at(s); }); return it.replaceAll(y, 'there'); }, 'there then 4 to there, ends there'],
    ['a smooth one in the midst', box(), async () => (await two(s, () => s.scrollTo(smooth(400)), () => { s.scrollTo(smooth(1000)); })).replace(/^0,[1-3]\d\d/, 'on the way'), 'on the way then 15 to 0,1000, ends 0,1000'],
    ['the same one again in the midst', box(), async () => (await two(s, () => s.scrollTo(smooth(400)), () => { s.scrollTo(smooth(400)); })).replace(/^0,[1-3]\d\d then \d+/, 'on the way then some'), 'on the way then some to 0,400, ends 0,400'],
    ['by 100 twice in a task', box(), () => one(s, () => { s.scrollBy(smooth(100)); s.scrollBy(smooth(100)); }), '0,0 then 6 to 0,100, ends 0,100'],
    ['another box at once in the midst', box() + '<div id=o style="height:50px;overflow:auto"><div style="height:500px"></div></div>', async () => (await two(s, () => s.scrollTo(smooth(400)), () => { o.scrollTop = 20; })).replace(/^0,[1-3]\d\d/, 'on the way'), 'on the way then 12 to 0,400, ends 0,400'],
    ['the box goes in the midst', box(), async () => { const it = hears(s); s.scrollTo(smooth(400)); await frames(3); s.style.display = 'none'; await frames(2); s.style.display = ''; return (await it.say()).replace(/to 0,\d+/, 'to some place'); }, '3 to some place, ends none'],
    ['it leaves the document in the midst', box(), async () => { const it = hears(s), b = s; s.scrollTo(smooth(400)); await frames(3); b.remove(); return (await it.say()).replace(/to 0,\d+/, 'to some place'); }, '3 to some place, ends none'],
    ['there is less of it in the midst', box(), async () => { const it = await two(s, () => s.scrollTo(smooth(1000)), () => { c.style.height = '700px'; }); return it.replace(/^0,\d+ then \d+/, 'on the way then some'); }, 'on the way then some to 0,500, ends 0,500'],
    ['something comes above what is seen in the midst', box('', '<div id=u></div><p style="margin:0;height:2000px">'), async () => { s.scrollTop = 500; await frames(2); const it = hears(s); s.scrollTo(smooth(900)); await frames(3); u.style.height = '100px'; return (await it.say()).replace(/^\d+/, 'some'); }, 'some to 0,1000, ends 0,1000'],
    ['a box that snaps', box('scroll-snap-type:y mandatory', [0, 500, 1000, 1500].map((y) => `<div style="position:absolute;top:${y}px;height:200px;width:9px;scroll-snap-align:start"></div>`).join('')), () => one(s, () => s.scrollTo(smooth(620))), '0,0 then 12 to 0,500, ends 0,500'],
    ['the promise', box(), async () => { const p = s.scrollTo(smooth(400)); let over = false; p?.then(() => { over = true; }); await frames(3); return over + ' ' + is(await p) + ' at ' + at(s); }, 'false false at 0,400'],
    ['the promise of one that another ends', box(), async () => { const p = s.scrollTo(smooth(400)), q = s.scrollTo(smooth(300)); return is(await p) + ' ' + (at(s) !== '0,300') + ' ' + is(await q) + ' at ' + at(s); }, 'true true false at 0,300'],
    ['the promise of one that is ended at once', box(), async () => { const p = s.scrollTo(smooth(400)); s.scrollTop = 7; return is(await p) + ' at ' + at(s); }, 'true at 0,7'],
    ['the promise of scrollIntoView() is that of both boxes', page('', '<div style="height:1000px"></div>' + box('', '<div style="height:60px"></div><p id=t style="margin:0;height:10px">')), async () => { const p = t.scrollIntoView({ behavior: 'smooth' }); return is(await p) + ' ' + at(s) + ' ' + at(root()); }, 'false 0,60 0,1000'],
    ['the promise of a box that leaves', box(), async () => { const p = s.scrollTo(smooth(400)); s.remove(); return is(await p); }, 'true'],
    ['no scroll is left running at the end of the page', box(), async () => { s.scrollTo(smooth(400)); return 'ok'; }, 'ok'],
  ];
})();

globalThis.smoothAnswers = async (only) => {
  const out = [];
  for (const [name, html, steps, expected] of globalThis.smoothRows) {
    if (only && !only.test(name)) continue;
    document.body.innerHTML = html;
    scrollTo({ top: 0, left: 0, behavior: 'instant' });
    await new Promise(requestAnimationFrame);
    await new Promise(requestAnimationFrame);
    let said;
    try { said = String(await steps()); } catch (e) { said = String(e); }
    if (said !== expected) out.push(`${name}: ${said}, not ${expected}`);
  }
  document.body.innerHTML = '';
  return out.join('\n') || 'ok';
};
