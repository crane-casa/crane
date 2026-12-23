# Performance: What a sample drops is freed after its task, so a counter's marks need an empty event loop

**Date**: 2026-12-23
**Lesson**: Counters read at two points of a page hold what ran between the points, and not what the samples cost: garbage is freed after the task that dropped it. Give each run a task of its own, and let the event loop run empty before both marks. Check it against what no mark can cut, the difference between two whole launches of different length.

**Why**: The warm-up's garbage was freed after the first mark and the last samples' after the second. Which of the two was larger depended on how cheap freeing was and on when the collector ran, so the error had no fixed side: a build that frees faster looked better or worse than it was.

**What Happened**: GitHub #762. Over ten samples six rows read 0.99 to 1.25 of what ten samples cost. One of the two waits alone did not cure it, and made some rows worse: with the loop emptied and the samples still in one task 0.98 to 1.20, with a task for each run and no emptied loop 0.93 to 1.39. Both together read 0.99 to 1.02.

**Fix**: tests/perf/harness.js (`turn`, `emptied`); docs/performance.md, "What stands between the marks".

**Takeaway**: **Before you trust a counter between two marks, measure the same work as the difference of two whole runs.**
