# Performance: A check under NDEBUG is in the release when nobody defines NDEBUG

**Date**: 2026-12-23
**Lesson**: No build of Crane's defines `NDEBUG` for src/runtime/engines/v8/v8_wrapper.cpp, not the release's either. What stands there under `#ifndef NDEBUG` or in `assert` runs on every page. A comparison that is meant for tests alone stands under `#if CRANE_FOR_TESTS`.

**Why**: CMake defines `NDEBUG` for a release build and so do most projects' scripts, so `#ifndef NDEBUG` reads like "in Debug". Zig's build passes `-O` and its own sanitizer settings to clang and defines nothing. Zig's own `builtin.mode == .debug` is another matter: that one is the module's mode.

**What Happened**: Lane node650 kept what an options object's shape says about its members, and had the wrapper compare that with the object itself under `#ifndef NDEBUG`. The release console asked the object three times for each of the members that the shape had just answered for: 35,000 instructions of a `MouseEvent` with one option.

**Fix**: `#if CRANE_FOR_TESTS` around the comparison (f7c5b068e): the tests' programs, gc_bench and the bug-finding runner have it, the console, the production WPT runner and the library have not (engine_build.zig, `requestFlags`). The other places under `NDEBUG` in that file are checks that Crane means to keep in production: they stay.

**Takeaway**: **Before you put a costly comparison under a macro, look at which builds define it, and read the release console's count once with the comparison taken out: if it moves, the comparison was in it.**
