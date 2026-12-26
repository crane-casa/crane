# Architecture: A number that was only told decides something now: look at its last digits

**Date**: 2026-12-26
**Lesson**: Before a value that was only given out begins to answer a question, ask for it where its sums are longest, and make "all of it" one exact number.

**Why**: A sum of doubles that goes one way and back does not end where it began. As a number that a page reads, 0.9999999999999974 is as good as 1. In `ratio >= 1` it is no.

**What Happened**: An `IntersectionObserver` told every page the ratio of a box that is seen, and `isIntersecting` was true as soon as the box was touched. When `isIntersecting` was to be true from the first threshold on, as in Chrome, Firefox and Safari (GitHub #1648), the ratio became the answer: with `threshold: 1` a page asks whether a box is wholly there. A box in a frame that is scaled goes through the frame's transform to the top-level page, is cut there, and comes back: of 40 boxes wholly in view 9 had a ratio below 1 by 10⁻¹⁵, for as long as Crane has had layout, and nobody could see it. With the new line they would have been told "no". Chrome 160 has that fault (16 of the 40, by 10⁻⁶), Firefox 162 and Safari 27.3 have not.

**Fix**:
1. The change was asked of the three browsers with a walk (one box, in and out, eight observers) and with a crowd (200 boxes at places by chance, each wholly in view, in a transform, in percent, in a frame that is scaled). The walk has round numbers and passes everywhere; the crowd found it, before the first build.
2. `intersection_ratio = if (part > 1 - 1e-9) 1 else part`: what is missing by rounding is 10⁻¹⁴, and what a scroll position or an edge takes away is more than a millionth.
3. The other thresholds stay exact: `threshold: Number.MIN_VALUE`, which pages write for "more than nothing", is not 0.

**Takeaway**: **When a value begins to decide, its last digits do too: ask it of many places by chance, and give "all" and "nothing" one exact number each.**
