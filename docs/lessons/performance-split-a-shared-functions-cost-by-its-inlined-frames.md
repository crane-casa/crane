# Performance: Split a shared function's cost by its inlined frames

**Date**: 2026-12-20
**Lesson**: A per-function branch-stack profile cannot see a step the compiler inlined into a shared function, so attribute each straight-line range to its innermost inlined frame with `addr2line -i` on the unstripped release binary, and price every step that way before predicting what removing it saves.

**Why**: The binding's per-call steps are small inline functions: dom_algorithm's bracket, the exception text's reset, the call roots' frame and the deferred-teardown depth. They are inlined into the shared callback (binding_plumbing.attributeGetter, leanAttributeGetter), so a per-function profile, flat or by branch stacks, shows one 200-instruction line for the callback and nothing for each step. The release crane keeps its DWARF (`strip = false`). Every address of a branch-stack range therefore maps, through the line table, to the chain of functions inlined there.

**What Happened**: Lane lean1 (GitHub #621) measured a simple getter's stages before designing a lean binding path.
- Per function, `el.nodeType` at 515 instructions showed `attributeGetter` 205, `ThisNodeSlot` 47, `nodeAnchorOf` 38 and the builtin 42.
- `tmp/lean1/lbr_inline.py` walks each range in 4-byte steps and symbolizes the hot addresses with `addr2line -f -i -a`. It split `attributeGetter`'s 205 into the bracket (about 55: `beginBindingCall` 12, `getTemplateStorage` plus its `v8_Isolate_GetData` call 14, `CallRoots` and `DeferredTeardown` enter and leave), the poison checks (12), `ErrorRealm` (5), and the descriptor's branches and the frame's prologue.
- From that split the design projected about 200 for a lean `nodeType`: one fused adapter call of "about 25" and a bracket of "about 15". The two-point count at the lean tip read 388.
- The same attribution of the lean tip found the cause. The bracket was still about 65: its `leave` alone is 30, with saturating decrements, two null checks and the owed-work test. The fused C++ receiver was about 120 until trimmed to about 70: `Isolate::GetData`, the `CppHeapPointer` table read, out-of-line `IsApiWrapper` and `IsObject`, a Debug-only anchor guard left on in release, and the C sanitizer's checks in a ReleaseSafe build. The prediction had priced these by their names, as gebn1's lesson warns.

**Fix**:
1. Record with `perf record -e instructions:u -c 400009 -j any,u`, and check that samples x period matches `perf stat` within a few percent.
2. Attribute each range to the function holding both ends (lbr.py), and the hot addresses to their innermost inlined frame and its caller (`lbr_inline.py`, `addr2line -e crane -f -i -a`, about 10,000 addresses in one call).
3. Group the frames into the stages the design talks about (`tmp/lean1/stages.py`), and price each kept step from the profile of a build that already runs it, never from its source.
4. Re-profile the fix the same way before calling the projection met or missed.

**Takeaway**: **An inlined step is invisible per function: split the shared function by inlined frame (`addr2line -i` on branch-stack ranges), and price every step the new path keeps from that profile - a "few counters" bracket was 65 instructions, and a "one fused call" receiver 70, in a ReleaseSafe build.**
