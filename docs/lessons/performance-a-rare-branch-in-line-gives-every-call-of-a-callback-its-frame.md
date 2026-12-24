# Performance: A Rare Branch In Line Gives Every Call Of A Callback Its Frame

**Date**: 2026-12-23
**Lesson**: A path that a callback takes once for an object, written in line in it, is paid for by every call: its registers are saved
and, when it has an array on the stack, the compiler guards the frame.

**Why**: The registers that a function has to give back are pushed at its first instruction, for the path that needs the most of them.
A build with stack protectors reads the guard word there too, and compares it at each return, in every function that has a buffer
anywhere in it.

**What Happened**: `controller.signal` is a read of a wrapper that stands already: 47 instructions in its callback. Batch 16 taught the
binding to answer the first read as well, the one that makes the signal and ties the two wrappers (GitHub #950). That path is taken
once for a controller, and saved `new AbortController().signal` 14,000 instructions. It was compiled into the callback: five pushes and
five pops, a frame of 72 bytes and the guard, 65 instructions for every read after the first. The row `dom.signal-read` came out at 1.039
in instructions and 1.148 in cycles, with none of the code changed that it runs. The profile only said that the callback had grown;
the two machine codes side by side (`objdump` of the same symbol in both programs) said why in their first ten lines.

**Fix**: `noinline fn` for the path that is taken once, with the reason beside it. The hot path is a leaf again, with one register to
save.

**Takeaway**: **When you add a path to a hot callback for a case that comes once for an object, give it a function of its own, and
read the first ten instructions of the callback before and after.** A row that is slower with none of its own code changed has a new
prologue as often as a new branch.
