# V8: The Near-Heap-Limit Callback Is Called for Any Memory

**Date**: 2026-12-27
**Lesson**: V8 calls the embedder's near-heap-limit callback before it gives up any piece of memory, a buffer's or a WebAssembly memory's too; it says neither which kind it is nor that the heap is full.

**Why**: Every request that fails goes through the same last resort (heap-allocator.cc `RetryCustomAllocate`, heap.cc `CollectAllAvailableGarbage`): it collects, calls the callback, and tries once more. The callback's arguments are the heap's limits, so it reads as "the heap is at its limit" when it means "something could not be had".

**What Happened**: Crane's callback took each call for a full heap and ended the agent: a page that caught the RangeError of `new ArrayBuffer(2 ** 34)` was gone when its script ended, with 2 MB in its heap (GitHub #1941). The tests of the limit all filled the heap, so none saw it. The repair opened the way to the next fault, which was as old: with every buffer refused and the page alive, V8's own small needs came out of the same 8 GB and ended the process (#1955). It was found by asking the repaired build for forty things after its buffers were used up.

**Fix**:
1. The callback asks the heap how large it is, and ends the agent only where the old generation is near its limit (memory_limit.zig `Callback.call`).
2. What V8 needs for itself, and what a page asks for, come out of ranges of their own (v8_wrapper.cpp `CraneInSandboxAllocator`).
3. After a repair that lets a page live on, ask the page for everything else in the state that it was repaired for.

**Takeaway**: **A callback says that something happened, not what: look at the state it is about before acting on its name, and after repairing it go on from where the program used to end.**
