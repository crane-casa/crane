# Debugging: the instruction counter on arm64 blames the instruction that waits

**Date**: 2026-12-27
**Lesson**: On a Cortex-X925 `perf record -e instructions:u` has right totals and wrong functions: each sample is of the instruction that was waiting when the interrupt came, a load that missed or an acquiring one, not of the one that was counted.

**Why**: The counter's interrupt is taken some instructions after the one that made it run over, and by then the processor mostly stands before one that waits.

**What Happened**: A page's first styles were 1.8 million instructions dearer (GitHub #1983). By the counter 1.4 million of them were in the two functions that find a frame's timing, called as often as before, each with one acquiring load; they had 14,000 more in truth. An hour went into them.

**Fix**: Sample with the Statistical Profiling Extension, which says of each sample which instruction it was: `perf record --per-thread -e arm_spe_0/ts_enable=0,min_latency=0/u -c 10007`, read by `perf script --itrace=i1i -F ip,sym` (`tmp/remote/arm-spe.sh` compares two programs so). On x86-64 the same is `-e instructions:upp`.

**Takeaway**: **Take totals from the counter, and functions and lines from precise samples alone.**
