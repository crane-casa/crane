# Testing: A Faster Build Can Fit One More Warm-Up Run and Read Slower at the Median

**Date**: 2026-12-21
**Lesson**: When a wall-time or cycles row trips but its instructions do not move, compare each launch's warm-up run count before looking for a cause in the code.

**Why**: perf_bench warms a workload up until at least 3 runs AND 200 ms have passed, so the number of warm-up runs depends on the build's speed. A collection's slow samples come at a fixed phase counted from the start of the process, so the warm-up count decides how many of the 10 measured samples are slow. With 4 slow samples of 10 the median lies among the fast ones, with 5 it lies between the two groups. The error leans against improvements: the faster build is the one that fits the extra run (GitHub #730).

**What Happened**: Lane node650's batch 1 tripped dom.build-tree at 1.06 of the base in median wall. In all 28 launches of two quiet windows, 8 warm-up runs gave 4 slow samples and 9 gave 5; the tip always ran 9 and the base always 8. The tip's mean wall was 0.97 of the base and its instructions 0.995. Compared launch for launch at one warm-up count it was about 2% faster.

**Fix**:
1. Read the warm-up `runs` of every launch in the journal. If the two sides differ, the medians compare two phases.
2. Compare the means, or only the launches that share a warm-up count.
3. Leave the code alone. The harness is what changes: #730 calibrates the count once per workload and uses it on both sides.

**Takeaway**: **A median of two-level samples compares phases, not builds, until both sides have warmed up the same number of times.**
