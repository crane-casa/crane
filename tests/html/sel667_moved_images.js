// An image that a script took out of a frame, or made with the frame's constructor, and put into its own page keeps its picture there when the frame goes,
// and one that was on its way comes. The page hears its `load` event then, which is one of the page's own events. Chrome 160 has every line of these, and
// Firefox 162. (tests/html/sel667_moved_images_test.zig; a browser runs it as it stands.)
globalThis.movedImages = async () => {
  const said = [], frame = () => { const f = document.createElement('iframe'); document.body.append(f); return f; }, turns = async () => { for (let i = 0; i < 20; i++) await new Promise((r) => setTimeout(r)); };
  // A picture of 64 by 32 px, another one each time.
  let count = 0; const picture = () => `data:image/svg+xml,<svg xmlns="http://www.w3.org/2000/svg" width="64" height="32"><desc>${++count}</desc></svg>`;
  const there = (i) => Promise.race([new Promise((r) => { i.onload = i.onerror = (e) => r(e.type); }), turns().then(turns).then(() => 'nothing')]);
  const row = async (name, make) => {
    const f = frame(), i = await make(f); i.style.display = 'block'; const heard = []; for (const type of ['load', 'error']) i.addEventListener(type, (e) => heard.push(`${type}${e instanceof Event ? '' : ' of another realm'}`));
    i.getBoundingClientRect(); f.remove(); await turns(); const answer = `${i.naturalWidth}x${i.naturalHeight} ${i.complete}`; document.body.append(document.createElement('p')); document.body.style.lineHeight = `${10 + said.length}px`;
    const r = i.getBoundingClientRect(); said.push(`${name}: ${answer}, ${r.width}x${r.height}, heard ${heard.join() || 'nothing'}`);
  };
  await row('taken out of a frame', async (f) => { const i = f.contentDocument.createElement('img'), loaded = there(i); i.src = picture(); f.contentDocument.body.append(i); await loaded; document.body.append(i); await turns(); return i; });
  await row('made with its constructor', async (f) => { const i = new f.contentWindow.Image(), loaded = there(i); document.body.append(i); i.src = picture(); await loaded; return i; });
  await row('on its way when the frame goes', async (f) => { const i = f.contentDocument.createElement('img'); i.src = picture(); document.body.append(i); return i; });
  await row('asked for after it was moved', async (f) => { const i = f.contentDocument.createElement('img'); document.body.append(i); i.src = picture(); return i; });
  const f = frame(), i = f.contentDocument.createElement('img'), loaded = there(i); document.body.append(i); i.src = picture(); await loaded; f.remove(); await turns(); const again = there(i); i.src = picture();
  said.push(`another picture after that: ${await again}, ${i.naturalWidth}x${i.naturalHeight} ${i.complete}`);
  return said.join('\n');
};
