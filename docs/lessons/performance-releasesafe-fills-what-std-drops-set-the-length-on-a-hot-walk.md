# Performance: In ReleaseSafe, dropping list items through std writes them as 0xaa - set the length on a hot walk

**Date**: 2026-12-19
**Lesson**: std's `ArrayList.shrinkRetainingCapacity` and `pop` write `undefined` into the items they drop, and ReleaseSafe makes that a 0xaa memset of every dropped byte. A tree walk drops list entries at every step up the tree, so that fill becomes a per-node cost. On a hot path, set `items.len` directly, and keep the bound check as an `invariant.assert`.

**Why**: Crane ships ReleaseSafe. There, `= undefined` is a fill, not a no-op: std's `shrinkRetainingCapacity` does `@memset(self.items[new_len..], undefined)` and `pop` does `self.items[len - 1] = undefined` after copying the item out. A has1 lesson recorded the same fill in std's alloc and free; this one is in the list operations that don't allocate.

**What Happened**: Lane style2 (GitHub #655) gave innerText's style reads a pointer path through the walk's TreeStyleReader, whose lineage list is cut back to the read element's parent before each read. A two-point branch-stack split of form.innerText at the tip put `ReaderHit.commit` at 47 k of the operation's 396 k, with `fastMemset` beside it. Disassembly showed commit was a call to `fastMemset` with 0xaa over the dropped 56-byte entries, then the append. The collector paid the same for every finished frame (about 180 bytes) through `pop`, after copying the frame out.
- Setting the length directly took commit to 29 k, and form.innerText fell from 396 k to 365 k (linux-2 two-point, 3746fda54).
- The Z2 ruling allows `@setRuntimeSafety(false)` only on buffer declarations. This is neither: it is Crane-side code that does not call the filling function, and `shrinkRetainingCapacity`'s own bound check is kept as `invariant.assert`.

**Fix**:
1. Profile a warm call with branch stacks. If `fastMemset` shows on a path that allocates nothing, disassemble the callers that drop list items.
2. Replace `list.shrinkRetainingCapacity(n)` with `invariant.assert(n <= list.items.len, @src()); list.items.len = n;`, and a `pop` whose value is unused with `list.items.len -= 1` (ReleaseSafe still traps the underflow).
3. Read the dropped item in place before dropping it, instead of copying it out.

**Takeaway**: **ReleaseSafe turns every `undefined` std writes into a memset: on a hot walk, drop list items by setting the length (bound check kept), never through shrinkRetainingCapacity or an unused pop.**
