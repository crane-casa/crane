// What pages draw on a canvas: a board of small figures (areas, rings, bars, a map of cells), a pad that somebody writes on, a game of moving pieces, a picture that is cut, shrunk, made grey and saved. Each step reads a few points back: they have the colour that was drawn there.
rounds = 4;
const canvasOf = (w, h, seen = true) => {
  const c = el('canvas');
  c.width = w;
  c.height = h;
  if (seen) root().append(c);
  return c;
};
const at = (g, x, y) => Array.from(g.getImageData(x, y, 1, 1).data);
const near = (is, wanted, by = 3) => is.every((v, i) => Math.abs(v - wanted[i]) <= by);
const expect = (g, x, y, wanted, by) => {
  const is = at(g, x, y);
  if (!near(is, wanted, by)) throw new Error(`at ${x}, ${y}: ${is} and not ${wanted}`);
};
const series = (seed, n) => Array.from({ length: n }, (_, i) => 40 + 30 * Math.sin((i + seed) / 5) + ((i * 7919 + seed * 31) % 17));

// An area under a curve, with a scale at its side, a title and the days below.
step('area', (round) => {
  const c = canvasOf(480, 200), g = c.getContext('2d'), data = series(round, 60);
  const x = (i) => 36 + i * (480 - 48) / (data.length - 1), y = (v) => 176 - v * 1.6;
  g.fillStyle = 'white';
  g.fillRect(0, 0, c.width, c.height);
  g.textBaseline = 'middle';
  g.textAlign = 'right';
  g.font = '11px Helvetica, Arial, sans-serif';
  for (let v = 0; v <= 100; v += 20) {
    g.strokeStyle = '#e5e7eb';
    g.beginPath();
    g.moveTo(36, Math.round(y(v)) + 0.5);
    g.lineTo(468, Math.round(y(v)) + 0.5);
    g.stroke();
    g.fillStyle = '#6b7280';
    g.fillText(`${v}`, 30, y(v));
  }
  const under = g.createLinearGradient(0, 16, 0, 176);
  under.addColorStop(0, 'rgba(37, 99, 235, 0.6)');
  under.addColorStop(1, 'rgba(37, 99, 235, 0.05)');
  g.beginPath();
  g.moveTo(x(0), 176);
  data.forEach((v, i) => g.lineTo(x(i), y(v)));
  g.lineTo(x(data.length - 1), 176);
  g.closePath();
  g.fillStyle = under;
  g.fill();
  g.beginPath();
  data.forEach((v, i) => {
    if (i === 0) return g.moveTo(x(0), y(v));
    const half = (x(i - 1) + x(i)) / 2;
    g.bezierCurveTo(half, y(data[i - 1]), half, y(v), x(i), y(v));
  });
  g.lineWidth = 2;
  g.lineJoin = g.lineCap = 'round';
  g.strokeStyle = '#2563eb';
  g.stroke();
  g.textAlign = 'center';
  g.fillStyle = '#111827';
  g.font = 'bold 14px Helvetica, Arial, sans-serif';
  const title = sentence(round, 4);
  if (!(g.measureText(title).width > 20)) throw new Error('a text without a width');
  g.fillText(title, 240, 10);
  g.font = '10px sans-serif';
  for (let i = 0; i < data.length; i += 10) g.fillText(`day ${i}`, x(i), 188);
  expect(g, 2, 2, [255, 255, 255, 255]);
  const is = at(g, 200, 170);
  if (is[2] <= is[0]) throw new Error(`no blue under the curve: ${is}`);
});

// Rings and bars, several small ones in a list, for a screen with more pixels than points.
step('small figures', (round) => {
  const colours = ['#0ea5e9', '#22c55e', '#f59e0b', '#ef4444', '#8b5cf6'];
  for (let n = 0; n < 12; n++) {
    const c = canvasOf(128, 64), g = c.getContext('2d'), parts = series(n + round, 5), all = parts.reduce((a, b) => a + b);
    c.style.width = '64px';
    c.style.height = '32px';
    g.scale(2, 2);
    let from = -Math.PI / 2;
    parts.forEach((v, i) => {
      const to = from + v / all * 2 * Math.PI;
      g.beginPath();
      g.moveTo(16, 16);
      g.arc(16, 16, 14, from, to);
      g.closePath();
      g.fillStyle = colours[i];
      g.fill();
      g.strokeStyle = '#fff';
      g.stroke();
      from = to;
    });
    g.globalCompositeOperation = 'destination-out';
    g.beginPath();
    g.arc(16, 16, 8, 0, 2 * Math.PI);
    g.fill();
    g.globalCompositeOperation = 'source-over';
    parts.forEach((v, i) => {
      g.fillStyle = colours[(i + n) % 5];
      g.fillRect(36 + i * 5, 30 - v / 4, 4, v / 4);
    });
    g.setLineDash([2, 2]);
    g.strokeStyle = '#94a3b8';
    g.strokeRect(34.5, 1.5, 28, 29);
    g.setLineDash([]);
    expect(g, 32, 32, [0, 0, 0, 0]);
    if (at(g, 32, 8)[3] === 0) throw new Error('no ring');
  }
});

// A map of a year in cells, and the one below the pointer drawn anew.
step('cells', (round) => {
  const c = canvasOf(53 * 12, 7 * 12), g = c.getContext('2d');
  const colour = (v) => `hsl(${140 - v}deg ${40 + v % 40}% ${90 - v / 2}%)`;
  const cell = (day, v) => {
    const x = Math.floor(day / 7) * 12, y = day % 7 * 12;
    g.clearRect(x, y, 12, 12);
    g.fillStyle = colour(v);
    g.beginPath();
    g.roundRect(x + 1, y + 1, 10, 10, 2);
    g.fill();
  };
  series(round, 365).forEach((v, day) => cell(day, v));
  for (let day = 0; day < 365; day += 9) {
    cell(day, 100);
    g.strokeStyle = '#000';
    g.lineWidth = 1;
    g.strokeRect(Math.floor(day / 7) * 12 + 0.5, day % 7 * 12 + 0.5, 11, 11);
  }
  if (at(g, 6, 6)[3] !== 255) throw new Error('no cell');
});

// A pad that somebody writes on: the way of a pen, smoothed, and taken back and drawn again.
step('pad', (round) => {
  const c = canvasOf(400, 200), g = c.getContext('2d'), strokes = [];
  for (let s = 0; s < 6; s++) strokes.push(Array.from({ length: 40 }, (_, i) => [20 + i * 9, 100 + (s - 3) * 24 + 12 * Math.sin((i + s + round) / 2)]));
  const draw = (points) => {
    g.beginPath();
    g.moveTo(...points[0]);
    for (let i = 1; i < points.length - 1; i++) {
      const [x, y] = points[i], [u, v] = points[i + 1];
      g.quadraticCurveTo(x, y, (x + u) / 2, (y + v) / 2);
    }
    g.stroke();
  };
  g.lineCap = g.lineJoin = 'round';
  g.strokeStyle = 'rgb(200, 0, 0)';
  g.lineWidth = 5;
  for (const points of strokes) draw(points);
  const saved = g.getImageData(0, 0, 400, 200);
  g.clearRect(0, 0, 400, 200);
  for (const points of strokes.slice(0, -1)) draw(points);
  g.putImageData(saved, 0, 0);
  expect(g, 20, Math.round(strokes[3][0][1]), [200, 0, 0, 255], 60);
  const star = new Path2D();
  for (let i = 0; i < 10; i++) star.lineTo(350 + (i & 1 ? 12 : 30) * Math.cos(i * Math.PI / 5), 40 + (i & 1 ? 12 : 30) * Math.sin(i * Math.PI / 5));
  star.closePath();
  g.fillStyle = 'gold';
  g.fill(star);
  if (!g.isPointInPath(star, 350, 40) || g.isPointInPath(star, 5, 5)) throw new Error('a point is not where the star is');
});

// Pieces that move: turned, half seen, in front of a floor of tiles, a frame each time.
step('game', async (round) => {
  const c = canvasOf(320, 240), g = c.getContext('2d'), tile = canvasOf(16, 16, false), t = tile.getContext('2d');
  t.fillStyle = '#365314';
  t.fillRect(0, 0, 16, 16);
  t.fillStyle = '#4d7c0f';
  t.fillRect(0, 0, 8, 8);
  t.fillRect(8, 8, 8, 8);
  const floor = g.createPattern(tile, 'repeat');
  const pieces = Array.from({ length: 24 }, (_, i) => ({ x: 20 + i * 37 % 280, y: 20 + i * 53 % 200, turn: i, dx: 1 + i % 3, dy: 1 + i % 2 }));
  for (let n = 0; n < 20; n++) {
    g.fillStyle = floor;
    g.fillRect(0, 0, 320, 240);
    for (const p of pieces) {
      p.x = (p.x + p.dx) % 320;
      p.y = (p.y + p.dy) % 240;
      p.turn += 0.1;
      g.save();
      g.translate(p.x, p.y);
      g.rotate(p.turn);
      g.globalAlpha = 0.5 + p.dx / 6;
      g.fillStyle = p.dy === 1 ? 'crimson' : 'royalblue';
      g.fillRect(-6, -6, 12, 12);
      g.beginPath();
      g.ellipse(0, 0, 4, 2, 0, 0, 2 * Math.PI);
      g.fillStyle = '#fff';
      g.fill();
      g.drawImage(tile, 0, 0, 8, 8, -3, 6, 6, 6);
      g.restore();
    }
    g.fillStyle = 'white';
    g.font = '12px monospace';
    g.fillText(`score ${n * 10 + round}`, 4, 12);
    if (n % 5 === 0) await frame();
  }
  if (at(g, 160, 120)[3] !== 255) throw new Error('no floor');
});

// A picture that somebody gives: cut round, shrunk, made grey, with a line of text, and saved.
step('picture', async (round) => {
  const photo = canvasOf(256, 256, false), p = photo.getContext('2d');
  const light = p.createRadialGradient(100, 80, 10, 128, 128, 180);
  light.addColorStop(0, '#fef3c7');
  light.addColorStop(0.5, '#f97316');
  light.addColorStop(1, '#1e3a8a');
  p.fillStyle = light;
  p.fillRect(0, 0, 256, 256);
  const c = canvasOf(96, 96), g = c.getContext('2d');
  g.save();
  g.beginPath();
  g.arc(48, 48, 46, 0, 2 * Math.PI);
  g.clip();
  g.drawImage(photo, 0, 0, 96, 96);
  g.restore();
  expect(g, 1, 1, [0, 0, 0, 0]);
  const data = g.getImageData(0, 0, 96, 96), d = data.data;
  for (let i = 0; i < d.length; i += 4) d[i] = d[i + 1] = d[i + 2] = 0.3 * d[i] + 0.59 * d[i + 1] + 0.11 * d[i + 2];
  g.putImageData(data, 0, 0);
  const [r, gr, b] = at(g, 48, 48);
  if (r !== gr || gr !== b) throw new Error('not grey');
  g.fillStyle = 'rgba(0, 0, 0, 0.6)';
  g.fillRect(0, 70, 96, 14);
  g.fillStyle = 'white';
  g.font = '10px sans-serif';
  g.textAlign = 'center';
  g.fillText(words[round], 48, 80);
  if (!c.toDataURL().startsWith('data:image/png;base64,')) throw new Error('no picture');
  const blob = await new Promise((done) => c.toBlob(done, 'image/png'));
  if (!(blob.size > 100)) throw new Error('an empty file');
  const bitmap = await createImageBitmap(blob);
  if (bitmap.width !== 96) throw new Error('another width');
  g.drawImage(bitmap, 24, 24, 48, 48);
  bitmap.close();
  root().replaceChildren();
});
