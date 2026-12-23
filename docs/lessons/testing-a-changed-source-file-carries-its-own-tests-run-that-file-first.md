# Testing: a changed source file carries its own tests; run that file first

**Date**: 2026-12-22
**Lesson**: Tests that stand in a source file run in the suite `src-<module>`, not in `tests/<directory>`, so a branch that ran every directory it touched has not run them.

**Why**: A lane proves its change with the directories under `tests/` that its pages and nodes live in. A rule that sits beside its code - which operation codegen may bind directly, how a tool reads a log - is pinned by `test` blocks in the same file, and those are built only into that module's own suite. Nothing in the directories' result says that the suite was left out.

**What Happened**: The direct writers (GitHub #653) taught `src/webidl/codegen/direct_members.zig` that an operation may take a `Node` that is not nullable. The branch ran `tests/dom`, `tests/html`, `tests/devtools`, the lints and codegen-check, all green, on two operating systems. The merge train's whole `zig build test` failed 25 minutes in, by one line of that file's own test, which still said that such an operation is refused. The train was built again and its shared jobs were at stake, for a test that takes four seconds.

**Fix**: before READY, for each changed `src/**/*.zig` or `tools/**/*.zig` that has a `test` block:

```bash
git diff --name-only main... -- src tools | xargs grep -l '^test ' 2>/dev/null    # the files
zig build test-verify -Dverify-files=<those files, comma-separated>                # takes src and tools files too
```

A file that imports nothing by module name also runs alone: `zig test <file>`, seconds.

**Takeaway**: **List the changed files that hold tests of their own, and run those files before the directories.** `merge_gate` counts a correction inside such a `test` block as a corrected test (GitHub #846), so a train keeps what it ran; the minutes until the failure shows are lost all the same.
