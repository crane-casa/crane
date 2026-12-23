# Architecture: a change may go untold only where nobody keeps what it changes

**Date**: 2026-12-23
**Lesson**: Before a report is dropped as "nobody reads this", ask who still keeps an answer from before, not only who can ask from here on.

**Why**: A layout is told of each change of its document and reads the reports at the next question. An element outside the document has no box, so a page that builds a thousand rows and then inserts them told the layout three thousand things that no layout reads, and past its limit the layout lays the whole document out. "What is inserted is read as it then is" is true of an element that is new. It is not true of one that left a moment ago: its boxes stand until the layout is made again, and when it comes back before that, they are used again.

**What Happened**: The reports of every change outside the document were dropped (GitHub #918). Two things broke, and only a Debug build's comparisons said so. The version that the layout compares still moved with each such change, so a layout that was right read as stale with no report, which is its sign for "a change went unreported, lay everything out". And a list that was removed, lost a row and was put back within one task kept the box of the row it had lost: 854 pixels for 853.

**Fix**: The version that a layout compares leaves out the moves that nobody told it of (dom.refcount `DocumentCounts.outside`). From the moment that anything leaves the document until the layout asks again, changes outside are told as before (`DocumentCounts.left`).

**Takeaway**: **A report is a correction of something that somebody keeps. It may be dropped where nothing was kept, not where nothing can be asked.** The test for such a change takes a thing out, changes it there and puts it back before anybody asked.
