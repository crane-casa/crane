# Debugging: A test can fail for two reasons; read its log to the end

**Date**: 2026-12-23
**Lesson**: A failure that you can explain is not a failure that you have read. The first reason hides the second, and the second may be a leak on main.

**Why**: The launcher prints the error that ended the test and, before and after it, what the browser logged. Someone who looks for the cause stops at the first line that makes sense. What is left of the log is then "noise from the failure".

**What Happened**: A new test takes a node out of its tree in 41 ways. Its first run, at 7:47 AM ET, failed with "TypeError: Cannot set properties of null". One of the 41 ways was written wrong, and it was mended. The same log said, eight lines above, "20 node(s) released at the Browser's end, after the final sweep (held past every realm's end)". Nobody read that. An hour later the test failed again on the train's joined tree, now with the leak alone. It was taken for a new fault of the train, the lane told the integrator so, and the whole batch was held for a bisect. `range.surroundContents()` had kept its page in memory since the day it was written (GitHub #972). The old log had it all.

**Fix**:
1. Before you call a failure explained, list every `(err)` and `(warn)` line of that test's part of the log and give each its reason: `grep -a -A40 "^error: '<test>" <log> | grep "(err)\|(warn)"`.
2. When a test fails again after its repair, look in the first log for the new message before you look at what changed.
3. Before you say "this passed on the older tree", open that tree's log. Memory of a run is no evidence.

**Takeaway**: **Give every error line in a failing test's log its own reason, and quote a log, never the memory of one, when you say what an older tree did.**
