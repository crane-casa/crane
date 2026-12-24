# Workflow: A size that is learned by a name is the largest of everything that has the name

**Date**: 2026-12-24
**Lesson**: Before a scheduler keeps what a job took under its name, count how many different jobs have that name. The largest of them becomes the size of all.

**Why**: The build machines admit each compile by the memory that the last three of its name took. Zig calls the program of a module's tests `test` unless the build says otherwise, so 40 programs of one build shared a single size: a lint's own tests (0.8 GB, 4 seconds) and those of `src/dom`, with the whole tree in them (19 GB, 16 minutes on an arm64 machine).

**What Happened**: The arm64 machine had 75 GB free and ran at a load of 11 of 20 while six compiles stood stopped, each waiting for 19.8 GB that it would never use. It looked like a machine that is too small. The size of what they held in the end said otherwise: 0.6 to 1.5 GB each.

**Fix**: The name that a size is kept under has the program's root file too, `test(tools/lint_engine.zig)`, written the same in every checkout. A small one that nobody has measured yet takes the size of a small one: the length of its command file says whether the whole tree is in it.

**Takeaway**: **A number learned from the past is right for the job it came from. Look at the spread behind one name before you take its largest: here it was 24 to 1. When a machine has room and jobs wait, compare what they reserve with what the same jobs held when they ended.**
