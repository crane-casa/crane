# Testing: A wait for the engine's own full collection allocates what dies old, or a young collection takes it all and the wait never ends

**Date**: 2026-12-22
**Lesson**: A test that allocates until the engine has collected fully by itself must keep each allocation until it has left the young generation; garbage dropped at once is freed by young collections, and V8's full-collection limit is then reached only when it happens to be close.

**Why**: V8 collects fully when what it counts reaches a limit set at the last full collection: up to four times the heap that one kept, by a factor V8 works out from its own TIMED collection speed (V8 15.7.112.43 `src/heap/heap-controller.cc`, `MemoryController::GrowingFactor`). It also runs a young collection for every 64 MiB of ArrayBuffer memory that young objects hold (`src/heap/heap.cc`, `Heap::AllocateExternalBackingStore`). A limit less than 64 MiB away is reached and one further away never is, so the same loop takes 2 s or 300 s by how slow V8 found itself some collections ago: a load-dependent timeout with no clock in the test.

**What Happened**: GitHub #754. Three files in tests/html looped `junk = [new ArrayBuffer(1 << 20)]`, up to 100,000 times, until two full collections had run. One case ran the loop in each of eleven error reports: 1.2 to 2.6 s on an idle host, 42 to 283 s on a busy one, and once past the 300 s limit. The first guess was a marking that could not finish without a helper thread or an event-loop task. Counting both kinds of collection per report ended that in one run: a stuck report showed 100,000 buffers, no full collection and 1,562 young ones, which is 100,000 / 64. V8 runs no young collection of its own while a full marking is under way, so no marking had started. The same loop was stuck on an idle host with 32 MiB of live objects on the page, which made a red test that needs no load.

**Fix**:
1. Count young collections beside full ones in any wait like this (`minor_gc_count`, `full_gc_count` of `engine.diagnosticCounters`). The pair says which of the two is happening; the full count alone says only that it is slow.
2. Let an allocation go only once two young collections have run since it was made: it is old by then, and only a full collection frees it. The old generation grows to the limit, the young collection that finds it there starts the marking, and the next one is a full collection whether the marking was finished or not (`Heap::SelectGarbageCollector`).
3. Allocate arrays, not buffers. A buffer's memory does not fill the young generation, so nothing ends the marking but its own steps. Buffers kept until a collection had run did end every call, but each call took more than the one before (82, then up to 1,447). Arrays took 30 to 38 MiB every time, idle and beside a busy loop on each CPU.
4. Use `tests/html/natural_collection.zig`; do not write the loop again.

**Takeaway**: **Garbage that dies young never brings a full collection. To make an engine collect fully by itself, allocate what dies old - and count both kinds of collection before naming the cause of a slow wait.**
