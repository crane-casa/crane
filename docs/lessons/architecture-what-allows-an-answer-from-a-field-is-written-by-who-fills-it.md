# Architecture: What allows an answer from a field is written by who fills it

**Date**: 2026-12-25
**Lesson**: A getter that answers from a place in a wrapper has to be told by the one function that fills that place. A fact that usually goes with it ("the object was handed out") is another fact.

**Why**: The binding answers a member with one load where the object that it is of has the answer in a field of its own (`first_*` with `inOwner`, `direct_*` that give a kept value, the numbers of a DOMRect). The field is filled by one path. The same value reaches script by others too: by native code that wraps it, in an isolated world, in a realm that was made in another way. After those the field has what it had: nothing, or what another member put there. A load cannot tell, and what it gives a page then is a wrong object, with no error anywhere.

**What Happened**: `controller.signal` was moved to the controller's own field, and the read was allowed "when the controller keeps its signal". In a Browser that has had an isolated world the binding draws that edge as a private property, so the controller kept its signal and the field had `undefined`, or, after an `abort()` that came first, the reason of that abort. The lane's own test of the member passed; two tests of isolated worlds, of other lanes, failed when every suite ran (GitHub #928).

**Fix**: `AbortController.InternalState.signal_in_place`, set in the function that writes the field and nowhere else. And tests/v8/node650_field_answers_test.zig asks every member that is answered from a field, each against what a getter that does not read the field says: with no isolated world, with one from the start and one that came between two reads; with the page, native code or the world as the first that has the object; in the page's realm and in one made later, with the snapshot and without it; before and after young and full collections. A member that is answered so and has no row there does not compile.

The first version of that test, written after the repair, passed on a tree without it. It had a world before the object was made and one after its first read, and the mistake needs one that comes between the two. It was found by putting the mistake back and running the test, which took ten minutes.

**Takeaway**: **Let whoever fills a field say that it is full, in the same function. And test a short read where its field is not filled: that is a configuration (a world, a late realm, the snapshot), not a value.**
