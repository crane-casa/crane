# Debugging: A memory row on two levels may be which side of V8's young generation growth it ends on

**Date**: 2026-12-22
**Lesson**: V8 doubles its young generation when the bytes that survived young collections since the last growth pass its size. A page that ends just past that line holds twice as many dead objects between collections as one that ends just before it, for no change in what is kept. Run the same page with twice the iterations: when both builds land on the same level there, the row says where the line fell and nothing about the change.

**Why**: The new space starts at 1 MB and grows by doubling (15.7.112.43 src/heap/heap.cc, `Heap::ShouldResizeNewSpace`: `survived_since_last_expansion_ > new_space_->TotalCapacity()`). The survivors are added up over the whole page and never reset by a shrink. Their sum is a property of every row before this one, so a build that keeps a little more or less for a moment crosses the line one row earlier or later. Every structure sized by the most objects that wait at once then doubles, and V8's global-handle blocks never shrink (GitHub #781), so the level stays in the "collected" figure too.

**What Happened**: Lane bind621's READY 2 read `events.custom-event` at a peak of 30.6 MB against 20.7 and a collected 15.6 against 14.2, on the high level in 7 of 9 launches and the base in none. It looked like something new held per event. It was not: alone on its page the row was equal, live malloc bytes were equal, and the collections per row were equal (12 or 13 young, 6 or 7 full on both sides). Stopping at V8's two resize functions showed it: the tip's new space grew to 2 MB in the first milliseconds of the row in every launch, the base's never on that page. With 20 iterations both grew, and the figures were 13.1 to 13.2 MB against 13.0 to 13.1, peak 25.7 against 26.1.

**Fix**:
1. First ask whether anything is held: after two full collections compare live malloc bytes and blocks (`heap -s`), not the footprint. Equal there means the difference is in how much waited, or in free pages malloc still counts as dirty.
2. Stamp the new space's changes of size over the page. The release console has the symbols: `lldb --batch -o 'breakpoint set -n v8::internal::SemiSpaceNewSpace::Grow'` and `::Shrink`, with a Python callback that writes the time and the new capacity (the second argument register). They fire a few times a page, so the run is not disturbed, as a stop at every collection would disturb it.
3. At a collection's prologue read V8's own counts with an expression: `v8_Isolate_YoungSemispace(isolate)` and `v8::Isolate::GetHeapStatistics` (`used_global_handles_size / 40` is the number of handles). That is the number of objects that waited.
4. Run both builds at 20 and 40 iterations. The same level on both sides is the proof, and it belongs in the ruling's evidence.

**Takeaway**: **Before you look for what a build holds, ask how large V8's young generation was in each build at that row, and whether twice the iterations gives both the same answer.**
