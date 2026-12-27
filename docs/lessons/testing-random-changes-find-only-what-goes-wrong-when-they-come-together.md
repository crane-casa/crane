# Testing: Random changes find only the faults of what they change together

**Date**: 2026-12-26
**Lesson**: Tens of thousands of random rounds changed a style, or moved a box, and never did both in one step. A saved page did, and its scroll size was wrong.

**Why**: A generator that draws one kind of change at a time tests each report by itself. Where two changes come together, one report often stands for both, by an agreement between two modules: "I tell you of A only where nothing else changed; else B says it." That agreement is what breaks, and no single change comes near it.

**What Happened**: The style engine tells the layout that a transform is another one only where no other value that a layout reads is. Else it says that the style is another one. The layout reads that style, and where it is the one that it has already - `list-style` of what is no list item says nothing of its box - it looks no further. The kept style says that there is a transform, and not which. So the scroll sizes around the box stayed those of the old transform (GitHub #1837).

The random rounds had a report of a transform and a report of a style, each drawn by itself. The test's own tree also compared styles as the layout keeps them, so that it could not even say "another value, the same to you", which Crane's engine says all the time. A hunt on 51 saved pages found it once in 153 runs, in the middle of a transition. The small page had five lines, and 26 of 95 properties took the same way.

**Fix**:

1. Write down, for each report between two modules, what it leaves out because another report says it. Each such sentence is a pair that a round has to draw together.
2. Let the test's source say everything that the real one says, also what looks useless: a change that is the same to the reader. (`TestTree.other_values`, `movedBeside`.)
3. When one value is found, try them all: a loop over every property that is read, each changed together with the transform and compared with a layout made anew, took one page and a minute, and named 25 more.

**Takeaway**: **For every report that stays silent because "the other one says it", make the test change both at once.**
