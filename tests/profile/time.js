rounds = 3;
step('timers', async () => {
  let n = 0;
  for (let r = 0; r < 6; r++) {
    await new Promise((done) => {
      let left = 200;
      for (let i = 0; i < 200; i++) {
        setTimeout(
          (x) => {
            n += x;
            if (--left === 0) done();
          },
          i % 4,
          i,
        );
      }
    });
  }
  for (let i = 0; i < 300; i++) {
    const t = setTimeout(() => n++, 1000);
    if (i % 3) clearTimeout(t);
    else setTimeout(() => clearTimeout(t), 0);
  }
  await wait(4);
});
step('repeat', () =>
  new Promise((done) => {
    let n = 0;
    const t = setInterval(() => {
      if (++n === 25) {
        clearInterval(t);
        done();
      }
    }, 1);
  }));
step('frames', async () => {
  const b = root().appendChild(el('div', 'bar'));
  let last = 0;
  for (let i = 0; i < 25; i++) {
    await new Promise((r) =>
      requestAnimationFrame((t) => {
        if (t < last) throw new Error('time');
        last = t;
        b.style.width = i + '%';
        r();
      })
    );
  }
  const id = requestAnimationFrame(() => {
    throw new Error('cancelled');
  });
  cancelAnimationFrame(id);
  for (let i = 0; i < 100; i++) {
    requestAnimationFrame(() => {
      last += 1;
    });
  }
  await frame();
});
step('small tasks', async () => {
  let n = 0;
  for (let i = 0; i < 3000; i++) {
    queueMicrotask(() => {
      n++;
    });
  }
  for (let i = 0; i < 1500; i++) await i;
  const later = async (d) => d === 0 ? 1 : await later(d - 1) + 1;
  for (let i = 0; i < 30; i++) n += await later(20);
  await Promise.all(Array.from({ length: 300 }, (_, i) => new Promise((r) => setTimeout(r, i % 3))));
  if (n < 3000) throw new Error('ran ' + n);
});
step('a scheduler', async () => {
  const c = new MessageChannel(), work = Array.from({ length: 400 }, (_, i) => i);
  let n = 0;
  await new Promise((done) => {
    c.port1.onmessage = () => {
      const until = performance.now() + 0.2;
      while (work.length && performance.now() < until) n += work.pop();
      if (work.length) c.port2.postMessage(null);
      else done();
    };
    c.port2.postMessage(null);
  });
  c.port1.close();
  for (let i = 0; i < 60; i++) {
    const m = new MessageChannel();
    await new Promise((r) => {
      m.port1.onmessage = (e) => {
        n += e.data.i;
        r();
      };
      m.port2.postMessage({ i, a: [i] });
    });
    m.port1.close();
  }
  return n;
});
step('idle', () =>
  new Promise((done) => {
    if (!window.requestIdleCallback) return done();
    let n = 0;
    const f = (d) => {
      n += d.timeRemaining();
      if (n > 0) done();
    };
    requestIdleCallback(f, { timeout: 50 });
    setTimeout(done, 80);
  }));
step('clocks', () => {
  let n = 0;
  for (let i = 0; i < 2000; i++) n += performance.now() > 0 ? 1 : 0;
  for (let i = 0; i < 60; i++) {
    performance.mark('a' + i);
    performance.measure('m' + i, 'a' + i);
  }
  n += performance.getEntriesByType('measure').length + performance.getEntriesByName('a3').length +
    performance.timeOrigin;
  performance.clearMarks();
  performance.clearMeasures();
  return n;
});
