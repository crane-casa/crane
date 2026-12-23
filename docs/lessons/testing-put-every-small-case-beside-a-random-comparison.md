# Testing: Put every small case beside a random comparison

**Date**: 2026-12-22
**Lesson**: A random comparison of two implementations finds that they differ. It does not say that they are equal: where the state that matters is a few small numbers, count them all out in a test of their own.

**Why**: A random walk meets the states it meets. One that shows only where three numbers stand in one relation - a child's index, the index it goes to, a range's offset - is one in some hundreds of the changes a walk makes, and a walk that looks at its documents once in a hundred changes sees only what the later ones did not cover up.

**What Happened**: Lane ins653 (GitHub #653) gave the binding a direct way to move a node, beside the generic one, and a test that makes the same thousands of random changes in two documents, one with the direct way closed, and compares everything a page can read of the two: the tree, the live lists, the styles, a range. The direct move took the node from its old place and then told the ranges of its new one. DOM's "insert" does it in the other order: step 5 counts the new place while the node still has the old one, and step 7.1, "adopt", takes it from there. The two orders agree in every case but one: a range whose offset is the index of a node that moves to an earlier place in the same parent. The walk passed in every run until a new kind of change was added to it, for the sequence was another one then. The test that enumerates - four children, each before each other, before itself and last, with a range at each two offsets: 300 moves, well under a second - named every wrong case the first time.

**Fix**:
1. For a step that computes with small numbers, write the loop over all of them first: every index, every target, every offset, for the smallest parent that has a first, a last and two in the middle. Compare with the other implementation, not with numbers worked out by hand.
2. Keep the random walk for what the loop cannot reach: what one change leaves for the next.
3. When a random test fails after only its sequence changed, the bug is older than the change. Look for it in what the walk compares, not in what was added.

**Takeaway**: **A random comparison that passes has said "not in this sequence". Enumerate the small cases, and let the random one look for the combinations.**
