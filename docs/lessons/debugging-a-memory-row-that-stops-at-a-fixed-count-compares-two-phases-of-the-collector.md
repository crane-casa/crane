# Debugging: A memory row that stops at a fixed count compares two phases of the collector

**Date**: 2026-12-21
**Lesson**: A make-and-drop page that runs a fixed number of samples is read at one phase of the collector's cycle. A change that makes less garbage moves that phase, so the two sides are read at different moments. Run the page at many lengths before calling the difference a cost.

**Why**: V8 starts young collections by the bytes script allocates and full ones also by the bytes Crane tells it about. Make less garbage and every collection comes later, so everything that waits for one waits longer and in greater number. At one fixed length, one side may be read just after a full collection and the other just before.

**What Happened**: Lane node650's observers.mutation-construct page stayed over main after every per-object cost had been cut (about 560 bytes to 234). At the row's own 10 samples main read 27.9 MB at the peak and 19.5 settled, the branch 31.2 and 25.6. Run at 6 to 25 samples (one launch each), the means were 38.8 and 24.9 for main, 34.3 and 24.6 for the branch: main's told figure reached V8's 64 MB just as the tenth sample ended. What was left had causes with names:
- The wrapper cache's map doubled. One young generation held about 52,750 wrappers, just over 80% of 65,536 slots, so the table went to 131,072 slots of 17 bytes, 3.34 MB while the old one was still there, against 0.56 MB.
- The collected figure's excess was free memory inside the C library. `mallinfo2` read 2.13 MB in use on main and 2.11 on the branch, with 2.17 and 5.69 MB free.

One cause was added on the way: a cache that waits for one more collection before it comes down keeps its largest size on a page that has gone quiet. The map's rebuild rule asked for two quiet epochs in place of one, and up to 1.1 MB more stayed after a collection on pages as different as events, blobs and timers. Two readings were wrong on the way. A 2 MB block was named after a V8 list that does not exist, from its size alone; V8's source and an allocation trace showed it was the lane's own 64 KB chunks, already told. And measurements were run on a host inside another lane's timed window, because the tool that ran them did not ask.

**Fix**:
1. Take the page's length from its URL and sweep it over a whole cycle, both sides at once, then compare the means beside the row's own figure.
2. Sample `RssAnon` about every millisecond for the peak: it repeats within 0.1 MB, while `VmHWM` includes a fresh binary's file pages.
3. For an excess after a collection, read `mallinfo2` at the mark (a preloaded library with a signal thread needs no rebuild): bytes in use beside bytes free.
4. Compare a hash table's fill with its load limit: a count just over the limit doubles the table for a one percent difference.
5. Name a block from its allocation, never from its size.
6. Measure inside a queued job, never by a plain remote command.

**Takeaway**: **A change that makes less garbage delays the collector, so everything that waits for it costs more. Before you call that a cost, read both sides over a whole cycle; one length compares two moments.**

**Status** (2026-12-22): the map's final rule is both halves: it comes down after two whole quiet collection epochs (one alone rebuilt it
inside a loop, once a full collection followed a young one), or at once at the host's critical memory-pressure notice.
