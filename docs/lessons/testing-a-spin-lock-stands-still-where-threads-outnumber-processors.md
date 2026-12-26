# Testing: A spin lock stands still where threads outnumber processors - hold the test to one

**Date**: 2026-12-26
**Lesson**: A lock that spins is quick while its holder runs. With more threads than processors the spinners keep the holder off, and what takes a second takes minutes. Hold a test that starts many threads to one processor, and to two, before you trust it.

**Why**: A loop of compare-and-swap never tells the scheduler that it waits. Each spinner uses up its whole turn, and the holder gets its next one only after all of them, once for every time that the lock changes hands.

**What Happened**: The HTTPS server of tests/fetch/refused_upload_server.zig has a thread for each connection, twenty of them and more. Its log and its random stream each stood behind such a loop, as in the server that it was modelled on. All was well on both systems until the thread checker ran it on a loaded host: two of six tests gave up after 60 seconds. It reported no race, and three rounds more of the same program took 17 seconds. Held to two processors, the test stood still each time, and a debugger showed why: 13 connection threads in `Server.lock`, and the client's thread asleep in its poll, waiting for that server.

**Fix**: `std.Io.Mutex` through `std.Io.Threaded.mutexLockUncancelable`, which puts a waiter to sleep. Under the thread checker a round of all six tests now takes 9 seconds on two processors and 10 on one:

```bash
taskset -c 20,21 <test_launcher> <tests-fetch> --name=tests-fetch --verify=refused_upload_test.test. --verify-batched=4 --verify-alone=0 --sanitize-thread
```

**Takeaway**: **When a test stands still now and then, hold it to one processor: what waits by spinning then stands still every time, and a debugger names the lock. In a test's server a lock sleeps.**
