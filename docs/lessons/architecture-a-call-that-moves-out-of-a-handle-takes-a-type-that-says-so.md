# Architecture: A call that moves out of a handle takes a type that says it may

**Date**: 2026-12-22
**Lesson**: An FFI function that takes the object out of the handle it is given must ask for a type only a movable handle has. Given the plain `*Value`, it compiles for a handle that was only lent, and the mistake is a crash in another place.

**Why**: A `*Value` in the V8 adapter is a `Global<Value>*` to C++. Lane bind621 made a callback argument one that has no Global: it is read where the call's frame keeps it, and its address is passed on for the length of the call. Every call that reads it is right. A call that moves from it takes the frame's own slot for a handle of V8's, and letting go of it later releases a handle V8 never made.

**What Happened**: One lane taught `queueMicrotask()` to keep its function in the microtask's own record, by moving the binding's Global there. Another, at the same time, stopped making that Global. Each was right on its own tree, the merge was clean and it compiled. On the joined tree every `queueMicrotask()` of a script function ended in "Check failed: node->IsInUse()", three frames below the microtask's run: 60 tests in two directories. The second lane had a type for exactly this (`CallbackGlobal`, made only by `interface.callbackGlobal`, which `v8_Global_TakeOver` asks for), but the new call was written before it existed and took a `*Value`.

**Fix**:
1. The call makes the record's own hold: it reads the argument, whoever's handle it is. A move saves one handle, and only where the binding made one to be moved from.
2. Where a move is worth it, the parameter's type is the movable one, which one function makes after asking who owns the handle.
3. After a merge that joins two lanes in one file of the adapter, run the test directories of both before the consoles are built. The compiler has nothing to say about who owns a handle.

**Takeaway**: **Borrowed or movable is part of a handle's type. If the signature cannot tell the two apart, neither can the merge.**
