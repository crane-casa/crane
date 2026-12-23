# Workflow: test-verify builds only the program that a file's tests are in

**Date**: 2026-12-23
**Lesson**: To run the tests of one source file of a small module many times, let `zig build test-verify` build its
program, and launch the program yourself.

**Why**: `-Dspec=platform` with a filter builds every test program of the area, and then runs nothing in all but one of
them. `test-verify -Dverify-files=<the file>` builds only the programs whose modules hold the file.

**What Happened**: The tests of `tests/wpt_runner/wpt_server.zig` were wanted a thousand times at one commit, within half
an hour. `test-launch -Dspec=platform '-Dtest-filter=*wpt_server.test*'` was still building after 25 minutes.
`test-verify -Dverify-files=tests/wpt_runner/wpt_server.zig` was 8 steps and less than a minute. The layout's 176 tests
(`src/platform/kit/html_layout/*_test.zig`) went the same way from half an hour to a minute and a half from edit to
result.

**Fix**:

1. `zig build test-verify -j2 -Dverify-files=<file>,<file> --verbose > build.log 2>&1`. `--verbose` prints the launcher's
   command line: the path of `test_launcher` and of the program.
2. Launch that program: `<test_launcher> <program> --name=x --batch=1 --alone-runs=0 --launch-seed=random --timeout=300
   --out=<file> --timings=<file>`, with `--filter=` for some of its tests.
3. Where the verify run itself is long (random rounds, ten times in one process and five times alone), end it once the
   program is built.

**Takeaway**: **A filter chooses what runs, not what is built: for a small module, `test-verify -Dverify-files` is the way
to build one program.**
