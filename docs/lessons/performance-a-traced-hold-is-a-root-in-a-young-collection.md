# Performance: A traced hold is a root in a young collection

**Date**: 2026-12-24
**Lesson**: What a platform object holds of script's by an `engine.TracedHold` lives through the next young collection, with all that it reaches, even where the object is dropped in it. Kept in a place of the object's own wrapper (`traced_fields`, `engine.keepValueInPlace`) it goes with the wrapper.

**Why**: V8's scavenger does not walk the C++ heap. A `TracedReference` to a young object is a root for it, unless the reference is droppable and the embedder says that nothing needs it, which is asked of the wrappers alone. An internal field is a part of the JavaScript object: the scavenger follows it from the wrapper, if anything reaches that. (Blink's `TraceWrapperV8Reference` is a `TracedReference` too.)

**What Happened**: `controller.abort()` took 9,900 instructions of a controller whose signal nobody had read, and 11,100 where the page had: the signal held its reason, and each reason, an exception with its stack, was copied by one young collection and died in the next. The instructions were a tenth of it; the cycles were 3,500 and 11,300, for memory that was cold by then. The survivors show in a profile as `Scavenger::ScavengeObject` in a loop that keeps nothing.

**Fix**: a signal's wrapper has a place for the reason (GitHub #928), and a controller that was aborted before its signal was made hands its own over.

**Takeaway**: **A loop that keeps nothing and has survivors has a root. Look for a traced hold before anything else, and give a value that is asked of an object by script a place in its wrapper.**
