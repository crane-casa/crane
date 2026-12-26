# Performance: A program built without debug information is another program

**Date**: 2026-12-26
**Lesson**: `-fstrip` does not only leave something out of the file. Zig's front end asks whether a function's module has debug information and builds its code accordingly, so the optimizer starts from other code and ends at other code.

**Why**: In `Sema.zig` the result of an inlined call is a block of its own when there is debug information (`need_debug_scope`, `dbg_inline_block`), and is joined with the code around it when there is none. LLVM gets other basic blocks. Most of them are the same after its first passes; some decisions about inlining and layout are not, and the counted profile, which finds a function by the shape of its code, fits a few functions less.

**What Happened**: A release of Crane with and without its debug information was taken to be one program, and a crash of the stripped one was to be read with the names of the other (GitHub #1453). A small test program was the same byte for byte. The release was not. For macOS it has 106,312,056 bytes of machine code with the information and 106,213,752 without, and the profile fits 16,966 functions of 19,975 with it and 16,815 without. For arm64 Linux it is 109,070,332 bytes against 108,953,948, and 16,622 functions of 19,968 against 16,478.

**Fix**:
1. Show "the same code" on the program that it is said of, byte for byte. A small program does not show it for a large one.
2. Count what ships with a program that has the debug information, on both sides of a comparison. A stripped program is for whether something works, not for what it costs to the last percent.

**Takeaway**: **Never compare the instructions of a stripped program with those of one that is not, and never read the addresses of the one with the names of the other unless their code was compared.**
