# Testing: V8 makes global handles of its own when a function gets hot

**Date**: 2026-12-22
**Lesson**: V8 keeps its queue of functions to compile with its baseline compiler behind one global handle, made with the first function an isolate calls often. A test that counts handles sees it as one the page kept.

**Why**: `Isolate::GetHeapStatistics` counts every handle of the isolate, V8's own too. `BaselineBatchCompiler::EnsureQueueCapacity` (src/baseline/baseline-batch-compiler.cc) makes one when a function first has run long enough to be compiled, and an isolate keeps it for its life. A test whose scripts are each run once never calls a function often, so no such test had met it.

**What Happened**: The adapter began to read the members of an options object by a small JavaScript function of its own, once a dictionary type is read often. The test that a realm's end gives back every handle its streams kept then failed by one handle, "kept while it lived; left after its end". It looked like a leak of the new code, whose handles are all Eternal, or of a wrapper's record. A diagnosis test that read the handle bytes after each step showed the truth in one run: one handle, once, between the fifth and the twenty-fifth call, whatever the script, and never again.

**Fix**: Give the isolate what it keeps for its life before the first reading: make one function hot in the test's warm-up (`((f) => { for (...) f(...) })(...)`), beside the templates and caches the warm-up makes already.

**Takeaway**: **A count that moves by one, once, is not a leak: read it after every step, and name who makes the one before you look for who keeps it.**
