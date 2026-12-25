# Debugging: Count a vector loop's instructions for each element

**Date**: 2026-12-25
**Lesson**: `@Vector` says what is computed, and LLVM chooses the instructions. In the middle of a vector loop it can fall back to one byte at a time. The results are right and no test fails; only a count shows it.

**Why**: LLVM knows an instruction by the pattern of simpler ones that stands for it, and a pattern is easily broken: by a constant that was moved out of the loop, by one operand that is the same in every lane, by a shuffle of four vectors where it knows two.

**What Happened**: GitHub #171's conversion of an AVIF's planes to RGBA, 16 pixels at a time, took 16 instructions for each pixel where a sketch by hand came to 6. Four causes:
- `std.simd.interlace` of the four channels became a move and a store for each of the 64 bytes on arm64. Two interlaces of two, the second of 16-bit pairs, are ZIP1 and ZIP2. On x86-64 even two were done byte by byte where one of them was the constant 255; there `blue | 0xff00` in 16-bit lanes is what it understands.
- The upper half of a 16-bit product, written as a product of 32 bits and a shift, is PMULHUW only while LLVM sees both factors being widened. The factor that is the same for the whole picture was widened before the loop, and the loop had PMULUDQ and shuffles instead.
- A clamp to 0..255 and a cut to a byte is not PACKUSWB to LLVM, though it is the same.
- Optional arguments of an inline function (`cb: ?@Vector(..)`) stayed as flags on the stack, tested for each step.

With these gone x86-64's first processors need 11 instructions a pixel and half of the cycles, arm64's 8.

**Fix**:
1. Run the loop alone over a known number of elements, twice with different counts of rounds, under `perf stat -e instructions:u,cycles:u` (pinned to one core with `taskset`, for arm64 machines have two kinds). Divide the difference by the elements, and compare it with a sketch by hand.
2. If they are far apart, read the loop: `perf record -e instructions:u`, then `perf annotate --stdio`. Single-byte moves in it are what you are looking for.
3. Weave by twos. Choose between two forms of a loop by a `comptime` parameter, not by an optional.
4. Where LLVM does not find an x86 instruction, name it (`extern fn @"llvm.x86.sse2.pmulhu.w"`), for `zig_backend == .stage2_llvm` alone, beside the portable form that every other target has. A test compares the two: one element at a time goes the portable way.

**Takeaway**: **A vector loop is as fast as the instructions that LLVM finds for it. Count them for each element, on each architecture, before you believe that it is one.**
