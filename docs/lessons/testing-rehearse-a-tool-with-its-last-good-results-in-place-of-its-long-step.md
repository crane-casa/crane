# Testing: Rehearse a tool with its last good results in place of its long step

**Date**: 2026-12-24
**Lesson**: A tool whose real run takes hours and two machines is tested in minutes when a stand-in takes the place of its long step and hands over the results of the last good run. All the rest runs for real, and its output has something to be compared with byte for byte.

**Why**: A release tool is mostly not the compile: it holds queues, decides what fits into memory, labels and keeps logs, strips, packs, checks, runs the program, links a consumer, copies between machines, and gives the hosts back. None of that needs the compile to be real, and all of it can be wrong in a way that no unit test sees.

**What Happened**: Lane nightly1 changed the order of the nightly's builds: nine beside each other where there had been one at a time. A real run was to be had once, in the evening, for an hour and a half on two hosts that others wait for. The tool takes the compiler from an environment variable (`CRANE_RELEASE_ZIG`), so a script stood in for `zig build`: it looked at its arguments, put the published program or library of that target where the build would have put it, slept for some seconds, and failed when it was told to. Run on macOS and on Linux beside other people's work, it showed within minutes that

- with nothing failing, the archives were the published ones, byte for byte, where the published file is what the build leaves (the libraries, and both macOS programs);
- with one build failing, the others went on, nothing was marked as made, and the failed log came out in one piece;
- a build that did not fit waited for another one's end, and each host was given back before the packing.

What it cannot show: how long the builds take beside each other and what they hold. And a file that the tool changes on its way (the Linux program is stripped before it is packed) cannot be put back into the state before.

**Fix**: Give a tool one place where its long step's command comes from, and let the rehearsal set it. Fetch the last results by the same names. Write down what may differ before looking at the comparison.

**Takeaway**: **Put a stand-in where the hours are, let it hand over the last good result, and run everything else for real.**
