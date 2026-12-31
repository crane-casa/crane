# Testing: Count one dear call at a time and take the fewest

**Date**: 2026-12-30
**Lesson**: Where one call is millions of instructions, count each call alone and take the fewest of a dozen; a mean of several calls holds whatever came between them, and the fewest of three such means may be a single sample.

**Why**: Two things are added to a long count that are none of the work. In a Debug build some calls also free what script has let go of since the last collection (`heap.root.Engine.free`, `wrapper_cache.Run.end`), 20 to 80 million instructions, at the same calls each time. And on macOS the count has the kernel's work for the process in it, about 12,000 instructions for each time that another program has its turn. `proc_pid_rusage` and the counts of a thread (`thread_selfcounts`) are the same in that: neither can leave it out.

**What Happened**: "a layout costs the same however many families its texts name" (GitHub #2338) took the fewest of three means of four layouts, 170 M each, and allowed 1 M between two such counts. Two of the three means always had a layout that freed rectangles, so the third was the only one that counted, and on a busy Mac it was high: 1.12 M in the measurement, 1.13 and 1.18 M when the test failed. The first guess, that the system's work is no part of it, came from a quiet machine and was wrong; the second, that the jumps are V8's collections, was half right: they are Crane's own freeing behind them. A count of each layout by itself, with the context switches beside it, showed the first, and a profile in the order of time the second.

| macOS, 8 cores | fewest of 3 means of 4 | fewest single one of 12 |
|---|---|---|
| quiet | 170.18 to 170.20 M | 170.17 to 170.19 M |
| beside 8 busy programs | 170.30 to 171.30 M | 170.23 to 170.50 M |
| beside 16 | 170.29 to 170.35 M | 170.21 to 170.33 M |

**Fix**: `instruction_count.perCall(1, 12, ...)`, the same twelve layouts, and a limit of 5 M between the 0.3 M that two counts differ by and the 39 M that the fault costs.

**Takeaway**: **Print every single count, on a quiet machine and beside as many busy programs as it has cores, before you choose a limit: a wide limit hides a sample of one.**
