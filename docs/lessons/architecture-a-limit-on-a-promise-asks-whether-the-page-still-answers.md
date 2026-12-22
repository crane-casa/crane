# Architecture: A limit on a promise's wait ends by asking whether the page still answers

**Date**: 2026-12-22
**Lesson**: When a tool stops waiting for a promise a page's script returned, the promise may be pending because nothing will settle it, or because a script is running and will not come back. Only the second blocks the page, and nothing about the promise tells which it is. Ask the page for something that costs nothing, and stop the script if it does not answer.

**Why**: `async () => { await 0; for (;;); }` returns a pending promise at once, and its loop runs afterwards, in a microtask. A limit on the call has long been met by then: the call was over before the loop began. A limit on the wait sees a pending promise, the same as for `new Promise(() => {})`.

**What Happened**: Lane str652 (GitHub #708) gave evaluate_script a timeout in two parts: the call is stopped, a promise still pending is let go. A loop after an `await` was let go as a pending promise, the tool answered in time, and every later command hung. A test had passed for the wrong reason: a leftover worker answered its next command.

**Fix**: past the limit the tool asks the page for `0`. A page that takes a second over it is in a script it does not come back from, and that script is terminated. This holds for a loop in a timer as well, which no order of microtasks would show.

**Takeaway**: **"Did not settle" and "cannot answer" look alike from outside. After a wait gives up, send the smallest question there is before you call the page healthy, and test the next command, not only the one that timed out.**
