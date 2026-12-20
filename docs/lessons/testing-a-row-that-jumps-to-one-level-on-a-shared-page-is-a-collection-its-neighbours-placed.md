# Testing: A row that jumps to one level on a shared page is a collection its neighbours placed - fix the warm-up count, then give the row its own page

**Date**: 2026-12-20
**Lesson**: When a timed row on a page shared with other rows reads one of two instruction levels, and the high level always has one long iteration at the same place, fix the warm-up's run count and run the row on a page of its own before you bisect the code for it.

**Why**: perf_bench's warm-up has a time floor (200 ms) as well as a run floor, so a launch warms up for 11, 12 or 13 runs depending on how fast that launch ran. A collection that the allocation of the rows before it schedules at a fixed run of this row then lands inside the 10 timed iterations in some launches and after them in others. A change to an EARLIER row of the page, such as one that stops making garbage, moves where that collection falls. The later row's ratio then moves with no change to its own code. Neither the row's diff nor a bisect of the row's code can see it, and neither can the build443 GC-placement label while the crane console's main thread is not the page's thread (the main-thread count stays empty).

**What Happened**: GitHub #688: timers.message-channel read 1.115 in Linux instructions against 260977c36d. The issue suspected the event-loop merges after that base. A bisect of six merges with release cranes found:
- Every build from quick1 on read 116-118 k an op or 142-144 k. The high level had one 50-55 ms iteration, always about the row's 22nd or 23rd run. The base read 129.8 k with a short pause about every third iteration.
- At a fixed warm-up (`--warmup=N --warmup-ms=0`), every build read one level per N: low at 11, high at 12, 13 and 14.
- On a page of its own, every build read 129.5 k, including the base (wedge1 1.008).
- quick1's f0ac1ee8c, alone on top of the base, reproduced the move. That commit took queueMicrotask's promise, its reaction and a weak handle off every call of timers.queue-microtask, the row before it on the page. The heap then grew to 92-95 MB before one 35-40 ms collection, where the base had collected at about 72 MB.
- Only one merge added per-op work (wedge1, +1.0%), and two-point counts of the row's run(n) agreed with that.

**Fix**:
1. Read each launch's `wall_ms` and `warmup.runs` from the journal. One long iteration at a fixed place, with the level following the warm-up count, is this pattern.
2. Run the row's page with `perf_bench run --warmup=N --warmup-ms=0` at two or three values of N, on the base and the tip. One level per N on both sides is a collection's placement, not code.
3. Run the row alone on a page of its own. If both sides read one level there, split the row out (docs/performance.md "One timed row per page where rows steer one another"). Then name the commit that moved the collection with a twin: the base plus that one commit.
4. Measure the row's real per-op change with two-point counts of its `run(n)` (crane --dump-dom at two n), which spread every collection over both points.

**Takeaway**: **A row that jumps between two levels on a shared page, with one long iteration at a fixed run, is a collection its neighbours placed: pin the warm-up count to see it, then give the row its own page.**
