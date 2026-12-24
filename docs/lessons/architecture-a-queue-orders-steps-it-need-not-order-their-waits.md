# Architecture: A queue orders steps, and need not order what they wait for

**Date**: 2026-12-24
**Lesson**: Where a specification runs steps one after another on a queue, and one of them waits for the network, let the steps that have nothing to do with that wait go by it. Say first in which order the results stand afterwards, and hold the two orders together with a model and random sequences.

**Why**: A queue of a specification is there so that no two steps see the shared state half changed. That needs their order, and no more. A wait in the middle of a step makes a rule of its own that nobody wrote: whoever comes later waits for a server that has nothing to do with it, and for ever if that does not answer.

**What Happened**: HTML has one session history queue for a tab. A frame that goes back waits there for its page (GitHub #1007), so another frame's next page, which had been loaded long ago, was not shown, a new frame stayed at `about:blank`, and a reload asked for nothing. Chrome and Firefox do not wait, but have each frame's page numbered after the step that was left: the user's Back does nothing then. The tempting repair, to run the waiting steps at once, gives their order. What was wanted is that of the queue without its wait.

**Fix**:
1. An item that waits for pages of frames alone steps aside (`TraversalQueue.stepAside`): what it does to the history is done, the step is the new one, and the frames whose pages are to come are "late" (`JointHistory.lateEntry`): they go on reading the entry of the page that they show.
2. An item says what it lets by (`Item.lets_by`), by the frames that both have to do with. What it does not let by waits as before: the tab's own traversal and reload pass nothing and are passed by nothing.
3. The order is written down before the code (docs/deviations.md, two rows): what is shown meanwhile is a step after the one gone to, and the page that is still on the screen stays one ahead of it.
4. A model of a few lines says what the window shows after each action, and 3,000 random sequences of 24 actions compare it with the history (tests/html/navigation/bugs808_late_frames_test.zig). It found three faults that ten hand-written cases had not, and one of its own.

**Takeaway**: **Ask of every wait on a shared queue who waits with it. If the answer is "everything that comes later", the queue orders more than it has to: let by what shares no state with the one that waits, and write down the order that this leaves.**
