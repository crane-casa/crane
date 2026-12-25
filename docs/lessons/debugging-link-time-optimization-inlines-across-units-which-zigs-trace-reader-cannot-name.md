# Debugging: Link-time optimization inlines across compile units, and Zig's trace reader then names nothing

**Date**: 2026-12-22
**Lesson**: After any change to how a program is linked, make it crash on purpose and read the trace frame by frame against the old build's: a program optimized at link time still printed a trace with a name on every frame, and had lost every file, every line and every inlined function.

**Why**: The names came from the symbol table, which is where Zig std turns when the program's debug information is "invalid". It was not invalid. An inlined function's entry points at its origin (`DW_AT_abstract_origin`); with link-time optimization that origin is often in another compile unit, whose entries are numbered by another abbreviation table, and std (std/debug/Dwarf.zig `scanAllFunctions`, 0.17.1-dev+77c319a0f0) reads it with the table of the unit it came from. The read fails, and std gives up on the whole file. LLVM's own tools read the same file without trouble, so a check with `llvm-symbolizer` alone says all is well.

**What Happened**: Lane bind621 (GitHub #746) turned link-time optimization on for the release crane and the production WPT runner. The smoke page was right, the crash exit codes were right and each frame had a function name; only a side by side of the two builds' frames showed `smokeMergedChecks tools/crane.zig:787` had become `crane.smokeMergedChecks ???:?:?`, and that `append`, `fastFragment` and `parseFragmentForInsertion` were gone. Programs the project ships are stripped and symbolized from their debug files, so users' reports were never affected; a developer's crash and a WPT runner's were.

**Fix**: tools/crash_symbols.zig, set as `root.debug.SelfInfo` by crane and the WPT runner: std's reader first, and where it answers "invalid debug information", the functions and units read again with each reference's own unit's table (1.5 million functions in 0.65 s). Its first test pins std's failure, and fails the day std is fixed.

**Status** (2026-12-24, GitHub #1213): the last sentence of "What Happened" was wrong. The trace that a shipped program prints comes from the same reader, by way of the debug file beside it. For a refused file std answers "missing" there, not "invalid", since it finds no symbol table to fall back on; so the second reader never began, and with the nightlies of December 23 and 24 a crash on x86-64 Linux named nothing at all. It asks now whether std has refused the file, whatever std answers (testing-prove-a-tool-for-shipped-files-on-a-file-as-it-ships.md).

**Takeaway**: **A trace that has names can still have lost its lines. Compare a deliberate crash's frames before and after a change to the link, not only its exit code.**
