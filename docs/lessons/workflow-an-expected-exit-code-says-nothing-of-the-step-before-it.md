# Workflow: An expected exit code says nothing of the step before it

**Date**: 2026-12-25
**Lesson**: When you arrange for a chain of steps to stop, the exit code that you then get is the one you arranged. Whether the last step before it passed is another question, and has to be read from that step.

**Why**: A driver that runs gates one after another has one exit code for all of them. "It moved the tree, so it stops here" and "a test failed" both end it with 1, and the first of the two is what one is looking for at that moment.

**What Happened**: A driver ran the macOS gates of a branch: the suite, then the verify, the browser's tests, the runner. The branch was to have a merge of the batch's newest tree under the later ones, so the worktree was moved while the suite ran; the driver checks that before each step, and was to stop after the suite. It did, with exit code 1. The suite's own line stood above it: 26,557 of 26,648 passed and one had failed, three runs of three. To take the exit code for the planned stop would have put "zig build test passes on macOS" into a merge message, and the batch would have met the failure an hour later.

**Fix**: After a stop that you planned, read what each finished step said, by its own words (`Build Summary: ... tests passed (... failed)`, `exit <n>` of that step's log), before you start the next one. Where you write the driver, let it say what it stopped for in the exit code: 0 for a planned stop, 1 for a step that failed.

**Takeaway**: **An exit code that you expected is the easiest one to misread. Look for the step's own result, not for the end of the chain.**
