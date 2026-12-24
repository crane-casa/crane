# Testing: Random Rounds That Read After Three Changes Never See What Forty Do Together

**Date**: 2026-12-24
**Lesson**: A rule that holds between two reads - merge these reports, tell this once - is tested by many changes between two reads, most of them of the same few nodes. A random test that reads after every one to three changes hardly comes to the state where such a rule acts.

**Why**: Rounds with few changes are written for the changes: a small batch shrinks well, and each kind of change gets its turn. The state that a batch builds up - a parent changed twice, whose child came from a parent changed once, both of them gone from the page by now - needs a dozen changes that meet in the same few places, and three random ones in a tree of sixty nodes never do.

**What Happened**: From GitHub #1125 on the layout is told of a parent's first two changes and of none after them, until it reads. The random rounds that compare an incremental layout with a whole one ran with a source that tells so, at most three changes between two reads: 80 rounds, all green, and so were 400 more. The same rounds with up to forty changes, three in four of them of three nodes chosen for the batch, failed in the first run. A node had gone into a parent that was told of no more, and that parent had left the page: the removal of the node, which the layout reads by itself, took the box that the new parent's list had just made for it, and the old one stayed. The same round told of every change held, which said in one run that it was the new rule's fault and not an older one's.

**Fix**:
1. The rounds have a number for the most changes between two reads, and with a large one most changes are made to a few nodes that are chosen for each batch.
2. Each new rule about what is told runs under both numbers, and the same seed can be run with the rule and without it.
3. A round that fails is made a test of its own from what its boxes say, with the four changes that matter, beside the seed.

**Takeaway**: **Choose how many changes meet before a read, and where, by the rule that is tested: one that merges changes needs many of them in few places.**
