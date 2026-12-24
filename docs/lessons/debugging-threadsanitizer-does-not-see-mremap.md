# Debugging: ThreadSanitizer does not see mremap()

**Date**: 2026-12-23
**Lesson**: A page that `mremap()` moves keeps the history that its old address had for ThreadSanitizer, so two threads that never shared a byte can be reported as a race. A thread-checked program must grow its memory by copying.

**Why**: ThreadSanitizer keeps a shadow of each address and learns about new and freed memory from the calls it intercepts: `mmap`, `munmap`, `malloc`, `free`. It does not intercept `mremap`. Zig's page allocator grows a large block with it on Linux, and the kernel gives the old address to the next `mmap` of another thread, whose writes then meet the accesses that the first thread made there before the move.

**What Happened**: `tests/fetch/async_fetch_test.zig` was reported as a race in about one run of six, always between the transfer thread's buffer and another thread's list, with stacks that had no object in common. The two addresses were the same number at different times: 20 of 24 runs were clean with `mremap` and 24 of 24 with `mremap` refused. The report had cost three re-runs of a batch's thread-checked files before anybody read the addresses.

**Fix**:
1. The test runner exports an `mremap` that refuses when the program is built with `-Dsanitize-thread` (tests/test_runner/runner.zig, GitHub #1039): the allocator then allocates, copies and frees, and all three are seen.
2. When a race names two owners that have nothing to do with each other, compare the addresses with the program's `mmap` and `mremap` calls (`strace -f -e trace=memory`) before reading more code.

**Takeaway**: **A checker reports what it was told. Before a report that makes no sense is called a flake, ask which system call the checker cannot see.**
