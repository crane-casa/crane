# Architecture: A weak cache reads an entry gone when the collector takes its wrapper, not when its slot is freed

**Date**: 2026-12-20
**Lesson**: A native cache that holds a platform object weakly and hands it to script must treat the object as gone from the collection that took its wrapper. Waiting until the finalizer frees the slot is too late.

**Why**: In Crane a non-node platform object's wrapper owns it. A collection that finds the wrapper dead only queues the object's teardown, which runs at the agent's next safe point (a binding's exit). Between the two, the object's slot is still its own, with the same generation and no cleanup bit, so a liveness check that reads only the slot (`live_collections.Link.get` before GitHub #687) answers "alive". A cache read in that window hands script the dropped object, and the binding makes a NEW wrapper for it, without the expandos and traced values the old one carried. Blink has no such window: its weak processing clears a WeakMember in the same atomic pause that found the object dead. WebKit has the window too (a JSC Weak reads dead after marking; the list's destructor runs at the wrapper's finalize), but there it is harmless, because a WebKit list keeps all of its state natively.

**What Happened**: `tests/html/qperf1_name_list_test.zig` crashed once in a seeded Debug batch with wedge1's check: "a NodeList was wrapped again after the collector took its wrapper (its teardown owed)". It passed when run alone. Its 400-read loop calls `document.getElementsByName` with changes between the reads, and the engine sometimes collected a dropped list's wrapper just before the next call for the same name. The document's caches (`tree_ordered_map.cachedList` for getElementsBy*, `cachedCollection` for document[name], window[name] and document.all[name]) all read through `Link.get`. A deterministic test found all ten shapes red.

The adapter already knew the moment: wedge1 set `instance_lifecycle.wrapper_collected` in the collector's pause, but only in Debug builds, for its checks.

**Fix**: The V8 adapter sets `wrapper_collected` in every build, inside `WrapperCache.died`'s existing map lookup. `Link.get` reads it in the same stamp load it already made (`instance_lifecycle.isCleanedUpOrCollected`), so the cache drops the entry and makes a new collection. Release behaviour that pages can see is unchanged: a dropped list never kept its expando. A list that script holds keeps its wrapper, its identity and its expando.

**Testing it**: the gap is open only until the next binding EXIT, because each exit runs the owed finalizers. A red test has to collect with no binding call between the collection and the read:
- Allocate until the engine has collected by itself, calling only builtin probes, which are not bindings.
- Hold the root before the collection (`const root = document.getElementById('f')`). A read like `document.getElementById('f').getElementsByTagName(...)` passed at main, because getElementById's exit ran the finalizer first.
- TestUtils.gc() never shows the gap: a requested collection runs every finalizer before it returns.

**Takeaway**: **A weak holder that hands an object to script must agree with the collector about when the object died. Read the mark the collector sets in its pause, never only the slot the finalizer frees later, and test it with no binding call between the collection and the read.**
