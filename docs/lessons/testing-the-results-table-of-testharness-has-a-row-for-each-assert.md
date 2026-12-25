# Testing: The results table of testharness.js has a row for each assert, so a count of its marks hides a lost subtest

**Date**: 2026-12-25
**Lesson**: To compare two builds on a web platform test read the test's own names and their status, not the marks (`class="pass"`) of the page that testharness.js writes: each assert has one as well.

**Why**: testharness.js writes a row for a test and, folded up in it, a row for each assert that ran, with the same classes. A test that fails sooner runs fewer asserts, one that gets further runs more, so the sum of the marks moves with both. Where a change wins some tests and loses others in one file, the marks may rise.

**What Happened**: A script ran 1,082 files in the console from before a batch and in the one after it and counted `class="pass"`. It said 63,413 and 65,771 "subtests", and "no file lost any", and both stood in the batch's merge message. A new file of 19 tests that came out as 66 showed the error. By name it was 13,924 and 14,965, with 1,045 won and 4 lost, all four in one file that had the same number of marks more elsewhere (GitHub #1150).

**Fix**:
1. For a sum read the summary (`Found 19 tests`, `7 Pass`), or better the harness's own report where the runner gives one.
2. For a comparison read the rows that are right in `table#results`, not those of the tables in them, make a map of name and status for each build, and print each name that passed before and does not now.
3. Say of a comparison what it counted, and look once at one file by hand before the number goes anywhere.

**Takeaway**: **"No file lost any" can only be said by name. Print the tests that passed before and do not now, never a difference of two sums.**
