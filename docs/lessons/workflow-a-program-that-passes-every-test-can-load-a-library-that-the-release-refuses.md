# Workflow: A program that passes every test can load a library that the release refuses

**Date**: 2026-12-26
**Status** (2026-12-27): V8 is linked as it is published again (docs/building-v8.md, "Stock V8"). So the check lets the Mac's `/usr/lib/libc++.1.dylib` through, on a Mac alone, and `lib/crane-link.txt` names `libc++abi` beside it for the C program (`tools/release/bundle_archive.zig`). The lesson holds: the check asks at every merge, and the one library has its reason where it is allowed.
**Lesson**: Which libraries a program loads is a property of the program that no test sees, because every machine that runs the tests has them. The release tool asks, at the very end. The smoke of every merge asks now too.

**Why**: Since version 16.0 Chromium takes the C++ ABI library from the system on a Mac, so an archive of V8 made its way has none inside, and a program linked with it loads `/usr/lib/libc++.1.dylib`. A release of Crane loads nothing but what every machine has and brings the rest along (`tools/release/linkage.zig`). The archive's own self-test, Crane's 26,000 tests, the web's tests, test262 and `crane-smoke` run a program, and it runs.

**What Happened**: The update to V8 16.0 (GitHub #1354) had passed all of these on both systems when a dry run of the release refused both Mac programs, 35 minutes in: "loads /usr/lib/libc++.1.dylib, which is not the system's: link it statically". I had seen the library in the archive's list of system libraries days before, written a paragraph on why Chromium wants it so, and not asked who else reads that list. The archives had been published already. They were made again, under a new name, with the library inside.

To let the library through the check would have been the short way, and by itself wrong: the release's remaining steps, run by hand with the check left out, stopped at the last one. The C program that links `libcrane` found no `__cxa_rethrow_primary_exception`. The archive had named the system's `libc++.1`, because that library passes on what the system's `libc++abi` has, and it does not pass on this one.

**Fix**:
- `zig build crane-smoke` reads what the program loads with the release tool's own check (`foreignLibraries` in `tools/release/smoke.zig`), so a merge is refused where a release would be.
- An update of the engine goes through a dry run of the release *before* its archives are published, not after the tests.
- When an engine's build tells you of a new system library, look at once for the place that says which ones a release may load.

**Takeaway**: **Tests ask what a program does, a release asks what it is. Put each question that only the release asks into the check that every merge passes, and make the dry run before anything is published that cannot be taken back.**
