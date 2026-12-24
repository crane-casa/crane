# Architecture: A state that a rule reads is an input of the layout

**Date**: 2026-12-23
**Lesson**: A cache that is told of changes has to be told of every kind of change. A second cache that finds out for itself, when it is read, hides that nobody tells the first.

**Why**: The style engine finds a style stale by its key when somebody reads it: the hovered, the pressed, the focused and the targeted element are in the key. The layout keeps what it has read and is told of each element that changes. Attributes, children, texts and form controls' states were told. What designates an element - the mouse, the focus, the address, the top layer - moves no version of the tree and was told by nobody.

**What Happened**: `.menu:hover > ul { display: block }`: `getComputedStyle()` said `block`, and `getBoundingClientRect()` said 0,0,0,0 until something else in the element changed (GitHub #1053). Every test of `:hover` read the computed style, which was right. The fault came out when a popover's place was asked of a page that had been laid out before.

**Fix**: The writers of the designations say what moves from where to where (`dom/style/designations.zig`), and the elements whose state has flipped are invalidated and told like those that a class reaches.

**Takeaway**: **For each cache that is told, list what can change its answer and find who tells of it; ask the test's question of the cache that keeps, in a page that has been read before.**
