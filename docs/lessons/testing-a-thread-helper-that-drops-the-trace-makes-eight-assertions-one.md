# Testing: A helper that runs a test on a thread and drops its trace makes eight assertions one

**Date**: 2026-12-23
**Lesson**: "Expected 0, found 5000" came from two causes in one test, and the log could not say which line had failed: the helper that runs the body on a thread of its own printed the line of its caller.

**Why**: Zig's error return trace belongs to the thread that returned the error. `refcount_holders_helpers.onFreshThread` handed the error to the test's thread and returned it there, so the trace began at that return: one frame, the test's name. `edges_node_holders_helpers.onFreshThread` prints the thread's own trace before it ends (lane flakes9 had found the same); the other copy of the helper did not.

**What Happened**: The storage of dead events was to go back to the heap after the next collection, on an idle turn and at a critical memory notice (GitHub #650), and one test asks "nothing rests any more" after each of eight steps. It failed. The slices of a big round were a cause that explains the number, and was repaired (6a4a02f6c); three lanes were given the id before the repaired tree had run. The next run failed with the same words: a storage that is let go of left the list of those that anybody empties, and kept the count by which the next dead fill it (1695dd511, 26aebc5f0). Whether the first run had met the first cause or the second cannot be read from its log.

**Fix**: The helper prints the trace of its thread. For a cause that is only supposed: write the smallest test of it, see it red, then repair. An id goes to others when the repaired tree has run.

**Takeaway**: **When a test's body runs on another thread, its trace has to be printed there; and a number that fits a cause is no proof of it: a test of its own is.**
