# Performance: In a release memcmp() goes byte by byte

**Date**: 2026-12-24
**Lesson**: The `memcmp` and `bcmp` that a release of Crane calls are the ones of Zig's compiler_rt, a loop over single bytes, on Linux and on macOS. In hot C++ compare words in a loop of your own, or while they are read.

**Why**: compiler_rt is linked statically and defines `memcmp`, `bcmp`, `memcpy`, `memmove`, `memset` and `strlen`, and the linker takes a definition in the program before the system library's. Its `memcpy`, `memmove` and `memset` are written for speed; lib/zig/compiler_rt/cmp.zig is not (0.17.1-dev+77c319a0f0): six instructions a byte. A compiler turns a `memcmp(a, b, n) == 0` whose length it does not know into `bcmp`. (Zig's own `std.mem.eql` is inlined and compares vectors.)

**What Happened**: A new exception is held to the stack of the one before it, fourteen words. `memcmp` of the two lists was 315 of the 3,250 instructions of `new DOMException()`; a profile of the release names it `compiler_rt.bcmp`. Held to the known words as they are read, one compare each, it is gone, and so is the list that was written to be compared.

**Fix**: `readStack` (src/runtime/engines/v8/v8_wrapper.cpp) compares as it reads. For V8, SQLite, curl and the other C and C++ in the program a `memcmp` that compares words would serve all of them at once.

**Takeaway**: **`compiler_rt.bcmp` in a release's profile is somebody's `memcmp`: compare words where the list is short and the call is hot, and do not write a list only to compare it.**
