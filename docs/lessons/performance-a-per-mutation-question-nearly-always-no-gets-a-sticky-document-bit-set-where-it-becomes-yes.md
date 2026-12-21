# Performance: a question every mutation asks, and nearly always answers no, gets a sticky document bit set where the answer becomes yes

**Date**: 2026-12-21
**Lesson**: When every insert or remove walks a list that is nearly always empty (registered mutation observers on the ancestors, the document's live ranges, its NodeIterators), give the node document a sticky bit, set it at the ONE place every registration passes through, carry it on adopt, never clear it, and test it through the node's own document word before any walk or Document state lookup.

**Why**: Each of these questions cost a walk or a lookup per mutation for a page that never made an observer, a range or an iterator: hasInterestedObservers walked the target's ancestors' observer lists for every record (100 instructions an insert-remove op), a removal's transient observers walked them again (101), and the live range and NodeIterator pre-remove steps each looked the Document state up through a hook before finding an empty list (200). Blink and WebKit (Document::hasMutationObserversOfType) and Gecko (MayHaveDOMMutationObservers) ask a per-document flag first. A flag that can be cleared, or set at several sites, can be wrong; one set at the single choke point and never cleared cannot be.

**What Happened**: Lane ins653 D6 (GitHub #653, [rulings ins653-8, -9]) measured these walks at 505 instructions of each dom.insert-remove op. NodeBase.DocumentBits (a Document's flags in its NodeBase `element` byte, beside svg_use_shadow's use_trees_seen) gained mutation_observers_seen, live_ranges_seen and node_iterators_seen. NodeBase.appendRegisteredObserver - which observe() and a removal's transient copy both call - sets the first, so an observer registered from a MutationObserver callback, or while a mutation is in flight, is covered by construction; document_internals.registerRange and registerNodeIterator set the others; mutation.adoptHeld carries all three from the old document to the new one, so an adopted subtree's registered or transient observer still gets its records.

**Fix**:
1. Find the single function every registration passes through, and set the bit there - not at each caller.
2. Read it through the node's own document word (`documentBase()`; a document is its own) - a node and its ancestors share one node document - and answer "maybe" when the node names no live document.
3. Carry it on adopt (old document's bits OR'd into the new one's), and never clear it: a page that once had an observer pays the walk from then on, as before.
4. Test that the first registration sets it (a transient one included), that adoption carries it, and that it is never cleared; and, end to end, that an observer registered from a callback and one carried into another document still get their records (tests/dom/ins653_document_bits_test.zig, tests/wpt/crane/ins653-observer-bits.html).

**Takeaway**: **Gate a per-mutation walk that is nearly always empty on a sticky per-document bit set at the one choke point every registration passes through, carried by adoption and never cleared - exact by construction, and one load and a test per mutation.**
