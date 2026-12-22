# Architecture: Draw Each Item, Not Its Group, and Give a Batch Eviction a Minimum Age

**Date**: 2026-12-21
**Lesson**: A random choice made in two steps - a group, then an item of it - favours the items of nearly empty
groups; and a batch that lets a random part of everything go can let go what came a moment ago.

**Why**: The heap's quarantine gives freed blocks back in random order, so that a page cannot choose which stale
pointer meets a new object. One list entry a block cost a cold cache line a free, so the entries were grouped: one for
each word of a span's slot map (up to 32 blocks). Both ways to draw from groups looked right and were not.

**What Happened**:

- *A group, then a slot of it.* An empty slot meant another draw. With few blocks left in most words, three draws
  often failed, and the fallback took a block of whatever group it had: the blocks in sparse groups - the old ones -
  left far too soon. The two tests that measure the rate over many seeds failed; a test that only checked "something
  leaves" would have passed.
- *A pass over everything, each block with probability 1/8.* Uniform, and much cheaper, but the block freed just
  before the pass could leave in it: a page that frees a block and allocates at once got it back in 1 of 8 passes.

**Fix**: A pass draws once for each block (three words of random bits ANDed: 64 independent draws of 1/8), and only
blocks that were already held at the previous pass take part. So every block is held for at least the bytes freed
between two passes, and leaves independently of its neighbours after that. `Engine.pass` in src/runtime/heap/root.zig;
the tests are G2, G2b and G11 of tests/runtime/parse2_held_spans_test.zig.

**Takeaway**: **Group the storage, never the draw. When evictions are batched, say how long the newest item is certain
to stay, and test that number over many seeds.**
