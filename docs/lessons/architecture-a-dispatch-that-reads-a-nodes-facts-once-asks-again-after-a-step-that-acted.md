# Architecture: a dispatch that reads a node's facts once asks again after a step that acted

**Date**: 2026-12-21
**Lesson**: When a dispatch reads what it filters on once per node and then runs several steps, any step can change what was read. Let every step return whether it acted, read the fact again only after one that did, and make a Debug build fail a step that changed the fact and said it did nothing.

**Why**: Reading the facts before every step costs what the filter saves; reading them once skips a later step that the change made due. The steps that act are rare, so asking again after those alone is exact and free on the common path - but only while "I acted" is true, which nothing in the type system checks.

**What Happened**: Lane ins653 D14 (GitHub #653, #675). The generic insertion steps that read an element's attributes (autofocus, style resources, internal resource links) moved behind one test, "the element has a content attribute" (dom.node_steps `Filter.attributes`; one load, element_data.mayHaveAttributes). A step that gave a bare element its first attribute during the insertion would have hidden the element from every step after it.

**Fix**:
1. Every step already returned whether it acted, for the audit of the steps the dispatch skips (`[ruling ins653-2]`). `runInsertion` now reads the attributes again after a step that returned true on an element that had none, and adds the steps this lets through, in registration order (`askAgain`).
2. A Debug build compares the fact before and after each step, and fails one that changed it and returned false (`insertionStep`).
3. Put a step behind such a filter only when the fact is NECESSARY for it to act, and write down which attribute that is. Extra conditions (the document's state) do not matter; another source for the same work does. A sheet rule's image for an element with no attribute never came from the insertion step, and a test holds that.
4. Test every route the fact arrives by, not the one the code was written for: 23 ways an attribute reaches an element, each inserted once with the audit on (tests/html/ins653_attribute_filter_test.zig).

**Takeaway**: **A filter's fact is read once and trusted until a step says it acted; make "it acted" the signal to read it again, and let Debug builds catch a step that lies.**
