# Architecture: A reference made while the collector marks keeps what is dead for one collection more

**Date**: 2026-12-24
**Lesson**: V8 marks for a full collection long before the pause that ends it, and what gets a new reference in that time is marked whoever holds it. Work that was put off "until the next full collection" has to be done before the marking begins, not in the pause.

**Why**: Marking runs beside the page's script. To stay right while script changes the heap, V8 marks what a new reference leads to: a wrapper's link to its object on the C++ heap (15.7.112.43 src/heap/heap-write-barrier.cc, `MarkingSlowFromCppHeapWrappable`), a new traced reference (src/handles/traced-handles-inl.h, `TracedHandles::Create`). It does not ask whether the holder is alive, because nobody knows that yet. The callback that an embedder gets "when a full collection begins" (`kGCTypeMarkSweepCompact`) comes in the pause, when most of the marking is over.

**What Happened**: A page's new objects got nothing but a record at first, and what held something for script got its anchor in that callback, so that the collection could ask it. For a dead object that was one collection of life more, with all that it led to. A page that loads one frame after the other went from 78 to 107 MB at its peak, by each frame's CustomElementRegistry, and from seven full collections to five, each with more to mark: a third more instructions.

Nothing had leaked, and no test had said a word: every one of them collects with `LowMemoryNotification`, which runs two full collections or more, and the second takes what the first kept. A batch's cost pair said it. The first explanation, a weak handle that a young collection takes for a root, was plausible, and wrong by V8's own source. What found the cause was where and what: a breakpoint on the function that makes an anchor, put in order with the collections, showed 143 of them, then 93, 70, 60 and 55, each time right before the pause; the debugger named their interface.

**Fix**: V8 also says when it is about to mark (`kGCTypeIncrementalMarking`; src/heap/incremental-marking.cc, `StartMarkingMajor`, its first step). What holds something gets its anchor there, and what lives through a young collection at that collection's end (src/runtime/engines/v8/young_objects.zig). The test starts the marking itself, lets the one collection that ends it run, and counts the realms that are left.

**Takeaway**: **A full collection begins when the marking does, not in its pause: a reference that is made in between keeps the dead for one collection more. A test of what a collection takes begins the marking first, and runs one collection, not "until nothing changes".**
