# Debugging: Write down what a random round needed before you write its small test

**Date**: 2026-12-25
**Lesson**: Read the trace of a failing random round to its end and list every fact that the failure needs, with the reason for each. The small test has all of them, and it is run without the repair first.

**Why**: A random page fails where several things meet that no one thinks of together. A small test that has all but one of them passes, with the repair and without it, and says nothing.

**What Happened**: One random page of 14,400 had a cell of a table 75 px high that should have been 85 (GitHub #512). The cause was found in an hour: while a climb from a deeper change laid the page out, a table in the cell answered from its last layout first and laid out what was new in it for the
second question. The small test took seven forms. Six had "a table in a cell, one more child in it, and a deeper change", in other shapes each time, and passed without the repair. The trace had said the rest all along: the table around the cell was made again in the same frame, so that nobody
knew whether what is in the cell goes by its height; and the cell had a `height` of its own, lower than what is in it, which has the second question ask for another height than the first. The same for a flex container, which asked whether the fault was older than the tables, took four: a
container that was `display: block` before has all its boxes made again, so that nothing answers from before; and one that is less wide asks the block in the item for something new at once. With both right it failed, on the main branch too.

**Fix**: For each value in the trace that is not the one you expect, ask why it is that one, and go on until the answer is a line of the page: "asked again with 75" - because the cell is held to a height - because the page says `height`. For each box that has to answer as before, ask what would have it asked for something new: its width, its height, its own box made again. Then write the page from the list. Commit the test in a tree without the repair and see it fail there; only then beside the repair. The random page itself is kept as a test in any case: it has everything.

**Takeaway**: **A small test that never failed is a guess. Take the page from the trace, not from the explanation - and ask with it whether the fault is older than the change that showed it.**
