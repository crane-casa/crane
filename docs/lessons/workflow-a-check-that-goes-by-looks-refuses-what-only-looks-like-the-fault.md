# Workflow: A check that goes by looks refuses what only looks like the fault

**Date**: 2026-12-25
**Lesson**: A check over what a tool made has to know what the tool was told. "It looks like what the tool does when it goes wrong" is not evidence, and the first thing that looks so for another reason stops everybody's build.

**Why**: The release's optimizer makes private what no library names, and may then change how such a function takes its arguments. A check reads the objects that come of it and refuses one that still shows such a function under a library's name (GitHub #1394). Of a Mach-O program the optimizer is told the libraries' names, and the check asked that list. Of an ELF program the optimizer reads the libraries itself, so the check had no list and went by the look: what was private and is seen again comes out hidden and for the whole link. A function that its own source hides looks the same.

**What Happened**: The JPEG kernels (GitHub #1175) are such functions: Zig, hidden, and called by name from the C code of the JPEG library. The check was written on one branch and the kernels on another, by the same lane, on the same night. Each branch had its proofs. Their union was built as a release for one system, the Mac, where the check has its list, and passed. In the batch's joined tree the release crane for x86-64 Linux did not build, and three lanes that needed it waited.

The kernels were right all along. A debugger that stops the finished program at its `main` and calls each of them as C does gave every sample as the library's own arithmetic has it.

**Fix**: The optimizer is told the names on every system (`-u`), and the check goes by what it was told (`tools/release/taken_symbols.zig`). The program on which the tool is tried has a library now whose C code calls a hidden function of it.

**Takeaway**: **Let a check ask for the reason, not for the look: give the tool its orders in words that the check can read too.** And two changes of your own that go into one batch are one change: build the release program of their union on each system before you hand either in.
