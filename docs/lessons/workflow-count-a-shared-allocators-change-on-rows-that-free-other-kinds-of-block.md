# Workflow: Count a Shared Allocator's Change on Rows That Free Other Kinds of Block

**Date**: 2026-12-21
**Lesson**: A change to the heap is a change to every row that allocates: count it on one row of each kind of block and
of each way back it has, not only on the rows it was made for.

**Why**: The heap serves nodes' blocks from spans and general blocks from a small stack per class that each agent
keeps. Both waited in one quarantine. Its eviction was rewritten to let old blocks go a pass at a time, because a
node's block is much cheaper to free 32 at a time.

**What Happened**: The five parser rows the change was for fell, and each was counted at every step. The
whole suite's pair then showed two dozen other rows over their base by 3 to 9 % - selectors, style recalculation,
`queueMicrotask` - none of which frees a node. A pass let an eighth of thousands of small general blocks go at once;
the stack for their class holds 8 to 64, so the rest went back to their spans one by one under the lock, and the next
allocations fetched them again a refill at a time. One block out for each block in had kept the stack level: that was
the cheap path, and nothing had said so.

**Fix**: General blocks have a list of their own and leave one for one again, only old ones, at random; the spans keep
the pass. B1 of tests/runtime/parse2_held_blocks_test.zig states what the stack relies on: past the cap, no block goes
into a span or comes out of one. Finding the cause took four minutes with a profile by function of one over row in
both builds, the differences sorted by size.

**Takeaway**: **Before a cost pair, count an allocator change on a row of every kind of block it touches. When a cheap
path depends on what another part does - here, one out for one in - write that down as a test.**
