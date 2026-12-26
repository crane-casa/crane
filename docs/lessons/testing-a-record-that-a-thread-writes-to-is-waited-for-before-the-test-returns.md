# Testing: A record that a thread writes to is waited for before the test returns

**Date**: 2026-12-25
**Lesson**: A test that gives the product a record of its own stack, and starts something that a detached thread ends, waits for that thread. Otherwise the thread reads and writes what the next test has put there.

**Why**: Some work leaves the loop's thread: the release of the allocator's memory after a critical memory-pressure notice runs on a thread that nobody joins, and says in the gate (`memory_pressure.Gate`) that it is done. In the product the gate is a part of the Browser. A test that wants to hold the release off makes a gate in its own frame.

**What Happened**: 3 of 32 copies of a test file, ten rounds each and a dozen side by side, ended with `panic: invalid enum value`, on arm64 only, and with another stack each time: the release thread switched on an enum in a frame that was no gate any more. Alone, and in the file's own order, the test always passed, because the thread was quick enough.

**Fix**: `defer gate.settle();` behind the gate's declaration. `settle` waits for the release that is under way.

**Takeaway**: **"invalid enum value" in a thread whose stack makes no sense is a frame that has ended. Look at what the test before it left running, and give each thing that a test starts its end in the same test.**
