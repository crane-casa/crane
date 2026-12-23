# Architecture: A wrapper held by a weak handle is kept by no trace

**Date**: 2026-12-22
**Lesson**: Tracing an object's wrapper from a stack root or a holder keeps it only when its record holds it by a traced reference. An Event's record holds a weak handle, so the same call does nothing for it, and says nothing.

**Why**: V8 drops a traced reference's wrapper in a young collection only while the wrapper is an unmodified API object. One that is born changed, because its interface has an own property (`Event`'s `isTrusted`), is held by a weak `v8::Global` instead, which every collection processes (`wrapper_cache.heldByWeakHandle`). `WrapperCache.traceWorldEntry` returns before it traces such a record: script alone keeps it.

**What Happened**: The design for handing a dispatch's event to each listener as the wrapper it has put the event beside the path in the dispatch's stack root (`dom.event_dispatch.ActiveDispatch`), as round 4 had done for the path's nodes. It was approved. Reading the record's kinds before writing the code showed that the trace would have been a no-op, and that no trace runs in a young collection at all, which takes a weak handle's wrapper too. Tests with a full collection between listeners would have passed for a script's dispatch all the same, because something else keeps the event there.

**Fix**: That something is the keeper: `dispatchEvent(ev)` passes the wrapper, and V8 keeps a call's arguments in the calling frame until the call returns. The dispatch says so (`ActiveDispatch.event_kept`) and holds nothing. An event the user agent fires has no such frame and keeps a strong handle of its own.

**Takeaway**: **Before a root "names" an object, read how its record holds the wrapper: traced, weak or boxed. Then test each keeper with nothing else holding the object, in a full and in a young collection.**
