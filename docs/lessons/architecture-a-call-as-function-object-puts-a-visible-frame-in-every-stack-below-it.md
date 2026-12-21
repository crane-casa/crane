# Architecture: A call-as-function object puts a visible frame in every stack below it

**Date**: 2026-12-20
**Lesson**: In V8, an ObjectTemplate instance with a call-as-function handler is the cheapest callable that carries per-instance data. But V8 calls it through the native context's call-as-function delegate. That delegate is a native builtin, which stack traces show, so script run below it sees an extra frame. A v8::Function's API frame stays hidden.

**Why**: Calling a callable that is not a JSFunction goes through `HandleApiCallAsFunctionDelegate`, the function bootstrapper.cc installs as the native context's call_as_function_delegate with SimpleCreateFunction (native). isolate.cc `IsNotHidden` hides API functions (unless --experimental-stack-trace-frames) and shows native builtins. The delegate's frame therefore prints as `at Object.<anonymous> (<anonymous>)`, with getFunction() and getThis() undefined. A promise job runs such a handler in the context that was current when the job was queued, not the callable's (promise-abstract-operations.tq ExtractHandlerContext finds no JSFunction to take the context from).

**What Happened**: Lane str652 (GitHub #652) priced one native promise reaction at 21,900 instructions: two constructible v8::Function::New functions, each with its template, SFI and prototype object. A per-isolate call-as-function ObjectTemplate, one instance per reaction used as both handlers, cut that to about 5,400 in a one-binary on/off prototype. The probe test integrator asked for then failed: a stream's pull, run from a reaction step, saw one frame more in its Error.stack than at main and than in Chrome. The lane shipped one prototype-less function per reaction instead (Function::New with ConstructorBehavior::kThrow, about 11,000), whose [[data]] is a holder object. Getting back to the callable's cost without the frame is a separate batch: pooled functions, re-armed only after their own settlement.

**Fix**:
1. For a native callable that script may run below (promise reactions, callbacks), use a v8::Function from the API (FunctionTemplate or Function::New). Make it with ConstructorBehavior::kThrow, so V8 makes no prototype object for it.
2. Carry per-instance data in its [[data]], as an ObjectTemplate instance with internal fields: no Array, no Externals, and disarming it is a plain field write.
3. Keep a probe test that runs script from the native step and asserts that its stack has no frame other than the script's own.

**Takeaway**: **A call-as-function ObjectTemplate instance is cheap but not invisible: V8 calls it through a native builtin that stack traces show. Use an API function (kThrow, data in a holder) wherever script can run below the call.**
