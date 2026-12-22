# Performance: ask whether a node has work before listing it

**Date**: 2026-12-22
**Lesson**: Merging an insertion's walks into one made a connected subtree 30% cheaper and a detached one 41% dearer. The one walk listed every node and ran the dispatch for each, though nearly every node has no step. Asking each node first, in the same walk, made both three to four times cheaper than the merged walk.

**Why**: The standard's list exists because a step can change the tree under the walk. No step runs before the first node that one is for, so the list has nothing to protect until then. The check costs about 60 instructions a node in a connected insertion and 14 in a removal; the list and the full dispatch cost about 220 and 190.

**What Happened**: Lane ins653 D18 (GitHub #653) counted the connected case (`attach`: 926,106 to 650,075 instructions for 1,001 nodes) and moved on to the next step. The detached case went from 353,196 to 499,527 with the same change, and only the full table of cases showed it, several steps later: round 2 had returned early for a detached tree, and the merged walk did not. D23 replaced the list of all nodes with `node_steps.Due`: what the subtree shares (connected, the document's bits, the steps those leave) is read once, then each node answers from its kind, its nonce and its attributes. `attach` went to 189,433 and `attach-det` to 142,616. Chrome 160 takes 449,428 and 603,475.

**Fix**:
1. Read what all nodes of a batch share once, and fold it into the set of steps that can still apply. When the set is empty, no node is asked.
2. Start the list at the first node that says yes. Everything after it is asked again when its turn comes, since a step may have changed the answer.
3. Keep the filter's fact narrow: "has rare data" let every shadow host through, "has a nonce" lets none (D25).
4. In Debug, list and dispatch every node, and fail when a step was for one the walk passed over.
5. When walks are merged, count every case that used to leave early, not only the case the merge is for.

**Takeaway**: **A list protects a walk from the steps it runs. With no step to run there is nothing to protect, so ask first and list from the first yes. And count the case that had an early return.**
