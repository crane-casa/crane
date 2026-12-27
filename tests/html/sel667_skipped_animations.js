// CSS animations and transitions of what `content-visibility` skips (CSS Contain 2, 4.5, 9; GitHub #1396): they go on, and the page hears of their turns and their ends when what they are in
// is seen again. (tests/html/sel667_skipped_animations_test.zig.)
//
// Each test answers with what the page has heard and whether `finished` is there, "while it is skipped | seen again". Firefox 162 and Safari 27.3 say the same but for what a comment names, and so
// does Chrome 160 where the end or the turn comes by itself: one that a script has brought near to it, as here, it tells at once. (css-contain/content-visibility/animation-display-lock.html
// does as much, and Chrome passes it: there the script asks for the style behind that.)
globalThis.skipped = (() => {
  document.head.innerHTML = `<style>body { margin: 0 } @keyframes k { from { opacity: 0 } to { opacity: 1 } } .box { contain-intrinsic-size: 100px }
    .an { animation: k 20s linear } .turns { animation: k 10s linear 2 } .tr { transition: opacity 20s linear; opacity: 1 } .to { opacity: 0 } .before::before { content: 'x'; animation: k 20s linear }</style>`;
  document.body.innerHTML = '<div id=place></div>';
  const place = document.getElementById('place'), frame = () => new Promise((r) => requestAnimationFrame(r));
  const frames = async (n) => { for (let i = 0; i < n; i++) await frame(); await new Promise((r) => setTimeout(r, 0)); };
  const types = ['animationstart', 'animationiteration', 'animationend', 'animationcancel', 'transitionrun', 'transitionstart', 'transitionend', 'transitioncancel'];
  const listen = (e) => { e.heard = []; for (const t of types) e.addEventListener(t, (x) => { if (x.target === e) e.heard.push(t.replace(/animation|transition/, '')); }); return e; };
  const names = (e) => e.heard.join(' ') || 'nothing';
  const make = (cls, inner = 'x') => { place.innerHTML = `<div class=box><p class="${cls}">${inner}</p></div>`; return [place.firstChild, listen(place.firstChild.firstChild)]; };
  // Its contents are skipped, in one way or the other, and are there again.
  const ways = {
    hidden: [(c) => { c.style.contentVisibility = 'hidden'; }, (c) => { c.style.contentVisibility = ''; }],
    auto: [(c) => { c.style.contentVisibility = 'auto'; c.style.marginTop = '5000px'; }, (c) => { c.style.marginTop = ''; }],
  };
  // `animation` is a moment before `to` when its element is skipped, and three frames later behind it.
  const passes = async (way, c, e, animation, to) => {
    let done = false; animation.finished.then(() => { done = true; }, () => {});
    await animation.ready; await frames(2); ways[way][0](c); await frames(2); animation.currentTime = to - 1; await frames(4);
    const there = `${names(e)}, ${done}`; ways[way][1](c); await frames(4); return `${there} | ${names(e)}, ${done}`;
  };
  const tests = {
    async 'an animation ends'(way) { const [c, p] = make('an'); return passes(way, c, p, p.getAnimations()[0], 20000); },
    async 'an animation has another turn'(way) { const [c, p] = make('turns'); return passes(way, c, p, p.getAnimations()[0], 10000); },
    async 'a transition ends'(way) { const [c, p] = make('tr'); getComputedStyle(p).opacity; p.className = 'tr to'; return passes(way, c, p, p.getAnimations()[0], 20000); },
    // A style looks at it once it has ended, which ends it for its element. The page has a listener at it, and a property, and no more hold on it than getAnimations() gave.
    // (All three tell all four. Firefox and Safari have `finish` before `end`, Safari at once, and Chrome tells everything at once here.)
    async 'a transition ends, and a style is asked for'(way) {
      const [c, p] = make('tr'); getComputedStyle(p).opacity; p.className = 'tr to'; const collect = globalThis.collectNow ?? (() => {});
      await (async () => { const a = p.getAnimations()[0]; a.mine = 'its own'; a.onfinish = (x) => { p.heard.push(`finish, ${x.target.mine}`); }; await a.ready; await frames(2); ways[way][0](c); await frames(2); a.currentTime = 19999; })();
      await frames(4); p.style.color = 'red'; getComputedStyle(p).color; await frames(2); collect(); await frames(1); collect(); await frames(1); const there = names(p); ways[way][1](c); await frames(4); return `${there} | ${names(p)}`;
    },
    // A style is what it is at the time that a script asks for it.
    async 'the style goes on'(way) { const [c, p] = make('an'), a = p.getAnimations()[0]; await a.ready; ways[way][0](c); await frames(2); const said = []; for (const at of [5000, 15000]) { a.currentTime = at; a.pause(); said.push(getComputedStyle(p).opacity); } return said.join(' '); },
    // (Safari tells of the beginning at once.)
    async 'an animation begins, and is asked for'(way) { const [c, p] = make(''); await frames(2); ways[way][0](c); await frames(2); p.className = 'an'; const n = p.getAnimations().length; await frames(3); const there = names(p); ways[way][1](c); await frames(3); return `${n}, ${there} | ${names(p)}`; },
    // The element that skips its contents is seen itself, and what its style says of its ::before is its own, as in all three.
    async 'its own animation'(way) { const [c] = make(''); listen(c); c.classList.add('an'); return passes(way, c, c, c.getAnimations()[0], 20000); },
    async 'the animation of its ::before'(way) { const [c] = make(''); listen(c); c.classList.add('before'); return passes(way, c, c, c.getAnimations({ subtree: true })[0], 20000); },
    async 'the animation of a ::before in it'(way) { const [c, p] = make('before'); return passes(way, c, p, p.getAnimations({ subtree: true })[0], 20000); },
    // One that a script made, and one that its element's style says no more, are nobody's.
    async 'an animation of a script'(way) { const [c, p] = make(''); return passes(way, c, p, p.animate([{ opacity: 0 }, { opacity: 1 }], 20000), 20000); },
    async 'an animation that its element has lost'(way) { const [c, p] = make('an'), a = p.getAnimations()[0]; await a.ready; await frames(2); ways[way][0](c); p.className = ''; p.getAnimations(); a.play(); return passes(way, c, p, a, 20000); },
  };
  return { names: Object.keys(tests), ways: Object.keys(ways), run: async (name, way) => { let said; try { said = await tests[name](way); } catch (e) { said = `threw ${e.message}`; } place.innerHTML = ''; return said; } };
})();
// In a closed details, whose contents are skipped as by `content-visibility: hidden` (HTML 15.5.4).
globalThis.skippedDetails = async () => {
  const place = document.getElementById('place'), frame = () => new Promise((r) => requestAnimationFrame(r)); place.innerHTML = '<details open><summary>s</summary><p class=an>x</p></details>';
  const d = place.firstChild, p = d.lastChild, heard = []; for (const t of ['animationstart', 'animationend']) p.addEventListener(t, () => heard.push(t.slice(9)));
  const a = p.getAnimations()[0]; await a.ready; await frame(); await frame(); d.open = false; await frame(); await frame(); a.currentTime = 19999; for (let i = 0; i < 4; i++) await frame();
  const there = heard.join(' '); d.open = true; for (let i = 0; i < 4; i++) await frame(); place.innerHTML = ''; return `${there} | ${heard.join(' ')}`;
};
