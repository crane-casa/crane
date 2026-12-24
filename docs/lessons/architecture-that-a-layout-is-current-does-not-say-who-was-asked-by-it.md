# Architecture: That a layout is current does not say who was asked by it

**Date**: 2026-12-23
**Lesson**: "Is there anything new for whoever waits?" was answered with "is the layout current?". Script that changes a box and reads it in one task makes the layout current, and nobody who waits has heard.

**Why**: A cached result has many readers. Its state says whether the next reader has work to do; it says nothing of which reader saw which result. As soon as one of them waits to be told, the question is not "is it current" but "is it the one that you saw", and that needs the result to have a name.

**What Happened**: #59 asks, at the end of a task, whether an update of the rendering has anything to do. For ResizeObserver, IntersectionObserver and lazy loads the renderer got a new question, answered by yes or no: is the document's layout current. Every page of the lane's own test passed. A test of another lane, whose observer's callback changes a second observed box, went silent: the update's second gather had laid the box out, so the layout was current when the task ended. `box.style.width = '60px'; box.offsetWidth` in one task would have gone silent in the same way, on every page that measures what it writes.

**Fix**: The question returns a number that no earlier layout of the document had, or 0 where a read would lay it out first (platform.currentLayout). The observers' steps keep the number that they were asked by (html.layout_reads.asked), and the end of a task compares. The first question of an update counts, not the last: what changes between two askers is news for the first.

**Takeaway**: **Whoever waits to be told of a change must keep the name of what it was told last. A flag that says "up to date" belongs to the cache, and any other reader may set it.**
