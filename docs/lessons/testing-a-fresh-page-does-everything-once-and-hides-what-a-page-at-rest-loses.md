# Testing: A fresh page does everything once and hides what a page at rest loses

**Date**: 2026-12-25
**Lesson**: A test of what a change forgets starts from a page that was laid out and changed before, and does one thing: the first layout, the first update and the first of several changes each make what the change forgot to ask for.

**Why**: Crane looks for the pictures that styles use where an element's style was made again, and learns in that same look to which pseudo-elements the sheets give a picture. A sheet of a script's whose one rule gives a `::first-letter` its first picture makes no element's own style another, so no look came where the script measured behind it (GitHub #1412). But the first layout of a page makes the styles of pseudo-elements by itself, an update that a declared transition brings makes `::marker`'s, and once one of them has a picture every later one is safe.

**What Happened**: The hole was found by reading, and three tests in a row did not show it. The first did five changes on one page, and the first change, saved by another way, saved the rest. The second read `getComputedStyle()` behind the sheet, which leaves other elements marked, and those marks ask for a look. The third measured on a fresh page, and its first layout asked for everything. Each took a build to say so. Then one test went through all: seven pseudo-elements, six reads, with and without a transition, a page for each of the 84. It ran in 17 seconds and found the 15 that lose their picture. A second one printed each condition of the question at the moment it was asked, and said which way had saved the others.

**Fix**:

1. One change to a page, and a page for each change.
2. Bring the page to rest first: lay it out, change it, let the loop run, and assert that nothing waits before the change that the test is about.
3. When a test that has to fail passes, do not try the next guess: go through the ways in one test, and print what the code asks for at the moment it asks.

**Takeaway**: **A fresh page does everything for the first time, and that repairs what a change forgot. Lay the page out, change it, see that nothing waits, and only then do the one thing that the test is about.**
