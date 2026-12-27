# Testing: a new generator of random pages is run over the old features too

**Date**: 2026-12-26
**Lesson**: Random pages find what their generator can make. One that learns new elements makes texts, lines and sizes that the older ones never did, and so it finds faults in code that has passed all of theirs.

**Why**: A generator is written for a feature by somebody who has the feature in mind. What it never makes nobody misses: a text with nothing in it, a box with a border and no line, a group that is a row of a table.

**What Happened**: Columns had passed 200,000 random rounds of three versions, and 9,000 pages had been asked of three browsers (GitHub #1372). Then the rows of a list box got a version of their own, in which half of the elements are selects, options and groups of these (GitHub #1403). An option has a label, which may be empty or white space; no page of columns had ever had one. Of the first dozen faults that it found three had no list box in them. One ended the program: `<div style="columns:2"><div style="border:10px solid"><span><div></div></span></div></div>`. A box whose lines all have nothing on them has no line that goes along with its border, and the code took one away from none. Another was a heading that stood on the line above it, in a container in the heading of a container in a positioned box. Both were a page of one line once they were known, and three browsers agreed on it.

**Fix**:

1. When a generator learns something, let it run long, over everything that was there before, and not for the new thing alone.
2. Replay each find on the tree below first. Where it fails there too, it is of the older feature: it gets its test and its repair on that branch, before the new one goes on.
3. Look at what the page has that no older generator makes, and say it in the test's name. That is the hole; the seed is only how it was found.

**Takeaway**: **Let each new generator run for an hour over the old features, and replay what it finds on the tree below. A fault that it finds first may have been there for all the others.**
