# Spec Compliance: A used value is for everyone who reads the computed one

**Date**: 2026-12-25
**Lesson**: Where a specification says "must then have a used value of", look at every place that reads the computed value, not only at the feature that the sentence stands in.

**Why**: The sentence stands once, in the text of one feature. The property is read by others, whose own text names it only by the computed value or in a bracket ("except when that value has been propagated to the viewport", CSS 2 9.4.1).

**What Happened**: `overflow` on the body is the viewport's, and the body has a used value of `visible` then (CSS Overflow 3 3.1.4). The scrolling of the layout knew that (`propagatesToViewport` in src/platform/kit/html_layout/fragments.zig),
with two rulings and tests of its own. `establishesBfc` in block.zig asked the style, so that the body held the margin of the first heading in, and all the floats: a page with `body { overflow-x: hidden }`, as a great many have it,
stood a margin too low, mostly the 8 px of the body (GitHub #1469). No test said so. Two pages of the comparison with Chrome have such a body, a reference test and its reference, and were 8 px too low both.

**Fix**: `establishesBfc` asks which body the viewport's overflow is of, and the tree keeps which one that was, so that a body is laid out again when it is another one. The test has 43 pairs of an html element's and a body's style, which the browsers
were asked, as they are written and as a script makes each of another one.

**Takeaway**: **Search for every reader of a property before you give it a used value in one place. Those that need not ask have a comment that says why: a flex item with such an overflow still has no automatic least size, in Chrome and in Firefox.**
