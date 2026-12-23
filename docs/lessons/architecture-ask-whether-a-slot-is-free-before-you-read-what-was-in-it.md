# Architecture: Ask whether a slot is free before you read what was in it

**Date**: 2026-12-22
**Lesson**: Code that frees an object may read nothing of the object to decide how to free it until it has asked the allocator whether the object is still there: a freed slot's words are zero, poison or another object's, so a double free crashes on the read instead of being named by the heap.

**Why**: The slab keeps a stamp per slot (its generation; the dead one once freed) outside the object. The object's own words are gone after the first free: the vtable is zeroed, and Debug fills the rest. A free path that starts with "what kind of object is this?" reads one of those words first, and on the second free it follows a null.

**What Happened**: READY 2 of lane bind621 gave every object that is no node a word in front of its State (GitHub #663), so the slab's free had to know which kind it was given and read `instance.vtable.counted` first. The heap's own test for a double free (parse2_free_test F4), which expects the heap to name the slot, met a null vtable and died with a segmentation fault: the net had been moved behind the thing it catches.

**Fix**:
1. In a free path, the first question is the allocator's: is this slot free (`SlabAllocator.isDead`)? Report the double free there.
2. Only then read the object's own words to choose how its storage goes back.
3. Give the double-free test an object of every kind the free path tells apart, whole and through each entry point.

**Takeaway**: **The stamp outside the object is the only word that is still true after a free. Read it first.**
