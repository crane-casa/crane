# Testing: Stop a Test's Process to See What a Slow Host Does to It

**Date**: 2026-12-27
**Lesson**: SIGSTOP at a random moment and SIGCONT thirty seconds later show in every run of an ordinary build what a test does by chance on a slow host or under a thread checker. And a test that counts full collections has to ask who began them, for V8 has some by the clock.

**Why**: V8's memory reducer (16.0, src/heap/memory-reducer.cc) looks at a page eight seconds after a full collection that left 10 MB more than its last run did. If the page allocates slowly then, it collects fully, and once more half a second later, whatever the page holds. A test is through long before. In a process that stands still for a while the timer is due when it goes on, and the page has allocated little.

**What Happened**: A test lets a page make and drop 40 MB of nodes in forty tasks, and allows one full collection beside the young ones. In a thread-checked run of 202 files it had three once. The checker needs longer than eight seconds there to name the functions of one suppressed report. Counted by cause, two of the three were V8's memory reducer's. Two ways to force that in an ordinary build failed first: with V8's timer set to 100 ms nothing failed, nor with a stop of ten seconds beside that, for V8 smooths the page's allocation rate over seconds and asks whether that is low. With a stop of thirty seconds and V8's timer as it is, 28 of 32 runs of the test failed, and three more tests of the same file failed with it. In each of the 82 runs that failed at most one full collection was not by the clock.

**Fix**:
1. Force it: start the test, wait for a random moment within its time, `kill -STOP` its process, wait 30 s, `kill -CONT`. The processes stand still meanwhile, so two dozen at once cost a host nothing. The thread checker beside busy loops took 25 minutes for four runs, of which three failed.
2. Count by cause, and leave the bound as it is: the platform that the embedder gives V8 is told which file posted a task (`v8::SourceLocation`), so it knows the memory reducer's timer when it runs it, and a marking that begins inside that task is by the clock (`full_gcs_by_the_clock`, `fullCollectionsByTheClock()` in tests/html/natural_collection.zig).

**Takeaway**: **A wider bound would have hidden a page that really collects three times. Find out who began each of the things that you count, and stop the process to have the slow host in every run.**
