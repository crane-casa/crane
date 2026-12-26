# Architecture: What runs between two tasks may take what the loop went on for

**Date**: 2026-12-25
**Lesson**: A loop's condition says that there is something to do, and the body takes it later. Whatever the body runs in between can end the page, and the thing with it.

**Why**: The event loop's drain went on for two reasons, a task in the queue and an input event, so its last branch was right to say: the queue is empty, so it is input that waits. The page's own scheduler (GitHub #58) became a third reason to go on, and has its own branch above that one. But the steps between tasks run first in each round. When one of them is a client's command that closes the tab, the scheduler's tasks go with the document, its branch finds none, and the last branch takes an input event that is not there.

**What Happened**: Every test of the scheduler was green, and so were the suites and the web platform tests: their pages have other tasks as well, and are left alone until they are done. A page of one line that always has a `scheduler.postTask()` task waiting ended the browser at the first tab that a client closed. It was a day on main, and in one nightly. Closing the recorded start pages of 43 sites at four moments of their load found it; one of them uses the scheduler (GitHub #1533).

**Fix**:

1. The branch asks for what it takes: no input event, and the drain is over.
2. The test ends the document exactly there, with a step in parallel that discards its tasks, for a task in front of all others and for one in its place. No luck, no page, no client.

**Takeaway**: **When a loop gets another reason to go on, read each branch of its body as if that reason had gone by the time the branch runs. And close real pages while they work, not when they are done.**
