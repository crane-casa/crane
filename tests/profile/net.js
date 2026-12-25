step('json', async () => {
  let n = 0;
  for (let i = 0; i < 24; i++) {
    const r = await fetch('items.json?i=' + i, { headers: { Accept: 'application/json', 'X-Token': 't' + i } });
    if (!r.ok || r.status !== 200) throw new Error(r.status);
    const d = await r.json();
    n += d.length + r.headers.get('content-type').length + r.url.length;
  }
  const many = await Promise.all(
    Array.from({ length: 12 }, (_, i) => fetch('items.json?n=' + i).then((r) => r.json())),
  );
  return n + many.length;
});
step('bodies', async () => {
  let n = 0;
  for (let i = 0; i < 10; i++) {
    const r = await fetch('text.txt?' + i);
    const c = r.clone();
    n += (await r.text()).length + (await c.arrayBuffer()).byteLength;
  }
  const b = await (await fetch('text.txt')).blob();
  n += b.size;
  const s = (await fetch('text.txt')).body.getReader();
  for (;;) {
    const { done, value } = await s.read();
    if (done) break;
    n += value.length;
  }
  const d = new TextDecoderStream(), r = (await fetch('text.txt')).body.pipeThrough(d).getReader();
  for (;;) {
    const { done, value } = await r.read();
    if (done) break;
    n += value.length;
  }
  return n;
});
// The server is one of files: it refuses what is sent, and reads it first.
step('sending', async () => {
  let n = 0;
  for (let i = 0; i < 12; i++) {
    const r = await fetch('items.json', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ i, words }),
    });
    if (r.status !== 405) throw new Error(r.status);
    n += (await r.text()).length;
  }
  const f = new FormData();
  f.append('a', '1');
  f.append('b', new Blob(['hello']), 'b.txt');
  f.set('a', '2');
  for (const [k, v] of f) n += k.length + (v.size || v.length);
  n += (await (await fetch('items.json', { method: 'POST', body: f })).text()).length;
  n +=
    (await (await fetch('items.json', { method: 'POST', body: new URLSearchParams({ q: 'x y', z: '\u00e9' }) })).text())
      .length;
  return n;
});
step('the old way', async () => {
  let n = 0;
  for (let i = 0; i < 16; i++) {
    await new Promise((done, no) => {
      const x = new XMLHttpRequest();
      x.open(i % 4 ? 'GET' : 'POST', 'items.json?' + i);
      if (i % 4) x.responseType = 'json';
      x.setRequestHeader('X-Requested-With', 'XMLHttpRequest');
      x.onreadystatechange = () => {
        n += x.readyState;
      };
      x.onprogress = (e) => {
        n += e.loaded;
      };
      x.onload = () => {
        n += x.getResponseHeader('Content-Type').length + x.getAllResponseHeaders().length + (x.response.length || 0);
        done();
      };
      x.onerror = no;
      x.send(i % 4 ? null : 'a=1&b=2');
    });
  }
  return n;
});
step('stop it', async () => {
  let n = 0;
  for (let i = 0; i < 10; i++) {
    const c = new AbortController();
    const p = fetch('text.txt?stop', { signal: c.signal });
    c.abort();
    try {
      await p;
    } catch (e) {
      if (e.name === 'AbortError') n++;
    }
  }
  if (n !== 10) throw new Error('aborted ' + n);
  try {
    await fetch('http://127.0.0.1:1/');
  } catch (e) {
    n++;
  }
  return n;
});
step('requests as objects', () => {
  let n = 0;
  for (let i = 0; i < 300; i++) {
    const h = new Headers({ 'Content-Type': 'text/plain', 'X-A': 'a' + i });
    h.append('X-A', 'b');
    h.set('Accept', '*/*');
    if (h.has('x-a')) n += h.get('x-a').length;
    h.delete('accept');
    for (const [k, v] of h) n += k.length + v.length;
    const r = new Request('/p?i=' + i, {
      method: i % 2 ? 'POST' : 'GET',
      headers: h,
      body: i % 2 ? 'x' : undefined,
      credentials: 'include',
      cache: 'no-store',
    });
    n += r.url.length + r.method.length + r.headers.get('x-a').length;
    const q = new Response('{"a":1}', { status: 201, headers: { 'Content-Type': 'application/json' } });
    n += q.status + q.statusText.length;
  }
  return n;
});
step('addresses', () => {
  let n = 0;
  const base = 'https://shop.example.com:8443/a/b/../c/?x=1&y=two%20words#part';
  for (let i = 0; i < 700; i++) {
    const u = new URL('../p/' + i + '?q=' + words[i % 90] + '&n=' + i + '#s', base);
    n += u.href.length + u.host.length + u.pathname.length + u.search.length + u.origin.length + u.hash.length;
    const q = u.searchParams;
    n += q.get('q').length;
    q.set('n', i + 1);
    q.append('t', 'ä b');
    if (q.has('t')) n++;
    q.delete('q');
    for (const [k, v] of q) n += k.length + v.length;
    u.port = '80';
    u.protocol = 'http:';
    u.hash = '';
    n += u.toString().length;
  }
  if (URL.canParse('http://[::1')) n++;
  const a = el('a');
  for (let i = 0; i < 300; i++) {
    a.href = '/x/' + i + '?a=b';
    n += a.href.length + a.hostname.length + a.search.length + a.pathname.length;
  }
  const o = URL.createObjectURL(new Blob(['x']));
  n += o.length;
  URL.revokeObjectURL(o);
  return n;
});
step('pictures', async () => {
  const c = 'iVBORw0KGgoAAAANSUhEUgAAAAoAAAAKCAYAAACNMs+9AAAAFUlEQVR42mNk+M9Qz0AEYBxVSF+FABJADveWkH6oAAAAAElFTkSuQmCC';
  let n = 0;
  for (let i = 0; i < 20; i++) {
    const im = new Image();
    im.src = 'data:image/png;base64,' + c + '#' + i;
    await im.decode();
    n += im.naturalWidth + (im.complete ? 1 : 0);
  }
  return n;
});
