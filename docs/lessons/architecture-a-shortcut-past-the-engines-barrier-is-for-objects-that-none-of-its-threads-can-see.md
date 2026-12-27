# Architecture: A shortcut past the engine's barrier is for objects that none of its threads can see

**Date**: 2026-12-26
**Lesson**: A new wrapper gets its place in V8's table of pointers by one store, without `Object::Wrap`. "The object is new, so V8's marker has not been there" was the whole reason. It holds for a copy that the adapter makes itself, and not for the object that V8 hands to a construct call.

**Why**: V8 marks beside the page's script, on threads of its own. It keeps them from what the page's thread has just made: an object in the area where it is making new ones is left alone until V8 says that all of it is whole (`Heap::IsPendingAllocation`, `PublishMainThreadPendingAllocations`). A copy is written in that area, link and all, before V8 can say anything. The object of `new Text()` was made before the adapter was called. V8 may have said "whole" of it by then, with the word for the link still empty. A thread that comes to it as soon as script has put it somewhere may read the empty word on a processor that does not keep the order of two stores for others to see, arm64 for one. Then the object is marked and what it leads to is not. `Object::Wrap` has no such gap: its write barrier marks the anchor and the place itself.

**What Happened**: The shortcut had passed a seeded walk of thousands of steps through every kind of collection, on two processors and two systems, and the bug-finding run of 7,468 web tests. Nothing of that could show it: it takes a turn of V8's marking in the middle of one construct call and a visit within nanoseconds. It came up when the same step was read again for another change, by asking of each caller who else can see the object (GitHub #1417).

**Fix**:
1. For each store that skips an engine's barrier, write down who can see the object at that moment: the engine's other threads as well as script.
2. Name the engine's own rule that keeps them away, with its function, and check that the object is still under it. "New" is no such rule.
3. Where it is not, take the engine's way while it marks. Here that is one flag, read once for each constructed node: `takeReceiver` goes to `Object::Wrap` while V8 marks, and `make`, which writes a copy, does not have to.
4. The test asks how many wrappers V8 linked itself while it was marking. It cannot ask for the race.

**Takeaway**: **"Nobody has seen it yet" is a claim about the engine's threads. Find the line of the engine that makes it true, and see whether your object is still behind that line.**
