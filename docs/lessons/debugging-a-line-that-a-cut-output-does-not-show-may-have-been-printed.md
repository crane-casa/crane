# Debugging: A line that a cut output does not show may have been printed

**Date**: 2026-12-25
**Status** (2026-12-25, GitHub #1435): the report says now how many lines it leaves out, at the place where they are missing, and names the file that has them all. Until you have read that file, a line that you do not see is still no evidence.

**Lesson**: The test launcher prints the last 40 lines of a test that failed and says nothing of the rest. Read the whole log before a missing line rules anything out.

**Why**: A reading of the code says which message a cause would leave. When the message is not there, the cause is given up. Where the tool cuts what it shows, the message may have come all the same.

**What Happened**: An out-of-memory sweep left a frame's NavigateEvent behind in one run of seventeen (GitHub #1289). The code gave a cause: a list that was full and could not grow, for which it logs a warning. No failing run showed the warning, so the cause was given up, and a print was put at every way out of the event's making. None of the prints came either. The report shows the last 40 lines, the test prints more, and what was looked for stood above them. In the launcher's own log each of the bad runs had the warning, just before the event was lost.

**Fix**:

1. `test_launcher <program> --out=/tmp/x.jsonl "--filter=<test>"`, then read `/tmp/x.jsonl.log`. A gate's run leaves it as `tmp/test-launch/<suite>.jsonl.log` in its mirror.
2. Let a probe print one line that must come, and look for that line first.
3. A test that passes has no log at all: end the probe's test in an error (testing-the-launcher-keeps-a-tests-output-only-when-it-did-not-pass.md).

**Takeaway**: **Silence is evidence only in an output that shows a line you know was printed.**
