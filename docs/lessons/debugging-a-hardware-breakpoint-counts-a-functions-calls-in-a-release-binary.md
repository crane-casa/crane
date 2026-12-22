# Debugging: A Hardware Breakpoint Counts a Function's Calls in a Release Binary

**Date**: 2026-12-21
**Lesson**: `perf stat -e mem:0xADDRESS:x:u` counts how often an instruction runs, exactly, with no change to the
binary: use it before believing how many times a hot function is called.

**Why**: A sampling profile says what share of the instructions a function has, not whether it is called often or is
slow each time. The two need opposite fixes. A counter compiled into the source changes the inlining it is meant to
explain.

**What Happened**: A pass over the quarantine had 7% of a DOM loop's instructions. The guess was that it released many
single blocks one at a time. Breakpoints on four addresses showed 5.7 passes an operation, 734 spans thinned and only
35 single releases: the cost was a thousand instructions a span, spent on reading words the span had never used.

**Fix**:

1. The address: `nm -C <binary> | grep <function>` (a position-independent binary: add the load base from
   `/proc/<pid>/maps`, or run with `setarch -R`).
2. `perf stat -e mem:0x<address>:x:u <command>`, up to four at once (the processor has four such registers).
3. Two runs that differ only in the number of operations; the difference divided by the operations is the count of
   one.
4. For an inlined function, take the address of an instruction only it has, from `perf annotate`.

**Takeaway**: **Count the calls before choosing the fix; the processor counts them for nothing.**
