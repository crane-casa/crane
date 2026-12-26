# Testing: A -Dtest-file that names no file passes, having run nothing of yours

**Date**: 2026-12-22
**Status** (2026-12-22, commit 371b4c034, GitHub #761): the cause is fixed. A step that runs test suites now FAILS when `-Dtest-file` names a file none of its suites holds, and says which step does hold it or how the path is written. What stays true is the takeaway: a `-Dtest-filter` pattern that matches nothing still runs nothing and passes, so read the launcher's line for your own file.
**Status** (2026-12-26, GitHub #1751): the same was still so of `test-launch` with a file of `tests/browser`, which no step below `test` runs: it passed, having run 99 other suites. `test-launch -Dtest-file` runs the file's own program now, whatever step holds it, and nothing beside it.
**Lesson**: `zig build test -Dspec=v8 -Dtest-file=foo_test` exits 0 and runs no test of foo_test.zig: the option takes the path from the repo root (`tests/v8/foo_test.zig`), and a value that matches no file selects no file, silently. A green narrowed run counts only when the log shows the launcher's line for your file's own executable (`test_launcher: foo_test: ... PASS n`).

**Why**: `-Dtest-file` is compared with each suite's file paths as the configure walks the test directories. No match leaves every directory suite out and adds nothing in its place, and the steps that do not depend on the selection (the lints, the tools' and the src/ tests) still run and pass. The Build Summary then shows hundreds of steps and thousands of tests, and exit 0.

**What Happened**: Lane str652 wrote a script that took test names and passed them bare. Three pool jobs of 14 to 30 minutes ran under it: two ended in a lint's failure, which hid that no selected test was in the log at all, and the third was green with "562/562 steps succeeded; 2830/2841 tests passed" and none of the five files run. What gave it away was the job's own output that was missing: the files' recorded logs.

**Fix**:
1. Give the path: `-Dtest-file=tests/<dir>/<file>_test.zig`. In a script, check that the file exists before the job is queued (`[ -f "tests/$dir/$name.zig" ] || exit 2`).
2. Read the launcher's line for the file itself, never the Build Summary: `grep "test_launcher: <file>" log`.
3. For several files of one directory, use `-Dtest-filter=<pattern>` instead: one executable for the directory, compiled once and cached.

**Takeaway**: **A narrowed run is green only when its log names your test: exit 0 and a big total also come from a selection that matched nothing.**
