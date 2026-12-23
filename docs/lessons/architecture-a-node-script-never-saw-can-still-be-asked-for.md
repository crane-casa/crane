# Architecture: A node script never saw can still be asked for

**Date**: 2026-12-22
**Lesson**: "No wrapper" says that script has not had a node, not that nothing leads to it. Before an algorithm frees a node that it made for itself, it asks whether anything else holds it.

**Why**: The standard's algorithms move the pointers of other objects while they run. A step that takes a node out of its parent leaves every live range that was in the node in that parent, and the parent may be a node that the algorithm made and means to drop.

**What Happened**: Lane ins653 (GitHub #861): `body.append(a, b)` puts the two nodes into a DocumentFragment, inserts that, and drops it. "Remove" step 4 had moved a range from inside `a` to the fragment. The fragment had no wrapper, so it was freed, and `range.startContainer` read freed memory. The range held a counted reference the whole time: the question that was asked was about wrappers, and it was right for every scratch node that no other object can point at. A test that only moved a range found it, on the way to a faster path for the same members.

**Fix**:
1. A maker drops its node by ending its own reference, and frees at once only what nothing else holds (`dom.node_creation.releaseIfUnwrapped`, `refcount.isHeldByAnother`).
2. When an algorithm makes a node of its own, list what the steps in between can point at it: live ranges, node iterators, a selection, a mutation record.
3. Test it with a range inside each argument, for each member that shares the algorithm, and read the range after a collection.

**Takeaway**: **Ask who holds it, not whether script has seen it.**
