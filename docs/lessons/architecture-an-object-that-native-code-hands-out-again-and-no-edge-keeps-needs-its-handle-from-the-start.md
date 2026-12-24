# Architecture: An object that native code hands out again, and that no edge keeps, needs its handle from the start

**Date**: 2026-12-24
**Lesson**: Taking the edges away between objects that a model can name is a gain, and it moves two duties to whoever names them: that what a page puts on such an object is there at the next look, and that an object whose wrapper is gone is not handed out again. A test that forces full collections sees neither.

**Why**: A wrapper nobody reaches goes in a young collection. That is right only for one that script cannot tell from a new one. V8 asks that question itself (`JSObject::IsUnmodifiedApiObject`: the map it was born with, no elements, no identity hash), but only of a wrapper that has a droppable traced reference. A weak handle is not asked, and a young object of Crane's has no handle at all (src/runtime/engines/v8/young_objects.zig): both go with whatever is on them. For an object that only its own page's variables lead to nobody can tell. For one that native code hands out again, `sheet.cssRules[0]`, the next look finds an object without what was put on it.

The second duty has the same cause. Between the collection that takes a wrapper and the finalizer that ends its object, the model still names the object. Handing it out would give it a second wrapper, and the finalizer would then end it under the page.

**What Happened**: The objects of a style sheet - its own, one for each rule, one for each rule's declarations - kept each other by private properties: 17,000 instructions for a rule that a script looked at, and none of them went before the sheet did. They were made to live by a walk of the model instead, with no edge between them (dom/style/objects.zig `traceSheet`). The walk runs in a full collection alone. In the first whole test run a walk at random stopped at "a CSSStyleSheet was wrapped again after the collector took its wrapper", and reading why showed the other half too: a mark that a page had put on a rule would have been lost whenever a young collection came between two looks. The tests of the change before had forced full collections only, where the walk keeps everything.

**Fix**:
- One engine operation gives such an object its wrapper at once, held by the reference that V8 asks about and that a walk can trace (`engine.wrapForWalk`). It costs what a new object is spared otherwise, and no more than the edges did.
- The model's name for the object is read through one function that asks whether the collector took the wrapper (`objects.offered`; `instance_lifecycle.isWrapperCollected`), and makes another object then.
- The test runs young collections between the looks, by the engine's own allocation, beside the full ones, and counts both: what has something on it stays, what has nothing on it goes, and an object whose end is still to come is not seen again (tests/v8/bind621_wrap_for_walk_test.zig, tests/html/bind621_rule_objects_test.zig).

**Takeaway**: **Before you replace an edge by a walk, name who answers in a young collection, which walks nothing. Let the engine hold the object by the one kind of handle that it asks "can script tell?", and test with young collections between the looks, not with full ones.**
