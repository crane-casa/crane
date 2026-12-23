# Performance: Read the end of an object as you read its making

**Date**: 2026-12-22
**Lesson**: A trace of a call that makes an object shows its making alone. Forty percent of what a new Range costs came later, at a safe point after the collection that found it dead, and no trace of the call had it.

**Why**: An exact trace steps through one call. A counted loop (instructions over n calls) has everything: the collections, the finalizers they queue and the frees. The difference between the two is what the end of the object costs, and it belongs to nobody's trace.

**What Happened**: `document.createRange()` was 3,788 instructions by its trace and 6,229 by its loop. A sampled profile of the loop named the rest: `pthread_mutex_lock` 4.6%, the C library's malloc and free 7%, a hash set's erase. A debugger that starts the program and breaks on the lock said who took it: every dead wrapper's finalizer had a record made for it inside the collection and freed at the safe point, under the lock of a process-wide set the record was never in. The record was for a kind of finalizer that an owner may cancel, and these had none.

**Fix**: Put the two things the common finalizer needs in the queue itself, and take the lock only for a record that was cancelled, which says so. Then read the profile again.

**Takeaway**: **For anything a loop makes, subtract the exact trace from the counted loop. What is left is the end of the object: sample the loop, and ask the debugger who calls what should not be there.**
