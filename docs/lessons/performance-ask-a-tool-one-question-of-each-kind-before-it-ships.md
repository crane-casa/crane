# Performance: Ask a tool one question of each kind before it ships

**Date**: 2026-12-24
**Lesson**: A program that answers questions has a cost for each kind of question. The question at hand when it is written is one kind, and often the cheap one.

**Why**: A symbolizer is asked for the functions of a report. One of a library without debug information is a look into the table of symbols. One of the program's own code also needs its line, and std's reader makes a table of every line of the unit that the address is in before it gives the first. A test program is one unit, with 77 MB of line program.

**What Happened**: `tools/symbolizer.zig` was measured on the reports that it was written for, whose first frames are V8's: 2.0 s and 0.6 GB (GitHub #1081). The stacks of those reports end in Crane's own frames. On the program of tests/v8 one answer about V8 took 0.5 s and one about Crane 14 s and 3.9 GB, in each process of a run under the thread checker. The first batch that ran thirty of them at once took all 122 GB of a build host, and the system ended the builds of other people to get memory back (GitHub #1223).

**Fix**: The line program is read once for where its sequences begin, and then only as far as an answer needs: on the same busy host 1.7 s and 0.55 GB for that answer about Crane, most of the memory being the program's file, which all processes share. On a quiet one it is 0.3 s. The test compares its lines with std's over a whole program, and holds what an answer may keep in memory.

**Takeaway**: **Before a tool ships, ask it one question of each kind under `/usr/bin/time`, look at the seconds and at the memory, and multiply by how many will run at once.**
