# Performance: A sampled instruction profile charges an atomic step too much

**Date**: 2026-12-27
**Lesson**: A profile of `instructions:u` showed an arena's `alloc` with 13 % of all samples. Taking its atomic steps out saved 2.5 % of the instructions. The share of a function in a sampled profile says where to look, never how much there is to win.

**Why**: The counter runs over at one instruction and the sample is taken some instructions later, at whatever is waiting to retire. Behind a locked add or a compare-and-swap that is nearly always the same place, so the samples of what came before pile up there. The event's name says instructions; the pile says time.

**What Happened**: The layout's scratch memory was `std.heap.ArenaAllocator`, which several threads may use: each allocation is an atomic add, and mostly a compare-and-swap behind it. In a page where a row is appended it stood at the top of `perf record -e instructions:u -c 99991`, with 12,600 of 94,400 instructions an operation. An arena for one thread (`src/platform/kit/html_layout/scratch_arena.zig`) took its place. `perf stat` at 1 and at 400,000 operations: 90,740 instructions an operation, and 93,064 before.

**Fix**:
1. Find the place with the profile. Then count: `perf stat -e instructions:u` at two numbers of operations, before and after, and quote that.
2. Where the hot function has an atomic step, a division or a fence, expect its share of the samples to be too high, and that of its callers too low.
3. A fixed period (`-c`) over an operation that repeats exactly meets the same instructions again and again. Take ten times the operations before you compare two profiles function by function: with 5,600 samples the differences were noise of 3,000 instructions, on a sum of 900.
4. Memory that one thread uses needs no arena for several.

**Takeaway**: **A sampled share says where to look; only a count at two sizes says what a change has won.**
