# Performance: A shortcut behind a question needs a test that it is taken

**Date**: 2026-12-23
**Lesson**: A fast path that asks "may I?" and falls back to the slow one is silent when the answer is always no. Every test of what the page sees passes, and only a count says that nothing changed. Write a test that counts how often the path was taken, for each kind of input it is for, before you count instructions.

**Why**: The safe default of such a question is no, and that is right. But the no can come from a part of the question that nobody had in mind: a rule about a type, asked when Crane is compiled, that answers for the whole type at once.

**What Happened**: Lane ins653 (GitHub #653, #758) freed a dropped component - a shadow host, what is in it and its shadow tree - in one go. The code was written and reviewed, and it compiled. dom.plain_teardown composes a type's answer from its levels, and refuses a type with more than one object that a [SameObject] attribute keeps: no type had two when that was written. A shadow root has two, its `children` and its `styleSheets`. So `ShadowRoot.vtable.plain_teardown` was null and no component ever went that way. The suite's row had become a fifth cheaper by other changes in the same build, which would have hidden it. A test that dropped a hundred components of each of thirteen shapes and read the queue's books said "0 freed at once and 100 queued" for every one of them.

When the question was repaired the Debug audit of every such free stopped 26 tests at once: a shadow root whose tree was empty already kept the memory of its ID maps. That was a real leak in the new path, and it had been just as silent while the path was not taken.

**Fix**:
1. Give the path a count that a test can read (the queue's `Books`, dom.work_counts, the binding's `direct_writes`), and assert it for each shape the path is for, and that it is zero for each shape it must refuse.
2. Where the answer is a type's, pin the list of types that say yes and of those that say no (tests/dom/parse2_plain_teardown_test.zig), and move a type between the two lists in the commit that means to.
3. Let a Debug build do the slow way beside the fast one and compare. It can only do so once the path is taken: so first the count, then trust the audit.

**Takeaway**: **Count that the shortcut is taken before you measure what it saves: a question that always answers no passes every other test.**
