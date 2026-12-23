# Performance: Two changes of one call are one question

**Date**: 2026-12-22
**Lesson**: An algorithm that the standard builds out of two others pays twice for everything that hears of each. Where the call knows both changes before it makes the first, whatever hears of them can be asked, or told, once of the two together.

**Why**: "Replace all" is "remove" and then "insert", each of which ends by telling whoever listens. Each listener answers in full: it looks at the parent, climbs to the root, compares versions. Neither knows that the other call is there, so a profile shows one function that is a little slow and not one that is called twice.

**What Happened**: Lane ins653 (GitHub #653): `el.textContent = 'x'`, where script holds the Text that was there, stood 11 percent over Chrome in a page somebody has used, after every step of it had been made cheap. The call tree had the style engine's childListChanged twice, for the Text that went and for the one that came: 420 and 416 of the 4,345 instructions, each a climb over the same four elements to find one whose direction is its text's. The parent's children changed steps ran twice beside it, 150 each. For the style engine one Text in the place of another is what new data in the first would have been, and it had a function for that already.

**Fix**:
1. In the call tree of a slow row, look for a function that is entered twice from one call with the same parent. The list of functions by their own cost hides it: count the entries (`split.py` prints them).
2. Write down why one answer does for both, for each listener by itself. Here: a Text has no position among the elements, and both are under the same readers.
3. Find the listener for whom two are two. A title's steps tell a DevTools client of each text the title has had, so they still run for each change.
4. A listener that counts what it has handled against a version must count both moves, or it takes the second for a change that nobody told it of.

**Takeaway**: **Before you make a listener cheaper, count how often one call asks it. Asked once of both changes, it needs no speed.**
