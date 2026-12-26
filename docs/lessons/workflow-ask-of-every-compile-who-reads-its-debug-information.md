# Workflow: Ask of every compile who reads its debug information

**Status** (2026-12-26): the snapshot generator has no interface's steps in it any more and is compiled in 3 to 6 seconds (GitHub #1816), still without debug information. A `-Dsanitize-thread` build runs the same one.

**Date**: 2026-12-24
**Lesson**: Where LLVM compiles a Debug program, most of the work and half of the memory is its debug information. A program that a build makes, runs once and throws away needs none.

**Why**: A program gets its debug information by default, and nothing in a build says who reads it. For Crane's snapshot generator nobody does: it runs for a fifth of a second, writes one file, and names the step that failed in its own log.

**What Happened**: Lane nightly1 was to make the nightly shorter by running its builds side by side. The pool's record of each compile (`~/crane-mem-roots.log`) showed what stood in the longest of them: beside the release program of linux-arm64, 24 minutes and 17 GB went into the snapshot generator. In November its optimize mode had been chosen by measurement, Debug against ReleaseSafe, and the size of the compile taken as given. The question of what the compile was for had not been asked. One flag, `strip`, on the generator's root module:

| compile of the generator | with debug information | without |
|---|---|---|
| arm64 Linux (LLVM) | 861 s, 17 GB | 105 s, 8.6 GB |
| arm64 macOS (LLVM) | 579 s, 14 GB | 82 s, 6.5 GB |
| x86-64 macOS (LLVM) | 395 s, 14 GB | 76 s, 6.2 GB |
| x86-64 Linux (Zig's own backend) | 94 s, 4.3 GB | 101 s, 2.5 GB |

The tests' programs were the same case. `-Dstrip-tests` had been there for two days, for the disk's sake, and used on x86-64 Linux alone, where it saves no time: on a Mac `tests-html` went from 849 s and 18.6 GB to 109 s and 9.0 GB, on arm64 Linux from 1386 s and 23 GB to 141 s and 12 GB. The rule that kept the lanes' tests off those hosts had been made from the first pair of numbers.

The snapshot is the same byte for byte in both forms on each. The two smaller forms that were tried beside it are no way out: a ReleaseSmall generator does not compile, and a ReleaseSafe one writes another snapshot, because its linker folds equal functions.

**Fix**: `src/runtime/engines/v8/build/snapshot_generator_mode.zig` `strips`: no debug information unless `-Dsnapshot-generator-strip=false` asks for it, but in a `-Dsanitize-thread` build, whose reports name lines. Prove such a change by the output: the program's own result, compared byte for byte in both forms, on every system it is built on.

**Takeaway**: **Before you run a slow compile beside others, ask what in its output nobody reads. For an LLVM Debug build the first answer is the debug information.**
