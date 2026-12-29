# Performance: Storage that is kept by type can save instructions and be colder than the heap's

**Date**: 2026-12-29
**Lesson**: Writing a new node into a dead one's storage saves the heap's instructions. Whether it is quicker is said by the fetches from main memory, and those can grow by more than the instructions fall.

**Why**: What waits for reuse waits by type, and the newest of each type may not be taken (runtime.DeadStorage `leastAge`). A list of rows is of eight types, so its nodes come from eight places that were last touched a collection ago. The heap hands out what it was given back a moment before, side by side for all types of one size.

**What Happened**: The nodes that `innerHTML` makes never went into the storage of dead ones, clones do. That looked like the cause of the time that a page spends on its dead rows (GitHub #1995), and three lines repaired it. One program with the reuse on and off by turns, for the list test of jQuery in Speedometer 3.1:

| for one iteration, ten rounds, the middle | the heap's | dead nodes' |
|---|---:|---:|
| instructions, x86-64 Linux | 1,615 M | 1,589 M |
| cycles | 1,409 M | 1,402 M |
| fetches from main memory | 1.52 M | 1.70 M |
| fetches from the shared cache | 3.01 M | 3.32 M |
| time on an Apple M-series Mac, twelve rounds | 88.0 ms | 90.9 ms |

The host was busy, and the cycles say no more than that nothing was won. The repair was not taken.

**Fix**: Build one program with a switch in the environment, run both ways by turns, and count `ls_dmnd_fills_from_sys.dram_io_all:u` (or what the processor has for it) beside the instructions.

**Takeaway**: **A change that moves where objects lie is not judged by its instructions. Count the fetches from main memory too, before the change is written out and tested.**
