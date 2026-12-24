# Architecture: A layout that is told of changes must be told by every writer of a style

**Date**: 2026-12-23
**Lesson**: Where a kept result is renewed only for what somebody reports, list the writers and look for the one that reports nothing.

**Why**: The layout keeps its boxes and lays out again what it is told of: a DOM mutation, a style rule, an attribute. An animation is a
writer of styles too, and it writes none of these. The style engine never needed to be told: it compares a key at each read. So
nothing was missing until something else kept a result.

**What Happened**: GitHub #1008. `el.animate({ width: [...] })`, a CSS animation or a transition moved the width that the style
engine computed at each frame, and `getBoundingClientRect()` went on answering the width of the first layout. No test had both. It
came out when `getComputedStyle().width` began to answer from the layout (#710): a test of animated values from long before failed
in the Debug check that compares the layout with a whole new one.

**Fix**: The index of the animations' targets, which is built again when their values moved, names each element that had an effect or
has one; the layout source brings it up to date before it compares revisions, and a layout that is kept as current reads one
counter more (`Navigables.animated`).

**Takeaway**: **When a cache is renewed by reports, write down every way its input can move, and test each with nothing else moving
beside it. A second reader of the same input finds the gap; do not wait for it.**
