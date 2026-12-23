# Performance: A counter nobody reads is still one variable every thread writes

**Date**: 2026-12-22
**Lesson**: A statistic kept with an atomic add on a path every operation takes costs a locked instruction each time, and when the variable is the process's, browsers on threads of their own wait for each other at it. Look for locked instructions by their cycles, not for functions by their instructions: the add is one instruction of a function that looks cheap.

**Why**: An uncontended `lock add` is about 20 cycles on x86_64, which is one instruction in a profile of instructions. Contended, the cache line that holds the variable travels between cores and each add waits for it.

**What Happened**: Lane str652 (GitHub #652) had rows at Chrome's instructions and above its cycles. A sample of cycles by instruction, grouped by what each locked instruction was for, gave 23 to 41% of a stream operation's cycles to locked instructions:
- V8 counts every global handle it makes and frees in a statistics counter (`global_handles`, src/handles/global-handles.cc). With no counter function set, every counter of every isolate of the process is the same variable (`unused_counter_dump`, src/logging/counters.cc). One handle made and freed took 12.0, 32, 158 and 293 ns with 1, 2, 8 and 16 threads each at its own isolate; 5.8, 5.8, 6.2 and 8.5 ns with the two adds taken out; 17 ns on any number with a variable for each isolate (GitHub #802).
- Crane counted its live object and context handles the same way, in every build, for the test runner alone (GitHub #775).

**Fix**:
1. Isolate::SetCounterFunction with a function that gives that one counter a place in the isolate's own record and no place to any other: the threads stop waiting for each other. (The two adds stay: they are V8's.)
2. Crane's counts are compiled into the builds that read them - the test programs, the bug-finding WPT runner, gc_bench - and into no other.
3. Fewer handles: a traced hold or a link counts nothing.

**Takeaway**: **When cycles stand above what the instructions say, sample cycles by instruction address and group the locked ones by purpose; and a diagnostic count goes into the builds that read it, in the record of the thread that writes it - never into one variable of the process.**
