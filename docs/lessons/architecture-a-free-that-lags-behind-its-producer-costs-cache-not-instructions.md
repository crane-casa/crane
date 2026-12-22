# Architecture: A Free That Lags Behind Its Producer Costs Cache, Not Instructions

**Date**: 2026-12-22
**Lesson**: A deferred free with a fixed slice is bounded by the work of one slice, but its queue is bounded only by the memory limit: when each step of a loop drops more than a slice, the queue stands at the limit for good, every new object is made in the memory used longest ago, and the price shows in cycles while the instruction count looks fine.

**Why**: A slice of 512 nodes was chosen to keep one pause short. Nobody asked what arrives between two slices. In between, the freed memory cannot be reused, so the allocator goes round the whole backlog.

**What Happened**: A script that set a list of 900 nodes in a loop (GitHub #774, #651) dropped 900 nodes at each return and had 512 freed. The queue stood at its high water, 100,389 dead nodes and 13.7 MB, for the rest of the task. Instructions were 1.35 times Chrome's and cycles twice Chrome's. With small trees freed at the return that dropped them, up to the work of 4,096 plain nodes, the queue held 921 nodes and 138 KB: 7 % fewer instructions, 32 % fewer cycles, and a page that peaked at 21.7 MB, not 34.8.

**Fix**:

1. Print the queue's peak in items and in bytes beside the cycles. Cycles per instruction that rise with the length of a loop are a backlog, not a slow function.
2. Compare the slice with what one step brings, in the unit that costs (nodes that need their whole destruction chain count ten).
3. Free what is small where it was dropped, the newest first: it is still in the cache, and so is the list that will take its place. Keep the slice for what is large.
4. Say what the longest pause becomes, and measure it on the worst shape: here one list, 901 nodes; two thousand trees dropped by one call stayed with the old bound.

**Takeaway**: **A deferred free must be able to take at least what one step brings; look at the queue's length before the slice's cost.**
