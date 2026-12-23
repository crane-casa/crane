# Workflow: A branch that removes a name joins silently with one that calls it

**Date**: 2026-12-23
**Lesson**: Before two branches are joined, look on each for every name that the other removed.

**Why**: Git compares lines. One branch deletes a function that nobody on it calls any more, another adds a call in a file the first never touched, and the merge has no conflict. Only a compiler sees it, and the joined tree is compiled last, after both branches have passed everything.

**What Happened**: A refactor of the attribute values took out `recallText`, whose last caller it had replaced. A second branch of the same merge train had begun to call it. The join was clean, crane-check failed on the train's tree, and every run that had started on that tree was started again.

**Fix**: For each `pub fn`, `pub const` and field that a branch's diff takes away, search the other branch's tree for the name:

```bash
git diff <base> <branch> -- src | grep -oE '^-\s*pub (inline )?(fn|const) [A-Za-z_]+' | awk '{print $NF}' | sort -u |
  while read -r name; do git grep -lw "$name" <other branch> -- src | sed "s/^/$name: /"; done
```

A name that is still in the other tree is either a function that must stay until its caller has moved, or a commit of yours on top of the join.

**Takeaway**: **A clean merge proves that no line was changed twice, and nothing about a name that one side deleted.**
