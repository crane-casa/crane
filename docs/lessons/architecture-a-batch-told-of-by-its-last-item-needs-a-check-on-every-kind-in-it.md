# Architecture: A batch told of by its last item needs a check on every kind in it

**Date**: 2026-12-22
**Lesson**: Where many changes are reported once, by naming one of them, every listener has to get the same answer from any of them. That is a fact about what may be in the batch: write it down as a check that the build makes, next to the list of what may be in it.

**Why**: The listener that is there when the batch is made asks only whether something changed. A later listener asks what changed, of the one item that it is given, and is right in every test that has one item.

**What Happened**: Lane parse2 (GitHub #651): a clone's nodes are linked with one move of the document's tree version at the end, which names the last child (`refcount.copiesLinked`). The parser came to use the same end for markup that it makes in place, in an element script already has. Meanwhile another lane gave the document a watch on what its forms hold, which looks at the child it is told of: a control among the first children, and a paragraph as the last, and a form in no document that had been asked for its controls would have kept its old answer. The two changes merged without a conflict, and no test of either side failed. It holds because the fast parser makes no control, image or form, which nobody had written down where it mattered.

**Fix**:
1. A `comptime` check over the kinds that the batch may hold, beside the function that ends it: a kind that a form can hold stops the build, and the message says what has to be done then.
2. When you bring a branch onto a tree that moved, read what was added to the functions yours calls, not only the hunks that conflict. Ask of each new listener: what does it look at, and is that true for all of mine?

**Takeaway**: **A merge without a conflict says that two changes touch different lines. Whether they agree is a question for each function they both end in.**
