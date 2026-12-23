# Performance: Ask what a cost you remove was also doing: read the memory after the work too

**Date**: 2026-12-22
**Lesson**: A collection, a flush or a lock that is waste for its own purpose can have a second effect that somebody relies on. Before removing it, name every effect of the call, and say for each what it was worth.

**Why**: The purpose that a call was written for is in its comment. Its side effects are in the callee, and they show up in another column: here the instructions fell by a third, and the memory a page of workers holds rose by a factor of three.

**What Happened**: A worker's end stopped making four full collections, which had nothing left to finalize (GitHub #823). The memory pair then read 86 MB where it had read 16 after four workers at once. Nothing leaked: 200 workers one after another stay level, and a memory-pressure notice gives everything back. V8 keeps the pages of an isolate that ends in a pool of the process, for the next isolate to start on (`MemoryPool::ReleaseOnTearDown`). A collection that is asked for as "low memory" empties that pool of the isolate's pages first (`FreeCachesOnMemoryPressure`, heap.cc). So the four collections had also been dropping each worker's pages, and nobody had known.

**Fix**: Nothing was put back, because the second effect was measured too. With the pages dropped at each worker's end, the life of a worker that fills 16 MB takes 4,290 page faults instead of 165, and 4 ms of system time instead of 0.7. The pool is V8's design and Chrome's default. What the reading found besides is a defect of V8's own: its release task stops when it finds the pool empty, and pages that come in the next 12 seconds then wait until V8 frees another one.

**Takeaway**: **When you remove a call because its purpose is gone, read the callee for what else it does, and measure the column that effect is in, after the work as well as during it. Then decide about the second effect on its own numbers. If it is worth having, ask for it by name.**
