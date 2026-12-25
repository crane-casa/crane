# Testing: A suite that is run once counts luck: repeat what changed

**Date**: 2026-12-25
**Lesson**: When two runs of another project's suite are compared, repeat each test whose result differs, on both builds, before it is counted as repaired or as broken.

**Why**: One run gives one answer per test. A test that fails nine times in ten passes in one run of ten, and is then reported as repaired; the next run "breaks" it again, and the change in between is suspected.

**What Happened**: Playwright's own tests (1,377 of them) were run once on each build of Crane, and the failures compared. "should reject all promises when page is closed" passed in the run after its repair and was reported as done (GitHub #1346). Run thirty times it failed 27 times: the repair was right for a command that waits, and the test's command runs. "should intercept network activity from worker" had passed in one run, failed in four, and passes 2 times of 30 (GitHub #1472). Three tests of `setStorageState()` failed in one run and passed in all others, which looks like a busy machine; repeated, 4 of 160 failed, and what they had found was that IndexedDB loses data (GitHub #1471).

**Fix**: `--repeat-each=30 -g <the tests that differ>` on the old build and on the new one. It takes a minute. A test that gives both answers on one build has a race under it, in the product or in the test, and is written down as one.

**Takeaway**: **A result that differs between two runs is a question to ask thirty times, not an answer. The rare failure is the one worth most.**
