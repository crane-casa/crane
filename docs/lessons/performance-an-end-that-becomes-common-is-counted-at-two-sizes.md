# Performance: An End That Becomes Common Is Counted at Two Sizes

**Date**: 2026-12-23
**Lesson**: A change that lets objects die earlier makes the steps of their end a hot path. Count them with few and with many of the objects alive.

**Why**: The steps that undo something are written for the day somebody cancels, and a search of a list is good enough for that. When every object goes that way, each search meets all the others that wait.

**What Happened**: AbortSignal.timeout() held its signal until the time was over, so a page never saw the entry of a signal cancelled. Lane evt657's round 24 (GitHub #947) lets a signal that nothing waits for go with script's last reference. Its count said 10,800 instructions a call, less than before, and that was taken 8,000 signals at a time. A profile with 84,000 showed 29,200: 12,900 of them were `cancelTimeoutSteps`, which looked for the entry from the list's first one. The list had had an index of its places since GitHub #892; the cancel did not ask it.

**Fix**: The entry is taken out by where it is. `tests/html/evt657_r32_timeout_end_test.zig` ends 100 signals among 1,000 others and among 10,000 and compares the instructions of the two.

**Takeaway**: **When a change makes an object's end the common case, read every step of that end, and count it with a thousand and with ten thousand of the objects alive.** A two-point count takes two sizes anyway: set them far apart.
