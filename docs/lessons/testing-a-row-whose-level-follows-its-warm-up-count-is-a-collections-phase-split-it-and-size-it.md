# Testing: A row whose level follows its warm-up count is a collection's phase - give it its own page and size its samples

**Date**: 2026-12-20
**Lesson**: When a timed row reads one of two instruction levels and the level follows the launch's warm-up run count, a collection's phase decides it, not the code. Pin the warm-up to prove it. Then give the row a page of its own, and size its ops so that the warm-up is always its run minimum and every sample spans many collections.

**Why**: perf_bench's warm-up has a 200 ms time floor as well as a run floor, so a launch warms up for 11, 12 or 13 runs depending on how fast that launch ran. Two effects follow:
- **On a shared page,** the rows before a row size the heap it starts with. A collection they schedule falls at a fixed run of the later row, inside its 10 timed samples in some launches and after them in others. A change to an earlier row, such as one that stops making garbage, moves the later row's ratio with no change to its own code.
- **On a page of its own,** a row that collects every few samples still holds one collection or two in its 10 samples, by phase, and the phase follows the warm-up count, which follows host speed.

A bisect of the row's code cannot see either effect. Nor can the GC-placement label while the main-thread count reads a thread that does not run the page (before perfm692, the crane console's idle first thread).

**What Happened**: GitHub #688: timers.message-channel read 1.115 in Linux instructions against 260977c36d. A bisect of six merges with release cranes found:
- On the shared timers.html, every build from quick1 on read 116-118 k an op or 142-144 k. The high level had one 50-55 ms sample, always at about the row's 22nd or 23rd run. The base read 129.8 k with a short pause about every third sample.
- At a fixed warm-up (`--warmup=N --warmup-ms=0`), every build read one level per N: low at 11, high at 12, 13 and 14. quick1's f0ac1ee8c alone on top of the base reproduced the move: it took a promise, its reaction and a weak handle off every queueMicrotask of the row before.
- On a page of its own at the row's 2,000 round trips a sample, every build, the base included, read 122.9 k with 13 warm-up runs (a quiet host) and 129.5 k with 11-12 (a host beside builds). The 5.4% between them was one collection more in the window.
- Sized to 20,000 round trips a sample (about 160 ms), the warm-up was 3 runs in every launch on every build, and every launch sat within 0.25% of its build's median: base 127,960, main 129,329 (1.0107, wedge1's hand-off roots). At 6,000 the warm-up was 4-5 runs and the spread about 0.6%.
- Only one merge added per-op work (wedge1, +1.1%), and two-point counts of the row's run(n) agreed with that.

**Fix**:
1. Read each launch's `wall_ms` and `warmup.runs` from the journal. One long sample at a fixed place, or a level that follows the warm-up count, is this pattern.
2. Run the row with `perf_bench run --warmup=N --warmup-ms=0` at two or three values of N, on the base and the tip. One level per N on both sides is a collection's placement, not code.
3. Name the commit that moved it with a twin: the base plus that one commit.
4. Give the row a page of its own (docs/performance.md "One timed row per page where rows steer one another").
5. Size its ops so that 3 samples outlast the 200 ms floor (the warm-up is then always its 3-run minimum) and one sample spans several of the row's collection cycles. Check the spread over 6 launches on the base and the tip.
6. Measure the row's real per-op change with two-point counts of its `run(n)`, which spread every collection over both points.

**Takeaway**: **A row whose level follows its warm-up count is a collection's phase: pin the warm-up to see it, then give the row its own page and size its samples so the warm-up is fixed and each sample spans many collections.**
