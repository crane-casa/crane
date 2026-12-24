# Testing: Let the New Oracle Pass on the Old Code First

**Date**: 2026-12-23
**Lesson**: Before you rewrite something, run the random test that will judge the new code on the code that is there.

**Why**: A random walk against an oracle finds differences, not faults. If the oracle was written for the new code, a difference can be a mistake of either, and the easy answer is
to bend the oracle.

**What Happened**: The session history wrote every document's view after each change, and was to write a view when it is read (GitHub #943). The walk, 400 seeds of 60 changes
each, compared every view with one written whole from every entry, by the definition. It passed on the old code (wpt-results/lanes/str652/943-evidence/
red-943-597abc677.log), whose views many tests and WPT files had judged. On the new code seed 90 failed, and the old run said where to look: the two histories agreed, so the walk had
met something that the old code never showed it. It was a frame with no entry at the step: the old code dropped its view, the new one keeps it. The older random tests found a
real fault in the same run, a frame that was entered twice.

**Fix**: Write the oracle from the definition, not from either implementation. Run it on the old code, keep the log, and only then write the new code. When a seed fails later, ask
first what the old code did there.

**Takeaway**: **An oracle is right once it has judged code that you did not write for it.** Its green run on the old code belongs with the red run of the test that the change is
for.
