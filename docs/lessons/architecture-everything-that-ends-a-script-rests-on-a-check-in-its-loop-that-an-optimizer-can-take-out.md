# Architecture: Everything that ends a script rests on a check in its loop, that an optimizer can take out

**Date**: 2026-12-26
**Lesson**: `worker.terminate()`, closing a tab, closing the browser and an agent's memory limit are one mechanism: `Isolate::TerminateExecution` sets a flag, and the script's next check for interrupts reads it. A loop whose check is gone hears none of them.

**Why**: V8's optimizing compiler leaves the check out of a loop that it knows to make fewer than 5,000 turns (`src/compiler/turboshaft/loop-unrolling-reducer.h`, `LoopStackCheckElisionReducer`). In V8 16.0 it did not drop the check *of that loop* but the next one that it met. A loop that V8 makes itself has none, the one that fills `new Array(100)` with holes for example, so an endless loop around it lost its own. V8 has repaired two neighbours of this fault (a counter that wraps around, a very large function), and not this one.

**What Happened**: Two reports that looked like two faults. A script that went past its agent's memory limit was not ended (GitHub #1612), though `memory_limit.zig` did all that it should: the callback came at the limit, the script was asked to end, the limit was raised once so that it could, and the callback came again 1 GiB later, and again. And a worker ran on at full load after `terminate()`, and kept its browser from closing (#1613). The first looked like a fault of the limit and the second like one of the worker's end. Both programs ended at once with `--no-turboshaft-loop-unrolling`.

**Fix**: `scripts/v8-patches/0003-a-loops-check-goes-with-that-loop-alone.patch`: the analyzer notes the blocks of the short loops, and a check goes if it is in one of them. The flag would have done it too, and cost three rows of the performance suite between 33 and 44 percent, because it also stops V8 from unrolling loops.

**Takeaway**: **A script that was asked to end and runs on has lost its check: ask that before you look at whoever asked. Change what the loop allocates (its size, by whom it is filled) and try the optimizer's flags one at a time; two symptoms that one flag cures are one fault.**
