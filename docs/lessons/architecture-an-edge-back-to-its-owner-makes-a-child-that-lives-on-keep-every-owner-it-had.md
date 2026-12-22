# Architecture: An edge back to its owner makes a child that lives on keep every owner it had

**Date**: 2026-12-22
**Lesson**: Tie a child to its owner in both directions only when the owner made the child. When the child is somebody else's object that the owner merely names, the edge back keeps the owner for as long as the child lives, with everything the owner holds.

**Why**: The binding ties a [SameObject] child's wrapper to its owner's by a private property each way. The edge from the child to the owner is right for `el.classList`: the list reads and writes its element, and a page can keep the list and drop the element. `MutationRecord.target` has the same extended attribute and got the same two edges, but the record did not make its target: the page did, and the page keeps it.

**What Happened**: Reading `record.target` once wrote a property on the element's wrapper that named the record. The record names every node it removed. So a page that emptied an element it goes on using, and read `target` in its observer, as every page does, kept the whole removed subtree in memory until the next record of the same element was read (GitHub #804). No test saw it: the tests held the element, the record or neither, and never asked for the record to be gone while the element stayed. It was found while counting instructions, not while looking for a leak: each first read wrote two properties, 4,500 instructions, for an answer the record already had in its hand.

**Fix**: Three [SameObject] attributes in the whole IDL answer a node, and each owner holds that node natively and names it to the collector (`traceHeldNodes`). A node has one wrapper, so the same object comes back without a cache. Codegen lists the three (`same_object_children.held_nodes`) and writes neither the cache nor the tie. The test holds the child, drops the owner and asks that the owner is gone (`tests/v8/evt657_r7_same_object_nodes_test.zig`).

**Takeaway**: **For every edge, write down which end lives longer. If it is the child, an edge back to the owner is a leak: test it by keeping the child and asking for the owner to be collected.**
