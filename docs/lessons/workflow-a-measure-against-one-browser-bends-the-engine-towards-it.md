# Workflow: A Measure Against One Browser Bends the Engine Towards It

**Date**: 2026-12-26
**Lesson**: Whatever is measured beside a browser is measured beside Chrome, Firefox and Safari, or the engine grows towards the one that was asked.

**Why**: A lane repairs what its measure shows. Where the three differ, a measure that knows one of them calls the other two wrong, and nobody sees it, because no column is missing: there is only one.

**What Happened**: For three weeks the comparison of real sites, the share of boxes "within 4 px" and most tables of issues asked Chrome alone, because its DevTools port was there and the others needed a client of their own. Questions to the user and release notes then reasoned "as in Chrome". The user corrected it several times, and each time the correction went into words and not into the tools. When 36 sites were asked in all three (46,584 boxes, 2026-12-26), the browsers were within 4 px of each other on 80.6 to 85.0 % of the boxes, and Crane was with Chrome on 86.7 %, with Firefox on 70.6 % and with WebKit on 73.8 %: closer to Chrome than any browser is, and further from the other two than they are from anybody.

**Fix**:
1. The layout measure is the share of boxes where all three agree, and Crane's with each beside it.
2. The survey of sites drives Chrome, Firefox and the WebKit of Safari over the same recorded copy.
3. The tools refuse the habit: `merge_gate --check-message` a release note that names one or two of them, the script that files issues a body that does.

**Takeaway**: **Before you believe a number "against the browsers", count the browsers in it; a rule that people have to remember is written into the tool that they use.**
