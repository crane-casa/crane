# Debugging: One Look at a Browser Is One Moment of It

**Date**: 2026-12-25
**Lesson**: Before a table says what a browser does, ask it at several times after the load, and with the parts of the page in another order. What it does once is no rule.

**Why**: A page that compares cases one after another gives each case its own moment. If the browser does something once, by a clock of its own, the cases before that moment and those after it differ, and the difference is put down to whatever else changed between them.

**What Happened**: Is a background picture asked for that a rule gives an element in a closed `<details>`, when a script inserts it? The page inserted a first set 0.3 s after the load, waited 1.2 s, gave the page an animation, and inserted a second set. Chrome 160 had asked for the first set and not for the second, so the table said "at once; on a page that has an animation, once it is opened", and an issue was filed with it: a conformance bug that needed a walk of all that is hidden, on most real pages (GitHub #1578).

Asked again with eight details inserted 0 to 7 seconds after the load, and no animation anywhere, Chrome said something else: it looks at what a closed details holds once, 1.04 to 1.07 s after the load, and asks for what is there at that moment. What comes later it asks for when the details is opened. The animation had nothing to do with it. Crane did the same as Chrome, the standard says so too ("to a large extent do not update their styles at all"), and the repair that was left was two lines of a Debug check.

**Fix**:

1. Give one case per page load, or the same case at several times: 0, 0.2, 0.5, 1, 2, 5 s after the load. A row that changes along the time axis has a clock in it.
2. Write down when the answer came, not only that it came. "After 1,068, 860, 558 and 58 ms" for four details inserted at 0, 200, 500 and 1,000 ms says at once that it is one moment.
3. Change one thing between two cases. Where the second case has to come later in the same page, run the page again with the two in the other order.
4. Read what the standard says of the state itself (here: of contents that are skipped) before the difference is called a bug.

**Takeaway**: **A difference between two cases is only theirs when the same case gives the same answer at both times. Insert each at several moments, and note when the browser answered.**
