# Workflow: A train tests the joined files, so a clean merge needs no second gate

**Date**: 2026-12-22
**Lesson**: Let branches that change the same file ride one merge train when git
joins them with no conflict. The train's shared jobs run the whole of every
check on the joined tree. Send a branch back to merge main only for a conflict.

**Why**: the rule had been that a train's members change disjoint files, and
that main has changed none of a member's files since it last merged main. It
kept a hand's merge out of a lane's evidence. But it also refused every merge
git makes by itself, and the largest files (the V8 bridge, the engine protocol,
Element) are in most branches of a performance round.

**What Happened**: train 7 took three branches. The seven others then had to
merge its tree and to run every lint and their whole test directories again,
though git had a conflict in only two of them. On that morning eighteen builds
waited for a slot, most of them such second runs, and branches that were done
at 7 AM could not ride before 10.

**Fix**: merge_gate runs `git merge-tree --write-tree` for each merge commit of
the train and compares the tree with what the commit holds (`notGitsOwn`,
GitHub #794). Where they are equal, documents aside, a shared file is allowed
and named in the report. A conflict, a hand's change inside a merge, or a commit
of code that is no merge refuses the train, with the file.

A clean merge can still not compile, or leave new code outside a rule main has
just made: see workflow-a-merge-without-a-conflict-is-not-a-merge-that-compiles.md
and workflow-a-clean-merge-can-leave-new-code-outside-a-rule-main-just-made.md.
So the integrator runs every lint and `zig build crane-check` on the train's
tree before the first long job: five minutes, once, in place of an hour in each
branch.

**Takeaway**: **Ask what a rule protects. Where one tool can check that thing
itself, check it, and drop the wider rule that stood in for it.**
