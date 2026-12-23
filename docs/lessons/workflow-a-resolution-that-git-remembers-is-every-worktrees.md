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

**Takeaway**: **"Resolved using previous resolution" is a stranger's answer: read it against both parents, and give a throwaway merge no memory.**
