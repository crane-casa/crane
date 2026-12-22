# Performance: A word another runtime owns is an integer until it is checked - a Zig pointer type makes every read of it pay for two checks

**Date**: 2026-12-21
**Lesson**: In ReleaseSafe, casting an address to a Zig pointer checks that it is not null and that it is aligned, and following an optional or a sentinel checks again. A chain of loads through memory the engine laid out (a call's frame, a handle's slot, a compressed field) casts at every step, so a chain written with pointers is mostly checks. Written over integers, with one function that loads at an address, each step is one instruction and the one check that matters is written where it matters.

**Why**: `@ptrFromInt` and `@alignCast` each compile to a compare and a branch to a trap in a safe build, in every module (GitHub #621's callbacks are ReleaseSafe). They guard against OUR arithmetic being wrong. For a layout the engine defines they guard nothing the build has not checked already: the offsets are held to V8's headers by a `static_assert`, and in every Debug build each answer is compared with the header function's own.

**What Happened**: `node.nodeType`'s callback was 79 instructions after its reads were moved into Zig, where the V8 header's own chain is 24. A single-step trace of one call, split by source line, put 28 of the 79 on null and alignment checks of six loads. As a typed load over `usize` (`v8_layout_reads.zig` `at(T, address)`) the same six loads are six instructions. The checks that stayed are the ones the reads mean: the receiver's type tag, and the poison check of the node's owner word (6 instructions, kept on purpose).

**Fix**:
1. Read foreign memory through one load function over an integer address and a comptime type; keep the word an integer until something has said it is ours.
2. Cast to a Zig pointer once, at the end, when the word is one of our own objects.
3. Do not turn runtime safety off for it. The load is safe Zig; only the casts in the middle are gone.
4. Prove the layout elsewhere, where it costs nothing: a `static_assert` over the engine's own constants, and a Debug comparison with the engine's own accessor.
5. Count per instruction, not per function: a profile gives the callback's total, a single-step trace says which line each instruction is of.

**Takeaway**: **A pointer cast is a claim, and a safe build checks each one. Make the claim once, at the object you own.**
