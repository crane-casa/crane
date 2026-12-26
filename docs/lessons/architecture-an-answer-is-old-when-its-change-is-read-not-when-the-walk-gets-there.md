# Architecture: An answer is old when its change is read, not when the walk from the change gets there

**Date**: 2026-12-25
**Lesson**: A tree that keeps answers marks them old on the way up from each change, and that is right for one change. With two in a batch, the walk from the deeper one may lay out what is around both, and ask there for an answer that the other walk has not marked yet. Mark everything around every change first, then lay anything out.

**Why**: The walk from a change (`incremental.zig` `climb`) does two things on each step: it says that what it stands on is old, and it lays that out again. The first is needed by whoever asks next, and whoever asks next may be another walk. The order of the walks does not help: the deepest goes first, so that a box is laid out once and not twice, and the deepest reaches the common container before the others have begun. Worse, that layout often goes through the others' boxes and takes their mark off ("needs layout" is no longer true), so their walks never happen, and the old answer stays for good.

**What Happened**: A flex container keeps how high each of its items is of itself, and a column shares out what is left from that. Two texts changed in one batch, one in each of two items, the second one three elements deeper. The walk from the second laid the column out; the column took the first item's old height, 10 px where 20 were due, gave the item 35 px instead of 40, and in doing so laid the first text out as well. 1 of 63,000 random rounds had it, and it had been there for as long as items had kept an answer.

Three more of the same family were found in the same week, all in answers that a layout keeps:
- An item that was measured at two widths kept both answers. A block in it changed and was, where it stands, as high as before, so the walk ended there, and rightly: nothing around it had changed. The answer for the other width had. (The item's own check knew of such answers, [from the last time](architecture-a-change-check-that-asks-the-last-question-again-misses-those-before-it.md); the walk never got to the item.)
- An answer was kept for the height that the item was to have. In quirks mode there are two such heights, the item's own and the one that a percentage goes up to; the key had one of them.
- A question about a box ("how high may it be?") read the paddings that the box had from its last layout, where the first layout of a page had read none.

**Fix**: `Pass.layOutRoots` goes up from every change first and makes what each item around it answered old (`Tree.outdateAround`); only then the first walk begins. An item with more than one answer is asked again whatever changed in it, since "as before where it stands" says nothing about the other answers. The key has both heights. A question that may come before a layout reads the style, not the box.

**Takeaway**: **Two passes over the changes: first everything that was said around any of them is old, then the work begins. And for each answer that a tree keeps, ask who may read it between the change and the walk, what it was an answer to, and whether "nothing changed here" was said for this question or for another one.**
