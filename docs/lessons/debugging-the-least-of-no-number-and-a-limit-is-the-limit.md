# Debugging: The least of no number and a limit is the limit

**Date**: 2026-12-25
**Lesson**: Take a ratio that you have, not the quotient of two sizes that may both be 0: `@min(0.0 / 0.0, limit)` is `limit`, so what is no number comes out as the largest size there is.

**Why**: In Zig, as in IEEE 754's `minNum`, `@min` and `@max` leave a NaN out and answer the other operand. A clamp after a division by zero hides it: nothing stops, and nothing says NaN.

**What Happened**: A drawing with a viewBox alone asks for no width in a box that is as wide as what is in it (GitHub #1277), so it is 0 by 0 before the page's limits.
The table of CSS 2 10.4 (src/platform/kit/html_layout/replaced.zig, `withinLimits`) made the other size from the quotient of these two: `least_height * w / h`. A logo
with `min-height: 30px` in a float, an inline-block or a flex item was 33,554,432 px wide, the largest length of the layout, and every test passed: 329 places of such
a drawing were tested, and none had a least size. A web platform test showed it (css/css-sizing/replaced-element-transferred-size-flex.html: "expected 30 but got 16777216").

**Fix**: `withinLimits` is given the ratio, which it was made from, and divides no size by another. The test has 11 kinds of boxes by 14 limits.

**Takeaway**: **Where a size may be 0 by itself, a quotient of sizes is no ratio. After a change that lets a size be 0, look at every division by it; and search the
results of the web tests for numbers of eight digits, which are no size of a page.**
