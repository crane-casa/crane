# Testing: A level-against-level clearance compares only the launches that share a level: read why the others moved

**Date**: 2026-12-21
**Lesson**: The cost verdict's rule (a) clears a two-level row when the levels both sides reached read within the bar, and one launch is enough to make a level shared. In lane sel667, one of seven tip launches cleared a 6.5x row in round 1, and the same row went OVER in round 2 with no such launch. When a row clears or fails on separate levels, read what moved the other launches before calling it a regression or clearing it. A collection landing inside the marks on one side shows in each launch's record.

**Why**: The instruction count is the whole process's between the begin and end marks, but the timed figure is the samples' wall time. A collection on the main thread lands inside the marks in some launches and not in others: a V8 scavenge or major collection, its weak callbacks, Crane freeing collected trees, the page faults of fresh pages. Where it lands depends on how much garbage the warm-up left. The warm-up has a floor in time (200 ms), so a faster build runs more warm-up passes, leaves more garbage, and moves a collection into its samples. The verdict's GC placement signature recognises only a V8 concurrent major collection, which has at least half of the gap off the main thread. A main-thread collection reads as "no GC placement signature".

**What Happened**: Lane sel667's round-2 Linux cost pair (tip 3cfc7a6e3 against the pin 260977c36d) was OVER on `style.geometry-read-atomic-insert` (6.408) and `style.geometry-read-has-insert-3000` (1.345). Round 1 had cleared the first by (a): tip 1 low / 6 high, base 7 low / 0 high. The journal's per-launch records showed a collection, not more work per operation:
- the samples were as fast or faster: atomic-insert's median sample was 0.125 ms on both sides, and has-insert-3000's was 5.25 ms against 5.75 ms;
- the excess sat in the first sample: 0.75-1.1 ms against 0.125 ms, and 10.3-11 ms against 5.9 ms;
- it came with page faults: 1,430-1,500 against 56-75, and 2,690-2,790 against 0-3;
- the tip settled far lower: 22.7 MB against 35.7 MB, and 26 MB against 62 MB;
- the tip ran more warm-up passes in the 200 ms floor: 1,731-1,792 against 1,604-1,707, and 38 against 34-35.

The rows that rule (a) cleared in the same verdict (`query.qsa-generated-large`, `query.qsa-sibling-adjacent-large`, `parser.dom-parser`) split the same way. A launch's high level is exactly the launch whose footprint fell inside its marks, on either side: `parser.dom-parser`'s one high base launch read 4,569 M against the tip's 4,528 M. Over the whole `style-recalc.html` page the tip retired 160.7 G instructions against the base's 183.4 G.

**Fix**:
1. For a row on separate levels, tabulate each launch from the window's journal (`default/journal.jsonl`):
   - instructions;
   - `wall_ms[0]` against the median sample;
   - `footprint_start` and `footprint_end`;
   - the `page_faults` counter;
   - the warm-up runs.

   A level whose launches are exactly the ones where the footprint fell, or the page faults jumped, is a collection's placement. A level whose samples are slower is more work.
2. Show placement both ways: the base's own collected launches read at the tip's level, and the page's total across its rows is no higher.
3. To decide it in a window, give both sides the same warm-up work, a fixed `--warmup` count with `--warmup-ms=0`. The integrator rules on placement.
4. Proposed for the tooling (the integrator decides):
   - Rule (a) clears a row only when the tip's median launch lies on a shared level.
   - The placement label also reads a main-thread collection: the footprint falling inside the marks, or page faults, on exactly one level's launches.

**Takeaway**: **A row on two levels is two kinds of launch: find what makes the kinds differ, such as a collection landing inside the marks or more work in every sample, before clearing or blaming the row.**
