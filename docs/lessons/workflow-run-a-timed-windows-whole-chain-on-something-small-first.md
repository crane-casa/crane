# Workflow: Run a timed window's whole chain on something small before the host is drained for it

**Date**: 2026-12-23
**Lesson**: A window whose second step reads what the first one wrote is tested by running all of its steps once on a tiny program, not by checking that its input files are there.

**Why**: A window is the one job that cannot simply be repeated: a host was drained for it and other lanes wait behind it. The steps between its inputs and its result are new code that has never run together, and each of them can put its output elsewhere than the next one looks.

**What Happened**: Lane rel805 timed two ways to build the release crane on a drained host. The steps were the compiler's own command lines, recorded from a build, with an output path added at the end: `zig build-exe @args -femit-llvm-bc=<path>`. The script had a `check` mode, which found every recorded file. In the window the compile ran for ten minutes and exited with 0, and the optimizer after it ended in 0.1 s: there was no file at `<path>`. The recorded line already had a plain `-femit-llvm-bc`, and that one won, so the output lay beside the source tree under its default name. A program of one line showed it in ten seconds.

**Fix**: The code was whole, only elsewhere, so a second window of four minutes ran the two steps that were left. A recorded command line keeps its own outputs: replace the flag in it, do not add another. And before a window is queued, run its script on a program of one line and read every figure that it prints.

**Takeaway**: **`check` that the inputs exist is not a test of the chain. Run the whole window once on something that takes seconds.**
