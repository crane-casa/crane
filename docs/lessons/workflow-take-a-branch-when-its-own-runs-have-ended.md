# Workflow: Take a branch into a batch when its own runs have ended, not when it merges clean

**Date**: 2026-12-24
**Lesson**: A joined tree costs a whole set of shared runs, so what one lane's lints and own tests would have said must be known before it is joined.

**Why**: The shared runs (both systems' tests, the browser tests, the thread checks, the WPT comparison, two cost pairs) take one to two hours and are worth it once. A fault of one member makes the tree another tree, and most of them run again for all twelve.

**What Happened**: Batch 18 was joined as soon as its twelve branches merged clean, and two lanes were told to end their own lints and test runs, because "the batch runs them anyway". The batch then found, one after the other: an operation of the engine protocol that the test adapter lacked, allocators in a test that a lint of the tests refuses, a test that asked every CSS rule for a style map, and memory rows over the bar. Each was a repair of ten lines, and each made a new tree: four trees and three hours, where the two lanes' own runs would have named the first three in twenty minutes.

**Fix**: A lane's own gate is short and stays: its red and its green, crane-check, all lints, and the whole test directories that its files reach. A branch is pinned for a batch when these have ended, and what is still running when the batch closes waits for the next one. `zig build crane-check` compiles the runtime tier against the test adapter too, so a missing operation shows within a minute (#1141).

**Takeaway**: **The cheapest place for a fault is the branch that has it. Never end a lane's own run because a shared one comes later.**
