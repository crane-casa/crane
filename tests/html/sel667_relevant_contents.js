// `content-visibility: auto` (CSS Contain 2, 4; GitHub #1396): what is in such an element is skipped while the element is off screen, has neither the focus nor the selection in it and
// nothing of the top layer. (tests/html/sel667_relevant_contents_test.zig.)
//
// Each test makes its elements anew and answers with what it saw: heights, a frame at a time, and what `contentvisibilityautostatechange` said. Asked in a window of 1280 by 720 with the
// focus. Chrome 160, Firefox 162 and Safari 27.3 say the same but for what a comment names.
globalThis.relevant = (() => {
  document.head.innerHTML = '<style>body{margin:0; font:16px/20px monospace} .a{content-visibility:auto; contain-intrinsic-size:50px 100px} .p{height:10px; margin:0} #place{position:relative}</style>';
  document.body.innerHTML = '<div id=place></div>';
  const place = document.getElementById('place'), H = innerHeight;
  const frame = () => new Promise((r) => requestAnimationFrame(r)), task = () => new Promise((r) => setTimeout(r, 0));
  const frames = async (n = 2) => { for (let i = 0; i < n; i++) await frame(); await task(); };
  const heard = (e) => { e.heard = []; e.addEventListener('contentvisibilityautostatechange', (x) => e.heard.push(x.skipped)); return e; };
  const at = (top, inner = '<p class=p></p>', cls = 'a', style = '') => { const d = document.createElement('div'); d.className = cls; d.style.cssText = `position:absolute; top:${top}px; width:200px; ${style}`; d.innerHTML = inner; place.append(d); return heard(d); };
  const each = async (d, n, said) => { for (let i = 0; i < n; i++) { await frame(); said.push(d.offsetHeight); } };
  const tests = {
    // It is not known where it is before the first frame: it skips its contents until then.
    async 'off screen'() { const d = at(5 * H), before = d.offsetHeight; await frames(3); return [before, d.offsetHeight, d.heard]; },
    // (Chrome says that it skips them first, as it does before it was looked at.)
    async 'on screen'() { const d = at(10), said = [d.offsetHeight]; await each(d, 3, said); await frames(); return [...said, d.heard]; },
    // Half a window around the window is near enough, as the text suggests and Firefox has it. (Chrome has one and a half, Safari none.)
    async 'how near'() { const all = [0, 0.1, 0.25, 0.45, 0.55, 0.75, 1.05, 1.45, 1.55, 2].map((n) => at(H + n * H + 1)); await frames(4); return all.map((d) => d.offsetHeight === 10 ? 1 : 0).join(''); },
    async 'how near to the side'() { const all = [0, 0.1, 0.25, 0.45, 0.55, 0.95, 1.05, 1.45, 1.55, 2].map((n) => at(10, undefined, 'a', `left:${innerWidth + n * innerWidth + 1}px`)); await frames(4); return all.map((d) => d.offsetHeight === 10 ? 1 : 0).join(''); },
    // It is found in the next frame, and is so in the one after that. It goes on with the size that it was seen with, though its `contain-intrinsic-size` does not say `auto`.
    // (In Chrome it comes a frame later.)
    async 'scrolled to'() { const d = at(5 * H); at(8 * H, '', 'x'); await frames(3); d.heard.length = 0; scrollTo(0, 5 * H - 20); const said = [d.offsetHeight]; await each(d, 3, said); await frames(); said.push(d.heard); scrollTo(0, 0); await each(d, 3, said); await frames(); return [...said, d.heard]; },
    // The focus and the selection count at once. (Firefox was asked without a window that has the focus.)
    async 'focus in it'() { const d = at(5 * H, '<p class=p tabindex=0></p>'); await frames(3); d.heard.length = 0; d.firstChild.focus({ preventScroll: true }); const said = [d.offsetHeight]; await each(d, 2, said); await frames(); said.push(d.heard); d.firstChild.blur(); getSelection().removeAllRanges(); await frames(3); return [...said, d.offsetHeight, d.heard]; },
    async 'focus on it'() { const d = at(5 * H); d.tabIndex = 0; await frames(3); d.focus({ preventScroll: true }); await frames(3); return [d.offsetHeight, d.heard]; },
    // So they do before anybody has looked where it is, and it skips its contents again when they go: a script that asks right then hears both. (Firefox as above.)
    async 'the selection and the focus come and go, at once'() { const d = at(5 * H, '<p class=p tabindex=0>text</p>'), said = [d.offsetHeight]; getSelection().selectAllChildren(d.firstChild); said.push(d.offsetHeight); getSelection().removeAllRanges(); said.push(d.offsetHeight); d.firstChild.focus({ preventScroll: true }); said.push(d.offsetHeight); d.firstChild.blur(); getSelection().removeAllRanges(); said.push(d.offsetHeight); await frames(3); return [...said, d.offsetHeight]; },
    // The view goes to where the box is then, 710 from the top of the window: as low as it can be seen.
    async 'focus and the view'() { const d = at(5 * H, '<p style="height:300px;margin:0"></p><p class=p tabindex=0></p>'); at(9 * H, '', 'x'); await frames(3); d.lastChild.focus(); const seen = () => { const r = d.lastChild.getBoundingClientRect(); return r.top >= 0 && r.bottom <= H; }; const said = [seen(), d.offsetHeight]; await frames(3); return [...said, seen(), d.offsetHeight]; },
    async 'the selection in it'() { const d = at(5 * H, '<p class=p>text</p>'); await frames(3); getSelection().selectAllChildren(d.firstChild); const said = [d.offsetHeight]; await each(d, 2, said); getSelection().removeAllRanges(); await frames(4); return [...said, d.offsetHeight, d.heard]; },
    async 'the selection around it'() { const d = at(5 * H, '<p class=p>text</p>'); at(6 * H, 'x', 'x'); await frames(3); getSelection().selectAllChildren(place); await frames(3); return [d.offsetHeight, d.heard]; },
    async 'a caret in it'() { const d = at(5 * H, '<p class=p>text</p>'); await frames(3); getSelection().collapse(d.firstChild.firstChild, 2); await frames(3); return [d.offsetHeight, d.heard]; },
    // (In Firefox a popover in it is no reason.)
    async 'a popover in it'() { const d = at(5 * H, '<p class=p></p><div popover style="width:10px;height:10px;border:0;padding:0"></div>'); await frames(3); d.lastChild.showPopover(); const said = [d.offsetHeight, d.lastChild.offsetHeight]; await each(d, 2, said); d.lastChild.hidePopover(); await frames(4); return [...said, d.offsetHeight, d.heard]; },
    async 'the size that it was seen with'() { const d = at(10); await frames(3); d.style.top = `${5 * H}px`; await frames(4); const said = [d.offsetHeight, d.heard]; d.style.containIntrinsicSize = 'none'; await frames(2); said.push(d.offsetHeight); d.style.containIntrinsicSize = '50px 70px'; await frames(2); return [...said, d.offsetHeight]; },
    // Its `contain-intrinsic-size` computes to one that says `auto`, whatever its box is, and so does a child's that takes it from there (csswg-drafts #8407).
    async 'what its intrinsic size computes to'() {
      const say = (style, inner = '', of = (d) => d) => { const d = at(5 * H, inner, 'a', style); return getComputedStyle(of(d)).containIntrinsicSize; };
      return ['', 'contain-intrinsic-size:none', 'contain-intrinsic-size:100px 50px', 'contain-intrinsic-size:auto none 50px', 'contain-intrinsic-size:unset; contain-intrinsic-width:100px', 'contain-intrinsic-size:100px; display:inline; position:static', 'contain-intrinsic-size:100px; display:none', 'contain-intrinsic-size:100px; content-visibility:hidden']
        .map((s) => say(s)).concat(say('contain-intrinsic-size:100px', '<b style="contain-intrinsic-size:inherit"></b>', (d) => d.firstChild)).join(', ');
    },
    // That is the value of an element that skips by itself, and is gone with it, though its rules say so still: the size is the one that they give then, at once. (The style of the third
    // one of a kind is made of what the rules make of all three.)
    async 'hidden by its style attribute'() {
      const d = [at(10), at(40), at(70)][2], say = () => `${d.offsetHeight} (${getComputedStyle(d).containIntrinsicHeight})`; await frames(3); const said = [say()];
      for (const v of ['hidden', 'visible', 'hidden', 'auto', '']) { d.style.contentVisibility = v; said.push(say()); await frames(3); if (d.offsetHeight !== parseInt(said.at(-1))) said.push(d.offsetHeight); }
      return said;
    },
    async 'no intrinsic size'() { const d = at(5 * H, undefined, 'a', 'contain-intrinsic-size:none'); await frames(3); return [d.offsetHeight, d.heard]; },
    // The inner one is looked at when what is around it is there. (Safari says that it skips first, Chrome so of both.)
    async 'one in another'() { const d = at(10, '<div class=a><p class=p></p></div>'), e = heard(d.firstChild), said = [d.offsetHeight, e.offsetHeight]; await frames(5); return [...said, d.offsetHeight, e.offsetHeight, d.heard, e.heard]; },
    // What is in one that is skipped has no state of its own, as in Chrome. (Firefox and Safari say that the inner one skips its contents too.)
    async 'one in another, off screen'() { const d = at(5 * H, '<div class=a><p class=p></p></div>'), e = heard(d.firstChild); await frames(3); return [d.offsetHeight, d.heard, e.heard]; },
    async 'what is in it is asked'() { const d = at(5 * H, '<p class=p>text</p>'); await frames(3); const r = d.firstChild.getBoundingClientRect(); return [r.width, r.height, r.top - d.getBoundingClientRect().top, d.firstChild.offsetHeight, d.firstChild.getClientRects().length, d.offsetHeight, d.scrollHeight]; },
    async 'texts'() { const d = at(5 * H, '<p class=p>text</p>'); await frames(3); return [JSON.stringify(d.innerText), JSON.stringify(d.firstChild.innerText), JSON.stringify(place.innerText), d.textContent]; },
    async 'checkVisibility()'() { const d = at(5 * H, '<p class=p>text</p>'); await frames(3); const o = { contentVisibilityAuto: true }; return [d.checkVisibility(), d.checkVisibility(o), d.firstChild.checkVisibility(), d.firstChild.checkVisibility(o)]; },
    async 'observed sizes'() { const d = at(5 * H, '<p class=p>text</p>'), said = [], o = new ResizeObserver((l) => l.forEach((e) => said.push((e.target === d ? 'it ' : 'in ') + e.contentRect.height))); o.observe(d); o.observe(d.firstChild); await frames(4); d.firstChild.style.height = '20px'; await frames(3); said.push('-'); d.style.top = '10px'; await frames(4); o.disconnect(); return said; },
    async 'observed crossings'() { const d = at(5 * H, '<p class=p>text</p>'), said = [], o = new IntersectionObserver((l) => l.forEach((e) => said.push(`${e.target === d ? 'it' : 'in'} ${e.isIntersecting} ${e.boundingClientRect.height}`)), { rootMargin: '10000px' }); o.observe(d); o.observe(d.firstChild); await frames(4); o.disconnect(); return said; },
    // One that leaves the document is looked at anew when it is back, and has forgotten its size. (Firefox leaves it as it was.)
    async 'taken out and put back'() { const d = at(10); await frames(3); d.remove(); await frames(2); place.append(d); const s = d.offsetHeight; await frames(3); return [s, d.offsetHeight, d.heard]; },
    async 'visible, and again'() { const d = at(5 * H); await frames(3); d.className = ''; const s = d.offsetHeight; await frames(3); d.className = 'a'; const t = d.offsetHeight; await frames(3); return [s, t, d.offsetHeight, d.heard]; },
    // (In Chrome the scroller has the margin too.)
    async 'in a scroller'() { const s = at(10, '<div style="height:300px"></div><div class=a><p class=p></p></div><div style="height:2000px"></div><div class=a><p class=p></p></div>', 'x', 'height:100px; overflow:auto'); await frames(4); const a = [...s.querySelectorAll('.a')], said = a.map((e) => e.offsetHeight); s.scrollTop = 250; await frames(4); return [...said, ...a.map((e) => e.offsetHeight)]; },
    async 'a line'() { const d = at(5 * H, '<span class=a>text</span>', 'x'); await frames(3); return [d.offsetHeight, d.firstChild.offsetHeight > 10]; },
    // It has the containments while it is seen too: the margins stay in it, and what is fixed.
    async 'containment'() { const d = at(10, '<p class=p style="margin-top:7px"></p><i style="position:fixed; top:0; left:0; width:3px; height:3px"></i>'); await frames(3); const s = getComputedStyle(d); return [d.offsetHeight, d.lastChild.getBoundingClientRect().top - d.getBoundingClientRect().top, s.contain, s.contentVisibility]; },
    async 'into view, from it'() { const d = at(5 * H, '<p style="height:300px;margin:0"></p><p class=p></p>'); at(9 * H, '', 'x'); await frames(3); d.lastChild.scrollIntoView(); const seen = () => { const r = d.lastChild.getBoundingClientRect(); return r.top >= 0 && r.bottom <= H; }; const said = [seen(), d.offsetHeight]; await frames(3); return [...said, seen(), d.offsetHeight]; },
    async 'into view, before anybody has looked'() { const d = at(5 * H, '<p class=p></p>'); at(9 * H, '', 'x'); d.lastChild.scrollIntoView(); return scrollY > H; },
    async 'a frame in it'() { const d = at(5 * H, '<iframe srcdoc="<script>let n = 0; const f = () => { n++; parent.postMessage(n); requestAnimationFrame(f); }; requestAnimationFrame(f);</' + 'script>"></iframe>'); let n = 0; const h = (e) => n = e.data; addEventListener('message', h); await new Promise((r) => d.firstChild.onload = r); await frames(6); await task(); removeEventListener('message', h); return [n > 1 ? 'runs' : 'waits']; },
  };
  const clear = async () => { scrollTo(0, 0); getSelection().removeAllRanges(); document.activeElement?.blur?.(); place.innerHTML = ''; await frames(3); };
  const run = async (name) => { let said; try { said = [await tests[name]()].flat(9).join(' '); } catch (e) { said = `threw ${e.message}`; } await clear(); return said; };
  return { names: Object.keys(tests), run, all: async () => { const out = []; for (const name of Object.keys(tests)) out.push(`${name}: ${await run(name)}`); return out.join('\n'); } };
})();
