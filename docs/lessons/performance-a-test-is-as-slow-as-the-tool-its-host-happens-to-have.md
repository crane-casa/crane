# Performance: A test is as slow as the tool its host happens to have

**Date**: 2026-12-24
**Lesson**: A test that starts whatever a host has on PATH takes what that program takes there. Build the program with the test, or name the one that is meant, and have the run say which it is.

**Why**: PATH is an input of a run that nobody reads. Two hosts give the same verdict with different programs, minutes apart, and nothing in the output says so. What costs little once costs a lot when the work is split: a program's start-up is paid by every process.

**What Happened**: ThreadSanitizer asks a symbolizer for the names in a report before it can tell whether a suppression covers it, and nearly every process with V8 in it meets such a report early. The runtime takes `llvm-symbolizer` where PATH has it and binutils' `addr2line` where not. Two of our Linux hosts had the first, the third had the second, which read the whole debug information of a test program of a gigabyte in seven minutes and 1.5 GB. That was paid once while all files shared a process, and in every process since each file has its own (GitHub #1052): eleven files of `tests/dom` stood still for fifteen minutes.

**Fix**: `tools/symbolizer.zig` answers in `llvm-symbolizer`'s words. A thread-checked build compiles it and the launcher hands it to the runtime by its path (`external_symbolizer_path`), so that no host's PATH counts, and prints which program names the functions. It reads the symbol table and the line table of the one unit an address is in, not the entries of every function: 2.0 s and 0.6 GB for a program of 2.2 GB, where `llvm-symbolizer` took 1.6 s and 0.8 GB, with the same names and lines (GitHub #1081).

**Status**: 2026-12-24, GitHub #1223. The 2.0 s were those of a report whose first frames are V8's. A frame of the test program's own code took 14 s and 3.9 GB, until the symbolizer read the line table where it lies ([Ask a tool one question of each kind before it ships](performance-ask-a-tool-one-question-of-each-kind-before-it-ships.md)).

**Takeaway**: **When a step is split into many processes, look at what each process starts, not only at what it computes: a tool found on PATH is a cost nobody chose.**
