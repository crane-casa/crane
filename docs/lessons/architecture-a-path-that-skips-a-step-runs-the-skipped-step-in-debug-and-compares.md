# Architecture: A path that skips a step runs the skipped step in Debug and compares

**Date**: 2026-12-22
**Lesson**: When a fast path is allowed because "nothing here needs the slow one", make every Debug run of it do the slow one as well and panic on any difference.

**Why**: The proof that a step may be skipped is a list of facts, and a list is only as good as its author's memory of who relies on the step. A test suite proves the cases somebody thought of. An audit inside the fast path turns every test in the repository into a test of the proof.

**What Happened**: A dropped tree's nodes were each torn down through their whole destruction chain, about 1,900 instructions a node, though most had nothing to destroy (GitHub #680). The plain path (`src/dom/plain_teardown.zig`) frees a node whose own words say that nothing was ever added to it. In Debug `audit` runs the real chain on the same node and compares what is left: counts, the DOM memory figure, the bridge's live nodes, the node's own storage. The first whole-suite run failed 13 `tests/html` files that nobody had connected with the change. Twelve hypotheses would have fitted; the audit's message named the one figure that differed, and the cause was an old bug in main (GitHub #776): a template's contents were counted twice as garbage. Reading its neighbours found a leak beside it (GitHub #779).

**Fix**:
1. The skip is an allowlist: a type or a node takes the short path only when every fact is established; anything unknown takes the full one.
2. The facts are read from the object's own words, in one function that returns WHICH of them refuse (`refusedBy`), so a test can ask for each by name.
3. In Debug the short path runs the long one too and panics with the difference, the numbers in the panic message itself (a test launcher cuts a child's stderr).
4. For each fact, take it out of the check and see a test fail.

**Takeaway**: **Audit a skipped step where it is skipped. The suite then tests the proof, and what it finds first is likely to be a bug that was there before.**
