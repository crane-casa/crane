# Architecture: What was asked of something goes with who asked it

**Date**: 2026-12-25
**Lesson**: A box keeps the question that its parent asked it (which baseline, how much room) beside its answer, so that the same question is answered from memory. When the box is put into another parent, "lay it out again" is not enough: until the new parent asks, the old question is still there, and whoever lays the box out in between answers that one.

**Why**: The fast path of a layout does not compare the question. `passUnchanged` (block.zig, GitHub #1048) passes the children that did not change after a look at four words of each, and rests on one fact for the fifth: a parent that asked its children for the first baseline has only children that were asked for that (`More.asked_inside`). A new parent has asked nobody, and says "first" by its default. The kept child was marked, which would have saved it, but a mark is gone as soon as somebody lays the child out: its own change did, before the new parent came to it.

**What Happened**: `display: contents` became `grid` in an inline-block, and the text in its child changed in the same batch (GitHub #1276). The child was asked for the baseline of its last line again, as in the inline-block, and the grid took it for one that did not change. A Debug build stopped at the check in that loop, in one run of the random rounds; a release build had a line of 32 px where 42 were right, until something else laid it out again. The rounds had passed for a day, and 38,400 more with other seeds passed without the fix: the order (the child's own change, then the new parent) is rare. So the fix rests on a small test of that order, and not on rounds that pass.

**Fix**:
- What puts a box into another one says so in one place (`Tree.putElsewhere`): it is marked, and what the box before asked of it is set back to what a box says that nobody asked.
- The check in the loop stays: it found this where no picture of the page would have.

**Takeaway**: **Where something keeps the question beside the answer, whoever takes it over must clear the question too, not only mark the answer as old: the mark goes with the next answer, whoever that was for.**
