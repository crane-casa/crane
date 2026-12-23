# Architecture: What goes at the next safe point needs a safe point that comes

**Date**: 2026-12-23
**Lesson**: Memory kept for the next object of its kind, and given back at the next safe point that finds it unused, is kept for good when that safe point is one that only another object of the kind can bring. Tie the end to something that happens to every page.

**Why**: A realm keeps the storage of its dead events for its next ones. The rule said that what nobody has taken by the next safe point goes back to the heap, and it was carried out where a dead event is brought in: the first one of a new collection closed the places of the one before. A page that makes no more events brings none. Its last round's storage had no next safe point, whatever else the page did and however often the collector ran. An idle second or a memory notice from the system took it, and a page that keeps working has neither.

**What Happened**: Lane node650. The memory pair of a round of event rows showed 10 to 12 MB more in the heap's partition for objects after the rows than main, with nothing alive in it. The first answer was that the storage comes back by itself, which was read off the rule and not measured. A script that read the partitions around a collection, an idle second and a critical notice showed all three: the collection left the 10 MB, the other two took them. The notice had a hole of its own: it let go of the storage first and collected afterwards, so that the collection's own dead filled it again.

**Fix**:
1. `DeadObjects.Agent.collectionOver`, which the agent calls once for each collection of any kind: when neither that collection nor anything since the one before has ended an object of these interfaces, the unused storage goes (src/runtime/dead_objects.zig).
2. The critical notice lets go of the storage again after its collection has ended what it found.
3. A test for each that makes no more of the objects: tests/html/node650_reused_objects_test.zig counts what the heap holds after a full collection that finds none, after young ones that other objects bring, and after a notice.

**Takeaway**: **For everything that "goes at the next X", ask who brings X when the thing that made it stops: if nobody has to, tie the end to an event that every page has, and measure it on a page that has stopped.**
