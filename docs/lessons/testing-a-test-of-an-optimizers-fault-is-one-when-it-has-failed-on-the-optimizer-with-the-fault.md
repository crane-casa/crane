# Testing: A test of an optimizer's fault is one when it has failed on the optimizer with the fault

**Date**: 2026-12-26
**Lesson**: A small loop that reads like the fault mostly does not show it. The compiler removes it, compiles only a part of it, or does something else to it first. Each case has to be seen failing by itself, on the engine that has the fault.

**Why**: What an optimizing compiler does to a loop depends on how the function came to it and on what else stands in the loop. None of that is in the source text of the test.

**What Happened**: Seven loops were to pin that a script can always be ended (GitHub #1613, `tests/v8/rel1613_loop_interrupt_test.zig`). On the V8 with the fault only three failed. The others passed for five reasons, found one after the other:
- What the loop made was used by nobody, so V8 did not make it, and nothing was left of the loop.
- The function was called once. V8 then compiles it from inside its running loop (on-stack replacement), and sees nothing of what stands before that loop, or around it. It has to be called often first, and then once with the long count.
- It kept what it made in `globalThis.kept`. In a page that is a call, and a call hears that the script is to end. A variable of the script is written in the compiled code itself.
- The loop had fewer than 80 operations, so V8 put four turns into one, and one of the four checks stayed.
- The counter that was to wrap around began at 2147483000, which is no small integer: V8 compared numbers there and counted nothing.

**Fix**: Run each case on the old archives (`-Dv8-dir=`) and read which failed, by name. When one passes there, ask V8 what it saw. The project publishes its newest shell for every system, a release and a debug build (`https://storage.googleapis.com/chromium-v8/official/canary/v8-linux64-dbg-<version>.zip`, the number in `v8-linux64-dbg-latest.json`). The debug build says what each phase decided (`--turboshaft-trace-unrolling`), and an attempt takes seconds, not a build of Crane. V8's own regression test of a neighbouring fault (`test/mjsunit/turboshaft`) shows the shape that its authors needed.

**Takeaway**: **"It passes with the repair" says nothing of a test for a compiler. Keep the engine with the fault at hand until every case has failed on it.**
