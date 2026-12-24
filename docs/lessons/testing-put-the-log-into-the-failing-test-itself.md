# Testing: Put the log into the failing test itself, not into a page made after it

**Date**: 2026-12-24
**Lesson**: When a Web Platform Test fails in some runs of a build, copy the test, add a log to the copy, and run it with both builds. A page that only does what the test seems to do can show nothing.

**Why**: Such a test fails by what the steps before it leave behind: a hover, a focus, a frame that is due. A page written to ask one question does not have them, so both builds answer alike.

**What Happened**: `long-animation-frame/loaf-first-ui-event.html` lost one subtest in half of the new build's runs and in none of the old one's. A page of my own, a click followed by a key, put both events into one frame in both builds, and I almost called the loss chance. A copy of the test with a line for each event and each entry of the observer took five minutes to write and named the cause in its first run: after the SECOND click on the same button the new build had drawn (`renderStart` 811), the old one had not (0). A change made for menus that a hover shows asked for a frame at every press, and the second click is the first one that changes nothing else.

**Fix**: Three steps, in this order. Count: the file 20 times with each build, which says whether it is chance (0 of 20 against 10 of 20 is not). Log: a copy of the file with `performance.now()` at each step, the events with their own times, and each entry of what the test reads; the last subtest fails with the log as its message, so that the runner prints it. Compare the two logs line by line: the first line that differs in kind, not in milliseconds, is the cause.

**Takeaway**: **The test that fails already has the state that makes it fail. Change nothing of it but what it says, and let the build that passes tell you which line is wrong.**
