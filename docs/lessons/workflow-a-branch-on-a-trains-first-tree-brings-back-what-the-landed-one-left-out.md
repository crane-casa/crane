# Workflow: a branch that stands on a train's first tree brings back what the landed tree left out

**Date**: 2026-12-22
**Lesson**: When a merge train is rebuilt, a branch made on its first tree carries every commit the rebuild left out, and a merge into main adds them back without a conflict. Replay the branch's own commits on the tree that landed.

**Why**: To git, main's landed tree never had the commits that were left out: they are not a removal, they are absent. On the branch they are ordinary history, so a merge reads them as the branch's own work. A revert would have been a removal, which a merge keeps.

**What Happened**: Train 10's first tree, fa5b1dbea, had one lane's branch with two late commits in it. The train was built again from that lane's older commit, without them, because they had not been tested yet, and that tree landed as 774b8bcb8. By then 26 lane branches stood on the first tree. The merge of main into a branch that only changed the layout showed it: `git merge` was clean, and `git diff --name-only <main> HEAD` listed four files of V8's adapter that the branch had never touched. `git merge-tree` over eight more branches gave the same four files each time.

**Fix**:

1. After a merge with main, compare the result with main, not with the merge base, and read the list of files: `git diff --name-only <main> HEAD`. A file the branch never touched is somebody else's change.
2. Replay the branch's own commits on the landed tree (`git reset --hard <landed>`, `git cherry-pick <own commits>`), and check that the change is the same one: `git diff <old base> <old tip> | git patch-id --stable` equals `git diff <landed> <new tip> | git patch-id --stable`.
3. Run the red again at its new commit: its log names a commit, and the old one is no ancestor any more.
4. Whoever drives a train takes a change out of a staged tree with a revert, on the tree's own history (docs/agents/working-on-crane.md, "The merge train", rule 5). Then the branches that stand on it stay right as they are.

**Takeaway**: **A clean merge proves that two histories fit, not that both are wanted. Diff the merge against main and account for every file in the list.**
