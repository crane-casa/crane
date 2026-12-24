# Architecture: A mark beside a key says "maybe" where the key said "no"

**Date**: 2026-12-24
**Lesson**: Where a cached value already knows by its key whether what it asked for has moved, do not mark it stale as well. The key can answer "nothing moved"; a mark can only say that something may have, and nobody but a reader who does the work takes it off.

**Why**: Some questions are asked so that no work is done: "is an update of the page due?", "is the focused element still shown?". They read the caches and resolve nothing. A mark has them answer yes.

**What Happened**: A menu that `:hover` shows had no box, for nobody told the layout of a hover (GitHub #1053). The repair walked the elements that a state reaches and marked their styles stale, as a changed class does, because the walk that tells the layout was the walk that marks. The styles needed none of it: what is hovered, pressed and focused is in their key, with a note of which of these each one asked for. From then on every click on a button left its style marked, the question whether the focused element may still have the focus had no answer without a read, and each click got an update of the page that found nothing (GitHub #1090). In Long Animation Frames the key after a click belonged to the click's frame, in half of the runs of one test, and that was the only test that saw it.

**Fix**: The walk tells the layout, which has no keys, and marks nothing (`dom/style/invalidation.zig`, `StateReads`). A move that reaches nobody is taken out of what an update compares, so a page that declares a transition has none for it either.

**Takeaway**: **When a second cache has to hear of a change, tell that one. Ask first how the first one finds out, and leave it alone if it does.**
