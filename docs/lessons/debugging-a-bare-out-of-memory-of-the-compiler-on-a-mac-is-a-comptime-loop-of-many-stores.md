# Debugging: A Bare "OutOfMemory" of the Compiler on a Mac Is a Comptime Loop of Many Stores

**Date**: 2026-12-25
**Lesson**: `error: OutOfMemory` after two seconds and half a gigabyte is a limit of the compiler, met by a function that fills a table while it is compiled, one store for each element; a table is filled in runs, and a branch that has one is compiled on both systems before it is handed in.

**Why**: A store through a pointer into a comptime value costs the compiler more than an instruction costs a processor: it keeps values and pointers for each. Zig 0.17.1-dev+77c319a0f0 ends on a Mac when there are some hundreds of them in one table of 5 KB, and says nothing but the name of the error, with no file and no line. On Linux, x86-64 and arm64, the same table compiles, so nothing shows where the tests are run on Linux alone.

**What Happened**: The tables of how wide letters are (GitHub #1204) give the letters that are as wide as the ones beside them in runs, `.{ 0x2190, 0x21FF, 1716 }`, and a function set each letter of each run as the file was compiled: 500 to 1,400 stores for each of ten faces. All the tests of the branch ran on Linux. In the joined tree of the batch, every Mac program that held the platform ended in `error: OutOfMemory`: 51 of them in one gate, of the most different modules.

What found it: the command of one failing compile (the log has it), run again with the sources of 14 commits of the one directory that had changed; then the one file alone; then parts of its data. Any part of a face's runs compiled, all of them did not. It took 20 minutes, of which each compile was two seconds.

**Fix**: One store for a run:

```zig
for (runs) |run| {
    const first: [*]u16 = @ptrCast(Advances.at(&advances, run[0]).?);
    @memset(first[0 .. run[1] - run[0] + 1], run[2]);
}
```

**Takeaway**: **A compiler that says `OutOfMemory` with memory to spare is telling of a comptime loop: look for the table that is made while compiling, and set it in slices. A branch that makes one is compiled on macOS and on Linux before its hand-in, whatever else its tests need.**
