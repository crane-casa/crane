# Architecture: A task that an engine posts to its embedder can be the request that it has no call for

**Date**: 2026-12-25
**Lesson**: V8 has no call that asks for a young collection. It posts a task that runs one, to the embedder's own task runner, and its contract leaves it to the embedder when a task runs: whoever keeps that task has the request.

**Why**: An engine's public API is its calls and also what it hands to its embedder: tasks, jobs, callbacks, allocators. Looking for a missing request among the calls alone finds "no", and that stood here for five weeks (architecture-blink-frees-no-host-memory-in-a-scavenge-only-jsc-paces-young-collections-by-host-bytes.md), though it named the task and the file that posts it.

**What Happened**: A page that made and dropped nodes was level with Chrome until it had kept some objects for a while. Then V8 let its young generation grow from 1 MB to 8, half a million nodes would have fitted between two young collections, and every collection was a full one: what the nodes hold outside of V8, or what stands behind their wrappers, came to V8's limit first (GitHub #1382). Counting showed that nothing in Crane's own work made the difference but when the collection came, and that a larger young generation did not help. V8 posts its young collection as a task when the young generation is 80 percent full (src/heap/minor-gc-job.cc); the task collects whenever it is run. Posted with the first object of each round (`--minor-gc-task-trigger=0`), kept by Crane's platform and run between two tasks once the page's objects hold 4 MB more, it took a text that is made and dropped from 1,530 instructions and 555 cycles to 1,253 and 304 (arm64, tasks of 20,000 nodes).

**Fix**:
1. When a request is missing from an engine's API, list what the engine gives its embedder to run or to answer, and ask of each who decides when.
2. Read what the thing takes for granted, in each version that ships and in the engine's main branch. This task is posted as non-nestable. In V8 15.7 and 16.0 it does no more than an allocation that fails; since December 4, 2026 it tells V8's C++ heap that no stack is live, so it may never run beneath script. Three weeks earlier the reading would have given another answer.
3. Know the thing by what its contract says of it (here the source location that every task is posted with), and have one test that fails by name when the engine changes that. What is not recognised goes the ordinary way.
4. Measure the pace against the engine's own limits, not alone: 8 MB looked as good as 4 for nodes made one at a time, and a page that copied trees still had every second collection a full one, for V8 lets a page grow by 8 MB before it marks, and a tree is told to it at once.
5. Count a turn that does nothing as well. Asking V8 how full its young generation is looked like reading a number. It gives its allocation areas back first: 5,000 instructions with the new ones, at each turn of a page that waits for a timer (30,000 for the turn). It is asked once for every 64 KB that script has made.

**Takeaway**: **Before you write "the engine has no way to", read what it hands you: the way may be a thing you already run for it.**
