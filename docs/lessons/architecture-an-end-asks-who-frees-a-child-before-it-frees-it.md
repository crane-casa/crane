# Architecture: An object's end asks who frees a child before it frees it

**Date**: 2026-12-23
**Lesson**: When one collection finds an object and its child dead, each has a finalizer of its own, and either may run first; the object's end frees the child only when `instance_lifecycle.isStillOffered(child, generation)` says that nobody else will.

**Why**: A child kept by a traced edge is freed by its own wrapper's finalizer. `Instance.releaseIfUnwrapped` reads "no wrapper in the cache" as "nobody owns it", and that is also true between the collection that took the wrapper and the finalizer that owes the teardown.

**What Happened**: ElementInternals keeps a copy of the FormData given to setFormValue(). Its `deinit` called `releaseIfUnwrapped` on the copy, for the one case in which the copy was never wrapped. For two weeks the copy's finalizer happened to run first. Batch 15 changed how wrappers are made and which handles are reused, and with it the order: 13 of 960 runs of one web platform test stopped in the checked build ("a FormData freed natively after the collector took its wrapper, with its teardown owed"), and none of 1,280 runs of main did. The whole comparison met it once in 17,737 files.

The first repair asked `liveChild`, the helper that the internals' other children are read through. It asks for the generation and for `cleanup_complete`, not for a wrapper that the collector took, so it changed nothing. The test written for the red said so in four minutes, before the shared runs that would have taken forty.

**Fix**:
1. In a `deinit`, before `releaseIfUnwrapped` or `Instance.deinit` of a child: `if (instance_lifecycle.isStillOffered(child, generation))`.
2. The test drops many of both in one collection, so that both orders come up (tests/html/internals_form_data_end_test.zig: 800 elements).
3. Read what a helper asks before it stands in for a question, and run the red's own test at the repair before anything that is shared.

**Takeaway**: **The order in which the dead end is the collector's. An end that frees a child must be right whichever of the two comes first, and a test for it needs hundreds of pairs, not one.**
