# Performance: An arena pays its first block on every small call

**Date**: 2026-12-19
**Lesson**: An arena turns many small allocations into a few big ones. Its first block is itself one larger allocation, and on a call that makes only a handful of objects that block costs more than the allocations it replaced. Give the arena a size threshold, and measure the smallest call as well as the largest.

**Why**: Crane's heap serves small size classes from per-agent caches. A block of a few kilobytes takes a slower path (`heap.root.Engine.allocIn`). An arena takes such a block on its first allocation and frees it at its end, whatever the call made in between.

**What Happened**: Lane parse1 (GitHub #651) gave the HTML fragment parser's tree nodes one arena per parse (TreeBuilder.useNodeArena).
- The perf suite's 100-item innerHTML fell from 25.0 M to 17.4 M instructions, together with the token and name-id changes.
- `insertAdjacentHTML('')` rose from 18.2 k to 19.0 k. Branch stacks put `heap.root.Engine.allocIn` at 1.8 k a call, against 0.3 k at the pin.
- With the arena taken only for an input of 512 bytes or more, the empty call fell to 17.2 k. The list's parse did not change.

**Fix**:
1. Put two micro cases beside each other in the two-point count: the smallest call (an empty or one-node input) and the row's own.
2. When the smallest call gets dearer, look for a fixed setup cost: a first block, a buffer reserved up front, a struct that has grown and is now filled or copied whole.
3. Take the arena only when the input is big enough to pay for its first block. Write the threshold's measured reason beside it.

**Takeaway**: **An arena's first block is a fixed cost: gate the arena on the input's size, and count the smallest call before calling the change a saving.**
