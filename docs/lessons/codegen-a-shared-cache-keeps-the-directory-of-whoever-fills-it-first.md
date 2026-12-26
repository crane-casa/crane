# Codegen: A shared cache keeps the directory of whoever fills it first

**Date**: 2026-12-25
**Lesson**: What Zig builds for itself and keeps in its global cache - glibc's start files, libunwind - has the name of the directory that the command ran in, and that directory is not part of what the cache looks it up by. So every command that uses a release's cache runs in the release's own tree.

**Why**: A compiler writes the directory that it was started in into the debug information (`DW_AT_comp_dir`). For Crane's own objects that is the build's directory. For what Zig makes in passing it is the directory of whichever command needed it first, and everybody after that gets the same files.

**What Happened**: The last check of a nightly links a C program for arm64 Linux with `zig cc` (tools/release/main.zig `libraryConsumerCheck`). It ran where the release tool had been started, not in the release root. For months that did no harm: the program had been built before it, in the release root, and had filled the cache. On the day that the pinned Zig changed, a dry run of an older commit ended with that check. Outside a tree the build hosts' `zig` takes the newest pin, for which the cache had nothing. The start files were built there and then, with the name of a build host's directory in them. The next dry run linked them into the arm64 program and was refused after 93 minutes, at its end: `BuilderPaths`. The nightly of that night would have ended the same way.

**Fix**:
1. One function starts Zig (`targets.zigIn`), and it wants the tree. A test holds main.zig to that one way.
2. To see who wrote what: `llvm-dwarfdump -r 0 <file>` and look for `DW_AT_comp_dir`, with the name of the source above it. A source of `zig-lib/libc/` is not yours.
3. To repair a cache: the entries and manifests that one command made have its two seconds as their time. Put them aside, run the same command in the right directory, and see that the manifests come back under the same names.

**Takeaway**: **Before a command may use a shared cache, ask what of itself it leaves there: its directory, its version, its environment.** It fails for the one who comes after, and long after.
