# Performance: `@round` is a function of seventy instructions on the x86-64 that Crane ships for

**Date**: 2026-12-27
**Lesson**: Crane's Linux release is built for any x86-64 processor (`-Dcpu=baseline`), whose SSE2 has no instruction that rounds; that came with SSE4.1. `@round`, `@floor`, `@ceil` and `@trunc` are calls of the compiler's software functions there. On arm64 each is one instruction, so a Mac shows nothing.

**Why**: The call has no place in the source, and its cost is under names that say nothing of the caller: `compiler_builtins::math::libm_math::round::round`, and `from_parts` and `exp_unbiased` beside it, which are as large. In a profile by function none of the three looks like much.

**What Happened**: GitHub #1664 made the ascent and the descent of a font exact, to a 4096th of a pixel: two roundings more for each part of each line, twenty for a line. Its own pair of eleven start pages said nothing. With it in batch 24, `style.geometry-read-text-3000` cost 6.6 % more, `layout.thrash-100` 4.6 % and `style.geometry-read-prepend-3000` 4.0 %; the three functions together were 45,000 of the last one's 848,000 micro-operations, and a good part of them had been there before (GitHub #1834).

**Fix**:
1. Count by callee: `perf record -j any_call,u`, and who calls `round`, `floor`, `ceil` and how often an operation.
2. Where a number is known to be below 2^52, `(x + 2^52) - 2^52` rounds it in two instructions, a half to the even neighbour; a third and a fourth put the half away from zero as `@round` has it (`text_metrics.zig rounded`). Its test compares it with `@round` to the last bit, for halves, what is right beside them, and any number at all.
3. Better still, round once where the value is made, not at each reading.

**Takeaway**: **On x86-64 without SSE4.1 `@round`, `@floor`, `@ceil` and `@trunc` are calls: in a loop, round with an addition to 2^52, or once and keep it; measure on Linux, for a Mac has an instruction for it.**
