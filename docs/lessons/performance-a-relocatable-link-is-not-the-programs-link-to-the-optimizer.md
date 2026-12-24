# Performance: To the optimizer a relocatable link is not the program's link, and one round of -O3 is not two

**Date**: 2026-12-23
**Lesson**: To take link-time optimization out of the compiler's hands, run the same passes over the same code as a link of the EXECUTABLE (`ld.lld --entry=main --lto-obj-path=...`), not as `ld.lld -r`, and keep the round of -O3 the compile already did. The two shortcuts gave a program that printed 42, passed its crash check and retired 2.6 % more instructions.

**Why**: The linker tells the optimizer what it is making. A relocatable object may end up anywhere and be used by anyone, so its code finds every address through the instruction pointer and every function in it stays visible: none becomes private, so none loses its own copy after its last call is inlined. And the compiler's two rounds do different work: the first inlines Zig into Zig, the second takes in the C++ behind it. In a single round over both, the C++ functions are weighed first and fill the budget of the callers.

**What Happened**: GitHub #805 split the release build's link into a step of its own. The first shape compiled without optimizing and ran one -O3 over everything with `-r`: seven minutes less, and 1.0257 of the release console's instructions over the suite. Telling it that the program runs at a fixed address (`-relocation-model=static`) gave 1.0167. The compiler's own first round kept, and the second as the executable's link with its archives beside it, gave 1.0014.

**Fix**: src/platform/kit/kit_build.zig `optimizeAtLink`; build.zig `addProgram`.

**Takeaway**: **A build that gives the right output can still be another program: count the suite on both before you believe a faster way to build it.**
