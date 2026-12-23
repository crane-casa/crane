# Architecture: A parent rebuilt from the end state must first read every report about its children

**Date**: 2026-12-22
**Lesson**: A pass that takes a batch's reports one by one, and rebuilds a parent when a child's report asks for it, does the same rebuild once a child. Each rebuild has already read the source as the whole batch left it. Read the other children's waiting reports first, mark them read, and rebuild once.

**Why**: The rebuild is right every time, so no test fails, and it is cheap for the one or two changes a test makes. The cost is the number of changed children times the number of children. It shows only in a page that changes most of a long list at once, which is what a filter or a "collapse all" does.

**What Happened**: GitHub #821 found this in the emulated layout for inserted and removed children, and gave the pass a set of the parents it had generated: the second child-list report about a parent finds it done. Changed styles looked different and were left alone, because a style report about a child is about that child's own box. It was the same square (GitHub #824). `row.style.display = 'none'` on 1,000 rows makes 1,000 reports, each finds that its box is now of another kind, and each generated the parent's level again: 0.21 seconds, and a peak of 100 MB where the page alone takes 56, for one `offsetHeight`.

The set of #821 does not help there. When the first such report rebuilds the level, the other hidden rows' boxes still stand in it as they were, and the rebuild would link them again as they are: nobody has read their reports yet. "Generated already" is true and the level is wrong.

**Fix**:

1. Before the rebuild, walk the parent's children once and read the reports that still wait for any of them (`Pass.readLevel` in src/platform/kit/html_layout/incremental.zig). A child that is another box now is marked, and the rebuild makes it new.
2. Mark each report read by its node, so that its own turn does nothing.
3. Take the children by their nodes and not by their boxes: what one report asks for can rebuild a level of its own meanwhile.
4. Count reads of the source in the test, not time: 300 rows hidden one by one read 300 nodes, where they read 90,000 before.

**Takeaway**: **"Rebuilt once a batch" needs two halves: nobody rebuilds a second time, and the first rebuild has heard everybody. Ask of each kind of report whether its reader can be the first one.** The browsers have both halves by marking at the change and walking the parent's children once (Blink's `Element::RebuildChildrenLayoutTrees`, Gecko's lazy frame construction, WebKit's `RenderTreeUpdater`).
