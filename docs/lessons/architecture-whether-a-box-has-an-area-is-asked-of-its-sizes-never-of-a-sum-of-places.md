# Architecture: Whether a box has an area is asked of its sizes, never of a sum of places

**Date**: 2026-12-26
**Lesson**: `width > 0` was asked of a difference of two places. It was 0 in one layout and 0.000000000000007 in the next, and the same page had two scroll sizes.

**Why**: A layout keeps a place relative to the box around it, made as `absolute - origin`. The digits that are lost depend on where the origin was at that moment, and that is another number after a change elsewhere. A comparison with a tolerance forgives this. A test of a sum against exactly 0 turns the last bit into a yes or a no.

**What Happened**: What a transformed box adds to the scroll size around it was left out where the rectangle seen had no width (GitHub #1836). For a box with no size, that rectangle ran from the box's corner to the end of what is in it, and with everything left of the corner it ended at 0, or a hair beyond. One random round in 32,000 saw the two layouts differ.

The first idea was a tolerance, so that both layouts say "none". Asking Chrome, Firefox and Safari showed that both were wrong: what stands left of the corner has an area and counts. The rounding had been the only thing that ever gave the right answer.

**Fix**:

1. Ask whether something has an area where its own width and height are known, once, and carry the answer.
2. Where only a sum is at hand, treat "nothing" and "a hair" alike, as `Beginning.isAfter` does.
3. When two layouts of one page differ by rounding, ask the browsers which of the two is right before choosing one. It may be neither.

**Takeaway**: **A sum of places is good for a place. Whether there is anything at all has to be asked of what was given, not of what was subtracted.**
