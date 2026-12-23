# Workflow: A re-run report names each loss that came back

**Date**: 2026-12-22
**Lesson**: "3 of the changed files differ again" does not say that the same
subtests failed again, and a reader takes it for noise.

**Why**: Re-runs exist to tell a loss by chance from a regression. The answer
is per loss: how many of the re-runs lost it again. A count of files that
differ mixes a flaky file with one that fails the same way every time.

**What Happened**: `trusted-types/trusted-types-event-handlers.html` passed 119
of 121 subtests in a train's comparison and 119 in each of its three re-runs,
while main passed 121 in every one. The two subtests were the same each time.
The summary gave the number of files that changed and not that, and the loss
was read as chance.

**Fix**: `wpt_ab` writes a LOST AGAIN section into `ab-compare.txt`: every lost
file and subtest with `<n>/<re-runs>`. `merge_gate` takes a `wpt-loss` ruling
for one that was lost again in any re-run only when the line names the open
issue that owns it (GitHub #853).

**Takeaway**: **Report a re-run by what it repeats, item by item.** A total that
moves for two different reasons will be read as the harmless one.
