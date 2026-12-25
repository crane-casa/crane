# Architecture: A question that compares with the last answer is spent by the first read

**Date**: 2026-12-24
**Lesson**: `LayoutSource.styleChanged` says whether a style is another one than the layout was *given* last, not than its boxes are *made with*. A pass that reads a node's style for some other reason takes the answer with it, and the node's own report then hears that nothing changed.

**Why**: The mark is cleared where the style is handed over (`ElementStyle.layout.answered`), because that is the one place that every reader passes. For a node with a box the two are one: the pass reads its style only to compare it with the box's, and does so at once. A node without a box (`display: none`, `display: contents`, a slot) has nothing that it is compared with, and is read by others: a child's report asks each element above it what it shows, an insertion asks the siblings before it.

**What Happened**: A slot's change of colour had the level around it generated again, for thousands of slots at each change of a theme (GitHub #1121). The repair asked `styleChanged` first, as a node with a box does. Of 368 tests of the engine that were run by name 367 passed, the one that did not is a random one, and six random tests of the layout failed: a child of the slot was told of first, that report read `display: none` from the slot and rightly did nothing, and the slot's own report was told "not changed". Its children's boxes stayed. The lane that knew the file had warned of it ("a change from none to contents must still come through"); I had answered that the mark would say so, without asking who clears it.

**Fix**:
- The pass asks once for each node without a box, before it reads its style for anything, and keeps the answer (`incremental.zig`, `unboxedMoved`). Both the walk up from a child and the node's own report go through it.
- The test that holds it tells of the child before the slot and after it (tests/html/bst598_component_layout_test.zig); before the random tests nothing named had that order.

**Takeaway**: **Before you rely on "changed since", find out who sets the mark back, and list everyone who does. If a reader with another question can, ask before it and keep the answer, or compare with what the thing was made of.**
