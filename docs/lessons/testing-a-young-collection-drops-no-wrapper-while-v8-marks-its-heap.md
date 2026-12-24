# Testing: A Young Collection Drops No Wrapper While V8 Marks Its Heap

**Date**: 2026-12-24
**Lesson**: A test that says how much a young collection found dead has to stay under the growth at which V8 begins to mark its whole heap, eight megabytes and the young generation after a full collection, and count the wrappers that are left.

**Why**: V8 marks its old generation a little at a time, between other work. While it does, a young collection takes every wrapper with a traced reference for one that lives: what it drops then, the marking might already have passed. Such an object grows old, and waits for the full collection at the end of the marking. When the marking begins depends on what V8 is told: its own growth since the last full collection, and the DOM's bytes (runtime.gc.ExternalMemory), which count for the same limit.

**What Happened**: A test of the steps in which dead trees are freed (GitHub #758) dropped 300 copies of 35 KB, made young garbage, and asked how many of them the first step had left and what the figure said of them. It passed for a week. Then forty of the copies were neither freed nor foretold, on two hosts, each time. Three guesses went wrong: too few samples in the estimate, a collection that did not come, a bound on nodes. A line printed for each release showed the dead wrappers that the collector had handed over: 260 of 300. Ten megabytes had been told since the test's own full collection, and V8 was marking.

**Fix**:
1. After `TestUtils.gc()` make and drop less than eight megabytes, the DOM's bytes among them, before the test asks what is dead.
2. Count what is left with the engine's own number (`engine.diagnosticCounters`, `node_wrappers`), and hold the code to what the collections found, not to what the script dropped.
3. Print what the collector hands over before you doubt what is done with it.

**Takeaway**: **"Dropped by script" and "found by a collection" are two numbers while V8 marks: count the second.**
