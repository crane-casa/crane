# Testing: A thread-checked count holds the checker's own work

**Date**: 2026-12-23
**Lesson**: ThreadSanitizer searches another thread's trace for each address it holds for a race, two million instructions a time, and says nothing when its suppressions name the place. A count of instructions has all of that work, in one process and not in the next.

**Why**: What decides is the address: whether another thread, one whose order the checker cannot see, was there before. V8's worker threads give back pages where V8's pointer tables live, V8 makes the next table there, and the binding's first look at each wrapper's entry is then a race to the worker's mmap64. In a process where a worker freed that range every page has it; where the main thread did, none has.

**What Happened**: The test that checking a radio button costs the same in a large page as in a small one failed in the last gate of a merge train: 41 million instructions beside 3,000 elements, 245 beside 12,000, in all three tries. It read as a walk of the page at each check, and a process alone failed one time in four. A sampled profile (`perf record -e instructions:u -c 1000003 -g`) of processes that passed answered it: one of them had the extra 200 million in the small page, and they were `__tsan::ReportRace` and `RestoreStack`, below the setter and not in it.

**Fix**: `instruction_count.Counter` tells the checker to leave the thread's accesses alone while it counts (`__tsan_ignore_thread_begin`), and follows its locks as before. To see what a suppressed race is, run the program with `TSAN_OPTIONS=halt_on_error=0:log_path=<file>` and a suppressions file whose lines say `race_top:`.

**Takeaway**: **When a count is one figure in one process and another in the next, profile one that passed too: the work is there as well, on the other side of the comparison, and its name says whose it is.**
