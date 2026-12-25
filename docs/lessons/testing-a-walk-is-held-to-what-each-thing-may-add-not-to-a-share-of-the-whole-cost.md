# Testing: A walk is held to what each thing may add, not to a share of the whole cost

**Date**: 2026-12-24
**Lesson**: A test that a step costs the same however many others there are must say how many instructions each of the others may add. "Less than one and a half times" passes with the walk still there when the step's own cost is large beside it, as it is in a Debug build.

**Why**: The figures that such a test compares have two parts: what the step costs, and what each of the others adds. A share of the sum weighs the second against the first. In the Debug build of the test one more style element cost 244,000 instructions with 150 others waiting and 347,000 with 3,000: a walk of 36 instructions for each, 1.4 times the cost, and no failure.

**What Happened**: A style element went over all loads that waited and over all sheets of the document (GitHub #1119). One commit took each walk away, each with a red test before it. For a batch the commits were put in another order, and the first walk was already gone where the second red stood. It passed there: four tests of four, in a run that was started only to have its log (wpt-results/lanes/bind621/evidence/red-ed14859f4-linux.log). Nothing else would have shown that the test no longer held anything.

**Fix**:
- `many < few + 6 * (3_000 - 150)`: the walks took 8 to 53 instructions for each, the mended step takes none, and six leave room for the noise of a count (tests/html/bind621_style_elements_test.zig).
- The same red runs again wherever a commit gets another parent, and its log is read for the name of the test, not for its exit code: the script that runs the reds ends with 0 either way.

**Takeaway**: **Compare a growth with the number of things that make it grow. And run every red again when its commits move: what was before it may have taken half of its reason away.**
