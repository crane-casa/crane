# Architecture: A change says where it is, and a Debug build makes the whole beside it

**Date**: 2026-12-24
**Lesson**: A cache of a whole document with one version for "something changed" costs each small change the whole. Keep the parts by the place that owns them, let each change mark its place, and have Debug builds make everything beside the part that was made and compare.

**Why**: One number that every change moves is easy to be right with, and nothing measures it while a document has one part. The cost is a product: how many parts there are times how often one of them changes. No single profile of a small page shows it.

**What Happened**: The style engine had one list of the active sheets, the document's and every shadow tree's, and one `sheets_version`. A component with a style sheet of its own moved it, and the next style read made the sheets of all trees again. With 2,000 components in the page one more cost 212 million instructions, Chrome's 0.72 million (GitHub #1123). The layout had the same number in its revision, so the page was laid out as a whole as well: 19.7 million instructions with 500 components, Chrome's 2.4 million. And because everything was made again from scratch, nobody missed a message that was never sent: a shadow root that had adopted sheets before it came into the document told nobody that it was there, and had none of them until some other sheet changed (GitHub #1127). Safari 27.3 has the same bug.

**Fix**:

1. The parts are kept by what owns them: a map from shadow root to its sheets.
2. Each change marks its place (`StyleEngine.sheetsChangedIn`), and only a change whose place is not known marks all (`SheetChanges.all`).
3. A Debug build makes the whole beside every part that is made, and compares (`checkAgainstWhole`). Each test of the suite that changes a sheet is then a test of the marks, and the message that nobody sent fails there by name.
4. What reads the version for "anything may have changed" is told of each thing instead: the layout brings the sheets up to date first, and hears of the elements that they reach.

**Takeaway**: **When a small change costs the size of the document, look for the one version that it moves. Marks are safe to add when a Debug build makes the whole and compares: write that comparison first.**
