# Performance: A tool that shares its module with its tests is built as they are

**Date**: 2026-12-26
**Lesson**: What the build gives the modules of its tests - the thread checker, a mode, no debug information - every program with the same module gets too. A tool is written in one file with its tests, so the two have one root module.

**Why**: `addExecutable` and `addTest` are given the same `*std.Build.Module`. A pass at the end of `build` that walks the tests' modules and sets a field of each does not see who else has them.

**What Happened**: A thread-checked run of `tests/html` took more than an hour on arm64 Linux. The list of processes showed why: beside each test process of one second stood the program that tells the checker the names of functions, with 6 to 19 seconds. It had been written to answer in a fraction of one (GitHub #1223). `perf` named `__tsan_read8` as its first function: it had the thread checker in it, and so had 41 other tools of the build. It began when the tool was given tests that run on every host, two days before. The answers stayed right, so nothing failed.

It had happened once before, to the program that writes the engine's startup data (GitHub #1751). The check that was written then looked only at programs with the browser in them.

**Fix**:
1. Before the tests' modules get the checker, every other program without the engine gets modules of its own (build.zig, `instrumentForThreadSanitizer`). They are what every other build makes it from, so it comes from the same cache.
2. The check looks at every program that a build of the tests reaches, and names each that has a module of the tests with the checker in it (`checkThreadChecked`).

**Takeaway**: **A run that is slow and right fails no test. Look at the list of processes once: the program that takes the time is often none of those that you are waiting for. And when a check is written for a case that was found, let it ask its question of every case.**
