# Debugging: A crash that a change uncovers may be older than the change

**Date**: 2026-12-24
**Lesson**: A new order of things shows an old fault. Trace the crash before deciding whose it is.

**Why**: Code that frees by the answer to a question can be right by luck, as long as the order never asks the question at the wrong time. Any change of a table's order, an allocator or a collection takes the luck away, and the crash appears in the change's own first run.

**What Happened**: A change of how wrappers are held crashed one DevTools test three times of three, and the tree before it passed. The crash was put down to the change, which was the third form of a hard piece in one night. The trace said otherwise: the end of a DataTransfer asked whether its realm has an engine, to know whether two lists were its own to free. A realm whose engine has gone answers as one that never had any. The lists had their own ends, and which came first was the order of records in a table, which the change had moved. The fault had come in the day before, in another commit that passed every run.

**Fix**: Both answers were kept apart (was there ever an engine, is there one now), an end remembers what it made instead of asking, and a lint refuses the question in an end. The change was switched off for that batch all the same: it had two failures of its own, and a crash that is not understood yet is reason enough. But the search went to the right file because the trace came first.

**Takeaway**: **"It passed before my change" says when a fault shows, not where it is. Get the trace, then decide.**
