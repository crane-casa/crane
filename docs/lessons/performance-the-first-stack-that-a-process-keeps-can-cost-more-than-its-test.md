# Performance: The first stack that a process keeps can cost more than its test

**Date**: 2026-12-27
**Lesson**: A Debug program with debug information sorts all of its functions when it follows its first stack. A test's allocator keeps the stack of every allocation, so each test process of the browser did it, for 3.7 billion instructions, before its test did anything.

**Why**: To follow a stack, std.debug must find the function that an address is in, and the program's `.eh_frame` lists the functions in no order. A linker writes a sorted list beside it for this purpose. Zig 0.17.1 makes its own all the same (std/debug/SelfInfo/Elf.zig, `loadUnwindSections`), and the compiler's own linker for x86-64 writes none. Sorting 384,000 functions is quick in a release and slow in a Debug program, whose sort is a Debug sort.

**What Happened**: Three ways to build the tests on x86-64 Linux were compared for GitHub #1861, by what each took to build. A program with debug information looked best by far: half of the work. Then the run was measured too: `tests/html` took 40,650 billion instructions with debug information and 14,643 without. The first explanation, "its allocator keeps a stack of each allocation", was a guess and half wrong. `perf record` of one test process named the sort and its reader as nine tenths of it.

Nobody had seen it, because nothing was slower than the day before: every run with debug information had always been so.

**Fix**: tests/test_runner/unwind_table.zig makes the list at the start of the process, by plain loads and a sort by digits, in 0.14 billion instructions, and gives it to std.debug. The run of `tests/html` takes 15,675 billion now. A test compares it with the one that std.debug makes, function by function. What it does not know it leaves to std.debug.

**Takeaway**: **Profile one process of a suite, alone, beside the same process built another way. What every process does before its first test is in no test's time, and it is multiplied by all of them. And measure the run together with the build: the way that builds with half of the work took three times as much to run.**
