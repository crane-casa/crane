# Architecture: A program that is analysed as one piece can go through LLVM in several

**Date**: 2026-12-26
**Lesson**: Zig analyses a program as a whole and gives LLVM the whole of it at once, while its own memory is still held. The published compiler can write what it would give LLVM to a file and end: `-fllvm -fno-libllvm -fno-emit-bin --verbose-llvm-bc=<file>`. The file can be cut. Every part keeps all of its tables, and each function's body goes to one part unchanged.

**Why**: Memory was LLVM's hold on the whole program, not the analysis. A Debug `crane` for arm64 Linux took 10 GB, of which the analysis is 2.7. Cutting the source into compiled units would have needed new seams between modules that call hundreds of each other's functions. The compiler's own file is a seam that is already there.

**What Happened**: In four parts the same build holds 5.3 GB with two parts beside each other, the largest process 2.8 GB. It takes 97 seconds in place of 114, for 6 % more instructions: each part's tables are read again. One part is the file as it is, and its object is the compiler's own byte for byte (`zig build check-llvm-parts`).

**Fix**: what the first tries ran into:
1. Everything private that another part uses needs a name that the link sees, hidden from other programs. Zig's writer uses LLVM's older numbers for weak linkages, so a splitter that knew the newer ones refused the file. It should refuse what it does not know.
2. The compiler writes no file when its own cache has the result. The tool then runs it once more with a cache of its own.
3. A program has 1,400 modules with 130,000 imports. As a build step's arguments they made the build's own configuration 67 MB, from 1.6. The tool reads them from two files, one of them shared by most programs.
4. To Zig's cache a file in another place is another file, and each analysis writes its parts in a place of its own. So LLVM's objects are kept under a name made of the part's bytes. A change that leaves the program as it was then costs the analysis alone, half of the work.
5. A check that shares no code with the splitter compares the parts with the file. LLVM and the link see a lost body or one that is there twice. They cannot see a call of another function of the same type.
6. A name that only the compiler had seen meant nothing to a linker until it was made visible, and then two functions became one ([a lesson of its own](debugging-two-functions-became-one-because-an-elf-linker-ends-a-name-at-two-at-signs.md)).

**Takeaway**: **Before you cut a program's source to make its compile smaller, look for the file between the compiler's stages: it can be cut by a tool, checked by a second one, and nothing in the source knows of it.**
