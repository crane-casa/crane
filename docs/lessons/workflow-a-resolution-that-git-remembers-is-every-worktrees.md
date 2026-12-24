# Workflow: A resolution that git remembers is every worktree's

**Date**: 2026-12-23
**Lesson**: `rerere` keeps one memory for the repository. The answer that somebody gave a conflict in a throwaway merge is put into the next real one, and git says no more than "Resolved using previous resolution".

**Why**: `.git/rr-cache` lies beside the objects, so all worktrees share it. A conflict is known by its text alone: neither who answered it nor what the merge was for is kept. A check for conflict markers passes, because there are none.

**What Happened**: At 3:01 AM ET the integrator joined all branches of a train to see which conflict, and took one side of the lessons' index to get on. At 4:24 AM ET the lane above merged the same two branches for good. It had answered the same conflict in a trial of its own, with both sides' lines, but git put in the other answer: four index lines of the lane's lessons were gone. The merge's `--stat` against the trial said `docs/lessons/README.md | 4 ----`, and the lane read that as noise. The integrator found it an hour later: thirteen lessons had no line.

**Fix**:
1. A merge that is thrown away remembers nothing and is told nothing: `git -c rerere.enabled=false merge --no-commit <branch>`.
2. After a real merge, look at each file that git resolved by itself as if by hand: `git diff <parent 1> -- <file>` and `git diff <parent 2> -- <file>`. Each side's additions must be there.
3. A wrong answer stays until it is taken out: `git rerere forget <file>` while the conflict stands.
4. For the lessons, ask the question itself: every `docs/lessons/*.md` has its line in the index.

**Again, 2026-12-24**: a trial join of sixteen branches had been answered by hand once. Two branches moved on, and the next join took the old answer: a function of 51 lines that one of them had added since, outside every conflict, was gone, because git applies the difference between the conflict and its answer, and the answer had been a whole file from before. The compile named it 20 minutes later; a deleted test row would have been named by nobody. The same join had lost a caller as well: the first answer had needed one line in a file without a conflict, and git remembers nothing of such a file.
5. After a join, ask every merge at once: which lines did one side add to a file that both changed, and the merge does not have? Each is read. 152 lines came of sixteen merges, 34 of them the lost function, in a few seconds.
6. What an answer needs outside the conflicts is a commit on top of the join, by name, and is picked again after the next one.

**Takeaway**: **"Resolved using previous resolution" is a stranger's answer: read it against both parents, and give a throwaway merge no memory.**
