# Performance: a spec step that writes a whole list again becomes a change of one entry, with the standard's steps as its Debug audit

**Date**: 2026-12-21
**Lesson**: Where the standard recomputes a list after every mutation ("assign slottables" writes a slot's assigned nodes from every child of the host), and the mutation is known to change one entry, write that entry at its place, keep the standard's steps for every case that is not exactly that one, and run them after each one-entry change in Debug builds.

**Why**: The standard's step is written to be obviously right, not cheap: a host given its N children one at a time ran N recomputations of up to N children. Replacing it with laziness (Blink, WebKit) needs separate bookkeeping to signal slotchange at the right points. Changing one entry keeps the signal where the standard puts it, and is only safe while the list is known to be what the standard would find - so that is a stated bit, not an assumption.

**What Happened**: Lane ins653 D13 (GitHub #653). dom.slot-assignment spent about 35,000 of its 384,600 instructions an op in "assign slottables" and the lookups under it. A child joining, leaving or renamed in a shadow host now inserts or takes out its own entry (shadow_dom_algorithms.assignOne, unassignOne; Gecko's ShadowRoot::MaybeSlotHostChild and MaybeUnslotHostChild do the same), and the slot of a child's previous sibling with the same name is the child's slot, so a run of appends searches the shadow tree once.

**Fix**:
1. Name the premise as a bit on the list's owner (`SlotState.exact`): cleared by any write that ran out of memory, set by the next whole write. The one-entry step runs only when it is set.
2. Send every case whose order or membership is not the tree's to the standard's steps (a slot HTML's assign() ever filled).
3. Audit each one-entry change in Debug with the standard's own walk, allocating nothing, so every unit test and the bug-finding WPT run proves the premise.
4. Test with a random run of every mutation that can reach the list, compared with the standard's functions after each (tests/dom/ins653_slot_assignment_test.zig).

**Takeaway**: **When a mutation changes one entry of a list the standard recomputes, change the entry, keep an explicit "this list is exact" bit, and let the standard's own steps audit it in Debug.**
