# Debugging: Count the cause of a rare crash, not the crash

**Date**: 2026-12-24
**Lesson**: A crash in one run of a thousand can have a cause in one run of nine. Get one stack with names, find what must have gone wrong before it, and count that.

**Why**: A race breaks something long before anything reads what is broken, and most of the time nothing does. The rate of the crash says how often it is read.

**What Happened**: 1 to 3 of 3,000 runs of tests/v8/oom418_memory_limit_test.zig ended with "Cannot create a handle without a HandleScope" on arm64, at a line that had just opened one (GitHub #1231). Two readings of V8's source gave two causes that were none. 1,800 runs under `ulimit -c unlimited` gave a core: the isolate's count of open scopes was 0 where it had to be 1, so somebody else had counted it down. V8's list of who may do that led to `Heap::InvokeNearHeapLimitCallback`, which opens a HandleScope and is reached from the threads of V8's compilers (15.7.112.43 src/heap/heap-allocator.cc RetryCustomAllocateLight). A counter in our callback, "on another thread than the agent's", read 91 of 800 agents at once. From there each question took ten seconds: which of V8's flags ends it, which script brings it most often, what a test has to do to be red.

**Fix**:

1. One core with names is worth more than a thousand rates. Build the one test file with its names (`zig build test-launch -Dtest-file=<file>`), run it some thousand times at a low priority with `ulimit -c unlimited`, stop at the first core, and read every thread's stack.
2. A stripped program tells more than it seems. The checks of a Debug C++ file carry its name and line as data: disassemble around the frame, take the address each check is given (`adrp`/`add` before the `bl`), and read the text and the two numbers there.
3. Ask what state the crashing line found, and who can have written it. Count that writer where it writes.
4. Leave the count behind as an assertion: memory_limit.zig checks the thread of the callback in Debug builds, and the test is red by name in 13 runs of 15, where the crash came in one of a thousand.

**Takeaway**: **If a crash is rare, look for the frequent thing under it. The test, the repair and the proof are all made on that.**
