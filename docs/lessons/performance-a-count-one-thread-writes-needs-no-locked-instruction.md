# Performance: a count one thread writes needs no locked instruction

**Date**: 2026-12-22
**Lesson**: Three instructions of the clone's 2,965 a node took a tenth of its cycles: `fetchAdd` and `fetchSub` on the Browser's count of nodes. The count was atomic because another thread may read it. Only one thread writes it, and a load and a store do that for the price of an ordinary add.

**Why**: On x86-64 a locked read-modify-write waits until every earlier store of the core has left its store buffer, about 20 cycles with nobody else near the cache line. `std.atomic.Value(T).fetchAdd` is one, whatever the memory order: `.monotonic` says nothing to the processor there. What a reader on another thread needs is that a load never sees half a number, and `load(.monotonic)` and `store(.monotonic)` give that with plain moves.

**What Happened**: Lane ins653, `cloneNode(true)` of 841 nodes and dropping the copy (GitHub #758, #775). The instruction count named nothing: the counts were 3 of 2,965 a node. `perf annotate` on cycles did: 78.7% of `Node.releaseNodeBase`'s cycles and 64.2% of a Text copy's stood on the instruction after `lock subq` and `lock addq`. All locked instructions together - this count, the heap's mutex at every allocation and free, the slab's stamp - were 30% of the user cycles of the row. The count's comment said the atomics stay because "a caller on another thread that holds a stale instance still lands in" the counter beside it. That was true of the counter beside it, and not of this one.

**Fix**:
1. For each atomic on a path that runs for every node, list who WRITES it and on which thread, not who reads it.
2. One writer: `value.store(value.load(.monotonic) + n, .monotonic)`. Several writers, one at a time each: a plain count per owner, added up by the reader.
3. Write the writer's thread at the field, and let a Debug build check it at every write: here the count moves in the same call as the nodes' bytes, whose own check panics on another thread.
4. Count in batches where the caller knows the number (a clone adds its copies once), and only then look at what one add costs.

**Takeaway**: **An atomic type is for the reader; a locked instruction is for a second writer. Ask how many threads write before you pay for it, and look for it in the cycles: the instruction count cannot show it.**
