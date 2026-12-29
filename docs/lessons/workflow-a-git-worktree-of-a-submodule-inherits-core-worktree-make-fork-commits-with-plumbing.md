# Workflow: A git worktree of a submodule inherits its core.worktree - make a fork commit with plumbing instead

**Date**: 2026-12-16
**Lesson**: `git -C tests/wpt worktree add` from the main checkout's WPT submodule makes a linked worktree that still reads the submodule's shared `core.worktree` (`../../../../tests/wpt`, relative to the gitdir it is resolved from), so its "work tree" is the submodule's gitdir (`.git/modules/tests/wpt`): a checkout there writes WPT files into the git directory.

**Why**: A submodule's git directory lives under the superproject's `.git/modules/<path>/` and names its work tree through `core.worktree`. A linked worktree resolves that relative path from its own gitdir (`.../worktrees/<name>`), which lands back in the submodule's gitdir. `git status` there lists `HEAD`, `index` and `config` as untracked files - the sign.

**What Happened**: Lane conf2 needed one Crane test changed on the crane-casa/wpt fork (crane/wh2-location-query-components.html) without touching the main checkout. A sparse `worktree add --no-checkout` + `sparse-checkout set crane` + `read-tree -mu HEAD` put 16 top-level WPT files and the 2,735 files of crane/ into `.git/modules/tests/wpt/`. The main checkout's tests/wpt and its index were untouched; the files were removed by the tree's own list (`git ls-tree <commit>`'s top-level blobs, and crane/), and the worktree pruned.

**Fix**: Make the fork commit with plumbing and a scratch index, which touches no work tree:
```bash
export GIT_INDEX_FILE=<lane tmp>/wpt-scratch.index
git -C tests/wpt read-tree <gitlink commit>
B=$(git -C tests/wpt hash-object -w <absolute path of the new file>)
git -C tests/wpt update-index --cacheinfo 100644,$B,crane/<file>
C=$(git -C tests/wpt commit-tree $(git -C tests/wpt write-tree) -p <gitlink commit> -m "crane: ...")
unset GIT_INDEX_FILE
git -C tests/wpt push crane-casa $C:refs/heads/lane/<lane>
git -C <lane worktree> update-index --cacheinfo 160000,$C,tests/wpt   # the gitlink bump, then commit
```
Only new objects reach the shared object store.

**Status 2026-12-28**: It happened again (GitHub #2028): the worktree was added without reading this, and a sparse checkout in it wrote two files into the git directory. Plumbing stays the way for a commit whose text is ready. Where a test has to be edited and run for a while and a work tree is wanted, the worktree gets its own `core.worktree` BEFORE anything is checked out in it:
```bash
G=<main checkout>/.git/modules/tests/wpt; W=<absolute path of the worktree>
git -C tests/wpt worktree add --no-checkout -b lane/<lane> $W <gitlink commit>
git config -f $G/worktrees/$(basename $W)/config.worktree core.worktree $W
git -C $W rev-parse --show-toplevel        # has to say $W, not .../.git/modules/tests/wpt
git -C $W sparse-checkout set --no-cone '/crane/<file>'
git -C $W reset --hard
```
Tried in this order, it leaves every file of the git directory as it was. At the end: `git -C tests/wpt worktree remove --force $W`.

**Takeaway**: **Never check anything out in a worktree of a submodule that has no core.worktree of its own: the shared one points it back at the gitdir. Commit to the fork with `GIT_INDEX_FILE` + `commit-tree`, and bump the gitlink with `update-index --cacheinfo 160000`.**
