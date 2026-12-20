# Performance: A side table read per field is a hash lookup per field

**Date**: 2026-12-19
**Lesson**: An object whose state lives in a side table keyed by its address pays a hash lookup on every read. A call that reads three of the object's fields through three getters makes three lookups. Read the state once per call, and where the object is read on every call, keep its state in the object itself.

**Why**: Accessors such as `getMode(document)` and `getDocumentType(document)` each look the document up in its Browser's side table (`runtime.InstanceRegistry`): the scope from the address, the table, an address hash and a hash map probe. Every caller looks cheap at its own line, and nothing in one call's code shows that the same lookup happens three times. Blink, WebKit and Gecko keep the same facts as fields of their Document (`InQuirksMode`, `GetSelectorQueryCache`).

**What Happened**: Lane match1 (GitHub #649) split `element.matches()` and `closest()` by stage, doubling one step at a time in a scratch build. `Matcher.initForQuery` cost 337-398 instructions a call. Branch stacks named its largest part `InstanceRegistry(.document).get`, at 174-243 instructions: three lookups of one document, for `getDocumentType`, `getMode` and the selector cache reached through Document's tree-index hook. Reading the three through one lookup (`tree_ordered_map.queryContext`) took M1's step from about 370 to 130 instructions. The lookup that was left still cost 74-94, so a one-entry memo in the registry was proposed. The integrator rejected it: a memo hides the cost, and it can be invalidated wrongly at a reissued address. The real fix was to keep Document's state by value in its own State (`runtime.OwnState`, as Node and Element already did), read by a stamp check, a State lookup and a live bit. The two blocks of 272 + 1,616 bytes became one block of 1,888 bytes, the same bytes held, one allocation fewer. Lane gebn1 had found the same lookup in getElementsByName (about 95 instructions, three a call) and landed that change the same evening (main 832d09eab), so match1's own version was reverted and its guard tests kept. The before/after counts are in wpt-results/lanes/match1/steps/.

**Fix**:
1. When a call's profile shows a registry or side-table `get`, count how many times one call makes it. A hot getter per field is a lookup per field.
2. Within a call, read the owner's state once and pass the facts down (a small context struct).
3. For an owner read on every DOM call, keep its state in its own State (`runtime.OwnState`), never in a side table. Check that its Browser-end sweep and any enumeration of its instances still work: a slab walk (`scope.slab.forEachLive`) or a side table of only the instances a walk needs (gebn1's `ModuleLoaderDocuments`) replaces the table's iterator.
5. Before redoing an engine-wide change, check what the lanes in flight are doing: two lanes found the same lookup on the same day.
4. Do not memoize a side-table lookup to hide its cost: an entry keyed by an address can outlive the object at that address.

**Takeaway**: **A side-table state costs a hash lookup per read: read it once per call, and keep the state of an object read on every call in the object itself.**
