// Frames in one another (GitHub #1373): `nest(depth, css)` puts one into the other, each with `css` as its style, and answers with the windows, the outermost one's
// first. A browser runs this as it stands (no counts there).
globalThis.nest = (depth, css) => {
  const windows = []; let inside = document;
  for (let n = 0; n < depth; n++) {
    const frame = inside.createElement('iframe'); frame.style.cssText = css; inside.body.append(frame); windows.push(frame.contentWindow); inside = frame.contentDocument;
  }
  return windows;
};
// What a frame's window says of itself after each change of a container, three frames and more around it.
globalThis.nestedSteps = () => {
  const said = [], windows = nest(5, 'position: absolute; left: 0; top: 0; width: 200px; height: 100px; border: 0'), last = windows[4], then = (name, change) => { change?.(); said.push(`${name} ${last.innerWidth} ${last.innerHeight} ${last.document.body.offsetWidth}`); };
  const frames = windows.map((w) => w.frameElement);
  then('first'); then('narrower', () => { frames[4].style.width = '90px'; });
  then('hidden', () => { frames[1].style.display = 'none'; }); then('shown', () => { frames[1].style.display = ''; });
  then('hidden twice', () => { frames[0].style.display = 'none'; frames[3].style.display = 'none'; }); then('once', () => { frames[0].style.display = ''; }); then('shown again', () => { frames[3].style.display = ''; });
  then('in percent', () => { frames[4].style.width = '50%'; }); then('the one around it', () => { frames[3].style.width = '120px'; });
  then('by a media query', () => { const sheet = frames[4].ownerDocument.createElement('style'); sheet.textContent = '@media (max-width: 110px) { iframe { height: 30px !important } }'; frames[4].before(sheet); });
  then('which holds', () => { frames[3].style.width = '100px'; }); then('and does not', () => { frames[3].style.width = '130px'; });
  frames[0].remove(); return said.join('; ');
};
