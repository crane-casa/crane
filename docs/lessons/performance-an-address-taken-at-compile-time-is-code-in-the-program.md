# Performance: An address that is taken at compile time is code in the program

**Date**: 2026-12-27
**Lesson**: `_ = &function` in a `comptime` block has Zig compile the function and all that it calls into every program that imports the file. A check that wants a function type-checked belongs into one program, not into the module that all of them share.

**Why**: Zig compiles what is referred to, and it does not matter whether the reference is there at run time. LLVM then makes machine code of it, and an unoptimized link keeps it.

**What Happened**: The platform's contract is checked at compile time wherever the platform is imported. Since the day it was written the check also took the address of every operation in a test build, so that a stub which nothing calls still has to compile. That was a good reason and one line. By December 2026 the platform held a layout engine and the picture decoders, and every test program had them: in the tests of the kit's POSIX part `main` reached 1,599 of 9,024 functions, and `hitTest`, which nothing there calls, brought 4,464. 60 billion instructions to build it, 20 without that line. 85 programs were like it, a tenth of a build of all tests. Nothing had ever said so: the programs passed, and each new part of the platform made them all a little dearer.

It was seen when somebody asked why the smallest test program of Crane costs twelve times as much as an empty test of Zig's, and then what of its functions `main` reaches: the calls and the variables' contents from the compiler's own file, followed from `main`, and what is left sorted by who brings most.

**Fix**: src/platform/protocol.zig `checkOperation` reads the type and compiles nothing. `compileEveryOperation` is called by the contract's own tests, which the build binds to every platform once (GitHub #1937).

**Takeaway**: **Ask of the smallest program what it has that `main` does not reach. What is not reached was brought by a check, a list or an export, and one of them usually brings nearly all of it.**
