# Architecture: An iterating callback may hand out one handle for all

**Date**: 2026-12-22
**Lesson**: `v8::Array::Iterate` gives its callback a `Local` that is one handle, written anew for each element. Kept past the callback, every copy of it reads the last element.

**Why**: A `Local` is the address of a slot. Copying it copies the address, not what the slot holds, and V8's fast path reuses one slot for a whole array. Its header says so in one sentence ("The `Local<Value> element` must not "escape", i.e. must not be assigned to any other `Local`"), and nothing checks it: the code compiles, and each value is a valid object, only the wrong one.

**What Happened**: A new reader of WebIDL dictionaries took the values script-side code had gathered into an Array by `Iterate`, and kept the Locals in a C++ array. Every member then had the value of the last one. In a type with one member set it looked right. The adapter's own dictionary tests found it within one run, because in a Debug build the new path is taken from the second read on instead of the sixty-fifth.

**Fix**: Make a handle of its own for each value that outlives the callback: `Local<Value>::New(isolate, value)`. It allocates nothing on V8's heap, which the callback must not do.

**Takeaway**: **Before a callback's handle is kept, read who owns its slot. And give a path that production takes after N calls a Debug build's N of one, so that the existing tests run it.**
