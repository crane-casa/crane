# Performance: Text that is read at compile time is walked from its start for every letter

**Date**: 2026-12-27
**Lesson**: `@embedFile` and a loop over it at compile time costs the square of the file's length: Zig 0.17.1 goes over all elements of an array before the one that it reads. A file of 19 KB took eleven billion instructions. Let the build read the text, and give the compiler Zig source.

**Why**: The compiler keeps the text as one array and answers a read through a slice of it as it answers a read of any bits of any value: it takes the array's elements off, one after the other, until it is there.

**What Happened**: The test runner compares the process's global variables before and after each test. It took their names from the inventory of `zig build lint-global-state`, a file of 260 lines, embedded and parsed at compile time, so that nobody writes a list by hand. That is in every test program: 257 of them, 2.9 trillion instructions for the same list each time, 9 % of a build of all tests, and more than half of what a small program takes. The list had been short when the parser was written.

A count of functions would never have shown it, since the program has no code for it. It showed in `-fno-emit-bin`, the compiler's analysis alone: 12.8 billion instructions for a program that Zig's own runner has in 1.3. A profile of the compiler had a third of them in one loop of seven instructions, and an empty file in place of the inventory ended it.

**Fix**: tools/runner_globals.zig: build.zig reads the inventory once, as a tracked input of the configuration, and writes into the file that it makes for each test program anyway those variables that the program can have, as Zig source (GitHub #1939). A line that changes in the inventory now makes only those programs again that have its file, where it made all of them.

**Takeaway**: **Measure what the compiler takes for a program without making it (`-fno-emit-bin`) beside an empty one. What is left over is work at compile time, and text read there is the first thing to look for.**
