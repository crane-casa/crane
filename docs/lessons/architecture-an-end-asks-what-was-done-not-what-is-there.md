# Architecture: An object's end asks what was done, not what is there

**Date**: 2026-12-24
**Lesson**: "The engine has gone" and "there never was an engine" are two answers, and `hasEngine()` gives the same `false` for both. An end that decides by it who frees a child frees it twice in the first case.

**Why**: Who ends a child is settled when the child is made. With an engine its owner draws an edge to it, the child gets a wrapper, and the wrapper's record ends it. Without one (a DOM unit test's context) nothing else knows it, and the owner frees it. By the owner's end the engine may have gone: the collector takes the realm of a frame that nothing reaches as a whole, and the realm's end then ends every record it left, in the order of the wrapper cache's pool - a child before its owner, or after it.

**What Happened**: `DataTransfer` made its two lists in its constructor and kept a flag, `traced`, beside them. To make `new DataTransfer()` cheaper the lists were made when script first asked for them, and the flag went, "because the realm can say it": `if (instance.ctx.hasEngine()) forgetTracedChild(...) else Instance.deinit(list)`. In a frame that the collector had taken, that freed lists whose own records had freed them a moment before. No test of the change saw it: the engine-free tests take the second way, rightly, the others the first; a realm that has lost its engine is the third case, and which record comes first depends on what else the page had made. A test of the DevTools client met it hours later, when another change had moved the records.

Every other owner in the tree had it right, by a flag of its own (`DataTransferItemList`, `ElementInternals`, an input's files, `AbortController`) or `same_object.KeptChild`. Four more ends asked `hasEngine()` only to spare a call that does nothing there anyway.

**Fix**: The flag is back, written where the edge is drawn (`keepList`). `ContextData.everHadEngine` tells the two answers apart for an end that really means the context. `zig build lint-impls` refuses `hasEngine()` in a `deinit` or `deinitOwn`. The test takes a realm by a collection and ends it, with the lists' records on either side of their owner's (tests/v8/node650_collected_realm_ends_test.zig).

**Takeaway**: **A flag that says what was done is not a copy of what can be asked later. Before you drop one, name every state the question can be asked in - and for an end that is always three: an engine, none any more, and none ever.**
