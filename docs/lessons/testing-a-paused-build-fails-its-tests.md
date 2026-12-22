# Testing: A build that is paused fails its tests

**Date**: 2026-12-22
**Lesson**: Never stop (SIGSTOP) a `zig build` that runs tests for more than a few seconds.

**Why**: Zig's build runner gives a test process that says nothing a limit, and the clock goes on while both are stopped. When they continue, the runner sees minutes of silence.

**What Happened**: The builds of one host were stopped for six minutes to let its disk catch up. Two test programs of a merge train's gate then ended with `test runner failed to respond for 6m4.403s`, and the gate had to run again.

**Fix**: Pause compiles only, or do not pause: close the host to new builds and let the running ones finish.

**Takeaway**: **A paused process loses no work, but whoever waits for it may already have given up.**
