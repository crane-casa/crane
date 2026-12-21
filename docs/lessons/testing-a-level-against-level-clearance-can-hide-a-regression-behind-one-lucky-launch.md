# Testing: A level-against-level clearance can hide a regression behind one lucky launch

**Date**: 2026-12-21
**Lesson**: The cost verdict's rule (a), which reads two-level rows level against level, cleared a 6.5x instruction regression because one of seven tip launches happened to land on the base's level. When a row clears by (a), read where the tip's launches sit. If most of them sit on a level the base never reached, the row is over.

**Why**: Rule (a) handles rows whose launches split between two levels for reasons that are not the change, such as a collection landing in one launch and not the next. It compares the levels both sides reached and clears the row when each shared level reads within the bar. As written, one shared launch is enough to make a level shared. A regression that moves the tip to a new level most of the time, but not every time, then compares only the one launch that missed it, and clears.

**What Happened**: In lane sel667's round 1 (tip 7bb77b2ed against the pin 260977c36d), `style.geometry-read-atomic-insert` read 6.526 on instructions.
- Tip launches (M): 19.9 | 132.4 133.0 136.4 137.9 139.0 139.9. That is 1 low and 6 high.
- Base launches: 20.9 x6, 30.1. That is 7 low.
- The verdict: "level against level: low 0.951 ... CLEARED (a)". The tip's median launch was on a level no base launch reached.

Round 2 (3cfc7a6e3) had the same code under the row and no lucky launch: tip 0 low and 7 high (132.1-139.9), base 7 low (20.9-25.5). The verdict was "OVER - SEPARATE LEVELS", with 1% of the gap off the main thread. The regression had been there since round 1, and parse1's own cost against the same pin read the row at 1.00. The same verdict also cleared `query.qsa-sibling-adjacent-large` by (a), with tip 2 low and 5 high against base 7 low and 0 high: the tip's majority sits on a level the base never reached.

**Fix**:
1. For every row a verdict clears by (a), count the tip's launches per level. If the base reached none of the levels where the tip's median launch sits, treat the row as over and find the cause, as for any over row.
2. Proposed for merge_gate (the integrator decides): rule (a) clears a row only when the tip's median launch lies on a level the base also reached. One shared launch does not make a level shared for the tip's majority.
3. A lane re-reading such a row should reproduce it outside the window: a micro copy of the workload, two-point instructions, and a count of the work it should not do. Here that was the lineage entries a style read resolved: tests/html/sel667_insert_restyle_test.zig.

**Takeaway**: **A clearance is only as good as the launches it compared: when the tip's majority sits on a level the base never reached, the row is over, whatever one lucky launch says.**
