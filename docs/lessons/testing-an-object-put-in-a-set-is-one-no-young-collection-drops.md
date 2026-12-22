# Testing: An object put in a Set is one no young collection drops

**Date**: 2026-12-22
**Lesson**: A test helper that finds duplicates with `new Set()` or keeps objects in a WeakMap changes them for V8: each gets an identity hash, and a wrapper with one is no longer dropped by a young collection, however unreachable it is.

**Why**: V8 drops a wrapper held by a droppable traced reference only while it is an "unmodified API object": still on its constructor's initial map, with no elements and no identity hash (15.7.112.43 src/objects/js-objects.cc, JSObject::IsUnmodifiedApiObject). A Set, a Map key and a WeakMap key all ask for the hash. The object then waits for a full collection.

**What Happened**: Lane node650 (GitHub #650) wrote a test that reads 100 list items, runs young collections, reads them again and expects 100 new wrappers. It counted 0. The code was right: the helper that compared the items put each of them in a Set to see that no object came twice, so the young collections kept every one. `list.indexOf(o) !== i` asks the same and changes nothing; the count was 100.

**Fix**: In a test about wrappers that come and go, compare objects with `===`, `indexOf` and arrays. To count what a collection took, read the node's slot (`engine.hasWrapper`) or an adapter counter, never a collection keyed by the object.

**Takeaway**: **A helper that hashes an object is a change to the object. A test of what a young collection takes must leave its objects as a page that only looked at them would.**
