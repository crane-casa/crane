# Performance: What a row keeps alive is part of what it counts

**Date**: 2026-12-23
**Lesson**: A loop that keeps everything it makes to the end counts other things than one that drops it as it goes: each collection walks the whole of it, and in Crane the end of the process frees it. Count the suite's own row as it stands beside the row you wrote for it, and say of each which of the two it is, before you say that a row is over a browser's.

**Why**: A small row is written to take one part apart, and what lives is not in its name. What it says is right for the page that keeps thousands of components, and wrong for the one that shows one and drops it. The two want different work: the first pays for the collector's walk and for memory, the second for the steps and the teardown.

**What Happened**: Lane ins653 (GitHub #653) counted slot assignment with a row of its own, one component a turn. Each slot that was signalled waits for the microtask at the end of the script, and holds its component: so all 48,000 stayed. It said 1.37 to 1.48 of Chrome 160's instructions, and that was reported. The suite's dom.slot-assignment, counted as it stands - samples of a thousand, whose signals are delivered in between - was at 0.93 in one run and 1.07 in the next. With 12,000 turns in place of 48,000 the own row had said something else again, because hosts die in a full collection only and that many saw few.

**Fix**:
1. Put the suite's row into the counting page as it stands, with its samples and its `await`, and count that first.
2. For a row of your own, read how many full collections a run has and what each finds, and count at two sizes: when the figure for one turn moves with the number of turns, what lives is in it.
3. In a browser compared with, start-up moves by 50 to 100 M instructions between runs: a row of 1,200 instructions wants a million turns, not a quarter of one, before a tenth means anything.

**Takeaway**: **Name what a row keeps alive before you compare it, and count the suite's own row as it is.**
