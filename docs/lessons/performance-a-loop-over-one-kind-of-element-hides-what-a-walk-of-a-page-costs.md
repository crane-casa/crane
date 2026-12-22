# Performance: A loop over one kind of element hides what a walk of a page costs

**Date**: 2026-12-22
**Lesson**: Measure a DOM member over as many kinds of receivers as a page has, and from every place script runs, not over sixteen <div>s.

**Why**: Each interface is a shape of its own to V8. Up to a limit an optimized read compares the shape and calls the getter itself; past it, the read is a builtin's look-up in a table, and none of the work done on the getter is what costs. A walk of a page meets five shapes in its first ten nodes.

**What Happened**: Every row of GitHub #621 was counted over elements of one kind, and its getters came down to the browser's figures: 123 instructions a `nodeType` against 108. Counted over a page's own mix they were at twice the browser's, 261 against 124, and had been all along: V8's limit was four shapes. The same was true of a call's place: from an isolated world, where an automation framework's script runs, the members that give a node back had never had the short path at all, 2,300 instructions against 311.

**Fix**: The lane's micro page counts each member over 1 to 16 kinds of elements (`kinds=`), and tmp/bind621/iso.py counts it from the page and from an isolated world, both beside the browser.

**Takeaway**: **A row that is at the browser's figure says so for the receivers it was given. Before a member is called done, count it over a mixed tree and from an isolated world.**
