# Workflow: A repeated run is as long as its longest process

**Date**: 2026-12-23
**Lesson**: Work that is cut into many processes everywhere else can still have one step that puts everything into one. Look for the process whose time is the run's time before you ask for more machines.

**What Happened**: `zig build test-verify` runs every changed test file ten times in one process and then each test alone. The second part was spread over the machine's cores, the first was one process for all the files of a test program, one test after the other. A batch of 541 changed files waited one to three hours for it on a machine with 32 threads, of which it used one. Three hosts were rented to it on the same evening before anyone looked at the list of processes.

**Fix**: test-verify gives each file a process of its own and runs them side by side (GitHub #1052). The files still share nothing but the program, so the repeats find what they found. The same 541 files take minutes.

**How to see it**: `ps -axo pid,etime,time,args` on the host. A process whose CPU time is its age, alone, while the machine is idle around it, is the run's length.

**Takeaway**: **Before a run is given a second machine, count how many cores it uses on the first.**
