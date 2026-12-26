# Workflow: "Before" is the tree that the branch goes onto

**Date**: 2026-12-25
**Lesson**: A "before" figure in a report comes from a run of the commit that the branch is merged into. A run of the branch from some days ago has the same name in the head of whoever made it, and is another thing.

**Why**: While a feature grows, each run is compared with the one before it, and that is right: it says what the last change did. The last of these comparisons then goes into the report as "what the branch does", for it is at hand and its numbers are fresh. Nothing about it looks wrong: the gain is there, and so are the losses. They are those of a day's work.

**What Happened**: Grid layout was reported with "11,639 of 16,016 subtests of css/css-grid pass, 10,672 did", and with 68 subtests lost, each by name. The 10,672 were those of the first version of the grid itself. Before there was any, 5,637 passed. So the gain was three times as large as reported, which hurt nobody; and 53 more subtests were lost, in 16 files whose boxes are in a vertical writing mode: as plain blocks they had stood where the tests want them, by chance. The first version of the grid had lost them already, so no later comparison could show them. A run of all of css/ for another change found them.

**Fix**: The base's runner is built once and kept beside the branch's (`runner-<sha>`), and the last comparison of a branch is with that. It took 24 seconds. The report names both commits.

**Takeaway**: **Write the two commits next to every "before" and "now". If the first one is not an ancestor of the tree that the branch goes onto, the figure is about your week, not about your branch.**
