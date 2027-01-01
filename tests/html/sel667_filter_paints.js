// What FillPaint and StrokePaint are in a filter (Filter Effects 1 9.2; GitHub #2477): tests/html/sel667_filter_paints_test.zig, which a browser runs as it stands.
const filters = `<filter id="fill" x="-.5" y="-.5" width="2" height="2" color-interpolation-filters="sRGB"><feOffset in="FillPaint"/></filter>
  <filter id="stroke" x="-.5" y="-.5" width="2" height="2" color-interpolation-filters="sRGB"><feFlood flood-color="#fff"/><feOffset in="StrokePaint"/></filter>
  <filter id="other" x="-.5" y="-.5" width="2" height="2" color-interpolation-filters="sRGB"><feOffset in="Nothing"/></filter>`;
const canvasOf = (width, height) => Object.assign(document.createElement('canvas'), { width, height }).getContext('2d');
const at = (context, ...points) => points.map(([x, y]) => [...context.getImageData(x, y, 1, 1).data].join()).join(' ');
globalThis.paints = async () => {
  const out = [];
  document.body.innerHTML = `<svg width="0" height="0">${filters}</svg>`;
  // In it, on its edge, and far from it.
  const places = [[30, 30], [20, 30], [5, 5]];
  const tile = canvasOf(4, 4);
  tile.fillStyle = '#a0a'; tile.fillRect(0, 0, 2, 4);
  const half = canvasOf(4, 4);
  half.fillStyle = 'rgba(0, 0, 255, 0.4)'; half.fillRect(0, 0, 4, 2);
  const line = tile.createLinearGradient(0, 0, 60, 0);
  line.addColorStop(0, '#f00'); line.addColorStop(0.5, '#f00'); line.addColorStop(0.5, '#0f0'); line.addColorStop(1, '#0f0');
  const styles = [['a colour', 'rgba(0, 160, 0, 0.5)'], ['a pattern', tile.createPattern(tile.canvas, 'repeat')], ['across alone', tile.createPattern(tile.canvas, 'repeat-x')], ['half of one', tile.createPattern(half.canvas, 'repeat')], ['a gradient', line]];
  for (const filter of ['fill', 'stroke', 'other']) for (const [name, style] of styles) {
    const context = canvasOf(60, 60);
    context.fillStyle = style; context.strokeStyle = '#00a'; context.lineWidth = 4;
    context.filter = `url(#${filter})`;
    context.strokeRect(20, 20, 20, 20);
    out.push(`${filter}, ${name}: ${at(context, ...places)}`);
  }
  const moved = canvasOf(60, 60);
  moved.fillStyle = line; moved.filter = 'url(#fill)'; moved.translate(20, 0); moved.fillRect(0, 0, 1, 1);
  out.push(`moved: ${at(moved, [45, 9], [55, 9])}`);
  for (const filter of ['fill', 'stroke', 'other']) for (const fill of ['fill="#0a0" fill-opacity=".5"', 'fill="url(#g)"', 'fill="none"']) {
    const image = new Image();
    image.src = 'data:image/svg+xml,' + encodeURIComponent(`<svg xmlns="http://www.w3.org/2000/svg" width="60" height="60"><linearGradient id="g"><stop offset=".5" stop-color="#f00"/><stop offset=".5" stop-color="#0f0"/></linearGradient>
      ${filters}<rect x="20" y="20" width="20" height="20" ${fill} stroke="#00a" stroke-width="4" filter="url(#${filter})"/></svg>`);
    await image.decode();
    const context = canvasOf(60, 60);
    context.drawImage(image, 0, 0);
    out.push(`${filter} of an element, ${fill}: ${at(context, [35, 30], [20, 30], [14, 30], [5, 5])}`);
  }
  document.body.innerHTML = '';
  return out.join('\n');
};
