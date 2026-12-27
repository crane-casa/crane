# Testing: Count What a Test Runner Listed Against What the Files Hold Before You Compare Two Runs

**Date**: 2026-12-27
**Lesson**: Node's test runner with `--test-force-exit` loses the end of a file's report, so two runs of one program can differ by dozens of tests that nothing in the program changed.

**Why**: With `--test` Node runs each file in a process of its own and reads its report through a pipe. `--test-force-exit` has that process exit as soon as its last test is done, with whatever of the report is still on its way. The runner takes what came for all there was: its totals are smaller, nothing fails, and the exit code is the same.

**What Happened**: chrome-devtools-mcp 1.17.0's own tests need the flag, for their browsers keep the process alive. Five runs, each with another build of Crane, listed 2,380, 2,404, 2,377, 2,399 and 2,355 tests. The last one, of the build under test, had 49 fewer than the longest: whole groups were gone, most of them of files that never open a browser (`CssFormatter`, `cli`). Asked again by the same runner one of these files listed 16, 32 and 39 of its 62 tests. As a process of its own that writes its report to a file it listed 62 of 62 three times, and all 49 passed.

**Fix**: Compare test by test, by name, and treat "absent from one list" as a third answer beside "passes" and "fails". Ask the absent ones again without the pipe: `node --test-reporter=spec --test-reporter-destination=<file> --test-force-exit <one test file>`, with no `--test`.

**Takeaway**: **A test that is missing from a run's list has not passed and has not failed. Compare the lists before the totals, and look for what cut the list before you look at the program.**
