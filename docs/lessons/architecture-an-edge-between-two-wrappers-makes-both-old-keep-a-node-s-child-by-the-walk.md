# Architecture: an edge between two wrappers makes both old; keep a node's child by the tree's walk

**Date**: 2026-12-22
**Lesson**: A property written on a wrapper to keep another object alive is what V8 calls a modified API object: a young collection never drops it, so the wrapper, its node and the node's whole tree stay until a full collection. A child that a node's tree walk can name needs no edge.

**Why**: Most nodes a page makes and drops die in the young generation, where a dropped wrapper costs nothing: V8 asks the embedder about it (`IsRoot`) and lets it go. It asks that only of a wrapper nothing was written on (`JSObject::IsUnmodifiedApiObject`). Two edges - the owner names the list, the list names its owner - are two writes, and they are drawn by the FIRST read of the property, whatever the page does with it. So one read of `childNodes` on an element that is dropped a moment later turned garbage of the cheapest kind into garbage of the dearest, with every node under it.

**What Happened**: Lane ins653 (GitHub #653) counted making a small shadow host, reading `childNodes.length` once and dropping it: 303,000 instructions an operation, of which a step trace of the calls had 128,000. The rest was the collector's: the trees survived every young collection, were marked and torn down by full ones. `document.createElement('li').childNodes.length` cost 28,652 instructions beside Chrome's 3,181; the same line without the read 10,119. The list held its node already (its rule needs it), and the walk that keeps a node's tree alive visits the node anyway. Told the list's wrapper there, it keeps it for exactly as long as the edge did, and nothing is written on either wrapper.

**Fix**:
1. Ask first who visits the owner anyway. For a node it is the walk of its tree (dom.wrapper_tracing): a slot of the node's own data that names the child's wrapper is one more reference in it.
2. Say so in the protocol, not in the adapter: `engine.TracedSlot.by_walk` marks a child that its owner's walk names, and an adapter that cannot do that draws the edge.
3. Keep the wrapper's record a traced one (`wrapper_cache` `keepByWalk`): the walk traces no weak handle.
4. Leave an isolated world's wrapper its edges: the walk names the page's wrappers.
5. Test with a young collection, not a full one: a weak reference to the list, one scavenge, and it is gone (tests/html/refcount_node_list_roots_test.zig); then the same with the owner held, and it is there with its expandos.

**Takeaway**: **Before an edge is drawn on a wrapper, ask whether its owner is short-lived in the common case. If it is, the edge costs a full collection's work for each one, and no trace of the calls shows it: compare the trace with the whole count.**
