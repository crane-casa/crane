# Testing: A broad answer hides who was never told, from a random test too

**Date**: 2026-12-25
**Lesson**: Code that answers one change with "everything may be another" answers for every other change that nobody reported as well. Those come out when the answer is made narrow, and before that on each page that never got it.

**Why**: A cache of styles, boxes or answers stays right in two ways: each change says whom it reaches, or a change that says nothing has everything done again. Where the second is common, a change that was forgotten is repaired by the next one that is not understood. Nothing fails, and the tests, whose pages are made to reach much, are the ones that see it least.

**What Happened**: `form.reset()` told the styles of the option that it chose, and not of the one that it took the choice from (GitHub #1422). A radio button that is chosen told them of itself, and not of the one that it turned off (#1424): tabs made of radio buttons showed two as open. The second had been so for fifteen days, and in a release. On a page with a rule for `:valid`, `:invalid`, `:default` or `:indeterminate`, each such change had every style made again, and all was well; on a page that asks for `:checked` alone nobody told the other button's label. They were found when that broad answer was narrowed (#1408): the first by a random page, and the second by reading the code beside the first.

The random test had passed over the second for hours. It compares each style with the one that is made anew, after each change of a random page, and nearly every page of it had one of the four rules. Of 39 such pages none said anything with the bug in the build. Of 40 pages of radio buttons alone, whose rules ask for that state and no other, 18 did.

**Fix**:

1. When an operation writes to the state of another object than the one that it was called on (`other.checkedness = false`), it reports that one too. Look for these writes before you narrow an answer: they are few, and each is a line.
2. Give each state a page whose rules ask for it alone, so that no other path can answer in its place.
3. Run a random test against a build that has the bug, and count how many of its pages say so. A test that finds one page in forty needs other pages, not more of them.

**Takeaway**: **A change that turns something else off has two to report. And a random test is worth what it finds in a build that has the bug: ask it that once.**
