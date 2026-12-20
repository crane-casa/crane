# Architecture: A read path that recomputes layout-wide state on every read turns O(1) reads into O(children) after each write

**Date**: 2026-12-19
**Lesson**: State that depends on the whole layout - the viewport's scrolling area, a document-wide clamp, a root's overflow - is recomputed once per layout pass and kept, never on every geometry read. A read after a write invalidates the caches on the changed path, and a per-read recompute walks them every time.

**Why**: The emulated layout keeps each box's overflow extent until a layout moves something under it. A geometry read with nothing changed answers from the kept tree in O(1). After a write, the changed path's extents are invalid until something asks. If every read asks for the root's scrollable overflow, every read after a write walks the root's changed children - the body's 3,000 cards in the perf pages - even though only one box moved.

**What Happened**: Lane lazy635 made the viewport scroll and clamped the scroll to the scrolling area. The clamp lived in readFrame, which every layoutBox, clientRects and hitTest read calls, so it ran on each read and computed fragments.metrics(root). The tests and the A/B were green, because the behaviour was right. The Linux instruction pair showed the cost: ten layout and geometry-read rows over the bar, up to 1.523 (style.geometry-read-text-3000), with layout.thrash-1000 at 1.308 and layout.read-1000 at 1.240. Those are the write-then-read pages.

**Fix**:
1. Clamp at most once per layout pass: a per-document epoch that ensure() advances, and the epoch of the last clamp.
2. Skip the clamp entirely where it cannot change anything: a scroll at the origin.
3. Make per-read checks O(1) compares on data kept at the pass's start (the pass document's key) rather than lookups.
4. A guard test that the clamp still happens when it must: a scrolled page that shrinks is clamped at the next read that lays it out.

**Takeaway**: **Ask of every new line on a geometry read path: is this O(1) after a write? Layout-wide state belongs to the layout pass, kept until the next one, not to each read. The perf suite's write-then-read rows are the test.**
