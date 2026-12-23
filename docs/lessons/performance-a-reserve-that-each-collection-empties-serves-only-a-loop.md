# Performance: A reserve that each collection empties serves only a loop

**Date**: 2026-12-23
**Lesson**: A reserve of freed memory for the next objects of a kind has to outlast the collections that come in between. Compare what a collection found with what waits, and empty the reserve only when many died, when the page is idle, or when memory is short.

**Why**: Such a reserve is tried out on a loop that makes and drops one thing: each collection finds a hundred thousand dead, and replacing the whole reserve each time is right. A page does not make its next list between two collections. It drops 16,000 nodes, builds the next 16,000, and the collections come where they come: a small one in the middle finds five dead nodes.

**What Happened**: A document of Crane's keeps the storage of its dead nodes for its next ones (runtime.DeadStorage, GitHub #650), and gave back at each safe point what had not been taken since the last. Lane ins653 (GitHub #758) used it for copies and for components, and two of its tests failed with "0 rest, not 15000" and "asked for 4005, not at most 4000": a second collection, right after the first or in the middle of the next round, had found a few dead nodes and given back 12,000 blocks for them.

The same tests showed a second loss that no loop of one kind shows. The newest 128 KiB of each kind are never issued, for safety: that is nine hundred elements. They went back to the heap at the next collection, when they would have been old enough. In a loop of divs that is one node in a hundred. In a page of components, which have ten kinds of nodes and make 1,500 of each between two collections, it was six in ten.

**Fix**:
1. A safe point that frees fewer than an eighth of what waits adds its few to the reserve and takes nothing away.
2. When nearly all that could be issued was taken, the ones that were too young stay and are the first of the next period.
3. The reserve still goes at the first idle turn, at a release of memory, and at a safe point that frees many. Say in the comment what bounds it, and count what it costs the page that drops once and never makes the same again.
4. Test it with a page that is interrupted: a few objects of another kind that die in the middle of the second round.

**Takeaway**: **Try a reserve on a page that is interrupted between the drop and the next build, not only on a loop.**
