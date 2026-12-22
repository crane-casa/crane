# Workflow: Ask the merge gate about a train before its first job, and repair a staged train on its own history

**Date**: 2026-12-21
**Lesson**: A checker that will judge an hour of shared runs is asked about the
parts it can already judge before the first run starts. And a train is
repaired on its own history, never built again from main.

**Why**: a merge train's evidence belongs to one git tree. Whatever refuses the
tree at the end refuses every run on it.

**What Happened**: two trains were in flight on one evening, about 70 minutes
of gates and WPT runs each.
1. merge_gate would have refused both at the end, for how they were built and
   not for what they contained (GitHub #745). A member's merge commit moves the
   `tests/wpt` gitlink when it brings Crane's own WPT tests, and no rule
   allowed that in a train. A member had not merged main since main last
   changed three of its files; the new merge gave the same git tree under
   another commit id, and a run counted only at the exact commit. A third
   refusal showed up when the first real log was read: the global-state lint
   prints "5 key(s) paid down" when a count went down, and the gate knew only
   the line it prints when nothing changed.
2. The second train started while the cost pairs of two members were still
   running, to save time. Seventy minutes in, one pair came back 3% to 9% over
   the bar on 24 rows, and eleven minutes after the rebuild the other one failed
   on memory. The first rebuild began again from main: nine branches had merged
   the train and would have met every member a second time. Reverting the one
   merge on the same history gave the same tree, and those branches went on as
   they were. The second and third repairs were commits on the member's own
   branch, merged on top. Lost were the shared runs, three times.

**Fix**:
- Run the gate for every member as soon as the tree exists. It takes seconds.
  Missing logs are expected; a line that refuses the train is a fault to repair
  now.
- Feed the gate one real log of each kind as soon as one exists, not only when
  all are in.
- A train may start its own runs while a pair is open: a late verdict costs
  those runs. Do it when the open rows look safe, not by habit.
- Take a member out with a revert of its merge, or merge its fix on top. The old
  tree stays a good cost base for the lanes that hold it: both sides of their
  pairs have the same code.

**Takeaway**: **Ask the judge early about everything it can already judge, and
repair a staged tree on its own history.**
