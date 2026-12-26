// Every page and every worker of the hunt begins with this (tools/page_hunt.zig puts it where `/*prelude*/` stands). SEED comes from the run and the address.
let state = SEED;
const any = (n) => { state = (Math.imul(state, 1103515245) + 12345) >>> 0; return (state >>> 8) % n; };
const pick = (list) => list[any(list.length)];
const later = (f, ms) => setTimeout(f, ms);
const quietly = (f) => { try { return f(); } catch {} };
// One of `acts`, drawn at random; what it throws is the page's own affair.
const act = (acts) => quietly(pick(acts));
// `f`, but not in itself more than `most` deep: a handler of what it does may ask for it again.
const nested = (most, f) => { let deep = 0; return (...given) => { if (deep >= most) return; deep++; try { f(...given); } catch {} finally { deep--; } }; };
const often = (f, ms) => setInterval(() => quietly(f), ms);
// `f` again and again, each time that it is over.
const forever = async (f) => { for (;;) { try { await f(); } catch {} await new Promise((done) => later(done, any(15))); } };
const blob = (source) => URL.createObjectURL(new Blob([source], { type: 'text/javascript' }));
const leaving = ['beforeunload', 'pagehide', 'unload', 'visibilitychange'];
