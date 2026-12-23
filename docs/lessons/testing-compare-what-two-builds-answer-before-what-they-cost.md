# Testing: compare what two builds answer before what they cost

**Date**: 2026-12-22
**Lesson**: A build that gives the wrong answer can be the cheaper one. Before a count says that a change made something dearer, compare the values both builds computed, with each other and with a browser.

**Why**: A count says how much work was done, not whether it was the work that was asked for. The usual rows are small enough to be right, so nobody looks at what they answered. A row at another size takes another path, and there the answer can be wrong while the number looks good.

**What Happened**: #824 made a list that is hidden row by row linear. At 300 rows it cost 30 million instructions instead of 623. At 1,000 rows it cost 90 million where main cost 64, and it was reported to the integrator as 35 per cent dearer. The profile showed twice as many styles resolved, and a count of calls showed why: main resolved 1,003 styles for 2,000 changed rows. Main stopped after three rows and left the rest of the page as it was (#844): it read 30,018 px where Chrome reads 20,040. The page printed its sum in every launch, and nobody had compared it.

**Fix**:

1. Have the page of a count print what it computed, and compare that value across the builds and with Chrome 160 before the counts are read.
2. Do it at every size that is counted. A limit in the code (here `max(1024, boxes)` reports) changes the path without a word.
3. When a count moves the wrong way, count the calls first (how many styles, how many passes). A number far below the number of things that changed is work that was not done.

**Takeaway**: **A figure is worth reading only beside its answer. Print the answer, compare it, then compare the cost.**
