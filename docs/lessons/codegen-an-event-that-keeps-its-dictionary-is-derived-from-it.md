# Codegen: An event that keeps its dictionary's members is derived from the dictionary

**Date**: 2026-12-22
**Lesson**: Seventy event constructors did nothing, because each was a stub to be written by hand; one type made at compile time from the generated dictionary struct now writes them all.

**Why**: Codegen writes an impl once, as a stub, and nothing says that a stub is still one. A constructor's stub is worse than a getter's: a getter that returns `error.NotImplemented` hides its member, but `call_constructor` returns nothing, so the constructor was exposed and its object was made - an event with no type, whose dispatch threw.

**What Happened**: `new SnapEvent('x', { snapTargetBlock: p })` made an event with type "" and null targets (GitHub #808). The issue named seventeen such constructors; a test that makes one event of every interface on the global found 24 with a type alone and 31 more that want a dictionary.

**Fix**:

- `dom.dictionary_event.DictionaryEvent(XEvent, dictionaries.XEventInit)` is the impl's `InternalState`: it takes the storage, the construction, the reads, the teardown and the collector's trace of each member from the struct's fields and defaults. A member type it has no rule for does not compile.
- The impl keeps one line per constructor and getter, so the binding map stays the impl's own functions.
- An event whose attributes are made from its members (DeviceMotionEvent) gives it a struct of its own, with the members its attributes return.
- `tests/html/bugs808_event_constructors_test.zig` makes every event interface that the global exposes and fails, by name, for one it does not know.

**Takeaway**: **When many impls repeat what a generated struct already says, derive them from it at compile time - and test the class by asking the global for every member of it, not by listing the ones you know.**
