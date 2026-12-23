# Performance: A cheaper build of the same code reads which rows a change moves, not how far

**Date**: 2026-12-23
**Lesson**: Before a cheaper build stands in for the release build in a comparison, build a few past changes both ways and compare the two ratios row by row. Leaving out link-time optimization kept the direction of every change and the ratio of every row that stood still, and moved the ratio of the rows a change moved far by up to 13 %.

**Why**: A ratio carries over from one build to another only where the work a change takes away is the same share of the row in both. Without the optimization at link time each call into the C++ wrapper costs more, so a row holds more work that no change touches: the same saving is a smaller share of it. Rows whose work is all in the changed code read the same.

**What Happened**: GitHub #805 asked for a console that builds in a fraction of the release console's time and reads a change's difference "within 0.5 % of the row". On five past changes, base and tip built both ways, 355 of the 357 rows that stood still did. Of the 136 rows that moved, 135 moved the same way, half of them within 5 % of the change's own size, but `dom.document-get-element-by-id` read 0.765 where the release console read 0.680. The console alone, against the release console of the same commit, was 1.028 over the suite and 0.81 to 1.84 by row, which says nothing of either.

**Fix**: `zig build crane-release -Dcounting-console` and `perf_bench count` (docs/performance.md, "Counting a change of your own") say what their reading is worth, and `perf_bench window`, the merge gate and the release tool refuse such a console by its name.

**Takeaway**: **Judge a stand-in build by the ratio of ratios on changes whose answer is known, never by how close the two builds are to each other.**
