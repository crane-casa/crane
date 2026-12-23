# Testing: Count what a tree keeps beside its boxes against a whole layout, in every random round

**Date**: 2026-12-23
**Lesson**: A value kept beside the boxes can go stale without any answer being wrong yet. Compare what is kept, not only what is answered, and let the random rounds do it.

**Why**: The layout keeps rare values in maps beside its boxes (`Tree.offsets`, `Tree.content_ends`, `Tree.lefts`). An update in place has to drop them wherever a box changes its kind, and those places are in other files than the ones that write the map. The comparison of an incremental layout with a whole one sees only what a read answers. An entry that nobody reads today is a wrong answer after the next change.

**What Happened**: `content_ends` keeps where the content of a box ends that is lower than its content (GitHub #839). It was dropped when a box was freed, laid out again, or was an inline box again. All 156 tests passed, 60 random rounds with them, and that was reported to the integrator. The next two launches failed: one entry too many. An inline box that had been laid out as a block, for a block it held, was an inline box again and still said that it had been laid out. A change under it started a layout there, and the entry came back.

**Fix**:
- The check is one line in `expectWhole`: as many entries as a whole layout of the same tree has. When it fails it prints the boxes that keep one.
- The box says that it was never laid out as soon as it is an inline box again, so the change is its block's to lay out. The cause was one flag, not the map.
- The round that failed is a test of its own, under the version of the generator that found it. New kinds of boxes get a new version, so that old seeds make the trees they made.
- Six launches with random seeds before a branch is called proven. They take a minute once the tests are built.

**Takeaway**: **One launch of a random test proves the seeds it drew. Count the kept values in every round, and launch it several times before you say that it passes.**
