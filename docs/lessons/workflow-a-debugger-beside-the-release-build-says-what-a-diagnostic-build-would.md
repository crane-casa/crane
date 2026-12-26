# Workflow: A debugger beside the release build says what a diagnostic build would

**Date**: 2026-12-25
**Lesson**: The release crane has its debug information. A core of it can be read by type and by name, and a debugger that is attached to it can write down each pass of a place in the code and go on. Neither needs a build, and the program is the one that failed.

**Why**: A failing check at a Browser's end says that something was left, and not what, nor who left it (GitHub #1545). The usual next step is a build that prints more. That is half an hour where the machines are free, and hours where they are not, and it is another program, whose timing may no longer meet the fault.

**What Happened**: The check failed in 7 of 27 runs of one recorded list of steps. The cause had been read in the code, its first test passed without the repair, and two builds waited for memory. Then:

1. `ulimit -c unlimited` in the shell that starts the browser: 4 of 16 runs left a core of 1.1 GB. `lldb --batch -c core crane` with a script of thirty lines (`FindFirstType('dead_objects.DeadObjects')`, `CreateValueFromAddress`) named what was left in each: one record, for one `NodeList`, of a realm that had ended.
2. Whether the realm had ended before the record was made no core can say. `lldb --batch -p <pid>` with `breakpoint set -n dead_objects.DeadObjects.Agent.create` and a Python function that reads the arguments, writes a line and answers False wrote 8,471 of them in 16 runs. The two runs that failed had one line each that no other run had, and the check found just that record.

The proof took fourteen minutes, and no build.

**Fix**: What it takes, on Linux:

- The kernel lets a process be watched by its parents alone (`ptrace_scope` 1). The browser says before it starts that anybody may: `prctl(PR_SET_PTRACER, PR_SET_PTRACER_ANY)`, then `exec`.
- A breakpoint by name is also set where the function was inlined. The names are Zig's: the file without its ending, the types, the function.
- The function that a breakpoint calls has to answer False, or the program stays stopped.
- A list of steps with a seed, written down before each is sent, so that the same thing happens again.

**Takeaway**: **Before you build a program that prints more, ask the one that failed: keep its core, and let a debugger write down each pass of the place that you suspect.**
