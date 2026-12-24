# Workflow: A Merge That Keeps Both Early Returns Can Switch One Lane's Loop Off - Each Fast Path Counts Itself

**Date**: 2026-12-24
**Lesson**: Where two branches give one function a quicker way each, a clean merge can leave the guard of the one in front of the other, and every test stays green: the slow way gives the same answers. Each quicker way needs a test that counts how often it was taken, and the merge is proved by those counts.

**Why**: A fast path is right when it does what the slow one does, so tests of behaviour cannot tell whether it runs. A guard that was true when it was written ("the loop reads one word") is a line of text to a merge, and the other branch's change that made it false is a line somewhere else.

**What Happened**: Dead elements of one kind are freed in a loop. One lane taught the loop to ask an element for all the objects it keeps, so that SVG's elements go in it (GitHub #926). Another lane, in the same days, let forms, fieldsets and outputs end plainly, and since the loop it knew read one word, it sent every type that keeps two objects past it with an early return (GitHub #963). Both landed in one batch without a conflict. From then on no SVG element went in the loop, whose code was all there. Two days of gates, a full A/B and the lanes' own suites were green; a count of `createElementNS` beside Chrome, made for something else, showed it.

**Fix**:
1. The early return went: the loop asks for as many objects as a type has.
2. A test makes two thousand of one kind and drops them, and reads the queue's own books for how many of them the loop took: for texts, comments, fragments, and elements with one, two and three kept objects.
3. After a merge that touches a function with several ways through it, read the function whole once, and ask of each early return whether the reason in its comment still holds.

**Takeaway**: **A fast path is only kept by a test that counts it; behaviour tests stay green when a merge switches it off.**
