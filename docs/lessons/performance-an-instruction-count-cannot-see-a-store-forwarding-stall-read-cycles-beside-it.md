# Performance: An instruction count cannot see a store-forwarding stall, read cycles beside it

**Date**: 2026-12-21
**Lesson**: A change can lower a hot path's instructions and raise its cycles. Gate on both: two-point instruction counts alone called a 45% slowdown a 6% gain. When cycles rise and cache and branch misses do not, look for a stall at one instruction, and a value built on several paths and copied through the stack is the first suspect.

**Why**: Lane sel667 (GitHub #672) read an element's data by field. `element_data.ofNode` returned `?View`, a 24-byte struct in an optional, with three `return null` paths and one value path. After inlining, LLVM kept the optional in a stack slot. It wrote it with three 8-byte stores and a flag byte, then read the first 16 bytes back with one `movups`. A load that spans two older stores cannot take its data from the store buffer, so it waits until both stores reach the cache. That happened on every element a match visited.

**What Happened**: The lane's two-point counts showed querySelectorAll('article.featured .items > li.item span') going from 2,036k to 1,907k instructions an operation. The cost pair's tripwire (GitHub #692) flagged the same row at cycles 1.276 and wall 1.243 with instructions 0.772. A two-point `perf stat` of instructions and cycles agreed: 0.41M cycles at main against 0.60M. L1 misses and branch misses were lower, and frontend stalls the same. A flat `cycles:u` profile put 27% of the cycles in `Matcher.matchesCompound` (1% at main). `perf annotate` put 97% of that function's samples on the `movaps` right after the 16-byte reload of the optional. Building the View from scalars on the reader's path (`NodeReader.viewOf`, non-optional) removed the reload.

**Fix**:
1. Read cycles beside instructions for every hot-path change, before the cost pair: `perf stat -e instructions:u,cycles:u` at two iteration counts, and the cost window's tripwire rows.
2. When IPC drops and cache and branch misses do not rise, annotate the hot function's cycles. A sample piled on one instruction is the skid of a stall just before it.
3. In a per-element hot path, do not return a multi-word struct through an optional or an error union made on several paths. Check the precondition at the caller and return the struct itself.
4. The counters that show the stall directly are AMD Zen's `ls_bad_status2.stli_other` (loads that could not forward from an older store) and Intel's `ld_blocks.store_forward`. Read the one the host has, beside cycles.

**Takeaway**: **Fewer instructions is not faster: gate a hot path on cycles too, and when IPC falls with no extra misses, look for a store-forwarding stall on a struct copied through the stack.**
