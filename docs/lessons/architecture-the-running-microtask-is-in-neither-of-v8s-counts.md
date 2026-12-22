# Architecture: The running microtask is in neither of V8's counts

**Date**: 2026-12-22
**Lesson**: To know whether anything entered V8's microtask queue since a moment, add up what waits, what has finished AND the one that runs; and know that V8 still says it runs microtasks while its completed callbacks run, when none does.

**Why**: Crane gives V8 one microtask for a run of the host's own (GitHub #658): the next of the host's may join the run only while nothing else was queued after it. No API tells the host that script queued a promise job. V8 has two numbers that say it: how many microtasks wait in a queue, and how many it has finished (`MicrotaskQueue::size_` and `finished_microtask_count_`, whose offsets the library exports for its own builtins). Their sum rises by one for each microtask queued - except for the one V8 is running: the builtin takes it out of the ring before it calls it, and counts it as finished after it returned.

**What Happened**: Read as the plain sum, the count falls by one when a microtask starts and rises again when it ends. A host microtask queued from inside another one then reads a number that a promise job queued a moment ago had already used up, and joins a run that is no longer the last thing in the queue: it runs before that job. Three facts have to be put together:

1. In flight: add one while `IsRunningMicrotasks()` is true.
2. Not after the last one: V8 leaves that flag true while it calls the completed callbacks, and there nothing is in flight. Crane's own callback, which is the first, says so (`drained`).
3. A termination deletes the ring, and the microtask it ended is never counted as finished: every run is over, whatever the sum says.

The mistake cannot be seen in one queue of one kind of microtask, where everything joins and the order is right either way.

**Fix**: `microtasksEntered` in `src/runtime/engines/v8/v8_wrapper.cpp`. The test compares the order of thousands of nested microtasks of every kind (queueMicrotask, promise jobs, mutation observer deliveries, realm and agent microtasks) with a plain array used as a queue, in a page and in a worker (`tests/html/evt657_r6_microtask_order_test.zig`), and counts that runs form at all (`tests/v8/evt657_r6_microtask_run_test.zig`). Each of the three facts was taken out once and had to fail a test. Without the first, both order tests and two engine tests fail; without the second, a microtask queued by a completed callback runs in the wrong place; without the third, what an abort left behind runs.

A fourth correction, dropping an exception that a native step left pending, was taken out too, and nothing failed. V8 drops such an exception itself as it enters JavaScript, and every step that followed the throwing one in the test ran script or asked nothing. Now the test's native steps ask V8 whether an exception waits.

**Takeaway**: **A count kept by somebody else means what its code does at the moment you read it, not what its name says: find out where the thing being done now is counted, and take each correction out once to see a test fail.**
