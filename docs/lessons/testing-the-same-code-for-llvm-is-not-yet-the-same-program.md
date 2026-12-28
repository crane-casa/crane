# Testing: The same code for LLVM is not yet the same program

**Date**: 2026-12-28
**Lesson**: A landing that says "nothing that ships changes" builds the release with it and without it, and compares the two files. What the compiler hands to LLVM says less.

**Why**: The compiler names a constant that has no name by a number (`__anon_3988150`), and counts everything that it met before. A release for Linux makes its machine code in eight pieces (`--lto-partitions=8`, `src/platform/kit/kit_build.zig`), and gives each constant to one by a sum of its name (`isInPartition` in LLVM's `SplitModule.cpp`: MD5; read there, not measured). A function whose table went to another piece than the function itself gets other code.

**What Happened**: A change of how the tests are built (GitHub #1936) put one small function into `src/browser/process.zig`, and a product started from the same constant as before. `tools/llvm_parts` took apart what LLVM got for the release: 64 parts of 64 were the same, on three systems, with a planted change that showed. The tool gives each number the name of what it stands for, so that it can compare at all, and that is what it cannot see. The numbers had moved by four. The finished program for macOS was the same in all its sections; for Linux x86-64, 305 of 138,104 functions had other code, while two builds of main are one file, bit for bit.

**Fix**:
1. Nothing of it stands in a source file that ships any more: `git diff <main> <tip> -- src tools/crane.zig` names build files and a module of the tests only.
2. The release of the tip and the release of main, built in one place with the same options, are one file.
3. For macOS the comparison is by section, and by function where a section is another: two object files with one name (dav1d's `refmvs.o`, of a C file and of an assembly file) can stand either way round in their archive from one build to the next. Build once more before you look for a cause in the change.

**Takeaway**: **Compare what ships, not what it is made from. On Linux two builds of main are the same file, so one comparison settles it, in place of a web comparison and a cost pair.**
