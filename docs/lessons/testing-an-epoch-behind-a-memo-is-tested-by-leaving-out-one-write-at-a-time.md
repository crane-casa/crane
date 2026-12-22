# Testing: An epoch behind a memo is tested by leaving out one write at a time

**Date**: 2026-12-22
**Lesson**: A memo kept until an epoch moves is right only if every change to its answer moves the epoch.
Tests of the answer do not show that: take each write out in turn, and require a test to fail.

**Why**: A missing write is a stale answer, and it shows only when the memo was filled before that one
change and read after it, with no other write between. An ordinary test fills the memo after the change, or
makes two changes that each move the epoch, and passes either way.

**What Happened**: Lane evt657 round 4 (GitHub #657) keeps "is this realm's document fully active" beside
an epoch of its Browser (`src/dom/document_activity.zig`, `BrowserScope.activity_epoch`), so that a
dispatch asks once and not at every listener. The first version had 19 writes, and every test passed.
With one write left out at a time, a test failed for 6 of the 19. Of the other 13:
- 7 were not needed: another write or a check at the reader already covered their change. They went.
- 5 were needed and had no test. They got one each.
- 1 had been hidden by one of the 7, and a test failed for it once that one was gone.
The 12 that stayed were run again the same way: each fails a test when it is left out.

**Fix**:
1. In a throwaway patch, give each write a number and skip the one an environment variable names, so that
   one build serves every run.
2. Run the test programs themselves, once with every write in place and then once for each number. Do not
   repeat `zig build test`: it caches a run that passed and does not see the variable. A number no test
   notices is a write to prove unneeded and delete, or a test to write.
3. In that test, fill the memo right before the change and read it right after, and make sure that no
   second write lies between.
4. Commit the tests. Drop the patch.

**Takeaway**: **Every write to an epoch needs a test that fails without it. Count the writes, leave out one
at a time, and delete the ones that cannot matter.**
