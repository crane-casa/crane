# Workflow: A list that moves to the tracker is walked line by line

**Date**: 2026-12-25
**Lesson**: When a list in a file becomes issues, give every line of the file its issue's number, and look at each line that has none. It is done, and something shows that; or it is lost.

**Why**: The issues are made from the list, so whoever makes them looks from the list to the tracker once, and afterwards everybody looks at the tracker alone. A line that was passed over is then in no list that anybody reads, and nothing reports it.

**What Happened**: The queue of 0.2 and the audit's lists of 0.1 became issues in December. The walk for #15 held about 550 lines against 1,490 issues. Six that are about the product had neither an end nor an issue:
- what the MCP server sends to a client without being asked, which the user had wanted in 0.2 on November 27: nothing of it was begun, and the roadmap still said 0.2 on the day before 0.2 was closed for new work;
- a report for V8 about a marking task that spoils its own average, which somebody "drafts and the user files": no draft was ever made;
- a walk over every live range at each step of an edit, held back "with the speed work": measured now, joining two paragraphs beside 4,000 ranges takes 0.55 ms where Chrome takes 1.96, so there is nothing to do;
- three small differences in how DevTools intercepts requests, kept for "the next batch". Two are still there, and the third had gone with another repair.

The versions had gone apart too: the roadmap said 0.2 of four items that the tracker had moved to 0.3 and 0.4.

**Fix**:
1. Get every issue once (`gh api --paginate "repos/.../issues?state=all&per_page=100"` into a file), and match the list's lines with it, by number and then by the words of the title.
2. Write the number into the line. A line without a number gets a check on main or a measurement, or an issue the same day.
3. Hold the versions in the roadmap against the milestones in the same walk.
4. The list's first line then says that the tracker decides from now on, and since when.

**Takeaway**: **An item is lost in the move from one list to another, not while it is on one. Walk the old list to its end before you stop reading it.**
