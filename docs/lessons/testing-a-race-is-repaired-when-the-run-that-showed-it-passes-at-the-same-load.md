# Testing: A Race Is Repaired When the Run That Showed It Passes at the Same Load

**Date**: 2026-12-27
**Lesson**: A red test of my own proved one cause of a race. The run that had shown the race still failed, because there were two.

**Why**: A race between two threads can have more than one way to go wrong, and a deterministic test pins the one that was thought of. Gates run that test and never the client's.

**What Happened**: Playwright's "should clear upon cross-process navigation" failed 7 of 150 at eight at a time: a session on a worker outlived its page (GitHub #1967). The cause that I found was real: the session ended with the worker's thread, however long that took. It had its red test, its repair and green gates on both systems, and the merge was written. Then the same Playwright run failed 12 of 150. The page's thread writes its own events to the client's queue, the DevTools thread the detach, and nothing ordered the two.

**Fix**: Run what showed the race again, with the same number at once, before the papers are written, and count: 300 of 300 now. The second red test makes the DevTools thread late by giving it 400 commands, so that it fails every time. The page half's link holds what it has to say of a commit until the DevTools thread is through with it (outbound.zig `SessionLink.hold`).

**Takeaway**: **A race is repaired when the run that showed it passes as often as it failed, at the same load. A green gate says only that the cause you thought of is gone.**
