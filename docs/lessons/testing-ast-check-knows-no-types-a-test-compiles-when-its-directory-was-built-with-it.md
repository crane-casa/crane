# Testing: ast-check knows no types: a test compiles when its directory has been built with it

**Date**: 2026-12-23
**Lesson**: `zig ast-check` reads a file's syntax and its names. It does not know whether a call returns what the next line takes, whether a value is known at compile time, or whether a slice is a constant one. Only a build of the test's directory says that a test compiles.

**Why**: A lane compiles nothing on its own machine, and a test directory is one program of some 5,000 tests that takes ten minutes in the pool. So a new test file is formatted, passes `ast-check` in a second, and is committed as done. The build that would refuse it is the next one that anybody runs, and by then it is somebody else's.

**What Happened**: Lane node650, December 23, 2026. A test file of tests/v8 went into a train with three errors: a wrong escape, a constant slice given to a pointer that writes, a wrong type of an index. The compiler names one at a time here, so the train's build found them one after the other, at 4:50, 5:17 and 5:23 AM ET, a build of ten minutes each time, and every other lane's tests of that directory waited. Two hours later the same lane's own run of tests/html found two more in another new file: a function that worked at compile time was called at run time. `ast-check` had passed all five.

**Fix**:
1. Before a new or changed test file is called written, build its directory with it: `zig build test -Dspec=<directory> -Dtest-file=<file>`. That is also the red run, so it costs nothing that would not have been paid.
2. After an error, build again: the next one was hidden by the last. The file compiles when a build says so, not when the named line is repaired.
3. A red whose log says `error:` with a file and a line is the compiler's and no red test. Read for the name of the failing test.

**Takeaway**: **Say that a test compiles only when a build of its directory has said so: `ast-check` passes a file that no compiler would take.**
