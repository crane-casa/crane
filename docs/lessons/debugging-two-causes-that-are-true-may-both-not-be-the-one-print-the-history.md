# Debugging: Two Causes That Are True May Both Not Be The One - Print The History

**Date**: 2026-12-23
**Lesson**: A defect that is found by reading can be real and still not be what the failing test sees; the history of the thing, printed
once, names the cause that reading missed.

**Why**: Code that keeps state between events (a store, a queue, a cache) has several ways to come out empty. Reading finds the ways
that the code mentions. The way it does not mention - an event that never arrives - is not on the page.

**What Happened**: Elements that a page sent an event to, and dropped, went to the heap instead of waiting for the next ones
(GitHub #947). A test showed it: 61,700 of 120,000. Reading found a cause: the store was let go of after the first slice, because nothing
waited in it yet. True, repaired, and the test said 61,600. Reading found a second: what one slice left was given back when the
next collection's dead began to end. True as well, with a unit test that failed; repaired, 61,700. Then the store printed each opening, each
closing and what it was offered, nine lines of each kind, and the first screen had it: slices came one after another and there was no
opening among them. A young collection lets go of a node in place when something else holds it, and here an event held every one;
so no reference was left for the safe point, and the safe point is what opened the store. A third defect showed on the same screen: each slice
made the store forget how many the page had made.

**Fix**: The safe point makes room for the nodes that are still to come, by the count of those that were let go of in place
(`Registry.dropped_in_place`), whether or not a reference was left for it.

**Takeaway**: **After the first repair that does not move the figure, print the history of the state before reading on: every event that
changes it, a few lines of each kind, with the counts of what it took and what it refused.** Keep the repairs that were true, each with
its own test; but do not take the next plausible one for the cause.
