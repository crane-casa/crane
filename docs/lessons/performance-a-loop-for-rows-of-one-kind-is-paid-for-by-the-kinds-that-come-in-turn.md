# Performance: A Loop For Rows Of One Kind Is Paid For By The Kinds That Come In Turn

**Date**: 2026-12-24
**Lesson**: When you give a run of like things a loop of its own, count the run of two kinds in turn as well: what the loop reads before it
finds that there is no row is paid by every one of them.

**Why**: A loop over many of a kind reads ahead, so that the memory of the next ones is on its way while it works on the first. The
question whether the next one is of the kind at all comes after that. In a row of 64 the look is one part in 64 of each. Where kinds
alternate it is all of it, for each.

**What Happened**: The objects that a collection found dead end in rows of one interface (GitHub #973): an event took 70 instructions fewer
with it, a TreeWalker 100. The rows for which it was made were counted, each of one kind. A controller and its signal die in turn. After each
of them the loop read the records of up to 64 objects behind it, and only then asked the first of those for its interface: 850
instructions of each, 1,700 a pair. `new AbortController().signal` went from 5,026 to 6,365 instructions while `new AbortController()`
went from 2,468 to 1,966 (GitHub #927).

**Fix**: The next object is asked for its interface before anything behind it is read. A look goes over four, twice as many as the last one took
when that was all it looked at, and no more than it took otherwise. What a row needs to begin - what its interface says, where its realm
keeps such storage - is kept for two rows side by side, so that a pair in turn begins none.

**Takeaway**: **Ask the cheapest question of the next one first, let the look grow with what the last ones gave, and count beside the row that
the loop is for the same number of things of two kinds in turn.**
