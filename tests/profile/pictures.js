// Pictures of the kinds that pages have, made here so that none has to be fetched: PNG of every colour type and depth, each row filtered in another of its five ways; GIF, still and moving; BMP.
const bytesOf = (text) => Uint8Array.from(text, (c) => c.charCodeAt(0));
const join = (parts) => {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
  let at = 0;
  for (const p of parts) {
    out.set(p, at);
    at += p.length;
  }
  return out;
};
const crcs = Uint32Array.from({ length: 256 }, (_, n) => {
  for (let k = 0; k < 8; k++) n = n & 1 ? 0xedb88320 ^ (n >>> 1) : n >>> 1;
  return n;
});
const chunk = (type, data) => {
  const body = join([bytesOf(type), data]);
  let crc = ~0;
  for (const b of body) crc = crcs[(crc ^ b) & 255] ^ (crc >>> 8);
  const around = new DataView(new ArrayBuffer(8));
  around.setUint32(0, data.length);
  around.setUint32(4, ~crc);
  return join([new Uint8Array(around.buffer, 0, 4), body, new Uint8Array(around.buffer, 4)]);
};
const squeeze = async (bytes) =>
  new Uint8Array(
    await new Response(new Blob([bytes]).stream().pipeThrough(new CompressionStream('deflate'))).arrayBuffer(),
  );
const paeth = (a, b, c) => {
  const p = a + b - c, x = Math.abs(p - a), y = Math.abs(p - b), z = Math.abs(p - c);
  return x <= y && x <= z ? a : y <= z ? b : c;
};
const shade = (x, y) => (x * 3 + y * 5 + ((x * y) >> 4)) & 255;
const png = async (w, h, type, depth) => {
  const bits = [1, 0, 3, 1, 2, 0, 4][type] * depth, line = Math.ceil(w * bits / 8), back = Math.max(1, bits >> 3);
  const raw = new Uint8Array((line + 1) * h);
  let above = new Uint8Array(line);
  for (let y = 0, at = 0; y < h; y++) {
    const row = Uint8Array.from(above, (_, x) => shade(x, y)), filter = y % 5;
    raw[at++] = filter;
    for (let x = 0; x < line; x++) {
      const a = x < back ? 0 : row[x - back], b = above[x], c = x < back ? 0 : above[x - back];
      raw[at++] = row[x] - [0, a, b, (a + b) >> 1, paeth(a, b, c)][filter];
    }
    above = row;
  }
  const head = new DataView(new ArrayBuffer(13));
  head.setUint32(0, w);
  head.setUint32(4, h);
  head.setUint8(8, depth);
  head.setUint8(9, type);
  const colours = 1 << depth, parts = [bytesOf('\x89PNG\r\n\x1a\n'), chunk('IHDR', new Uint8Array(head.buffer))];
  if (type === 3) {
    parts.push(chunk('PLTE', Uint8Array.from({ length: 3 * colours }, (_, i) => i * 7)));
    parts.push(chunk('tRNS', Uint8Array.from({ length: colours >> 1 }, (_, i) => 255 - i)));
  }
  const data = await squeeze(raw), half = data.length >> 1;
  parts.push(
    chunk('IDAT', data.subarray(0, half)),
    chunk('IDAT', data.subarray(half)),
    chunk('IEND', new Uint8Array(0)),
  );
  return new Blob(parts, { type: 'image/png' });
};
const lzw = (pixels) => {
  const out = [], clear = 256, end = 257;
  let held = 0, bits = 0, size, next, codes;
  const put = (code) => {
    held |= code << bits;
    for (bits += size; bits >= 8; bits -= 8) {
      out.push(held & 255);
      held >>>= 8;
    }
  };
  const again = () => {
    codes = new Map();
    next = end + 1;
    size = 9;
  };
  again();
  put(clear);
  let known = pixels[0];
  for (let i = 1; i < pixels.length; i++) {
    const longer = known * 256 + pixels[i];
    if (codes.has(longer)) {
      known = codes.get(longer);
      continue;
    }
    put(known);
    known = pixels[i];
    if (next === 4096) {
      put(clear);
      again();
    } else {
      codes.set(longer, next);
      if (next++ === 1 << size) size++;
    }
  }
  put(known);
  put(end);
  if (bits) out.push(held & 255);
  return out;
};
const short = (n) => [n & 255, n >> 8];
const gif = (w, h, frames) => {
  const parts = [
    bytesOf('GIF89a'),
    [...short(w), ...short(h), 0xf7, 0, 0],
    Uint8Array.from({ length: 768 }, (_, i) => i),
  ];
  if (frames > 1) parts.push([0x21, 0xff, 11, ...bytesOf('NETSCAPE2.0'), 3, 1, 0, 0, 0]);
  for (let f = 0; f < frames; f++) {
    const data = lzw(Uint8Array.from({ length: w * h }, (_, i) => shade((i % w) >> 2, ((i / w) >> 2) + f)));
    parts.push([0x21, 0xf9, 4, 5, 4, 0, 9, 0], [0x2c, 0, 0, 0, 0, ...short(w), ...short(h), f % 2 ? 0x40 : 0, 8]);
    for (let i = 0; i < data.length; i += 255) {
      const some = data.slice(i, i + 255);
      parts.push([some.length], some);
    }
    parts.push([0]);
  }
  return new Blob([join([...parts, [0x3b]])], { type: 'image/gif' });
};
const bmp = (w, h, depth) => {
  const colours = depth === 8 ? 256 : 0, line = Math.ceil(w * depth / 32) * 4, start = 54 + colours * 4;
  const view = new DataView(new ArrayBuffer(start + line * h));
  view.setUint16(0, 0x424d);
  [[2, start + line * h], [10, start], [14, 40], [18, w], [22, h], [28, depth], [34, line * h]].forEach(([at, n]) =>
    view.setUint32(at, n, true)
  );
  view.setUint16(26, 1, true);
  view.setUint16(28, depth, true);
  for (let i = 0; i < colours * 4; i++) view.setUint8(54 + i, i);
  for (let i = 0; i < line * h; i++) view.setUint8(start + i, shade(i % line, (i / line) | 0));
  return new Blob([view], { type: 'image/bmp' });
};
const show = async (blob, w, h) => {
  const address = URL.createObjectURL(blob);
  for (let i = 0; i < 4; i++) {
    const image = el('img');
    image.alt = blob.type;
    image.src = i % 2 ? address : address + '#' + i;
    root().append(image);
    await image.decode();
    if (image.naturalWidth !== w || image.naturalHeight !== h || !image.complete) {
      throw new Error('size of ' + blob.type);
    }
    image.remove();
  }
  URL.revokeObjectURL(address);
};
step('png', async () => {
  const kinds = [
    [6, 8],
    [2, 8],
    [3, 8],
    [0, 8],
    [4, 8],
    [3, 4],
    [3, 2],
    [3, 1],
    [0, 1],
    [0, 2],
    [0, 4],
    [0, 16],
    [2, 16],
    [4, 16],
    [6, 16],
  ];
  for (const [type, depth] of kinds) await show(await png(240, 135, type, depth), 240, 135);
});
step('gif', async () => {
  await show(gif(200, 120, 1), 200, 120);
  await show(gif(90, 60, 4), 90, 60);
});
step('bmp', async () => {
  for (const depth of [8, 24, 32]) await show(bmp(160, 90, depth), 160, 90);
});
step('what is no picture', async () => {
  for (let i = 0; i < 20; i++) {
    const image = el('img');
    image.src = 'data:image/png;base64,' + btoa('no picture ' + i);
    const said = await image.decode().then(() => 'shown', (e) => e.name);
    if (said !== 'EncodingError') throw new Error(said);
  }
});
