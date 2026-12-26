/*prelude*/
onmessage = async (e) => {
  const d = e.data;
  try {
    if (d instanceof ReadableStream) { if (any(4) === 0) close(); for await (const c of d) { postMessage(c.length); if (any(40) === 0) break; } return; }
    d.onmessage = (m) => { d.postMessage(m.data); if (any(30) === 0) close(); };
    const s = new ReadableStream({ pull(c) { c.enqueue(new Uint8Array(1000)); if (any(20) === 0) c.error(1); } }); d.postMessage(s, [s]);
  } catch {}
};
