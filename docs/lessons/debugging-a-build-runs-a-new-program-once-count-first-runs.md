# Debugging: A build runs a new program once, a hand runs it again: count first runs

**Date**: 2027-01-01
**Lesson**: A program that a build makes and runs once meets each page of itself cold, and on a Mac the system checks its signature page by page. Its threads come in another order then. To make a build's rare result by hand, copy the program to a new file for each run.

**Why**: Run again from one file everything is warm, and the thread that always wins always wins. What differs in a first run is only time, so nothing that one looks for (flags, environment, working folder, priority) shows it.

**What Happened**: V8's startup data came out as one other file in 9 of some 60 builds on two Macs (GitHub #2621). The very generator that had made it gave the usual file 133 of 133 times by hand, and 1,298 of 1,300 in all. Copied to a new file for each run it gave the other one in 11 of 100. It was a worker thread of V8's that did its part of a collection beside the collecting thread, `--predictable` or not.

**Fix**:
1. `cat program > new; chmod +x new; ./new` for each run, one at a time, and count the different results by their sums.
2. With a rate of some per cent, take one suspect away and count again in turns with the old program: 0 of 1,200 beside 76 of 1,200 said which it was.
3. Then ask for a test that fails every time, and see it fail with the program of both hosts. Two attempts to hold the order (a worker that does its part before the other thread's, or behind it) gave the usual file. The first looked right once: the build's own file was the rare one that day, so the test failed for the other reason. Look at the sum of the file that a test compares with.
4. Where the overlap itself cannot be held, count what makes it possible: the test counts what the worker threads are given, which was something every time and has to be nothing.

**Takeaway**: **When a build gets what your hand does not, run a fresh copy of the program each time.**
