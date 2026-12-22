# Architecture: V8 keeps the address of a fast call's CFunction, not its words

**Date**: 2026-12-22
**Lesson**: The `v8::CFunction` a FunctionTemplate is made with is read again by V8's compiler threads for as long as the template lives, so it must live as long as the isolate.

**Why**: `FunctionTemplate::New` takes a `const CFunction*`, and every other argument of that shape in V8's API is copied. This one is not: `FunctionTemplate::SetCallHandler` wraps the pointer itself in a Foreign (15.7.112.43 src/api/api.cc), and `FunctionTemplateInfoRef::c_functions_with_signatures` (src/compiler/heap-refs.cc) reads the function's address and its CFunctionInfo through it when it compiles a call, on another thread, long after the template was made. Blink's are constants, so its code never shows the rule.

**What Happened**: The adapter built each member's CFunction in a local variable of the function that made the template. Every test of the members passed. The first loop that V8 optimized read what had been on that stack: a segmentation fault on a compiler thread, in `GetFastApiCallTarget`, with nothing of Crane's in the trace. The tests that heat a loop until V8 compiles it (tests/html/bind621_fast_members_test.zig) were what found it.

**Fix**: The CFunctions are elements of a deque in the isolate's own record (v8_wrapper.cpp, IsolateData::fast_calls), which is freed after `Isolate::Dispose`.

**Takeaway**: **Before a pointer is handed to V8, read in V8's own source whether it copies what is behind it; a value V8's compiler reads belongs to the isolate. And a change that only optimized code reaches needs a test that waits until V8 has optimized.**
