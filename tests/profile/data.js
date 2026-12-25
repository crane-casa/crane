const text = Array.from({ length: 200 }, (_, i) => sentence(i, 12)).join(' '),
  mixed = text.slice(0, 4000) + ' Übergrößenträger 日本語のテキスト 😀 čeština ' + text.slice(0, 2000);
step('encode and decode', () => {
  const e = new TextEncoder(), d = new TextDecoder();
  let n = 0;
  for (let i = 0; i < 120; i++) {
    const b = e.encode(i % 3 ? text : mixed);
    n += b.length;
    const s = d.decode(b);
    if (s.length < 100) throw new Error('short');
    n += d.decode(b.subarray(0, 50)).length;
    const into = new Uint8Array(500), r = e.encodeInto(mixed, into);
    n += r.read + r.written;
  }
  const l = new TextDecoder('windows-1252'), u = new TextDecoder('utf-16le');
  for (let i = 0; i < 40; i++) {
    n += l.decode(new Uint8Array([72, 228, 252, 128])).length + u.decode(new Uint8Array([72, 0, 105, 0])).length;
  }
  const st = new TextDecoder();
  for (const b of e.encode(mixed)) n += st.decode(new Uint8Array([b]), { stream: true }).length;
  return n + st.decode().length;
});
step('base 64', () => {
  let n = 0;
  const b = String.fromCharCode(...Array.from({ length: 6000 }, (_, i) => i * 7 % 256));
  for (let i = 0; i < 60; i++) {
    const s = btoa(b);
    if (atob(s) !== b) throw new Error('differs');
    n += s.length + btoa('user:' + i).length;
  }
  return n;
});
step('copies', () => {
  let n = 0;
  const v = {
    list: Array.from(
      { length: 60 },
      (_, i) => ({ id: i, name: words[i], at: new Date(i * 1e9), deep: { a: [1, 2, { b: null }] } }),
    ),
    map: new Map([['a', 1], ['b', new Set([1, 2])]]),
    bytes: new Uint8Array(500),
    re: /x+/gi,
    big: 12n,
  };
  for (let i = 0; i < 80; i++) {
    const c = structuredClone(v);
    n += c.list.length + c.map.size + c.bytes.length;
  }
  const b = new ArrayBuffer(1000), m = structuredClone(b, { transfer: [b] });
  if (b.byteLength || m.byteLength !== 1000) throw new Error('transfer');
  try {
    structuredClone(() => 0);
  } catch (e) {
    n += e.name.length;
  }
  return n;
});
step('files', async () => {
  let n = 0;
  for (let i = 0; i < 40; i++) {
    const b = new Blob([text.slice(0, 3000), new Uint8Array(100), new Blob(['x'])], { type: 'text/plain' });
    n += b.size + b.type.length;
    const p = b.slice(10, 500, 'a/b');
    n += p.size + (await p.text()).length + (await b.arrayBuffer()).byteLength;
    const f = new File([b], 'n' + i + '.txt', { lastModified: 5 });
    n += f.name.length + f.lastModified;
    await new Promise((r) => {
      const q = new FileReader();
      q.onload = () => {
        n += q.result.length || q.result.byteLength;
        r();
      };
      if (i % 3 === 0) q.readAsText(f);
      else if (i % 3 === 1) q.readAsDataURL(f);
      else q.readAsArrayBuffer(f);
    });
  }
  return n;
});
step('streams', async () => {
  let n = 0;
  for (let k = 0; k < 6; k++) {
    const up = new TransformStream({
      transform(c, x) {
        x.enqueue(c.toUpperCase());
      },
    });
    const src = new ReadableStream({
      start(c) {
        this.i = 0;
      },
      pull(c) {
        if (this.i++ < 150) c.enqueue(words[this.i % 90]);
        else c.close();
      },
    });
    for await (const c of src.pipeThrough(up)) n += c.length;
    let got = 0;
    const sink = new WritableStream({
      write(c) {
        got += c.byteLength;
      },
    }, new CountQueuingStrategy({ highWaterMark: 4 }));
    await new Response(text).body.pipeTo(sink);
    n += got;
    const [a, b] = new Response(text).body.tee();
    n += (await new Response(a).text()).length + (await new Response(b).arrayBuffer()).byteLength;
    const w = new TransformStream(), wr = w.writable.getWriter();
    const rd = w.readable.getReader();
    for (let i = 0; i < 60; i++) {
      wr.write(i);
      n += (await rd.read()).value;
    }
    wr.close();
  }
  return n;
});
step('packed', async () => {
  let n = 0;
  for (const f of ['gzip', 'deflate', 'deflate-raw']) {
    for (let i = 0; i < 3; i++) {
      const c = await new Response(new Blob([text]).stream().pipeThrough(new CompressionStream(f))).arrayBuffer();
      const t = await new Response(new Blob([c]).stream().pipeThrough(new DecompressionStream(f))).text();
      if (t !== text) throw new Error(f);
      n += c.byteLength;
    }
  }
  return n;
});
step('numbers that nobody guesses', async () => {
  let n = 0;
  for (let i = 0; i < 200; i++) {
    n += crypto.getRandomValues(new Uint32Array(4))[0] & 1;
    n += crypto.randomUUID().length;
  }
  for (let i = 0; i < 20; i++) {
    const h = await crypto.subtle.digest('SHA-256', new TextEncoder().encode('x' + i));
    n += h.byteLength;
  }
  return n;
});
step('kept', () => {
  let n = 0;
  localStorage.clear();
  for (let i = 0; i < 160; i++) {
    localStorage.setItem('k' + i % 40, JSON.stringify({ i, w: words[i % 90] }));
    n += JSON.parse(localStorage.getItem('k' + i % 40)).i;
    sessionStorage.s = i;
    n += +sessionStorage.s;
  }
  for (let i = 0; i < localStorage.length; i++) n += localStorage.key(i).length;
  localStorage.removeItem('k1');
  if ('k1' in localStorage) throw new Error('k1');
  for (let i = 0; i < 60; i++) {
    document.cookie = `c${i % 9}=v${i}; path=/; max-age=100; SameSite=Lax`;
    n += document.cookie.length;
  }
  localStorage.clear();
  return n;
});
step('a database', () =>
  new Promise((done, no) => {
    const o = indexedDB.open('db' + Math.random(), 1);
    o.onupgradeneeded = () => {
      const s = o.result.createObjectStore('s', { keyPath: 'id' });
      s.createIndex('name', 'name');
    };
    o.onerror = no;
    o.onsuccess = () => {
      const db = o.result, t = db.transaction('s', 'readwrite'), s = t.objectStore('s');
      for (let i = 0; i < 120; i++) s.put({ id: i, name: words[i % 40], v: [i] });
      t.oncomplete = () => {
        const r = db.transaction('s').objectStore('s');
        let n = 0;
        r.get(5).onsuccess = (e) => {
          n += e.target.result.id;
        };
        r.index('name').getAll(IDBKeyRange.bound('a', 'm')).onsuccess = (e) => {
          n += e.target.result.length;
          const c = r.openCursor();
          c.onsuccess = () => {
            if (c.result && n < 5000) {
              n += c.result.value.id;
              c.result.continue();
            } else {
              db.close();
              done(n);
            }
          };
        };
      };
      t.onerror = no;
    };
  }));
