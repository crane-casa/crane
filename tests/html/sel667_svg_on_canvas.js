// What a canvas has of an SVG picture that is drawn on it, by some of its pixels (GitHub #1798). Chrome 160, Firefox 162 and Safari 27.3 were asked with this same file: every row is as in all three, but where one is named.
const svg = (inside, more = '') => 'data:image/svg+xml,' + encodeURIComponent(`<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="24" height="24" viewBox="0 0 24 24"${more}>${inside}</svg>`);
const picture = async (address) => { const image = new Image(); image.src = address; await image.decode(); return image; };
const canvas = (size = 72, options) => { const own = document.createElement('canvas'); own.width = own.height = size; return own.getContext('2d', options); };
// The color of the pixel at x, y: 'r', 'g', 'b' for red, green and blue, 'w' for white, 'k' for black, '-' for nothing, and '?' for anything else.
const names = { '255,0,0,255': 'r', '0,128,0,255': 'g', '0,0,255,255': 'b', '255,255,255,255': 'w', '0,0,0,255': 'k', '0,0,0,0': '-' };
const seen = (g, ...points) => points.map(([x, y]) => names[g.getImageData(x, y, 1, 1).data.join()] ?? '?').join('');
// How many pixels are neither whole nor empty.
const soft = (g) => { const { data } = g.getImageData(0, 0, g.canvas.width, g.canvas.height); let count = 0; for (let i = 3; i < data.length; i += 4) count += data[i] > 0 && data[i] < 255; return count; };
const disk = svg('<circle cx="12" cy="12" r="10.3" fill="red"/>');
const square = svg('<rect x="6" y="6" width="12" height="12" fill="red"/>');
const rows = {
  // A disk that is made three times larger has an edge of one pixel: 204 to 232 of them in the three, and 1,030 where its own pixels were made larger.
  'larger': async (g) => { g.drawImage(await picture(disk), 0, 0, 72, 72); return soft(g) < 300; },
  'larger, by a scale': async (g) => { g.scale(3, 3); g.drawImage(await picture(disk), 0, 0); return soft(g) < 300; },
  'a part of it, larger': async (g) => { g.drawImage(await picture(square), 6, 6, 6, 6, 0, 0, 72, 72); return seen(g, [0, 0], [71, 71], [36, 36]) + soft(g); },
  'smaller': async (g) => { g.drawImage(await picture(square), 0, 0, 12, 12); return seen(g, [2, 2], [3, 3], [8, 8], [9, 9]) + soft(g); },
  'an ImageBitmap, larger': async (g) => { g.drawImage(await createImageBitmap(await picture(disk), { resizeWidth: 72, resizeHeight: 72 }), 0, 0); return soft(g) < 300; },
  // (Firefox has it half a pixel further on, and smooth.)
  'an ImageBitmap of a part, larger': async (g) => { g.drawImage(await createImageBitmap(await picture(square), 6, 6, 18, 18, { resizeWidth: 72, resizeHeight: 72 }), 0, 0); return seen(g, [0, 0], [47, 47], [48, 48]) + soft(g); },
  'a letter': async (g) => { g.drawImage(await picture(svg('<text x="0" y="20" font-size="24" font-weight="bold" fill="red">MW</text>')), 0, 0, 72, 72); return soft(g) > 50; },
  'an element that is used twice': async (g) => { g.drawImage(await picture(svg('<rect id="a" width="8" height="8" fill="red"/><use href="#a" x="12" y="12"/>')), 0, 0, 72, 72); return seen(g, [10, 10], [40, 40], [30, 30]); },
  'a style of its own': async (g) => { g.drawImage(await picture(svg('<style>rect { fill: red } .b { fill: blue }</style><rect width="12" height="24"/><rect class="b" x="12" width="12" height="24"/>')), 0, 0, 72, 72); return seen(g, [10, 10], [60, 60]); },
  'a clip': async (g) => { g.drawImage(await picture(svg('<clipPath id="c"><rect width="12" height="12"/></clipPath><rect width="24" height="24" fill="red" clip-path="url(#c)"/>')), 0, 0, 72, 72); return seen(g, [10, 10], [60, 60]); },
  'a mask': async (g) => { g.drawImage(await picture(svg('<mask id="m"><rect width="12" height="24" fill="white"/></mask><rect width="24" height="24" fill="red" mask="url(#m)"/>')), 0, 0, 72, 72); return seen(g, [10, 10], [60, 60]); },
  'a filter': async (g) => { g.drawImage(await picture(svg('<filter id="f" x="0" y="0" width="1" height="1" color-interpolation-filters="sRGB"><feFlood flood-color="blue"/></filter><rect width="12" height="12" fill="red" filter="url(#f)"/>')), 0, 0, 72, 72); return seen(g, [10, 10], [60, 60]); },
  'HTML in it': async (g) => { g.drawImage(await picture(svg('<foreignObject width="24" height="24"><div xmlns="http://www.w3.org/1999/xhtml" style="width: 12px; height: 12px; background: red"></div></foreignObject>')), 0, 0, 72, 72); return seen(g, [10, 10], [60, 60]); },
  'a picture in it': async (g) => { g.drawImage(await picture(svg(`<image href="${square}" width="24" height="24"/>`)), 0, 0, 72, 72); return seen(g, [36, 36], [5, 5]); },
  'one that would have to be loaded': async (g) => { g.drawImage(await picture(svg(`<rect width="24" height="24" fill="blue"/><image href="${location.origin}/red.svg" width="24" height="24"/>`)), 0, 0, 72, 72); return seen(g, [68, 4]); },
  'a script in it': async (g) => { g.drawImage(await picture(svg('<rect id="a" width="24" height="24" fill="blue"/><script>document.getElementById("a").setAttribute("fill", "red")<\/script>')), 0, 0, 72, 72); return seen(g, [36, 36]); },
  // "4.12.5.1.15: the first frame": it is as it is at 0.
  'an animation': async (g) => { g.drawImage(await picture(svg('<rect width="24" height="24" fill="blue"><set attributeName="fill" to="red" begin="100s"/></rect>')), 0, 0, 72, 72); return seen(g, [36, 36]); },
  'half through': async (g) => { g.globalAlpha = .5; g.drawImage(await picture(square), 0, 0, 72, 72); return [...g.getImageData(36, 36, 1, 1).data].map((n, i) => i === 3 ? Math.abs(n - 128) < 2 : n).join(); },
  'an operator': async (g) => { g.fillStyle = 'blue'; g.fillRect(0, 0, 72, 72); g.globalCompositeOperation = 'destination-out'; g.drawImage(await picture(square), 0, 0, 72, 72); return seen(g, [36, 36], [5, 5]); },
  // (Safari cuts a shadow off where the picture ends.)
  'a shadow': async (g) => { g.shadowColor = 'blue'; g.shadowOffsetX = 36; g.drawImage(await picture(square), 0, 18, 36, 36); return seen(g, [18, 36], [54, 36], [38, 20]); },
  'a clip of the canvas': async (g) => { g.beginPath(); g.rect(0, 0, 36, 72); g.clip(); g.drawImage(await picture(square), 0, 0, 72, 72); return seen(g, [30, 36], [40, 36]); },
  // (Safari lets nobody read a canvas with such a pattern. Its picture shows the same.)
  'a pattern': async (g) => { g.fillStyle = g.createPattern(await picture(svg('<rect id="a" width="12" height="12" fill="red"/><use href="#a" x="12" y="12"/>')), 'repeat'); g.fillRect(0, 0, 72, 72); return seen(g, [6, 6], [18, 18], [18, 6], [30, 6]); },
  // (By the alpha: the colours of one space are not all numbers of another.)
  'in the colours of display-p3': async () => {
    const g = canvas(72, { colorSpace: 'display-p3' });
    g.drawImage(await picture(svg('<pattern id="p" width="8" height="8" patternUnits="userSpaceOnUse"><rect width="4" height="4" fill="red"/></pattern><rect width="24" height="24" fill="url(#p)"/>')), 0, 0, 72, 72);
    return [[6, 6], [18, 6], [30, 30], [42, 42]].map(([x, y]) => g.getImageData(x, y, 1, 1).data[3]).join();
  },
  'the same again': async (g) => { const own = await picture(square); for (const at of [0, 24, 48]) g.drawImage(own, at, 0); g.drawImage(own, 0, 24, 48, 48); return seen(g, [12, 12], [36, 12], [60, 12], [24, 48], [60, 48]); },
  'the pixels are the page\'s own': async (g) => { g.drawImage(await picture(square), 0, 0); try { return g.canvas.toDataURL().length > 100; } catch (e) { return e.name; } },
};
const run = async () => {
  const out = [];
  for (const name in rows) {
    const g = canvas();
    try { out.push(`${name}: ${await rows[name](g)}`); } catch (e) { out.push(`${name}: ${e}`); }
  }
  return out.join('\n');
};
