# Architecture: A weak node link passes the same liveness test as a counted hold

**Date**: 2026-12-19
**Lesson**: Before code reads a node through a weak native link (a `same_object.Link`: pointer plus slab generation), it applies the same liveness test a counted hold applies. The slot's generation must be unchanged and the node's teardown must not have begun. That test is `dom.node_holds.nodeStillLive`.

**Why**: The slab generation changes only when the node's storage goes. Two paths run a node's destructor before that happens:
- a realm's teardown, where `gc_integration.releaseOwned` defers the storage;
- the Browser's final sweep, which releases a node's NodeBase while its slot stays live.

So in the window between the destructor and the storage, the generation alone reads a torn-down node as live. A counted hold (`node_holds.Hold.stillHeld`) already checked `instance_lifecycle.isCleanupStarted` as well. A weak link that checked only the generation would read the node's freed state in that window.

**What Happened**: Lane lazy635 made the lazy-load observer (dom.lazy_load_observer) keep a disconnected img, video or audio as a target. An IntersectionObserver keeps observing a disconnected target, and Blink's lazy-load observers hold their targets weakly: "The observer may retain an observation after its weak target is garbage collected". This lets `new Image()` with loading=lazy, appended a task later, still load.

The targets were already weak links, which ifr1 had approved. DOM lifetime asked for node_holds or a traced edge, but both of those keep the node alive. That would hold every detached lazy img for its document's whole life, and Chrome holds none.

The integrator ruled [lazy635-9]: keep the weak link, and test it as a hold is tested. The test lives in ONE shared function, used by both.

**Fix**:
1. `pub fn nodeStillLive(node, generation)` in src/dom/node_holds.zig: the generation unchanged and `!isCleanupStarted`. `Hold.stillHeld` calls it.
2. The weak link's owner calls it before any read of the node. The lazy-load observer's `targetLive` does this in `observe`, `stopObserving` and `updateObservations`. A target that fails is dropped with nothing of it read.
3. Test it directly. Mark a held target's cleanup started (`instance_lifecycle.markCleanupStarted`), run the check, and assert the target was dropped and none of its steps ran. Then restore the flags with the lifecycle setters, so the element's real teardown still runs in full under std.testing.allocator (tests/html/lazy635_img_lazy_load_test.zig).

**Takeaway**: **A weak native link to a node is read only after `node_holds.nodeStillLive`: generation AND teardown-not-begun. The generation alone misses a node whose destructor ran while its storage stays.**
