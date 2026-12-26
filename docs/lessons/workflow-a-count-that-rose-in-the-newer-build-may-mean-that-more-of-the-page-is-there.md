# Workflow: A Count That Rose in the Newer Build May Mean That More of the Page Is There

**Date**: 2026-12-25
**Lesson**: Two builds beside a browser are compared by all counts together, and each rise is looked into before it is called a loss.

**Why**: Most counts of differences can only be taken of what both have. A build that lays out more of a page has more to differ in: more
pictures to ask for, more styles, more boxes.

**What Happened**: On 41 recorded pages a new build halved the differences from Chrome (text 802 lines to 271, focusable elements 603 to 115),
and still ten pages had a count that had gone up. Two builds alone would have made ten regressions of them. Seven were pictures that the
page asked for now and that the recording did not have, one was a page of which 480 elements more were there. One was real: a logo that was
as wide in the old build took room from its neighbour only now.

**Fix**: Run each build twice or more, and call a site worse only where every run of the new one is worse than every run of the old one.
Then, for each rise, list what differs in all runs of the new build and in none of the old one, and find its cause on the page.

**Takeaway**: **Say "worse" of a cause that you have seen, not of a count that rose.**
