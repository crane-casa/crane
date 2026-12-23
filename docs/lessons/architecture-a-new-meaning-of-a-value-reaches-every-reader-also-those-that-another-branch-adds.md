# Architecture: A new meaning of a value reaches every reader, also those that another branch adds

**Date**: 2026-12-23
**Lesson**: When a stored value gets a new meaning, each place that reads the stored form has to know it, and a branch made at the same time can add one. Git joins the two without a conflict, and the compiler has nothing to say.

**Why**: The meaning is in the value, not in its type. The reader on the other branch was right when it was written.

**What Happened**: #766 gave a style attribute the value "CSSOM set it, nobody has read it, its text is not written yet": one number for every such element. Each reader goes through `View.entryAt`, which has the text made. The branch below it in the same merge train had written `isEqualNode` anew meanwhile, by comparing the stored numbers, which is right where equal numbers are equal texts. The merge had one conflict, in another file. After it an element with `color: red` was equal to one with `color: blue` until somebody read either attribute.

**Fix**:

1. After a merge, search the other side's added lines for each way to the stored form (`stored()`, `.value ==`), not the conflicts alone.
2. Name the stored form so that nobody takes it by chance, and say at its declaration who may read it.
3. Have one test for each reader, by what a page sees and not by the function that reads. The test of `isEqualNode` came with #766 and fails without the repair, whoever writes the comparison.

**Takeaway**: **A new meaning of a value reaches every reader, also those that another branch adds. After each merge, search the other side's new lines for the stored form.**
