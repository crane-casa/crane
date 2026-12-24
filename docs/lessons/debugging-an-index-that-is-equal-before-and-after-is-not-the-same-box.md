# Debugging: An index that is equal before and after a pass is not the same box

**Date**: 2026-12-24
**Lesson**: Where a list gives its freed slots out again, "its parent's index did not change" is no proof that its parent did not: in the same pass the old parent can be freed and the new one made in its place. Compare what was read of the old one with what the new one says.

**Why**: The layout keeps an element's box when the level around it is made again, and lays it out again only where something that its last layout read is another. One of those things is the box it is in. The question was asked as `linked.parent != entry.parent`: two indexes. An anonymous block is freed and made again each time its level is, and `Tree.add` hands out the slot freed last, so the new anonymous block often has the old one's index. Two equal indexes are then the usual case for two different boxes.

**What Happened**: Twice in one batch (lane bugs808, 2026-12-23).
1. An inline element with a block in it (GitHub #993) moved from one anonymous block to the next one in the same slot. The block's containing block had another direction, and the block stayed at the old side. The first repair asked whether the parent was an anonymous block at all, for inline boxes.
2. That repair said nothing of the other boxes. A relatively positioned block (GitHub #640), whose `left` or `right` gives way by its container's direction, kept its place when `display: contents` around it became `rtl`. A random round on the batch's joined tree found it, not the lane's own rounds.

Both came from the random rounds as "box at 30, the whole layout -10", in a pass that had reported everything it should have.

**Fix**: Keep beside the index what the box's layout read of its parent (`Offered.Around`: kind, inner display, direction), and compare that where the old parent is one that the pass frees. An index is compared only for a parent that the pass does not free.

**Takeaway**: **An index compared before and after a free and an add tells you about the slot, not about the box: compare the values that were read, and when you repair one user of such a comparison, look at every other one in the same function.**
