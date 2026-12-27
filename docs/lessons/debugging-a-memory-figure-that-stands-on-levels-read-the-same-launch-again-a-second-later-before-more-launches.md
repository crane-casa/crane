# Debugging: A memory figure that stands on levels: read the same launch again a second later, before more launches

**Date**: 2026-12-26
**Lesson**: When a page's memory after a collection is 7 MB in one launch and 17 in the next, the program holds the same in both; what differs is
what has been given back when it is read. One launch read twice, with its mappings, says so in a minute.

**Why**: The process returns malloc's free memory once its event loop has nothing to do, and no sooner than five seconds after it last did
(src/browser/memory_release.zig, rule 3). `perf_bench`'s memory pass reads a page half a second after its end. Whether that lies before or behind
the return depends on how long the page ran, and so on how loaded the host is.

**What Happened**: The page that keeps nodes (GitHub #1417) read 17.3 MB after a collection for 16.8 before the batch, and stood on three levels:
7.4, 14.4 and 17.3. The cost tool judges levels by how many launches stand on each. Five launches a side said over the bar, fifteen said 1.188, and
three counts of thirty said 1.014, 1.030 and 1.033, two of them with no launch of the new program on the low level. Then one launch's
`/proc/<pid>/smaps` showed 10 MB in one arena of malloc's in both programs, and the same launches read a second later had 7.1 to 7.7 MB, all of them.

**Fix**: For a figure with levels:

1. Have the tool's own pass for it: `perf_bench run --pressure` over the page, and `cost --pressure=<dir>`. It sends a critical memory notice behind
   the collection, so that nothing free is left to read (docs/performance.md, "The pressure pass"). `perf_bench window` does it by itself for each
   figure over the bar; a memory pass that was started by hand does not. Here it said 7.5 MB for 7.7, and within the bar.
2. To know whose memory it is, keep the process alive behind the reading and read `/proc/<pid>/smaps` at the mark and after 1, 3 and 6 seconds. If the
   levels become one, the figure read a clock.
3. If they stay, compare the mappings of a launch on each level: the one that differs says whose memory it is.

**Takeaway**: **More launches make the share of a level exact, and say nothing of what it is. Ask which mapping differs, and whether it is still
there a second later.**
