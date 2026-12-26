# Architecture: What a question makes and keeps goes back when memory is short

**Date**: 2026-12-25
**Lesson**: Crane lays a page out when somebody asks where something is. The boxes are an answer kept for the next question, and nothing took them back before the document's end.

**Why**: In a browser that draws, the layout is what is on the screen, so none gives it back at a notice of low memory, and it had no line in Crane's list of what goes either. Here it is a cache. Who fills it does not always mean to: since GitHub #1278 a box that its user can scroll takes the focus, so whether an element is focusable may be a question about its size. The accessibility tree asks that of each element.

**What Happened**: A snapshot of a page of 22,000 nodes with one scroll container left 4.7 MB behind it, after a full collection and a critical notice too: 26.6 MB became 30.6 (GitHub #1529). The names in the tree had changed in the same batch and were the first suspect; `malloc_history` with the stacks of what lived named one block, the list of the boxes, and who had asked for it.

**Fix**:

1. The layout protocol has `releaseLayouts`: the boxes, the lines and the working storage of a document go, and how far it is scrolled stays, for no layout makes that again.
2. A critical notice of low memory calls it for all documents, and the event loop for each that nobody has asked about for 30 seconds. The first form waited for a loop that had nothing to run for so long, which a page with a clock in it never has: for what is kept for a question, the time since the last question is the measure, not the rest of the page.
3. The test counts whole layouts: none for a second question, one for each document behind a notice, and none for whoever only waits for a change.

**Takeaway**: **Who keeps an answer for the next question says in the same change when it goes back, the critical notice at the least. And before you look for a leak among names, ask which live block is the largest and who made it.**
