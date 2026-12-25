# WPT: An exclusion that waits for something is looked at when it comes

**Date**: 2026-12-24
**Lesson**: A line that leaves tests out "until X" is part of X's work. Whoever lands X runs what waited for it, in the same batch; and whoever adds files of a kind first asks which lines leave that kind out.

**Why**: Nothing fails when a reason goes away. The list goes on leaving the files out, every sweep is green, and what they would have shown stays unknown.

**What Happened**: The worklist left out every `.xhtml`, `.xht`, `.svg` and `.xml` test, "XML-format runner pending row 113". The runner has opened such documents since 22 October. The line was met on 24 December, because all of svg/ was to join the list and a third of it did not. Of the 291 other files 285 passed whole, six did not, and five of the six were one real fault that no other test showed: a script of a page served as XHTML ran before the style sheets above it, and the tab did nothing while the parser fetched a script (GitHub #1201).

**Fix**:
1. In the commit that brings the capability: `grep` the exclusion tables (tools/wpt_subset.py, tools/wpt_gate_exemptions.txt, tests/wpt_runner/config.zig) for the reason, take the lines out, run the files with the runner that the last gate froze, and add them with what blocks counted as blocking.
2. Write the reason so that it can be found: the issue's number, not a row of a table that is gone.
3. A list of what is out is worth one read at the start of each milestone, with the question "is this still so?".

**Takeaway**: **"Pending" is a promise without a date. The commit that ends the wait is the one that keeps it.**
