# Workflow: A train takes a branch where it stands, a red commit and all

**Date**: 2026-12-23
**Lesson**: A branch another session may merge moves only to commits that are green. A red commit is made and run on a detached worktree; the branch goes forward when the fix stands on it.

**Why**: Whoever builds a merge train reads the branch's tip at the moment it builds, not at the moment you say READY. A branch waits at a red commit for as long as the red run waits for a slot, and on a full pool that is many minutes.

**What Happened**: lane/rel805-b stood at 72e794228 for eight minutes, a commit that stubbed `modesProblem` to show its test red, while the run waited for a build slot. Train 13's tree was built in those minutes and took it: one failing test in every whole test run of a train of fourteen members.

**Fix**: Pin the red commit in a worktree of its own (`git worktree add --detach`), run it there, and `git merge --ff-only` the branch to the fix afterwards.

**Takeaway**: **Never leave a branch others read at a commit you would not merge yourself.**
