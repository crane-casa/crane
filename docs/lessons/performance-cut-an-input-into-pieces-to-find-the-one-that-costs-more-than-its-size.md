# Performance: Cut an input into pieces to find the one that costs more than its size

**Date**: 2026-12-27
**Lesson**: When a compiler takes twice as long for one of several equal parts, cut that part into smaller ones and count each. A cost that shrinks with the part around it is something that is done to the whole again and again, and the piece with it names the cause.

**Why**: LLVM's assembler begins with short jumps and makes those long that do not reach, in rounds, until a round changes nothing. Each round goes over a whole section. The compiler writes all functions of a Debug program into one section. So one function that needs many rounds makes LLVM go over every other function as many times.

**What Happened**: A Debug program for x86-64 Linux goes through LLVM in four parts (GitHub #1818, #1861). For `tests/html` three of them took 160 billion instructions each, and one took 363. It had been in every measurement for a day and looked like an uneven split. Clang's own time trace (`-ftime-trace`) had 20 of its 60 seconds in functions and named nothing for the rest. The part was cut into 64: all took about 10 billion, one took 21, and the sum was a quarter less than before. Cut again and again, two functions were left: those that install the members of WebGL and WebGL 2. Each has a jump to its end for every member, and each round makes one more of them long: 302 and 562 rounds.

The compiler's program has no names for `perf`. A program of thirty lines that has the system's LLVM of the same version make the same object has them: `llvm::MCAssembler::relaxOnce` had 62 % of the part.

**Fix**: src/platform/kit/kit_build.zig, `sectionPerFunction`: a section for each function on x86-64 ELF too (GitHub #1900), as arm64 had for another reason (GitHub #935). The part takes 152 billion instructions now, like the others.

**Takeaway**: **"One of four takes twice as long" is not an uneven split until the sizes say so. Cut it smaller: if the sum of the pieces is less than the whole, something is done to the whole more than once.**
