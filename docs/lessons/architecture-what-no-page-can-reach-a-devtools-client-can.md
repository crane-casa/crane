# Architecture: What no page can reach, a DevTools client can

**Date**: 2026-12-24
**Lesson**: An engine object that script cannot get at is still handed out by the inspector, so its functions check their receiver and its memory lives as long as the object, not as long as the one script knows.

**Why**: "Only our own Proxy has the handler" is true of every page. `Runtime.getProperties` lists a Proxy's `[[Handler]]` and `[[Target]]`, a function's `[[Scopes]]` and a promise's result, each as a remote object that a client can call functions on, and that keeps the object alive.

**What Happened**: An observable array (`adoptedStyleSheets`) is a Proxy whose handler has eight native traps. The adapter's state for it was freed when the Proxy was collected, and the traps read it from the handler. A client that still showed the handler could call `get` after that, on freed memory. Moving the state from a private property into a field of the handler (GitHub #678) made the second half of it plain: a field read asks nothing of its object, so a trap called on something else would have read whatever stood there.

**Fix**: The traps are functions of a template with a signature (`v8::Signature`), so that V8 throws for any receiver that the template did not make, and the state's weak handle is on the handler: it goes when nothing has the handler any more. tests/v8/bst598_assign_observable_array_test.zig calls every trap on ten other objects, and one trap after the array has been collected.

**Takeaway**: **Tie native memory to the object that native code is called on. A signature costs one comparison and makes "only we call this" true.**
