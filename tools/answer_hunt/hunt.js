// The page of the answer hunt: it has the browser meet each answer in each way that a page meets one, one after the other (tools/answer_hunt.zig). TASKS is written by the tool: an answer's number, the way, and its name.
'use strict';
const asked = new URLSearchParams(location.search);
const say = (line) => { const x = new XMLHttpRequest(); x.open('POST', '/said', false); x.send(line); };
const stage = document.body.appendChild(document.createElement('div'));
const rest = (ms) => new Promise((r) => setTimeout(r, ms));
const frame = () => Promise.race([new Promise((r) => requestAnimationFrame(r)), rest(50)]);
// Whether `element`, which `make` gave its address, has what it shows; null where that takes too long, or never comes.
const shown = (element, make) => Promise.race([new Promise((r) => { element.onload = element.onloadedmetadata = () => r(true); element.onerror = () => r(false); make(element); stage.append(element); }), rest(patience)]);
const patience = +asked.get('patience');
const TEXTS = ['abc ABC fi ffi AVAWA office', 'x\u0301\u0323 \u0628\u0644\u0627\u064e\u0628 \u0915\u094d\u0937\u093f \u4e00\ufe00\u3042 \ud83d\ude00\ud83c\udffd', 'pppp \u00c9 0123 <=>! (\u221a\u2211\u222b)'];

const ways = {
  // By fetch(), with each of the cache's modes, and every header read.
  fetch: async (u) => {
    for (const cache of ['default', 'force-cache', 'no-cache', 'only-if-cached']) {
      const r = await fetch(u, { cache, mode: 'same-origin' }).catch(() => null);
      if (r === null) continue;
      for (const [name, value] of r.headers) name + value;
      await r.arrayBuffer().catch(() => 0);
    }
  },
  // From another origin, with the question that goes before it.
  others: async (u) => {
    const other = `http://${location.hostname === 'localhost' ? '127.0.0.1' : 'localhost'}:${location.port}${u}`;
    for (const options of [{}, { method: 'PUT', headers: { 'x-a': '1' } }, { mode: 'no-cors' }]) await fetch(other, options).then((r) => r.text()).catch(() => 0);
  },
  // As each of the bodies that a page reads, by XMLHttpRequest, and into a cache of its own.
  bodies: async (u) => {
    for (const how of ['text', 'blob', 'formData', 'json']) await fetch(u).then((r) => r[how]()).catch(() => 0);
    for (const type of ['', 'document', 'json']) await new Promise((r) => { const x = new XMLHttpRequest(); x.onloadend = () => { x.getAllResponseHeaders(); r(type === 'document' && x.response?.lastModified); }; x.open('GET', u); x.responseType = type; x.send(); });
    const cache = await caches.open('hunt');
    await cache.add(u).then(() => cache.match(u)).then((r) => r.text()).catch(() => 0);
  },
  // As a document in a frame, which is loaded once more.
  frame: async (u) => {
    const f = document.createElement('iframe');
    await shown(f, (e) => { e.src = u; });
    try { const d = f.contentDocument; d.lastModified + d.contentType + d.characterSet; d.documentElement.getBoundingClientRect(); new XMLSerializer().serializeToString(d); JSON.stringify(f.contentWindow.performance.getEntries()); f.contentWindow.location.reload(); await rest(10); } catch {}
    await shown(document.createElement('object'), (e) => { e.data = u; });
  },
  script: async (u) => {
    await shown(document.createElement('script'), (e) => { e.src = u; });
    for (const type of ['json', 'css']) await Promise.race([import(u + '?' + type, { with: { type } }).catch(() => 0), rest(patience)]);
    for (const type of ['classic', 'module']) { const w = new Worker(u, { type }); w.onerror = () => false; await rest(20); w.terminate(); }
  },
  style: async (u) => {
    stage.innerHTML = '<p class=a>some <b>words</b></p>';
    await shown(document.createElement('link'), (e) => { e.rel = 'stylesheet'; e.href = u; });
    stage.getBoundingClientRect(); getComputedStyle(stage.firstChild).color;
  },
  links: async (u) => { for (const [rel, as] of [['preload', 'fetch'], ['preload', 'image'], ['modulepreload', ''], ['manifest', ''], ['icon', '']]) await Promise.race([shown(document.createElement('link'), (e) => { e.rel = rel; e.as = as; e.href = u; }), rest(40)]); },
  // A picture, laid out, and drawn on a canvas of each kind, by itself and as a pattern.
  picture: async (u) => {
    const i = new Image();
    if (await shown(i, (e) => { e.src = u; }) !== true) return;
    i.getBoundingClientRect();
    for (const options of [{}, { colorSpace: 'display-p3' }, { colorType: 'float16' }]) {
      const c = document.createElement('canvas'); c.width = c.height = 40;
      const x = c.getContext('2d', options);
      x.drawImage(i, 0, 0, 40, 40);
      x.fillStyle = x.createPattern(i, 'repeat') ?? 'red';
      x.fillRect(5, 5, 30, 30);
      x.getImageData(0, 0, 40, 40);
    }
    await createImageBitmap(i, { resizeWidth: 9, resizeHeight: 2000 }).catch(() => 0);
    stage.innerHTML = `<div style="width: 50px; height: 50px; background: url(${u}) round; border: 9px solid; border-image: url(${u}) 3 round; mask: url(${u})">a</div><svg width=50 height=50><image href="${u}" width=30 height=50 /></svg>`;
    stage.getBoundingClientRect();
    await frame();
  },
  font: async (u) => {
    const face = new FontFace('hunt', `url(${u})`);
    if (await Promise.race([face.load().then(() => true, () => false), rest(patience)]) !== true) return;
    document.fonts.add(face);
    stage.style.cssText = 'font: 20px hunt; font-variation-settings: "wght" 900, "wdth" 1e9; font-feature-settings: "liga", "dlig", "smcp", "frac", "vert"';
    stage.innerHTML = TEXTS.map((t) => `<p>${t.replace('<', '&lt;')}</p>`).join('') + `<p style="writing-mode: vertical-rl">${TEXTS[1]}</p><math><mfrac><mi>x</mi><msqrt><mi>y</mi></msqrt></mfrac><mo stretchy=true minsize=9em>(</mo></math>`;
    stage.getBoundingClientRect();
    const x = document.createElement('canvas').getContext('2d');
    x.font = '20px hunt';
    for (const t of TEXTS) { x.measureText(t); x.fillText(t, 0, 20); x.strokeText(t, 0, 40); }
    x.getImageData(0, 0, 300, 100);
    await frame();
    document.fonts.delete(face);
    stage.style.cssText = '';
  },
  sound: async (u) => {
    const a = new Audio();
    if (await shown(a, (e) => { e.src = u; }) === true) { a.currentTime = a.duration / 2; a.currentTime = 1e300; a.playbackRate = 16; a.play().catch(() => 0); await rest(10); a.pause(); }
    await new OfflineAudioContext(2, 100, 8000).decodeAudioData(await (await fetch(u)).arrayBuffer()).catch(() => 0);
  },
  track: async (u) => {
    const v = document.createElement('video'), t = v.appendChild(document.createElement('track'));
    t.default = true; stage.append(v); t.track.mode = 'showing';
    await Promise.race([new Promise((r) => { t.onload = t.onerror = r; t.src = u; }), rest(patience)]);
    for (const cue of t.track.cues ?? []) cue.getCueAsHTML?.();
  },
  // What the coding of the body gives, and DecompressionStream of the same bytes.
  coded: async (u) => {
    await fetch(u).then((r) => r.arrayBuffer()).catch(() => 0);
    for (const format of ['gzip', 'deflate', 'deflate-raw']) await fetch(u + '?plain').then((r) => new Response(r.body.pipeThrough(new DecompressionStream(format))).arrayBuffer()).catch(() => 0);
  },
  xml: async (u) => { const d = new DOMParser().parseFromString(await (await fetch(u)).text(), 'text/xml'); new XMLSerializer().serializeToString(d); },
  events: async (u) => { const e = new EventSource(u); e.onmessage = (m) => m.data + m.lastEventId; await rest(60); e.close(); },
  socket: async (u) => {
    const w = new WebSocket(`ws://${location.host}${u}`);
    w.binaryType = 'arraybuffer';
    w.onopen = () => { w.send('a'.repeat(100000)); };
    await Promise.race([new Promise((r) => { w.onclose = (e) => r(e.code + e.reason); }), rest(patience)]);
    w.close();
  },
};

(async () => {
  const first = +asked.get('first'), share = +asked.get('share'), shares = +asked.get('shares'), only = asked.get('only');
  say('count ' + TASKS.length);
  addEventListener('unhandledrejection', (e) => e.preventDefault());
  let ran = 0, threw = 0;
  for (let n = first; n < TASKS.length; n++) {
    if (only ? n !== +only : Math.floor(n / 20) % shares !== share) continue;
    const [answer, way, name] = TASKS[n];
    say(`try ${n} ${way} ${name}`);
    ran++;
    try { await ways[way](`/answer/${answer}`); } catch { threw++; }
    stage.textContent = '';
    if (n % 8 === 0) { await frame(); performance.clearResourceTimings(); }
  }
  await rest(200);
  say(`ran ${ran} threw ${threw}`);
  say('done');
})();
