# Performance: An idle program holds the code around each page that it touched

**Date**: 2026-12-26
**Lesson**: How much of its own code a program has in memory is decided by where the functions that run lie, not by how many there are. Count the functions that run, the pages that they lie on and the pieces that the system maps, before you look at the size of the program.

**Why**: Linux maps 64 KB of a file around each page that a process touches. A linker puts a function where its object stands, or beside those that call it in a loop. What runs once, at the start, is neither, so it lies all over the program, and each piece of it brings its neighbours along.

**What Happened**: At rest the release crane held 27 MB of its code, where 0.1.0 had held 21 (GitHub #1704). Its code had grown from 70 MB to 90, so the growth looked like the cause, and the counted profile like the growth's: the nightly before the profile landed was 14 MB smaller than the one after it. Both were wrong. The same tree built without the profile was 7 MB smaller and held as much at rest: the other half of that night's 14 MB was what everybody else had landed that night. And of the 90 MB only 7 ran until the program was at rest, 4,000 functions of 137,000, in 680 pieces of 64 KB.

A breakpoint on the first instruction of every function, which goes away when it is met, showed that in half a second and by name. The profile's counters could not: they know Crane's own functions, and half of those that ran were the engine's and the C libraries'.

**Fix**: The functions that run are listed when the counted profile is recorded, and the last link puts them in front: what runs until the program rests, then what most pages run, then what some do ([`by_use.zig`](../../tools/release/by_use.zig)). The same functions, 9 MB in memory in place of 27.

**Takeaway**: **Ask which code runs and where it lies before you ask why there is so much of it.** And the difference between two nightlies is a night's work of everybody: build one tree both ways before you name a cause.
