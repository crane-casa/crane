# Testing: An Error That Is Caught Has Already Printed Its Call Stack

**Date**: 2026-12-27
**Lesson**: `catch {}` behind a call of std hides the error, not the call stack that std printed for it on the way; under the thread checker that print takes the calling thread most of a minute.

**Why**: Where the system answers something that std does not know, std goes through `posix.unexpectedErrno`, which in a debug build prints "unexpected errno: N" and the whole call stack before it returns the error. For a call stack the program reads its own debug information, once in each process, and that is what takes a program with the thread checker so long.

**What Happened**: "a worker whose start runs out of memory fails cleanly" waited 60 seconds for the page's `error` event and gave up, once, on a loaded arm64 host. It looked like a slow host or a lost event, and was neither. The thread that starts a worker named the worker's thread after the start (`thread.setName(...) catch {}`); a worker whose start fails has ended by then, the system answered ENOENT, and the page's thread was printing the call stack while its event waited in its queue. Two things told it: 59 runs fell in two groups, 39 of 7 to 11 seconds and 20 of 61 to 120, with nothing between, so something happened once or not at all; and each run that failed had exactly one "unexpected errno: 2" in its output.

**Fix**:
1. A thread names itself, first thing it does (`platform.spawnThread` with a name), so nobody touches a thread that has started but to join it (GitHub #1899).
2. Run the test many times beside a load and write down how long each run took, the good ones too.
3. Look at what the thread that waits does while it waits (`perf record -p <pid>`, or the debugger) before looking at who should have woken it.

**Takeaway**: **When a wait gives up, ask first what the waiting thread was doing: run times in two groups and one line of output that good runs lack are a caught error that printed its call stack, not a slow machine.**
