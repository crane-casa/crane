# Testing: a change of a whole style hides what one property does

**Date**: 2026-12-26
**Lesson**: A random test of an incremental layout that gives an element another style changes thirty things at once. The box is laid out again for nearly every one of them, and so is what is around it; that nobody was told of the thirty-first is seen by no round.

**Why**: What a page does is the opposite: a class, or a line of script, changes one property, and everything else is as it was. Then the box is as large as before, its parent has no reason to look at it again, and an answer that is missing is missing for good.

**What Happened**: Columns were compared with a layout made anew in 145,000 random rounds of thirty reads each, and none differed any more (GitHub #1372). Then the whole browser was asked to do the same with itself: a page of random elements in one frame, one property of one of them set by script, and the same page written into a second frame. Nine of the first 6,000 pages differed, in 28 seconds, and the script that found them made each small by leaving out what it could: `p.style.columnSpan = 'all'` on a paragraph in columns. The heading stood across them and was as wide as one. Its parent had not been laid out again, for the paragraph was as high as before; in the rounds it never was. The same showed two more: a `transform` around such a heading, after which it stands across nothing, and one that moved a box in two columns about another point after somebody had read its `scrollHeight`.

The random rounds have a version now that begins with a few blocks in columns, gives an element the plain style but for a property or two, and changes one property at a time. In the build with the fault 88 of 720 such rounds say so. Of 720 rounds of the version before it none did.

**Fix**:

1. For each property that the layout reads, ask who reads it. Where it is not the box itself (a heading's `column-span` is read by the block around it, `order` by the flex container), the change of that property alone has a test.
2. A random test has a kind of change that moves one property and leaves the rest. It is worth more than another hundred thousand rounds that move all of them.
3. Ask the whole browser of itself: one frame that is changed, one that is written anew, every client rectangle and scroll size of both. It has the style engine and the source of the layout in it, which the layout's own rounds have not, and a build with checks compares each layout inside as well. Let the script make a page that differs smaller by itself: a find is a line then and no evening.

**Takeaway**: **Change one property at a time in a random test, on elements that are plain but for a few. And run it once on a build that has the fault, to see that it can fail.**
