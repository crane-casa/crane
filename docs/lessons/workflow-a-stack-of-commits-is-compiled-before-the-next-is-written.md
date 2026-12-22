# Workflow: A stack of commits is compiled before the next one is written on it

**Date**: 2026-12-22
**Lesson**: Code written on a commit that has never compiled inherits its errors: every red run above it fails to compile and proves nothing, and each one costs a pool slot to say so.

**Why**: On a busy pool a compile check waits a quarter of an hour for a slot, so it is tempting to go on writing on top of it. A red commit is evidence only when its test RUNS and fails for the reason it names; one that does not compile is not red, and neither is anything stacked on it.

**What Happened**: Lane node650 wrote five commits, two of them red, and merged four other lanes' tips on a commit whose `u6` could not hold 64. A constant assertion about a class layout was wrong too. Six queued jobs - three red runs, two consoles, a compile check - ended with the same two errors, after 20 to 40 minutes each in the queue.

**Fix**:
1. Start `zig build crane-check` on a commit the moment it is written, and write the next one only in ways its result cannot make worthless (tests, a design, another file).
2. When an error is found late, put the fix into the commit that made it, or the reds above it never compile. No worktree is needed: for each commit from there on, `git merge-tree --write-tree --merge-base=<fix>^ <commit's tree> <fix>` gives the corrected tree and `git commit-tree` the commit with its own message, author and parents. The new tip's tree must be the old tip's; then `git update-ref` the branch.
3. Run the reds once the tip is green, at the commits' final ids.

**Takeaway**: **A red run that does not compile proves nothing. Ask the compiler about each commit before anything is stacked on it, and put a late fix where the error was made.**
