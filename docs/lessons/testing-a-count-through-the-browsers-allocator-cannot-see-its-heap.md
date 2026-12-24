# Testing: A count through the Browser's allocator does not see what its heap gives out

**Date**: 2026-12-24
**Lesson**: A test that counts storage by wrapping the allocator a Browser is made with is green whatever the code does, once that storage is a block of the Browser's heap. Count with `browser.scope.heapEngine()`'s `stats()`, and run the test on the tree before the change: it must be red there, with a number.

**Why**: The heap (src/runtime/heap) reserves its address range and commits its pages from the operating system itself. `runtime.allocatorOf(instance)` leads to the heap, not to the allocator that `Browser.init` was given, so a wrapped `testing.allocator` sees the few things that are still outside it and none of the lists, states and strings that a page makes.

**What Happened**: Lane evt657 wrote the red test of "the first listener is kept in the target" with a counting allocator. It was green on the old tree, where each target made a block: the count was 0 on both sides. Looking for others, `tests/html/lis1_listener_storage_test.zig`, which holds a listener's storage to 64 bytes, turned out to count the same way: it had measured 0 bytes for every case since the lists moved into the heap, and would have passed at any size.

**Fix**:
1. `const stats = (try browser.scope.heapEngine()).stats();` and take the difference of `total_allocations` (blocks made) or of `requested_bytes` and `live_bytes` (what is live), over `general_objects`, `bytes`, `satellite`, `objects` and `node`.
2. Subtract a control: the same loop without the thing that is counted.
3. Assert that the count of something known is not 0, or keep the red log of the tree before the change, where it must fail with the old number.

**Takeaway**: **A count that has never been seen to be wrong may not be counting: the red run is what shows that it can fail.**
