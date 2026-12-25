# Architecture: What no page can reach, a DevTools client can

**Date**: 2026-12-24
**Lesson**: An engine object that script cannot get at is still handed out by the inspector, so its functions check their receiver and its memory lives as long as the object, not as long as the one script knows.

**Why**: "Only our own Proxy has the handler" is true of every page. `Runtime.getProperties` lists a Proxy's `[[Handler]]` and `[[Target]]`, a function's `[[Scopes]]` and a promise's result, each as a remote object that a client can call functions on, and that keeps the object alive.

**What Happened**: An observable array (`adoptedStyleSheets`) is a Proxy whose handler has eight native traps. The adapter's state for it was freed when the Proxy was collected, and the traps read it from the handler. A client that still showed the handler could call `get` after that, on freed memory. Moving the state from a private property into a field of the handler (GitHub #678) made the second half of it plain: a field read asks nothing of its object, so a trap called on something else would have read whatever stood there.

**Fix**: The traps are functions of a template with a signature (`v8::Signature`), so that V8 throws for any receiver that the template did not make, and the state's weak handle is on the handler: it goes when nothing has the handler any more. tests/v8/bst598_assign_observable_array_test.zig calls every trap on ten other objects, and one trap after the array has been collected.

**Status (2026-12-24, GitHub #678)**: A signature costs more than one comparison. V8 finds the template that an object was made from through each map that the object had before the one it has, and a handler had ten, one for each trap that it was given: 111 instructions of every call that comes through V8's runtime. The traps have no signature any more and ask the question themselves (observable_array.zig `stateOfTrap`). The handler has a number in a field, the agent's list has the state of that number, and the state has a handle of its handler, which must be the object that the trap was called on. A handful of loads says so, and no other object passes, whatever is in its fields. The test that calls every trap on ten other objects is the same.

**Takeaway**: **Tie native memory to the object that native code is called on, and have that memory name the object back: then whoever is called on something else finds out with one comparison.**
