// `files`: base64 of two variable fonts that have "e", "t" and "x" alone. Each gets a "0" that is its "e". Then for each style: how wide a box of ten ch is, and how wide ten zeros are.
globalThis.rows = (async () => {
  const withZero = (name) => {
    const data = Uint8Array.from(atob(files[name]), (c) => c.charCodeAt(0)), view = new DataView(data.buffer);
    for (let i = 0; i < view.getUint16(4); i++) if (view.getUint32(12 + 16 * i) === 0x636D6170) {
      const map = view.getUint32(20 + 16 * i);
      for (let j = 0; j < view.getUint16(map + 2); j++) {
        const table = map + view.getUint32(map + 8 + 8 * j); if (view.getUint16(table) !== 4) continue;
        const count = view.getUint16(table + 6) / 2, ends = table + 14, starts = ends + 2 * count + 2, deltas = starts + 2 * count;
        if (view.getUint16(ends) !== 0x65 || view.getUint16(starts) !== 0x65) continue;
        view.setUint16(ends, 0x30); view.setUint16(starts, 0x30); view.setUint16(deltas, view.getUint16(deltas) + 0x35 & 0xFFFF);
        if (view.getUint16(deltas + 2 * count) !== 0) throw new Error('the glyph of "e" is in a list');
      }
    }
    return data.buffer;
  };
  const add = async (family, name, descriptors) => { const face = new FontFace(family, withZero(name), descriptors); document.fonts.add(face); await face.load(); };
  await add('inter', 'Inter-VF.subset.ttf', { weight: '100 900' }); await add('some', 'Inter-VF.subset.ttf', { weight: '300 600' }); await add('roboto', 'RobotoExtremo-VF.subset.ttf', { weight: '100 900', stretch: '75% 125%' });
  const out = [], sheet = document.head.appendChild(document.createElement('style'));
  const say = (css) => {
    sheet.textContent = `.measured { position: absolute; white-space: pre; ${css} }`;
    const wide = (own, text) => { const box = document.body.appendChild(document.createElement('div')); box.className = 'measured'; box.style.cssText = own; box.textContent = text; const w = box.getBoundingClientRect().width; box.remove(); return w.toFixed(2); };
    out.push(`${css}: ${wide('width: 10ch', '')} ${wide('', '0000000000')}`);
  };
  for (const weight of [100, 400, 700, 900]) say(`font: ${weight} 100px inter`);
  say('font: 900 100px some'); say('font: 100px inter; font-variation-settings: "wght" 700'); say('font: 900 100px inter; font-variation-settings: "wght" 100');
  for (const width of [75, 100, 125]) say(`font: 100px roboto; font-stretch: ${width}%`);
  for (const size of [10, 40, 100]) say(`font: ${size}px roboto`);
  say('font: 40px roboto; font-optical-sizing: none'); say('font: 100px roboto; font-variation-settings: "opsz" 10');
  return out;
})();
