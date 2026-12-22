# Architecture: Give Memory Back When Nothing Needed It, Not When It Passes a Share

**Date**: 2026-12-22
**Lesson**: Empty pages an allocator keeps for reuse are bounded by a share of the heap only where the heap is much larger than one step of the page's work; on a small heap that bound is crossed inside every step, and the same pages go to the system and come back each time.

**Why**: "At most a quarter of what is committed may wait" reads as a memory rule. On a page whose heap is one tree, it says: give the tree back before the next one is built.

**What Happened**: DOMParser dropped a document of 1.7 MiB and built the next. The empty spans passed the bound inside the free, went back to the system, and the next build faulted every page in again: 5 % of the row's cycles were madvise and page faults (GitHub #774). A larger share would have kept the memory of a page that really was done.

**Fix**: Ask twice a second, at the end of a task, what was the least that waited since the last look. That much nothing needed in all that time: it goes back, the oldest first, a mebibyte a turn, so no free stalls. Firefox purges by the same question (mozjemalloc, arena_t::PurgeToTarget). For a task that never ends, a page that is committed anew while more than the old bound waits is paid for with the oldest that waits, so nothing grows past what the old rule allowed. Memory notices and an idle loop give back as before.

**Takeaway**: **Measure need over time (the least that waited since the last look), not size at a moment; a share of a small heap is less than one step of its work.**
