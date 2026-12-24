# Testing: Measure the turn that leaves something behind

**Date**: 2026-12-24
**Lesson**: A benchmark or a test that puts something in and takes it out again measures a page that never changes. Real pages grow. Measure both turns: the one that cleans up after itself, and the one that leaves what it made.

**Why**: Taking out is a change of its own, at another moment. It may do the work that the next putting in needs, and the turn as a whole then looks cheap. A page that only puts in never does that work, and pays for it each time in another way.

**What Happened**: A rule that script inserts, and then the element that it is for, is how CSS-in-JS libraries add a component (GitHub #1136). The work made it 46.6 million instructions to 2.1 with 1,000 rows on the page, as long as both went out again. With both left in it stayed at 44 million. The style engine keeps the names that the page's selectors mention, read when the first element changes after a build of the sheets. In the turn that cleans up, the element's removal was that change. In the turn that does not, the first change was the new element itself, behind the rule: the sheet was another one by then, its old rules could not be read any more, and so every style of the page was made anew. No test had an element that stays.

**Fix**:

1. What the second half of a change asks is read before its first half makes it unreadable: the names, before the first edit of a sheet since it was compiled (`sheetAboutToChange`).
2. The page that counts has both turns (`new` and `keep`), and so have the tests: one on a page where nothing else ever changed.

**Takeaway**: **When a turn of a benchmark ends where it began, add the one that does not. And where a change comes in two halves with a question between them, have the answer before the first half.**
