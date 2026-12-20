# Architecture: A rendering-update step that reads geometry must wait for interest in it

**Date**: 2026-12-19
**Lesson**: A step of "update the rendering" that reads a box (the resize steps, an observer) lays a document out every frame, for every page the step covers. In Crane a document is laid out only when something reads its geometry ([ruling geo2-28]), so such a step must read only where geometry is already in play. That means the document is already laid out (dom.refcount's layout watch) or the page listens for the result.

**Why**: Blink, Gecko and WebKit lay every frame out anyway, so their resize steps compare a size they already have. Crane is headless: a page that reads no geometry builds no box tree. A step that asks the renderer for a box on every frame undoes that for every page it reaches. The geo2-28 test (tests/html/geo2_layout_on_read_test.zig) cannot see it when its page lacks the case: it has no iframe.

**What Happened**: Lane lazy635 made a child navigable's viewport its iframe's content box. The resize step then read every child Window's viewport on every rendering update, which laid out the PARENT each frame for any page with an iframe. The gates did not catch the cost. They caught it indirectly: two out-of-memory sweeps with iframes, which never read geometry, suddenly laid documents out while allocations failed. The integrator ruled [lazy635-22] (G2): read the container's box only when the parent is layout-watched or the child's Window has a resize listener. Every read of the child's viewport records the size a later resize is compared against. One edge is recorded in docs/deviations.md: a listener added and the iframe resized in the same task, with no earlier geometry read, fires nothing.

**Fix**:
- Gate on `html.layout_reads.documentLaidOut(element)` (the layout watch: some read laid the document out) or on a listener (`dom.event_listener_types.hasListenersOfType`).
- Make every read that observes the value record the baseline the step compares against (Window.childViewport).
- Prove it with a geo2-style test on a page that has the case (an iframe): the testing platform's `layoutPasses` stays 0 across rendering updates (tests/html/lazy635_child_resize_test.zig).

**Takeaway**: **Before a rendering-update step reads a box, ask whether the page has shown any interest in geometry. If it has not, the read is the one layout geo2-28 says the page never pays for.**
