# Workflow: Ask the merge gate about a train before its first job, and let no lane stand on a member whose pair still runs

**Date**: 2026-12-21
**Lesson**: A checker that will judge an hour of shared runs is asked about the
parts it can already judge before the first run starts. And a tree is a base
for other lanes only once every member of it has passed on its own.

**Why**: a merge train's evidence belongs to one git tree. Whatever refuses the
tree at the end refuses every run on it, and every lane that merged it has to
take it out again.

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
   the bar on 24 rows. The train was rebuilt without that member. Its own runs
   were lost, and so were the branches of three other lanes, which had already
   merged the train and taken their cost base from it.

**Fix**:
- Run the gate for every member as soon as the tree exists. It takes seconds.
  Missing logs are expected; a line that refuses the train is a fault to repair
  now.
- Feed the gate one real log of each kind as soon as one exists, not only when
  all are in.
- A train may start its own runs while a pair is open, since a late verdict then
  costs only those runs. No lane merges the train, and no cost base is made from
  it, until every member's pair is in.

**Takeaway**: **Ask the judge early about everything it can already judge, and
build nothing on a tree that one open verdict can still take away.**
