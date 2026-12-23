# Testing: A test of a deep tree needs little stack for each level, not many levels

**Date**: 2026-12-23
**Lesson**: A walk that calls itself for each level is found by how little stack a level has, so take the stack down and leave the depth where it is cheap.

**Why**: Every level costs time - it is parsed, walked by whatever the test asks, and freed - and a test that changed is run fifteen times on each system by test-verify. Stack that nobody uses costs nothing.

**What Happened**: The tests of deep pages built 262,144 levels on a stack of 8 MB, and again on one of 16 MB, so that no walk could call itself for each of them. That is 32 bytes for a level, less than any call takes. They were an hour of every verify (GitHub #878), and nobody saw which tests it was until the launcher named the slow ones.

**Fix**:
1. Divide the stack by the depth, and keep the quotient below what one call takes: its return address, its caller's frame and an argument. 65,536 levels on 2 MB are the same 32 bytes as before, for a quarter of the time.
2. Run what nests to a written depth on a main thread's stack: it has frames for each level by design.
3. Prove it again whenever the numbers change: make one walk of each kind call itself for each level, and see each of the file's tests end with a SEGV.
4. Read the names that the launcher prints for tests of more than ten seconds.

**Takeaway**: **A deep test's strength is its stack divided by its depth, and only the depth costs time.**
