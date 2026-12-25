# Architecture: A function without an unwind entry takes the one before it

**Date**: 2026-12-24
**Lesson**: In a Mach-O program, code that has no entry in the unwind table belongs to the entry before it. A trace through such code is right or endless by the luck of the link order.

**Why**: `__unwind_info` lists where each function begins and how its frame is left; a walker takes the last entry at or before the address. Apple's linker writes an empty entry where a function has none. Zig's Mach-O linker writes one only for an object that has some unwind information, so a library compiled without any gets the entry of whatever stands before it. Zig std's walker checks an entry that points to DWARF against the function's range and refuses a foreign one; it then follows the frame pointers, which arm64 Macs guarantee. A compact entry has no range to check. "No frame, the caller is in the link register" is then believed for every function of the library, and since that register is never restored, the walk stands still.

**What Happened**: clang makes no unwind table on arm64 Macs for C++ that is compiled without exceptions, so V8 never had one there. Traces through V8 were right all the same, because the entry before it was a DWARF one. The archives with V8's profiles (GitHub #51) came out of one link in another order: zlib's `adler32`, which has no frame, stood before V8, and every trace that met V8's C++ said one frame ten thousand times, on stderr and in the crash log. Tests, counts, a smoke program for each target with a check that fails on purpose, and a reader of crash logs had all passed. A check made to fail in the real release crane showed it at once.

**Fix**: V8 is compiled with `-funwind-tables` there (scripts/build-v8-15.7.sh, "UNWIND TABLES"), and the build's `verify` step counts the entries against the functions. `tests/v8/stack_trace_through_engine_test.zig` walks through V8 on every target. The crash handler takes its frames once, writes a repeated one once with a count, and stops after 1,024.

**Takeaway**: **After any change in how a library is compiled or linked, crash the shipped program inside that library, on each target, and read the trace down to `main`.**
