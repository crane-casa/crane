# Architecture: A Loop Along One Kind of Link Still Recurses Along the Others

**Date**: 2026-12-22
**Lesson**: Before a recursion is called gone, list every link by which one object owns another; a loop that follows only the first kind leaves the others to nest.

**Why**: A node owns other nodes in three ways: its child list, its shadow root, and its template contents. Freeing a tree was a recursion through the child list until lane crash1 made it a loop (`dom.tree_teardown.freeAllDescendants`). The other two links stayed with the host's own teardown, "in one go", because shadow trees were taken to nest a few levels deep. A page decides how deep they nest.

**What Happened**: 32,768 shadow trees in one another, or as many templates, ended the process when the page went away (GitHub #836): each host's teardown freed its shadow tree, whose teardown freed the next host, one set of frames a level. Cloning nested templates did the same through the template's cloning steps. The loop had tests of trees 10,000 levels deep, by every way a tree goes, and they passed: they nested children.

**Fix**: The loop asks a node with no child left whether it holds a tree outside its child list that goes with it (`treeInside`), goes in, and climbs back out through the host. The host's teardown then finds an emptied root. The question "does it go with its host" stands in one place, which the loop and the host's teardown both ask, so that a tree script holds is left alone by both.

The test cost more than the change. 262,144 levels are quadratic wherever one step looks at all there is, and three things did: a unit test's own check climbed from each insertion to the root (bounded now, `refcount.check_height`); a host put around a nested shadow tree has the insertion walk what it holds; and the engine looks for the root of each wrapped node's tree. The trees are made by copies of copies, and by native calls that wrap nothing.

**Takeaway**: **When you turn a recursion into a loop, write down every owning link and give each its own depth test. Build the deep input in a linear way first, and time it: a deep test that never ends proves nothing.**
