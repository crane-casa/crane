// Whether a box that is placed by an anchor is seen while the anchor is not (CSS Anchor Positioning 1 6.6, `position-visibility`; GitHub #2408). Each row is a page, steps, and after
// them whether `x` is at a point of its own (1), what checkVisibility({ visibilityProperty: true }) says of it (v), and its `visibility` as computed.
//
// Asked of Chrome 160, Firefox 162 and Safari 27.3 on January 1, 2027. The first is as here in each of them, but where a row says otherwise. The second is `v` in all three, whatever is
// seen: by the text the property "computes to force-hidden", and so a box that nobody sees is none that is visible. The third is as here in all.
globalThis.sightRows = (() => {
  const page = (anchor, x, style, more) => `<style>body{margin:0}#s{width:200px;height:100px;overflow:auto;${style || ''}}#in{height:900px}#a{anchor-name:--a;width:50px;height:20px;${anchor || ''}}` +
    `#x{position:absolute;position-anchor:--a;left:anchor(right);top:anchor(top);width:30px;height:10px;${x || ''}}</style><div style="height:120px"></div><div id=w style="position:relative;height:300px"><div id=s><div id=in><div id=a></div></div></div><div id=x>${more || ''}</div></div>`;
  const scroll = (y) => () => { s.scrollTop = y; };
  const inFront = (html) => html.replace('<div id=x></div></div>', '<div id=y style="position:absolute;position-anchor:--x;left:anchor(right);top:anchor(top);width:20px;height:10px"></div></div>').replace('<div id=s>', '<div id=x style="anchor-name:--x"></div><div id=s>');
  return [
    ['in sight', page(), () => {}, '1 v visible'],
    ['scrolled by a part', page(), scroll(10), '1 v visible'],
    ['scrolled away', page(), scroll(20), '0 - visible'],
    ['and back', page(), async () => { s.scrollTop = 50; await frames(); s.scrollTop = 5; }, '1 v visible'],
    ['always', page('', 'position-visibility:always'), scroll(50), '1 v visible'],
    // (Chrome shows none.)
    ['anchors-valid alone', page('', 'position-visibility:anchors-valid'), scroll(50), '1 v visible'],
    ['changed to always', page(), async () => { s.scrollTop = 50; await frames(); x.style.positionVisibility = 'always'; }, '1 v visible'],
    ['overflow: clip', page('position:relative;top:-30px', '', 'overflow:clip'), () => {}, '0 - visible'],
    ['in the box that clips, with it', page('', '').replace('<div id=s>', '<div id=s style="position:relative">').replace('<div id=x></div></div>', '</div>').replace('<div id=a></div>', '<div id=a></div><div id=x></div>'), scroll(0), '1 v visible'],
    // (The box that the anchor sticks in is scrolled by 300: where the flow has the anchor nothing of it would be seen.)
    ['an anchor that sticks', page('position:sticky;top:0'), scroll(300), '1 v visible'],
    ['a hidden anchor', page('visibility:hidden'), () => {}, '0 - visible'],
    // (Safari shows it until something is laid out.)
    ['an anchor that is hidden later', page(), async () => { await frames(); a.style.visibility = 'hidden'; }, '0 - visible'],
    // (Safari shows none.)
    ['an anchor without a size, in sight', page('width:0;height:0'), () => {}, '1 v visible'],
    ['what is in it', page('', '', '', '<p id=p style="margin:0;height:5px;visibility:visible"></p>'), scroll(50), '0 - visible'],
    ['an anchor on no default: by name alone', page('', 'position-anchor:none;left:anchor(--a right);top:anchor(--a top)'), scroll(50), '1 v visible'],
    // (Chrome shows it.)
    ['anchors-valid, and there is none', page('anchor-name:none', 'left:anchor(right, 5px);top:anchor(top, 5px);position-visibility:anchors-valid'), () => {}, '0 - visible'],
    ['the initial value, and there is none', page('anchor-name:none', 'left:anchor(right, 5px);top:anchor(top, 5px)'), () => {}, '1 v visible'],
    ['no-overflow with room', page('', 'position-visibility:no-overflow'), () => {}, '1 v visible'],
    ['no-overflow without room', page('', 'position-visibility:no-overflow;width:400px;right:0;left:anchor(right);justify-self:start', 'width:100px').replace('height:300px', 'height:300px;width:120px'), () => {}, '0 - visible'],
    ['no-overflow without an anchor', '<style>body{margin:0}#x{position:absolute;inset:0;width:150px;height:10px;position-visibility:no-overflow}</style><div style="position:relative;width:100px;height:100px"><div id=x></div></div>', () => {}, '0 - visible'],
  ];
})();
globalThis.frames = async () => { for (let i = 0; i < 3; i++) await new Promise(requestAnimationFrame); };
globalThis.sightAnswers = async () => {
  const out = [], is = (e) => { const r = e.getBoundingClientRect(), at = document.elementsFromPoint(r.left + 3, r.top + 3); return at.includes(e) || e.contains(at[0]) ? 1 : 0; };
  for (const [name, html, steps, expected] of globalThis.sightRows) {
    document.body.innerHTML = html;
    let said;
    try { await frames(); await steps(); await frames(); said = `${is(x)} ${x.checkVisibility({ visibilityProperty: true }) ? 'v' : '-'} ${getComputedStyle(x).visibility}`; } catch (e) { said = String(e); }
    if (said !== expected) out.push(`${name}: ${said}, not ${expected}`);
  }
  document.body.innerHTML = '';
  return out.join('\n') || 'ok';
};
