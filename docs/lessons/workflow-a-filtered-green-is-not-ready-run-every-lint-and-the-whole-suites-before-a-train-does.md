# Workflow: A filtered green is not READY: run every lint and the whole suites before a train does

**Date**: 2026-12-21
**Lesson**: Before a lane says READY it runs every lint of `zig build test` and
the whole of each test directory that reaches its changed files, and names both
with their counts. A run filtered to the lane's own tests proves the change,
not that the change left the rest alone.

**Why**: a merge train shares its gates among two or three lanes, and a second
train may already stand on the first one's tree. One failing step voids the
gate, the FULL A/B and the macOS jobs of every member of both. The same failure
costs its lane four minutes when it is found before READY.

**What Happened**: event dispatch's third round (#657) reached a train with its
own tests green in tests/v8 and tests/html, run with a filter on the lane's
name. The train's Linux gate failed after 27 minutes, on two things the filter
had left out:
1. `hard1b2_satellite_placement_test` "B1" in the same directory, tests/v8. The
   new record had made `EventType.Custom` 8-byte aligned, so page-chosen bytes
   had moved to the heap range that holds pointers. The hardening it broke was
   not the lane's subject, and nothing in its tests could say so.
2. `lint-test-clocks`: a new test read `performance.now()`.
Both fixes took ten minutes. The train, and the one stacked on it, were rebuilt
and every shared job ran again: about 70 minutes for six lanes.

**Fix**: two runs before READY, both named in the message with their counts.
- Every lint, codegen-check, check-src-tests and check-impls-boundary, in one
  job: `bash <main checkout>/tmp/remote/ready-lints.sh <mirror>` from the lane's
  worktree. It reads the lint steps from build.zig, so a new lint is in it from
  the day it is added. On a cold mirror it took 4 minutes for 413 steps.
- `zig build test-launch -Dspec=<directory>` with no `-Dtest-filter`, for each
  directory whose tests reach a changed file. A change to a layout, an
  alignment or an allocation reaches every directory that makes the object.
The integrator runs the same lint job on each new train tree before its long
gates, so a lint costs minutes there too.

**Takeaway**: **The tests a lane did not write are the ones that can tell it
what it broke. Run them before the train does: a failure costs one lane minutes,
or six lanes an hour.**
