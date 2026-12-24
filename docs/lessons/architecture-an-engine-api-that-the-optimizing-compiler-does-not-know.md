# Architecture: An Engine's API Can Be One That Its Optimizing Compiler Does Not Know

**Date**: 2026-12-23
**Lesson**: Before building on a rarely used option of V8's API, follow it through the interpreter, the inline caches and the optimizing compiler of the pinned version, not only through api.cc and the header.

**Why**: The header promises what the API's own files do. A page's code also runs through Maglev and Turbofan, which have their own list of the kinds of object there are, and an option that Chrome does not use is met there by nobody.

**What Happened**: `FunctionTemplate::New` takes an `instance_type`, a number an embedder may give its objects so that their map says which they are: just what an object with no state needed to be told by (#1013). api.cc and the heap know the whole range (`kFirstEmbedderJSApiObjectType` to `kLastEmbedderJSApiObjectType`). `src/compiler/turbofan-types.cc` `BitsetType::Lub` has a case for `JS_API_OBJECT_TYPE` alone and ends in `UNREACHABLE()`: the first hot function with such an object in it would have ended the process, on a page nobody has yet written a test of. It was found by searching the pinned source for the type's name before the first compile, when the module was already written for it.

**Fix**: Search the pinned V8 source for the enum or the flag that the option ends in, in `src/compiler`, `src/maglev`, `src/ic` and `src/builtins`, and read each switch over it. Here an internal field says it instead, which every tier treats as any embedder field.

**Takeaway**: **An API option is supported by the tiers that handle its value, not by the header that offers it: look for the switch that has no case for it.**
