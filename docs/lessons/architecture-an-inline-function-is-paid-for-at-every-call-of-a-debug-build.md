# Architecture: An inline function is paid for at every call of a Debug build

**Date**: 2026-12-26
**Lesson**: An `inline fn` is analysed, compiled and described to a debugger again at each place that calls it, in every build. A function that is inline only so that the release is fast says `callconv(hot)`: inline in a release, plain in a Debug build. `zig build check-inlined-calls` counts what is left.

**Why**: Zig inlines an `inline fn` while it analyses the caller, before any optimizer. In a Debug build nobody is served by that. And the debug information is worse than one record for each call. The compiler's writer keeps the records of inlined calls in a table whose hash is the same for all of them, so each new one is compared with those before it: the work grows with the square of their number.

**What Happened**: A Debug `crane` for arm64 Linux took 10.2 trillion instructions, most of them after the analysis and before LLVM had begun. It had 630,000 inlined calls, 3,150 for each 1,000 of its functions; now it has 341. The readers of a binding call's words made 190,000 of them, `invariant.assert` 124,000. 201 functions were inline for their speed alone: a read of a node's field, a check that costs a compare.

**Fix**:
1. `callconv(hot)` in place of `inline` (`hot` in src/base/invariant.zig). A function that must be inline stays `inline`: one that returns a comptime value, takes the caller's `@src()` or `@returnAddress()`, or moves the caller's stack. So does one whose answer decides what is compiled: of a constant id, `if (id.isStatic()) ... else ...` compiles one branch when `isStatic` is inline, and both when it is not, and the other may not be legal (a test's was not). So does an operation of the engine's or the platform's protocol, which is known by it: a test counts them.
2. A check that must say its caller's place is one function in a Debug build, and starts the trace at its caller (`invariant.assert`).
3. Frames change size with it. A test that counts how deep a recursion goes before the stack ends must not care which call finds the end.
4. A new `inline fn` says why it must be one, in a line `// inline: <why>` above it: `zig build lint-inline` asks. While this was made, other work brought 57 new ones in one day.
5. Count, do not guess: `zig build inlined-calls -- <program>` reads the calls from a program's debug information and says which functions have the most.

After it: 2.3 trillion instructions, and LLVM's memory from 17.8 to 12.4 GB; on x86-64 Linux, where Zig makes the code itself, 701 to 565 billion, and the program 2.6 to 1.7 GB. The release is the same: there `hot` is inline.

**Takeaway**: **Write `inline fn` only where the meaning needs it. For speed write `callconv(hot)`, and let the count of inlined calls only go down.**
