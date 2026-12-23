# Workflow: Run a stack's red tests together, on the tree of before

**Date**: 2026-12-23
**Lesson**: The red tests of a whole stack fit in one commit on the tree the stack stands on, and one run shows each of them fail. Merge that commit into the branch with `-s ours`, so that the run's commit is in its history.

**Why**: A test directory is one program. Each red commit of a stack is another tree, so each red is another whole compile of that program, ten to fifteen minutes on a busy host, and they run one after another in a mirror. They also find late that a commit between them does not compile. The tree of before is one compile, and it is the tree that the claim is about: without the changes, these fail.

**What Happened**: Lane evt657's rounds 15 to 18 (GitHub #873, #880, #927, #928, #947 and others) had fourteen red commits in two test programs. They were started one by one on three hosts. The first stood still for twenty minutes, because its test did not compile, which no `zig build crane-check` shows; another did not run at all, because the commit before it had a compile error that a later commit repaired. Every repair changed the ids of all commits above it, and the runs that had begun were for nothing. All fourteen then went into one commit on main's tree, two compiles in all.

**Fix**:

```bash
git checkout --detach <the commit the stack stands on>
git checkout <the stack's tip> -- <the new test files>     # as they are at the tip
git show <red commit> -- src | git apply --3way            # only for a red that brought a counter or an override of its own
git commit -m "red tests: those of rounds N to M on the tree of before their changes (Refs #...)"
# run them once, keep the log, then in the branch:
git merge -s ours --no-ff <that commit>
```

Keep the red commits in the branch where they are, for whoever reads it. A test that checks two things red and green alike (what a page reads before and after) passes here too: the log names each test, so say in the list of reds which ones are the red ones.

**Takeaway**: **Show that a stack's tests fail in one run on the tree of before, and compile a test program the hour it is written.**
