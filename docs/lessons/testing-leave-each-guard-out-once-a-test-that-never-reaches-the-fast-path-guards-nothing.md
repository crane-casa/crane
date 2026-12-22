# Testing: Leave each guard out once - a test that never reaches the fast path guards nothing

**Date**: 2026-12-21
**Lesson**: A fast path's guards are proven by leaving each one out and seeing a named test fail; a test that passes without its guard was never on the fast path.

**Why**: A guard keeps an input off a fast path. The answer with the guard is right, and so is the answer of a page that never reached the fast path at all, so a green guard test does not say which of the two it saw.

**What Happened**: The style walk's reuse of selector matches (GitHub #667) starts looking for repeated elements only after about 60 elements, and gives up when they do not repeat. Its guard tests used pages of 60 rows. All of them passed. With each of 27 guards behind a switch and left out in turn, ten changed nothing: seven because the page ended before the reuse began, two because no input can reach them, one because the assertion belonged elsewhere. After the pages grew, one case still shared nothing (in quirks mode every ID value is a path of its own), and the four guards tested after it in the same function were not tested at all.

**Fix**:

1. Put every guard behind a scratch switch (an environment variable, on a branch never merged), and run the tests once per guard left out, with the Debug cross-check on and off.
2. Run them with `-Dlaunch-seed=random`: a passing `test-launch` step is cached, and the switch is no input of it.
3. Assert in each case that the fast path was taken often enough (a Debug counter), not only once for the whole file.
4. A guard no input can reach is dead code: remove it, or make it an assertion.

**Takeaway**: **Count the fast path's use in every guard case, and leave each guard out once: the test that still passes is the bug.**
