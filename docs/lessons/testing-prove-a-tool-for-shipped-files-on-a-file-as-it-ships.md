# Testing: Prove a tool for shipped files on a file as it ships

**Date**: 2026-12-24
**Lesson**: A tool that reads what users have is tested on what users have: the program stripped, its symbols in the file beside it, unpacked from the package. The program that the build leaves in zig-out is another file.

**Why**: Between the build and the user stands the release step. It strips the program, puts the symbol table and the DWARF into another file, renames it, packs it. A reader that finds everything in one file finds half of it in two, and which half is a detail of the library that reads it: Zig's std takes the DWARF from a file named by `.gnu_debuglink`, and not the symbol table.

**What Happened**: `zig build crash-symbols` names the frames of a crash log's entry, V8's functions by the program's symbol table and a failed check of V8's by a list that goes with it. It had unit tests on its own program, a proof on a real crash of a real crane on macOS, and one in the V8 build itself for each of four targets, and its owner had told the integrator that the condition for a release was met. All of them read programs that nobody had stripped. The first try on a copy treated as tools/release/main.zig treats a Linux release (`llvm-objcopy --only-keep-debug`, `--strip-all`, `--add-gnu-debuglink`) said `(no symbol)` for the very frame that the tool is for. Crane's own frames were named, because their names come from the DWARF.

**Fix**: The reader takes the symbol table from `<program>.debug` where the program has none. The unit test makes such a pair from its own program: a copy whose `.symtab` section is turned into one without bytes, and the whole program beside it under the release's name.

**Status** (2026-12-24, GitHub #1213): seen again the same day, in the crash banner of the program itself. The reader that names functions in a program optimized at link time had been proved on the program that the build leaves. In the packed one it never began: std has no symbol table there and gives another error for the same refusal. The nightlies of December 23 and 24 for x86-64 Linux named no function in a trace. The release tool now has each program crash as it is packed, and reads the names (GitHub #1102); that check found it on its first run there.

**Takeaway**: **Before you say that a release can be read, read a release: run its own strip and pack steps on a program and give the result to the tool.**
