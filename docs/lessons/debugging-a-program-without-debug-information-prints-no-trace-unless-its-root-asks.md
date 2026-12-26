# Debugging: A program without debug information prints no trace unless its root asks for one

**Date**: 2026-12-26
**Lesson**: std decides from a program's debug information, when it compiles it, whether the program can print a stack trace. One built with `-fstrip` says `Cannot print stack trace: stack tracing is disabled`, and a crash that comes once in ten thousand runs is lost.

**Why**: `std.Options.allow_stack_tracing` is `!builtin.strip_debug_info` by default. What a trace needs is the unwind tables, which a stripped program keeps; the names can come from another file, later.

**What Happened**: The pool's builds were to leave the debug information out of the programs that run Crane (`-Dstrip-programs`, GitHub #1453), which is two thirds of the compiler's work on them. A crash was to be read with a build of the same commit that has the names. With std's default there was no address to look up. With the default changed there were addresses, but as they are in memory: on macOS a program is loaded somewhere else each time, and nothing in the trace said where.

**Fix**:
1. The root of every program that may be built without debug information declares `pub const std_options: std.Options = .{ .allow_stack_tracing = true };`.
2. The program says which build it is and where it was loaded before the trace begins (`writeLoadedAt` in `tools/crash_handler.zig`), and `zig build crash-symbols` reads both.
3. Nothing of Crane's asks `builtin.strip_debug_info` in a program: a line that only the stripped one prints makes its code another's, and the program with the names cannot answer for it any more. `crash-symbols --crashed=` compares the two byte for byte.

**Takeaway**: **Keep the stripped program's code the same as that of the one with the names, and let it say its build ID, where it was loaded and its frames: then a crash that never comes again can still be read.**
