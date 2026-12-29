# Performance: LLVM copies small functions for far less than the compiler does, but not every one as well

**Date**: 2026-12-27
**Lesson**: The compiler copied 266 small functions 310,000 times into a release, and that was two thirds of its own work. LLVM does it for a tenth of that when it is told which ones. A function whose result is an error union stays the compiler's.

**Why**: For each `inline` call the compiler analyses the body again and writes a record that tells a debugger where the copy stands, and it looks for each new record among all those before it (Zig 0.17.1, std/zig/llvm/Builder.zig `metadataDistinctAssumeCapacity`: every one of them has the same hash). LLVM's inliner is made for the job. It has to be told, though: left to its own judgement, with the counted profile, it copies where the training pages ran much, and a page may call any of 4,000 members.

**What Happened**: `callconv(hot)` was made plain in a Debug build first (GitHub #1813). In a release the first half, up to LLVM's file for the link, took 9.9 trillion instructions on x86-64 Linux, of which LLVM needed 2.7.

1. *Plain and nothing else:* the performance suite did 5 % more instructions, `node.nodeType` 57 %.
2. *Plain, and LLVM told:* its list `-forceattrs-csv-path` adds `alwaysinline` to a function by its name, at the start of its passes over one module. The suite was where it had been, 0.2 % better. Three rows were dearer.
3. *One of the three:* a comma ends the name in LLVM's list, and `OwnState(Element,...).stateOf` has several. 970 of 18,000 functions had been left out without a word. The same option as an argument (`-force-attribute=`) takes such a name, and compares each with the name of every function: a fifth more work for LLVM. The tool changes the comma in the file for LLVM.
4. *The other two:* the call of a member took 15 instructions more, of 210. A function that returns `error{E}!bool` hands it on in memory. When the compiler copies it, the value and the error are two registers. When LLVM does, they are written into a slot in two pieces and read as one, and because the function has such a slot now it guards its stack, on every call.

**Fix**:
1. The analysis and LLVM's first optimization are two processes (tools/llvm_parts/program_in_parts.zig `code`), and tools/llvm_parts/copied.zig makes LLVM's list from the sources.
2. `callconv(hot)` for a function that is inline for its speed; `callconv(hot_union)` for one with an error union for its result on a path where each instruction counts.
3. A comparison of two such programs needs a counted profile recorded for each. With the other program's profile only 57 % of the counts found their function, and rows were 20 to 40 % dearer that are equal with their own.

**Takeaway**: **Let LLVM do the copying and name what it copies; then look at what is still dearer in the machine code, because the compiler and LLVM do not hand on every kind of result alike.**
