// What a <clipPath> with a <text> in it leaves of an element is there for a pointer, of HTML as of a drawing (CSS Masking 1 5.1; GitHub #1715). tests/html/sel667_clipped_by_text_test.zig,
// which a browser runs as it stands.
globalThis.clippedByText = () => {
  document.body.style.margin = 0;
  const out = [];
  for (const inside of ['<text x="0" y="80" font-size="100" font-family="monospace" font-weight="bold">MMM</text>', '<text x="40" y="60" font-size="50" font-family="monospace">M</text>',
    '<text x="40" y="60" font-size="50" font-family="monospace"> </text>', '<rect x="10" y="10" width="20" height="20"/><text x="40" y="60" font-size="50" font-family="monospace">M</text>']) {
    document.body.innerHTML = `<svg width="0" height="0" style="position: absolute"><clipPath id="c">${inside}</clipPath></svg>
      <div style="position: absolute; left: 0; top: 0; width: 200px; height: 100px; clip-path: url(#c)"></div>
      <svg width="200" height="100" style="position: absolute; left: 0; top: 100px"><rect width="200" height="100" clip-path="url(#c)"/></svg>`;
    const [div, rect] = [document.querySelector('div'), document.querySelector('rect[clip-path]')];
    const places = (element, top) => {
      const all = [];
      for (let y = 2; y < 100; y += 4) for (let x = 2; x < 200; x += 4) if (document.elementFromPoint(x, top + y) === element) all.push([x, y]);
      return all.length === 0 ? 'none' : `${all.length} from ${all[0]} to ${all[all.length - 1]}`;
    };
    const [of_div, of_rect] = [places(div, 0), places(rect, 100)];
    out.push(of_div === of_rect ? of_div : `${of_div}, and ${of_rect} in a drawing`);
  }
  document.body.innerHTML = '';
  return out.join('\n');
};
