# Debugging: A table that says "nobody names it" may have left names out on purpose

**Date**: 2026-12-23
**Lesson**: A lookup that finds nothing was read as "no selector mentions this name". The table's writer had left out the names that matter to one element alone, because its only reader until then did not need them. Twenty tests fell.

**Why**: A table is written for its reader. What it leaves out is an answer too, but only to the question that this reader asks. A second reader with another question gets a wrong no, and the comment beside the lookup says what the first one could conclude, not what the table holds.

**What Happened**: The style invalidation keeps, for each class, ID and attribute, which OTHER elements a change of it reaches. A comment at the lookup said "no selector mentions the name or the values", and there the element's own style was made again in any case. #59 needed to know whether the element's own style reads the name, took the comment at its word, and marked nothing. In `.card { color: red }` the name `card` stands in the subject compound; the writer returns early for it. Every class change of such a rule went unseen, and the style oracle's tests fell one after another.

**Fix**: The names of a rule's own subject compound go into a filter beside the table (Features.own, 2 KB; Blink keeps one for the same names), and "nobody reads it" asks both. A unit test pins that the filter never says no for a name that it was given.

**Takeaway**: **Before you use a table's no for a new question, read what its writer skips. A comment at the lookup states the old reader's conclusion.**
