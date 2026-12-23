# Performance: Count a cost where pages pay it - an inline script is not a callback

**Date**: 2026-12-23
**Lesson**: A micro page whose loop runs in an inline script counts another path of the engine than the same loop in a timer, a listener or a promise's reaction. Count it in each before you believe either figure.

**Why**: What a binding's return into script may run depends on what is on the stack. In a script that the parser runs, nothing of the DOM's is below it, and every safe point there takes whatever is owed. Within a callback a native algorithm waits below, and only what was made since the callback began may go. Two paths, and only one of them had been made cheap.

**What Happened**: Dead objects that hold nothing were ended sixty-four at a time and left their storage for the next ones (GitHub #650), and the page that counted it was a loop in an inline script: `new Event('x')` 2,547 instructions with its death. In a timer's callback it was 3,167, in a listener 3,167, in a promise's reaction 3,167: there each dead object went by itself and its storage went to the heap (GitHub #986). Nearly all of a page's work is done in callbacks, and no page of ours had asked. The other way round, `document.createRange()` was dearer in the inline script (3,923 against 3,200): the document it holds was still being parsed, which another rule asks about at each end of a hold.

**Fix**: Give a micro page a switch that says who calls the loop, and count all of them at once:

```js
const when = { load: () => setTimeout(run), micro: () => setTimeout(() => Promise.resolve().then(run)),
  listener: () => { document.body.onclick = run; document.body.click(); }, frame: () => requestAnimationFrame(run) }[q.get('when')];
if (when) addEventListener('load', () => setTimeout(when)); else run();
```

A test of "it engages" does the same: tests/html/sel667_callback_ends_test.zig has a timer, a frame, a promise, a listener, an observer and a filter as the callers.

**Takeaway**: **A cost has a place. Before you call a path cheap, run it where a page would: in a timer, a listener and a promise's reaction, not only in the script of the page.**
