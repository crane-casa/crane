# Workflow: A comment that says what is left out carries an issue

**Date**: 2026-12-26
**Lesson**: Where code says that it leaves a step of a specification out, the comment has the number of the issue that will put it in. Without one nobody comes back to it.

**Why**: A comment is read by whoever is in that file already. The issues are what the next batch is made of. "A follow-up", "routed" and "APPROXIMATION" sound as if somebody had taken it on, so a reader who meets them goes on, sure that it is known.

**What Happened**: Two comments said that the size which a picture's source has is not read: "Step 5.9 is the routed PICTURE SOURCE DIMENSION ATTRIBUTES follow-up" in HTMLImageElement.zig, and "APPROXIMATION" at the head of dimension_hints.zig. Both were true, and there was no issue. Weeks later the recorded pages of 43 sites were held against three browsers: 118 of 119 pictures of one start page had another shape, and two badges at the foot of every page of an encyclopedia were 25 pixels wide instead of 88. The test for it had been in web-platform-tests all the time, 4 of 15 subtests, but its directory is in no worklist, so no sweep said anything either. The repair took a morning (#1680). On that day some three dozen notes of this kind in `src/` named no issue.

**Fix**:
1. Leaving a step out, write the issue in the same hour, with what a page would see and the test that asks for it, and put its number into the comment.
2. Meeting such a comment without a number, look for the issue, and write it if there is none.
3. `grep -rn "APPROXIMATION\|follow-up" src --include='*.zig' | grep -v "#[0-9]"` lists them.

**Takeaway**: **"A follow-up" in a comment is a promise that nobody has heard. The number of its issue is what makes somebody follow it up.**
