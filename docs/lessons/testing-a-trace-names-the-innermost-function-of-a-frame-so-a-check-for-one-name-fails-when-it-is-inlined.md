# Testing: A trace names the innermost function of a frame, so a check for one name fails when it is inlined

**Date**: 2026-12-24
**Lesson**: A new check of the release was right for four programs and wrong for the same four an hour later, because another change of the same batch inlined the function whose name it looked for. Run a check on the tree that will land before it can refuse anything there.

**Why**: One frame of a stack can be ten functions of the source: the one that the compiler kept and all that it inlined into it. Zig's trace names the innermost of them and leaves out the rest. So a name that is missing says nothing of the walk. The files do: a line of a file is in the trace wherever code of that file is on the stack, whoever took it in.

**What Happened**: The release tool asks each program for a crash inside a page's script and reads whether the trace comes down to `main` (GitHub #1102). It looked for ` in main (`. Batch 20 also brought the counted profile (GitHub #790), with which everything that `main` calls on that way, down to the Browser's `spinEventLoopUntil`, is inlined into `main`. The trace was whole and said `Browser.zig:1449 in spinEventLoopUntil`, then `start.zig:827 in callMain`. The check would have refused all four programs of that night's nightly. Each branch had passed its own gates. A rehearsal on the joined tree, of all that the nightly asks of a program, showed it four hours before the nightly.

**Fix**: The end of the trace is `main`, or Zig's start.zig, which calls it, with the last function that `main` calls right above it: a frame that is missing there is still refused (tools/release/smoke.zig `reachesMain`).

**Takeaway**: **Look in a trace for files and for the order of what is there, not for one function's name. And rehearse a new gate on the joined tree: two changes that are right by themselves meet there for the first time.**
