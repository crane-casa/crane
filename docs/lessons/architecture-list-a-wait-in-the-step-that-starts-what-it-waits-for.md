# Architecture: List a wait in the step that starts what it waits for

**Date**: 2026-12-23
**Lesson**: Register who waits for an event in the same step that starts what the event ends, never in a second command after it.

**Why**: Between two commands to another thread anything may run there: the thing itself, to its end, and what it started.

**What Happened**: `BrowserHost.navigate()` sent one command that began the navigation and, once that had returned, a second one that listed the caller's wait for the load. On a busy machine the page had loaded between the two. When its load event had queued a script that never ended, the second command was never read, and the caller waited for ever (GitHub #1037). The tests met it once in many runs.

**Fix**: The wait is made before the command and handed to it, and the command lists it in the step that begins the navigation. The test does not wait for a busy machine: it gives the caller's thread an allocator that sleeps before each allocation, so that the second step comes late every time.

**Takeaway**: **A wait that is registered after the start is a race; make it part of the start, and test it with the caller held back.**
