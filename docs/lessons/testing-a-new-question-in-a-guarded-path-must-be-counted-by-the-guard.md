# Testing: A new question in a guarded path must be counted by the guard

**Date**: 2026-12-23
**Lesson**: A test counted the questions that a change of an attribute asks by text, and pinned them at none. A later change added another such question to the same path without that counter, and the test stayed green while the rows it stands for rose by up to 23 percent.

**Why**: A counting test sees what goes through its counter. It says nothing of work that a new function does beside it, although its name ("a change asks of no name and no value as text") reads as if it covered the whole path. So the guard is part of the path, and whoever adds to the path adds to the guard.

**What Happened**: #59 asks at each change of a class, an ID or a data attribute whether a rule names the value, where the page has somebody who waits for an update. The question built its key in a buffer and hashed it, up to three times a change. The test directory had a test for exactly this (attribute_values' counter of text questions), written by another lane for the invalidation sets. It passed, because the new question had its own hash function and did not count itself. The hand-in's cost pair did not show it either: the pair's copy of the benchmark pages was older than the rows of a used page. It was found by a count of the whole suite's instructions after the batch was closed, and the batch landed with five rows over the bar.

**Fix**: The question counts itself in the counter that was there (`invalidation.TextQuestions`), first, in a red commit: 100 changes asked 100 to 300 times. Then its answer was kept by the number of the value, and the same test holds the bound. Search for the guards of a path before adding to it: `grep -rn "count\|Questions\|Reads" tests/<area>` for the function that you change.

**Takeaway**: **When you add a lookup, a copy or a walk to a path, make it count itself in the counter that the path's tests read, in the same commit. And count the rows of the path that you touched yourself before you hand in, with the benchmark pages of the day.**
