# Testing: A random comparison is proven by its rounds, not its launches

**Date**: 2026-12-22
**Lesson**: A fuzz that draws a seed at each launch is green for the lane that wrote it and red for whoever runs it next. Before READY, run every version of it that the change touches over a few hundred rounds, each with a seed of its own.

**Why**: One launch is 60 rounds. A fault that shows once in some thousand rounds passes every launch a lane makes while it works, and a train's first whole run draws three more seeds.

**What Happened**: GitHub #647 gave `position: relative` boxes their offset, and a new version of the layout's fuzz (incremental layout against a whole one) moved such boxes about. It was green in each of the lane's launches. The next train's whole run failed in it: round seed 0x2d2a698f3dc8e73e, one box's scroll size 220 wide against 253.85. Six thousand other rounds of that version found no second one.

The fault was real and simple. Which of `left` and `right` moves a box is its containing block's direction to say (CSS 2 9.4.3). `layoutBlockLevel` worked the offset out after its cache's early return, and the cache compares what a box is offered, not who holds it: a float whose parent became a block with another direction answered from its cache and stayed on the old side.

**Fix**:

1. The failure prints its round's seed. A test of its own runs that one round (`fuzzRound(0x2d2a698f3dc8e73e, 5)`), so the fault stays found whatever the launcher draws.
2. A direct test of the shape it had, from a dump of both trees at the first difference: two sides set, the parent's direction changed.
3. What a cached box still has to learn from its parent stands before the early return.
4. Then the rounds, on the clean tree, in one job. The default seed is made of the executable's bytes, so a second launch without the option answers from the cache:

   ```bash
   for i in 1 2 3 4 5 6 7 8 9 10; do
     zig build test-launch -j2 -Dspec=platform -Dlaunch-seed=random -Dtest-filter='*fuzz (version 5)*' --summary line
   done
   ```

**Recurrence (2026-12-23, GitHub #713)**: The version with `<details>` elements was committed after a launch or two of it had passed. Twenty launches with other seeds failed in eight, all by one cause: a first summary with `display: none` has no box and holds a place all the same, so its going must be told. The repair passed eighteen of nineteen, and the nineteenth had a second cause that no reading had found. So a commit that adds a version, or repairs what one found, says how many launches it passed: twenty at least, with the log.

**Takeaway**: **Count the rounds, not the launches: ten launches with `-Dlaunch-seed=random` are six hundred rounds and take a few minutes.** See also [an incremental layout's cache must remember every input its last layout read](architecture-an-incremental-layouts-cache-must-remember-every-input-its-last-layout-read.md): the offset was one more such input.
