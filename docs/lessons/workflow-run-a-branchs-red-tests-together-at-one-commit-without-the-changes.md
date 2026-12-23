# Workflow: Run a branch's red tests together, at one commit that has them all and none of the changes

**Date**: 2026-12-23
**Lesson**: Twelve red commits need one build of the tests, not twelve: put them on one commit without the changes, run them there, and merge
that commit into the tip with the tree unchanged.

**Why**: A red log counts when it ran at an ancestor of the tip that holds the test and lacks the change. A branch written test first
alternates, red, change, red, change, so each red has a tree of its own, and every tree is a build of tests/html: ten minutes of a processor, and
on a full pool half an hour to an hour of waiting.

**What Happened**: Lane bind621 had ten reds for one train; run one by one after the work was done they took from 11 PM to past 4 AM, the last
of them while the train waited for the list. Several had to run again, because a Debug check that a later commit corrects ended the process
first. For the next train the twelve reds of the branch were picked onto the tree before it, one after the other, and ran as one job at the
last of them.

**Fix**:
1. `git worktree add --detach <dir> <the branch's base>`, then `git cherry-pick` each red commit: tests, and the counters they read, nothing else.
2. Run every directory they touch in one job there, with the filter of the lane's names; read that each new test fails for its stated reason.
3. In the branch: `git merge -s ours <that commit>`. The tree does not change, so every gate that ran at the tip before counts for the new one,
   and the red commit is an ancestor.
4. A correction of the test bench that the reds need goes into the base of step 1.

**Takeaway**: **The proof that a test was red needs a tree without the change, not a tree for each test.**
