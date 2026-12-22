# Performance: one walk replaces several only when nothing runs inside it

**Date**: 2026-12-21
**Lesson**: Insertion walked a new subtree three or four times: for the connected flags, for the tree scope's ID and name maps, for the snapshot its steps run over, and for the post-connection steps. The first three can share one walk because none of them runs a step. The steps come after it, over the snapshot.

**Why**: A leaf paid for each walk's set-up, and most insertions are leaves or small trees. But a walk that runs steps while it goes sees a tree those steps change, and the standard fixes what each step may see.

**What Happened**: Lane ins653 D18 (GitHub #653) made `insertedSubtree` and `removedSubtree` one shadow-including walk each: flags, maps and the list. The insertion and removing steps then run over the list, in the standard's order. Remove step 14 still reads the tree again when step 13's steps acted. Insert steps 10-12 make their list only when a node's insertion said it has post-connection steps, or a step acted. Blink does the same with the nodes whose InsertedInto returned kInsertionShouldCallDidNotifySubtreeInsertions.

**Fix**:
1. Separate what only writes the engine's own data (flags, maps, lists) from what runs steps. Only the first kind can share a walk.
2. Let each step say whether it acted, and take a second list only then.
3. Keep the standard's step numbers at the merged code, and hold each observable order with a test: the snapshot, the second reading after step 13, the late post-connection list, a shadow tree's IDs in their own map, the flags after an out-of-memory error (tests/dom/ins653_subtree_walk_test.zig).
4. In Debug, do the skipped walk and fail if it finds work.

**Takeaway**: **Merge walks that only write the engine's own data; run the steps after them over the list the walk made. A list is made again only after a step says it acted.**
