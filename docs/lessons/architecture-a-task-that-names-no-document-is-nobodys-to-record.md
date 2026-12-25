# Architecture: A task that names no document is nobody's to record

**Date**: 2026-12-24
**Lesson**: Whatever keeps a record for each task by the task's document - its time, whose script ran, whether an update of the rendering is due - says nothing about a task that names none. Such a task often gets its document in the middle: a navigation's makes one and parses it, an input event's finds the element it hits. Open the record there, and close it where the task ends.

**Why**: In the standard every task on a window event loop has a document. Crane has tasks without one for a reason: the document that a navigation's last task is of when it is queued goes in that task, and the loop drops a task whose document has gone, so the navigation would wait for good (src/html/navigation/apply_history_step.zig `JobTask`, [ruling queuetask1-1]).

**What Happened**: A page with a `srcdoc` frame whose script takes 60 ms had a long animation frame with that script in it and `blockingDuration` 0, where Chrome says 12 (GitHub #1212). A script that runs while no animation frame is open records its own time, so the same frame gave the right number in a page that had changed nothing, and in the first two tests that were written for this. Only a page with an update of the rendering still to come showed it.

**Fix**: `script_timing.beginDocumentTask(document)` and `endDocumentTask`, which an input event had for the same reason, around the parse that the task does for the new document (src/html/scripted_parser.zig `parseHTMLWithScripting`, which a page, a frame and a popup go through). The page's own document had the same gap: with 70 ms of its scripts in one task, a page was told of nothing in 11 launches of 12, and of all of it in the one where its bytes came later.

**Takeaway**: **When a task is queued without its document, look for everything that the loop does for a task's document, and do it where the document is known. And see that the red fails in the case that the issue describes, not only in one beside it: here it did that at the third attempt.**
