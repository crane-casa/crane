# Performance: In ReleaseSafe, a checked slice per word is a bounds check per word

**Date**: 2026-12-19
**Lesson**: In a release crane (ReleaseSafe), a loop that reads a text 8 bytes at a time through `text[i..][0..8]` pays a bounds check on every slice. A hash or a byte compare written that way can cost several times its arithmetic. Read the words through the text's many-item pointer (`text.ptr[i..][0..8]`), whose slices are not checked, and keep the offsets in range by the loop's own condition.

**Why**: Safety checks stay on in ReleaseSafe. Slicing a slice checks the start and the end against its length, and `[0..8]` on the result checks again. A many-item pointer has no length, so slicing it checks nothing. Its correctness is then the loop's to prove: here, that `i + 8 < n`, or a last word read at `n - 8`.

**What Happened**: Lane match1 (GitHub #649) replaced the parsed-selector cache's std.StringHashMap with a table keyed by a cheap word-at-a-time hash and compared with a word-at-a-time `sameBytes`. Branch stacks at that step still put `Selectors.get` at 289 instructions a `matches()` call on the perf suite's 90-byte compound selectors: about 130 in the compare and 80 in the hash. The loops read each word through a checked slice. `word64(p, i)`, reading `p[i..][0..8]` off the many-item pointer, removed the checks (M4d); the counts are in wpt-results/lanes/match1/steps/.

**Fix**:
1. In a loop over a text's words, take `const p = text.ptr` and read `p[i..][0..8]`. Write the loop condition so that every read is in range, and say so in a comment.
2. Keep the helper small and inline, and test it on every length from 0 to a few words, with each byte flipped (cache.zig `sameBytes compares every length a word at a time`).
3. Use `@setRuntimeSafety(false)` only where the integrator approved it ([ruling Z2]: the ReleaseSafe 0xaa fills). A many-item pointer removes the bounds check, and needs no switch.

**Takeaway**: **A ReleaseSafe hot loop over a text's words checks every slice: read the words through the many-item pointer, with the bounds held by the loop condition.**
