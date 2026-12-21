# Testing: Count V8's private-symbol registry from a heap snapshot, and check a harness-only failure against a page before filing it

**Date**: 2026-12-21
**Lesson**: V8 has no public count of the registry `Private::ForApi` fills, but its heap snapshot names that table as a root, so a test can count it exactly instead of inferring it from used heap.

**Why**: A key leak through `Private::ForApi` is a name V8 keeps for the isolate's life. Used heap after full collections shows the leak (lanes sop673 and wld693 used a control loop and a per-iteration bar), but only as bytes: about 70 bytes a name, mixed with whatever else a loop leaves, and it needs a control loop to subtract. The registry itself is a strong root. `V8HeapExplorer` names each strong root after the roots table, so a snapshot has an edge named `api_private_symbol_table` from a synthetic subroot of "(GC roots)", and the symbols in that table are its children of type `HeapGraphNode::kSymbol`.

**What Happened**: Lane wld693 (GitHub #693) made isolated worlds key their links and mirrors per world and per world realm. The used-heap test showed 135 bytes a world over the control. `v8_Debug_ApiPrivateSymbolCount` (v8_wrapper.cpp, beside `v8_Debug_WriteHeapSnapshot`) read "51 before, 2051 after 1000 worlds": exactly two names a world, one per kind of edge. After the fix (one fixed key per kind, with the realm in the value) it read no growth.

The same lane's guard tests hit "TypeError: Illegal invocation" when another realm read a detached page's MessageEvent. That looked like a conformance bug. It was not: those realms were made by tests/v8 with no host, document or navigable. The stored release crane read a removed iframe's event (`7 | 0 | 7 | 0 | m`), as Chrome, Firefox and Safari did. Two more harness traps showed up in the same lane:
- A detached page's context is collected once nothing holds it, so a context count taken after the detach must keep something of the page.
- A frozen array takes no expando, so its identity across a collection is checked with a `WeakRef`.

**Fix**:
1. To pin "adds no name to the registry", take `v8_Debug_ApiPrivateSymbolCount(isolate)` inside `runInRealm`, after collections, before and after the loop, and expect equality. It returns -1 if a V8 update stops naming the root, so assert that it is >= 0.
2. Keep the used-heap test with a control loop as well: it also catches leaks that are not names.
3. Before handing main issue text for something a tests/v8 harness shows, run the same case as a page:
   - in the crane binary (a stored release crane: `console-store.sh find <rev>`, then `crane-pool.sh on <mac mirror> '<crane> --dump-dom <data: URL>'`);
   - in the three browsers (`tmp/probes/*/run.sh`: Chrome and Firefox headless, Safari as a background tab).

**Takeaway**: **Count the registry, not the bytes: V8's heap snapshot names `api_private_symbol_table`, and its symbol children are the exact number of ForApi names. And a failure only a harness shows is the harness's until a page shows it too.**
