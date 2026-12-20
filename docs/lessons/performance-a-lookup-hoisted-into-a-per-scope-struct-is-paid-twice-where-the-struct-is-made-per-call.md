# Performance: A lookup hoisted into a per-scope struct is paid twice where the struct is made per call

**Date**: 2026-12-20
**Lesson**: When you move a lookup into a struct that a scope prepares once, so that its many uses read a pointer, take out the lookup the struct's own constructor already made. Code outside the scope builds that struct on every call, and there the new field is one more lookup, not one fewer.

**Why**: `dom.style.engine`'s `Prepared` is built once per TreeStyleReader scope for a walk's reads. Every style read outside a walk builds it too: getComputedStyle, focus(), and anything that asks whether an element is rendered. Its constructor (`prepare`) already found the realm's animation registry, inside `readGeneration`, for the key's serial epoch.

**What Happened**: Lane itext669 (GitHub #669) added `Prepared.registry` so that a walk's pointer reads stopped finding the registry twice per element; the innerText form row fell from 262.8k to 226.7k instructions. But `prepare` filled the new field with a second `registry.of(realm)` beside `readGeneration`'s own lookup. The lane's Linux cost job then read style.focus-loop at 1.033 instructions, over the 1.03 bar, in both reads: a loop of `focus()` prepares on every read. The fix finds the registry once in `prepare` and takes the key's epoch from it (`effect_stack.beginStyleReadOn`), as the walk's reads already did.

**Fix**:
1. Before adding a field to a prepared-once struct, find every constructor call site and every lookup the constructor already makes.
2. Compute the field from the lookup that exists, or replace that lookup with the field.
3. Run the cost pair's rows for code that builds the struct per call (getComputedStyle, focus, rendered checks), not only the walk you made faster.

**Takeaway**: **Hoisting a lookup into a per-scope struct saves only inside the scope: where the struct is built per call, reuse the constructor's own lookup or you pay it twice.**
