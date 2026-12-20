# Architecture: A read that answers "nothing" when it runs out of memory must say so, or a cache keeps the gap

**Date**: 2026-12-19
**Lesson**: When a pull read swallows an out-of-memory error and answers as if the node had nothing ("no style", empty text, no pseudo-elements), the cache built from it must learn that the read failed. Otherwise the cache records the gap as the answer, keyed on an input revision that never moves, and serves it until something unrelated changes.

**Why**: The layout source's reads are C-ABI callbacks that return a value, not an error: `style()` returns `bool`, `text()` a string, `children()` a count. Each one caught `error.OutOfMemory` and returned the "nothing" answer. The kit treats "no style" as "no box" and keeps the pass's tree, with its revision, as the document's layout. Memory coming back does not move the revision, so every later read answered with the boxes missing. The Debug verification of an incremental pass made the same mistake visible: its own whole layout lost the root's box to a failed style read, and the comparison with the incremental tree panicked.

**What Happened**: Lane lazy635 made a child navigable's viewport its iframe's box. As built, the resize step then read the parent's layout on every rendering update, so two out-of-memory sweeps laid documents out while allocations failed. nav2_failed_navigation_active_document_test panicked in the kit's check(). iframe_policy_container_oom_test counted a layout cache rebuilt within a round. The same read under memory pressure also answered the iframe's default size, which fired a resize event for a viewport that never changed. The integrator ruled [lazy635-20]: make layout safe under out of memory.

**Fix**:
1. Protocol 6.9 gained an optional `LayoutSource.passRanOutOfMemory(document)`.
2. Every swallowing read in src/dom/layout_source.zig marks the innermost open pass (`noteOutOfMemory`). The style engine's swallowing helper got a fallible twin (`generatedPseudosForLayoutChecked`), which shares its body through `failed: ?*bool`.
3. The kit's `ensure` asks before the pass ends and returns `failed(doc)` for a pass that ran out: no boxes, revision null, laid out again at the next read. `check()` skips its comparison when its own whole layout ran out.
4. A consumer that must not read a failed read as "no box" asks the tri-state `html.layout_reads.readLayoutBox` (box / none / unknown). The resize steps keep what they saw on `.unknown`.
5. Tests: a kit unit test whose source fails one style read (src/platform/kit/html_layout/lazy635_oom_pass_test.zig). A rendering-update sweep asserts that no round fires a resize (tests/html/lazy635_child_resize_test.zig).

**Takeaway**: **A read that turns an error into an empty answer must also report that it failed, to whatever caches the answer. A failure that looks like a legitimate "nothing" is otherwise kept as the truth.**
